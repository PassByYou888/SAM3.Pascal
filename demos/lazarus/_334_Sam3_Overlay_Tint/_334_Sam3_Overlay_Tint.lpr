program _334_Sam3_Overlay_Tint;

{ Demo 334 - mask tinting: four opacity levels on the real photo.
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt -> one mask -> the mask is painted onto the source photo at
  25 / 50 / 75 / 100 %.  Each version is saved, a 2x2 contact sheet is assembled for
  quick review, and the table reports how many pixels were painted and how far the
  colour moved inside the mask.

  The overlay is what a user actually sees in a product.  At 25 % the photo still
  reads clearly but the mask edge is weak; at 100 % the geometry is obvious and the
  photo is gone.  The colour delta is the number that locates the breaking point.

  Reads _334_Sam3_Overlay_Tint_data.jpg beside the exe.  Writes:
    _334_Sam3_Overlay_Tint_a25.png / _a50.png / _a75.png / _a100.png
    _334_Sam3_Overlay_Tint_montage.png    the 2x2 sheet
    _334_Sam3_Overlay_Tint_result.json / _run.log / _service.log / _screen.png

  Command line:
    --auto               render all four levels for "person", screenshot, exit
    --prompt=hair        any prompt (the window also has an edit box for it) }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _334_Sam3_Overlay_TintForm;

const
  C_Boot_Error_File = '_334_Sam3_Overlay_Tint_boot_error.txt';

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
  Application.Title := 'SAM3 334 Overlay Tint';
  try
    Application.CreateForm(T334OverlayTintForm, Sam3OverlayTintForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
