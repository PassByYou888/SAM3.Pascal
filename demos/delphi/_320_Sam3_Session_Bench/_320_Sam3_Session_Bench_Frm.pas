unit _320_Sam3_Session_Bench_Frm;

{ ******************************************************************************
  Demo _320 - session reuse benchmark.

  What it shows
    1. Three text prompts are run one after another on the SAME image session.
       The first call pays the vision encoder, the next two hand the session id
       back and the service reports cached=True.
    2. Every call is timed end to end, and the table shows the speed-up of call
       2 and 3 against call 1 - a number you can quote instead of "it feels
       faster the second time".
    3. The last overlay is shown on the left, so the benchmark cannot quietly
       trade quality for speed: the picture of the last word is right there.

  Why it matters
    On CPU, one 904x600 encoding is the largest single cost of a prompt. Reusing
    the session is the difference between 60 s per word and ~30 s per word for
    the second and later words. This demo exists to make that visible and to
    catch the day a service change silently drops the cache.

  Command line
    _320_Sam3_Session_Bench.exe                 interactive
    _320_Sam3_Session_Bench.exe --auto          three default words, save, exit
    _320_Sam3_Session_Bench.exe --auto=a,b,c    any three words
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_320_Sam3_Session_Bench_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoWords: string;
    FDraw: TDrawEngineInterface_FMX;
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
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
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
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _320_Sam3_Session_Bench_Form: T_320_Sam3_Session_Bench_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_320_Sam3_Session_Bench';
  C_Data_File     = '_320_Sam3_Session_Bench_data.jpg';
  C_Log_File      = '_320_Sam3_Session_Bench_run.log';
  C_Shot_File     = '_320_Sam3_Session_Bench_screen.png';
  C_Json_File     = '_320_Sam3_Session_Bench_result.json';
  C_Out_File      = '_320_Sam3_Session_Bench_last.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 4000;
  C_Session_Open  = 1;
  C_Bar_Max       = 46;

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ Text bar: 46 cells wide for the slowest call, so the three bars stay
  comparable inside one run. }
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


procedure T_320_Sam3_Session_Bench_Form.Log(const S: string);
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
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_320_Sam3_Session_Bench_Form.Flush_Log_To_Memo;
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

