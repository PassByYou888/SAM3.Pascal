unit _324_Sam3_Geometry_SVGForm;

{ Demo 324 - mask to vector SVG (Lazarus / LCL port).

  What the user sees
    The result pane shows the polygon graph rasterised back into a picture: same
    canvas size as the mask, dark background, translucent orange fill, pale
    outline.  It is not the photo.  If this picture has the silhouette the photo
    had, the vector alone is enough downstream - the mask bytes are no longer
    needed.
    The table above it reports what the file is worth: vertex count, hole count,
    polygon area and perimeter, solidity, rect fill ratio, SVG size in bytes and
    sub-paths, and the ratio polygon area / mask pixels.  That last number is the
    honest one: a value near 1.000 means the outline encloses exactly the pixels
    the mask had; 0.85 would mean the tracing rounded a thin limb away.

  Why it matters
    A PNG mask is tied to the resolution it was produced at.  An SVG outline can
    be scaled, edited in a vector tool, diffed as text, pasted into a report.
    Holes are appended to the same path and painted with fill-rule evenodd, so a
    ring stays a ring instead of becoming a filled disc.

  What the port changed
    * TPaintBox -> one TDrawEngine_OpenGL surface; the render event is bound in
      FormCreate and the class registered in initialization (an .lfm may not
      name TDrawEngine_OpenGL events - it raises EReadError before the window
      exists)
    * TStopwatch -> GetTickCount64
    * TFile.ReadAllBytes / WriteAllText -> Sam3ReadFileBytes / Sam3WriteFileText
      (the latter writes UTF-8 with CR+LF and never raises on a read-only folder)
    * Sam3_Exe_Dir + fixed names -> Sam3SideFile(<suffix>), so no absolute path
      anywhere and the pair exe + files can be copied to any folder
    * Sam3_Geometry_From_Mask_Multi is the call used here: a mask can contain more
      than one region (an object around a hole that itself contains something, a
      subject split by an occluder) and the single-graph call returned only the
      largest one while still reporting success.  Every region is written into the
      SVG, all loops share one evenodd path, so nesting resolves by crossing parity.

  Files, all beside the exe:
    _324_Sam3_Geometry_SVG_data.jpg        in
    _324_Sam3_Geometry_SVG_outline.svg     the vector, opens in any browser
    _324_Sam3_Geometry_SVG_render.png      the same vector rasterised by us
    _324_Sam3_Geometry_SVG_result.json     the numbers in the table
    _324_Sam3_Geometry_SVG_run.log         log
    _324_Sam3_Geometry_SVG_service.log     service stdout, when launched here
    _324_Sam3_Geometry_SVG_screen.png      screenshot taken by the program }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Geometry, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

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
  { Points per loop kept in the SVG.  A traced model boundary can carry tens of
    thousands of points; one decimal is a tenth of a pixel, so decimating to this
    budget moves the outline by less than a pixel and keeps the file readable. }
  C_Max_Points    = 3000;
  { Tracing parameters, identical to the Delphi demo. }
  C_Reduction     = 0.75;
  C_Noise_Px      = 32;
  { Holes under this area (px2) are model noise, not shape. }
  C_Hole_Min      = 200;

type
  T324GeometrySvgForm = class(TForm)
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
    FInstances: Integer;
    FRegions: Integer;
    FVerts: Integer;
    FHoles: Integer;
    FPruned: Integer;
    FPoly_Area: Double;
    FPerimeter: Double;
    FSolidity: Double;
    FRect_Fill: Double;
    FMask_Px: Int64;
    FSvg_Bytes: Int64;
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
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Svg_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeometrySvgForm: T324GeometrySvgForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ One closed loop as an SVG path command list.  Step > 1 decimates the loop,
  which keeps the file small without moving the outline by more than a pixel.

  The decimal separator is forced to ".": on a machine whose locale uses "," a
  plain Format('%.1f') would emit "M12,5 34,7" - a valid SVG path whose numbers
  are all wrong, and no error anywhere. }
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

  fs := DefaultFormatSettings;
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

