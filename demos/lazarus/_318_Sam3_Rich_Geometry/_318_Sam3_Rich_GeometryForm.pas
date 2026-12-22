unit _318_Sam3_Rich_GeometryForm;

{ ******************************************************************************
  Demo _318 (Lazarus / FPC port) - rich prompt: geometry combinations and
  session reuse.

  Ported from the Delphi demo tree\_318_Sam3_Rich_Geometry (Delphi 13 / FMX).

  Every button here stands for one prompt layout the legacy text API could not
  send in a single request:

    * single point                 - the classic point prompt, new entry point
    * positive point + negative    - exclusion without a second round trip
    * single box                   - box prompt through the pooled branch
    * positive box + negative box  - two boxes in one sequence
    * text + box                   - text and geometry concatenated in one run
    * session x3                   - the image encoder runs once, three words
                                     reuse the cached vision feature

  Geometry travels as normalized cx,cy,w,h exactly like the wire protocol, so
  what is drawn on the photo is what the service receives.  The left pane is the
  photo plus the markers of the prompt that was actually sent (green = positive,
  red = negative), rebuilt before the request leaves the process, so a human can
  see the question while the model is still answering.

  What changed for the port, and why
    * the two TPaintBox panes became TDrawEngine_OpenGL surfaces in the .lfm;
      the marker overlay is composed on a cloned raster and handed to the same
      engine, so marker pixels and photo pixels cannot drift apart;
    * FMX's TDrawEngineInterface_FMX pair is gone: each surface owns its engine
      and renders through its OnRender event;
    * TStopwatch does not exist on FPC, so every timing is GetTickCount64;
    * TFile.ReadAllBytes became Sam3ReadFileBytes (Sam3Port.Kit);
    * the run log, the exe-relative file names, the exit screenshot, the service
      launcher and the layout self check come from Sam3Port.Kit and
      Sam3Port.Audit, exactly like _310 ... _317;
    * the session stays open when the three words are done, because that is what
      upstream does and the service keeps the cache until it exits; the log says
      so instead of pretending the cache was released.

  Command line
    _318_Sam3_Rich_Geometry.exe                  interactive
    _318_Sam3_Rich_Geometry.exe --auto           the point run, then exit
    ... --auto=point|neg|box|twobox|combo|session
    ... --hold                                   keep the window after the run
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Controls, Forms, StdCtrls, ExtCtrls, Graphics,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

type
  T318RichGeometryForm = class(TForm)
    pnlTop: TPanel;
    lblPresence: TLabel;
    lblStatus: TLabel;
    lblTip: TLabel;
    lblSession: TLabel;
    btnPoint: TButton;
    btnNeg: TButton;
    btnBox: TButton;
    btnTwoBox: TButton;
    btnCombo: TButton;
    btnSession: TButton;
    btnClear: TButton;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlSource: TPanel;
    glOriginal: TDrawEngine_OpenGL;
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure FormDestroy(Sender: TObject);
    procedure BtnPointClick(Sender: TObject);
    procedure BtnNegClick(Sender: TObject);
    procedure BtnBoxClick(Sender: TObject);
    procedure BtnTwoBoxClick(Sender: TObject);
    procedure BtnComboClick(Sender: TObject);
    procedure BtnSessionClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure OriginalRender(Sender: TObject);
    procedure ResultRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FLog: TSam3PortLog;
    FClient: TSam3_Client;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    { Photo plus the markers of the queued prompt; rebuilt per run. }
    FSource_View: TMRaster;
    FPreview: TMRaster;

    FMode_Name: string;
    FSession_Mode: Integer;
    FRequest_Image: TBytes;
    FRequest_Prompt: TSam3_Rich_Prompt;
    FView_Prompt: TSam3_Rich_Prompt;
    FView_Valid: Boolean;

    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Note: string;
    FWorker_Done: Boolean;

    FBusy: Boolean;
    FBooted: Boolean;
    FBoot_Started: Boolean;
    FBoot_Error: string;
    FApplied: Boolean;
    FAudit_Done: Boolean;

    FAuto: Boolean;
    FAuto_Mode: string;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FHold: Boolean;
    FExit_At: UInt64;

    FShot_Path: string;
    FOut_Path: string;
    FImage_Path: string;
    FService_Log_Path: string;

    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    function Prompt_Point: TSam3_Rich_Prompt;
    function Prompt_Neg: TSam3_Rich_Prompt;
    function Prompt_Box: TSam3_Rich_Prompt;
    function Prompt_TwoBox: TSam3_Rich_Prompt;
    function Prompt_Combo: TSam3_Rich_Prompt;
    procedure Queue_Prompt(const AMode: string);
    procedure Start_Run(const AMode: string; const APrompt: TSam3_Rich_Prompt;
      ASession_Mode, ASession_ID: Integer);
    procedure Run_Worker;
    procedure Run_Session_Worker;
    procedure Apply_Result;
    procedure Rebuild_Source_View;
    procedure Dispose_Products;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3RichGeometryForm: T318RichGeometryForm;

implementation

{$R *.lfm}

const
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 15000;
  { Session demo opens the cache on the first word and reuses it afterwards. }
  C_Session_Words: array [0 .. 2] of string = ('person', 'dog', 'traffic light');
  { Marker colours: green says "this is the thing", red says "not that". }
  C_Pos_Color: TRColor = $FF4CAF50;
  C_Neg_Color: TRColor = $FFF44336;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T318RichGeometryForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T318RichGeometryForm.FormCreate(Sender: TObject);
begin
  FShot_Path := Sam3SideFile('_screen.png');
  FOut_Path := Sam3SideFile('_out.png');
  FImage_Path := Sam3SideFile('_data.jpg');
  FService_Log_Path := Sam3SideFile('_service.log');
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));

  FAuto := HasCmd('--auto') or (CmdValue('--auto', '') <> '');
  FHold := HasCmd('--hold');
  FAuto_Mode := LowerCase(Trim(CmdValue('--auto', 'point')));
  if FAuto_Mode = '' then
    FAuto_Mode := 'point';

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glOriginal.OnRender := @OriginalRender;
  glResult.OnRender := @ResultRender;

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_318_rich_client');
  lblSession.Caption := '会话: 未开启';

  Log('=== demo _318  SAM3 rich geometry ===');
  Log('Purpose: six prompt layouts in one window - point, positive+negative ' +
    'point, box, positive+negative box, text+box and three words over one ' +
    'cached vision feature. Geometry is sent as normalized cx,cy,w,h, so the ' +
    'markers on the photo are literally the request.');
  Log('How to use: press one of the six buttons. The left pane shows the ' +
    'prompt, the right pane shows the answer, the line above them reads the ' +
    'presence value back.');
  Log('program dir : ' + Sam3ExeDir);
  Log('service exe : ' + Sam3_Service_Exe_Path);
  Log('auto mode   : ' + BoolWord(FAuto) + ' (' + FAuto_Mode + ')');
  { Runtime caption check: the .lfm text has to reach the controls as UTF-16. }
  Log('ui text: ' + Caption + ' | ' + btnPoint.Caption + ' | ' +
    btnSession.Caption + ' | ' + lblTip.Caption);

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T318RichGeometryForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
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

