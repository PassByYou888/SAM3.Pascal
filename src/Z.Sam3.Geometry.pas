unit Z.Sam3.Geometry;

{ ******************************************************************************
  Z.Sam3.Geometry - turns the SAM3 mask data stream into Z geometry.

  The service API surface is tiny (three calls), but what comes back is a pile of
  pixels: one PNG mask per detection, 904x600 in the demos. The interesting work
  starts after the mask arrives. Z already owns a complete raster -> geometry
  pipeline (TMorphologyBinaryzation -> TMorphologySegmentation ->
  T2DPolygonGraph), so a detection can be turned into editable vector outlines,
  measured, compared, stored as JSON, and re-rendered at any size.

  This unit is only the adapter: mask raster in, polygon graph plus a set of
  measurements out. It never talks to the service, so it can also be used on a
  mask that was saved last week.

  Coordinates stay in image pixel space (origin = mask top-left), which keeps the
  numbers comparable with the detection bbox that the service returns.
  ****************************************************************************** }

interface

uses
  SysUtils, Classes, Math,
  Z.Core, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.Sam3.API, Z.Sam3.Raster;

type
  { Everything measured from one detection mask. Values are in image pixels
    unless the name says otherwise. }
  TSam3_Geo_Stats = record
    Valid: Boolean;         { false when the mask produced no polygon at all }
    Mask_Px: Integer;       { pixels above the mask threshold }
    Pool_Px: Integer;       { pixels the segmentation pool claims, soft edge included }
    Poly_Area: TGeoFloat;   { outer polygon area minus holes }
    Perimeter: TGeoFloat;   { closed-loop length of the outer polygon }
    Holes: Integer;
    Vertices: Integer;      { outer + hole vertices, after the reduction }
    Centroid: TVec2;
    Bounds: TRectV2;
    Hull_Area: TGeoFloat;
    Solidity: TGeoFloat;    { poly area / hull area, 1.0 = convex blob }
    Compactness: TGeoFloat; { 4*pi*A/P^2, 1.0 = perfect circle }
    Rect_Fill: TGeoFloat;   { poly area / bbox area }
  end;

const
  { The mask artifact is 8 bit grayscale; its red channel carries coverage. }
  C_Sam3_Mask_Gray = 128;

type
  { One graph per connected region. A T2DPolygonGraph can describe a single outer
    boundary plus its holes; anything else in the mask - a second object, or an island
    sitting inside a hole - is a separate region and needs its own graph. }
  TSam3_Geo_GraphArray = array of T2DPolygonGraph;

{ Rasterises the mask into the binary form the morphology engine expects. }
function Sam3_Binary_From_Mask(Mask: TMRaster;
  Gray_Threshold: Integer = C_Sam3_Mask_Gray): TMorphologyBinaryzation;

{ Full chain: mask -> binary -> segmentation -> biggest pool -> polygon graph.
  Reduction is the polygon simplification tolerance (0 = keep every pixel step,
  1..4 = progressively coarser). Noise_Px drops segmented islands smaller than
  that, which matters because a 0.9-score mask usually still has a few specks.
  The caller owns Graph and must DisposeObject it. }
function Sam3_Geometry_From_Mask(Mask: TMRaster; Reduction: TGeoFloat;
  Noise_Px: Integer; out Graph: T2DPolygonGraph;
  out Stats: TSam3_Geo_Stats): Boolean;

{ Same chain, but keeps every region instead of only the biggest: one graph per pool
  whose pixel count reaches Noise_Px, ordered by polygon area (biggest first).

  This is the honest form of the result. A mask whose foreground is split by
  background - an island inside a hole, a hand next to a head - cannot be expressed
  by one graph, and the single-graph call silently reports only the biggest part
  (measured: 0.85 IoU on a synthetic ring-with-core mask, where the core is 13% of
  the pixels). Callers that export annotations or report coverage should use this
  and treat the array as the region set.

  Stats is the aggregate over all returned graphs: areas sum, holes and vertices
  sum, perimeter sums, bounds is the union, centroid is weighted by polygon area.
  The caller owns every graph in Graphs; free them with
  Sam3_Geo_GraphArray_Free. }
