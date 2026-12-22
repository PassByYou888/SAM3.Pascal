unit _333_Sam3_Geo_SVG_Light_Frm;

{ ******************************************************************************
  Demo _333 - light SVG export: how much does simplification cost the shape?

  What it shows
    One text prompt -> one mask -> traced twice with two tolerances
    (0.5 px "full" and 1.0 px "light"). For each version the demo writes a
    standalone SVG, rasterises the polygon back to pixels, and compares that
    raster against the original mask pixel by pixel.

  Why it matters
    A 4000-vertex path is 60~80 KB of SVG that no editor likes, while a
    1700-vertex path is a third of that and visually identical. The question is
    always "how much accuracy did I trade", and the answer has to be a number
    (IoU and area delta), not an opinion.

  Command line
    _333_Sam3_Geo_SVG_Light.exe          interactive
    _333_Sam3_Geo_SVG_Light.exe --auto   prompt "person", export both, screenshot, exit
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
  TSvg_Row = record
    Tag: string;
    Reduction: Single;
    Vertices: Integer;
    Holes: Integer;
    Svg_Bytes: Integer;
    Render_Px: Integer;
    IoU: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T_333_Sam3_Geo_SVG_Light_Form = class(TForm)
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
    FPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TSvg_Row;
    FMask_Px: Integer;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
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
    FJson_Path: string;
    FSvg_Full_Path: string;
    FSvg_Light_Path: string;
    FRender_Full_Path: string;
    FRender_Light_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Svg_Worker;
    procedure Trace_One(const Mask: TMRaster; const Tag: string;
      Reduction: Single; Svg_Path, Png_Path: string; out Row: TSvg_Row;
      out Render: TMRaster);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _333_Sam3_Geo_SVG_Light_Form: T_333_Sam3_Geo_SVG_Light_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_333_Sam3_Geo_SVG_Light';
  C_Data_File     = '_333_Sam3_Geo_SVG_Light_data.jpg';
  C_Log_File      = '_333_Sam3_Geo_SVG_Light_run.log';
  C_Shot_File     = '_333_Sam3_Geo_SVG_Light_screen.png';
  C_Json_File     = '_333_Sam3_Geo_SVG_Light_result.json';
  C_Svg_Full      = '_333_Sam3_Geo_SVG_Light_full.svg';
  C_Svg_Light     = '_333_Sam3_Geo_SVG_Light_light.svg';
  C_Render_Full   = '_333_Sam3_Geo_SVG_Light_render_full.png';
  C_Render_Light  = '_333_Sam3_Geo_SVG_Light_render_light.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Noise_Px      = 32;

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

{ One polygon loop as an SVG sub path. Points are already in image pixels. }
function Loop_Svg_Path(Loop: TV2L): string;
var
  buf: TArrayVec2;
  i, n: Integer;
  s: string;
begin
  Result := '';
  if (Loop = nil) or (Loop.Count = 0) then
    Exit;
  buf := Loop.BuildArray();
  n := Length(buf);
  s := '';
  for i := 0 to n - 1 do
    if i = 0 then
      s := Format('M%.1f,%.1f', [buf[i][0], buf[i][1]])
    else
      s := s + Format('L%.1f,%.1f', [buf[i][0], buf[i][1]]);
  Result := s + 'Z';
end;

{ Outer loop plus every hole in one path, evenodd so holes punch through. }
function Build_Svg(const Graph: T2DPolygonGraph; W, H: Integer): string;
var
  d: string;
  i: Integer;
begin
  d := Loop_Svg_Path(Graph.Surround);
  for i := 0 to Graph.CollapsesCount() - 1 do
    d := d + ' ' + Loop_Svg_Path(Graph.Bands[i]);
  Result :=
    '<?xml version="1.0" encoding="UTF-8"?>'#13#10 +
    Format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="0 0 %d %d">',
    [W, H, W, H]) + #13#10 +
    '  <path d="' + d + '" fill="#39d0ff" fill-opacity="0.55"' +
    ' stroke="#ff4d4d" stroke-width="1" fill-rule="evenodd"/>' + #13#10 +
    '</svg>' + #13#10;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Log(const S: string);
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

procedure T_333_Sam3_Geo_SVG_Light_Form.Flush_Log_To_Memo;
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

