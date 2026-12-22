program _332_Sam3_Mask_Union;

{ Demo 332 - merge every instance of one point prompt into a single union mask
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One point prompt at a low threshold returns several overlapping instances.  The
  demo decodes each det_<i>.mask.png, merges them into one union raster, and reports
  instance count, per instance area, union area, the largest single instance and how
  much of the union it covers, plus the union bounding box.

  Downstream code rarely wants "the best instance": dataset export, foreground
  matting and ROI maths all want "everything this word means in this frame".  The
  union is one image, but which instance dominates decides whether the rest can be
  dropped - so both numbers are printed instead of leaving the caller to guess.

  Reads _332_Sam3_Mask_Union_data.jpg beside the exe.  Writes:
    _332_Sam3_Mask_Union_union.png     white on black, ready for a downstream alpha
    _332_Sam3_Mask_Union_preview.png   the union over the dimmed photo, for eyes
    _332_Sam3_Mask_Union_instances.csv per instance row
    _332_Sam3_Mask_Union_result.json / _run.log / _service.log / _screen.png

  Command line:
    --auto                 point (0.62,0.42), threshold 0.25, screenshot, exit
    --pt=0.45,0.55         another point
    --thr=0.2              another threshold
    --prompt=hair          reporting label only - the point prompt drives inference }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  SysUtils, Classes, Interfaces, Forms,
  _332_Sam3_Mask_UnionForm;

const
  C_Boot_Error_File = '_332_Sam3_Mask_Union_boot_error.txt';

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
  Application.Title := 'SAM3 332 Mask Union';
  try
    Application.CreateForm(T332MaskUnionForm, Sam3MaskUnionForm);
    Application.Run;
  except
    on e: Exception do
      Write_Boot_Error(e.ClassName + ': ' + e.Message);
  end;
end.
