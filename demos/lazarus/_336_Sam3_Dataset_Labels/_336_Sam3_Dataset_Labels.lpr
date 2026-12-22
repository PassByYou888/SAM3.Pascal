program _336_Sam3_Dataset_Labels;

{ Demo 336 - from a SAM mask to training labels (YOLO txt + COCO json).
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt -> one mask -> one tight bbox + one traced polygon -> three real
  label files (YOLO .txt, COCO .json, polygon .txt) plus a self-check report.  The
  table is the check result, not a story: every row is a number that must land in a
  range, or a PASS/FAIL.

  "The mask is good" is not a label.  A label needs a normalised box in the right
  coordinate system, an area that matches the mask, and a polygon that closes.  This
  demo produces all of them and then re-reads the files it just wrote to prove that
  what a trainer will parse describes the mask that was on screen.

  Reads _336_Sam3_Dataset_Labels_data.jpg beside the exe.  Writes:
    _336_Sam3_Dataset_Labels_yolo.txt     "0 cx cy w h", normalised
    _336_Sam3_Dataset_Labels_coco.json    bbox + segmentation + area
    _336_Sam3_Dataset_Labels_poly.txt     x,y per line, image pixels
    _336_Sam3_Dataset_Labels_report.txt   the check table
    _336_Sam3_Dataset_Labels_mask.png / _check.png / _result.json / _screen.png
    _336_Sam3_Dataset_Labels_run.log / _service.log

  Command line:
    --auto               export labels for "person", screenshot, exit
    --prompt=hair        any prompt (the window also has an edit box for it) }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _336_Sam3_Dataset_LabelsForm;

const
  C_Boot_Error_File = '_336_Sam3_Dataset_Labels_boot_error.txt';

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
  Application.Title := 'SAM3 336 Dataset Labels';
  try
    Application.CreateForm(T336DatasetLabelsForm, Sam3DatasetLabelsForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