{ Whole traced mask as one path: every region's outer ring plus every hole, painted
  with fill-rule evenodd.

  Two decisions worth stating out loud:

  * All loops share one `d`.  Even-odd counts crossings, so nesting resolves by
    itself: level 1 filled, level 2 (hole) empty, level 3 (an island inside a hole)
    filled again.  Writing only the largest region was the old behaviour and it
    produced a file that looked complete while silently dropping geometry.
  * evenodd instead of the default nonzero: a traced hole and its outer ring come
    from the same tracer and do not carry opposite winding on every backend, and with
    nonzero a same-direction hole would fill solid. }
function Graph_To_Svg(const Graphs: TSam3_Geo_GraphArray; W, H: Integer;
  Max_Points: Integer; const Caption: string; out Path_Count: Integer;
  out Region_Count: Integer): string;
var
  d, t: string;
  i, j: Integer;
begin
  Path_Count := 0;
  Region_Count := 0;
  d := '';
  for i := 0 to High(Graphs) do
    begin
      if Graphs[i] = nil then
        Continue;
      t := Loop_To_Svg_Path(Graphs[i].Surround, Max_Points);
      if t <> '' then
        begin
          if d <> '' then
            d := d + ' ';
          d := d + t;
          Inc(Path_Count);
          Inc(Region_Count);
        end;
      for j := 0 to Graphs[i].CollapsesCount() - 1 do
        begin
          t := Loop_To_Svg_Path(Graphs[i].Bands[j], Max_Points);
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

