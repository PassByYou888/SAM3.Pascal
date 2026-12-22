unit _324_Sam3_Geometry_SVG_Frm;

{ ******************************************************************************
  Demo _324 - mask to vector SVG.

  What it shows
    1. One text prompt produces a detection mask, the mask is traced into a
       polygon graph, and the graph becomes an SVG file on disk.
    2. The screen shows the rasterised polygon graph, not the photo: if the
       picture looks right, the vector really carries the shape and the mask
       bytes are no longer needed downstream.
    3. The table reports what the file is worth: vertex count, hole count,
       polygon area, perimeter, solidity and the size of the SVG text.

  Why it matters
    A PNG mask is tied to the resolution it was produced at; an SVG outline can
    be scaled, edited in a vector tool, diffed as text, or pasted into a report.
    Holes are written into the same path and painted with the even-odd rule, so
    a ring shaped mask stays a ring instead of becoming a filled disc.

  Command line
    _324_Sam3_Geometry_SVG.exe               interactive
    _324_Sam3_Geometry_SVG.exe --auto        prompt "person", save, exit
    _324_Sam3_Geometry_SVG.exe --auto=shirt  any single prompt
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Geometry, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_324_Sam3_Geometry_SVG_Form = class(TForm)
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
    FInstances: Integer;
    FVerts: Integer;
    FHoles: Integer;
    FPoly_Area: Double;
    FPerimeter: Double;
    FSolidity: Double;
    FRect_Fill: Double;
    FMask_Px: Int64;
    FSvg_Bytes: Integer;
    FSvg_Paths: Integer;
    FSvg_Note: string;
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
    FSvg_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Svg_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _324_Sam3_Geometry_SVG_Form: T_324_Sam3_Geometry_SVG_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_324_Sam3_Geometry_SVG';
  C_Data_File     = '_324_Sam3_Geometry_SVG_data.jpg';
  C_Log_File      = '_324_Sam3_Geometry_SVG_run.log';
  C_Shot_File     = '_324_Sam3_Geometry_SVG_screen.png';
  C_Json_File     = '_324_Sam3_Geometry_SVG_result.json';
  C_Svg_File      = '_324_Sam3_Geometry_SVG_outline.svg';
  C_Render_File   = '_324_Sam3_Geometry_SVG_render.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 5000;
  C_Max_Points    = 3000;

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

{ One closed loop as an SVG path command list. Step > 1 decimates, which keeps
  the file small without moving the outline by more than a pixel. }
function Loop_To_Svg_Path(Loop: TV2L; Max_Points: Integer): string;
var
  buf: TArrayVec2;
  i, n, step: Integer;
  s: string;
  fs: TFormatSettings;
begin
  Result := '';
  if (Loop = nil) or (Loop.Count = 0) then
    Exit;
  buf := Loop.BuildArray();
  n := Length(buf);
  if n = 0 then
    Exit;
  step := 1;
  if (Max_Points > 0) and (n > Max_Points) then
    step := (n + Max_Points - 1) div Max_Points;

  fs := TFormatSettings.Create;
  fs.DecimalSeparator := '.';
  fs.ThousandSeparator := #0;

  s := '';
  i := 0;
  while i < n do
    begin
      if i = 0 then
        s := Format('M%.1f %.1f', [buf[i][0], buf[i][1]], fs)
      else
        s := s + Format(' L%.1f %.1f', [buf[i][0], buf[i][1]], fs);
      Inc(i, step);
    end;
  if s <> '' then
    s := s + ' Z';
  Result := s;
end;

{ Whole graph as a single path: the outer ring plus every hole, painted with
  fill-rule evenodd so the holes really cut the fill. }
function Graph_To_Svg(const Graph: T2DPolygonGraph; W, H: Integer;
  Max_Points: Integer; const Caption: string; out Path_Count: Integer): string;
var
  d, t: string;
  i: Integer;
begin
  Path_Count := 0;
  d := '';
  if Graph <> nil then
    begin
      t := Loop_To_Svg_Path(Graph.Surround, Max_Points);
      if t <> '' then
        begin
          d := t;
          Inc(Path_Count);
        end;
      for i := 0 to Graph.CollapsesCount() - 1 do
        begin
          t := Loop_To_Svg_Path(Graph.Bands[i], Max_Points);
          if t <> '' then
            begin
              if d <> '' then
                d := d + ' ';
              d := d + t;
              Inc(Path_Count);
            end;
        end;
    end;

  Result :=
    '<?xml version="1.0" encoding="UTF-8"?>' + #13#10 +
    '<svg xmlns="http://www.w3.org/2000/svg" width="' + IntToStr(W) +
    '" height="' + IntToStr(H) + '" viewBox="0 0 ' + IntToStr(W) + ' ' +
    IntToStr(H) + '">' + #13#10 +
    '  <title>' + Caption + '</title>' + #13#10 +
    '  <rect width="100%" height="100%" fill="#101014"/>' + #13#10 +
    '  <path d="' + d + '" fill="#ff6a2b" fill-opacity="0.55" ' +
    'fill-rule="evenodd" stroke="#ffd2b8" stroke-width="1.5" ' +
    'stroke-linejoin="round"/>' + #13#10 +
    '</svg>' + #13#10;
end;

procedure T_324_Sam3_Geometry_SVG_Form.Log(const S: string);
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

procedure T_324_Sam3_Geometry_SVG_Form.Flush_Log_To_Memo;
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

procedure T_324_Sam3_Geometry_SVG_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_324_Sam3_Geometry_SVG_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：文本分割出一张掩膜 → 追成多边形图 → 写成 SVG 矢量文件，同时把矢量重新栅格化贴在界面上。');
    MemoIntro.Lines.Add('为什么要看：界面显示的是"矢量画出来的形状"，不是原照片。图对了，就说明矢量确实承载了形状。');
    MemoIntro.Lines.Add('孔洞处理：外环和所有孔洞写在同一条 path 里，用 fill-rule=evenodd 上色，环形的掩膜不会变成实心饼。');
    MemoIntro.Lines.Add('产物：outline.svg（浏览器/Inkscape 可直接打开）+ render.png + 结果 JSON + 截图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_324_Sam3_Geometry_SVG_Form.Show_Table;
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
    MemoIntro.Lines.Add(Format('提示词 "%s"   画面 %dx%d   实例 %d',
      [FPrompt, FSource.Width, FSource.Height, FInstances]));
    MemoIntro.Lines.Add(Format('presence %.4f   掩膜像素 %d',
      [FPresence, FMask_Px]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('多边形顶点 : %d（每环最多 %d 点）',
      [FVerts, C_Max_Points]));
    MemoIntro.Lines.Add(Format('孔洞       : %d', [FHoles]));
    MemoIntro.Lines.Add(Format('多边形面积 : %.0f px2   周长 %.0f px',
      [FPoly_Area, FPerimeter]));
    MemoIntro.Lines.Add(Format('实心度     : %.4f   矩形填充率 %.4f',
      [FSolidity, FRect_Fill]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('SVG        : %d 字节 / %d 条子路径',
      [FSvg_Bytes, FSvg_Paths]));
    if FMask_Px > 0 then
      MemoIntro.Lines.Add(Format('形状一致性 : 多边形面积 / 掩膜像素 = %.3f（1.000 为完全一致）',
        [FPoly_Area / FMask_Px]));
    MemoIntro.Lines.Add(Format('端到端耗时 : %d ms', [FTotal_Ms]));
    MemoIntro.Lines.Add('文件       : ' + ExtractFileName(FSvg_Path));
    if FSvg_Note <> '' then
      MemoIntro.Lines.Add('说明       : ' + FSvg_Note);
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_324_Sam3_Geometry_SVG_Form.FormCreate(Sender: TObject);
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
  FSvg_Path := Demo_Dir + C_Svg_File;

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
  FInstances := 0;
  FVerts := 0;
  FHoles := 0;
  FPoly_Area := 0;
  FPerimeter := 0;
  FSolidity := 0;
  FRect_Fill := 0;
  FMask_Px := 0;
  FSvg_Bytes := 0;
  FSvg_Paths := 0;
  FSvg_Note := '';
  FTotal_Ms := 0;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_324_svg_client');

  Show_Intro;
  Log('=== 演示 _324  SAM3 掩膜转 SVG 矢量 ===');
  Log('演示作用    : 掩膜 → 多边形图 → SVG 文件，验证矢量能独立承载形状（含孔洞）');
  Log('操作        : 填一个英文提示词 → 点「生成矢量」；--auto 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_324_Sam3_Geometry_SVG_Form.FormClose(Sender: TObject;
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

procedure T_324_Sam3_Geometry_SVG_Form.Load_Source_Image;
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

procedure T_324_Sam3_Geometry_SVG_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_324_Sam3_Geometry_SVG_Form.Boot_Worker;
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

procedure T_324_Sam3_Geometry_SVG_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_324_Sam3_Geometry_SVG_Form.Start_Run;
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
  Set_Status('正在分割并转矢量...');
  Log('请求: 提示词 "' + FPrompt + '" 掩膜开 / 只要 1 个实例');
  TCompute.RunM_NP(Svg_Worker);
end;

procedure T_324_Sam3_Geometry_SVG_Form.Svg_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok, ok_geo: Boolean;
  err, svg: string;
  mask: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  render: TMRaster;
  mi, i, paths, pruned: Integer;
  px: Int64;
begin
  graph := nil;
  mask := nil;
  render := nil;
  err := '';
  sw := TStopwatch.StartNew;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Overlay := False;
  { flag 8 is what makes the service push det_<n>.mask.png; flag 1 alone only
    makes it compute the mask (mask_area / mask_bbox) without sending the PNG. }
  p.Want_Det_Png := True;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  if not ok then
    begin
      sw.Stop;
      FTotal_Ms := sw.ElapsedMilliseconds;
      Log('传输失败: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      sw.Stop;
      FTotal_Ms := sw.ElapsedMilliseconds;
      Log('服务错误: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  px := 0;
  for i := 0 to Length(job.Detections) - 1 do
    px := px + job.Detections[i].Mask_Area;

  FPresence := job.Presence;
  FInstances := Length(job.Detections);
  FMask_Px := px;

  mi := job.Find_Detection_Mask(0);
  if mi < 0 then
    begin
      sw.Stop;
      FTotal_Ms := sw.ElapsedMilliseconds;
      Log('没有掩膜 artifact: 提示词可能没命中（presence=' +
        FormatFloat('0.0000', FPresence) + '）');
      FSvg_Note := '没有掩膜，无法转矢量';
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if mask = nil then
    begin
      sw.Stop;
      FTotal_Ms := sw.ElapsedMilliseconds;
      Log('掩膜解码失败: ' + err);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  ok_geo := Sam3_Geometry_From_Mask(mask, 0.75, 32, graph, stats);
  if (not ok_geo) or (graph = nil) then
    begin
      sw.Stop;
      FTotal_Ms := sw.ElapsedMilliseconds;
      Log('几何提取失败（掩膜可能是空的）');
      FSvg_Note := '几何提取失败';
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  { Tracing a soft model boundary always leaves a swarm of pin sized pockets;
    they are noise, and in a vector they turn into hair. Drop them before both
    the measurements and the file, so the numbers describe the shape the eye sees. }
  pruned := Sam3_Geo_Prune_Small_Holes(graph, 200);
  if pruned > 0 then
    begin
      Sam3_Geo_Stats_Of(graph, -1, stats);
      Log(Format('孔洞剪枝: 去掉 %d 个小于 200 px2 的孔洞', [pruned]));
    end;

  FVerts := stats.Vertices;
  FHoles := stats.Holes;
  FPoly_Area := stats.Poly_Area;
  FPerimeter := stats.Perimeter;
  FSolidity := stats.Solidity;
  FRect_Fill := stats.Rect_Fill;

  svg := Graph_To_Svg(graph, mask.Width, mask.Height, C_Max_Points, FPrompt,
    paths);
  FSvg_Paths := paths;
  FSvg_Bytes := Length(svg);
  try
    TFile.WriteAllText(FSvg_Path, svg, TEncoding.UTF8);
    Log(Format('SVG 已写出: %s (%d 字节, %d 条子路径, 画布 %dx%d)',
      [C_Svg_File, FSvg_Bytes, FSvg_Paths, mask.Width, mask.Height]));
  except
    on e: Exception do
      begin
        Log('SVG 写盘失败: ' + e.Message);
        FSvg_Note := '写盘失败: ' + e.Message;
      end;
  end;

  render := Sam3_Geo_Render(graph, mask.Width, mask.Height,
    RColor(16, 16, 20), RColor(255, 106, 43), RColor(255, 210, 184));
  if render <> nil then
    begin
      try
        render.SaveToPNGFile(Demo_Dir + C_Render_File);
        Log('矢量栅格化预览已保存: ' + C_Render_File);
      except
        on e: Exception do
          Log('预览保存失败: ' + e.Message);
      end;
    end;

  sw.Stop;
  FTotal_Ms := sw.ElapsedMilliseconds;
  FRan := True;

  Log(Format('完成: 顶点=%d 孔洞=%d 面积=%.0f 周长=%.0f 实心度=%.4f 端到端=%d ms',
    [FVerts, FHoles, FPoly_Area, FPerimeter, FSolidity, FTotal_Ms]));

  DisposeObject([graph, mask]);
  FWorker_Preview := render;
  FWorker_Done := True;
end;

procedure T_324_Sam3_Geometry_SVG_Form.Draw_One(Box: TPaintBox;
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

procedure T_324_Sam3_Geometry_SVG_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_324_Sam3_Geometry_SVG_Form.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('完成：顶点 %d，孔洞 %d，SVG %d 字节',
        [FVerts, FHoles, FSvg_Bytes]));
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

procedure T_324_Sam3_Geometry_SVG_Form.Save_Exit_Files;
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
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "mask_px": %d,', [FMask_Px]));
        json.Add(Format('  "vertices": %d,', [FVerts]));
        json.Add(Format('  "holes": %d,', [FHoles]));
        json.Add(Format('  "poly_area": %.1f,', [FPoly_Area]));
        json.Add(Format('  "perimeter": %.1f,', [FPerimeter]));
        json.Add(Format('  "solidity": %.4f,', [FSolidity]));
        json.Add(Format('  "svg_bytes": %d,', [FSvg_Bytes]));
        json.Add(Format('  "svg_subpaths": %d,', [FSvg_Paths]));
        if FMask_Px > 0 then
          json.Add(Format('  "area_ratio": %.4f,', [FPoly_Area / FMask_Px]));
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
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
  Log('=== 演示 _324 结束 ===');
end;

end.
