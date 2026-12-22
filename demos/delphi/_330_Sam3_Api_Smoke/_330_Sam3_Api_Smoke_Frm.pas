unit _330_Sam3_Api_Smoke_Frm;

{ ******************************************************************************
  Demo _330 - a deployment self check for the whole SAM3 chain.

  What it shows
    Six checks in the order a deployment is normally verified:
      1. sam3_info          service alive, model name, queue state
      2. sam3_text_segment  plain text prompt
      3. sam3_segment       point prompt
      4. sam3_segment       box prompt
      5. sam3_rich          mask + det png artifacts present
      6. geometry           mask -> polygon graph (the post processing layer)
    Each row reports PASS / FAIL and the wall clock, so a broken step is named
    instead of showing up later as "the demo does not work".

  Why it matters
    After every rebuild or machine change the same question comes back: is it the
    service, the protocol, the artifacts, or my demo? This runs the接口文档's own
    end to end sequence and prints the answer.

  Command line
    _330_Sam3_Api_Smoke.exe          interactive, press the button
    _330_Sam3_Api_Smoke.exe --auto   run all six checks, screenshot, exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX, Z.Sam3.Geometry;

type
  TSmoke_Row = record
    Name: string;
    Detail: string;
    Ok: Boolean;
    Ms: Int64;
  end;

  T_330_Sam3_Api_Smoke_Form = class(TForm)
    PanelTop: TPanel;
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
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TSmoke_Row;
    FModel_Info: string;
    FTotal_Ms: Int64;
    FPassed: Integer;
    FCheck_Count: Integer;
    FRan: Boolean;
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
    FJson_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Smoke_Worker;
    procedure Add_Row(const Name_, Detail: string; Ok: Boolean; Ms: Int64);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _330_Sam3_Api_Smoke_Form: T_330_Sam3_Api_Smoke_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_330_Sam3_Api_Smoke';
  C_Data_File     = '_330_Sam3_Api_Smoke_data.jpg';
  C_Log_File      = '_330_Sam3_Api_Smoke_run.log';
  C_Shot_File     = '_330_Sam3_Api_Smoke_screen.png';
  C_Json_File     = '_330_Sam3_Api_Smoke_result.json';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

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

function IfThenStr(Ok: Boolean): string; forward;

procedure T_330_Sam3_Api_Smoke_Form.Log(const S: string);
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

procedure T_330_Sam3_Api_Smoke_Form.Flush_Log_To_Memo;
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

procedure T_330_Sam3_Api_Smoke_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_330_Sam3_Api_Smoke_Form.Add_Row(const Name_, Detail: string;
  Ok: Boolean; Ms: Int64);
var
  n: Integer;
begin
  n := Length(FRows);
  SetLength(FRows, n + 1);
  FRows[n].Name := Name_;
  FRows[n].Detail := Detail;
  FRows[n].Ok := Ok;
  FRows[n].Ms := Ms;
  if Ok then
    Inc(FPassed);
  Log(Format('[%s] %s  %d ms  %s', [IfThenStr(Ok), Name_, Ms, Detail]));
end;

function IfThenStr(Ok: Boolean): string;
begin
  if Ok then
    Result := 'PASS'
  else
    Result := 'FAIL';
end;

procedure T_330_Sam3_Api_Smoke_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：按部署验证的顺序跑六道检查——info / 文本 / 点 / 框 / 富提示掩膜 / 掩膜转几何。');
    MemoIntro.Lines.Add('为什么要看：重建服务或换机器后，先跑这一页，哪一层坏了当场就能点名，不用靠猜。');
    MemoIntro.Lines.Add('怎么看：每行 PASS 或 FAIL 加耗时；FAIL 行会给出服务端原话（超时、缺 artifact、协议错）。');
    MemoIntro.Lines.Add('预期：六项全 PASS；CPU 上单次推理 40~80 s，整页 3~5 分钟。');
    MemoIntro.Lines.Add('产物：result.json（逐项结果）+ 截图 + 日志；富提示那一步的叠加图显示在下方。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_330_Sam3_Api_Smoke_Form.Show_Table;
var
  i: Integer;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完自检（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('自检结果：%d / %d 项 PASS，总耗时 %d ms',
      [FPassed, FCheck_Count, FTotal_Ms]));
    if FModel_Info <> '' then
      MemoIntro.Lines.Add('服务信息：' + FModel_Info);
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('结果  检查项                耗时      说明');
    for i := 0 to High(FRows) do
      MemoIntro.Lines.Add(Format('%-4s  %-20s  %6d ms  %s',
        [IfThenStr(FRows[i].Ok), FRows[i].Name, FRows[i].Ms, FRows[i].Detail]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：FAIL 出现在第 1 行是服务没起；出现在 2~4 行是协议或模型问题；');
    MemoIntro.Lines.Add('只有第 5 行 FAIL 说明 artifact 通道没通（通知或 flag 没置）；只有第 6 行 FAIL 是后处理层的问题。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_330_Sam3_Api_Smoke_Form.FormCreate(Sender: TObject);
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
  FJson_Path := Demo_Dir + C_Json_File;

  FAuto := False;
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True;
    end;

  FRan := False;
  FTotal_Ms := 0;
  FPassed := 0;
  FCheck_Count := 6;
  FModel_Info := '';
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_330_smoke_client');

  Show_Intro;
  Log('=== 演示 _330  SAM3 接口冒烟自检 ===');
  Log('演示作用    : 六道检查覆盖 info / 文本 / 点 / 框 / 掩膜 / 几何，失败项当场点名');
  Log('操作        : 点「开始自检」；--auto 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_330_Sam3_Api_Smoke_Form.FormClose(Sender: TObject;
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

  Log('关闭演示，忙=' + Str_Bool(FBusy));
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

procedure T_330_Sam3_Api_Smoke_Form.Load_Source_Image;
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
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_330_Sam3_Api_Smoke_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_330_Sam3_Api_Smoke_Form.Boot_Worker;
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

procedure T_330_Sam3_Api_Smoke_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_330_Sam3_Api_Smoke_Form.Start_Run;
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
  FRan := False;
  FPassed := 0;
  SetLength(FRows, 0);
  Set_Status('正在跑六道检查...');
  Log('请求: 开始自检（6 项）');
  TCompute.RunM_NP(Smoke_Worker);
end;

procedure T_330_Sam3_Api_Smoke_Form.Smoke_Worker;
var
  sw, total_sw: TStopwatch;
  ok: Boolean;
  json, err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, overlay: TMRaster;
  mi, i, j: Integer;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
begin
  err := '';
  total_sw := TStopwatch.StartNew;

  { 1. info }
  sw := TStopwatch.StartNew;
  ok := FClient.Query_Info(json);
  sw.Stop;
  if ok and (Length(json) > 0) then
    begin
      i := Pos('"model":"', json);
      if i > 0 then
        begin
          j := PosEx('"', json, i + 9);
          if j > i then
            FModel_Info := StringReplace(Copy(json, i + 9, j - i - 9), '\\', '\', [rfReplaceAll])
          else
            FModel_Info := '未解析';
        end
      else
        FModel_Info := '未解析';
      Add_Row('sam3_info', 'model=' + FModel_Info + '，回包 ' +
        IntToStr(Length(json)) + ' 字节', True, sw.ElapsedMilliseconds);
    end
  else
    Add_Row('sam3_info', '无返回: ' + FClient.Last_Error, False,
      sw.ElapsedMilliseconds);

  { 2. text }
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Text('person', FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  if ok and job.Ok then
    Add_Row('sam3_text_segment', Format('person，实例 %d', [Length(job.Detections)]),
      True, sw.ElapsedMilliseconds)
  else if ok then
    Add_Row('sam3_text_segment', '服务错误: ' + job.Error_, False,
      sw.ElapsedMilliseconds)
  else
    Add_Row('sam3_text_segment', '传输失败: ' + FClient.Last_Error, False,
      sw.ElapsedMilliseconds);

  { 3. point }
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Point('0.50,0.50', FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  if ok and job.Ok then
    Add_Row('sam3_segment(point)', Format('点 (0.50,0.50)，实例 %d',
      [Length(job.Detections)]), True, sw.ElapsedMilliseconds)
  else if ok then
    Add_Row('sam3_segment(point)', '服务错误: ' + job.Error_, False,
      sw.ElapsedMilliseconds)
  else
    Add_Row('sam3_segment(point)', '传输失败: ' + FClient.Last_Error, False,
      sw.ElapsedMilliseconds);

  { 4. box }
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Box('0.10,0.10,0.90,0.90', FRequest_Image,
    C_Infer_Timeout, C_Artifact_Wait, job);
  sw.Stop;
  if ok and job.Ok then
    Add_Row('sam3_segment(box)', Format('框 (0.1,0.1,0.9,0.9)，实例 %d',
      [Length(job.Detections)]), True, sw.ElapsedMilliseconds)
  else if ok then
    Add_Row('sam3_segment(box)', '服务错误: ' + job.Error_, False,
      sw.ElapsedMilliseconds)
  else
    Add_Row('sam3_segment(box)', '传输失败: ' + FClient.Last_Error, False,
      sw.ElapsedMilliseconds);

  { 5. rich with mask artifact }
  sw := TStopwatch.StartNew;
  p := Sam3_Default_Rich_Prompt;
  p.Text := 'person';
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  mask := nil;
  overlay := nil;
  if ok and job.Ok then
    begin
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask <> nil then
        Add_Row('sam3_rich(mask)', Format('掩膜 %dx%d，artifact %d 个',
          [mask.Width, mask.Height, Length(job.Artifacts)]), True,
          sw.ElapsedMilliseconds)
      else
        Add_Row('sam3_rich(mask)', '回包 OK 但拿不到 det_0.mask.png（flag 没置？）',
          False, sw.ElapsedMilliseconds);
    end
  else if ok then
    Add_Row('sam3_rich(mask)', '服务错误: ' + job.Error_, False,
      sw.ElapsedMilliseconds)
  else
    Add_Row('sam3_rich(mask)', '传输失败: ' + FClient.Last_Error, False,
      sw.ElapsedMilliseconds);

  { 6. geometry }
  sw := TStopwatch.StartNew;
  if mask <> nil then
    begin
      ok := Sam3_Geometry_From_Mask(mask, 0.75, 32, graph, stats);
      sw.Stop;
      if ok and stats.Valid then
        Add_Row('geometry', Format('顶点 %d，孔洞 %d，面积 %.0f px2',
          [stats.Vertices, stats.Holes, stats.Poly_Area]), True,
          sw.ElapsedMilliseconds)
      else
        Add_Row('geometry', '掩膜转多边形失败', False, sw.ElapsedMilliseconds);
    end
  else
    begin
      sw.Stop;
      Add_Row('geometry', '上一步没有掩膜，跳过', False, sw.ElapsedMilliseconds);
    end;

  DisposeObject([mask]);

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  if (overlay = nil) and (FSource <> nil) then
    begin
      FWorker_Preview := nil;
    end
  else
    FWorker_Preview := overlay;

  Log(Format('自检结束: %d / %d PASS，总耗时 %d ms', [FPassed, FCheck_Count,
    FTotal_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_330_Sam3_Api_Smoke_Form.Draw_One(Box: TPaintBox;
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

procedure T_330_Sam3_Api_Smoke_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_330_Sam3_Api_Smoke_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始自检');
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
      Show_Table;
      Set_Status(Format('自检完成：%d / %d PASS', [FPassed, FCheck_Count]));
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 演示完成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_330_Sam3_Api_Smoke_Form.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  comma: string;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "checks": %d,', [FCheck_Count]));
        json.Add(Format('  "passed": %d,', [FPassed]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              comma := ','
            else
              comma := '';
            json.Add(Format('    {"name": "%s", "ok": %s, "ms": %d, "detail": "%s"}%s',
              [FRows[i].Name, Str_Bool(FRows[i].Ok), FRows[i].Ms,
               StringReplace(FRows[i].Detail, '"', '''', [rfReplaceAll]), comma]));
          end;
        json.Add('  ]');
        json.Add('}');
        try
          json.SaveToFile(FJson_Path, TEncoding.UTF8);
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
  Log('=== 演示 _330 结束 ===');
end;

end.
