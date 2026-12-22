unit _320_Sam3_Session_BenchForm;

{ Demo 320 - session reuse benchmark (Lazarus / LCL port).

  What the user sees
    Three prompts run on ONE image session, one after another.  The first call
    pays the vision encoder; calls 2 and 3 send the session id back and the
    service answers cached=True.  Every call is timed end to end around
    Segment_Rich, and the table prints total ms, the service's own infer ms,
    instance count, presence, the cached flag and the speed-up against call 1,
    followed by a 46-cell text bar so the three rows stay comparable.

  Why the bars are 46 cells wide
    They are scaled against the SLOWEST call of the run, not against a fixed
    budget: a run where everything is fast would otherwise show three full bars
    and hide the difference the demo exists to show.

  What the port changed
    * TPaintBox + TDrawEngineInterface_FMX -> TDrawEngine_OpenGL
    * frame timer -> TTimer at 30 Hz
    * TStopwatch -> GetTickCount64
    * the session is closed on purpose (Session_Mode=2, 60 s timeout) so the
      service can drop the encoder cache; demo 318 leaves it open, this one
      shows the other half of the protocol

  Files, all beside the exe:
    _320_Sam3_Session_Bench_data.jpg     in
    _320_Sam3_Session_Bench_last.png     last overlay
    _320_Sam3_Session_Bench_result.json  the three timed calls
    _320_Sam3_Session_Bench_run.log      log
    _320_Sam3_Session_Bench_screen.png   screenshot taken by the program }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_320_Sam3_Session_Bench';
  C_Data_File     = '_320_Sam3_Session_Bench_data.jpg';
  C_Log_File      = '_320_Sam3_Session_Bench_run.log';
  C_Shot_File     = '_320_Sam3_Session_Bench_screen.png';
  C_Json_File     = '_320_Sam3_Session_Bench_result.json';
  C_Out_File      = '_320_Sam3_Session_Bench_last.png';
  C_Service_Log   = '_320_Sam3_Session_Bench_service.log';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 4000;
  C_Bar_Max       = 46;

type
  T320SessionBenchForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
    btnRun: TButton;
    lblStatus: TLabel;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRunClick(Sender: TObject);
    procedure glResultRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoWords: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FWords: TStringList;
    FMs: array [0 .. 2] of Int64;
    FInfer_Ms: array [0 .. 2] of Int64;
    FDet: array [0 .. 2] of Integer;
    FPresence: array [0 .. 2] of Single;
    FCached: array [0 .. 2] of Boolean;
    FRan: array [0 .. 2] of Boolean;
    FSession_ID: Integer;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
    FWorker_Word: string;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Words_From_Edit;
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Bench_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3SessionBenchForm: T320SessionBenchForm;

implementation

{$R *.lfm}

{ Text bar: C_Bar_Max cells for the slowest call of this run, so the three bars
  are always comparable with each other.  At least one cell, so a fast call is
  visible instead of an empty column. }
function Bar_Of(Ms, Max_Ms: Int64): string;
var
  n: Integer;
begin
  if Max_Ms <= 0 then
    Max_Ms := 1;
  n := Round(Ms * C_Bar_Max / Max_Ms);
  if n < 1 then
    n := 1;
  Result := StringOfChar('|', n);
end;

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T320SessionBenchForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T320SessionBenchForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

{ The intro memo doubles as the result table: the same control the FMX demo uses
  for its four-line explanation is where the three timed rows are printed, which
  keeps the eye in one place. }
