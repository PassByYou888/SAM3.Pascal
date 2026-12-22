unit Z.Sam3.Morph;

{ ******************************************************************************
  Z.Sam3.Morph - post segmentation clean-up for SAM3 masks.

  Why this unit exists
  --------------------
  SAM3 returns a soft binary mask per detection. Model output is never clean:
  there are specks of false positive pixels, pinholes inside the object, jagged
  one pixel staircases along the border and, for geometry work, thousands of
  contour vertices that turn into spikes once measured. The classical CV answer
  (and what Z.AI.Common does for its own segmentation: convolution morphology ->
  RemoveNoise by granularity -> BuildConvolutionGeometry -> SplineSmooth) is a
  fixed chain of cheap filters:

      denoise      median 3x3           - kills salt and pepper, keeps edges
      smooth       gaussian + threshold  - rounds the staircase edge
      open         erode then dilate     - drops speckles and thin bridges
      close        dilate then erode     - fills pinholes, joins broken parts
      fill holes   flood fill from rim   - closes enclosed background pockets
      prune        connected components  - drops islands below an area threshold
      smooth vector spline on contour    - soft outline for geometry / drawing

  Every stage is a switch. The unit itself is platform neutral pixel work, so
  the same chain serves the raster preview demos and the geometry demos; the FMX
  check boxes live in the demo side Common folder (Z.Sam3.MorphUI).

  The pixel operators are deliberately self contained (no Z morphology objects)
  because this runs on a decoded mask of arbitrary size inside a worker thread
  and the kernel size is a runtime value coming from the UI. The one Z call we
  keep is TV2L.SplineSmoothInSideClosed for vectors, which is exactly the
  smoother Z.AI.Common applies to its own segmentation polygons.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes, Math,
  {$IFDEF MSWINDOWS} Windows, {$ENDIF}
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster;

type
  { Mask clean-up. Every number is "how much of that stage", zero means off; the
    Enabled flag short circuits the whole chain so a caller can keep one code
    path for "switch on" and "switch off". }
  TSam3_Morph_Options = record
    Enabled: Boolean;
    Threshold: Byte;          { binarisation level on the mask, 0..255 }
    Median_Passes: Integer;   { 3x3 median, 0..4 }
    Gaussian_Sigma: Single;   { edge smoothing before threshold, 0 = off }
    Kernel: Integer;          { morphology structuring element, odd 3..15 }
    Open_Iter: Integer;       { open = erode -> dilate }
    Close_Iter: Integer;      { close = dilate -> erode }
    Min_Island_Area: Integer; { drop foreground islands below this area, 0 = off }
    Fill_Holes: Boolean;      { fill enclosed background pockets }
    Max_Hole_Area: Integer;   { only holes up to this area, 0 = fill every hole }
    Smooth_Contour: Boolean;  { spline smoothing of the extracted polygons }
  end;

  { Cost of each stage in milliseconds, so a report can say where the time went
    instead of "post processing is slow". Unused stages stay zero. }
  TSam3_Morph_Timing = record
    Median_Ms, Blur_Ms, Morph_Ms, Fill_Ms, Prune_Ms, Total_Ms: Int64;
  end;

const
  C_Sam3_Morph_Off: TSam3_Morph_Options = (
    Enabled: False;
    Threshold: 128;
    Median_Passes: 0;
    Gaussian_Sigma: 0;
    Kernel: 3;
    Open_Iter: 0;
    Close_Iter: 0;
    Min_Island_Area: 0;
    Fill_Holes: False;
    Max_Hole_Area: 0;
    Smooth_Contour: False);

  { The full chain as it is meant to be used: median -> light gaussian -> open
    -> close -> fill holes -> drop tiny islands -> smooth the vector outline. }
  C_Sam3_Morph_Clean: TSam3_Morph_Options = (
    Enabled: True;
    Threshold: 128;
    Median_Passes: 1;
    Gaussian_Sigma: 0.8;
    Kernel: 3;
    Open_Iter: 1;
    Close_Iter: 1;
    Min_Island_Area: 96;
    Fill_Holes: True;
    Max_Hole_Area: 0;
    Smooth_Contour: True);

{ True when the option set would actually change pixels. }
function Sam3_Morph_Active(const Opt: TSam3_Morph_Options): Boolean;

{ Short human readable form ("off", "denoise+morph+smooth"). Used as the caption
  of the switch so the UI never lies about what is applied. }
function Sam3_Morph_Summary(const Opt: TSam3_Morph_Options): string;

{ Runs the chain on a mask raster (white = inside). Returns a new raster owned
  by the caller, never nil when Mask is valid. The input is not modified. }
function Sam3_Morph_Apply(Mask: TMRaster; const Opt: TSam3_Morph_Options): TMRaster; overload;

{ Same chain, plus the per stage timing of this call. }
function Sam3_Morph_Apply(Mask: TMRaster; const Opt: TSam3_Morph_Options;
  out Timing: TSam3_Morph_Timing): TMRaster; overload;

{ Smooths every polygon of a mask graph in place (outer contour and holes), then
  runs Ramer-Douglas-Peucker with Reduce_Epsilon (0 disables the reduction).
  Call after Sam3_Geometry_From_Mask when Opt.Smooth_Contour is set: the outline
  is what the geometry demos measure, so this is where smoothing has to happen. }
procedure Sam3_Morph_Smooth_Graph(G: T2DPolygonGraph;
  Reduce_Epsilon: Single = 0.75);

implementation

{ Millisecond clock that also exists on the FPC/Lazarus side, so the stage
  timing overload compiles everywhere the library does. }
function Tick_Ms: UInt64;
begin
  {$IFDEF MSWINDOWS}
  Result := GetTickCount64;
  {$ELSE}
  Result := UInt64(Round(Now * 24 * 60 * 60 * 1000));
  {$ENDIF}
end;

function Sam3_Morph_Active(const Opt: TSam3_Morph_Options): Boolean;
begin
  Result := Opt.Enabled and
    ((Opt.Median_Passes > 0) or (Opt.Gaussian_Sigma > 0) or
    (Opt.Open_Iter > 0) or (Opt.Close_Iter > 0) or
    (Opt.Min_Island_Area > 0) or Opt.Fill_Holes or Opt.Smooth_Contour);
end;

function Sam3_Morph_Summary(const Opt: TSam3_Morph_Options): string;
  procedure Add_(const Name_: string);
  begin
    if Result <> '' then
      Result := Result + '+';
    Result := Result + Name_;
  end;

begin
  Result := '';
  if not Opt.Enabled then
    Exit('off');
  if Opt.Median_Passes > 0 then
    Add_('denoise');
  if Opt.Gaussian_Sigma > 0 then
    Add_('blur');
  if Opt.Open_Iter > 0 then
    Add_('open');
  if Opt.Close_Iter > 0 then
    Add_('close');
  if Opt.Fill_Holes then
    Add_('fill');
  if Opt.Min_Island_Area > 0 then
    Add_('prune');
  if Opt.Smooth_Contour then
    Add_('smooth');
  if Result = '' then
    Result := 'off';
end;

type
  TBinBuffer = array of Byte;

{ --------------------------------------------------------------------------
  stage 1: denoise and smooth on the 8 bit mask
  -------------------------------------------------------------------------- }

procedure Median3_Pass(Src, Dst: TBytes; W, H: Integer);
var
  x, y, i, j, n: Integer;
  v: array [0 .. 8] of Byte;
  t: Byte;
  nx, ny: Integer;
begin
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        n := 0;
        for j := -1 to 1 do
          begin
            ny := y + j;
            if ny < 0 then
              ny := 0
            else if ny >= H then
              ny := H - 1;
            for i := -1 to 1 do
              begin
                nx := x + i;
                if nx < 0 then
                  nx := 0
                else if nx >= W then
                  nx := W - 1;
                v[n] := Src[ny * W + nx];
                Inc(n);
              end;
          end;
        { nine elements: straight insertion sort, no allocation per pixel }
        for i := 1 to 8 do
          begin
            t := v[i];
            j := i - 1;
            while (j >= 0) and (v[j] > t) do
              begin
                v[j + 1] := v[j];
                Dec(j);
              end;
            v[j + 1] := t;
          end;
        Dst[y * W + x] := v[4];
      end;
end;

{ Separable gaussian with a kernel derived from sigma, edges clamped. A small
  sigma keeps the mask close to the model output, a larger one rounds harder. }
procedure Gaussian_Pass(const Src: TBytes; Dst: TBytes; W, H: Integer;
  Sigma: Single);
var
  k: array [0 .. 15] of Single;
  tmp: TBytes;
  radius, i, x, y, ix, iy: Integer;
  wsum, acc: Single;
begin
  if Sigma < 0.3 then
    begin
      Move(Src[0], Dst[0], W * H);
      Exit;
    end;
  radius := Ceil(Sigma * 2.0);
  if radius < 1 then
    radius := 1;
  if radius > 7 then
    radius := 7;

  wsum := 0;
  for i := -radius to radius do
    begin
      k[i + radius] := Exp(-(i * i) / (2 * Sigma * Sigma));
      wsum := wsum + k[i + radius];
    end;
  for i := 0 to 2 * radius do
    k[i] := k[i] / wsum;

  { horizontal pass into tmp }
  SetLength(tmp, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        acc := 0;
        for i := -radius to radius do
          begin
            ix := x + i;
            if ix < 0 then
              ix := 0
            else if ix >= W then
              ix := W - 1;
            acc := acc + Src[y * W + ix] * k[i + radius];
          end;
        tmp[y * W + x] := EnsureRange(Round(acc), 0, 255);
      end;

  { vertical pass from tmp into Dst }
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        acc := 0;
        for i := -radius to radius do
          begin
            iy := y + i;
            if iy < 0 then
              iy := 0
            else if iy >= H then
              iy := H - 1;
            acc := acc + tmp[iy * W + x] * k[i + radius];
          end;
        Dst[y * W + x] := EnsureRange(Round(acc), 0, 255);
      end;
end;

{ --------------------------------------------------------------------------
  stage 2: binary morphology with a runtime kernel size
  -------------------------------------------------------------------------- }

procedure Erode_Pass(Src, Dst: TBinBuffer; W, H, Radius: Integer);
var
  x, y, i, j, nx, ny: Integer;
  keep: Boolean;
begin
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        if Src[y * W + x] = 0 then
          begin
            Dst[y * W + x] := 0;
            Continue;
          end;
        keep := True;
        for j := -Radius to Radius do
          begin
            ny := y + j;
            for i := -Radius to Radius do
              begin
                nx := x + i;
                if (nx < 0) or (ny < 0) or (nx >= W) or (ny >= H) or
                  (Src[ny * W + nx] = 0) then
                  begin
                    keep := False;
                    Break;
                  end;
              end;
            if not keep then
              Break;
          end;
        if keep then
          Dst[y * W + x] := 1
        else
          Dst[y * W + x] := 0;
      end;
end;

procedure Dilate_Pass(Src, Dst: TBinBuffer; W, H, Radius: Integer);
var
  x, y, i, j, nx, ny: Integer;
  hit: Boolean;
begin
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        if Src[y * W + x] <> 0 then
          begin
            Dst[y * W + x] := 1;
            Continue;
          end;
        hit := False;
        for j := -Radius to Radius do
          begin
            ny := y + j;
            if (ny < 0) or (ny >= H) then
              Continue;
            for i := -Radius to Radius do
              begin
                nx := x + i;
                if (nx < 0) or (nx >= W) then
                  Continue;
                if Src[ny * W + nx] <> 0 then
                  begin
                    hit := True;
                    Break;
                  end;
              end;
            if hit then
              Break;
          end;
        if hit then
          Dst[y * W + x] := 1
        else
          Dst[y * W + x] := 0;
      end;
end;

procedure Morph_Open(var Buf: TBinBuffer; W, H, Radius, Iter: Integer);
var
  tmp: TBinBuffer;
  i: Integer;
begin
  if Iter <= 0 then
    Exit;
  SetLength(tmp, W * H);
  for i := 1 to Iter do
    begin
      Erode_Pass(Buf, tmp, W, H, Radius);
      Buf := Copy(tmp);
      Dilate_Pass(Buf, tmp, W, H, Radius);
      Buf := Copy(tmp);
    end;
end;

procedure Morph_Close(var Buf: TBinBuffer; W, H, Radius, Iter: Integer);
var
  tmp: TBinBuffer;
  i: Integer;
begin
  if Iter <= 0 then
    Exit;
  SetLength(tmp, W * H);
  for i := 1 to Iter do
    begin
      Dilate_Pass(Buf, tmp, W, H, Radius);
      Buf := Copy(tmp);
      Erode_Pass(Buf, tmp, W, H, Radius);
      Buf := Copy(tmp);
    end;
end;

{ --------------------------------------------------------------------------
  stage 3: connected components (4 connectivity), label first, decide after

  Labelling instead of callback driven BFS keeps everything in one scope: pass
  one fills "labels" with 1..N plus per component area and rim contact, pass two
  walks the label map and rewrites the pixels the decision rejects.
  -------------------------------------------------------------------------- }

procedure Label_Components(Buf: TBinBuffer; W, H: Integer; Target: Byte;
  var Labels: TArray<Integer>; var Areas: TArray<Integer>;
  var Rim: TBytes; var Count_: Integer);
var
  stack: TArray<Integer>;
  sp, idx, x, y, nx, ny, lbl, total: Integer;

  procedure Push(V: Integer);
  begin
    if sp >= Length(stack) then
      SetLength(stack, Length(stack) * 2 + 64);
    stack[sp] := V;
    Inc(sp);
  end;

begin
  total := W * H;
  SetLength(Labels, total);
  SetLength(stack, 1024);
  SetLength(Areas, 256);
  SetLength(Rim, 256);
  Count_ := 0;

  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        idx := y * W + x;
        if (Buf[idx] <> Target) or (Labels[idx] <> 0) then
          Continue;

        Inc(Count_);
        lbl := Count_;
        if lbl > Length(Areas) then
          begin
            SetLength(Areas, Length(Areas) * 2);
            SetLength(Rim, Length(Rim) * 2);
          end;

        sp := 0;
        Push(idx);
        Labels[idx] := lbl;
        while sp > 0 do
          begin
            Dec(sp);
            idx := stack[sp];
            Inc(Areas[lbl - 1]);
            nx := idx mod W;
            ny := idx div W;
            if (nx = 0) or (ny = 0) or (nx = W - 1) or (ny = H - 1) then
              Rim[lbl - 1] := 1;

            if (nx > 0) and (Buf[idx - 1] = Target) and (Labels[idx - 1] = 0) then
              begin
                Labels[idx - 1] := lbl;
                Push(idx - 1);
              end;
            if (nx < W - 1) and (Buf[idx + 1] = Target) and (Labels[idx + 1] = 0) then
              begin
                Labels[idx + 1] := lbl;
                Push(idx + 1);
              end;
            if (ny > 0) and (Buf[idx - W] = Target) and (Labels[idx - W] = 0) then
              begin
                Labels[idx - W] := lbl;
                Push(idx - W);
              end;
            if (ny < H - 1) and (Buf[idx + W] = Target) and (Labels[idx + W] = 0) then
              begin
                Labels[idx + W] := lbl;
                Push(idx + W);
              end;
          end;
      end;
end;

procedure Fill_Enclosed_Holes(var Buf: TBinBuffer; W, H: Integer;
  Max_Hole_Area: Integer);
var
  labels, areas: TArray<Integer>;
  rim: TBytes;
  cnt, i, lbl: Integer;
  fill: TBytes;
begin
  Label_Components(Buf, W, H, 0, labels, areas, rim, cnt);
  if cnt <= 0 then
    Exit;

  SetLength(fill, cnt);
  for lbl := 1 to cnt do
    begin
      { A background component that touches the rim is the outside world; only
        enclosed ones are holes. Big enclosed regions are usually genuine gaps
        (between arm and body), so they are left alone. }
      if rim[lbl - 1] <> 0 then
        Continue;
      if (Max_Hole_Area > 0) and (areas[lbl - 1] > Max_Hole_Area) then
        Continue;
      fill[lbl - 1] := 1;
    end;

  for i := 0 to W * H - 1 do
    if (labels[i] > 0) and (fill[labels[i] - 1] <> 0) then
      Buf[i] := 1;
end;

procedure Prune_Islands(var Buf: TBinBuffer; W, H, Min_Area: Integer);
var
  labels, areas: TArray<Integer>;
  rim: TBytes;
  cnt, i: Integer;
  drop: TBytes;
begin
  if Min_Area <= 0 then
    Exit;
  Label_Components(Buf, W, H, 1, labels, areas, rim, cnt);
  if cnt <= 0 then
    Exit;

  SetLength(drop, cnt);
  for i := 1 to cnt do
    if areas[i - 1] < Min_Area then
      drop[i - 1] := 1;

  for i := 0 to W * H - 1 do
    if (labels[i] > 0) and (drop[labels[i] - 1] <> 0) then
      Buf[i] := 0;
end;

{ --------------------------------------------------------------------------
  public entry points
  -------------------------------------------------------------------------- }

function Sam3_Morph_Apply(Mask: TMRaster; const Opt: TSam3_Morph_Options): TMRaster;
var
  t: TSam3_Morph_Timing;
begin
  Result := Sam3_Morph_Apply(Mask, Opt, t);
end;

function Sam3_Morph_Apply(Mask: TMRaster; const Opt: TSam3_Morph_Options;
  out Timing: TSam3_Morph_Timing): TMRaster;
var
  w, h, x, y, i, radius: Integer;
  gray, work, blurred: TBytes;
  buf: TBinBuffer;
  thr: Byte;
  sigma: Single;
  t0, t1, t2, t3, t4, t5: UInt64;
begin
  Result := nil;
  FillChar(Timing, SizeOf(Timing), 0);
  if Mask = nil then
    Exit;

  if not Sam3_Morph_Active(Opt) then
    Exit(Mask.Clone);

  w := Mask.Width;
  h := Mask.Height;
  if (w <= 0) or (h <= 0) then
    Exit(Mask.Clone);

  thr := Opt.Threshold;
  if thr = 0 then
    thr := 128;

  { 1. read the mask as 8 bit coverage. Filtering stays on this 8 bit stage on
    purpose: median and the gaussian are edge aware work, geometry work belongs
    on the binary image below. }
  SetLength(gray, w * h);
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      gray[y * w + x] := Mask.PixelRed[x, y];
  t0 := Tick_Ms;

  { 2. denoise: median kills isolated pixels without moving the edge }
  if Opt.Median_Passes > 0 then
    begin
      SetLength(work, w * h);
      for i := 1 to Opt.Median_Passes do
        begin
          Median3_Pass(gray, work, w, h);
          gray := Copy(work);
        end;
    end;
  t1 := Tick_Ms;

  { 3. smooth: gaussian before the threshold rounds the staircase edge }
  sigma := Opt.Gaussian_Sigma;
  if sigma > 0 then
    begin
      SetLength(blurred, w * h);
      Gaussian_Pass(gray, blurred, w, h, sigma);
      gray := Copy(blurred);
    end;
  t2 := Tick_Ms;

  { 4. binarise }
  SetLength(buf, w * h);
  for i := 0 to w * h - 1 do
    if gray[i] >= thr then
      buf[i] := 1
    else
      buf[i] := 0;

  { 5. morphology: open removes speckles, close fills pinholes }
  radius := Opt.Kernel div 2;
  if radius < 1 then
    radius := 1;
  if radius > 7 then
    radius := 7;
  Morph_Open(buf, w, h, radius, Opt.Open_Iter);
  Morph_Close(buf, w, h, radius, Opt.Close_Iter);
  t3 := Tick_Ms;

  { 6. fill enclosed holes (reverse connectivity, not a blunt closing), then drop
    islands too small to matter (connected component statistics) }
  if Opt.Fill_Holes then
    Fill_Enclosed_Holes(buf, w, h, Opt.Max_Hole_Area);
  t4 := Tick_Ms;
  Prune_Islands(buf, w, h, Opt.Min_Island_Area);
  t5 := Tick_Ms;

  { 7. back to a white on black mask raster }
  Result := NewRaster;
  Result.SetSize(w, h);
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if buf[y * w + x] <> 0 then
        Result.Pixel[x, y] := TRColor($FFFFFFFF)
      else
        Result.Pixel[x, y] := TRColor($FF000000);

  Timing.Median_Ms := t1 - t0;
  Timing.Blur_Ms := t2 - t1;
  Timing.Morph_Ms := t3 - t2;
  Timing.Fill_Ms := t4 - t3;
  Timing.Prune_Ms := t5 - t4;
  Timing.Total_Ms := t5 - t0;
end;

procedure Sam3_Morph_Smooth_Graph(G: T2DPolygonGraph; Reduce_Epsilon: Single);
var
  i: Integer;
begin
  if G = nil then
    Exit;
  { Z's own in place spline smoothing: the same call Z.AI.Common uses when it
    turns a segmentation pool into a viewable polygon. Holes are smoothed too so
    the painted result shows no sharp pinhole next to a soft outline. }
  if G.Surround <> nil then
    G.Surround.SplineSmoothInSideClosed();
  for i := 0 to Length(G.Collapses) - 1 do
    if G.Collapses[i] <> nil then
      G.Collapses[i].SplineSmoothInSideClosed();

  { The spline resamples the ring and hands back far more vertices than it got
    (558 -> 5259 on a person outline). That is fine to measure but not to draw,
    so the smoothed graph is reduced again with Ramer-Douglas-Peucker: the shape
    the spline produced survives, the vertex count drops by an order of
    magnitude. Measured in isolation: a 5259 point ring -> 66 points at 0.75. }
  if Reduce_Epsilon > 0 then
    G.VertexReduction(Reduce_Epsilon);
end;

end.