function Sam3_Geometry_From_Mask_Multi(Mask: TMRaster; Reduction: TGeoFloat;
  Noise_Px: Integer; out Graphs: TSam3_Geo_GraphArray;
  out Stats: TSam3_Geo_Stats): Boolean;

{ Releases every graph in the array and empties it. Safe on an already empty array. }
procedure Sam3_Geo_GraphArray_Free(var Graphs: TSam3_Geo_GraphArray);

{ Measures an existing graph. Pass Mask_Px = -1 when it is unknown, in which
  case the mask pixel count already in Stats is kept.

  Stats is a var parameter, not an out parameter, because the routine also reads
  it: Pool_Px cannot be derived from the graph (it counts every non zero
  morphology pixel) and Mask_Px may be unknown. Declared out, FPC correctly
  warns "Variable Stats does not seem to be initialized" - the value is read
  before it is written. Callers pass a record that already came from
  Sam3_Geometry_From_Mask, or a zero filled one. }
procedure Sam3_Geo_Stats_Of(const Graph: T2DPolygonGraph; Mask_Px: Integer;
  var Stats: TSam3_Geo_Stats);

{ The same aggregation over several regions, for callers that keep an array and may
  have edited the graphs after they were built (hole pruning, simplification).

  Rules, so the numbers stay comparable with the single graph form: areas, perimeter,
  hull area, holes and vertices are sums; Bounds is the union; Centroid is weighted by
  polygon area, so a speck cannot drag the centre of a big region. Pool_Px is left at
  zero because a graph array does not carry the morphology pool sizes - callers that
  know them set it themselves.

  Mask_Px follows exactly the rule of the single graph form: a negative value means
  "unknown, keep the count the caller already carries" and is never stored. That is why
  Stats is a var parameter too - the routine has to read the incoming Mask_Px before it
  clears the record. Declaring it out while accepting -1 was a lie the compiler could
  not catch: callers passed -1 to preserve the pixel count and silently got -1 back,
  which then read as a negative coverage denominator. }
procedure Sam3_Geo_Stats_Of_Multi(const Graphs: TSam3_Geo_GraphArray;
  Mask_Px: Integer; var Stats: TSam3_Geo_Stats);

{ Drops holes smaller than Min_Area (image px2) and returns how many went away.
  A mask built from a soft model boundary always contains a swarm of tiny
  enclosed pockets; they are noise, not shape, and they are what makes a vector
  outline look hairy. Call before measuring so the numbers describe the shape
  the eye sees. }
function Sam3_Geo_Prune_Small_Holes(Graph: T2DPolygonGraph;
  Min_Area: TGeoFloat): Integer;

{ Draws the outline through the Z draw engine pool. Src is the image rect in
  image pixels (0,0,w,h), Dst is the pane rect in screen pixels; the caller does
  the aspect fitting so this stays a pure transform. }
procedure Sam3_Geo_Draw(Engine: TDrawEngine; const Graph: T2DPolygonGraph;
  const Src, Dst: TRectV2; const Line_Color, Hole_Color: TDEColor;
  Line_Width: TDEFloat);

{ Serialises the graph plus its measurements. Max_Points > 0 decimates the
  point lists so a 3000-vertex outline does not produce a 200 KB string. }
function Sam3_Geo_To_Json(const Graph: T2DPolygonGraph;
  const Stats: TSam3_Geo_Stats; Max_Points: Integer = 0): string;

{ Rasterises the polygons into a standalone mask-sized image, which is the
  cheapest way to prove that the geometry - not the original photo - carries the
  shape. Caller owns the result. }
function Sam3_Geo_Render(const Graph: T2DPolygonGraph; Width, Height: Integer;
  Back, Fill, Edge: TRColor): TMRaster;

