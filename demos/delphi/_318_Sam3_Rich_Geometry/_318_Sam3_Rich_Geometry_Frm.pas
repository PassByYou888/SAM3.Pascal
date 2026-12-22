unit _318_Sam3_Rich_Geometry_Frm;

{ ******************************************************************************
  Demo _318 - SAM3 rich prompt: geometry combinations and session reuse.

  Every button here stands for one prompt layout the legacy API could not send
  in a single request:

    * single point                 - the classic point prompt, new entry point
    * positive point + negative    - exclusion without a second round trip
    * single box                   - box prompt through the pooled branch
    * positive box + negative box  - two boxes in one sequence
    * text + box                   - text and geometry concatenated in one run
    * session x3                   - the image encoder runs once, three words
                                     reuse the cached vision feature

  Geometry travels as normalized cx,cy,w,h exactly like the wire protocol, so
  what is drawn on the photo is what the service receives. Labels are Chinese,
  source comments stay English.

  Command line:
    _318_Sam3_Rich_Geometry.exe            interactive
    _318_Sam3_Rich_Geometry.exe --auto     point run, then close
    _318_Sam3_Rich_Geometry.exe --auto=box
    _318_Sam3_Rich_Geometry.exe --auto=neg
    _318_Sam3_Rich_Geometry.exe --auto=twobox
    _318_Sam3_Rich_Geometry.exe --auto=combo
    _318_Sam3_Rich_Geometry.exe --auto=session
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation, FMX.Edit,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.FMX, Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime;

type
  T_318_Sam3_Rich_Geometry_Form = class(TForm)
    PanelTop: TPanel;
    BtnPoint: TButton;
    BtnNeg: TButton;
    BtnBox: TButton;
    BtnTwoBox: TButton;
    BtnCombo: TButton;
    BtnSession: TButton;
    BtnClear: TButton;
    LblPresence: TLabel;
    LblStatus: TLabel;
    LblTip: TLabel;
    LblSession: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxOriginal: TPaintBox;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnPointClick(Sender: TObject);
    procedure BtnNegClick(Sender: TObject);
    procedure BtnBoxClick(Sender: TObject);
    procedure BtnTwoBoxClick(Sender: TObject);
    procedure BtnComboClick(Sender: TObject);
    procedure BtnSessionClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FOut_Path: string;
    FImage_Path: string;

    FClient: TSam3_Client;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FSource_View: TMRaster;
    FPreview: TMRaster;

    FBusy: Boolean;
    FBooted: Boolean;
    FBoot_Started: Boolean;
    FBoot_Error: string;
    FReady_Shown: Boolean;
    FAuto: Boolean;
    FAuto_Mode: string;
    FAuto_Queued: Boolean;
    FExit_At: UInt64;
    FHold: Boolean;
    FFinished: Boolean;

    FMode_Name: string;
    FSession_Mode: Integer;
    FSession_ID: Integer;
    FRequest_Image: TBytes;
    FRequest_Prompt: TSam3_Rich_Prompt;
    FView_Prompt: TSam3_Rich_Prompt;
    FView_Valid: Boolean;

    FWorker_Job: TSam3_Job;
    FWorker_Preview: TMRaster;
    FWorker_Elapsed_Ms: Int64;
    FWorker_Note: string;
    FWorker_Done: Boolean;
    FApplied: Boolean;

    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run(const Mode_Name: string; const Prompt: TSam3_Rich_Prompt;
      Session_Mode, Session_ID: Integer);
    procedure Run_Worker;
    procedure Run_Session_Worker;
    procedure Apply_Result;
    procedure Rebuild_Source_View;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    function Prompt_Point: TSam3_Rich_Prompt;
    function Prompt_Neg: TSam3_Rich_Prompt;
    function Prompt_Box: TSam3_Rich_Prompt;
    function Prompt_TwoBox: TSam3_Rich_Prompt;
    function Prompt_Combo: TSam3_Rich_Prompt;
    procedure Queue_Prompt(const Mode_Name: string);
  public
  end;

var
  _318_Sam3_Rich_Geometry_Form: T_318_Sam3_Rich_Geometry_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_318_Sam3_Rich_Geometry_data.jpg';
  C_Out_File = '_318_Sam3_Rich_Geometry_out.png';
  C_Log_File = '_318_Sam3_Rich_Geometry_run.log';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 15000;
  { Session demo opens the cache on the first word and reuses it afterwards. }
  C_Session_Words: array [0 .. 2] of string = ('person', 'dog', 'traffic light');

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.Log(const S: string);
var
  line: string;
begin
  line := FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S;
  FLog_Lock.Enter;
  try
    if FLog_Buffer.Count < 4000 then
      FLog_Buffer.Add(line);
    FLog_File.Add(line);
    try
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_318_Sam3_Rich_Geometry_Form.Flush_Log_To_Memo;
var
  i: Integer;
begin
  if FLog_Buffer.Count = 0 then
    Exit;
  FLog_Lock.Enter;
  try
    MemoLog.BeginUpdate;
    try
      for i := 0 to FLog_Buffer.Count - 1 do
        MemoLog.Lines.Add(FLog_Buffer[i]);
      FLog_Buffer.Clear;
      while MemoLog.Lines.Count > 800 do
        MemoLog.Lines.Delete(0);
    finally
      MemoLog.EndUpdate;
    end;
  finally
    FLog_Lock.Leave;
  end;
  MemoLog.GoToTextEnd;
end;

procedure T_318_Sam3_Rich_Geometry_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  prompt layouts, all coordinates normalized to the source image
  -------------------------------------------------------------------------- }