procedure T318RichGeometryForm.FormDestroy(Sender: TObject);
begin
  EnginePool.Clear;
  Dispose_Products;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FLog <> nil then
    FreeAndNil(FLog);
end;

procedure T318RichGeometryForm.Dispose_Products;
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  if FSource <> nil then
    FreeAndNil(FSource);
  if FBackdrop <> nil then
    FreeAndNil(FBackdrop);
end;

procedure T318RichGeometryForm.Save_Exit_Files;
var
  detail: string;
begin
  Log(Format('gl surfaces: left=%d/%d  right=%d/%d (drawcalls/glerror)',
    [glOriginal.GLInterface.DrawCallCount, glOriginal.GLInterface.LastGLError,
    glResult.GLInterface.DrawCallCount, glResult.GLInterface.LastGLError]));
  if Sam3CaptureForm(Self, FShot_Path, detail) then
    Log('screenshot saved: ' + ExtractFileName(FShot_Path) + ' (' + detail + ')')
  else
    Log('screenshot failed: ' + detail);
  Log('=== demo _318 done ===');
end;

procedure T318RichGeometryForm.Load_Source_Image;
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
  FView_Valid := False;
  Rebuild_Source_View;
  Set_Status('photo loaded - pick a prompt layout');
end;

{ --------------------------------------------------------------------------
  prompt layouts, all coordinates normalized to the source image
  -------------------------------------------------------------------------- }
