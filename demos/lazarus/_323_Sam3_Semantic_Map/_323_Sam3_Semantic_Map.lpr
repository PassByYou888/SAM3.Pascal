program _323_Sam3_Semantic_Map;

{ Demo 323 - semantic map next to the mask
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One rich request asks for three things at once: presence (does the concept exist
  at all), the low resolution semantic map (roughly where) and the full resolution
  detection mask (exactly which pixels).  The picture is split - mask overlay on
  top, semantic map below - so the resolution gap between the two is visible
  instead of being described.

  Reads _323_Sam3_Semantic_Map_data.jpg beside the exe; writes
  _323_Sam3_Semantic_Map_overlay.png, _semantic.png, _result.json, _run.log,
  _service.log and _screen.png into the same folder.

  Command line:
    --auto                    segment "person", then exit
    --auto=shirt              any single prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _323_Sam3_Semantic_MapForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 323 Semantic Map';
  Application.CreateForm(T323SemanticMapForm, Sam3SemanticMapForm);
  Application.Run;
end.