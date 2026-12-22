program _331_Sam3_Geometry_Simplify;

{ Demo 331 - polygon simplification ladder for one SAM3 mask
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt, one mask, then the same mask traced four times with a different
  reduction tolerance (0.5 / 1.0 / 2.0 / 4.0 px, noise floor 32 px2).  Each row
  reports vertices, holes, polygon area, area against the mask pixel count,
  perimeter and cost.

  The tracer has one knob that decides how many points a downstream consumer has to
  carry.  Too small and a 900x600 mask turns into thousands of vertices; too large
  and thin parts (arms, hair tips) collapse.  The ladder puts the choice side by
  side so the number is picked by looking, not by guessing.

  The port also writes one rendering per tolerance
  (_331_Sam3_Geometry_Simplify_trace_0p50.png ... _trace_4p00.png), because the FMX
  demo asked the reader to pick a row without ever showing what the row looks like.

  Reads _331_Sam3_Geometry_Simplify_data.jpg beside the exe; writes _result.json,
  _run.log, _service.log, _screen.png and the four trace pictures beside it.

  Command line:
    --auto              trace "person", screenshot, exit
    --prompt=hair       any prompt (the window also has an edit box for it) }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _331_Sam3_Geometry_SimplifyForm;

const
  C_Boot_Error_File = '_331_Sam3_Geometry_Simplify_boot_error.txt';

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
  Application.Title := 'SAM3 331 Geometry Simplify';
  try
    Application.CreateForm(T331GeometrySimplifyForm, Sam3GeometrySimplifyForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