function T318RichGeometryForm.Prompt_Point: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  SetLength(Result.Points_XY, 2);
  SetLength(Result.Point_Labels, 1);
  Result.Points_XY[0] := 0.50;
  Result.Points_XY[1] := 0.55;
  Result.Point_Labels[0] := 1;
  { Point prompts are permissive by design (hundreds of proposals), so the
    answer is trimmed to the best few instances. }
  Result.Max_Keep := 6;
end;

function T318RichGeometryForm.Prompt_Neg: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  SetLength(Result.Points_XY, 4);
  SetLength(Result.Point_Labels, 2);
  { Positive on the subject, negative on the background patch beside it. }
  Result.Points_XY[0] := 0.42;
  Result.Points_XY[1] := 0.55;
  Result.Points_XY[2] := 0.66;
  Result.Points_XY[3] := 0.28;
  Result.Point_Labels[0] := 1;
  Result.Point_Labels[1] := 0;
  Result.Max_Keep := 6;
end;

function T318RichGeometryForm.Prompt_Box: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  SetLength(Result.Boxes_CXCYWH, 4);
  SetLength(Result.Box_Labels, 1);
  Result.Boxes_CXCYWH[0] := 0.50;
  Result.Boxes_CXCYWH[1] := 0.60;
  Result.Boxes_CXCYWH[2] := 0.34;
  Result.Boxes_CXCYWH[3] := 0.58;
  Result.Box_Labels[0] := 1;
  Result.Max_Keep := 5;
end;

function T318RichGeometryForm.Prompt_TwoBox: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  SetLength(Result.Boxes_CXCYWH, 8);
  SetLength(Result.Box_Labels, 2);
  { Positive around the subject, negative over the empty background on the
    right so the mask is pushed away from it in the same decoder pass. }
  Result.Boxes_CXCYWH[0] := 0.35;
  Result.Boxes_CXCYWH[1] := 0.62;
  Result.Boxes_CXCYWH[2] := 0.24;
  Result.Boxes_CXCYWH[3] := 0.50;
  Result.Box_Labels[0] := 1;
  Result.Boxes_CXCYWH[4] := 0.78;
  Result.Boxes_CXCYWH[5] := 0.40;
  Result.Boxes_CXCYWH[6] := 0.18;
  Result.Boxes_CXCYWH[7] := 0.36;
  Result.Box_Labels[1] := 0;
end;

function T318RichGeometryForm.Prompt_Combo: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  Result.Text := 'person';
  Result.Max_Keep := 5;
  SetLength(Result.Boxes_CXCYWH, 4);
  SetLength(Result.Box_Labels, 1);
  Result.Boxes_CXCYWH[0] := 0.50;
  Result.Boxes_CXCYWH[1] := 0.60;
  Result.Boxes_CXCYWH[2] := 0.34;
  Result.Boxes_CXCYWH[3] := 0.58;
  Result.Box_Labels[0] := 1;
end;

procedure T318RichGeometryForm.Queue_Prompt(const AMode: string);
var
  p: TSam3_Rich_Prompt;