function T_318_Sam3_Rich_Geometry_Form.Prompt_Point: TSam3_Rich_Prompt;
begin
  Result := Sam3_Default_Rich_Prompt;
  SetLength(Result.Points_XY, 2);
  SetLength(Result.Point_Labels, 1);
  Result.Points_XY[0] := 0.50;
  Result.Points_XY[1] := 0.55;
  Result.Point_Labels[0] := 1;
  { Point prompts are permissive by design (hundreds of proposals), so the
    demo trims the answer to the best few instances. }
  Result.Max_Keep := 6;
end;

function T_318_Sam3_Rich_Geometry_Form.Prompt_Neg: TSam3_Rich_Prompt;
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

function T_318_Sam3_Rich_Geometry_Form.Prompt_Box: TSam3_Rich_Prompt;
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

function T_318_Sam3_Rich_Geometry_Form.Prompt_TwoBox: TSam3_Rich_Prompt;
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

function T_318_Sam3_Rich_Geometry_Form.Prompt_Combo: TSam3_Rich_Prompt;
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

procedure T_318_Sam3_Rich_Geometry_Form.Queue_Prompt(const Mode_Name: string);
var
  p: TSam3_Rich_Prompt;
begin
  if SameText(Mode_Name, 'point') then
    p := Prompt_Point
  else if SameText(Mode_Name, 'neg') then
    p := Prompt_Neg
  else if SameText(Mode_Name, 'box') then
    p := Prompt_Box
  else if SameText(Mode_Name, 'twobox') then
    p := Prompt_TwoBox
  else
    p := Prompt_Combo;

  FSession_Mode := C_Sam3_Session_None;
  FSession_ID := 0;
  if SameText(Mode_Name, 'session') then
    begin
      { The session path is driven by Run_Session_Worker, one word at a time. }
      FView_Valid := False;
      Rebuild_Source_View;
      Start_Run('session', Sam3_Default_Rich_Prompt, C_Sam3_Session_Open, 0);
      Exit;
    end;

  { Show the markers of the queued prompt while the model is still working. }
  FView_Prompt := p;
  FView_Valid := True;
  Rebuild_Source_View;
  Start_Run(Mode_Name, p, C_Sam3_Session_None, 0);
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FOut_Path := Demo_Dir + C_Out_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Mode := 'point';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if SameText(arg, '--hold') then
        FHold := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAuto_Mode := LowerCase(Copy(arg, 8, MaxInt));
        end;
    end;

  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_318_rich_client');

  Log('=== 演示 _318  SAM3 富提示（几何 / 会话复用）===');

  Log('演示作用：富提示六种组合（单点 / 正负点 / 单框 / 正负框 / 文本+框 / 会话连跑），说明如何用几何约束把掩膜「推」到想要的位置。');

  Log('操作：按钮逐个点，或 --auto=point|neg|box|twobox|combo|session 无人值守跑。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式   : ' + BoolToStr(FAuto, True) + ' (' + FAuto_Mode + ')');
  { Runtime caption check: proves the .fmx text reached the controls as UTF-16. }
  Log('界面: ' + Caption + ' | ' + BtnPoint.Text + ' | ' + BtnSession.Text + ' | ' + LblTip.Text);
  LblSession.Text := '会话: 未开启';

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_318_Sam3_Rich_Geometry_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  DisposeObject([FDraw_Left, FDraw_Right, FBackdrop, FSource, FSource_View,
    FPreview]);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
end;

