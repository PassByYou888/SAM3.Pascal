unit _317_Sam3_Rich_PresenceForm;

{ ******************************************************************************
  Demo _317 (Lazarus / FPC port) - the rich prompt: presence, semantic map,
  top-k instances.

  Ported from the Delphi demo tree\_317_Sam3_Rich_Presence (Delphi 13 / FMX).

  The text API answers "where is it".  The rich API also answers three things
  the masks alone could never show, and each one gets a place in this window:

    * presence   - the model's own yes/no on "is this concept in the picture",
                   independent of how many masks survive thresholding.  It is a
                   number, not a count: an empty mask list with presence 0.72
                   means "it is there, but my threshold cut it".
    * semantic   - a 288x288 probability field over the whole frame, i.e. a soft
                   "roughly where" instead of a hard outline.  Measured on the
                   shipping model it is bimodal (44% of the field below 32, 31%
                   above 224), so the raw grey map is already readable and this
                   port does not need to recolour it.
    * max_keep   - explicit top-k over the detections, so a crowd of people can
                   be limited to N instances without touching the threshold.

  What changed for the port, and why
    * three TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm, so
      the photo, the service overlay and the semantic map are drawn by the same
      Z.DrawEngine as the rest of the suite;
    * FMX's TDrawEngineInterface_FMX trio is gone: every surface owns its
      engine and renders through its OnRender event;
    * TStopwatch does not exist on FPC, so the one timing we need is
      GetTickCount64 through the client's own Infer_MS/Encode_MS counters;
    * TFile.ReadAllBytes became Sam3ReadFileBytes (Sam3Port.Kit) so the request
      image reaches the service as the exact bytes on disk;
    * the run log, the exe-relative file names, the exit screenshot, the service
      launcher and the layout self check all come from Sam3Port.Kit and
      Sam3Port.Audit, exactly like _310 ... _316;
    * the switch row of the earlier demos is absent here on purpose: a rich
      prompt carries its own threshold and top-k, which is what this page is
      about.

  Command line
    _317_Sam3_Rich_Presence.exe                  interactive
    _317_Sam3_Rich_Presence.exe --auto           segment "person", then exit
    ... --auto=swimming pool                     another concept
    ... --keep=N                                 top-k, 0 = all
    ... --threshold=V                            < 0 lets the service decide
    ... --semantic=0|1   --masks=0|1             switch the rich flags
    ... --hold                                   keep the window after the run
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Controls, Forms, StdCtrls, ExtCtrls, Graphics, Math,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.DrawEngine, Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

type
  T317RichPresenceForm = class(TForm)
    pnlTop: TPanel;
    lblPrompt: TLabel;
    lblThr: TLabel;
    lblTopK: TLabel;
    lblPresence: TLabel;
    lblStatus: TLabel;
    lblTip: TLabel;
    edPrompt: TEdit;
    edThreshold: TEdit;
    edTopK: TEdit;
    chkSemantic: TCheckBox;
    chkMasks: TCheckBox;
    btnRun: TButton;
    btnClear: TButton;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlSource: TPanel;
    glOriginal: TDrawEngine_OpenGL;
    pnlResult: TPanel;
    pnlSemantic: TPanel;
    glSemantic: TDrawEngine_OpenGL;
    glResult: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnRunClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure OriginalRender(Sender: TObject);
    procedure ResultRender(Sender: TObject);
    procedure SemanticRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FLog: TSam3PortLog;
    FClient: TSam3_Client;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FSemantic: TMRaster;

    FRequest_Image: TBytes;
    FRequest_Prompt: TSam3_Rich_Prompt;
    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Semantic: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Done: Boolean;

    FBusy: Boolean;
    FBooted: Boolean;
    FBoot_Started: Boolean;
    FBoot_Error: string;
    FApplied: Boolean;
    FAudit_Done: Boolean;

    FAuto: Boolean;
    FAuto_Prompt: string;
    FAuto_Keep: Integer;
    FAuto_Threshold: Single;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FHold: Boolean;
    FExit_At: UInt64;

    FShot_Path: string;
    FOut_Path: string;
    FSem_Path: string;
    FImage_Path: string;
    FService_Log_Path: string;

    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    function Presence_Text(P: Single): string;
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Run_Worker;
    procedure Apply_Result;
    procedure Dispose_Products;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3RichPresenceForm: T317RichPresenceForm;

implementation

{$R *.lfm}

const
  { One inference of this model measured 77 ... 103 s on this machine across
    _310 ... _316, so the transport timeout stays far above that. }
  C_Infer_Timeout = 300000;
  { The service pushes overlay.png and semantic.png after the JSON answer; this
    is how long the client keeps collecting them. }
  C_Artifact_Wait = 15000;
  { Chinese wording of the two presence outcomes.  0.5 is the point where the
    model itself starts to claim the concept exists, so it is the wording
    switch, exactly as upstream. }
  C_Presence_Yes = 'Presence = %.4f  ->  画面中存在该目标';
  C_Presence_No = 'Presence = %.4f  ->  画面中没有该目标';

{ One "0"/"1"/"" command line flag; empty keeps the default. }
function Flag_Value(const AName: string; ADefault: Boolean): Boolean;
var
  s: string;
begin
  s := Trim(CmdValue(AName, ''));
  if s = '' then
    Result := ADefault
  else
    Result := (s <> '0') and (not SameText(s, 'false'));
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T317RichPresenceForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T317RichPresenceForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

function T317RichPresenceForm.Presence_Text(P: Single): string;
begin
  if P >= 0.5 then
    Result := Format(C_Presence_Yes, [P])
  else
    Result := Format(C_Presence_No, [P]);
end;

procedure T317RichPresenceForm.FormCreate(Sender: TObject);
var
  fs: TFormatSettings;
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FOut_Path := Sam3SideFile('_out.png');
  FSem_Path := Sam3SideFile('_semantic.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  { A decimal separator that does not depend on the machine locale: the two
    numeric fields are typed by a human and read by the service. }
  fs := DefaultFormatSettings;
  fs.DecimalSeparator := '.';

  FAuto := HasCmd('--auto') or (CmdValue('--auto', '') <> '');
  FHold := HasCmd('--hold');
  FAuto_Prompt := CmdValue('--auto', '');
  FAuto_Keep := CmdInt('--keep', 0);
  FAuto_Threshold := StrToFloatDef(CmdValue('--threshold', '-1'), -1, fs);

  if FAuto_Prompt <> '' then
    edPrompt.Text := FAuto_Prompt;
  if FAuto_Keep > 0 then
    edTopK.Text := IntToStr(FAuto_Keep);
  if FAuto_Threshold <> -1 then
    edThreshold.Text := FloatToStr(FAuto_Threshold, fs);
  chkSemantic.Checked := Flag_Value('--semantic', True);
  chkMasks.Checked := Flag_Value('--masks', True);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glOriginal.OnRender := @OriginalRender;
  glResult.OnRender := @ResultRender;
  glSemantic.OnRender := @SemanticRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_317_rich_client');

  Log('=== demo _317  SAM3 rich prompt ===');
  Log('Purpose: one rich call answers three questions - is the concept there ' +
    '(presence), roughly where as a 288x288 probability field (semantic) and ' +
    'how many instances to keep (max_keep) - while the masks stay the same.');
  Log('How to use: type a concept, optionally set threshold / top-k, press ' +
    '[Run]. Presence reads out above the panes, the overlay and the semantic ' +
    'map appear on the right.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log(Format('prompt      : %s   threshold %.3f   keep %d',
    [edPrompt.Text, StrToFloatDef(edThreshold.Text, -1, fs),
     StrToIntDef(edTopK.Text, 0)]));
  Log(Format('rich flags  : semantic=%s masks=%s', [BoolWord(chkSemantic.Checked),
    BoolWord(chkMasks.Checked)]));
  Log('auto mode   : ' + BoolWord(FAuto));
  { Runtime caption check: the .lfm text has to reach the controls as UTF-16,
    so a mojibake in the form resource shows up here instead of in a screenshot. }
  Log('ui text: ' + Caption + ' | ' + btnRun.Caption + ' | ' + lblTip.Caption);

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T317RichPresenceForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { A rich call blocks its worker for up to a minute and a half; leaving while
    it runs would tear the tunnel down under it. }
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
  Sam3_Shutdown;
  FLog.CloseFile;