{ Same render for every region of a mask, into one image: the honest counterpart of
  Sam3_Geometry_From_Mask_Multi. Drawing only Graphs[0] would have shown the biggest
  region and silently dropped the rest, which is exactly the defect the multi-region
  API exists to remove - a rasteriser that reintroduces it would make the IoU check
  in the demos measure the wrong thing. Caller owns the result. }
function Sam3_Geo_Render_Multi(const Graphs: TSam3_Geo_GraphArray;
  Width, Height: Integer; Back, Fill, Edge: TRColor): TMRaster;

implementation

function Sam3_Binary_From_Mask(Mask: TMRaster;
  Gray_Threshold: Integer): TMorphologyBinaryzation;
var
  x, y, w, h: Integer;
  value: TBinaryzationValue;
begin
  Result := nil;
  if (Mask = nil) or (Mask.Width <= 0) or (Mask.Height <= 0) then
    Exit;
  w := Mask.Width;
  h := Mask.Height;
  Result := TMorphologyBinaryzation.Create;
  Result.SetSize(w, h, False);
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        value := Mask.PixelRed[x, y] >= Gray_Threshold;
        { SetPixel is private in the raster library; FillBox is the public and
          equally direct way to stamp one binary pixel. }
        if value then
          Result.FillBox(x, y, x, y, True);
      end;
end;

procedure Sam3_Geo_Stats_Of(const Graph: T2DPolygonGraph; Mask_Px: Integer;
  var Stats: TSam3_Geo_Stats);
var
  buf: TArrayVec2;
  hull: TV2L;
  i, n: Integer;
  outer_area, hull_area, perim, dx, dy: TGeoFloat;
  b: TRectV2;
  prev_pool, prev_mask: Integer;
begin
  { Pool_Px is not derivable from the graph, and Mask_Px may be unknown (-1), so
    both come from the caller instead of being zeroed. }
  prev_pool := Stats.Pool_Px;
  prev_mask := Stats.Mask_Px;
  FillChar(Stats, SizeOf(Stats), 0);
  Stats.Pool_Px := prev_pool;
  Stats.Mask_Px := Mask_Px;
  if Mask_Px < 0 then
    Stats.Mask_Px := prev_mask;
  Stats.Valid := False;
  if (Graph = nil) or (Graph.Surround = nil) then
    Exit;

  n := Graph.Surround.Count;
  if n < 3 then
    Exit;

  Stats.Holes := Graph.CollapsesCount();
  Stats.Vertices := n;
  for i := 0 to Graph.CollapsesCount() - 1 do
    Stats.Vertices := Stats.Vertices + Graph.Bands[i].Count;

  outer_area := Graph.Surround.Area;
  for i := 0 to Graph.CollapsesCount() - 1 do
    outer_area := outer_area - Abs(Graph.Bands[i].Area);

  { Perimeter of the outer loop. The loop is closed by the last point. }
  buf := Graph.Surround.BuildArray();
  perim := 0;
  for i := 0 to n - 1 do
    begin
      dx := buf[(i + 1) mod n][0] - buf[i][0];
      dy := buf[(i + 1) mod n][1] - buf[i][1];
      perim := perim + Sqrt(dx * dx + dy * dy);
    end;

  hull := TV2L.Create;
  try
    Graph.Surround.ConvexHull(hull);
    hull_area := Abs(hull.Area);
  finally
    DisposeObject(hull);
  end;

  b := Graph.Surround.BoundBox;

  Stats.Valid := True;
  Stats.Poly_Area := outer_area;
  Stats.Perimeter := perim;
  Stats.Centroid := Graph.Surround.Centroid;
  Stats.Bounds := b;
  Stats.Hull_Area := hull_area;
  if hull_area > 0 then
    Stats.Solidity := Abs(outer_area) / hull_area
  else
    Stats.Solidity := 0;
  if perim > 0 then
    Stats.Compactness := 4 * Pi * Abs(outer_area) / (perim * perim)
  else
    Stats.Compactness := 0;
  dx := b[1][0] - b[0][0];
  dy := b[1][1] - b[0][1];
  if (dx > 0) and (dy > 0) then
    Stats.Rect_Fill := Abs(outer_area) / (dx * dy)
  else
    Stats.Rect_Fill := 0;
