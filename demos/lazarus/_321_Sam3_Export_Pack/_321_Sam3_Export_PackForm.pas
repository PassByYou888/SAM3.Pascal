unit _321_Sam3_Export_PackForm;

{ Demo 321 - one inference, a complete deliverable pack (Lazarus / LCL port).

  What the user sees
    A prompt, one segmentation, and a left pane showing the blended overlay.  The
    log lists every file that was written, how big it is and what was measured.
    The pack itself is the deliverable:

      01_mask.png       the first detection mask exactly as the service sent it
      02_overlay.png    blended over the photo, for a human
      03_geometry.json  polygon outline plus the measurements
      04_report.md      Chinese report, generated from the numbers

    Nothing in that folder needs this demo to be useful - that is the whole point
    of the demo, so the port keeps the folder layout and the file names.

  What the port changed
    * TPaintBox + TDrawEngineInterface_FMX -> TDrawEngine_OpenGL, render event
      bound in FormCreate (the component has no published OnRender here)
    * TStopwatch -> GetTickCount64
    * System.IOUtils TFile -> a local Save_Bytes / Sam3WriteFileText pair, because
      the exe must never know an absolute path
    * the pack folder is derived from the exe folder, never from the current
      directory, so a copied exe writes its pack next to itself

  Files, all beside the exe:
    _321_Sam3_Export_Pack_data.jpg     in
    _321_Sam3_Export_Pack_run.log      log
    _321_Sam3_Export_Pack_service.log  service stdout, when this demo launched it
    _321_Sam3_Export_Pack_screen.png   screenshot taken by the program
    _321_pack\<prompt>\...             the four deliverables }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_321_Sam3_Export_Pack';
  C_Data_File     = '_321_Sam3_Export_Pack_data.jpg';
  C_Log_File      = '_321_Sam3_Export_Pack_run.log';
  C_Shot_File     = '_321_Sam3_Export_Pack_screen.png';
  C_Pack_Name     = '_321_pack';
  C_Infer_Timeout = 300000;

type
  T321ExportPackForm = class(TForm)
    pnlTop: TPanel;
    lblPrompt: TLabel;
    edPrompt: TEdit;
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
    FPack_Dir: string;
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
    procedure Segment_Worker;
    procedure Export_Pack;
    procedure Show_Intro;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3ExportPackForm: T321ExportPackForm;

implementation

{$R *.lfm}

{ Folder-safe name.  The prompt is free text and may contain anything a human
  types, the folder name may not: keep [A-Za-z0-9-_], turn spaces into
  underscores, drop the rest, and never return an empty string. }
function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if c in ['a' .. 'z', 'A' .. 'Z', '0' .. '9', '-', '_'] then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

{ Binary write.  FPC has no TFile here, and a mask PNG must be written as the
  exact bytes the service sent, not as text. }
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