procedure T_318_Sam3_Rich_Geometry_Form.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
    begin
      Log('素材图读取失败: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(FImage_Path));
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  FView_Valid := False;
  Rebuild_Source_View;
  Set_Status('图片已载入 - 选择一个提示组合');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnClearClick(Sender: TObject);
begin
  if FPreview <> nil then
    FreeAndNil(FPreview);
  FView_Valid := False;
  FView_Prompt := Sam3_Default_Rich_Prompt;
  LblPresence.Text := 'Presence: 等待推理';
  Rebuild_Source_View;
  BoxResult.Repaint;
  Set_Status('已清空结果');
  Log('结果已清空');
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_318_Sam3_Rich_Geometry_Form.Boot_Worker;
var
  err: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('探测: 端点 ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, err) then
    begin
      FBooted := True;
      Log('探测: ' + Sam3_Boot_Note);
      Log(Format('探测: 就绪，用时 %d ms', [GetTickCount64 - t0]));
    end
  else
    begin
      FBoot_Error := err;
      Log('探测失败: ' + err);
    end;
end;

procedure T_318_Sam3_Rich_Geometry_Form.Start_Run(const Mode_Name: string;
  const Prompt: TSam3_Rich_Prompt; Session_Mode, Session_ID: Integer);
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务不可用: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  if FSource = nil then
    Exit;

  try
    FRequest_Image := TFile.ReadAllBytes(FImage_Path);
  except
    on e: Exception do
      begin
        Log('读取素材图失败: ' + e.Message);
        Set_Status('读取素材图失败');
        Exit;
      end;
  end;

  FMode_Name := Mode_Name;
  FSession_Mode := Session_Mode;
  FSession_ID := Session_ID;
  FRequest_Prompt := Prompt;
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

  Set_Status(Format('正在分段 [%s] ...', [Mode_Name]));
  Log(Format('富提示: 模式=%s 文本="%s" 点=%d 框=%d 会话=%d/%d',
    [Mode_Name, Prompt.Text, Length(Prompt.Points_XY) div 2,
     Length(Prompt.Boxes_CXCYWH) div 4, Session_Mode, Session_ID]));

  if SameText(Mode_Name, 'session') then
    TCompute.RunM_NP(Run_Session_Worker)
  else
    TCompute.RunM_NP(Run_Worker);
end;

procedure T_318_Sam3_Rich_Geometry_Form.Run_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i, ai: Integer;
  err: string;
  composed: TMRaster;
begin
  composed := nil;
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Rich(FRequest_Prompt, FRequest_Image,
    C_Infer_Timeout, C_Artifact_Wait, job);
  sw.Stop;
  FWorker_Elapsed_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('富提示传输错误: ' + FClient.Last_Error);
      job.Ok := False;
      job.Error_ := FClient.Last_Error;
    end
  else if not job.Ok then
    Log('富提示服务错误: ' + job.Error_)
  else
    begin
      Log(Format('富提示完成: presence=%.4f 实例=%d 用时 %d ms（推理=%d）',
        [job.Presence, Length(job.Detections), FWorker_Elapsed_Ms, job.Infer_MS]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d', [i, job.Detections[i].Score,
          job.Detections[i].Mask_Area]));
      ai := job.Find_Artifact('overlay.png');
      if ai >= 0 then
        composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);
    end;

  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

{ Runs the three words one after another on the same cached vision feature.
  The first call opens the session, the rest pass its id back; per word timing
  and the cached flag prove whether the encoder was skipped. }
procedure T_318_Sam3_Rich_Geometry_Form.Run_Session_Worker;
var
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  sw: TStopwatch;
  ok: Boolean;
  i, ai, sid: Integer;
  err: string;
  composed: TMRaster;
  last_job: TSam3_Job;
  last_ok: Boolean;