procedure T320SessionBenchForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：同一张图、同一个会话，连续跑三个提示词，量出第 2、3 个词到底快多少。');
    memoIntro.Lines.Add('操作路径：在「三个提示词」里用英文逗号填 2~3 个词（不足三个会自动补 person）→ 点【开始基准】→ 表格逐词给出客户端/服务端耗时与加速比，左侧是最后一个词的结果图。');
    memoIntro.Lines.Add('原理：第一次调用建立视觉编码缓存并返回 session id；后两次把 id 带回去，服务跳过视觉编码器，日志里 cached=True。');
    memoIntro.Lines.Add('怎么看：左边是最后一个词的结果图；下面表格有每次的客户端总耗时、服务端推理耗时、实例数、presence、是否命中缓存，以及相对第 1 次的加速比。');
    memoIntro.Lines.Add('产物：最后一张叠加图 + 结果 JSON（含三次计时）。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T320SessionBenchForm.Show_Table;
var
  i: Integer;
  maxms: Int64;
  gain: Double;
  rows: TStringList;
begin
  maxms := 1;
  for i := 0 to 2 do
    if FMs[i] > maxms then
      maxms := FMs[i];
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    rows.Add(Format('会话 id=%d，三个提示词连续跑（同一张图）：', [FSession_ID]));
    rows.Add('词                  总耗时   推理   实例  presence  缓存   加速比  ');
    for i := 0 to 2 do
      begin
        if (i = 0) or (FMs[0] <= 0) then
          gain := 1
        else
          gain := FMs[0] / FMs[i];
        { the words are ASCII, so %-18s aligns as long as the header does }
        rows.Add(Format('%-18s %7d %6d %5d %8.4f  %-5s  x%.2f  %s',
          [FWords[i], FMs[i], FInfer_Ms[i], FDet[i], FPresence[i],
           Str_Bool(FCached[i]), gain, Bar_Of(FMs[i], maxms)]));
      end;
    rows.Add('');
    rows.Add('说明：总耗时含 LF 传输与排队；推理耗时是服务端自报。加速比 = 第 1 次总耗时 / 本次总耗时。');

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    { the table goes to the log too: the memo is 4 rows tall in a resized
      window and the log is the file a reader gets afterwards }
    for i := 0 to rows.Count - 1 do
      if rows[i] <> '' then
        Log('table: ' + rows[i]);
  finally
    rows.Free;
  end;
end;

{ Parse the comma separated box.  A word is kept only if it is not empty, and the
  list is padded with 'person' up to three: the demo is a benchmark of three
  calls, so running two would quietly weaken the comparison. }
procedure T320SessionBenchForm.Words_From_Edit;
var
  s, item: string;
  p: Integer;
begin
  FWords.Clear;
  s := Trim(edWords.Text);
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
    if (item <> '') and (FWords.Count < 3) then
      FWords.Add(item);
  until s = '';
  while FWords.Count < 3 do
    FWords.Add('person');
end;

procedure T320SessionBenchForm.FormCreate(Sender: TObject);
var
  i: Integer;
  img_path, svc_log: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _320  SAM3 session reuse benchmark ===');

  FWords := TStringList.Create;
  FAuto := HasCmd('auto');
  FAutoWords := CmdValue('auto', 'person,shirt,swimming pool');
  edWords.Text := FAutoWords;
  Words_From_Edit;

  for i := 0 to 2 do
    begin
      FMs[i] := 0;
      FInfer_Ms[i] := 0;
      FDet[i] := 0;
      FPresence[i] := 0;
      FCached[i] := False;
      FRan[i] := False;
    end;
  FSession_ID := 0;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_320_session_client');

  { the GL surface is a component in the .lfm, so its render event is bound here:
    the event has no published property in this version, and the class has to be
    registered before the .lfm can instantiate it (see initialization below) }
  glResult.OnRender := @glResultRender;

  svc_log := Sam3SideFile('_service.log');
  img_path := Sam3SideFile('_data.jpg');

  Show_Intro;
  Log('role        : three prompts on one session, speed-up measured, not felt');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('words       : ' + FWords.CommaText);
  Log('auto mode   : ' + BoolWord(FAuto));

  if not FileExists(img_path) then
    begin
      Log('source image missing: ' + img_path);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T320SessionBenchForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  { a worker may still be inside a 90 s inference; give it five seconds to notice
    the form is gone, then leave - the service keeps running on purpose }
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('closing demo, busy=' + BoolWord(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWords <> nil then
    FreeAndNil(FWords);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T320SessionBenchForm.Load_Source_Image;
var
  err: string;
  img_path: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  img_path := Sam3SideFile('_data.jpg');
  FSource := Sam3_Raster_From_File(img_path, err);
  if FSource = nil then
    begin
      Log('source image failed: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T320SessionBenchForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T320SessionBenchForm.Boot_Worker;
var
  err: string;
begin
  { Kit boots or launches: the service is 1.8 GB of weights, so a second copy
    would fight for memory and both would be slow }
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, Sam3SideFile('_service.log'),
    60000, FDetail) then
    begin
      FBooted := True;
      Log('probe: ' + FDetail);
    end
  else
    begin
      FBoot_Error := FDetail;
      Log('probe failed: ' + FDetail);
    end;
end;

procedure T320SessionBenchForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T320SessionBenchForm.Start_Run;
var
  i: Integer;
  img_path: string;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在连接，请稍候...');
      Exit;
    end;
  if FSource = nil then
    begin
      Load_Source_Image;
      if FSource = nil then
        Exit;
    end;

  { a human may have edited the three words in the box; parse them again }
  Words_From_Edit;
  img_path := Sam3SideFile('_data.jpg');
  if not FileExists(img_path) then
    begin
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  FRequest_Image := Sam3ReadFileBytes(img_path);
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing');
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Word := '';
  FSession_ID := 0;
  for i := 0 to 2 do
    begin
      FRan[i] := False;
      FCached[i] := False;
      FMs[i] := 0;
      FInfer_Ms[i] := 0;
      FDet[i] := 0;
      FPresence[i] := 0;
    end;

  Set_Status('正在跑三个提示词的会话基准...');
  Log(Format('bench: three words %s / %s / %s on one session',
    [FWords[0], FWords[1], FWords[2]]));
  TCompute.RunM_NP(@Bench_Worker);
end;

{ The benchmark itself.  Note the two timing sources: FMs is measured around the
  call (transport + queue + inference), job.Infer_MS is what the service says it
  spent.  If they diverge the difference is transport, and a stale cache shows up
  as FMs falling while Infer_MS stays flat. }
procedure T320SessionBenchForm.Bench_Worker;
var
  i: Integer;
  p: TSam3_Rich_Prompt;
  job, last: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  composed: TMRaster;
  close_prompt: TSam3_Rich_Prompt;
begin
  composed := nil;
  last.Ok := False;
  for i := 0 to 2 do
    begin
      p := Sam3_Default_Rich_Prompt;
      p.Text := FWords[i];
      p.Max_Keep := 6;
      p.Want_Overlay := True;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := False;
      p.Session_Mode := C_Sam3_Session_Open;
      if (i = 0) or (FSession_ID = 0) then
        p.Session_ID := 0
      else
        p.Session_ID := FSession_ID;

      FWorker_Word := FWords[i];
      t0 := GetTickCount64;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      FMs[i] := Int64(GetTickCount64 - t0);

      FRan[i] := True;
      if not ok then
        begin
          Log(Format('word %d "%s" transport failed: %s', [i + 1, FWords[i],
            FClient.Last_Error]));
          Continue;
        end;
      if not job.Ok then
        begin
          Log(Format('word %d "%s" service error: %s', [i + 1, FWords[i],
            job.Error_]));
          Continue;
        end;

      { the session id only comes back on the first answer; later calls already
        know it }
      if FSession_ID = 0 then
        FSession_ID := job.Session_ID;
      FInfer_Ms[i] := job.Infer_MS;
      FDet[i] := Length(job.Detections);
      FPresence[i] := job.Presence;
      FCached[i] := job.Cached;
      Log(Format('word %d "%s": total=%d ms infer=%d ms det=%d presence=%.4f ' +
        'cached=%s session=%d',
        [i + 1, FWords[i], FMs[i], job.Infer_MS, Length(job.Detections),
         job.Presence, Str_Bool(job.Cached), job.Session_ID]));

      last := job;
      if composed <> nil then
        FreeAndNil(composed);
      if job.Find_Artifact('overlay.png') >= 0 then
        composed := Sam3_Raster_From_Bytes(
          job.Artifacts[job.Find_Artifact('overlay.png')].Data, err);
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);
    end;

  { Close on purpose.  Demo 318 shows a session left open; here the last thing the
    demo does is hand it back, which is what a program that owns a session should
    do before exiting.  60 s and a 1 s artifact wait: the close must not turn into
    a fourth full inference. }
  if (FSession_ID <> 0) and last.Ok then
    begin
      close_prompt := Sam3_Default_Rich_Prompt;
      close_prompt.Text := FWords[2];
      close_prompt.Max_Keep := 1;
      close_prompt.Session_Mode := C_Sam3_Session_Close;
      close_prompt.Session_ID := FSession_ID;
      Log('session close: requesting id=' + IntToStr(FSession_ID));
      if FClient.Segment_Rich(close_prompt, FRequest_Image, 60000, 1000, job) then
        Log('session close: ok id=' + IntToStr(FSession_ID))
      else
        Log('session close: failed, ' + FClient.Last_Error);
    end
  else
    { say so instead of staying quiet: a missing close line in an earlier run is
      what sent me looking for a phantom bug }
    Log(Format('session close: skipped (id=%d last_ok=%s)',
      [FSession_ID, Str_Bool(last.Ok)]));

  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T320SessionBenchForm.glResultRender(Sender: TObject);
var
  d: TDrawEngine;
begin
  d := glResult.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  Sam3PaintRaster(d, FPreview, d.ScreenRect, FBackdrop);
  d.Flush;
end;

procedure T320SessionBenchForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();

  { once, on the first tick: the layout report and the shrink/grow report go into
    the log, which is how a run without a human in front of it proves the window
    still holds together when it is dragged }
  if not FAudit_Done then
    begin
      FAudit_Done := True;
      Sam3AuditLayout(Self, 'window', FLog);
      Sam3AuditResize(Self, 'window', FLog);
    end;

  FLog.DrainTo(memoLog);

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      if not FAuto_Queued then
        begin
          FAuto_Queued := True;
          Set_Status('服务出错: ' + FBoot_Error);
          if FAuto then
            FExit_At := GetTickCount64 + 800;
        end;
    end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
    begin
      Set_Status('服务就绪 - 三个提示词: ' + FWords.CommaText);
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Run;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    begin
      FApplied := True;
      FBusy := False;
      if FPreview <> nil then
        FreeAndNil(FPreview);
      if FWorker_Preview <> nil then
        begin
          FPreview := FWorker_Preview;
          FWorker_Preview := nil;
        end;
      if FPreview <> nil then
        begin
          try
            FPreview.SaveToPNGFile(Sam3SideFile('_last.png'));
            Log('last overlay saved: ' + C_Out_File);
          except
            on e: Exception do
              Log('saving the overlay failed: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('会话 %d：%d / %d / %d ms',
        [FSession_ID, FMs[0], FMs[1], FMs[2]]));
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: benchmark done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T320SessionBenchForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  sep: string;
  shot: string;
begin
  if FRan[2] then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "session_id": %d,', [FSession_ID]));
        json.Add('  "calls": [');
        for i := 0 to 2 do
          begin
            if i < 2 then
              sep := ','
            else
              sep := '';
            json.Add(Format('    { "index": %d, "word": "%s", "total_ms": %d, ' +
              '"infer_ms": %d, "detections": %d, "presence": %.4f, "cached": %s }%s',
              [i, FWords[i], FMs[i], FInfer_Ms[i], FDet[i], FPresence[i],
               Str_Bool(FCached[i]), sep]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result table saved: ' + C_Json_File)
        else
          Log('result table could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), shot) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + shot);
  Log('=== demo _320 done ===');
end;

initialization
  { the .lfm names the class, so it has to exist before the form is read }
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
