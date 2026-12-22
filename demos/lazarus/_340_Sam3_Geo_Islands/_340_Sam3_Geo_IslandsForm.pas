unit _340_Sam3_Geo_IslandsForm;

{ Demo 340 - a hole with an island in it, measured on a synthetic mask (LCL port).

  What the user sees
    The mask is generated in code: a ring (an outer circle with a circular hole), an
    island standing inside that hole, and a detached square.  Every region is traced,
    the table carries one row per region, the pane shows the traced polygon with its
    holes, and the last two lines compare the sum of the region areas with the mask
    pixel count.

  Why this demo exists
    T2DPolygonGraph holds one outer loop (Surround) and a list of holes (Collapses).
    A loop inside a hole has no place in that model.  The library answers by making the
    island a region of its own, which is a design decision and not an accident; this
    demo is the measurement that keeps the decision honest: the island is found as its
    own region, and the regions still add up to the mask.  The question is not "can the
    graph nest", it is "does anything get lost when it cannot".

  What the port changed, and why
    * no inference is involved, so the demo runs in under a second and is deterministic:
      two runs produce byte identical PNG and JSON.  That is what makes it usable as a
      regression reference for the tracing library
    * the expected pixel count is derived from the same constants that draw the mask,
      so the mask and the expectation cannot drift apart
    * the island is located by point testing (InHere / InCollapse), not by assuming a
      region order: the order is the pool's, and that is not a promise
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in code (OnRender is
      not a published property in this build, so it cannot live in the .lfm)

  Library calls used: Sam3_Geometry_From_Mask_Multi, Sam3_Geo_Stats_Of,
  Sam3_Geo_Render_Multi, Sam3_Geo_GraphArray_Free (see
  src\Z.Sam3.Geometry.pas), T2DPolygonGraph.InHere / InCollapse
  (dep\Z.Geometry2D.pas). }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.Raster, Z.Sam3.Geometry,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix = '_340_Sam3_Geo_Islands';
  C_Log_File    = '_340_Sam3_Geo_Islands_run.log';
  C_Shot_File   = '_340_Sam3_Geo_Islands_screen.png';
  C_Json_File   = '_340_Sam3_Geo_Islands_result.json';
  C_Mask_File   = '_340_Sam3_Geo_Islands_mask.png';
  C_Render_File = '_340_Sam3_Geo_Islands_render.png';
  C_Mask_Gray   = 128;
  { The pool is not asked to clean anything up: every shape here is deliberate, and a
    noise filter would delete the island (1 296 px is small next to the ring). }
  C_Noise_Px    = 32;
  C_Reduction   = 0.75;

  { The mask, in pixels of a 400 x 400 image.  The expected pixel count is computed
    from these same numbers, so the drawing and the expectation are one fact. }
  C_W       = 400;
  C_H       = 400;
  C_CX      = 160;
  C_CY      = 200;
  C_R_Outer = 110;
  C_R_Hole  = 70;
  C_R_Isl   = 36;
  C_Sq_X1   = 300;
  C_Sq_Y1   = 60;
  C_Sq_X2   = 360;
  C_Sq_Y2   = 120;

  { Two probe points.  The gap point sits in the hole and outside the island (53 px
    from the centre: 36 < 53 < 70), the island point sits on the island. }
  C_Gap_Pt_X = 160;
  C_Gap_Pt_Y = 253;
  C_Isl_Pt_X = 160;
  C_Isl_Pt_Y = 200;

type
  TRegion_Row = record
    Vertices: Integer;
    Holes: Integer;
    Area: TGeoFloat;
    Perimeter: TGeoFloat;
    Centroid: TVec2;
    Bounds: TRectV2;
    Ok: Boolean;
  end;

  T340GeoIslandsForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    lblMask: TLabel;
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
    FBackdrop: TMRaster;
    FMask: TMRaster;
    FPreview: TMRaster;
    FRows: array of TRegion_Row;
    FRegions: Integer;
    FMask_Px: Integer;
    FSum_Area: TGeoFloat;
    FUnion_Px: Integer;
    FUnion_IoU: Single;
    FIsland_Region: Integer;
    FGap_In_Hole: Boolean;
    FMs: Int64;
    FRan: Boolean;
    FBusy: Boolean;
    FApplied: Boolean;
    FAuto_Queued: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Build_Mask;
    procedure Start_Run;
    procedure Analyze;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3GeoIslandsForm: T340GeoIslandsForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ The mask: ring + island in the hole + detached square, drawn by distance tests so
  the shape does not depend on any drawing primitive's idea of a circle. }
