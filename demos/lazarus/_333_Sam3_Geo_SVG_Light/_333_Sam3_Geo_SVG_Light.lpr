program _333_Sam3_Geo_SVG_Light;

{ Demo 333 - light SVG export: how much does simplification cost the shape?
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt -> one mask -> traced twice, at 0.5 px ("full") and 1.0 px
  ("light").  For each version the demo writes a standalone SVG, rasterises the
  polygon back to pixels, and compares that raster against the original mask pixel
  by pixel (IoU and area delta).

  A 4000 vertex path is 60-80 KB of SVG that no editor likes; a 1700 vertex path is a
  third of that and looks the same.  The question is always "how much accuracy did I
  trade" - and the answer has to be a number.

  Reads _333_Sam3_Geo_SVG_Light_data.jpg beside the exe.  Writes:
    _333_Sam3_Geo_SVG_Light_full.svg          tolerance 0.50 px
    _333_Sam3_Geo_SVG_Light_light.svg         tolerance 1.00 px
    _333_Sam3_Geo_SVG_Light_render_full.png   the polygon rasterised back
    _333_Sam3_Geo_SVG_Light_render_light.png
    _333_Sam3_Geo_SVG_Light_result.json / _run.log / _service.log / _screen.png

  Command line:
    --auto               export both rungs for "person", screenshot, exit
    --prompt=hair        any prompt (the window also has an edit box for it) }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _333_Sam3_Geo_SVG_LightForm;

const
  C_Boot_Error_File = '_333_Sam3_Geo_SVG_Light_boot_error.txt';

{ A form streaming error appears as a modal dialog: the process stays alive, no log
  line is written, and an unattended run hangs with an invisible window.  Writing the
  startup exception beside the exe turns that silence into a file name. }
procedure Write_Boot_Error(const S: string);
var
  f: TFileStream;
  raw: RawByteString;
begin
  raw := RawByteString(S + #13#10);
  try
    f := TFileStream.Create(ExtractFilePath(ParamStr(0)) + C_Boot_Error_File, fmCreate);
    try
      f.WriteBuffer(raw[1], Length(raw));
    finally
      f.Free;
    end;
  except
  end;
end;

var
  Path: string;
begin
  Path := ExtractFilePath(ParamStr(0)) + C_Boot_Error_File;
  if FileExists(Path) then
    try
      DeleteFile(Path);
    except
    end;

  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 333 Geo SVG Light';
  try
    Application.CreateForm(T333GeoSvgLightForm, Sam3GeoSvgLightForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
