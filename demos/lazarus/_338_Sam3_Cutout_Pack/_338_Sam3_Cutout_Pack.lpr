program _338_Sam3_Cutout_Pack;

{ Demo 338 - one mask, four deliverables: matte, RGBA cutout, green plate,
  white plate  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  A text prompt returns one clean subject mask.  From it this demo builds the four
  files a compositing or dataset pipeline actually asks for:
    _matte.png      black / white coverage map
    _cutout.png     RGBA cutout, alpha 255 on the subject and 0 outside
    _on_green.png   the cutout over chroma green (0,177,64)
    _on_white.png   the cutout over pure white

  Why it matters: alpha is where cut-out pipelines break silently.  A PNG saved as
  RGB24 looks right in a viewer and has no transparency; a mask read off the wrong
  channel eats the subject.  Every check below is measured on the file that was
  written, after a read back.

  Reads _338_Sam3_Cutout_Pack_data.jpg beside the exe.  Writes the four images plus
  _report.txt / _sheet.png / _result.json / _run.log / _service.log / _screen.png.

  Command line:
    --auto                    text "person", threshold 0.50, export, exit
    --text=dog                another prompt
    --threshold=0.40          another threshold
    --point=0.50,0.50         point prompt instead of text }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _338_Sam3_Cutout_PackForm;

const
  C_Boot_Error_File = '_338_Sam3_Cutout_Pack_boot_error.txt';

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
  Application.Title := 'SAM3 338 Cutout Pack';
  try
    Application.CreateForm(T338CutoutPackForm, Sam3CutoutPackForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