end;

procedure Sam3_Geo_Stats_Of_Multi(const Graphs: TSam3_Geo_GraphArray;
  Mask_Px: Integer; var Stats: TSam3_Geo_Stats);
var
  per: array of TSam3_Geo_Stats;
  i: Integer;
  prev_mask: Integer;
  acc_area, acc_perim, acc_hull, cx, cy, w, h: TGeoFloat;
  b: TRectV2;
begin
  { A negative Mask_Px is the "unknown" sentinel, not a value: keep whatever the
    caller already measured, the same way Sam3_Geo_Stats_Of does. }
  prev_mask := Stats.Mask_Px;
  FillChar(Stats, SizeOf(Stats), 0);
  if Mask_Px >= 0 then
    Stats.Mask_Px := Mask_Px
  else
    Stats.Mask_Px := prev_mask;
  Stats.Valid := False;
  if Length(Graphs) = 0 then
    Exit;

  SetLength(per, Length(Graphs));
  for i := 0 to High(Graphs) do
    begin
      FillChar(per[i], SizeOf(per[i]), 0);
      per[i].Mask_Px := -1;
      Sam3_Geo_Stats_Of(Graphs[i], -1, per[i]);
    end;

  { Start the union from the first region that actually produced a bound box: the
    graphs are ordered by area when they come from the mask builder, but a caller is
    free to hand in a different order, or a graph whose tracing failed. }
  b := NullRectV2;
  acc_area := 0;
  acc_perim := 0;
  acc_hull := 0;
  cx := 0;
  cy := 0;
  for i := 0 to High(Graphs) do
    begin
      if not per[i].Valid then
        Continue;
      acc_area := acc_area + per[i].Poly_Area;
      acc_perim := acc_perim + per[i].Perimeter;
      acc_hull := acc_hull + per[i].Hull_Area;
      cx := cx + per[i].Centroid[0] * Abs(per[i].Poly_Area);
      cy := cy + per[i].Centroid[1] * Abs(per[i].Poly_Area);
      b := BoundRect(b, per[i].Bounds);
    end;

  Stats.Valid := True;
  Stats.Poly_Area := acc_area;
  Stats.Perimeter := acc_perim;
  Stats.Hull_Area := acc_hull;
  for i := 0 to High(Graphs) do
    begin
      Stats.Holes := Stats.Holes + per[i].Holes;
      Stats.Vertices := Stats.Vertices + per[i].Vertices;
    end;

  if Abs(acc_area) > 0 then
    Stats.Centroid := MakeVec2(cx / Abs(acc_area), cy / Abs(acc_area))
  else
    Stats.Centroid := MakeVec2(0, 0);

  Stats.Bounds := b;
  if acc_hull > 0 then
    Stats.Solidity := Abs(acc_area) / acc_hull
  else
    Stats.Solidity := 0;
  if acc_perim > 0 then
    Stats.Compactness := 4 * Pi * Abs(acc_area) / (acc_perim * acc_perim)
  else
    Stats.Compactness := 0;
  w := b[1][0] - b[0][0];
  h := b[1][1] - b[0][1];
  if (w > 0) and (h > 0) then
    Stats.Rect_Fill := Abs(acc_area) / (w * h)
  else
    Stats.Rect_Fill := 0;
end;

function Sam3_Geo_Prune_Small_Holes(Graph: T2DPolygonGraph;
  Min_Area: TGeoFloat): Integer;
var
  i: Integer;
