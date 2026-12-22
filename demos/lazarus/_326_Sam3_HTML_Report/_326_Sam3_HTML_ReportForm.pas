unit _326_Sam3_HTML_ReportForm;

{ Demo 326 - one segmentation, one self contained HTML report (LCL port).

  What the user sees
    The result pane shows the overlay the service composed.  Everything else this
    demo produces is a folder, not a picture: _326_report\index.html plus the
    photos and masks it references, all by relative path.

  Why a page instead of JSON
    Masks and JSON are for machines; a reviewer wants to look at something.  When
    the page is generated from the same job object the pipeline used, the question
    "which run is this screenshot from" disappears - which is where most review
    time goes.

  What the port changed
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in FormCreate,
      class registered in initialization
    * TStopwatch -> GetTickCount64
    * TFile.WriteAllBytes / TFile.Copy -> local Save_Bytes + a byte copy, so no
      TFile from System.IOUtils is needed and a read-only folder cannot raise
    * the page is written with Sam3WriteFileText (UTF-8, CR+LF); the html still
      carries <meta charset="utf-8">, so the file opens correctly in a browser
      and stays readable in Notepad
    * image references and the folder name stay relative; the only absolute path
      this demo ever touches is its own exe folder, which it never writes into a
      file

  Files, all beside the exe:
    _326_Sam3_HTML_Report_data.jpg                   in
    _326_report\index.html                           the report
    _326_report\<prompt>\00_source.jpg               copy of the input photo
    _326_report\<prompt>\01_overlay.png              service overlay
    _326_report\<prompt>\02_mask_<i>.png             full canvas mask per instance
    _326_Sam3_HTML_Report_result.json                the numbers in the table
    _326_Sam3_HTML_Report_run.log                    log
    _326_Sam3_HTML_Report_service.log                service stdout, when launched
    _326_Sam3_HTML_Report_screen.png                 screenshot of this window }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_326_Sam3_HTML_Report';
  C_Data_File     = '_326_Sam3_HTML_Report_data.jpg';
  C_Log_File      = '_326_Sam3_HTML_Report_run.log';
  C_Shot_File     = '_326_Sam3_HTML_Report_screen.png';
  C_Json_File     = '_326_Sam3_HTML_Report_result.json';
  C_Report_Root   = '_326_report';
  C_Index_File    = 'index.html';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Max_Keep      = 3;
  { The flags this demo asks for, written into the page so a reader can see what
    produced the numbers: mask (1) + overlay (4) + per instance mask PNG (8). }
  C_Flags_Value   = 13;

type
  T326HtmlReportForm = class(TForm)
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
    FAutoPrompt: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FThreshold: Single;
    FInstances: Integer;
    FSaved_Files: Integer;
    FReport_Dir: string;
    FReport_Rel: string;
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
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Report_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3HtmlReportForm: T326HtmlReportForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ The prompt becomes a folder name, so keep it to what a file system accepts. }
function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
        ((c >= '0') and (c <= '9')) or (c = '-') or (c = '_') then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

{ Everything that reaches the page goes through this: a prompt with a "<" in it
  must not be able to break the markup, and a quote in a prompt must not be able
  to escape an attribute. }
function Html_Escape(const S: string): string;
begin
  Result := S;
  Result := StringReplace(Result, '&', '&amp;', [rfReplaceAll]);
  Result := StringReplace(Result, '<', '&lt;', [rfReplaceAll]);
  Result := StringReplace(Result, '>', '&gt;', [rfReplaceAll]);
  Result := StringReplace(Result, '"', '&quot;', [rfReplaceAll]);
end;

{ Writes bytes exactly as the service sent them.  A mask PNG must not be decoded
  and re-encoded on its way to disk: that would cost nothing visible and would
  quietly change the file the report is evidence for. }
function Save_Bytes(const AFile: string; const AData: TBytes): Boolean;
var
  fs: TFileStream;
begin
  Result := False;
  if Length(AData) = 0 then
    Exit;
  try
    fs := TFileStream.Create(AFile, fmCreate);
    try
      fs.WriteBuffer(AData[0], Length(AData));
      Result := True;
    finally
      fs.Free;
    end;
  except
    Result := False;
  end;
end;

