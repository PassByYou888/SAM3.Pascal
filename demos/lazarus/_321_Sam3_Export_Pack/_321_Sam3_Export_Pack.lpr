program _321_Sam3_Export_Pack;

{ Demo 321 - one inference, a complete deliverable pack
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text-prompt segmentation produces every file a downstream pipeline really
  consumes: the raw mask PNG, the blended overlay PNG, the vector geometry as
  JSON, and a Chinese markdown report that ties the numbers together.  The pack
  lands in <exe dir>\_321_pack\<prompt>\ so it can be handed to somebody else
  without the demo.

  Reads _321_Sam3_Export_Pack_data.jpg beside the exe; writes
  _321_Sam3_Export_Pack_run.log, _service.log and _screen.png beside it, plus the
  pack folder.

  Command line:
    --auto                    segment "person", export, exit
    --auto=car                same with another prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _321_Sam3_Export_PackForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 321 Export Pack';
  Application.CreateForm(T321ExportPackForm, Sam3ExportPackForm);
  Application.Run;
end.
