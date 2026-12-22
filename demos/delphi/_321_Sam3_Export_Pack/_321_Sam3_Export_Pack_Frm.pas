unit _321_Sam3_Export_Pack_Frm;

{ ******************************************************************************
  Demo _321 - one inference, a complete deliverable pack.

  What it shows
    1. A single text-prompt segmentation produces every file a downstream
       pipeline actually consumes: the raw mask PNG, the blended overlay PNG,
       the vector geometry as JSON, and a Chinese markdown report that ties the
       numbers together.
    2. Everything lands in one folder next to the exe (_321_pack), named after
       the prompt, so the pack can be handed to somebody else without the demo.
    3. The report is generated from the measurements, not typed by hand: change
       the prompt, rerun, and the report follows.

  Why it matters
    Most SAM3 integrations stop at "I can see the mask on screen". The value is
    in the artifacts: a mask another tool can threshold, an overlay a human can
    check, geometry that carries shape without the pixels, and a report that
    states what was measured. This demo is the reference for that set.

  Command line
    _321_Sam3_Export_Pack.exe                 interactive
    _321_Sam3_Export_Pack.exe --auto          segment "person", export the pack, exit
    _321_Sam3_Export_Pack.exe --auto=car      same with another prompt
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.Geometry,
  Z.Sam3.FMX;

type
  T_321_Sam3_Export_Pack_Form = class(TForm)
    PanelTop: TPanel;
    LblPrompt: TLabel;
    EdPrompt: TEdit;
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
    procedure Segment_Worker;
    procedure Export_Pack;
    procedure Show_Intro;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _321_Sam3_Export_Pack_Form: T_321_Sam3_Export_Pack_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_321_Sam3_Export_Pack';
  C_Data_File     = '_321_Sam3_Export_Pack_data.jpg';
  C_Log_File      = '_321_Sam3_Export_Pack_run.log';
  C_Shot_File     = '_321_Sam3_Export_Pack_screen.png';
  C_Pack_Name     = '_321_pack';
  C_Infer_Timeout = 300000;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ folder-safe name: the prompt is free text, the folder must not be }
function Safe_Name(const S: string): string;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to Length(S) do
    if CharInSet(S[i], ['a' .. 'z', 'A' .. 'Z', '0' .. '9', '-', '_']) then
      Result := Result + S[i]
    else if S[i] = ' ' then
      Result := Result + '_';
  if Result = '' then
    Result := 'prompt';
end;

procedure Trace_Mark(const S: string);
begin
  try
    TFile.AppendAllText(IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
      '_321_trace.txt', FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S + sLineBreak);
  except
  end;
end;

procedure T_321_Sam3_Export_Pack_Form.Log(const S: string);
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

procedure T_321_Sam3_Export_Pack_Form.Flush_Log_To_Memo;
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

