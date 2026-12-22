program _328_Sam3_Semantic_vs_Mask;

{ Demo 328 - the coarse semantic map against the exact mask
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One rich request returns two different pictures of the same concept: the
  288x288 semantic map (one probability per cell) and the full resolution mask.
  The map is binarised at 0.50 / 0.30 / 0.20 and compared against the mask pixel
  by pixel - area, intersection, union, IoU - and the preview paints three regions
  at the 0.30 step: both, semantic only, mask only.

  A semantic map answers "where roughly"; a mask answers "which pixels".  Using
  the map as if it were a mask over-counts by a wide margin, and this demo puts a
  number on that margin instead of leaving it as a feeling.

  Reads _328_Sam3_Semantic_vs_Mask_data.jpg beside the exe; writes _compare.png,
  _semantic.png, _mask.png, _result.json, _run.log, _service.log and _screen.png
  into the same folder.

  Command line:
    --auto                    compare "person", then exit
    --auto=hair               any single prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _328_Sam3_Semantic_vs_MaskForm;

const
  C_Boot_Error_File = '_328_Sam3_Semantic_vs_Mask_boot_error.txt';

{ TEMPORARY boot probe.  A form streaming error (a bad property in the .lfm, a
  component class that is not registered) surfaces as a modal dialog: the process
  stays alive, no log line is ever written, and an unattended run just hangs with
  an invisible window.  That cost one debugging round on this demo, so from here on
  the startup exception is written beside the exe where it can be read. }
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
  Application.Title := 'SAM3 328 Semantic vs Mask';
  try
    Application.CreateForm(T328SemanticVsMaskForm, Sam3SemanticVsMaskForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
