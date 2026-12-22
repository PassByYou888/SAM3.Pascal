unit Z.Sam3.Post;

{ ******************************************************************************
  Z.Sam3.Post - the analysis and rules half of the segmentation pipeline.

  A production SAM deployment is layered, not one big function:

    inference      SAM3 service            prompt in, probability mask out
    analysis       this unit + Z.Sam3.Morph clean the mask, then measure blobs
    rules          this unit               area / fill / count verdict per blob
    render         Z.Sam3.Raster           tint, outline, box, numbers

  The clean-up chain itself lives in Z.Sam3.Morph because it is pure pixel work
  that the raster previews also use. What belongs here is what turns "a clean
  mask" into "usable numbers":

    - connected component statistics on the cleaned mask (area, bbox, centroid,
      boundary length, box fill ratio) - the same numbers OpenCV would give from
      connectedComponentsWithStats
    - a business verdict per blob, so a caller can decide without re-measuring
    - a one line report with the per stage cost of the clean-up

  Design rules borrowed from the field, kept deliberately conservative:
    * the model boundary is the prior, nothing here is allowed to invent shape
    * filtering that cares about intensity happens on the 8 bit mask, geometry
      happens on the binary image (see Z.Sam3.Morph)
    * holes are filled by reverse connectivity with an area bound, never by a
      blanket close that eats real gaps
    * small components are dropped by measured area, not by erosion
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes, Math,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster,
  Z.Sam3.Morph, Z.Sam3.Raster;

type
  { Why a blob did not pass the rules. bv_Pass is the only good value. }
  TSam3_Blob_Verdict = (bv_Pass, bv_Too_Small, bv_Too_Large, bv_Too_Thin);

  { One connected component of the cleaned mask, already measured. }
  TSam3_Blob = record
    Area: Integer;
    X1, Y1, X2, Y2: Integer;      { inclusive pixel bounds }
    Cx, Cy: Single;               { centroid }
    Boundary: Integer;            { boundary pixel count, cheap perimeter proxy }
    Fill: Single;                 { area / bounding box area, 1.0 fills the box }
    Verdict: TSam3_Blob_Verdict;
  end;
  TSam3_Blobs = array of TSam3_Blob;

  { Business rules. Every field is opt in: C_Sam3_Post_Rules_Any accepts all. }
  TSam3_Post_Rules = record
    Min_Area: Integer;            { blob must reach this area, 0 = ignore }
    Max_Area: Integer;            { 0 = no upper bound }
    Min_Fill: Single;             { 0 = ignore; thin spurs fall below this }
    Max_Count: Integer;           { 0 = any number of blobs }
  end;

  { Everything one post processing pass produces. Dispose it with
    Sam3_Post_Dispose, the mask inside is owned by the record. }
  TSam3_Post_Result = record
    Ok: Boolean;
    Error_: string;
    Mask: TMRaster;               { cleaned mask, white = inside }
    Blobs: TSam3_Blobs;           { measured AFTER the clean-up }
    Dropped: Integer;             { blobs that failed a rule }
    Pass: Boolean;                { the overall business verdict }
    Notes: string;                { one line, safe to log or show }
    Timing: TSam3_Morph_Timing;   { where the clean-up time went }
  end;

const
  C_Sam3_Post_Rules_Any: TSam3_Post_Rules =
    (Min_Area: 0; Max_Area: 0; Min_Fill: 0; Max_Count: 0);

  { A sane starting point for object segmentation: a blob has to cover at least
    64 px, fill at least a tenth of its box, and there may be any number. }
  C_Sam3_Post_Rules_Object: TSam3_Post_Rules =
    (Min_Area: 64; Max_Area: 0; Min_Fill: 0.1; Max_Count: 0);

{ Clean the mask with Opt, measure the remaining blobs, apply Rules.
  Never raises; on a dead input it returns Ok = False and Error_ set. }
function Sam3_Post_Run(Source: TMRaster; const Opt: TSam3_Morph_Options;
  const Rules: TSam3_Post_Rules): TSam3_Post_Result;

{ Frees Mask and resets the record. Safe on an already disposed record. }
procedure Sam3_Post_Dispose(var R: TSam3_Post_Result);

{ Multi line report: header with counts and stage cost, then one line per blob.
  This is what the demos log so a screenshot explains itself. }
function Sam3_Post_Report(const R: TSam3_Post_Result): string;

function Sam3_Post_Verdict_Text(V: TSam3_Blob_Verdict): string;

{ Render layer: tint the mask, outline it and box every blob with its number.
  Dst must be the same size as Mask (or larger); it is drawn in place. }
{ Render layer: tint the mask, outline it and box every blob with its number.
  Dst must be the same size as Mask (or larger); it is drawn in place. }
procedure Sam3_Post_Draw(Dst: TMRaster; const R: TSam3_Post_Result;
  Tint: TRColor);

{ Rules are a data record, not a compile time constant: a production line
  changes the thresholds far more often than the algorithm.

  S may be
    'any' | 'object'                     named presets
    'minarea:64'                         one field
    'minarea:64,minfill:0.1,max:3'       several fields, comma or space
  Field names: minarea, maxarea, minfill, max (alias maxcount). Unknown keys or
  a bad number make the call return False and leave Rules untouched. }
function Sam3_Post_Rules_Parse(const S: string;
  var Rules: TSam3_Post_Rules): Boolean;

{ 'minarea 64  maxarea -  minfill 0.10  max -' - fit for a log line. }
function Sam3_Post_Rules_Summary(const Rules: TSam3_Post_Rules): string;

{ '64/0.10/-' (minarea / minfill / max) - fit for a status label. }
function Sam3_Post_Rules_Short(const Rules: TSam3_Post_Rules): string;

implementation

function Sam3_Post_Verdict_Text(V: TSam3_Blob_Verdict): string;
begin
  case V of
    bv_Too_Small: Result := 'too-small';
    bv_Too_Large: Result := 'too-large';
    bv_Too_Thin: Result := 'too-thin';
  else
    Result := 'pass';
  end;
end;

{ 4 connected labeling of the cleaned mask. One pass records area, bounds and
  centroid sums; boundary length is measured afterwards from the label map so we
  do not walk the neighbourhood twice per pixel inside the BFS. }
procedure Measure_Blobs(Mask: TMRaster; var Blobs: TSam3_Blobs);
var
  w, h, total, i, x, y, px, py, idx, lbl, cnt, sp: Integer;
  labels: TArray<Integer>;
  areas, sum_x, sum_y, x1, y1, x2, y2, edge: TArray<Integer>;
  stack: TArray<Integer>;

  procedure Push(V: Integer);
  begin
    if sp >= Length(stack) then
      SetLength(stack, Length(stack) * 2 + 256);
    stack[sp] := V;
    Inc(sp);
  end;

begin
  Blobs := nil;
  if (Mask = nil) or (Mask.Width <= 0) or (Mask.Height <= 0) then
    Exit;

  w := Mask.Width;
  h := Mask.Height;
  total := w * h;
  SetLength(labels, total);
  SetLength(stack, 2048);
  cnt := 0;
  SetLength(areas, 64);
  SetLength(sum_x, 64);
  SetLength(sum_y, 64);
  SetLength(x1, 64);
  SetLength(y1, 64);
  SetLength(x2, 64);
  SetLength(y2, 64);
  SetLength(edge, 64);

  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        idx := y * w + x;
        if (labels[idx] <> 0) or (Mask.PixelRed[x, y] < 128) then
          Continue;

        Inc(cnt);
        lbl := cnt;
        if lbl > Length(areas) then
          begin
            SetLength(areas, Length(areas) * 2);
            SetLength(sum_x, Length(areas));
            SetLength(sum_y, Length(areas));
            SetLength(x1, Length(areas));
            SetLength(y1, Length(areas));
            SetLength(x2, Length(areas));
            SetLength(y2, Length(areas));
            SetLength(edge, Length(areas));
          end;
        x1[lbl - 1] := x;
        y1[lbl - 1] := y;
        x2[lbl - 1] := x;
        y2[lbl - 1] := y;

        sp := 0;
        Push(idx);
        labels[idx] := lbl;
        while sp > 0 do
          begin
            Dec(sp);
            idx := stack[sp];
            px := idx mod w;
            py := idx div w;
            Inc(areas[lbl - 1]);
            sum_x[lbl - 1] := sum_x[lbl - 1] + px;
            sum_y[lbl - 1] := sum_y[lbl - 1] + py;
            if px < x1[lbl - 1] then
              x1[lbl - 1] := px;
            if py < y1[lbl - 1] then
              y1[lbl - 1] := py;
            if px > x2[lbl - 1] then
              x2[lbl - 1] := px;
            if py > y2[lbl - 1] then
              y2[lbl - 1] := py;

            if (px > 0) and (labels[idx - 1] = 0) and (Mask.PixelRed[px - 1, py] >= 128) then
              begin
                labels[idx - 1] := lbl;
                Push(idx - 1);
              end;
            if (px < w - 1) and (labels[idx + 1] = 0) and (Mask.PixelRed[px + 1, py] >= 128) then
              begin
                labels[idx + 1] := lbl;
                Push(idx + 1);
              end;
            if (py > 0) and (labels[idx - w] = 0) and (Mask.PixelRed[px, py - 1] >= 128) then
              begin
                labels[idx - w] := lbl;
                Push(idx - w);
              end;
            if (py < h - 1) and (labels[idx + w] = 0) and (Mask.PixelRed[px, py + 1] >= 128) then
              begin
                labels[idx + w] := lbl;
                Push(idx + w);
              end;
          end;
      end;

  if cnt = 0 then
    Exit;

  { boundary pixels: foreground with at least one 4 neighbour outside the blob }
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        idx := y * w + x;
        lbl := labels[idx];
        if lbl = 0 then
          Continue;
        if (x = 0) or (y = 0) or (x = w - 1) or (y = h - 1) or
          (labels[idx - 1] <> lbl) or (labels[idx + 1] <> lbl) or
          (labels[idx - w] <> lbl) or (labels[idx + w] <> lbl) then
          Inc(edge[lbl - 1]);
      end;

  SetLength(Blobs, cnt);
  for i := 0 to cnt - 1 do
    begin
      Blobs[i].Area := areas[i];
      Blobs[i].X1 := x1[i];
      Blobs[i].Y1 := y1[i];
      Blobs[i].X2 := x2[i];
      Blobs[i].Y2 := y2[i];
      Blobs[i].Cx := sum_x[i] / areas[i];
      Blobs[i].Cy := sum_y[i] / areas[i];
      Blobs[i].Boundary := edge[i];
      Blobs[i].Fill := areas[i] / ((x2[i] - x1[i] + 1) * (y2[i] - y1[i] + 1));
      Blobs[i].Verdict := bv_Pass;
    end;
end;

function Sam3_Post_Run(Source: TMRaster; const Opt: TSam3_Morph_Options;
  const Rules: TSam3_Post_Rules): TSam3_Post_Result;
var
  i, dropped: Integer;
  all_pass: Boolean;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Mask := nil;

  if Source = nil then
    begin
      Result.Ok := False;
      Result.Error_ := 'no source mask';
      Result.Notes := 'post: no source mask';
      Exit;
    end;

  Result.Mask := Sam3_Morph_Apply(Source, Opt, Result.Timing);
  if Result.Mask = nil then
    begin
      Result.Ok := False;
      Result.Error_ := 'clean-up produced no raster';
      Result.Notes := 'post: clean-up failed';
      Exit;
    end;

  Measure_Blobs(Result.Mask, Result.Blobs);

  dropped := 0;
  all_pass := True;
  for i := 0 to Length(Result.Blobs) - 1 do
    begin
      if (Rules.Min_Area > 0) and (Result.Blobs[i].Area < Rules.Min_Area) then
        Result.Blobs[i].Verdict := bv_Too_Small
      else if (Rules.Max_Area > 0) and (Result.Blobs[i].Area > Rules.Max_Area) then
        Result.Blobs[i].Verdict := bv_Too_Large
      else if (Rules.Min_Fill > 0) and (Result.Blobs[i].Fill < Rules.Min_Fill) then
        Result.Blobs[i].Verdict := bv_Too_Thin;

      if Result.Blobs[i].Verdict <> bv_Pass then
        begin
          Inc(dropped);
          all_pass := False;
        end;
    end;
  Result.Dropped := dropped;

  Result.Pass := (Length(Result.Blobs) > 0) and all_pass;
  if (Rules.Max_Count > 0) and (Length(Result.Blobs) > Rules.Max_Count) then
    begin
      Result.Pass := False;
      Result.Notes := Format('post: %d blob(s) > max %d, verdict FAIL; clean %d ms',
        [Length(Result.Blobs), Rules.Max_Count, Result.Timing.Total_Ms]);
    end
  else if not Result.Pass then
    Result.Notes := Format('post: %d blob(s), %d dropped by rules, verdict FAIL; clean %d ms',
      [Length(Result.Blobs), dropped, Result.Timing.Total_Ms])
  else
    Result.Notes := Format('post: %d blob(s), verdict PASS; clean %d ms',
      [Length(Result.Blobs), Result.Timing.Total_Ms]);

  Result.Ok := True;
end;

procedure Sam3_Post_Dispose(var R: TSam3_Post_Result);
begin
  if R.Mask <> nil then
    FreeAndNil(R.Mask);
  R.Blobs := nil;
  R.Ok := False;
  R.Pass := False;
  R.Notes := '';
end;

function Sam3_Post_Report(const R: TSam3_Post_Result): string;
var
  i: Integer;
  s: TStringList;
begin
  s := TStringList.Create;
  try
    if not R.Ok then
      s.Add('post: failed - ' + R.Error_)
    else
      begin
        s.Add(Format('post: blobs=%d dropped=%d pass=%s', [Length(R.Blobs),
          R.Dropped, BoolToStr(R.Pass, True)]));
        if R.Timing.Total_Ms > 0 then
          s.Add(Format('  clean %.0f ms  median=%d blur=%d morph=%d fill=%d prune=%d',
            [1.0 * R.Timing.Total_Ms, R.Timing.Median_Ms, R.Timing.Blur_Ms,
            R.Timing.Morph_Ms, R.Timing.Fill_Ms, R.Timing.Prune_Ms]));
        for i := 0 to Length(R.Blobs) - 1 do
          s.Add(Format('  blob[%d] area=%d bbox=(%d,%d)-(%d,%d) fill=%.3f ' +
            'boundary=%d centre=(%.0f,%.0f) %s',
            [i, R.Blobs[i].Area, R.Blobs[i].X1, R.Blobs[i].Y1, R.Blobs[i].X2,
            R.Blobs[i].Y2, R.Blobs[i].Fill, R.Blobs[i].Boundary,
            R.Blobs[i].Cx, R.Blobs[i].Cy,
            Sam3_Post_Verdict_Text(R.Blobs[i].Verdict)]));
      end;
    Result := TrimRight(s.Text);
  finally
    s.Free;
  end;
end;

procedure Sam3_Post_Draw(Dst: TMRaster; const R: TSam3_Post_Result;
  Tint: TRColor);
var
  i: Integer;
begin
  if (Dst = nil) or (not R.Ok) or (R.Mask = nil) then
    Exit;
  { Semi transparent tint of the cleaned mask, then the outline and one box per
    measured blob: the same three things every SAM demo draws, now driven by the
    analysis result instead of by hand. }
  Sam3_Blend_Mask(Dst, R.Mask, Tint, 92);
  for i := 0 to Length(R.Blobs) - 1 do
    Sam3_Draw_Box(Dst, R.Blobs[i].X1, R.Blobs[i].Y1, R.Blobs[i].X2, R.Blobs[i].Y2,
      Sam3_RGBA(255, 255, 255, 180), 2);
end;

function Sam3_Post_Rules_Short(const Rules: TSam3_Post_Rules): string;
begin
  if Rules.Max_Area > 0 then
    Result := Format('%d..%d', [Rules.Min_Area, Rules.Max_Area])
  else
    Result := IntToStr(Rules.Min_Area);
  Result := Result + '/' + Format('%.2f', [Rules.Min_Fill]);
  if Rules.Max_Count > 0 then
    Result := Result + '/' + IntToStr(Rules.Max_Count)
  else
    Result := Result + '/-';
end;

function Sam3_Post_Rules_Summary(const Rules: TSam3_Post_Rules): string;
var
  s: string;
begin
  s := Format('minarea %d', [Rules.Min_Area]);
  if Rules.Max_Area > 0 then
    s := s + Format('  maxarea %d', [Rules.Max_Area]);
  s := s + Format('  minfill %.2f', [Rules.Min_Fill]);
  if Rules.Max_Count > 0 then
    s := s + Format('  max %d', [Rules.Max_Count])
  else
    s := s + '  max -';
  Result := s;
end;

{ Accepts 'any', 'object', 'default', or a comma/space separated list of
  key:value pairs. Unknown key or bad number -> False, Rules untouched. }
function Sam3_Post_Rules_Parse(const S: string;
  var Rules: TSam3_Post_Rules): Boolean;
var
  work: TSam3_Post_Rules;
  body, item, key, val: string;
  items: TStringList;
  i, p: Integer;
  iv: Integer;
  fv: Single;
  ok: Boolean;
begin
  body := Trim(LowerCase(S));
  if (body = '') or (body = 'default') or (body = 'object') then
    begin
      Rules := C_Sam3_Post_Rules_Object;
      Exit(True);
    end;
  if body = 'any' then
    begin
      Rules := C_Sam3_Post_Rules_Any;
      Exit(True);
    end;

  work := Rules;
  items := TStringList.Create;
  try
    items.Delimiter := ',';
    items.StrictDelimiter := False;
    items.DelimitedText := StringReplace(body, ' ', ',', [rfReplaceAll]);
    ok := True;
    for i := 0 to items.Count - 1 do
      begin
        item := Trim(items[i]);
        if item = '' then
          Continue;
        p := Pos(':', item);
        if p < 2 then
          begin
            ok := False;
            Break;
          end;
        key := Trim(Copy(item, 1, p - 1));
        val := Trim(Copy(item, p + 1, MaxInt));
        if (key = 'minarea') or (key = 'min') then
          begin
            if not TryStrToInt(val, iv) then
              ok := False
            else
              work.Min_Area := iv;
          end
        else if key = 'maxarea' then
          begin
            if not TryStrToInt(val, iv) then
              ok := False
            else
              work.Max_Area := iv;
          end
        else if (key = 'max') or (key = 'maxcount') then
          begin
            if not TryStrToInt(val, iv) then
              ok := False
            else
              work.Max_Count := iv;
          end
        else if (key = 'minfill') or (key = 'fill') then
          begin
            if not TryStrToFloat(val, fv) then
              ok := False
            else
              work.Min_Fill := fv;
          end
        else
          ok := False;
        if not ok then
          Break;
      end;
    if ok then
      Rules := work;
    Result := ok;
  finally
    items.Free;
  end;
end;

end.