begin
  Result := 0;
  if Graph = nil then
    Exit;
  { Backwards: FreeAndRemove compacts the array but keeps the order, so every
    index below the current one stays valid. }
  for i := Graph.CollapsesCount() - 1 downto 0 do
    if Abs(Graph.Bands[i].Area) < Min_Area then
      begin
        Graph.FreeAndRemove(Graph.Bands[i]);
        Inc(Result);
      end;
end;

function Sam3_Geometry_From_Mask(Mask: TMRaster; Reduction: TGeoFloat;
  Noise_Px: Integer; out Graph: T2DPolygonGraph;
  out Stats: TSam3_Geo_Stats): Boolean;
var
  bin: TMorphologyBinaryzation;
  seg: TMorphologySegmentation;
  pool, best: TMorphologyPool;
  i, mask_px: Integer;
begin
  Result := False;
  Graph := nil;
  FillChar(Stats, SizeOf(Stats), 0);
  Stats.Mask_Px := -1;

  bin := Sam3_Binary_From_Mask(Mask);
  if bin = nil then
    Exit;
  try
    mask_px := bin.ValueSum(True);
    if mask_px <= 0 then
      Exit;

    seg := bin.BuildMorphologySegmentation();
    if seg = nil then
      Exit;
    try
      if Noise_Px > 0 then
        seg.RemoveNoise(Noise_Px);
      best := nil;
      for i := 0 to seg.PoolCount - 1 do
        begin
          pool := seg.Items[i];
          if (best = nil) or (pool.PixelSum > best.PixelSum) then
            best := pool;
        end;
      if best = nil then
        Exit;

      { BuildGeometry returns a graph owned by the caller. }
      Graph := best.BuildGeometry(Reduction);
      if Graph = nil then
        Exit;
      Sam3_Geo_Stats_Of(Graph, mask_px, Stats);
      { The pool counts every non zero morphology pixel, so it runs a little
        ahead of the strict threshold count; keep both, they answer different
        questions. }
      Stats.Pool_Px := best.PixelSum;
      Result := Stats.Valid;
      if not Result then
        begin
          DisposeObject(Graph);
          Graph := nil;
        end;
    finally
      DisposeObject(seg);
    end;
  finally
    DisposeObject(bin);
  end;
end;

procedure Sam3_Geo_GraphArray_Free(var Graphs: TSam3_Geo_GraphArray);
var
  i: Integer;
begin
  for i := 0 to Length(Graphs) - 1 do
    if Graphs[i] <> nil then
        DisposeObject(Graphs[i]);
  SetLength(Graphs, 0);
end;

function Sam3_Geometry_From_Mask_Multi(Mask: TMRaster; Reduction: TGeoFloat;
  Noise_Px: Integer; out Graphs: TSam3_Geo_GraphArray;
  out Stats: TSam3_Geo_Stats): Boolean;
var
  bin: TMorphologyBinaryzation;
  seg: TMorphologySegmentation;
  G: T2DPolygonGraph;
  per: array of TSam3_Geo_Stats;
  i, j, mask_px, pool_px, n: Integer;
  tmp_stats: TSam3_Geo_Stats;
  tmp_g: T2DPolygonGraph;