procedure T_320_Sam3_Session_Bench_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_320_Sam3_Session_Bench_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：同一张图、同一个会话，连续跑三个提示词，量出第 2、3 个词到底快多少。');
    MemoIntro.Lines.Add('原理：第一次调用建立视觉编码缓存并返回 session id；后两次把 id 带回去，服务跳过视觉编码器，日志里 cached=True。');
    MemoIntro.Lines.Add('怎么看：左边是最后一个词的结果图；下面表格有每次的客户端总耗时、服务端推理耗时、实例数、presence、是否命中缓存，以及相对第 1 次的加速比。');
    MemoIntro.Lines.Add('产物：最后一张叠加图 + 结果 JSON（含三次计时）。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_320_Sam3_Session_Bench_Form.Show_Table;
var
  i: Integer;
  maxms: Int64;
  gain: Double;
begin
  maxms := 1;
  for i := 0 to 2 do
    if FMs[i] > maxms then
      maxms := FMs[i];
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add(Format('会话 id=%d，三个提示词连续跑（同一张图）：', [FSession_ID]));
    MemoIntro.Lines.Add('词                  总耗时   推理   实例  presence  缓存   加速比  ');
    for i := 0 to 2 do
      begin
        if (i = 0) or (FMs[0] <= 0) then
          gain := 1
        else
          gain := FMs[0] / FMs[i];
        MemoIntro.Lines.Add(Format('%-18s %7d %6d %5d %8.4f  %-5s  x%.2f  %s',
          [FWords[i], FMs[i], FInfer_Ms[i], FDet[i], FPresence[i],
           BoolToStr(FCached[i], True), gain, Bar_Of(FMs[i], maxms)]));
      end;
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('说明：总耗时含 LF 传输与排队；推理耗时是服务端自报。加速比 = 第 1 次总耗时 / 本次总耗时。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_320_Sam3_Session_Bench_Form.Words_From_Edit;
var
  s, item: string;
  p: Integer;
begin
  FWords.Clear;
  s := Trim(EdWords.Text);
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
  { the service needs real words, so pad rather than run fewer calls }
  while FWords.Count < 3 do
    FWords.Add('person');
end;

procedure T_320_Sam3_Session_Bench_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FWords := TStringList.Create;
  FAuto := False;
  FAutoWords := 'person,shirt,swimming pool';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoWords := Copy(arg, Length('--auto=') + 1, MaxInt);
        end;
    end;
  EdWords.Text := FAutoWords;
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

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_320_session_client');

  Show_Intro;
  Log('=== 演示 _320  SAM3 会话复用基准 ===');
  Log('演示作用    : 同一会话连跑三个提示词，量出视觉编码复用带来的加速比');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FWords.CommaText);
  Log('自动模式    : ' + BoolToStr(FAuto, True));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_320_Sam3_Session_Bench_Form.FormClose(Sender: TObject;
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
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWords <> nil then
    FreeAndNil(FWords);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
end;

procedure T_320_Sam3_Session_Bench_Form.Load_Source_Image;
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
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_320_Sam3_Session_Bench_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_320_Sam3_Session_Bench_Form.Boot_Worker;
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

procedure T_320_Sam3_Session_Bench_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_320_Sam3_Session_Bench_Form.Start_Run;
var
  i: Integer;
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
  if FWords.Count < 3 then
    begin
      Set_Status('请给三个用英文逗号分隔的提示词');
      Exit;
    end;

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

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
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
  Log(Format('基准: 三个提示词 %s / %s / %s（同一会话）',
    [FWords[0], FWords[1], FWords[2]]));
  TCompute.RunM_NP(Bench_Worker);
end;

procedure T_320_Sam3_Session_Bench_Form.Bench_Worker;
var
  i: Integer;
  p: TSam3_Rich_Prompt;
  job, last: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  composed: TMRaster;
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
      p.Session_Mode := C_Session_Open;
      if (i = 0) or (FSession_ID = 0) then
        p.Session_ID := 0
      else
        p.Session_ID := FSession_ID;

      sw := TStopwatch.StartNew;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      sw.Stop;

      FMs[i] := sw.ElapsedMilliseconds;
      FRan[i] := True;
      if not ok then
        begin
          Log(Format('第 %d 个词 "%s" 传输失败: %s', [i + 1, FWords[i],
            FClient.Last_Error]));
          Continue;
        end;
      if not job.Ok then
        begin
          Log(Format('第 %d 个词 "%s" 服务错误: %s', [i + 1, FWords[i],
            job.Error_]));
          Continue;
        end;

      if FSession_ID = 0 then
        FSession_ID := job.Session_ID;
      FInfer_Ms[i] := job.Infer_MS;
      FDet[i] := Length(job.Detections);
      FPresence[i] := job.Presence;
      FCached[i] := job.Cached;
      Log(Format('第 %d 个词 "%s": 总耗时=%d ms 推理=%d ms 实例=%d ' +
        'presence=%.4f cached=%s session=%d',
        [i + 1, FWords[i], FMs[i], job.Infer_MS, Length(job.Detections),
         job.Presence, BoolToStr(job.Cached, True), job.Session_ID]));

      last := job;
      if composed <> nil then
        FreeAndNil(composed);
      if job.Find_Artifact('overlay.png') >= 0 then
        composed := Sam3_Raster_From_Bytes(
          job.Artifacts[job.Find_Artifact('overlay.png')].Data, err);
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);
    end;

  if (FSession_ID <> 0) and (last.Ok) then
    begin
      { close the session so the service can drop the cached encoder state }
      p := Sam3_Default_Rich_Prompt;
      p.Text := FWords[2];
      p.Max_Keep := 1;
      p.Session_Mode := 2;
      p.Session_ID := FSession_ID;
      if FClient.Segment_Rich(p, FRequest_Image, 60000, 1000, job) then
        Log('会话已关闭 session=' + IntToStr(FSession_ID));
    end;

  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_320_Sam3_Session_Bench_Form.Draw_One(Box: TPaintBox;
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

procedure T_320_Sam3_Session_Bench_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_320_Sam3_Session_Bench_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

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
            FPreview.SaveToPNGFile(Demo_Dir + C_Out_File);
            Log('最后结果已保存: ' + C_Out_File);
          except
            on e: Exception do
              Log('结果保存失败: ' + e.Message);
          end;
        end;
      Show_Table;
      Set_Status(Format('会话 %d：%d / %d / %d ms',
        [FSession_ID, FMs[0], FMs[1], FMs[2]]));
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 基准完成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_320_Sam3_Session_Bench_Form.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  sep: string;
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
        try
          json.SaveToFile(Demo_Dir + C_Json_File);
          Log('结果表已保存: ' + C_Json_File);
        except
          on e: Exception do
            Log('结果表保存失败: ' + e.Message);
        end;
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _320 结束 ===');
end;

end.