begin
  if SameText(AMode, 'point') then
    p := Prompt_Point
  else if SameText(AMode, 'neg') then
    p := Prompt_Neg
  else if SameText(AMode, 'box') then
    p := Prompt_Box
  else if SameText(AMode, 'twobox') then
    p := Prompt_TwoBox
  else if SameText(AMode, 'combo') then
    p := Prompt_Combo
  else
    p := Sam3_Default_Rich_Prompt;

  if SameText(AMode, 'session') then
  begin
    { The session path is driven by Run_Session_Worker, one word at a time; the
      photo shows no markers because three different concepts follow. }
    FView_Valid := False;
    Rebuild_Source_View;
    Start_Run('session', Sam3_Default_Rich_Prompt, C_Sam3_Session_Open, 0);
    Exit;
  end;

  { Show the markers of the queued prompt while the model is still working. }
  FView_Prompt := p;
  FView_Valid := True;
  Rebuild_Source_View;
  Start_Run(AMode, p, C_Sam3_Session_None, 0);
end;

{ --------------------------------------------------------------------------
  boot
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('connecting to the SAM3 service...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T318RichGeometryForm.Boot_Worker;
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
procedure T318RichGeometryForm.Start_Run(const AMode: string;
  const APrompt: TSam3_Rich_Prompt; ASession_Mode, ASession_ID: Integer);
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

  { The client wants the exact bytes of the request image. }
  FRequest_Image := Sam3ReadFileBytes(FImage_Path);
  if Length(FRequest_Image) = 0 then
  begin
    Log('reading the photo failed');
    Set_Status('reading the photo failed');
    Exit;
  end;

  FMode_Name := AMode;
  FSession_Mode := ASession_Mode;
  FRequest_Prompt := APrompt;
  FRequest_Prompt.Session_Mode := ASession_Mode;
  FRequest_Prompt.Session_ID := ASession_ID;
  FWorker_Note := '';

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  FWorker_Job.Error_ := '';
  FWorker_Job.Detections := nil;
  FWorker_Job.Artifacts := nil;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  Set_Status(Format('segmenting [%s] ...', [AMode]));
  Log(Format('rich: mode=%s text="%s" points=%d boxes=%d session=%d/%d',
    [AMode, APrompt.Text, Length(APrompt.Points_XY) div 2,
     Length(APrompt.Boxes_CXCYWH) div 4, ASession_Mode, ASession_ID]));

  if SameText(AMode, 'session') then
    TCompute.RunM_NP(@Run_Session_Worker)
  else
    TCompute.RunM_NP(@Run_Worker);
end;

procedure T318RichGeometryForm.Run_Worker;
var
  job: TSam3_Job;
  ok: Boolean;
  i, ai: Integer;
  err: string;
  t0: UInt64;
  composed: TMRaster;
begin
  composed := nil;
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
    Log(Format('rich done: presence=%.4f instances=%d wall=%d ms (infer=%d)',
      [job.Presence, Length(job.Detections), FWorker_Elapsed_Ms, job.Infer_MS]));
    for i := 0 to Length(job.Detections) - 1 do
      Log(Format('  instance[%d] score=%.4f area=%d', [i,
        job.Detections[i].Score, job.Detections[i].Mask_Area]));
    ai := job.Find_Artifact('overlay.png');
    if ai >= 0 then
      composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
    if (composed = nil) and (FSource <> nil) then
      composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);
  end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

{ Runs the three words one after another on the same cached vision feature.
  The first call opens the session, the rest pass its id back; per word timing
  and the cached flag prove whether the encoder was skipped. }
procedure T318RichGeometryForm.Run_Session_Worker;
var
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  ok: Boolean;
  i, ai, sid: Integer;
  err: string;
  composed: TMRaster;
  last_job: TSam3_Job;
  last_ok: Boolean;
  t0: UInt64;
  ms: Int64;
  fail_text: string;
begin
  composed := nil;
  err := '';
  last_ok := False;
  sid := 0;
  last_job.Ok := False;
  last_job.Detections := nil;
  last_job.Artifacts := nil;
  FWorker_Elapsed_Ms := 0;

  for i := Low(C_Session_Words) to High(C_Session_Words) do
  begin
    p := Sam3_Default_Rich_Prompt;
    p.Text := C_Session_Words[i];
    { First word creates the cache, the next ones hand the id back so the
      service can skip the vision encoder and report cached=True. }
    p.Session_Mode := C_Sam3_Session_Open;
    p.Session_ID := sid;

    t0 := GetTickCount64;
    ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
      C_Artifact_Wait, job);
    ms := Int64(GetTickCount64 - t0);
    Inc(FWorker_Elapsed_Ms, ms);

    if (not ok) or (not job.Ok) then
    begin
      if ok then
        fail_text := job.Error_
      else
        fail_text := FClient.Last_Error;
      Log(Format('session[%d] "%s" failed: %s', [i, C_Session_Words[i],
        fail_text]));
      Continue;
    end;

    if sid = 0 then
      sid := job.Session_ID;
    Log(Format('session[%d] "%s" presence=%.4f instances=%d wall=%d ms ' +
      '(infer=%d cached=%s id=%d)', [i, C_Session_Words[i], job.Presence,
      Length(job.Detections), ms, job.Infer_MS, BoolWord(job.Cached),
      job.Session_ID]));

    last_ok := True;
    last_job := job;
    FWorker_Note := Format('会话 id=%d 最后一词=%s', [sid, C_Session_Words[i]]);
  end;

  if last_ok then
  begin
    ai := last_job.Find_Artifact('overlay.png');
    if ai >= 0 then
      composed := Sam3_Raster_From_Bytes(last_job.Artifacts[ai].Data, err);
    if (composed = nil) and (FSource <> nil) then
      composed := Sam3_Compose_Preview(FSource, last_job,
        C_Sam3_Default_Compose);
    Log('session stays open in the service until it exits (upstream behaviour)');
  end
  else
    FWorker_Note := '会话: 三词全部失败';

  FWorker_Job := last_job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T318RichGeometryForm.Apply_Result;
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

  if not FWorker_Job.Ok then
  begin
    lblPresence.Caption := 'Presence: 推理失败';
    Set_Status('segment failed: ' + FWorker_Job.Error_);
    glResult.InvalidateGL;
    Exit;
  end;

  if FWorker_Job.Presence >= 0.5 then
    lblPresence.Caption := Format('Presence = %.4f  ->  画面中存在该目标',
      [FWorker_Job.Presence])
  else
    lblPresence.Caption := Format('Presence = %.4f  ->  画面中没有该目标',
      [FWorker_Job.Presence]);
  if FWorker_Note <> '' then
    lblSession.Caption := FWorker_Note
  else if FWorker_Job.Session_ID > 0 then
    lblSession.Caption := Format('会话: id=%d cached=%s',
      [FWorker_Job.Session_ID, BoolWord(FWorker_Job.Cached)]);

  n := Length(FWorker_Job.Detections);
  Set_Status(Format('[%s] %d instances, %d ms', [FMode_Name, n,
    FWorker_Elapsed_Ms]));

  try
    if FPreview <> nil then
    begin
      FPreview.SaveToPNGFile(FOut_Path);
      Log('overlay saved: ' + ExtractFileName(FOut_Path));
    end;
  except
    on e: Exception do
      Log('saving the overlay failed: ' + e.Message);
  end;

  glResult.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  prompt preview on the source photo
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.Rebuild_Source_View;
var
  cx, cy, w, h: Single;
  x1, y1, x2, y2, i: Integer;
