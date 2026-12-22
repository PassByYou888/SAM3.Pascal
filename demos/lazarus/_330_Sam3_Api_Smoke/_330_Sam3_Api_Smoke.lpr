program _330_Sam3_Api_Smoke;

{ Demo 330 - a deployment self check for the whole SAM3 chain
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  Six checks, in the order a deployment is normally verified:
    1. sam3_info          service alive, model name, queue state
    2. sam3_text_segment  plain text prompt
    3. sam3_segment       point prompt
    4. sam3_segment       box prompt
    5. sam3_rich          mask and det-png artifacts present
    6. geometry           mask -> polygon graph (the post processing layer)

  Each row reports PASS or FAIL with its wall clock, so a broken step is named
  instead of showing up later as "the demo does not work".  After a rebuild or a
  machine change this answers "is it the service, the protocol, the artifacts or my
  demo?" in one page.

  Reads _330_Sam3_Api_Smoke_data.jpg beside the exe; writes _result.json,
  _run.log, _service.log and _screen.png into the same folder.

  Command line:
    --auto     run all six checks, take the screenshot, exit }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _330_Sam3_Api_SmokeForm;

const
  C_Boot_Error_File = '_330_Sam3_Api_Smoke_boot_error.txt';

{ A form streaming error (a property the component does not publish, a class that
  was never registered) appears as a modal dialog: the process stays alive, no log
  line is written, and an unattended run hangs with an invisible window.  Writing
  the startup exception beside the exe turns that silence into a file name. }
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
  Application.Title := 'SAM3 330 API Smoke';
  try
    Application.CreateForm(T330ApiSmokeForm, Sam3ApiSmokeForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