begin
  Result := False;
  SetLength(Graphs, 0);
  FillChar(Stats, SizeOf(Stats), 0);
  Stats.Mask_Px := -1;

  bin := Sam3_Binary_From_Mask(Mask);
  if bin = nil then
      Exit;
  try
    mask_px := bin.ValueSum(True);
    if mask_px <= 0 then
        Exit;

    seg := bin.BuildMorphologySegmentation();
    if seg = nil then
        Exit;
    try
      if Noise_Px > 0 then
          seg.RemoveNoise(Noise_Px);

      pool_px := 0;
      SetLength(per, 0);
      for i := 0 to seg.PoolCount - 1 do
        begin
          G := seg.Items[i].BuildGeometry(Reduction);
          if G = nil then
              Continue;
          { measure each region on its own so the aggregate below is built from the
            same numbers a single-graph caller would have seen }
          FillChar(tmp_stats, SizeOf(tmp_stats), 0);
          tmp_stats.Mask_Px := -1;
          Sam3_Geo_Stats_Of(G, -1, tmp_stats);

          n := Length(Graphs);
          SetLength(Graphs, n + 1);
          SetLength(per, n + 1);
          Graphs[n] := G;
          per[n] := tmp_stats;
          Inc(pool_px, seg.Items[i].PixelSum);
        end;

      { biggest region first: callers that only look at Graphs[0] then see the same
        shape the single-graph call would have returned }
      for i := 0 to High(Graphs) - 1 do
        for j := i + 1 to High(Graphs) do
          if Abs(per[j].Poly_Area) > Abs(per[i].Poly_Area) then
            begin
              tmp_g := Graphs[i];
              Graphs[i] := Graphs[j];
              Graphs[j] := tmp_g;
              tmp_stats := per[i];
              per[i] := per[j];
              per[j] := tmp_stats;
            end;

      if Length(Graphs) = 0 then
          Exit;

      { Aggregation lives in one place now: Sam3_Geo_Stats_Of_Multi is also what a
        caller uses after pruning holes, so the numbers a demo prints before and after
        its own pruning follow the same rules. Pool_Px is the one field it cannot
        derive, and it belongs to the morphology pools this routine still owns. }
      Sam3_Geo_Stats_Of_Multi(Graphs, mask_px, Stats);
      Stats.Pool_Px := pool_px;

      Result := True;
    finally
      DisposeObject(seg);
    end;
  finally
    DisposeObject(bin);
  end;

  if not Result then
      Sam3_Geo_GraphArray_Free(Graphs);
end;

{ Maps one point from the source rect into the destination rect. The two rects
  carry the whole transform, so aspect fitting stays a caller decision. }
function Map_Point(const P: TVec2; const Src, Dst: TRectV2): TVec2;
var
  sw, sh: TGeoFloat;
begin
  sw := Src[1][0] - Src[0][0];
  sh := Src[1][1] - Src[0][1];
  if (sw <= 0) or (sh <= 0) then
    begin
      Result := MakeVec2(Dst[0][0], Dst[0][1]);
      Exit;
    end;
  Result := MakeVec2(
    Dst[0][0] + (P[0] - Src[0][0]) / sw * (Dst[1][0] - Dst[0][0]),
    Dst[0][1] + (P[1] - Src[0][1]) / sh * (Dst[1][1] - Dst[0][1]));
end;

procedure Draw_Loop(Engine: TDrawEngine; Loop: TV2L; const Src, Dst: TRectV2;
  const Color: TDEColor; Line_Width: TDEFloat);
var
  buf: TArrayVec2;
  i, n: Integer;
begin
  if (Loop = nil) or (Loop.Count < 3) then
    Exit;
  buf := Loop.BuildArray();
  n := Length(buf);
  for i := 0 to n - 1 do
    Engine.DrawLine(Map_Point(buf[i], Src, Dst),
      Map_Point(buf[(i + 1) mod n], Src, Dst), Color, Line_Width);
end;

procedure Sam3_Geo_Draw(Engine: TDrawEngine; const Graph: T2DPolygonGraph;
  const Src, Dst: TRectV2; const Line_Color, Hole_Color: TDEColor;
  Line_Width: TDEFloat);
var
  i: Integer;
begin
  if (Engine = nil) or (Graph = nil) then
    Exit;
  Draw_Loop(Engine, Graph.Surround, Src, Dst, Line_Color, Line_Width);
  for i := 0 to Graph.CollapsesCount() - 1 do
    Draw_Loop(Engine, Graph.Bands[i], Src, Dst, Hole_Color, Line_Width);
end;

function Loop_To_Json(Loop: TV2L; Max_Points: Integer): string;
var
  buf: TArrayVec2;
  i, n, step: Integer;
  s: string;
