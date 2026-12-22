program _337_Sam3_Multi_Labels;

{ Demo 337 - one point prompt, several candidates, one label per object
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  A point prompt at a low threshold comes back with several overlapping candidate
  instances.  Each candidate is decoded into a mask, measured from the pixels
  itself (tight bbox, area, connected blob count, traced outer ring), and then kept
  or dropped: too small, or a near duplicate of a better scoring candidate.  Every
  kept instance becomes one YOLO line and one COCO annotation, so the label file
  describes N objects instead of one union blob.

  Why it matters: multi object labelling is where naive export breaks.  You either
  ship one giant box (a detector can never learn two objects from it) or you ship
  duplicates that double count the same pixels.  The table shows, per candidate,
  why it was kept or dropped, and the checks prove the file counts match the
  objects that were actually kept.

  Reads _337_Sam3_Multi_Labels_data.jpg beside the exe.  Writes:
    _337_Sam3_Multi_Labels_yolo_multi.txt   one normalised box per kept instance
    _337_Sam3_Multi_Labels_coco_multi.json  one annotation per kept instance
    _337_Sam3_Multi_Labels_instances.csv    every candidate, kept or not
    _337_Sam3_Multi_Labels_report.txt       the table, on disk
    _337_Sam3_Multi_Labels_sheet.png        first four kept masks, tinted
    _337_Sam3_Multi_Labels_result.json / _run.log / _service.log / _screen.png

  Command line:
    --auto                    point (0.62,0.42) / threshold 0.25, export, exit
    --point=0.50,0.50         another point
    --threshold=0.20          another threshold }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _337_Sam3_Multi_LabelsForm;

const
  C_Boot_Error_File = '_337_Sam3_Multi_Labels_boot_error.txt';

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
  Application.Title := 'SAM3 337 Multi Labels';
  try
    Application.CreateForm(T337MultiLabelsForm, Sam3MultiLabelsForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