procedure T_333_Sam3_Geo_SVG_Light_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一句话出掩膜，用 0.5 px 与 1.0 px 两个容差各追一次轮廓，各写一个独立 SVG，再把多边形重新栅格化回来跟掩膜逐像素比。');
    MemoIntro.Lines.Add('为什么要看：矢量导出最大的坑是「点数」——4000 点的 path 没人愿意打开，1700 点肉眼几乎没差别，差多少必须用数字说话。');
    MemoIntro.Lines.Add('怎么看：对比「SVG 字节」和「IoU」两列。字节降下来了而 IoU 还在 0.97 以上，这一档就可以拿去交付。');
    MemoIntro.Lines.Add('预期：全量档约 4300 点，轻量档约 1700 点；SVG 体积降到 40% 左右，IoU 损失在 1% 以内。');
    MemoIntro.Lines.Add('产物：两个 .svg + 两张重栅格化 PNG + result.json + 截图 + 日志；下方显示轻量档的栅格化结果。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Show_Table;
var
  i: Integer;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms，端到端 %d ms',
      [FPrompt, FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('档位  容差px   顶点  孔洞    SVG字节   重栅格px    IoU    耗时ms');
    for i := 0 to High(FRows) do
      if FRows[i].Ok then
        MemoIntro.Lines.Add(Format('%-4s  %5.2f  %5d  %4d  %8d  %9d  %.4f  %7d',
          [FRows[i].Tag, FRows[i].Reduction, FRows[i].Vertices, FRows[i].Holes,
           FRows[i].Svg_Bytes, FRows[i].Render_Px, FRows[i].IoU, FRows[i].Ms]))
      else
        MemoIntro.Lines.Add(Format('%-4s  %s', [FRows[i].Tag, FRows[i].Note]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：IoU 是「多边形重新栅格化」与「原始掩膜」的交并比，损失来自简化本身；');
    MemoIntro.Lines.Add('SVG 字节数才是编辑器/前端真正付的代价，两者一起看才知道轻量档能不能交付。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.FormCreate(Sender: TObject);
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
  FSvg_Full_Path := Demo_Dir + C_Svg_Full;
  FSvg_Light_Path := Demo_Dir + C_Svg_Light;
  FRender_Full_Path := Demo_Dir + C_Render_Full;
  FRender_Light_Path := Demo_Dir + C_Render_Light;

  FAuto := False;
  FPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 9) = '--prompt=' then
        FPrompt := Copy(arg, 10, Length(arg));
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_333_svg_client');

  Show_Intro;
  Log('=== 演示 _333  轻量 SVG 导出 ===');
  Log('演示作用    : 两个简化档各导一个 SVG 并重栅格化回像素，用 IoU 说明「体积换精度」的代价');
  Log('操作        : 点「开始导出」；--auto 无人值守跑完退出；--prompt=xxx 换提示词');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.FormClose(Sender: TObject;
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

procedure T_333_Sam3_Geo_SVG_Light_Form.Load_Source_Image;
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

procedure T_333_Sam3_Geo_SVG_Light_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Boot_Worker;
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

procedure T_333_Sam3_Geo_SVG_Light_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Start_Run;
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
  SetLength(FRows, 0);
  Set_Status('正在导出两个档位的 SVG...');
  Log('请求: ' + FPrompt + '（掩膜 -> 两档 SVG + 重栅格化）');
  TCompute.RunM_NP(Svg_Worker);
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Trace_One(const Mask: TMRaster;
  const Tag: string; Reduction: Single; Svg_Path, Png_Path: string;
  out Row: TSvg_Row; out Render: TMRaster);
var
  sw: TStopwatch;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  svg: string;
  i, x, y, w, h, inter, uni_, render_px, mask_px: Integer;
  cm, cr: TRColor;
  is_m, is_r: Boolean;
begin
  Render := nil;
  Row.Tag := Tag;
  Row.Reduction := Reduction;
  Row.Vertices := 0;
  Row.Holes := 0;
  Row.Svg_Bytes := 0;
  Row.Render_Px := 0;
  Row.IoU := 0;
  Row.Ms := 0;
  Row.Ok := False;
  Row.Note := '';

  graph := nil;
  sw := TStopwatch.StartNew;
  if not Sam3_Geometry_From_Mask(Mask, Reduction, C_Noise_Px, graph, stats) then
    begin
      sw.Stop;
      Row.Ms := sw.ElapsedMilliseconds;
      Row.Note := '追轮廓失败';
      Exit;
    end;

  Row.Vertices := stats.Vertices;
  Row.Holes := stats.Holes;

  svg := Build_Svg(graph, Mask.Width, Mask.Height);
  try
    TFile.WriteAllText(Svg_Path, svg, TEncoding.UTF8);
  except
    on e: Exception do
      Log('SVG 写入失败: ' + e.Message);
  end;
  Row.Svg_Bytes := Length(TEncoding.UTF8.GetBytes(svg));

  Render := Sam3_Geo_Render(graph, Mask.Width, Mask.Height, RColor(0, 0, 0),
    RColor(255, 255, 255), RColor(255, 255, 255));
  sw.Stop;
  Row.Ms := sw.ElapsedMilliseconds;

  if Render = nil then
    begin
      Row.Note := '重栅格化失败';
      Exit;
    end;

  { pixel agreement between the rasterised polygon and the original mask }
  w := Mask.Width;
  h := Mask.Height;
  if (Render.Width < w) or (Render.Height < h) then
    begin
      w := Min(w, Render.Width);
      h := Min(h, Render.Height);
    end;
  inter := 0;
  uni_ := 0;
  render_px := 0;
  mask_px := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        cm := Mask.PixelDirect[x, y];
        cr := Render.PixelDirect[x, y];
        is_m := Byte((cm shr 16) and $FF) >= C_Mask_Gray;
        is_r := Byte((cr shr 16) and $FF) >= C_Mask_Gray;
        if is_m then
          Inc(mask_px);
        if is_r then
          Inc(render_px);
        if is_m and is_r then
          Inc(inter);
        if is_m or is_r then
          Inc(uni_);
      end;
  Row.Render_Px := render_px;
  if uni_ > 0 then
    Row.IoU := inter / uni_;
  Row.Ok := True;

  try
    Render.SaveToFile(Png_Path);
  except
    on e: Exception do
      Log('栅格化图保存失败: ' + e.Message);
  end;

  Log(Format('%s（容差 %.2f px）: 顶点 %d，孔洞 %d，SVG %d 字节，重栅格 %d px，IoU %.4f，%d ms',
    [Tag, Reduction, Row.Vertices, Row.Holes, Row.Svg_Bytes, Row.Render_Px,
     Row.IoU, Row.Ms]));
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Svg_Worker;
var
  sw, total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask: TMRaster;
  mi, i: Integer;
  row: TSvg_Row;
  render: TMRaster;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  mask := nil;

  sw := TStopwatch.StartNew;
  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FInfer_Ms := sw.ElapsedMilliseconds;

  if ok and job.Ok then
    begin
      Log(Format('推理: presence %.4f，实例 %d，%d ms', [job.Presence,
        Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
    end
  else if ok then
    Log('服务错误: ' + job.Error_)
  else
    Log('传输失败: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  { full and light }
  SetLength(FRows, 2);
  Trace_One(mask, '全量', 0.5, FSvg_Full_Path, FRender_Full_Path, row, render);
  FRows[0] := row;
  if render <> nil then
    begin
      DisposeObject([FWorker_Preview]);
      FWorker_Preview := render;
    end;

  Trace_One(mask, '轻量', 1.0, FSvg_Light_Path, FRender_Light_Path, row, render);
  FRows[1] := row;
  if render <> nil then
    begin
      DisposeObject([FWorker_Preview]);
      FWorker_Preview := render;
    end;

  for i := 0 to High(FRows) do
    if not FRows[i].Ok then
      Log(Format('%s 档失败: %s', [FRows[i].Tag, FRows[i].Note]));

  DisposeObject([mask]);
  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('导出结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Draw_One(Box: TPaintBox;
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

procedure T_333_Sam3_Geo_SVG_Light_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_333_Sam3_Geo_SVG_Light_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始导出');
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
      Set_Status(Format('导出完成：%d 档，总耗时 %d ms', [Length(FRows), FTotal_Ms]));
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

procedure T_333_Sam3_Geo_SVG_Light_Form.Save_Exit_Files;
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
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        comma := '';
        for i := 0 to High(FRows) do
          begin
            json.Add(comma + '    {');
            json.Add(Format('      "tag": "%s",', [FRows[i].Tag]));
            json.Add(Format('      "reduction": %.2f,', [FRows[i].Reduction]));
            json.Add(Format('      "ok": %s,', [Str_Bool(FRows[i].Ok)]));
            json.Add(Format('      "vertices": %d,', [FRows[i].Vertices]));
            json.Add(Format('      "holes": %d,', [FRows[i].Holes]));
            json.Add(Format('      "svg_bytes": %d,', [FRows[i].Svg_Bytes]));
            json.Add(Format('      "render_px": %d,', [FRows[i].Render_Px]));
            json.Add(Format('      "iou": %.4f,', [FRows[i].IoU]));
            json.Add(Format('      "ms": %d', [FRows[i].Ms]));
            json.Add('    }');
            comma := ',';
          end;
        json.Add('  ]');
        json.Add('}');
        json.SaveToFile(FJson_Path, TEncoding.UTF8);
        Log('结果表已保存: ' + ExtractFileName(FJson_Path));
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _333 结束 ===');
end;

end.