begin
  composed := nil;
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
      if i = 0 then
        p.Session_ID := 0
      else
        p.Session_ID := sid;

      sw := TStopwatch.StartNew;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      sw.Stop;
      Inc(FWorker_Elapsed_Ms, sw.ElapsedMilliseconds);

      if (not ok) or (not job.Ok) then
        begin
          Log(Format('会话[%d] "%s" 失败: %s', [i, C_Session_Words[i],
            IfThen(ok, job.Error_, FClient.Last_Error)]));
          Continue;
        end;

      if sid = 0 then
        sid := job.Session_ID;
      Log(Format('会话[%d] "%s" presence=%.4f 实例=%d 用时 %d ms ' +
        '(infer=%d cached=%s session=%d)',
        [i, C_Session_Words[i], job.Presence, Length(job.Detections),
         sw.ElapsedMilliseconds, job.Infer_MS, BoolToStr(job.Cached, True),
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
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, last_job,
          C_Sam3_Default_Compose);
    end;

  FWorker_Job := last_job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_318_Sam3_Rich_Geometry_Form.Apply_Result;
var
  i: Integer;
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
      LblPresence.Text := 'Presence: 推理失败';
      Set_Status('分段失败: ' + FWorker_Job.Error_);
      BoxResult.Repaint;
      Exit;
    end;

  if FWorker_Job.Presence >= 0.5 then
    LblPresence.Text := Format('Presence = %.4f  ->  画面中存在该目标',
      [FWorker_Job.Presence])
  else
    LblPresence.Text := Format('Presence = %.4f  ->  画面中没有该目标',
      [FWorker_Job.Presence]);
  if FWorker_Note <> '' then
    LblSession.Text := FWorker_Note
  else if FWorker_Job.Session_ID > 0 then
    LblSession.Text := Format('会话: id=%d cached=%s',
      [FWorker_Job.Session_ID, BoolToStr(FWorker_Job.Cached, True)]);

  i := Length(FWorker_Job.Detections);
  Set_Status(Format('[%s] %d 个实例，%d ms', [FMode_Name, i, FWorker_Elapsed_Ms]));

  try
    if FPreview <> nil then
      FPreview.SaveToPNGFile(FOut_Path);
  except
    on e: Exception do
      Log('保存失败: ' + e.Message);
  end;

  BoxResult.Repaint;
end;

{ --------------------------------------------------------------------------
  prompt preview on the source photo
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.Rebuild_Source_View;
var
  cx, cy, w, h: Single;
  x1, y1, x2, y2, i: Integer;
begin
  if FSource = nil then
    Exit;
  if FSource_View <> nil then
    FreeAndNil(FSource_View);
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
              Sam3_RGBA(244, 67, 54, 255), 2)
          else
            Sam3_Draw_Box(FSource_View, x1 - 8, y1 - 8, x1 + 8, y1 + 8,
              Sam3_RGBA(76, 175, 80, 255), 2);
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
            Sam3_Draw_Box(FSource_View, x1, y1, x2, y2,
              Sam3_RGBA(244, 67, 54, 255), 2)
          else
            Sam3_Draw_Box(FSource_View, x1, y1, x2, y2,
              Sam3_RGBA(76, 175, 80, 255), 2);
          Inc(i, 4);
        end;
    end;
  BoxOriginal.Repaint;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster);
var
  d: TDrawEngine;
begin
  Intf.SetSurface(Box.Canvas, Box);
  d := DrawPool(Box, Intf);
  d.ViewOptions := [];
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);
  if (Raster <> nil) and (Raster.Width > 0) and (Raster.Height > 0) then
    d.FitDrawPicture(Raster, Raster.BoundsRectV2, d.ScreenRect, 0, 1.0);
  d.Flush;
end;

procedure T_318_Sam3_Rich_Geometry_Form.BoxOriginalPaint(Sender: TObject);
begin
  Draw_One(BoxOriginal, FDraw_Left, FSource_View);
end;

procedure T_318_Sam3_Rich_Geometry_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw_Right, FPreview);
end;

{ --------------------------------------------------------------------------
  buttons
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.BtnPointClick(Sender: TObject);
begin
  Queue_Prompt('point');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnNegClick(Sender: TObject);
begin
  Queue_Prompt('neg');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnBoxClick(Sender: TObject);
begin
  Queue_Prompt('box');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnTwoBoxClick(Sender: TObject);
begin
  Queue_Prompt('twobox');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnComboClick(Sender: TObject);
begin
  Queue_Prompt('combo');
end;

procedure T_318_Sam3_Rich_Geometry_Form.BtnSessionClick(Sender: TObject);
begin
  Queue_Prompt('session');
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_318_Sam3_Rich_Geometry_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      if not FAuto_Queued then
        begin
          FAuto_Queued := True;
          Set_Status('服务连接失败: ' + FBoot_Error);
          if FAuto then
            FExit_At := GetTickCount64 + 800;
        end;
    end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
    begin
      if not FReady_Shown then
        begin
          FReady_Shown := True;
          Set_Status('服务就绪 - 选择一个提示组合');
        end;
      if FAuto then
        begin
          FAuto_Queued := True;
          FView_Prompt := Sam3_Default_Rich_Prompt;
          FView_Valid := True;
          Log('自动: 排队 ' + FAuto_Mode + ' prompt');
          Queue_Prompt(FAuto_Mode);
          { Draw the markers of the queued prompt while the model works. }
          if not SameText(FAuto_Mode, 'session') then
            begin
              if SameText(FAuto_Mode, 'point') then
                FView_Prompt := Prompt_Point
              else if SameText(FAuto_Mode, 'neg') then
                FView_Prompt := Prompt_Neg
              else if SameText(FAuto_Mode, 'box') then
                FView_Prompt := Prompt_Box
              else if SameText(FAuto_Mode, 'twobox') then
                FView_Prompt := Prompt_TwoBox
              else
                FView_Prompt := Prompt_Combo;
              Rebuild_Source_View;
            end;
        end;
    end;

  if FAuto and FApplied and (not FFinished) and (not FHold) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动: 结果已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

end.
