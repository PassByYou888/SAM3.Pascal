program _340_Sam3_Geo_Islands;

{ Demo 340 - a hole with an island in it: what does a flat polygon graph do with it?
  (Lazarus / FPC port.  No service, no photo: the mask is generated in code, so the
  demo is deterministic and runs in about a second.)

  The mask holds three regions: a ring (outer circle minus a circular hole), an island
  standing inside that hole, and a detached square.  Every region is traced and
  measured, and the totals are compared with the mask pixel count.

  The question this demo answers is the one a reader always asks about nested shapes:
  a T2DPolygonGraph is one outer loop plus holes, so a loop inside a hole has nowhere
  to live.  The library makes the island its own region; the demo proves that this
  loses nothing - the region areas still add up to the mask.

  Writes, beside the exe:
    _340_Sam3_Geo_Islands_mask.png      the synthetic mask
    _340_Sam3_Geo_Islands_render.png    the traced polygons rasterised back
    _340_Sam3_Geo_Islands_result.json   per region numbers, totals, union IoU
    _340_Sam3_Geo_Islands_run.log / _screen.png

  Command line:
    --auto     run once, screenshot, exit }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _340_Sam3_Geo_IslandsForm;

const
  C_Boot_Error_File = '_340_Sam3_Geo_Islands_boot_error.txt';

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
  Application.Title := 'SAM3 340 Geo Islands';
  try
    Application.CreateForm(T340GeoIslandsForm, Sam3GeoIslandsForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
