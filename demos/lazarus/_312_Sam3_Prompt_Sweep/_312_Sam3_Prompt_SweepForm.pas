unit _312_Sam3_Prompt_SweepForm;

{ ******************************************************************************
  Demo _312 (Lazarus / FPC port) - SAM3 prompt sweep.

  One photo, three prompts, three previews. The sweep runs sequentially on a
  Z.Core compute thread (the service answers one request at a time anyway) and
  every finished preview is handed to the UI through a lock protected queue, so
  the first result appears while the second is still running.

  Ported from the Delphi demo tree\_312_Sam3_Prompt_Sweep (Delphi 13 / FMX).
  The point of the page is unchanged: it shows that SAM3 is a concept segmenter -
  "person" returns a body mask, "shirt" only the garment, "swimming pool" the
  water.

  What changed for the port, and why
    * four TPaintBox panes became four TDrawEngine_OpenGL surfaces declared in
      the .lfm; the pane caption strip is still painted by the engine so a
      screenshot labels itself;
    * the generic TObjectList<T> queue became a plain TList with explicit
      ownership: FPC's generics are usable but a TList here cannot silently
      decide to free a raster that the form now owns;
    * the log, the exit screenshot and the self starting service come from
      Sam3Port.Kit; the four switches come from Sam3Port.MorphUI (the LCL twin
      of Z.Sam3.MorphUI);
    * TStopwatch does not exist on FPC: GetTickCount64.

  Command line:
    _312_Sam3_Prompt_Sweep.exe          interactive
    _312_Sam3_Prompt_Sweep.exe --auto   run the three prompts and exit
    ... --morph=denoise,morph,prune,smooth
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Contnrs, SyncObjs, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph,
  Sam3Port.Kit, Sam3Port.MorphUI, Sam3Port.Audit;

type
  { One finished prompt run, produced by the worker and consumed by the UI. }
  TSam3SweepItem = class(TObject)
  public
    Prompt: string;
    Elapsed_Ms: Int64;
    Detections: Integer;
    Raster: TMRaster;
    constructor Create;
    destructor Destroy; override;
  end;

  T312PromptSweepForm = class(TForm)
    pnlTop: TPanel;
    lblPrompt1: TLabel;
    edPrompt1: TEdit;
    edPrompt2: TEdit;
    edPrompt3: TEdit;
    btnRun: TButton;
    lblStatus: TLabel;
    lblMorph: TLabel;
    chkDenoise: TCheckBox;
    chkMorph: TCheckBox;
    chkPrune: TCheckBox;
    chkSmooth: TCheckBox;
    lblMorphInfo: TLabel;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlSource: TPanel;
    glSource: TDrawEngine_OpenGL;
    pnl1: TPanel;
    gl1: TDrawEngine_OpenGL;
    pnl2: TPanel;
    gl2: TDrawEngine_OpenGL;
    pnl3: TPanel;
    gl3: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnRunClick(Sender: TObject);
    procedure SourceRender(Sender: TObject);
    procedure Pane1Render(Sender: TObject);
    procedure Pane2Render(Sender: TObject);
    procedure Pane3Render(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FMorph_Switch: TSam3MorphSwitch;
    FRequest_Morph: TSam3_Morph_Options;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FResults: array [0 .. 2] of TMRaster;
    FResult_Labels: array [0 .. 2] of string;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FDone_Count: Integer;
    FQueue: TList;
    FQueue_Lock: TCriticalSection;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog: TSam3PortLog;
    FAudit_Done: Boolean;
    FOut_Path: string;
    FImage_Path: string;
    FShot_Path: string;
    FService_Log_Path: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Sweep;
    procedure Sweep_Worker;
    procedure Drain_Queue;
    procedure DrawPane(AGL: TDrawEngine_OpenGL; ARaster: TMRaster;
      const ACaption: string);
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3PromptSweepForm: T312PromptSweepForm;

implementation

{$R *.lfm}

const
  C_Infer_Timeout = 300000;

constructor TSam3SweepItem.Create;
begin
  inherited Create;
  Raster := nil;
end;

destructor TSam3SweepItem.Destroy;
begin
  if Raster <> nil then
    DisposeObject(Raster);
  inherited Destroy;
end;

procedure T312PromptSweepForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T312PromptSweepForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T312PromptSweepForm.FormCreate(Sender: TObject);
var
  i: Integer;
  arg: string;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FOut_Path := Sam3SideFile('_out.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FQueue := TList.Create;
  FQueue_Lock := TCriticalSection.Create;

  FAuto := False;
  FAuto_Morph := '';
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if SameText(arg, '--auto') then
      FAuto := True
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
      FAuto_Morph := Copy(arg, 9, MaxInt);
  end;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glSource.OnRender := @SourceRender;
  gl1.OnRender := @Pane1Render;
  gl2.OnRender := @Pane2Render;
  gl3.OnRender := @Pane3Render;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_312_sweep_client');

  { One switch set for the whole sweep: all three previews are composed with the
    same options so the comparison between prompts stays fair. }
  FMorph_Switch := TSam3MorphSwitch.Create(chkDenoise, chkMorph, chkPrune,
    chkSmooth, lblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  for i := 0 to 2 do
  begin
    FResults[i] := nil;
    FResult_Labels[i] := '';
  end;

  Log('=== demo _312  SAM3 prompt sweep ===');
  Log('Purpose: run three prompts on the same photo and compare what comes ' +
    'back. "person" returns a body, "shirt" only the garment, "swimming pool" ' +
    'the water - evidence that the service segments concepts, not pixels.');
  Log('How to use: edit the three words -> press [Run sweep]. Each finished ' +
    'preview is labelled with its prompt, detection count and inference time.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('prompts     : ' + Trim(edPrompt1.Text) + ' / ' + Trim(edPrompt2.Text) +
    ' / ' + Trim(edPrompt3.Text));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T312PromptSweepForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
  i: Integer;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
  begin
    Application.ProcessMessages;
    Sleep(20);
  end;

  Log('closing the demo, busy=' + BoolWord(FBusy));
  Save_Exit_Files;

  FreeAndNil(FMorph_Switch);

  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  Sam3_Shutdown;

  EnginePool.Clear;
  for i := 0 to 2 do
    if FResults[i] <> nil then
    begin
      DisposeObject(FResults[i]);
      FResults[i] := nil;
    end;

  FQueue_Lock.Enter;
  try
    for i := 0 to FQueue.Count - 1 do
      TSam3SweepItem(FQueue[i]).Free;
    FQueue.Clear;
  finally
    FQueue_Lock.Leave;
  end;
  FLog.CloseFile;
end;

procedure T312PromptSweepForm.FormDestroy(Sender: TObject);
begin
  if FSource <> nil then
    DisposeObject(FSource);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  FreeAndNil(FQueue);
  FreeAndNil(FQueue_Lock);
  FreeAndNil(FLog);
end;

procedure T312PromptSweepForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    DisposeObject(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('source photo failed: ' + err);
    Set_Status('missing photo: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('source photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status('photo loaded - press [Run sweep]');
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T312PromptSweepForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T312PromptSweepForm.Boot_Worker;
var
  detail: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('probe: endpoint ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, FService_Log_Path, 120000, detail) then
  begin
    FBooted := True;
    Log('probe: ' + detail);
    Log(Format('probe: ready, took %d ms', [GetTickCount64 - t0]));
  end
  else
  begin
    FBoot_Error := detail;
    Log('probe failed: ' + detail);
  end;
end;

{ --------------------------------------------------------------------------
  sweep
  -------------------------------------------------------------------------- }
procedure T312PromptSweepForm.BtnRunClick(Sender: TObject);
begin
  Start_Sweep;
end;

procedure T312PromptSweepForm.Start_Sweep;
var
  i: Integer;
begin
  if FBusy then
    Exit;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('service not ready - see the log')
    else
      Set_Status('the service is still starting, please wait...');
    Exit;
  end;
  if FSource = nil then
    Exit;

  for i := 0 to 2 do
  begin
    if FResults[i] <> nil then
    begin
      DisposeObject(FResults[i]);
      FResults[i] := nil;
    end;
    FResult_Labels[i] := '';
  end;
  FQueue_Lock.Enter;
  try
    for i := 0 to FQueue.Count - 1 do
      TSam3SweepItem(FQueue[i]).Free;
    FQueue.Clear;
  finally
    FQueue_Lock.Leave;
  end;

  FDone_Count := 0;
  FFinished := False;
  FBusy := True;
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status('sweeping...');
  Log('sweep: start');
  gl1.InvalidateGL;
  gl2.InvalidateGL;
  gl3.InvalidateGL;
  TCompute.RunM_NP(@Sweep_Worker);
end;

procedure T312PromptSweepForm.Sweep_Worker;
var
  prompts: array [0 .. 2] of string;
  i: Integer;
  job: TSam3_Job;
  bytes: TBytes;
  t0: UInt64;
  elapsed: Int64;
  item: TSam3SweepItem;
  ok: Boolean;
  morph_opt: TSam3_Compose_Options;
  fs: TFileStream;
begin
  prompts[0] := Trim(edPrompt1.Text);
  prompts[1] := Trim(edPrompt2.Text);
  prompts[2] := Trim(edPrompt3.Text);
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  try
    fs := TFileStream.Create(FImage_Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(bytes, fs.Size);
      if fs.Size > 0 then
        fs.ReadBuffer(bytes[0], fs.Size);
    finally
      fs.Free;
    end;
  except
    on e: Exception do
    begin
      Log('reading the photo failed: ' + e.Message);
      FBusy := False;
      Exit;
    end;
  end;

  for i := 0 to 2 do
  begin
    if prompts[i] = '' then
      Continue;
    t0 := GetTickCount64;
    ok := FClient.Segment_Text(prompts[i], bytes, C_Infer_Timeout, 3000, job);
    elapsed := Int64(GetTickCount64 - t0);
    if not ok then
      Log(Format('sweep[%d] "%s" transport error: %s', [i, prompts[i],
        FClient.Last_Error]))
    else if not job.Ok then
      Log(Format('sweep[%d] "%s" service error: %s', [i, prompts[i], job.Error_]))
    else
      Log(Format('sweep[%d] "%s" -> %d instances, %d ms',
        [i, prompts[i], Length(job.Detections), elapsed]));

    item := TSam3SweepItem.Create;
    item.Prompt := prompts[i];
    item.Elapsed_Ms := elapsed;
    item.Detections := Length(job.Detections);
    if ok and job.Ok and (FSource <> nil) then
      item.Raster := Sam3_Compose_Preview(FSource, job, morph_opt);

    FQueue_Lock.Enter;
    try
      FQueue.Add(item);
    finally
      FQueue_Lock.Leave;
    end;
  end;
end;

procedure T312PromptSweepForm.Drain_Queue;
var
  item: TSam3SweepItem;
  idx: Integer;
  done: Boolean;
begin
  done := False;
  repeat
    item := nil;
    FQueue_Lock.Enter;
    try
      if FQueue.Count > 0 then
      begin
        item := TSam3SweepItem(FQueue[0]);
        FQueue.Delete(0);
      end;
    finally
      FQueue_Lock.Leave;
    end;
    if item = nil then
      Break;

    idx := FDone_Count;
    if idx <= 2 then
    begin
      if FResults[idx] <> nil then
        DisposeObject(FResults[idx]);
      FResults[idx] := item.Raster;
      { ownership moved to the form, so the item must not free it }
      item.Raster := nil;
      FResult_Labels[idx] := Format('%s (%d det, %d ms)',
        [item.Prompt, item.Detections, item.Elapsed_Ms]);
      Log(Format('ui: pane %d now shows "%s"', [idx + 1, item.Prompt]));
      case idx of
        0: gl1.InvalidateGL;
        1: gl2.InvalidateGL;
        2: gl3.InvalidateGL;
      end;
    end;
    Inc(FDone_Count);
    item.Free;
    if FDone_Count >= 3 then
      done := True;
  until done;

  { Completion must be latched exactly once: Drain_Queue runs on every timer
    tick, so an unguarded check would keep re-logging "finished" forever. }
  if (FDone_Count >= 3) and (not FFinished) then
  begin
    FFinished := True;
    FBusy := False;
    Set_Status('sweep finished');
    Log('sweep: finished');
    if FAuto then
    begin
      FExit_At := GetTickCount64 + 1200;
      Log('auto: closing soon');
    end;
  end;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T312PromptSweepForm.DrawPane(AGL: TDrawEngine_OpenGL;
  ARaster: TMRaster; const ACaption: string);
var
  d: TDrawEngine;
  sr, capRect: TRectV2;
begin
  d := AGL.Engine;
  Sam3PaintRaster(d, ARaster, d.ScreenRect, FBackdrop);
  if ACaption <> '' then
  begin
    { A caption strip at the bottom of the pane, so each preview is labelled
      even in a screenshot with no tooltip. }
    sr := d.ScreenRect;
    capRect := RectV2(0, sr[1, 1] - 26, sr[1, 0], sr[1, 1]);
    d.FillBox(capRect, DEColor(0, 0, 0, 0.7));
    d.DrawText(ACaption, 12, capRect, DEColor(1, 1, 1, 1), True);
  end;
end;

procedure T312PromptSweepForm.SourceRender(Sender: TObject);
begin
  DrawPane(glSource, FSource, 'source photo');
end;

procedure T312PromptSweepForm.Pane1Render(Sender: TObject);
begin
  DrawPane(gl1, FResults[0], FResult_Labels[0]);
end;

procedure T312PromptSweepForm.Pane2Render(Sender: TObject);
begin
  DrawPane(gl2, FResults[1], FResult_Labels[1]);
end;

procedure T312PromptSweepForm.Pane3Render(Sender: TObject);
begin
  DrawPane(gl3, FResults[2], FResult_Labels[2]);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T312PromptSweepForm.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next sweep)');
end;

procedure T312PromptSweepForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;  { First tick: log the layout and prove the anchors move the children. }
  if not FAudit_Done then
  begin
    FAudit_Done := True;
    Sam3AuditLayout(Self, 'window', FLog);
    Sam3AuditResize(Self, 'window', FLog);
  end;
  EnginePool.Progress();
  FLog.DrainTo(memoLog);
  Drain_Queue;

  if (not FBooted) and (FBoot_Error <> '') then
  begin
    if not FAuto_Queued then
    begin
      FAuto_Queued := True;
      Set_Status('service error - see the log');
      if FAuto then
        FExit_At := GetTickCount64 + 800;
    end;
  end
  else if FBooted and (not FBusy) and (FDone_Count = 0) and (not FAuto_Queued) then
  begin
    Set_Status('service ready - press [Run sweep]');
    if FAuto then
    begin
      FAuto_Queued := True;
      Start_Sweep;
    end;
  end;

  { The sweep-complete latch and the auto-exit deadline are handled in
    Drain_Queue, so the timer only has to honour FExit_At. }
  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

procedure T312PromptSweepForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: 4 panes, drawcalls %d/%d/%d/%d',
    [glSource.GLInterface.DrawCallCount, gl1.GLInterface.DrawCallCount,
     gl2.GLInterface.DrawCallCount, gl3.GLInterface.DrawCallCount]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _312 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
