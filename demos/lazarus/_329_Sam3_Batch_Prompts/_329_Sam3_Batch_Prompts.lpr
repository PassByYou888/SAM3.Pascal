program _329_Sam3_Batch_Prompts;

{ Demo 329 - a prompt list in, a labelled batch out
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One session, several prompts.  Only the first call pays for the visual encoding;
  every later prompt reuses the cached encoder inside the service and comes back in
  a fraction of the time.  Each prompt writes its own overlay and mask, the batch
  writes one summary CSV, and the window shows a contact sheet built from the
  returned overlays so the whole batch can be judged in one glance.

  Single prompt demos prove the API works; a batch proves the service stays alive
  across a list and that a failure is per item, not per run - one prompt that finds
  nothing must not take the others down.

  Reads _329_Sam3_Batch_Prompts_data.jpg beside the exe.  Writes:
    _329_Sam3_Batch_Prompts_contact_sheet.png
    _329_Sam3_Batch_Prompts_summary.csv
    _329_Sam3_Batch_Prompts_result.json
    _329_Sam3_Batch_Prompts_run.log / _service.log / _screen.png
    _329_batch\<prompt>_overlay.png and <prompt>_mask.png

  Command line:
    --auto                       the built in list person|hair|water|lamp
    --auto=person|hair|water     any list, "|" or "," or ";" split }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _329_Sam3_Batch_PromptsForm;

const
  C_Boot_Error_File = '_329_Sam3_Batch_Prompts_boot_error.txt';

{ A form streaming error - a property the component does not publish, a class that
  was never registered - shows up as a modal dialog.  The process then stays alive
  with no window anyone can see, no log line, and an unattended run simply hangs.
  Writing the startup exception beside the exe turns that silence into a file name. }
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
  Application.Title := 'SAM3 329 Batch Prompts';
  try
    Application.CreateForm(T329BatchPromptsForm, Sam3BatchPromptsForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