procedure T326HtmlReportForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T326HtmlReportForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T326HtmlReportForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次分割，生成一个能双击打开的 HTML 报告文件夹（index.html + 原图 + 叠加图 + 每实例掩膜）。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【生成报告】→ 双击 _326_report\index.html 看页面，本窗口只做预览与日志。');
    memoIntro.Lines.Add('为什么要看：掩膜和 JSON 是给机器的，评审要的是页面；页面和推理用同一批数字，就不会出现「截图是哪次跑的」。');
    memoIntro.Lines.Add('自足性：不联网、页面里全是相对路径，整个文件夹压缩发人就能看。');
    memoIntro.Lines.Add('产物：_326_report\index.html 及同目录图片 + 截图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T326HtmlReportForm.Show_Table;
var
  rows: TStringList;
  i: Integer;
begin
  if FSource = nil then
    Exit;

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"   画面 %dx%d', [FPrompt,
          FSource.Width, FSource.Height]));
        rows.Add(Format('presence %.4f   实例 %d（max_keep=%d）',
          [FPresence, FInstances, C_Max_Keep]));
        rows.Add(Format('端到端 %d ms   落盘 %d 个文件', [FTotal_Ms, FSaved_Files]));
        rows.Add('');
        rows.Add('报告目录：' + FReport_Rel);
        rows.Add('打开方式：双击 index.html；图片是同目录相对路径，拷走整个文件夹即可。');
        rows.Add('掩膜尺寸：与素材图同为 ' + Format('%dx%d', [FSource.Width,
          FSource.Height]) + '（整幅，不是裁片）。');
      end;

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    for i := 0 to rows.Count - 1 do
      if rows[i] <> '' then
        Log('table: ' + rows[i]);
  finally
    rows.Free;
  end;
end;

