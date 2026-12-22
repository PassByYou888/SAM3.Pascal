program _339_Sam3_Label_Review;

{ Demo 339 - read label files back and audit them against the photo
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  No inference at all.  The demo takes the files demo _337 wrote - a YOLO text file
  and a COCO json - decodes every line, turns the normalised YOLO box back into
  pixels, lines it up with the COCO bbox of the same object, and paints both boxes
  onto the photo so a human can see at a glance whether the labels sit where the
  object is.

  Why a whole demo for this: label files are easy to write and easy to get silently
  wrong.  Swapped width and height, x/y left in pixels instead of 0..1, a class id
  that shifted by one, a box that runs off the frame - each of those passes a casual
  look and ruins a training run.  Every one of them is caught here in a second.

  Input (beside the exe, in this order of preference):
    _337_Sam3_Multi_Labels_yolo_multi.txt   + _337_Sam3_Multi_Labels_coco_multi.json
    _339_Sam3_Label_Review_yolo.txt         + _339_Sam3_Label_Review_coco.json
  The second pair is the copy-anywhere form: drop the exe plus those two files in a
  folder and it audits them.  --yolo= --coco= override both.

  Command line:
    --auto           audit, paint, exit
    --yolo=xx.txt    another YOLO file
    --coco=xx.json   another COCO file }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _339_Sam3_Label_ReviewForm;

const
  C_Boot_Error_File = '_339_Sam3_Label_Review_boot_error.txt';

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
  Application.Title := 'SAM3 339 Label Review';
  try
    Application.CreateForm(T339LabelReviewForm, Sam3LabelReviewForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