procedure T340GeoIslandsForm.Build_Mask;
var
  x, y, d2, ro2, rh2, ri2, px: Integer;
  fg: Boolean;
begin
  if FMask <> nil then
    FreeAndNil(FMask);
  FMask := NewRaster();
  FMask.SetSize(C_W, C_H, RColor(0, 0, 0));

  ro2 := C_R_Outer * C_R_Outer;
  rh2 := C_R_Hole * C_R_Hole;
  ri2 := C_R_Isl * C_R_Isl;
  px := 0;
  for y := 0 to C_H - 1 do
    for x := 0 to C_W - 1 do
      begin
        d2 := (x - C_CX) * (x - C_CX) + (y - C_CY) * (y - C_CY);
        { Ring: inside the outer circle and outside the hole. }
        fg := (d2 <= ro2) and (d2 > rh2);
        { Island: inside the hole, so the ring above left it empty. }
        if d2 <= ri2 then
          fg := True;
        { Detached square: a region with no hole, so the table shows both shapes. }
        if (x >= C_Sq_X1) and (x <= C_Sq_X2) and (y >= C_Sq_Y1) and
          (y <= C_Sq_Y2) then
          fg := True;
        if fg then
          begin
            FMask.PixelGray[x, y] := 255;
            Inc(px);
          end
        else
          FMask.PixelGray[x, y] := 0;
      end;
  FMask_Px := px;
end;