begin
  if FSource = nil then
    Exit;
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
  { Clone, never paint on the photo itself: the markers change per run and the
    original has to survive for the next prompt. }
  FSource_View := FSource.Clone;
  if FSource_View = nil then
    Exit;

  if FView_Valid then
  begin
    { Point markers first, then boxes, so a combo prompt shows both. }
    i := 0;
    while i + 1 < Length(FView_Prompt.Points_XY) do
    begin
      x1 := Round(FView_Prompt.Points_XY[i] * FSource.Width);
      y1 := Round(FView_Prompt.Points_XY[i + 1] * FSource.Height);
      if (i div 2 < Length(FView_Prompt.Point_Labels)) and
        (FView_Prompt.Point_Labels[i div 2] = 0) then
        Sam3_Draw_Box(FSource_View, x1 - 8, y1 - 8, x1 + 8, y1 + 8,
          C_Neg_Color, 2)
      else
        Sam3_Draw_Box(FSource_View, x1 - 8, y1 - 8, x1 + 8, y1 + 8,
          C_Pos_Color, 2);
      Inc(i, 2);
    end;

    i := 0;
    while i + 3 < Length(FView_Prompt.Boxes_CXCYWH) do
    begin
      cx := FView_Prompt.Boxes_CXCYWH[i] * FSource.Width;
      cy := FView_Prompt.Boxes_CXCYWH[i + 1] * FSource.Height;
      w := FView_Prompt.Boxes_CXCYWH[i + 2] * FSource.Width;
      h := FView_Prompt.Boxes_CXCYWH[i + 3] * FSource.Height;
      x1 := Round(cx - w / 2);
      y1 := Round(cy - h / 2);
      x2 := Round(cx + w / 2);
      y2 := Round(cy + h / 2);
      if (i div 4 < Length(FView_Prompt.Box_Labels)) and
        (FView_Prompt.Box_Labels[i div 4] = 0) then
        Sam3_Draw_Box(FSource_View, x1, y1, x2, y2, C_Neg_Color, 2)
      else
        Sam3_Draw_Box(FSource_View, x1, y1, x2, y2, C_Pos_Color, 2);
      Inc(i, 4);
    end;
  end;
  glOriginal.InvalidateGL;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.OriginalRender(Sender: TObject);