procedure T326HtmlReportForm.FormCreate(Sender: TObject);
var
  img_path: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _326  SAM3 single run HTML report ===');

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', 'person');
  edWords.Text := FAutoPrompt;
  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FThreshold := 0;
  FInstances := 0;
  FSaved_Files := 0;
  FTotal_Ms := 0;

  FReport_Dir := Sam3ExeDir + C_Report_Root;
  FReport_Rel := C_Report_Root + PathDelim;
  FReport_Path := FReport_Dir + PathDelim + C_Index_File;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_326_report_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : one run -> one folder that opens with a double click');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FPrompt);
  Log('flags asked : mask=1 overlay=4 det_png=8 -> ' + IntToStr(C_Flags_Value));
  Log('auto mode   : ' + Str_Bool(FAuto));

  img_path := Sam3SideFile('_data.jpg');
  if not FileExists(img_path) then
    begin
      Log('source image missing: ' + img_path);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T326HtmlReportForm.FormClose(Sender: TObject;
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

  Log('closing demo, busy=' + Str_Bool(FBusy));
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

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T326HtmlReportForm.Load_Source_Image;
var
  err, img_path: string;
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

procedure T326HtmlReportForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T326HtmlReportForm.Boot_Worker;
begin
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

procedure T326HtmlReportForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T326HtmlReportForm.Start_Run;
var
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

  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
      Exit;
    end;

  img_path := Sam3SideFile('_data.jpg');
  FRequest_Image := Sam3ReadFileBytes(img_path);
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing: ' + img_path);
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  Set_Status('正在分割并生成报告...');
  Log(Format('request: prompt "%s" masks=on det_png=on overlay=on max_keep=%d',
    [FPrompt, C_Max_Keep]));
  TCompute.RunM_NP(@Report_Worker);
end;

{ One request, then a folder.

  Order matters here: the pictures are written first, the page last.  A page that
  references files which do not exist yet is worse than no page at all - a reader
  would think the run produced images it never did. }
procedure T326HtmlReportForm.Report_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  composed: TMRaster;
  html: TStringList;
  mi, i, idx, saved, total_px: Integer;
  sub_name, sub_dir, src_bytes: string;
  img_bytes: TBytes;
begin
  composed := nil;
  err := '';
  t0 := GetTickCount64;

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
  FTotal_Ms := Int64(GetTickCount64 - t0);

  if not ok then
    begin
      Log('transport failed: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('service error: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FThreshold := job.Threshold;
  FInstances := Length(job.Detections);

  sub_name := Safe_Name(FPrompt);
  sub_dir := FReport_Dir + PathDelim + sub_name;
  if not ForceDirectories(sub_dir) then
    Log('creating the report folder failed: ' + C_Report_Root + PathDelim +
      sub_name);

  saved := 0;
  total_px := FSource.Width * FSource.Height;
  if total_px <= 0 then
    total_px := 1;

  { The overlay the service composed, byte for byte. }
  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    begin
      if Save_Bytes(sub_dir + PathDelim + '01_overlay.png',
        job.Artifacts[mi].Data) then
        Inc(saved)
      else
        Log('writing 01_overlay.png failed');
    end
  else
    Log('the service pushed no overlay.png');

  { Every instance mask, also byte for byte.  These are full canvas masks: the
    page says so, because a reviewer who assumes a crop will misread the box. }
  for i := 0 to FInstances - 1 do
    begin
      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        begin
          Log(Format('instance %d has no mask artifact, the page will skip it', [i]));
          Continue;
        end;
      if Save_Bytes(sub_dir + PathDelim + Format('02_mask_%d.png', [i]),
        job.Artifacts[mi].Data) then
        Inc(saved)
      else
        Log(Format('writing 02_mask_%d.png failed', [i]));
    end;

  { A copy of the input picture, so the folder survives being copied to a machine
    that never had the original. }
  img_bytes := Sam3ReadFileBytes(Sam3SideFile('_data.jpg'));
  if Length(img_bytes) > 0 then
    begin
      if Save_Bytes(sub_dir + PathDelim + '00_source.jpg', img_bytes) then
        Inc(saved)
      else
        Log('writing 00_source.jpg failed');
    end
  else
    Log('the source image could not be read back for the copy');

  src_bytes := '00_source.jpg';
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
      [Html_Escape(ExtractFileName(Sam3SideFile('_data.jpg'))),
       FSource.Width, FSource.Height]));
    html.Add(Format('<tr><td>提示词</td><td>%s</td></tr>', [Html_Escape(FPrompt)]));
    html.Add(Format('<tr><td>阈值</td><td>%s</td></tr>',
      [FormatFloat('0.00', FThreshold) + '（负数表示服务端按模态取默认）']));
    html.Add(Format('<tr><td>max_keep</td><td>%d</td></tr>', [C_Max_Keep]));
    html.Add(Format('<tr><td>flags</td><td>Mask(1) + Overlay(4) + DetPng(8) = %d</td></tr>',
      [C_Flags_Value]));
    html.Add(Format('<tr><td>耗时</td><td>端到端 %d ms（编码 %d ms / 推理 %d ms）</td></tr>',
      [FTotal_Ms, job.Encode_MS, job.Infer_MS]));
    html.Add('</table>');
    html.Add('<img src="' + sub_name + '/' + src_bytes + '" alt="source">');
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
    if job.Find_Artifact('overlay.png') >= 0 then
      html.Add('<img src="' + sub_name + '/01_overlay.png" alt="overlay">')
    else
      html.Add('<div class="note">本次没有取到 overlay.png。</div>');
    html.Add('<div class="note">服务端烤制的预览：每个实例一种颜色，半透明压在原图上。</div>');

    html.Add('<h2>4. 每实例掩膜</h2>');
    html.Add(Format('<div class="note">掩膜是整幅 %dx%d（与素材图同尺寸），不是裁片；' +
      '白色为覆盖像素。</div>', [job.Width, job.Height]));
    for i := 0 to FInstances - 1 do
      begin
        idx := job.Find_Detection_Mask(i);
        if idx < 0 then
          Continue;
        html.Add('<div>实例 ' + IntToStr(i) + ' · ' + FormatFloat('0.0000',
          job.Detections[i].Score) + '</div>');
        html.Add('<img src="' + sub_name + '/' +
          Format('02_mask_%d.png" alt="mask"', [i]) + '>');
      end;

    html.Add('<h2>5. 怎么读这份报告</h2>');
    html.Add('<div class="note">分数 = 模型置信度 × presence；掩膜像素是二值化后计入的面积；');
    html.Add('bbox 取的是掩膜包围盒而不是候选框，所以它和像素范围一致。');
    html.Add('要拿掩膜做下游（裁片、几何、清洗），请求里必须带 flag 8，否则服务端只回 mask_area 不回 PNG。</div>');

    html.Add('</body></html>');

    if Sam3WriteFileText(FReport_Path, html.Text) then
      begin
        Inc(saved);
        Log('report written: ' + FReport_Rel + C_Index_File);
      end
    else
      Log('the report could not be written: ' + FReport_Rel + C_Index_File);
  finally
    html.Free;
  end;

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    composed := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if composed = nil then
    composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

  FSaved_Files := saved;
  FRan := True;
  Log(Format('done: instances=%d files=%d end_to_end=%d ms',
    [FInstances, FSaved_Files, FTotal_Ms]));
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T326HtmlReportForm.glResultRender(Sender: TObject);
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

procedure T326HtmlReportForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();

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
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: demo done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T326HtmlReportForm.Save_Exit_Files;
var
  json: TStringList;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "presence": %.4f,', [FPresence]));
        json.Add(Format('  "threshold": %.4f,', [FThreshold]));
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "saved_files": %d,', [FSaved_Files]));
        json.Add(Format('  "flags": %d,', [C_Flags_Value]));
        json.Add(Format('  "report": "%s",',
          [StringReplace(FReport_Rel + C_Index_File, '\', '/', [rfReplaceAll])]));
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _326 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
