unit _326_Sam3_HTML_Report_Frm;

{ ******************************************************************************
  Demo _326 - one segmentation, one self contained HTML report.

  What it shows
    1. The run produces a folder that a colleague can open with a double click:
       index.html plus the overlay picture and every instance mask beside it.
    2. The report is data, not prose: prompt, presence, threshold, instance
       count, per instance score and mask area, timings, and the exact flags that
       were requested.
    3. Nothing is fetched from the network and no absolute path is written, so
       the folder can be zipped and mailed.

  Why it matters
    Masks and JSON are for machines; a reviewer wants a page. Generating that
    page from the same numbers the pipeline used removes the "which run was this
    screenshot from" question, which is where most review time goes.

  Command line
    _326_Sam3_HTML_Report.exe               interactive
    _326_Sam3_HTML_Report.exe --auto        prompt "person", save, exit
    _326_Sam3_HTML_Report.exe --auto=shirt  any single prompt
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
  T_326_Sam3_HTML_Report_Form = class(TForm)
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
    FAutoPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FThreshold: Single;
    FInstances: Integer;
    FSaved_Files: Integer;
    FReport_Dir: string;
    FReport_Path: string;
    FTotal_Ms: Int64;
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
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Report_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _326_Sam3_HTML_Report_Form: T_326_Sam3_HTML_Report_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_326_Sam3_HTML_Report';
  C_Data_File     = '_326_Sam3_HTML_Report_data.jpg';
  C_Log_File      = '_326_Sam3_HTML_Report_run.log';
  C_Shot_File     = '_326_Sam3_HTML_Report_screen.png';
  C_Report_Root   = '_326_report';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Max_Keep      = 3;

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

function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if CharInSet(c, ['a' .. 'z', 'A' .. 'Z', '0' .. '9', '-', '_']) then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

function Html_Escape(const S: string): string;
begin
  Result := S;
  Result := StringReplace(Result, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

procedure T_326_Sam3_HTML_Report_Form.Log(const S: string);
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

procedure T_326_Sam3_HTML_Report_Form.Flush_Log_To_Memo;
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

procedure T_326_Sam3_HTML_Report_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_326_Sam3_HTML_Report_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次分割，生成一个能双击打开的 HTML 报告文件夹（index.html + 叠加图 + 每实例掩膜）。');
    MemoIntro.Lines.Add('为什么要看：掩膜和 JSON 是给机器的，评审要的是页面；页面和推理用同一批数字，就不会出现「截图是哪次跑的」。');
    MemoIntro.Lines.Add('自足性：不联网、不写绝对路径，整个文件夹可以压缩发人。');
    MemoIntro.Lines.Add('产物：_326_report\index.html 及同目录图片 + 截图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_326_Sam3_HTML_Report_Form.Show_Table;
begin
  if FSource = nil then
    Exit;
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"   画面 %dx%d', [FPrompt,
      FSource.Width, FSource.Height]));
    MemoIntro.Lines.Add(Format('presence %.4f   实例 %d（max_keep=%d）',
      [FPresence, FInstances, C_Max_Keep]));
    MemoIntro.Lines.Add(Format('端到端 %d ms   落盘 %d 个文件', [FTotal_Ms, FSaved_Files]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('报告目录：' + FReport_Dir);
    MemoIntro.Lines.Add('打开方式：双击 index.html；图片是同目录相对路径，拷走整个文件夹即可。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_326_Sam3_HTML_Report_Form.FormCreate(Sender: TObject);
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
  FReport_Dir := Demo_Dir + C_Report_Root;
  FReport_Path := FReport_Dir + PathDelim + 'index.html';

  FAuto := False;
  FAutoPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
        end;
    end;
  EdWords.Text := FAutoPrompt;
  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FThreshold := 0;
  FInstances := 0;
  FSaved_Files := 0;
  FTotal_Ms := 0;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_326_report_client');

  Show_Intro;
  Log('=== 演示 _326  SAM3 单次分割 HTML 报告 ===');
  Log('演示作用    : 把一次推理变成可双击打开的 HTML 报告文件夹（数据 + 图 + 掩膜）');
  Log('操作        : 填一个英文提示词 → 点「生成报告」；--auto 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_326_Sam3_HTML_Report_Form.FormClose(Sender: TObject;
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

procedure T_326_Sam3_HTML_Report_Form.Load_Source_Image;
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

procedure T_326_Sam3_HTML_Report_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_326_Sam3_HTML_Report_Form.Boot_Worker;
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

procedure T_326_Sam3_HTML_Report_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_326_Sam3_HTML_Report_Form.Start_Run;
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

  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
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
  Set_Status('正在分割并生成报告...');
  Log(Format('请求: 提示词 "%s" 掩膜开 / 每实例 PNG 开 / 叠加开', [FPrompt]));
  TCompute.RunM_NP(Report_Worker);
end;

procedure T_326_Sam3_HTML_Report_Form.Report_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  composed: TMRaster;
  html: TStringList;
  mi, i, idx, saved, total_px: Integer;
  fname, sub: string;
begin
  composed := nil;
  err := '';
  sw := TStopwatch.StartNew;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FTotal_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('传输失败: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('服务错误: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FThreshold := job.Threshold;
  FInstances := Length(job.Detections);

  sub := FReport_Dir + PathDelim + Safe_Name(FPrompt);
  if not ForceDirectories(sub) then
    Log('报告目录创建失败: ' + sub);

  saved := 0;
  total_px := FSource.Width * FSource.Height;
  if total_px <= 0 then
    total_px := 1;

  { Push the pictures the page references into the same folder, so the page works
    after the folder is copied somewhere else. }
  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    begin
      try
        TFile.WriteAllBytes(sub + PathDelim + '01_overlay.png',
          job.Artifacts[mi].Data);
        Inc(saved);
      except
        on e: Exception do
          Log('叠加图写盘失败: ' + e.Message);
      end;
    end;

  for i := 0 to FInstances - 1 do
    begin
      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        Continue;
      try
        TFile.WriteAllBytes(sub + PathDelim + Format('02_mask_%d.png', [i]),
          job.Artifacts[mi].Data);
        Inc(saved);
      except
        on e: Exception do
          Log('掩膜写盘失败: ' + e.Message);
      end;
    end;

  { Keep a copy of the source picture next to the page: the report must survive
    being copied to another machine. }
  try
    if TFile.Exists(FImage_Path) then
      begin
        TFile.Copy(FImage_Path, sub + PathDelim + '00_source.jpg', True);
        Inc(saved);
      end;
  except
    on e: Exception do
      Log('素材图复制失败: ' + e.Message);
  end;
  html := TStringList.Create;
  try
    html.LineBreak := #13#10;
    html.Add('<!DOCTYPE html>');
    html.Add('<html lang="zh-CN"><head><meta charset="utf-8">');
    html.Add('<title>SAM3 分割报告 - ' + Html_Escape(FPrompt) + '</title>');
    html.Add('<style>');
    html.Add('body{background:#141418;color:#e8e8ee;font:14px/1.7 "Microsoft YaHei",sans-serif;margin:0;padding:28px 34px}');
    html.Add('h1{font-size:20px;margin:0 0 4px 0}');
    html.Add('.sub{color:#8f8f9c;font-size:12px;margin-bottom:22px}');
    html.Add('table{border-collapse:collapse;margin:10px 0 26px 0;min-width:640px}');
    html.Add('th,td{border:1px solid #303040;padding:5px 12px;text-align:left;font-size:13px}');
    html.Add('th{background:#1d1d26;color:#b9b9c8;font-weight:normal}');
    html.Add('img{max-width:100%;border:1px solid #303040;border-radius:4px;margin:6px 0}');
    html.Add('h2{font-size:15px;margin:24px 0 8px 0;color:#ffb27a}');
    html.Add('.note{color:#8f8f9c;font-size:12px}');
    html.Add('</style></head><body>');
    html.Add('<h1>SAM3 分割报告</h1>');
    html.Add('<div class="sub">提示词 <b>' + Html_Escape(FPrompt) +
      '</b> · 生成时间 ' + FormatDateTime('yyyy-mm-dd hh:nn:ss', Now) +
      ' · 引擎 SAM3 (LingoFuse IPC)</div>');

    html.Add('<h2>1. 输入与参数</h2><table>');
    html.Add('<tr><th>项目</th><th>值</th></tr>');
    html.Add(Format('<tr><td>素材图</td><td>%s (%dx%d)</td></tr>',
      [Html_Escape(ExtractFileName(FImage_Path)), FSource.Width, FSource.Height]));
    html.Add(Format('<tr><td>提示词</td><td>%s</td></tr>', [Html_Escape(FPrompt)]));
    html.Add(Format('<tr><td>阈值</td><td>%s</td></tr>', [FormatFloat('0.00',
      FThreshold) + '（负数表示服务端按模态取默认）']));
    html.Add(Format('<tr><td>max_keep</td><td>%d</td></tr>', [C_Max_Keep]));
    html.Add('<tr><td>flags</td><td>Mask(1) + Overlay(4) + DetPng(8) = 13</td></tr>');
    html.Add(Format('<tr><td>耗时</td><td>端到端 %d ms（编码 %d ms / 推理 %d ms）</td></tr>',
      [FTotal_Ms, job.Encode_MS, job.Infer_MS]));
    html.Add('</table>');
    html.Add('<img src="' + Safe_Name(FPrompt) + '/00_source.jpg" alt="source">');
    html.Add('<div class="note">上面是送进模型的素材原图，后面所有掩膜都在同一坐标系里。</div>');

    html.Add('<h2>2. 结果概览</h2><table>');
    html.Add('<tr><th>#</th><th>分数</th><th>掩膜像素</th><th>占画面</th><th>bbox (x1,y1,x2,y2)</th></tr>');
    for i := 0 to FInstances - 1 do
      html.Add(Format('<tr><td>%d</td><td>%.4f</td><td>%d</td><td>%.2f%%</td>' +
        '<td>%d,%d,%d,%d</td></tr>',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_Area * 100.0 / total_px,
         job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));
    if FInstances = 0 then
      html.Add('<tr><td colspan="5">没有实例：提示词与画面无关，或阈值过高</td></tr>');
    html.Add('</table>');

    html.Add('<h2>3. 叠加图</h2>');
    if mi >= 0 then
      html.Add('<img src="' + Safe_Name(FPrompt) + '/01_overlay.png" alt="overlay">')
    else
      html.Add('<div class="note">本次没有取到 overlay.png。</div>');
    html.Add('<div class="note">服务端烤制的预览：每个实例一种颜色，半透明压在原图上。</div>');

    html.Add('<h2>4. 每实例掩膜</h2>');
    for i := 0 to FInstances - 1 do
      begin
        idx := job.Find_Detection_Mask(i);
        if idx < 0 then
          Continue;
        html.Add('<div>实例 ' + IntToStr(i) + ' · ' + FormatFloat('0.0000',
          job.Detections[i].Score) + '</div>');
        html.Add('<img src="' + Safe_Name(FPrompt) + '/' +
          Format('02_mask_%d.png" alt="mask"', [i]) + '>');
      end;

    html.Add('<h2>5. 怎么读这份报告</h2>');
    html.Add('<div class="note">分数 = 模型置信度 × presence；掩膜像素是二值化后计入的面积；');
    html.Add('bbox 取的是掩膜包围盒而不是候选框，所以它和像素范围一致。');
    html.Add('要拿掩膜做下游（裁片、几何、清洗），请求里必须带 flag 8，否则服务端只回 mask_area 不回 PNG。</div>');

    html.Add('</body></html>');

    try
      html.SaveToFile(FReport_Path, TEncoding.UTF8);
      Log('报告已写出: ' + FReport_Path);
    except
      on e: Exception do
        Log('报告写盘失败: ' + e.Message);
    end;
  finally
    html.Free;
  end;

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    composed := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if composed = nil then
    composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

  FSaved_Files := saved + 1;
  FRan := True;
  Log(Format('完成: 实例=%d 文件=%d 端到端=%d ms', [FInstances, FSaved_Files,
    FTotal_Ms]));
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_326_Sam3_HTML_Report_Form.Draw_One(Box: TPaintBox;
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

procedure T_326_Sam3_HTML_Report_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_326_Sam3_HTML_Report_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + FPrompt);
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
      Set_Status(Format('完成：实例 %d，报告已生成', [FInstances]));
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

procedure T_326_Sam3_HTML_Report_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _326 结束 ===');
end;

end.
