program _319_Sam3_Morph_Compare;

{ Demo 319 - mask clean-up chain, five stages side by side
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text-prompt inference.  The very same returned mask is then pushed through
  five stages of Z.Sam3.Morph and shown side by side, measured and saved, so the
  difference on screen can only come from the clean-up chain, never from a
  second model run.  A JSON table beside the exe holds the numbers, which makes
  the page double as a way to choose a chain for production.

  Reads _319_Sam3_Morph_Compare_data.jpg beside the exe; writes
  _319_Sam3_Morph_Compare_v0.png ... _v4.png, _table.json, _run.log,
  _service.log and _screen.png into the same folder.

  Command line:
    --auto               segment "person", build the five stages, save, exit
    --auto=car           same with another prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _319_Sam3_Morph_CompareForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 319 Morph Compare';
  Application.CreateForm(T319MorphCompareForm, Sam3MorphCompareForm);
  Application.Run;
end.