begin
  if FSource_View <> nil then
    Sam3PaintRaster(glOriginal.Engine, FSource_View,
      glOriginal.Engine.ScreenRect, FBackdrop)
  else
    Sam3PaintRaster(glOriginal.Engine, FSource, glOriginal.Engine.ScreenRect,
      FBackdrop);
end;

procedure T318RichGeometryForm.ResultRender(Sender: TObject);
begin
  Sam3PaintRaster(glResult.Engine, FPreview, glResult.Engine.ScreenRect,
    FBackdrop);
end;

{ --------------------------------------------------------------------------
  buttons
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.BtnPointClick(Sender: TObject);
begin
  Queue_Prompt('point');
end;

procedure T318RichGeometryForm.BtnNegClick(Sender: TObject);
begin
  Queue_Prompt('neg');
end;

procedure T318RichGeometryForm.BtnBoxClick(Sender: TObject);
begin
  Queue_Prompt('box');
end;

procedure T318RichGeometryForm.BtnTwoBoxClick(Sender: TObject);
begin
  Queue_Prompt('twobox');
end;

procedure T318RichGeometryForm.BtnComboClick(Sender: TObject);
begin
  Queue_Prompt('combo');
end;

procedure T318RichGeometryForm.BtnSessionClick(Sender: TObject);
begin
  Queue_Prompt('session');
end;

procedure T318RichGeometryForm.BtnClearClick(Sender: TObject);
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  FView_Valid := False;
  FView_Prompt := Sam3_Default_Rich_Prompt;
  lblPresence.Caption := 'Presence: 等待推理';
  Rebuild_Source_View;
  glResult.InvalidateGL;
  Set_Status('results cleared');
  Log('results cleared');
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T318RichGeometryForm.Timer1Timer(Sender: TObject);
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
    Set_Status('service ready - pick a prompt layout');
    if FAuto then
    begin
      FAuto_Queued := True;
      Log('auto: queueing ' + FAuto_Mode + ' prompt');
      Queue_Prompt(FAuto_Mode);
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