begin
  Result := '[]';
  if (Loop = nil) or (Loop.Count = 0) then
    Exit;
  buf := Loop.BuildArray();
  n := Length(buf);
  step := 1;
  if (Max_Points > 0) and (n > Max_Points) then
    step := (n + Max_Points - 1) div Max_Points;
  { Plain concatenation instead of TStringBuilder: FPC 3.2 exposes Append with
    RawByteString and open-array-of-char overloads that a bare char literal
    cannot disambiguate, and the documents here are only a few KB. }
  s := '[';
  i := 0;
  while i < n do
    begin
      if i > 0 then
        s := s + ',';
      s := s + Format('[%.1f,%.1f]', [buf[i][0], buf[i][1]]);
      Inc(i, step);
    end;
  Result := s + ']';
end;

function Sam3_Geo_To_Json(const Graph: T2DPolygonGraph;
  const Stats: TSam3_Geo_Stats; Max_Points: Integer): string;
var
  s: string;
  i: Integer;
begin
  s := '{';
  if Stats.Valid then
    s := s + '"valid":true,'
  else
    s := s + '"valid":false,';
  s := s + Format('"mask_px":%d,', [Stats.Mask_Px]);
  s := s + Format('"holes":%d,', [Stats.Holes]);
  s := s + Format('"vertices":%d,', [Stats.Vertices]);
  s := s + Format('"area":%.1f,', [Stats.Poly_Area]);
  s := s + Format('"perimeter":%.1f,', [Stats.Perimeter]);
  s := s + Format('"hull_area":%.1f,', [Stats.Hull_Area]);
  s := s + Format('"solidity":%.4f,', [Stats.Solidity]);
  s := s + Format('"compactness":%.4f,', [Stats.Compactness]);
  s := s + Format('"rect_fill":%.4f,', [Stats.Rect_Fill]);
  s := s + Format('"centroid":[%.1f,%.1f],',
    [Stats.Centroid[0], Stats.Centroid[1]]);
  s := s + Format('"bbox":[%.1f,%.1f,%.1f,%.1f],', [Stats.Bounds[0][0],
    Stats.Bounds[0][1], Stats.Bounds[1][0], Stats.Bounds[1][1]]);
  if Graph = nil then
    s := s + '"surround":[],"collapses":[]'
  else
    begin
      s := s + '"surround":';
      s := s + Loop_To_Json(Graph.Surround, Max_Points);
      s := s + ',"collapses":[';
      for i := 0 to Graph.CollapsesCount() - 1 do
        begin
          if i > 0 then
            s := s + ',';
          s := s + Loop_To_Json(Graph.Bands[i], Max_Points);
        end;
      s := s + ']';
    end;
  Result := s + '}';
end;

function Sam3_Geo_Render(const Graph: T2DPolygonGraph; Width, Height: Integer;
  Back, Fill, Edge: TRColor): TMRaster;
begin
  Result := NewRaster();
  Result.SetSize(Width, Height, Back);
  if Graph = nil then
    Exit;
  { Filling first and then stroking gives a solid silhouette with a visible
    outline; holes are left as background because the graph carries them. }
  Result.FillPolygon(Graph, Fill);
  Result.DrawPolygon(Graph, Edge);
end;

function Sam3_Geo_Render_Multi(const Graphs: TSam3_Geo_GraphArray;
  Width, Height: Integer; Back, Fill, Edge: TRColor): TMRaster;
var
  i: Integer;
begin
  Result := NewRaster();
  Result.SetSize(Width, Height, Back);
  if Length(Graphs) = 0 then
    Exit;
  for i := 0 to High(Graphs) do
    begin
      if Graphs[i] = nil then
        Continue;
      { Same order as the single-region render: fill, then stroke, so the outline of
        one region can cross the fill of another and still be visible. }
      Result.FillPolygon(Graphs[i], Fill);
      Result.DrawPolygon(Graphs[i], Edge);
    end;
end;

end.
