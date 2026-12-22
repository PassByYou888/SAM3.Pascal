program _335_Sam3_Mask_Morph;

{ Demo 335 - morphology clean-up: erode, dilate, open, close.
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt -> one mask -> four classic binary passes with a 4-neighbour
  structuring element: erode 1, dilate 1, open (erode then dilate), close (dilate
  then erode).  Each variant reports its pixel count, its area relative to the raw
  mask and its IoU against the raw mask.  A 3x2 sheet shows raw / erode / dilate /
  open / close next to the source photo.

  Raw SAM masks come with one pixel spikes and pinholes.  Erode kills the spikes but
  eats thin structures; dilate fills pinholes but fattens the silhouette.  Open and
  close are the two "keep the shape, drop the noise" answers, and the table says what
  each one costs in area and IoU.

  Reads _335_Sam3_Mask_Morph_data.jpg beside the exe.  Writes:
    _335_Sam3_Mask_Morph_raw.png / _erode.png / _dilate.png / _open.png / _close.png
    _335_Sam3_Mask_Morph_montage.png      the 3x2 sheet
    _335_Sam3_Mask_Morph_result.json / _run.log / _service.log / _screen.png

  Command line:
    --auto               run all passes for "person", screenshot, exit
    --prompt=hair        any prompt (the window also has an edit box for it) }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _335_Sam3_Mask_MorphForm;

const
  C_Boot_Error_File = '_335_Sam3_Mask_Morph_boot_error.txt';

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
  Application.Title := 'SAM3 335 Mask Morph';
  try
    Application.CreateForm(T335MaskMorphForm, Sam3MaskMorphForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