procedure T321ExportPackForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T321ExportPackForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T321ExportPackForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次分割，导出一套可直接交付的产物包（掩膜 / 叠加图 / 几何 JSON / 中文报告）。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【导出产物包】→ 左侧看叠加预览，下方日志逐个列出 01~04 四个文件的落盘路径与大小。');
    memoIntro.Lines.Add('为什么单独做一个：屏幕上能看到和能被别的工具接着用是两件事；这里演示后者——每个文件都能脱离本 demo 使用。');
    memoIntro.Lines.Add('产物目录：exe 同目录 _321_pack\<提示词>\，含 01_mask.png、02_overlay.png、03_geometry.json、04_report.md。');
    memoIntro.Lines.Add('怎么看：左边是叠加预览；下面日志逐个列出写了哪些文件、多大、几何量（面积/周长/孔洞/顶点/实心度）。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T321ExportPackForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _321  SAM3 export pack ===');

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', 'person');
  edPrompt.Text := FAutoPrompt;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_321_pack_client');
  glResult.OnRender := @glResultRender;

  FPack_Dir := Sam3ExeDir + C_Pack_Name;

  Show_Intro;
  Log('role        : one segmentation in, four consumable files out');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('pack dir    : ' + FPack_Dir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('auto mode   : ' + BoolWord(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T321ExportPackForm.FormClose(Sender: TObject;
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

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T321ExportPackForm.Load_Source_Image;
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

procedure T321ExportPackForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T321ExportPackForm.Boot_Worker;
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

procedure T321ExportPackForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T321ExportPackForm.Start_Run;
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

  FRequest_Prompt := Trim(edPrompt.Text);
  if FRequest_Prompt = '' then
    begin
      Set_Status('提示词不能为空');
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
  FWorker_Job.Ok := False;
  Set_Status(Format('正在分段 "%s" ...', [FRequest_Prompt]));
  Log(Format('segment: prompt="%s" image=%d bytes', [FRequest_Prompt,
    Length(FRequest_Image)]));
  TCompute.RunM_NP(@Segment_Worker);
end;

procedure T321ExportPackForm.Segment_Worker;
var
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  i, ai: Integer;
  composed: TMRaster;
  err: string;
begin
  composed := nil;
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
      Log(Format('segment done: %d instance(s), %d ms',
        [Length(job.Detections), FWorker_Elapsed_Ms]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  instance[%d] score=%.4f area=%d box=%d,%d,%d,%d',
          [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
           job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
           job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));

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

{ ---------------------------------------------------------------------------
  The pack: four files, each usable on its own.  Written on the main thread from
  the finished job, so the geometry pass cannot race the worker.
  --------------------------------------------------------------------------- }
procedure T321ExportPackForm.Export_Pack;
var
  dir_, name_: string;
  i, mask_idx: Integer;
  mask: TMRaster;
  pv: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  err, geo_json: string;
  report: TStringList;
begin
  if not FWorker_Job.Ok then
    begin
      Log('no usable result, export skipped');
      Exit;
    end;

  name_ := Safe_Name(FRequest_Prompt);
  dir_ := IncludeTrailingPathDelimiter(FPack_Dir + PathDelim + name_);
  if not ForceDirectories(dir_) then
    begin
      Log('could not create the pack folder: ' + dir_);
      Exit;
    end;
  Log('pack folder: ' + dir_);

  { 01 mask: the exact bytes the service sent }
  mask := nil;
  mask_idx := FWorker_Job.Find_Detection_Mask(0);
  if mask_idx >= 0 then
    begin
      if Save_Bytes(dir_ + '01_mask.png', FWorker_Job.Artifacts[mask_idx].Data) then
        Log(Format('01_mask.png written: %d bytes',
          [Length(FWorker_Job.Artifacts[mask_idx].Data)]))
      else
        Log('01_mask.png write failed');
      mask := Sam3_Raster_From_Bytes(FWorker_Job.Artifacts[mask_idx].Data, err);
    end
  else
    Log('the service returned no mask, 01_mask.png skipped');

  { 02 overlay }
  pv := FWorker_Preview;
  if pv = nil then
    pv := FPreview;
  if pv <> nil then
    begin
      try
        pv.SaveToPNGFile(dir_ + '02_overlay.png');
        Log('02_overlay.png written');
      except
        on e: Exception do
          Log('02_overlay.png write failed: ' + e.Message);
      end;
    end
  else
    Log('no overlay raster, 02_overlay.png skipped');

  { 03 geometry: 0.75 px tolerance, 32 px noise floor, as upstream }
  graph := nil;
  stats.Valid := False;
  stats.Mask_Px := 0;
  stats.Poly_Area := 0;
  stats.Perimeter := 0;
  stats.Holes := 0;
  stats.Vertices := 0;
  stats.Solidity := 0;
  stats.Compactness := 0;
  stats.Rect_Fill := 0;
  if mask <> nil then
    begin
      if Sam3_Geometry_From_Mask(mask, 0.75, 32, graph, stats) then
        begin
          geo_json := Sam3_Geo_To_Json(graph, stats, 1200);
          if Sam3WriteFileText(dir_ + '03_geometry.json', geo_json) then
            Log(Format('03_geometry.json written: %d chars, vertices=%d holes=%d',
              [Length(geo_json), stats.Vertices, stats.Holes]))
          else
            Log('03_geometry.json write failed');
        end
      else
        Log('geometry extraction failed (mask may be too small)');
    end;

  { 04 report: generated from the measurements, never typed }
  report := TStringList.Create;
  try
    report.LineBreak := #13#10;
    report.Add('# SAM3 产物包报告');
    report.Add('');
    report.Add(Format('- 提示词：%s', [FRequest_Prompt]));
    report.Add(Format('- 素材图：%s（%dx%d）', [ExtractFileName(C_Data_File),
      FSource.Width, FSource.Height]));
    report.Add(Format('- 推理耗时：%d ms', [FWorker_Elapsed_Ms]));
    report.Add(Format('- 实例数：%d', [Length(FWorker_Job.Detections)]));
    report.Add('');
    report.Add('## 实例');
    report.Add('');
    report.Add('| # | 置信度 | 掩膜面积 | 框 (x1,y1,x2,y2) |');
    report.Add('| --- | --- | --- | --- |');
    for i := 0 to Length(FWorker_Job.Detections) - 1 do
      report.Add(Format('| %d | %.4f | %d | %d,%d,%d,%d |',
        [i, FWorker_Job.Detections[i].Score, FWorker_Job.Detections[i].Mask_Area,
         FWorker_Job.Detections[i].Mask_BBox[0],
         FWorker_Job.Detections[i].Mask_BBox[1],
         FWorker_Job.Detections[i].Mask_BBox[2],
         FWorker_Job.Detections[i].Mask_BBox[3]]));
    report.Add('');
    report.Add('## 第一个实例的几何');
    report.Add('');
    if stats.Valid then
      begin
        report.Add(Format('- 掩膜像素：%d', [stats.Mask_Px]));
        report.Add(Format('- 多边形面积：%.1f px2', [stats.Poly_Area]));
        report.Add(Format('- 周长：%.1f px', [stats.Perimeter]));
        report.Add(Format('- 孔洞：%d 个', [stats.Holes]));
        report.Add(Format('- 顶点：%d 个（已按 0.75 容差抽稀）', [stats.Vertices]));
        report.Add(Format('- 实心度：%.4f', [stats.Solidity]));
        report.Add(Format('- 紧凑度：%.4f', [stats.Compactness]));
        report.Add(Format('- 矩形填充率：%.4f', [stats.Rect_Fill]));
      end
    else
      report.Add('- 几何提取失败');
    report.Add('');
    report.Add('## 文件清单');
    report.Add('');
    report.Add('| 文件 | 用途 |');
    report.Add('| --- | --- |');
    report.Add('| 01_mask.png | 二值掩膜，可直接给阈值/形态学工具 |');
    report.Add('| 02_overlay.png | 叠加预览，给人看 |');
    report.Add('| 03_geometry.json | 矢量轮廓 + 度量，给几何/报表工具 |');
    report.Add('| 04_report.md | 本报告 |');
    report.Add('');
    report.Add(Format('生成时间：%s', [FormatDateTime('yyyy-mm-dd hh:nn:ss', Now)]));
    if Sam3WriteFileText(dir_ + '04_report.md', report.Text) then
      Log('04_report.md written')
    else
      Log('04_report.md write failed');
  finally
    report.Free;
  end;

  if graph <> nil then
    DisposeObject(graph);
  if mask <> nil then
    FreeAndNil(mask);

  Set_Status('产物包已导出: ' + name_);
end;

procedure T321ExportPackForm.glResultRender(Sender: TObject);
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

procedure T321ExportPackForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + Trim(edPrompt.Text));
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
      Export_Pack;
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: pack exported, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T321ExportPackForm.Save_Exit_Files;
begin
  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _321 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