procedure T_321_Sam3_Export_Pack_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_321_Sam3_Export_Pack_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次分割，导出一套可直接交付的产物包（掩膜 / 叠加图 / 几何 JSON / 中文报告）。');
    MemoIntro.Lines.Add('为什么单独做一个：屏幕上能看到和能被别的工具接着用是两件事；这里演示后者——每个文件都能脱离本 demo 使用。');
    MemoIntro.Lines.Add('产物目录：exe 同目录 _321_pack\<提示词>\，含 01_mask.png、02_overlay.png、03_geometry.json、04_report.md。');
    MemoIntro.Lines.Add('怎么看：左边是叠加预览；下面日志逐个列出写了哪些文件、多大、几何量（面积/周长/孔洞/顶点/实心度）。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_321_Sam3_Export_Pack_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  Trace_Mark('create: enter');
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;
  FPack_Dir := Demo_Dir + C_Pack_Name;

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
  EdPrompt.Text := FAutoPrompt;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_321_pack_client');
  Trace_Mark('create: client ok');

  Show_Intro;
  Log('=== 演示 _321  SAM3 产物包导出 ===');
  Log('演示作用    : 一次分割导出 掩膜/叠加图/几何JSON/中文报告 四件套');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('产物目录    : ' + FPack_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('自动模式    : ' + BoolToStr(FAuto, True));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_321_Sam3_Export_Pack_Form.FormClose(Sender: TObject;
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

procedure T_321_Sam3_Export_Pack_Form.Load_Source_Image;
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

procedure T_321_Sam3_Export_Pack_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_321_Sam3_Export_Pack_Form.Boot_Worker;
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

procedure T_321_Sam3_Export_Pack_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_321_Sam3_Export_Pack_Form.Start_Run;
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

  FRequest_Prompt := Trim(EdPrompt.Text);
  if FRequest_Prompt = '' then
    begin
      Set_Status('提示词不能为空');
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
  FWorker_Job.Ok := False;
  Set_Status(Format('正在分段 "%s" ...', [FRequest_Prompt]));
  Log(Format('分段: 提示词="%s" 图像=%d 字节', [FRequest_Prompt,
    Length(FRequest_Image)]));
  TCompute.RunM_NP(Segment_Worker);
end;

procedure T_321_Sam3_Export_Pack_Form.Segment_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i: Integer;
  composed, inside: TMRaster;
  ai: Integer;
  err: string;
begin
  composed := nil;
  inside := nil;
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Text(FRequest_Prompt, FRequest_Image, C_Infer_Timeout,
    3000, job);
  sw.Stop;
  FWorker_Elapsed_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('分段传输错误: ' + FClient.Last_Error);
      job.Ok := False;
      job.Error_ := FClient.Last_Error;
    end
  else if not job.Ok then
    Log('分段服务错误: ' + job.Error_)
  else
    begin
      Log(Format('分段完成: %d 个实例，%d ms',
        [Length(job.Detections), FWorker_Elapsed_Ms]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d 框=%d,%d,%d,%d',
          [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
           job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
           job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));

      ai := job.Find_Artifact('overlay.png');
      if ai >= 0 then
        composed := Sam3_Raster_From_Bytes(job.Artifacts[ai].Data, err);
      if composed = nil then
        composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);
    end;

  if inside <> nil then
    FreeAndNil(inside);
  FWorker_Job := job;
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

{ --------------------------------------------------------------------------
  the pack: four files, each usable on its own

  01_mask.png     - the first detection mask exactly as the service sent it
  02_overlay.png  - blended over the photo, for a human
  03_geometry.json- polygon outline plus the measurements
  04_report.md    - Chinese report that lists what was produced and measured
  -------------------------------------------------------------------------- }
procedure T_321_Sam3_Export_Pack_Form.Export_Pack;
var
  dir, base, name_: string;
  i, mask_idx: Integer;
  mask: TMRaster;
  pv: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  err, geo_json: string;
  report: TStringList;
  a: TSam3_Artifact;
begin
  if not FWorker_Job.Ok then
    begin
      Log('没有可用结果，跳过导出');
      Exit;
    end;

  base := Safe_Name(FRequest_Prompt);
  dir := IncludeTrailingPathDelimiter(FPack_Dir + PathDelim + base);
  ForceDirectories(dir);
  Log('导出目录: ' + dir);

  { 01 mask }
  mask := nil;
  mask_idx := FWorker_Job.Find_Detection_Mask(0);
  if mask_idx >= 0 then
    begin
      name_ := dir + '01_mask.png';
      try
        TFile.WriteAllBytes(name_, FWorker_Job.Artifacts[mask_idx].Data);
        Log(Format('01_mask.png 已写出: %d 字节', [Length(
          FWorker_Job.Artifacts[mask_idx].Data)]));
      except
        on e: Exception do
          Log('01_mask.png 写出失败: ' + e.Message);
      end;
      mask := Sam3_Raster_From_Bytes(FWorker_Job.Artifacts[mask_idx].Data, err);
    end
  else
    Log('服务没有回传掩膜，01_mask.png 跳过');

  { 02 overlay }
  pv := FWorker_Preview;
  if pv = nil then
    pv := FPreview;
  if pv <> nil then
    begin
      try
        pv.SaveToPNGFile(dir + '02_overlay.png');
        Log('02_overlay.png 已写出');
      except
        on e: Exception do
          Log('02_overlay.png 写出失败: ' + e.Message);
      end;
    end;

  { 03 geometry }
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
          try
            TFile.WriteAllText(dir + '03_geometry.json', geo_json);
            Log(Format('03_geometry.json 已写出: %d 字符，顶点=%d 孔洞=%d',
              [Length(geo_json), stats.Vertices, stats.Holes]));
          except
            on e: Exception do
              Log('03_geometry.json 写出失败: ' + e.Message);
          end;
        end
      else
        Log('几何提取失败（掩膜可能太小）');
    end;

  { 04 report }
  report := TStringList.Create;
  try
    report.LineBreak := #13#10;
    report.Add('# SAM3 产物包报告');
    report.Add('');
    report.Add(Format('- 提示词：%s', [FRequest_Prompt]));
    report.Add(Format('- 素材图：%s（%dx%d）', [ExtractFileName(FImage_Path),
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
    try
      TFile.WriteAllText(dir + '04_report.md', report.Text);
      Log('04_report.md 已写出');
    except
      on e: Exception do
        Log('04_report.md 写出失败: ' + e.Message);
    end;
  finally
    report.Free;
  end;

  if graph <> nil then
    DisposeObject(graph);
  if mask <> nil then
    FreeAndNil(mask);

  Set_Status('产物包已导出: ' + dir);
end;

procedure T_321_Sam3_Export_Pack_Form.Draw_One(Box: TPaintBox;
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

procedure T_321_Sam3_Export_Pack_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_321_Sam3_Export_Pack_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + Trim(EdPrompt.Text));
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
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 产物包已导出，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_321_Sam3_Export_Pack_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _321 结束 ===');
end;

end.
