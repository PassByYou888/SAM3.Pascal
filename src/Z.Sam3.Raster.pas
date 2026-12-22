unit Z.Sam3.Raster;

{ ******************************************************************************
  Z.Sam3.Raster - glue between SAM3 results and the Z raster stack.

  The service returns PNG side products (a full overlay plus one binary mask
  per detection). This unit turns them into Z.MemoryRaster objects, blends the
  masks onto the source photo with alpha and draws the instance boxes, so every
  demo only needs "compose and display" instead of re-implementing pixel maths.

  Everything here is pure Z.MemoryRaster; no FMX dependency, so the same code
  also works in a console tool or a VCL app.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes,
  Z.Core, Z.PascalStrings, Z.UnicodeMixedLib, Z.Geometry2D,
  Z.MemoryRaster, Z.Sam3.API, Z.Sam3.Morph;

type
  TSam3_Compose_Options = record
    Mask_Alpha: Byte;        { 0..255, how strongly the mask tints the photo }
    Draw_Boxes: Boolean;     { draw the returned box_xyxy outline }
    Box_Thickness: Integer;
    Dim_Outside: Boolean;    { keep background untouched (False) or darken it }
    Morph: TSam3_Morph_Options;  { optional clean-up applied to every mask }
  end;

const
  C_Sam3_Default_Compose: TSam3_Compose_Options = (
    Mask_Alpha: 110;
    Draw_Boxes: True;
    Box_Thickness: 2;
    Dim_Outside: False;
    Morph: (Enabled: False; Threshold: 128; Median_Passes: 0; Gaussian_Sigma: 0;
      Kernel: 3; Open_Iter: 0; Close_Iter: 0; Min_Island_Area: 0;
      Fill_Holes: False; Max_Hole_Area: 0; Smooth_Contour: False));

{ Builds a packed Z color from separate channels. Z stores TRColor as a
  cardinal in AARRGGBB order, matching the rc*32 constants in Z.MemoryRaster. }
function Sam3_RGBA(r, g, b: Byte; a: Byte = 255): TRColor; inline;

{ Stable, visually distinct color per detection index. }
function Sam3_Det_Color(Index: Integer): TRColor;

{ Decodes an encoded image (PNG/JPEG/...) held in memory. Returns nil on
  failure and fills Error_. }
function Sam3_Raster_From_Bytes(const Data: TBytes; out Error_: string): TMRaster;

{ Reads a raster from disk (used for the demo's source photo). }
function Sam3_Raster_From_File(const FileName: string; out Error_: string): TMRaster;

{ Alpha blends a binary mask (white = inside) over Dst using Color. The mask is
  scaled to Dst when the sizes differ, which keeps the helper usable even if a
  future service version returns a downsampled mask. }
procedure Sam3_Blend_Mask(Dst, Mask: TMRaster; Color: TRColor; Alpha: Byte);

{ Axis aligned rectangle outline. Coordinates are inclusive. }
procedure Sam3_Draw_Box(Dst: TMRaster; X1, Y1, X2, Y2: Integer;
  Color: TRColor; Thickness: Integer = 2);

{ Full preview: source photo + every detection mask + every box. The result is
  a new raster owned by the caller. Never nil when Base is valid. }
function Sam3_Compose_Preview(Base: TMRaster; const Job: TSam3_Job;
  const Options: TSam3_Compose_Options): TMRaster;

implementation

function Sam3_RGBA(r, g, b: Byte; a: Byte): TRColor;
begin
  Result := TRColor((Cardinal(a) shl 24) or (Cardinal(r) shl 16) or
    (Cardinal(g) shl 8) or Cardinal(b));
end;

const
  C_Palette: array [0 .. 7] of Cardinal = (
    $FFFF3B30, $FF34C759, $FF0A84FF, $FFFF9F0A,
    $FFBF5AF2, $FFFF375F, $FF64D2FF, $FFAC8E68);

function Sam3_Det_Color(Index: Integer): TRColor;
begin
  Result := TRColor(C_Palette[Index mod Length(C_Palette)]);
end;

function Sam3_Raster_From_Bytes(const Data: TBytes; out Error_: string): TMRaster;
var
  ms: TMemoryStream;
begin
  Result := nil;
  Error_ := '';
  if Length(Data) = 0 then
    begin
      Error_ := 'empty image buffer';
      Exit;
    end;
  ms := TMemoryStream.Create;
  try
    ms.WriteBuffer(Data[0], Length(Data));
    ms.Position := 0;
    try
      Result := NewRasterFromStream(ms);
    except
      on e: Exception do
        begin
          Result := nil;
          Error_ := 'decode failed: ' + e.Message;
        end;
    end;
  finally
    ms.Free;
  end;
  if Result = nil then
    if Error_ = '' then
      Error_ := 'unsupported image data';
end;

function Sam3_Raster_From_File(const FileName: string; out Error_: string): TMRaster;
begin
  Result := nil;
  Error_ := '';
  if not FileExists(FileName) then
    begin
      Error_ := 'file not found: ' + FileName;
      Exit;
    end;
  try
    Result := NewRasterFromFile(FileName);
  except
    on e: Exception do
      begin
        Result := nil;
        Error_ := 'load failed: ' + e.Message;
      end;
  end;
  if Result = nil then
    if Error_ = '' then
      Error_ := 'unsupported image file: ' + FileName;
end;

procedure Sam3_Blend_Mask(Dst, Mask: TMRaster; Color: TRColor; Alpha: Byte);
var
  x, y, mx, my: Integer;
  w, h, mw, mh: Integer;
  v: Integer;
  a, ia: Integer;
  cr, cg, cb: Integer;
  dr, dg, db: Integer;
begin
  if (Dst = nil) or (Mask = nil) or (Alpha = 0) then
    Exit;
  w := Dst.Width;
  h := Dst.Height;
  mw := Mask.Width;
  mh := Mask.Height;
  if (w <= 0) or (h <= 0) or (mw <= 0) or (mh <= 0) then
    Exit;

  cr := (Cardinal(Color) shr 16) and $FF;
  cg := (Cardinal(Color) shr 8) and $FF;
  cb := Cardinal(Color) and $FF;

  for y := 0 to h - 1 do
    begin
      my := (y * mh) div h;
      if my >= mh then
        my := mh - 1;
      for x := 0 to w - 1 do
        begin
          mx := (x * mw) div w;
          if mx >= mw then
            mx := mw - 1;
          { Mask PNG is 8 bit grayscale; its red channel is the coverage. }
          v := Mask.PixelRed[mx, my];
          if v < 96 then
            Continue;
          a := (Alpha * v) div 255;
          ia := 255 - a;
          dr := Dst.PixelRed[x, y];
          dg := Dst.PixelGreen[x, y];
          db := Dst.PixelBlue[x, y];
          dr := (dr * ia + cr * a) div 255;
          dg := (dg * ia + cg * a) div 255;
          db := (db * ia + cb * a) div 255;
          Dst.Pixel[x, y] := Sam3_RGBA(dr, dg, db, 255);
        end;
    end;
end;

procedure Sam3_Draw_Box(Dst: TMRaster; X1, Y1, X2, Y2: Integer;
  Color: TRColor; Thickness: Integer);
var
  i, x, y: Integer;
  w, h: Integer;
begin
  if Dst = nil then
    Exit;
  w := Dst.Width;
  h := Dst.Height;
  if (w <= 0) or (h <= 0) then
    Exit;
  if Thickness < 1 then
    Thickness := 1;

  if X1 > X2 then
    begin
      i := X1; X1 := X2; X2 := i;
    end;
  if Y1 > Y2 then
    begin
      i := Y1; Y1 := Y2; Y2 := i;
    end;
  if X1 < 0 then X1 := 0;
  if Y1 < 0 then Y1 := 0;
  if X2 >= w then X2 := w - 1;
  if Y2 >= h then Y2 := h - 1;

  for i := 0 to Thickness - 1 do
    begin
      y := Y1 + i;
      if y < h then
        for x := X1 to X2 do
          Dst.Pixel[x, y] := Color;
      y := Y2 - i;
      if y >= 0 then
        for x := X1 to X2 do
          Dst.Pixel[x, y] := Color;
      x := X1 + i;
      if x < w then
        for y := Y1 to Y2 do
          Dst.Pixel[x, y] := Color;
      x := X2 - i;
      if x >= 0 then
        for y := Y1 to Y2 do
          Dst.Pixel[x, y] := Color;
    end;
end;

function Sam3_Compose_Preview(Base: TMRaster; const Job: TSam3_Job;
  const Options: TSam3_Compose_Options): TMRaster;
var
  i, ai: Integer;
  mask, clean: TMRaster;
  err: string;
  c: TRColor;
begin
  Result := nil;
  if Base = nil then
    Exit;

  Result := Base.Clone;
  if Result = nil then
    Exit;

  for i := 0 to Length(Job.Detections) - 1 do
    begin
      c := Sam3_Det_Color(i);
      ai := Job.Find_Artifact(Format('det_%d.mask.png', [Job.Detections[i].Mask_Index]));
      if ai >= 0 then
        begin
          mask := Sam3_Raster_From_Bytes(Job.Artifacts[ai].Data, err);
          if mask <> nil then
            try
              { Morphology runs on the decoded mask, before tinting, so the
                switch in the demo really changes the outlined shape and not
                just the colour intensity. }
              if Sam3_Morph_Active(Options.Morph) then
                begin
                  clean := Sam3_Morph_Apply(mask, Options.Morph);
                  try
                    Sam3_Blend_Mask(Result, clean, c, Options.Mask_Alpha);
                  finally
                    clean.Free;
                  end;
                end
              else
                Sam3_Blend_Mask(Result, mask, c, Options.Mask_Alpha);
            finally
              mask.Free;
            end;
        end;
      if Options.Draw_Boxes then
        Sam3_Draw_Box(Result,
          Round(Job.Detections[i].Box_XYXY[0]), Round(Job.Detections[i].Box_XYXY[1]),
          Round(Job.Detections[i].Box_XYXY[2]), Round(Job.Detections[i].Box_XYXY[3]),
          c, Options.Box_Thickness);
    end;
end;

end.