end;

procedure T317RichPresenceForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Dispose_Products;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);
  if FLog <> nil then
    FreeAndNil(FLog);
end;

procedure T317RichPresenceForm.Dispose_Products;
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSemantic <> nil then
    FreeAndNil(FSemantic);
  if FSource <> nil then
    FreeAndNil(FSource);
  if FBackdrop <> nil then
    FreeAndNil(FBackdrop);
end;

procedure T317RichPresenceForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: left=%d/%d  overlay=%d/%d  semantic=%d/%d ' +
    '(drawcalls/glerror)', [glOriginal.GLInterface.DrawCallCount,
    glOriginal.GLInterface.LastGLError, glResult.GLInterface.DrawCallCount,
    glResult.GLInterface.LastGLError, glSemantic.GLInterface.DrawCallCount,
    glSemantic.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _317 done ===');
end;

procedure T317RichPresenceForm.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
  begin
    Log('photo load failed: ' + err);
    Set_Status('no photo beside the exe: ' + ExtractFileName(FImage_Path));
    Exit;
  end;
  Log(Format('photo: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  glOriginal.InvalidateGL;
  Set_Status('photo loaded - press [Run]');
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T317RichPresenceForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T317RichPresenceForm.Boot_Worker;
var
  detail: string;
begin
  Log('probe: endpoint ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, FService_Log_Path, C_Infer_Timeout,
    detail) then
  begin
    FBooted := True;
    Log('probe: ' + detail);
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
procedure T317RichPresenceForm.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T317RichPresenceForm.Start_Run;
var
  p: TSam3_Rich_Prompt;
  fs: TFormatSettings;
begin
  if FBusy then
    Exit;
  if not FBooted then
  begin
    if FBoot_Error <> '' then
      Set_Status('service unavailable - see the log')
    else
      Set_Status('the service is still starting, please wait...');
    Exit;
  end;
  if FSource = nil then
  begin
    Set_Status('no photo loaded');
    Exit;
  end;

  fs := DefaultFormatSettings;
  fs.DecimalSeparator := '.';

  p := Sam3_Default_Rich_Prompt;
  p.Text := Trim(edPrompt.Text);
  if p.Text = '' then
  begin
    Set_Status('the prompt cannot be empty');
    Exit;
  end;
  p.Threshold := StrToFloatDef(Trim(edThreshold.Text), -1, fs);
  p.Max_Keep := StrToIntDef(Trim(edTopK.Text), 0);
  if p.Max_Keep < 0 then
    p.Max_Keep := 0;
  p.Want_Semantic := chkSemantic.Checked;
  p.Want_Detection_Masks := chkMasks.Checked;
  p.Want_Det_Png := chkMasks.Checked;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  FRequest_Image := Sam3ReadFileBytes(FImage_Path);
  if Length(FRequest_Image) = 0 then
  begin
    Log('reading the photo failed');
    Set_Status('reading the photo failed');
    Exit;
  end;

  FRequest_Prompt := p;
  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  FWorker_Job.Presence := 0;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Semantic <> nil then
    FreeAndNil(FWorker_Semantic);

  Set_Status(Format('segmenting "%s" ...', [p.Text]));
  Log(Format('rich: text="%s" threshold=%.3f keep=%d semantic=%s masks=%s',
    [p.Text, p.Threshold, p.Max_Keep, BoolWord(p.Want_Semantic),
     BoolWord(p.Want_Detection_Masks)]));
  TCompute.RunM_NP(@Run_Worker);
end;

procedure T317RichPresenceForm.Run_Worker;
var
  job: TSam3_Job;
  ok: Boolean;
  i, ai: Integer;
  err: string;
  t0: UInt64;
  composed, sem: TMRaster;
begin
  composed := nil;
  sem := nil;
  err := '';
  t0 := GetTickCount64;

  ok := FClient.Segment_Rich(FRequest_Prompt, FRequest_Image,
    C_Infer_Timeout, C_Artifact_Wait, job);
  FWorker_Elapsed_Ms := Int64(GetTickCount64 - t0);

  if not ok then
  begin
    Log('rich transport error: ' + FClient.Last_Error);
    job.Ok := False;
    job.Error_ := FClient.Last_Error;
  end
  else if not job.Ok then
    Log('rich service error: ' + job.Error_)
  else
  begin
    Log(Format('rich done: presence=%.4f instances=%d wall=%d ms ' +
      '(infer=%d encode=%d)', [job.Presence, Length(job.Detections),
      FWorker_Elapsed_Ms, job.Infer_MS, job.Encode_MS]));
    Log(Format('  threshold=%.3f keep=%d session=%d cached=%s',
      [job.Threshold, job.Max_Keep, job.Session_ID, BoolWord(job.Cached)]));
    for i := 0 to Length(job.Detections) - 1 do
      Log(Format('  instance[%d] score=%.4f area=%d', [i,
        job.Detections[i].Score, job.Detections[i].Mask_Area]));

    { The service already painted the overlay for us; using it means the demo
      shows exactly what the protocol claims, and the local composer is only the
      fallback when the artifact is missing. }
    ai := job.Find_Artifact('overlay.png');
    if ai >= 0 then
      composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
    if (composed = nil) and (FSource <> nil) then
      composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

    ai := job.Find_Semantic;
    if ai >= 0 then
    begin
      sem := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
      if sem <> nil then
        Log(Format('  semantic artifact: %dx%d (%d bytes)', [sem.Width,
          sem.Height, Length(job.Artifacts[ai].Data)]))
      else
        Log('  semantic artifact could not be decoded: ' + err);
    end
    else if FRequest_Prompt.Want_Semantic then
      Log('  semantic artifact missing although it was requested');
  end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Semantic := sem;
  FWorker_Done := True;
end;

procedure T317RichPresenceForm.Apply_Result;
var
  n: Integer;
begin
  FBusy := False;
  FApplied := True;

  if FWorker_Preview <> nil then
  begin
    if FPreview <> nil then
      FreeAndNil(FPreview);
    FPreview := FWorker_Preview;
    FWorker_Preview := nil;
  end;
  if FWorker_Semantic <> nil then
  begin
    if FSemantic <> nil then
      FreeAndNil(FSemantic);
    FSemantic := FWorker_Semantic;
    FWorker_Semantic := nil;
  end;

  if not FWorker_Job.Ok then
  begin
    lblPresence.Caption := 'Presence: 推理失败';
    Set_Status('segment failed: ' + FWorker_Job.Error_);
    glResult.InvalidateGL;
    glSemantic.InvalidateGL;
    Exit;
  end;

  lblPresence.Caption := Presence_Text(FWorker_Job.Presence);
  n := Length(FWorker_Job.Detections);
  { Presence and instance count are two different answers: a concept can be
    present while the threshold keeps no mask at all, and saying so out loud is
    the point of this page. }
  if (n = 0) and (FWorker_Job.Presence >= 0.5) then
    Set_Status(Format('%d instances - present but below the threshold (%d ms)',
      [n, FWorker_Elapsed_Ms]))
  else
    Set_Status(Format('%d instances, %d ms', [n, FWorker_Elapsed_Ms]));

  try
    if FPreview <> nil then
    begin
      FPreview.SaveToPNGFile(FOut_Path);
      Log('overlay saved: ' + ExtractFileName(FOut_Path));
    end;
    if FSemantic <> nil then
    begin
      FSemantic.SaveToPNGFile(FSem_Path);
      Log('semantic map saved: ' + ExtractFileName(FSem_Path));
    end;
  except
    on e: Exception do
      Log('saving the products failed: ' + e.Message);
  end;

  glOriginal.InvalidateGL;
  glResult.InvalidateGL;
  glSemantic.InvalidateGL;
end;

procedure T317RichPresenceForm.BtnClearClick(Sender: TObject);
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSemantic <> nil then
    FreeAndNil(FSemantic);
  lblPresence.Caption := 'Presence: 等待推理';
  Set_Status('results cleared');
  glResult.InvalidateGL;
  glSemantic.InvalidateGL;
  Log('results cleared');
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T317RichPresenceForm.OriginalRender(Sender: TObject);
begin
  Sam3PaintRaster(glOriginal.Engine, FSource, glOriginal.Engine.ScreenRect,
    FBackdrop);
end;

procedure T317RichPresenceForm.ResultRender(Sender: TObject);
begin
  Sam3PaintRaster(glResult.Engine, FPreview, glResult.Engine.ScreenRect,
    FBackdrop);
end;

procedure T317RichPresenceForm.SemanticRender(Sender: TObject);
begin
  Sam3PaintRaster(glSemantic.Engine, FSemantic, glSemantic.Engine.ScreenRect,
    FBackdrop);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T317RichPresenceForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  { First tick, after the window manager laid the form out: log every control
    and prove that the anchors move the children on a resize. }
  if not FAudit_Done then
  begin
    FAudit_Done := True;
    Sam3AuditLayout(Self, 'window', FLog);
    Sam3AuditResize(Self, 'window', FLog);
  end;
  FLog.DrainTo(memoLog);

  if FWorker_Done and (not FApplied) then
    Apply_Result;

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
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
  begin
    Set_Status('service ready - press [Run]');
    if FAuto then
    begin
      FAuto_Queued := True;
      Log('auto: queueing the rich prompt');
      Start_Run;
    end;
  end;

  if FAuto and FApplied and (not FFinished) and (not FHold) then
  begin
    FFinished := True;
    FExit_At := GetTickCount64 + 1500;
    Log('auto: result applied, closing soon');
  end;

  if FExit_At > 0 then
  begin
    if GetTickCount64 >= FExit_At then
      Close
    else
      Invalidate;
  end;
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