procedure T324GeometrySvgForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T324GeometrySvgForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T324GeometrySvgForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：文本分割出一张掩膜 → 追成多边形图 → 写成 SVG 矢量文件，同时把矢量重新栅格化贴在界面上。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【生成矢量】→ 上方表格给区域/顶点/孔洞/面积/SVG 字节数，下方是矢量重新栅格化的结果。');
    memoIntro.Lines.Add('为什么要看：界面显示的是"矢量画出来的形状"，不是原照片。图对了，就说明矢量确实承载了形状。');
    memoIntro.Lines.Add('孔洞处理：外环和所有孔洞写在同一条 path 里，用 fill-rule=evenodd 上色，环形的掩膜不会变成实心饼。');
    memoIntro.Lines.Add('多区域：一个掩膜可能被切成好几块（被遮挡、洞里有岛）。每块区域都独立成环，全部写进同一个 path，靠奇偶规则自动决定哪层该填、哪层该空。');
    memoIntro.Lines.Add('产物：outline.svg（浏览器/Inkscape 可直接打开）+ render.png + 结果 JSON + 截图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T324GeometrySvgForm.Show_Table;
var
  rows: TStringList;
  i: Integer;
  ratio: Double;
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
        rows.Add(Format('提示词 "%s"   画面 %dx%d   实例 %d',
          [FPrompt, FSource.Width, FSource.Height, FInstances]));
        rows.Add(Format('presence %.4f   掩膜像素 %d', [FPresence, FMask_Px]));
        rows.Add('');
        rows.Add(Format('区域        : %d（每个区域独立外环，洞中岛也单独成环）',
          [FRegions]));
        rows.Add(Format('顶点        : %d（每环最多 %d 点）',
          [FVerts, C_Max_Points]));
        rows.Add(Format('孔洞        : %d（另剪掉 %d 个小子 %d px2 的噪声孔）',
          [FHoles, FPruned, C_Hole_Min]));
        rows.Add(Format('多边形面积  : %.0f px2   周长 %.0f px',
          [FPoly_Area, FPerimeter]));
        rows.Add(Format('实心度      : %.4f   矩形填充率 %.4f',
          [FSolidity, FRect_Fill]));
        rows.Add('');
        rows.Add(Format('SVG 文件    : %d 字节 / %d 条子路径（%d 个区域）',
          [FSvg_Bytes, FSvg_Paths, FRegions]));
        if FMask_Px > 0 then
          begin
            ratio := FPoly_Area / FMask_Px;
            rows.Add(Format('形状一致性  : %.3f（多边形面积 / 掩膜像素，1.000 为完全一致）',
              [ratio]));
          end;
        rows.Add(Format('耗时        : %d ms', [FTotal_Ms]));
        rows.Add('输出        : ' + C_Svg_File);
        if FSvg_Note <> '' then
          rows.Add('说明        : ' + FSvg_Note);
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

procedure T324GeometrySvgForm.FormCreate(Sender: TObject);
var
  img_path: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _324  SAM3 mask to SVG outline ===');

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', 'person');
  edWords.Text := FAutoPrompt;
  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FInstances := 0;
  FRegions := 0;
  FVerts := 0;
  FHoles := 0;
  FPruned := 0;
  FPoly_Area := 0;
  FPerimeter := 0;
  FSolidity := 0;
  FRect_Fill := 0;
  FMask_Px := 0;
  FSvg_Bytes := 0;
  FSvg_Paths := 0;
  FSvg_Note := '';
  FTotal_Ms := 0;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_324_svg_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : mask -> polygon graph -> SVG file, multi region, hole preserving');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FPrompt);
  Log('auto mode   : ' + Str_Bool(FAuto));
  Log(Format('trace setup : reduction=%.2f noise=%d px holes<%d px2 pruned ' +
    'max_points=%d', [C_Reduction, C_Noise_Px, C_Hole_Min, C_Max_Points]));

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

procedure T324GeometrySvgForm.FormClose(Sender: TObject;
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

procedure T324GeometrySvgForm.Load_Source_Image;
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

procedure T324GeometrySvgForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T324GeometrySvgForm.Boot_Worker;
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

procedure T324GeometrySvgForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T324GeometrySvgForm.Start_Run;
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
  Set_Status('正在分割并转矢量...');
  Log(Format('request: prompt "%s" masks=on want_det_png=on max_keep=1',
    [FPrompt]));
  TCompute.RunM_NP(@Svg_Worker);
end;

{ One mask in, one SVG out.

  Want_Det_Png (flag 8) is what makes the service push det_<n>.mask.png; asking
  only for Want_Detection_Masks computes mask area and bbox but sends no PNG, and
  tracing needs the pixels. }
procedure T324GeometrySvgForm.Svg_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
  ok, ok_geo: Boolean;
  err, svg: string;
  mask, render: TMRaster;
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  mi, i, paths, regions, pool_px: Integer;
  px: Int64;
begin
  SetLength(graphs, 0);
  mask := nil;
  render := nil;
  err := '';
  t0 := GetTickCount64;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Overlay := False;
  p.Want_Det_Png := True;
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

  px := 0;
  for i := 0 to Length(job.Detections) - 1 do
    px := px + job.Detections[i].Mask_Area;

  FPresence := job.Presence;
  FInstances := Length(job.Detections);
  FMask_Px := px;

  mi := job.Find_Detection_Mask(0);
  if mi < 0 then
    begin
      Log('no mask artifact: the prompt probably did not hit (presence=' +
        FormatFloat('0.0000', FPresence) + ')');
      FSvg_Note := '没有掩膜，无法转矢量';
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if mask = nil then
    begin
      Log('mask decode failed: ' + err);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  { Multi: a mask is not always one blob.  A person seen through a railing, a cup with
    a handle gap, an animal with a detached leg all trace into several regions, and the
    single-region call returned only the biggest one while reporting success. }
  ok_geo := Sam3_Geometry_From_Mask_Multi(mask, C_Reduction, C_Noise_Px, graphs, stats);
  if (not ok_geo) or (Length(graphs) = 0) then
    begin
      Log('tracing failed (an empty mask traces to nothing)');
      FSvg_Note := '几何提取失败';
      DisposeObject([mask]);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  pool_px := stats.Pool_Px;

  { Tracing a soft model boundary always leaves a swarm of pin sized pockets;
    they are noise, and in a vector they turn into hair.  Drop them before both
    the measurements and the file, so the numbers describe the shape the eye
    sees.  Mask_Px = -1 keeps the pixel count that came with the job instead of
    re-measuring the raster. }
  FPruned := 0;
  for i := 0 to High(graphs) do
    FPruned := FPruned + Sam3_Geo_Prune_Small_Holes(graphs[i], C_Hole_Min);

  { Re-aggregate after pruning: the multi call measured the loops before the small
    holes were removed, so holes/vertices/area would describe a shape that is no
    longer in the file. }
  Sam3_Geo_Stats_Of_Multi(graphs, -1, stats);
  stats.Pool_Px := pool_px;
  if FPruned > 0 then
    Log(Format('hole pruning: dropped %d holes smaller than %d px2',
      [FPruned, C_Hole_Min]));

  FVerts := stats.Vertices;
  FHoles := stats.Holes;
  FPoly_Area := stats.Poly_Area;
  FPerimeter := stats.Perimeter;
  FSolidity := stats.Solidity;
  FRect_Fill := stats.Rect_Fill;

  svg := Graph_To_Svg(graphs, mask.Width, mask.Height, C_Max_Points, FPrompt,
    paths, regions);
  { Region count means "regions actually written into the file", not "graphs we hold":
    a graph whose outer loop traced empty would otherwise be counted in the table and
    silently absent from the SVG, which is the exact class of lie this demo now avoids. }
  FRegions := regions;
  if regions <> Length(graphs) then
    Log(Format('warning: %d graph(s) traced but only %d wrote a path',
      [Length(graphs), regions]));
  FSvg_Paths := paths;
  FSvg_Bytes := Length(svg);
  if Sam3WriteFileText(Sam3SideFile('_outline.svg'), svg) then
    Log(Format('svg written: %s (%d bytes, %d region(s), %d sub-path(s), canvas %dx%d)',
      [C_Svg_File, FSvg_Bytes, regions, FSvg_Paths, mask.Width, mask.Height]))
  else
    begin
      Log('svg write failed: ' + Sam3SideFile('_outline.svg'));
      FSvg_Note := 'SVG 写盘失败（目录只读？）';
    end;

  render := Sam3_Geo_Render_Multi(graphs, mask.Width, mask.Height,
    RColor(16, 16, 20), RColor(255, 106, 43), RColor(255, 210, 184));
  if render <> nil then
    begin
      try
        render.SaveToPNGFile(Sam3SideFile('_render.png'));
        Log('vector raster preview saved: ' + C_Render_File);
      except
        on e: Exception do
          Log('saving the preview failed: ' + e.Message);
      end;
    end;

  FTotal_Ms := Int64(GetTickCount64 - t0);
  FRan := True;

  Log(Format('done: regions=%d vertices=%d holes=%d pruned=%d area=%.0f ' +
    'perimeter=%.0f solidity=%.4f end_to_end=%d ms',
    [FRegions, FVerts, FHoles, FPruned, FPoly_Area, FPerimeter, FSolidity,
     FTotal_Ms]));

  Sam3_Geo_GraphArray_Free(graphs);
  DisposeObject([mask]);
  FWorker_Preview := render;
  FWorker_Done := True;
end;

procedure T324GeometrySvgForm.glResultRender(Sender: TObject);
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

procedure T324GeometrySvgForm.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('完成：区域 %d，顶点 %d，孔洞 %d，SVG %d 字节',
        [FRegions, FVerts, FHoles, FSvg_Bytes]));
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

procedure T324GeometrySvgForm.Save_Exit_Files;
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
        json.Add(Format('  "regions": %d,', [FRegions]));
        json.Add(Format('  "vertices": %d,', [FVerts]));
        json.Add(Format('  "holes": %d,', [FHoles]));
        json.Add(Format('  "holes_pruned": %d,', [FPruned]));
        json.Add(Format('  "poly_area": %.1f,', [FPoly_Area]));
        json.Add(Format('  "perimeter": %.1f,', [FPerimeter]));
        json.Add(Format('  "solidity": %.4f,', [FSolidity]));
        json.Add(Format('  "rect_fill": %.4f,', [FRect_Fill]));
        json.Add(Format('  "svg_bytes": %d,', [FSvg_Bytes]));
        json.Add(Format('  "svg_subpaths": %d,', [FSvg_Paths]));
        if FMask_Px > 0 then
          json.Add(Format('  "area_ratio": %.4f,', [FPoly_Area / FMask_Px]));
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
  Log('=== demo _324 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