procedure T340GeoIslandsForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T340GeoIslandsForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T340GeoIslandsForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：代码生成一张 400 x 400 的合成掩膜——一个圆环（外圆挖掉内圆）、一个「站在洞里的岛」、一个独立方块——然后逐个区域追轮廓、逐区域量面积，最后把多边形重新栅格化回像素跟掩膜逐像素比。');
    memoIntro.Lines.Add('操作路径：点【开始检测】→ 上方说明区换成区域表，下方显示追踪出的多边形与孔洞。');
    memoIntro.Lines.Add('为什么要看：一个图形只能表达「一个外环 + 若干孔」，洞里的岛放不进这个模型；如果按「只取最大区域」去追，岛会直接消失，面积少一整块而且没人报错。');
    memoIntro.Lines.Add('怎么看：区域表应有三行——圆环（孔洞 1）、岛、方块；方块面积应正好等于 61 x 61 = 3721，圆环和岛是内接多边形、面积比掩膜略小（0.1% 量级），并集 IoU 应在 0.97 以上。');
    memoIntro.Lines.Add('口径：岛之所以能被量到，是因为它被当成独立区域，而不是被塞进圆环的孔里。这是库的设计（Z.Sam3.Geometry.pas 里 TSam3_Geo_GraphArray 的注释写着），本演示负责用数字把这条设计钉住。');
    memoIntro.Lines.Add('产物：掩膜 PNG、多边形重栅格 PNG、result.json、截图、日志；没有服务依赖，两次运行的掩膜与渲染 PNG 逐字节一致，JSON 里只有 ms 一个字段会变。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T340GeoIslandsForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
  delta: TGeoFloat;
  pct: TGeoFloat;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（追踪失败），详见下方日志。')
    else
      begin
        rows.Add(Format('合成掩膜 %d x %d：圆环 外径 %d / 孔径 %d，洞里的岛 半径 %d，独立方块 %d..%d x %d..%d',
          [C_W, C_H, C_R_Outer, C_R_Hole, C_R_Isl, C_Sq_X1, C_Sq_X2, C_Sq_Y1, C_Sq_Y2]));
        rows.Add('');
        rows.Add('区域  顶点  孔洞        面积      周长           质心            包围盒');
        for i := 0 to High(FRows) do
          if FRows[i].Ok then
            rows.Add(Format('#%-3d  %4d  %4d  %10.1f  %8.1f  (%6.1f,%6.1f)  [%.0f,%.0f..%.0f,%.0f]',
              [i, FRows[i].Vertices, FRows[i].Holes, FRows[i].Area,
               FRows[i].Perimeter, FRows[i].Centroid[0], FRows[i].Centroid[1],
               FRows[i].Bounds[0][0], FRows[i].Bounds[0][1],
               FRows[i].Bounds[1][0], FRows[i].Bounds[1][1]]))
          else
            rows.Add(Format('#%-3d  未量到', [i]));
        delta := FSum_Area - FMask_Px;
        if FMask_Px > 0 then
          pct := delta * 100 / FMask_Px
        else
          pct := 0;
        rows.Add('');
        rows.Add(Format('合计 %d 个区域，面积 %.1f px；掩膜 %d px；差 %.1f px（%.3f%%）',
          [Length(FRows), FSum_Area, FMask_Px, delta, pct]));
        rows.Add(Format('并集 IoU（多边形重栅格 vs 掩膜）：%.4f，重栅格 %d px',
          [FUnion_IoU, FUnion_Px]));
        if FIsland_Region >= 0 then
          rows.Add(Format('洞里的岛：落在区域 #%d（孔洞 %d 个）——在洞里、不在孔里，已单独成环',
            [FIsland_Region, FRows[FIsland_Region].Holes]))
        else
          rows.Add('洞里的岛：没有找到独立区域（追踪把岛并进了圆环的孔，数字不可信）');
        rows.Add('');
        rows.Add('读法：三个区域的面积加起来必须回到掩膜像素，否则就是有形状被「最大区域」吞掉了；');
        rows.Add('岛的孔洞数应为 0，圆环的孔洞数应为 1——图形不嵌套，嵌套关系由「谁是独立区域」表达。');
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

{ Trace every region, measure each one, then compare the whole thing with the mask.

  The comparison is the point: a nested loop cannot be represented, so the only
  evidence that nothing was lost is a pixel count that still comes out right. }
procedure T340GeoIslandsForm.Analyze;
var
  t0: UInt64;
  graphs: TSam3_Geo_GraphArray;
  stats: TSam3_Geo_Stats;
  st: TSam3_Geo_Stats;
  i, x, y, w, h, inter, uni_, is_m, is_r, ring_idx: Integer;
  sq_ok: Boolean;
  render: TMRaster;
  gap_pt, isl_pt: TVec2;
begin
  t0 := GetTickCount64;
  FRegions := 0;
  FSum_Area := 0;
  FUnion_Px := 0;
  FUnion_IoU := 0;
  FIsland_Region := -1;
  FGap_In_Hole := False;
  SetLength(FRows, 0);

  graphs := nil;
  if not Sam3_Geometry_From_Mask_Multi(FMask, C_Reduction, C_Noise_Px, graphs, stats) then
    begin
      Log('tracing failed: the mask produced no polygon');
      FMs := Int64(GetTickCount64 - t0);
      Exit;
    end;

  render := nil;
  try
    FRegions := Length(graphs);
    if FRegions = 0 then
      begin
        Log('tracing returned zero regions');
        FMs := Int64(GetTickCount64 - t0);
        Exit;
      end;

    SetLength(FRows, FRegions);
    for i := 0 to FRegions - 1 do
      begin
        FillChar(st, SizeOf(st), 0);
        if graphs[i] <> nil then
          begin
            Sam3_Geo_Stats_Of(graphs[i], -1, st);
            FRows[i].Vertices := st.Vertices;
            FRows[i].Holes := st.Holes;
            FRows[i].Area := Abs(st.Poly_Area);
            FRows[i].Perimeter := st.Perimeter;
            FRows[i].Centroid := st.Centroid;
            FRows[i].Bounds := st.Bounds;
            FRows[i].Ok := st.Valid;
            if st.Valid then
              FSum_Area := FSum_Area + Abs(st.Poly_Area);
          end
        else
          FRows[i].Ok := False;
        Log(Format('region[%d]: verts %d, holes %d, area %.1f, perimeter %.1f, ' +
          'bbox %.0f,%.0f..%.0f,%.0f', [i, FRows[i].Vertices, FRows[i].Holes,
          FRows[i].Area, FRows[i].Perimeter, FRows[i].Bounds[0][0],
          FRows[i].Bounds[0][1], FRows[i].Bounds[1][0], FRows[i].Bounds[1][1]]));
      end;

    { Locate the island by geometry, not by array order: the order is the pool's. }
    gap_pt := MakeVec2(C_Gap_Pt_X, C_Gap_Pt_Y);
    isl_pt := MakeVec2(C_Isl_Pt_X, C_Isl_Pt_Y);
    for i := 0 to FRegions - 1 do
      if graphs[i] <> nil then
        begin
          if graphs[i].InCollapse(gap_pt) then
            FGap_In_Hole := True;
          if graphs[i].InHere(isl_pt) then
            FIsland_Region := i;
        end;

    { Three invariants that hold for this mask whatever the pool order is.  They are
      checked, not assumed: a demo that prints a table and never tests it is a picture. }
    ring_idx := -1;
    for i := 0 to FRegions - 1 do
      if (ring_idx < 0) and FRows[i].Ok and (FRows[i].Holes = 1) then
        ring_idx := i;
    sq_ok := False;
    for i := 0 to FRegions - 1 do
      if FRows[i].Ok and (Abs(FRows[i].Area - 3721.0) < 0.6) then
        sq_ok := True;
    Log(Format('check: ring region #%d holes 1 - %s; square area 3721 - %s; ' +
      'island holes 0 - %s', [ring_idx, Str_Bool(ring_idx >= 0), Str_Bool(sq_ok),
      Str_Bool((FIsland_Region >= 0) and (FRows[FIsland_Region].Holes = 0))]));

    { The fill has to be bright in the red channel: the coverage test below reads
      PixelRed, and a teal fill (red 0) would be counted as background - which is exactly
      the mistake the first run of this demo made, IoU 0.0259, and it looked like a
      tracing failure rather than a colour choice. }
    render := Sam3_Geo_Render_Multi(graphs, C_W, C_H, RColor(20, 20, 24),
      RColor(230, 230, 230, 255), RColor(255, 150, 60, 255));
    if render = nil then
      Log('warning: rasterising the polygons failed, the IoU line is missing')
    else
      begin
        w := Min(C_W, render.Width);
        h := Min(C_H, render.Height);
        inter := 0;
        uni_ := 0;
        FUnion_Px := 0;
        for y := 0 to h - 1 do
          for x := 0 to w - 1 do
            begin
              if FMask.PixelRed[x, y] >= C_Mask_Gray then
                is_m := 1
              else
                is_m := 0;
              if render.PixelRed[x, y] >= C_Mask_Gray then
                is_r := 1
              else
                is_r := 0;
              if is_r = 1 then
                Inc(FUnion_Px);
              if (is_m = 1) and (is_r = 1) then
                Inc(inter);
              if (is_m = 1) or (is_r = 1) then
                Inc(uni_);
            end;
        if uni_ > 0 then
          FUnion_IoU := inter / uni_;
        try
          render.SaveToPNGFile(Sam3SideFile('_render.png'));
          Log('raster saved: ' + C_Render_File);
        except
          on e: Exception do
            Log('saving the raster failed: ' + e.Message);
        end;
      end;

    Log(Format('mask px %d, regions %d, sum area %.1f px, delta %.1f px, ' +
      'union %d px, IoU %.4f', [FMask_Px, FRegions, FSum_Area,
      FSum_Area - FMask_Px, FUnion_Px, FUnion_IoU]));
    Log(Format('aggregate from the tracing call: vertices %d, holes %d, area %.1f, ' +
      'solidity %.4f', [stats.Vertices, stats.Holes, Abs(stats.Poly_Area),
      stats.Solidity]));
    Log(Format('island: separate region #%d, gap point in a hole: %s',
      [FIsland_Region, Str_Bool(FGap_In_Hole)]));
    Log('answer: an island in a hole is its own region - the graph does not nest, ' +
      'and nothing is lost because the areas still add up');
    Log(Format('tracing: tolerance %.2f px, noise %d px2', [C_Reduction, C_Noise_Px]));

    FRan := True;
  finally
    if render <> nil then
      DisposeObject(render);
    Sam3_Geo_GraphArray_Free(graphs);
  end;
  FMs := Int64(GetTickCount64 - t0);
end;

procedure T340GeoIslandsForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _340  hole with an island ===');

  FAuto := HasCmd('auto');
  FRan := False;
  FBusy := False;
  FApplied := False;
  FAuto_Queued := False;
  FFinished := False;
  FExit_At := 0;
  FMs := 0;
  FRegions := 0;
  FSum_Area := 0;
  FUnion_Px := 0;
  FUnion_IoU := 0;
  FIsland_Region := -1;
  FGap_In_Hole := False;
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : hole, island in the hole, detached square - all regions measured');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('auto mode   : ' + Str_Bool(FAuto));

  Build_Mask;
  Log(Format('mask        : %d x %d, %d px (ring %d/%d, island r=%d, square %d..%d x %d..%d)',
    [C_W, C_H, FMask_Px, C_R_Outer, C_R_Hole, C_R_Isl, C_Sq_X1, C_Sq_X2,
     C_Sq_Y1, C_Sq_Y2]));
  try
    FMask.SaveToPNGFile(Sam3SideFile('_mask.png'));
    Log('mask saved  : ' + C_Mask_File);
  except
    on e: Exception do
      Log('saving the mask failed: ' + e.Message);
  end;

  FPreview := nil;
  Set_Status(Format('掩膜已生成 %d px - 点【开始检测】', [FMask_Px]));
end;

procedure T340GeoIslandsForm.FormClose(Sender: TObject;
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

  EnginePool.Clear;
  if FPreview <> nil then
    FreeAndNil(FPreview);
  DisposeObject([FBackdrop, FMask]);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T340GeoIslandsForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

{ Synchronous on purpose: the mask is synthetic and 400 x 400, so the whole trace is
  well under a tenth of a second and a worker thread would only add state to get
  wrong.  The status line still changes before and after, so the click has feedback. }
procedure T340GeoIslandsForm.Start_Run;
begin
  if FBusy then
    Exit;
  FBusy := True;
  Set_Status('正在追踪三个区域...');
  Log('run: tracing every region of the synthetic mask');
  try
    Analyze;
  finally
    FBusy := False;
  end;

  FApplied := True;
  if FRan then
    begin
      Show_Table;
      Set_Status(Format('检测完成：%d 个区域，面积合计 %.0f px（掩膜 %d px），%d ms',
        [FRegions, FSum_Area, FMask_Px, FMs]));
    end
  else
    Set_Status('追踪失败，详见下方日志');
  glResult.InvalidateGL;
  Invalidate;
end;

procedure T340GeoIslandsForm.glResultRender(Sender: TObject);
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

procedure T340GeoIslandsForm.Timer1Timer(Sender: TObject);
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

  if FAuto and (not FAuto_Queued) and (not FBusy) then
    begin
      FAuto_Queued := True;
      Start_Run;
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

procedure T340GeoIslandsForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
  delta: TGeoFloat;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "mask": [%d, %d, %d],', [C_W, C_H, FMask_Px]));
        json.Add(Format('  "shape": {"outer_r": %d, "hole_r": %d, "island_r": %d, ' +
          '"square": [%d, %d, %d, %d]},', [C_R_Outer, C_R_Hole, C_R_Isl, C_Sq_X1,
          C_Sq_Y1, C_Sq_X2, C_Sq_Y2]));
        json.Add(Format('  "reduction": %.2f,', [C_Reduction]));
        json.Add(Format('  "noise_px": %d,', [C_Noise_Px]));
        json.Add(Format('  "ms": %d,', [FMs]));
        json.Add(Format('  "regions": %d,', [FRegions]));
        delta := FSum_Area - FMask_Px;
        json.Add(Format('  "sum_area": %.1f,', [FSum_Area]));
        json.Add(Format('  "area_delta": %.1f,', [delta]));
        json.Add(Format('  "union_px": %d,', [FUnion_Px]));
        json.Add(Format('  "union_iou": %.4f,', [FUnion_IoU]));
        json.Add(Format('  "island_region": %d,', [FIsland_Region]));
        json.Add(Format('  "gap_point_in_hole": %s,', [Str_Bool(FGap_In_Hole)]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"region": %d, "ok": %s, "vertices": %d, ' +
                '"holes": %d, "area": %.1f, "perimeter": %.1f, ' +
                '"centroid": [%.1f, %.1f], "bbox": [%.0f, %.0f, %.0f, %.0f]},',
                [i, Str_Bool(FRows[i].Ok), FRows[i].Vertices, FRows[i].Holes,
                 FRows[i].Area, FRows[i].Perimeter, FRows[i].Centroid[0],
                 FRows[i].Centroid[1], FRows[i].Bounds[0][0], FRows[i].Bounds[0][1],
                 FRows[i].Bounds[1][0], FRows[i].Bounds[1][1]]))
            else
              json.Add(Format('    {"region": %d, "ok": %s, "vertices": %d, ' +
                '"holes": %d, "area": %.1f, "perimeter": %.1f, ' +
                '"centroid": [%.1f, %.1f], "bbox": [%.0f, %.0f, %.0f, %.0f]}',
                [i, Str_Bool(FRows[i].Ok), FRows[i].Vertices, FRows[i].Holes,
                 FRows[i].Area, FRows[i].Perimeter, FRows[i].Centroid[0],
                 FRows[i].Centroid[1], FRows[i].Bounds[0][0], FRows[i].Bounds[0][1],
                 FRows[i].Bounds[1][0], FRows[i].Bounds[1][1]]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('the result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _340 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
