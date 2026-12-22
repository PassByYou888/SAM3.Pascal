unit _310_Sam3_Text_SegmentForm;

{ ******************************************************************************
  Demo _310 (Lazarus / FPC port) - SAM3 text prompt segmentation.

  Ported from the Delphi demo tree\_310_Sam3_Text_Segment\
    _310_Sam3_Text_Segment_Frm.pas / .fmx   (Delphi 13 / FMX)
  to
    _310_Sam3_Text_SegmentForm.pas / .lfm   (Lazarus 4.8 / FPC 3.2.2)

  What the demo shows (unchanged)
    1. sam3_service.exe is started (or re-used) from the folder that holds the
       demo exe, then driven over LingoFuse IPC by the pure Pascal client.
    2. The source photo is decoded by Z.MemoryRaster, the returned masks are
       blended by Z.Sam3.Raster and both pictures are painted by Z.DrawEngine.
    3. Everything the demo reads or writes lives next to the exe and carries the
       exe prefix, so the folder can be copied anywhere and just runs.

  Command line (same switches as the Delphi original, plus the port's extras)
    _310_Sam3_Text_Segment.exe                interactive
    _310_Sam3_Text_Segment.exe --auto          boot, segment once, save, exit
    _310_Sam3_Text_Segment.exe --auto=car      another prompt in auto mode
    ... --auto --morph=denoise,morph,prune,smooth   set the clean-up switches
    ... --auto --noboot                        do not probe, let the library boot
    ... --auto --no-shot                       skip the exit screenshot

  What changed for the port, and why
    * TDrawEngineInterface_FMX does not exist on FPC.  The two image panes are
      TDrawEngine_OpenGL controls declared in the .lfm (the LCL OpenGL draw engine sources),
      so the window is still designed rather than assembled in code, and the
      painting code keeps calling the same TDrawEngine methods.
    * The FMX TPaintBox.OnPaint pair became the two surfaces' OnRender events.
      The engine already knows its own size there (the control calls SetDrawBounds
      before OnRender), which is what the FMX version did by hand.
    * System.Diagnostics.TStopwatch does not exist: elapsed inference time is
      measured with GetTickCount64.
    * The run log, the "<exe>_..." path rule and the exit screenshot live in
      Sam3Port.Kit, because every demo of this suite needs the same three.
    * Z.Sam3.FMX (FMX capture) is not used: Sam3Port.Kit captures the LCL window
      and stamps the OpenGL panes over it, see that unit's header.
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph,
  Sam3Port.Kit, Sam3Port.Audit;

type
  T310TextSegmentForm = class(TForm)
    pnlTop: TPanel;
    lblPrompt: TLabel;
    edPrompt: TEdit;
    btnSegment: TButton;
    btnReload: TButton;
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
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnReloadClick(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
    procedure GlSourceRender(Sender: TObject);
    procedure GlResultRender(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
    FAutoMorph: string;
    FAutoNoBoot: Boolean;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FMorph: TSam3_Morph_Options;
    FRequest_Morph: TSam3_Morph_Options;
    FIn_Morph_Sync: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Prompt: string;
    FRequest_Image: TBytes;
    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog: TSam3PortLog;
    FAudit_Done: Boolean;
    FPaint_Left_Logged: Boolean;
    FPaint_Right_Logged: Boolean;
    FOut_Path: string;
    FImage_Path: string;
    FShot_Path: string;
    FService_Log_Path: string;
    procedure Log(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Apply_Result;
    procedure Read_Morph_From_UI;
    procedure Update_Morph_Info;
    procedure Apply_Morph_Spec(const Spec: string);
    procedure Recompose_Now;
    procedure Save_Exit_Files;
    procedure Set_Status(const S: string);
  public
  end;

var
  Sam3TextSegmentForm: T310TextSegmentForm;

implementation

{$R *.lfm}

{ Short form of a rectangle for the diagnostic lines. }
function RectStr(const R: TRectV2): string;
begin
  Result := Format('%.0f,%.0f,%.0f,%.0f', [R[0, 0], R[0, 1], R[1, 0], R[1, 1]]);
end;

const
  { Five minutes: CPU inference on a 904x600 photo measured ~92 s on this
    machine, and a cold model load adds its own share before the first reply. }
  C_Infer_Timeout = 300000;

{ --------------------------------------------------------------------------
  logging: worker threads write through the kit log, the UI timer drains it into
  the memo, so no thread ever touches a control.
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T310TextSegmentForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FOut_Path := Sam3SideFile('_out.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  { The service writes its loader progress here, so a start that never becomes
    ready can be read instead of guessed at. }
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  { --auto / --auto=<prompt> keeps the demo testable without a human. }
  FAuto := False;
  FAutoPrompt := 'person';
  FAutoMorph := '';
  FAutoNoBoot := False;
  for i := 1 to ParamCount do
  begin
    arg := ParamStr(i);
    if SameText(arg, '--auto') then
      FAuto := True
    else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
    begin
      FAuto := True;
      FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
    end
    else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
      FAutoMorph := Copy(arg, Length('--morph=') + 1, MaxInt)
    else if SameText(arg, '--noboot') then
      FAutoNoBoot := True;
  end;
  if FAuto then
    edPrompt.Text := FAutoPrompt;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  { A checker plate behind the photo: it makes the picture boundary visible on
    a dark desktop, which is what the FMX demo did with the same call. }
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glSource.OnRender := @GlSourceRender;
  glResult.OnRender := @GlResultRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_310_text_client');

  { The four clean-up switches start off, so a screenshot of an untouched run
    still matches what the service produced. }
  FIn_Morph_Sync := True;
  chkDenoise.Checked := False;
  chkMorph.Checked := False;
  chkPrune.Checked := False;
  chkSmooth.Checked := False;
  FIn_Morph_Sync := False;
  Apply_Morph_Spec(FAutoMorph);
  Read_Morph_From_UI;

  Log('=== demo _310  SAM3 text prompt segmentation ===');
  Log('Purpose: take a one word prompt, receive a mask, and run the whole ' +
    'send image -> infer -> collect mask -> overlay chain, so a reader can tell ' +
    'that the service and the libraries are really wired together.');
  Log('How to use: type an English word (e.g. person) -> press [Segment]; the ' +
    'four switches under it re-clean the same mask without a new inference.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('auto mode   : ' + BoolWord(FAuto));

  Load_Source_Image;
  if FAutoNoBoot then
  begin
    { Test path: the library is expected to bring the service up inside the
      first call, so the probe is skipped on purpose. }
    Log('boot probe skipped (--noboot): waiting for the library to probe');
    FBooted := True;
  end
  else
    Start_Boot_Worker;
end;

procedure T310TextSegmentForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { Give a running inference a short grace period: freeing the client under a
    live LF call tears the process down on exit. }
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
  begin
    Application.ProcessMessages;
    Sleep(20);
  end;

  Log('closing the demo, busy=' + BoolWord(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
  begin
    FClient.Stop;
    FreeAndNil(FClient);
  end;
  { Ordered LingoFuse teardown: without it the DLL threads keep the process
    image alive after Close and the demo shows up as a zombie. }
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T310TextSegmentForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  if FPreview <> nil then
    DisposeObject(FPreview);
  if FSource <> nil then
    DisposeObject(FSource);
  if FBackdrop <> nil then
    DisposeObject(FBackdrop);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  FreeAndNil(FLog);
end;

{ --------------------------------------------------------------------------
  input photo: always "<exe folder>\<exe prefix>_data.jpg"
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
  begin
    DisposeObject(FSource);
    FSource := nil;
  end;
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('source photo failed: ' + err);
    Set_Status('missing photo: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('source photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('photo loaded %dx%d - press [Segment]',
    [FSource.Width, FSource.Height]));
  glSource.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  boot: connect to a live service or spawn one from the exe folder. Runs on a
  Z.Core compute thread, because LingoFuse makes the calling thread its message
  pump - connecting on the UI thread would freeze the window.
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T310TextSegmentForm.Boot_Worker;
var
  detail: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('probe: endpoint ' + Sam3_Endpoint);
  { Sam3BootOrLaunch probes, starts sam3_service.exe from this folder when it
    is not running, and waits for the model to come up. }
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
  inference
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T310TextSegmentForm.BtnReloadClick(Sender: TObject);
begin
  Load_Source_Image;
  if FPreview <> nil then
  begin
    DisposeObject(FPreview);
    FPreview := nil;
  end;
  glResult.InvalidateGL;
end;

procedure T310TextSegmentForm.Start_Segment;
begin
  if FBusy then
    Exit;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('service not ready: ' + FBoot_Error)
    else
      Set_Status('the service is still starting, please wait...');
    Exit;
  end;
  if FSource = nil then
  begin
    Load_Source_Image;
    if FSource = nil then
      Exit;
  end;

  FRequest_Prompt := Trim(edPrompt.Text);
  if FRequest_Prompt = '' then
  begin
    Set_Status('the prompt cannot be empty');
    Exit;
  end;
  FRequest_Morph := FMorph;

  { The file is read fresh on every request, so the demo keeps working when the
    jpg is replaced while the window is open. }
  try
    with TFileStream.Create(FImage_Path, fmOpenRead or fmShareDenyNone) do
      try
        SetLength(FRequest_Image, Size);
        if Size > 0 then
          ReadBuffer(FRequest_Image[0], Size);
      finally
        Free;
      end;
  except
    on e: Exception do
    begin
      Log('reading the photo failed: ' + e.Message);
      Set_Status('reading the photo failed');
      Exit;
    end;
  end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  Set_Status(Format('segmenting "%s" ...', [FRequest_Prompt]));
  Log(Format('segment: prompt="%s" image=%d bytes', [FRequest_Prompt,
    Length(FRequest_Image)]));
  TCompute.RunM_NP(@Segment_Worker);
end;

procedure T310TextSegmentForm.Segment_Worker;
var
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  i: Integer;
  composed: TMRaster;
  morph_opt: TSam3_Compose_Options;
begin
  composed := nil;
  { Snapshot the switch state so a click while inference runs cannot change the
    meaning of the request half way through. }
  morph_opt := C_Sam3_Default_Compose;
  morph_opt.Morph := FRequest_Morph;
  t0 := GetTickCount64;
  ok := FClient.Segment_Text(FRequest_Prompt, FRequest_Image, C_Infer_Timeout,
    3000, job);
  FWorker_Elapsed_Ms := Int64(GetTickCount64 - t0);

  if not ok then
  begin
    Log('segment transport error: ' + FClient.Last_Error);
    job.Ok := False;
    job.Error_ := FClient.Last_Error;
  end
  else if not job.Ok then
    Log('segment service error: ' + job.Error_)
  else
  begin
    Log(Format('segment done: %d instances, %d ms',
      [Length(job.Detections), FWorker_Elapsed_Ms]));
    for i := 0 to Length(job.Detections) - 1 do
      Log(Format('  instance[%d] score=%.4f area=%d box=%d,%d,%d,%d',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));
    Log(Format('  artifacts: %d (overlay + masks)', [Length(job.Artifacts)]));

    if FSource <> nil then
      composed := Sam3_Compose_Preview(FSource, job, morph_opt);
  end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T310TextSegmentForm.Apply_Result;
begin
  if FPreview <> nil then
  begin
    DisposeObject(FPreview);
    FPreview := nil;
  end;
  if FWorker_Preview <> nil then
  begin
    FPreview := FWorker_Preview;
    FWorker_Preview := nil;
  end;
  FBusy := False;
  FApplied := True;
  if FPreview = nil then
  begin
    Set_Status('no preview was produced');
    Exit;
  end;
  try
    FPreview.SaveToPNGFile(FOut_Path);
    Log('preview saved: ' + ExtractFileName(FOut_Path));
  except
    on e: Exception do
      Log('saving the preview failed: ' + e.Message);
  end;
  Set_Status(Format('%d instances, %d ms', [Length(FWorker_Job.Detections),
    FWorker_Elapsed_Ms]));
  glResult.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  mask clean-up switches

  The four boxes are stages of the CV chain in Z.Sam3.Morph (denoise -> morph ->
  prune -> smooth), not single operators.  Read_Morph_From_UI builds the record,
  Update_Morph_Info prints what is actually applied, so the UI cannot claim a
  clean-up that is not running.  Toggling needs no new inference: the masks
  arrived as artifacts, so the preview is recomposed from the job we hold.
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.Read_Morph_From_UI;
begin
  FMorph := C_Sam3_Morph_Off;
  FMorph.Threshold := 128;

  if chkDenoise.Checked then
    { box 1: denoise }
    FMorph.Median_Passes := 1;
  if chkMorph.Checked then
  begin
    { box 2: open + close }
    FMorph.Open_Iter := 1;
    FMorph.Close_Iter := 1;
  end;
  if chkPrune.Checked then
  begin
    { box 3: fill holes + prune islands }
    FMorph.Fill_Holes := True;
    FMorph.Max_Hole_Area := 0;
    FMorph.Min_Island_Area := 96;
  end;
  { box 4 drives both halves of "smooth": the gaussian rounds the raster edge,
    the spline flag is for the geometry demos that build a contour }
  if chkSmooth.Checked then
  begin
    FMorph.Gaussian_Sigma := 1.2;
    FMorph.Smooth_Contour := True;
  end;

  FMorph.Enabled := chkDenoise.Checked or chkMorph.Checked or
    chkPrune.Checked or chkSmooth.Checked;
  Update_Morph_Info;
end;

procedure T310TextSegmentForm.Update_Morph_Info;
begin
  lblMorphInfo.Caption := 'applied: ' + Sam3_Morph_Summary(FMorph);
end;

procedure T310TextSegmentForm.Apply_Morph_Spec(const Spec: string);
var
  s, item: string;
  p: Integer;
begin
  if Trim(Spec) = '' then
    Exit;
  { "--morph=denoise,morph,prune,smooth" so the automatic driver exercises the
    very switches a human would click.  The old operator names (open/close/
    erode/dilate) still parse and land on the stage that now owns them. }
  s := LowerCase(Trim(Spec));
  repeat
    p := Pos(',', s);
    if p > 0 then
    begin
      item := Trim(Copy(s, 1, p - 1));
      Delete(s, 1, p);
    end
    else
    begin
      item := Trim(s);
      s := '';
    end;
    if (item = 'denoise') or (item = 'median') then
      chkDenoise.Checked := True
    else if (item = 'morph') or (item = 'open') or (item = 'close') or
      (item = 'openclose') then
      chkMorph.Checked := True
    else if (item = 'prune') or (item = 'fill') or (item = 'erode') or
      (item = 'dilate') then
      chkPrune.Checked := True
    else if (item = 'smooth') or (item = 'blur') then
      chkSmooth.Checked := True
    else if (item = 'all') or (item = 'on') then
    begin
      chkDenoise.Checked := True;
      chkMorph.Checked := True;
      chkPrune.Checked := True;
      chkSmooth.Checked := True;
    end;
  until s = '';
end;

procedure T310TextSegmentForm.ChkMorphChange(Sender: TObject);
begin
  if FIn_Morph_Sync then
    Exit;
  Read_Morph_From_UI;
  Log('mask switches: ' + Sam3_Morph_Summary(FMorph));
  if FApplied and FWorker_Job.Ok and (FSource <> nil) then
    Recompose_Now;
end;

procedure T310TextSegmentForm.Recompose_Now;
var
  opt: TSam3_Compose_Options;
  r: TMRaster;
begin
  opt := C_Sam3_Default_Compose;
  opt.Morph := FMorph;
  r := Sam3_Compose_Preview(FSource, FWorker_Job, opt);
  if r = nil then
  begin
    Log('recompose failed');
    Exit;
  end;
  if FPreview <> nil then
    DisposeObject(FPreview);
  FPreview := r;
  try
    FPreview.SaveToPNGFile(FOut_Path);
  except
    on e: Exception do
      Log('saving the preview failed: ' + e.Message);
  end;
  Log('recomposed with: ' + Sam3_Morph_Summary(FMorph));
  glResult.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  painting: the two panes differ only by which raster they show
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.GlSourceRender(Sender: TObject);
begin
  { One diagnostic line per surface: the pane size and the rectangle the engine
    actually paints into. A black pane with a valid size is a different defect
    from a pane whose draw bounds are still empty, and guessing between the two
    costs a rebuild. }
  if not FPaint_Left_Logged then
  begin
    FPaint_Left_Logged := True;
    Log(Format('paint left: client=%dx%d screen=%s',
      [glSource.ClientWidth, glSource.ClientHeight,
       RectStr(glSource.Engine.ScreenRect)]));
  end;
  Sam3PaintRaster(glSource.Engine, FSource, glSource.Engine.ScreenRect, FBackdrop);
end;

procedure T310TextSegmentForm.GlResultRender(Sender: TObject);
begin
  if not FPaint_Right_Logged then
  begin
    FPaint_Right_Logged := True;
    Log(Format('paint right: client=%dx%d screen=%s preview=%s',
      [glResult.ClientWidth, glResult.ClientHeight,
       RectStr(glResult.Engine.ScreenRect), BoolWord(FPreview <> nil)]));
  end;
  Sam3PaintRaster(glResult.Engine, FPreview, glResult.Engine.ScreenRect, FBackdrop);
end;

{ --------------------------------------------------------------------------
  timer + automatic test driver
  -------------------------------------------------------------------------- }
procedure T310TextSegmentForm.Timer1Timer(Sender: TObject);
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

  if (not FBooted) and (FBoot_Error <> '') then
  begin
    if not FAuto_Queued then
    begin
      FAuto_Queued := True;
      Set_Status('service error: ' + FBoot_Error);
      if FAuto then
        FExit_At := GetTickCount64 + 800;
    end;
  end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
  begin
    Set_Status('service ready - prompt: ' + Trim(edPrompt.Text));
    if FAuto then
    begin
      FAuto_Queued := True;
      Start_Segment;
    end;
  end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
  begin
    FFinished := True;
    FExit_At := GetTickCount64 + 1200;
    Log('auto mode: the result is applied, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

procedure T310TextSegmentForm.Save_Exit_Files;
var
  detail: string;
begin
  { Backend counters, so "the pane is black" can be read as "no draw call" or
    "a GL error" instead of being guessed at. }
  Log(Format('gl surfaces: left drawcalls=%d err=%d | right drawcalls=%d err=%d',
    [glSource.GLInterface.DrawCallCount, glSource.GLInterface.LastGLError,
     glResult.GLInterface.DrawCallCount, glResult.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _310 done ===');
end;

initialization
  { The GL surface is not on the Lazarus palette, so the .lfm loader cannot
    resolve "object glSource: TDrawEngine_OpenGL" unless the class is registered
    before the first form is streamed. }
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
