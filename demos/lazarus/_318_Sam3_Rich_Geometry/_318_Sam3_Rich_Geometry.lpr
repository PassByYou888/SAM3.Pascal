program _318_Sam3_Rich_Geometry;

{ Demo 318 - rich prompt: geometry combinations and session reuse
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  Six prompt layouts the legacy text API could not send in one request: a single
  point, a positive plus a negative point, a single box, a positive plus a
  negative box, text plus a box, and three words over one cached vision feature.
  The left pane always shows the prompt that was sent (green = positive, red =
  negative), the right pane shows what came back.

  Reads _318_Sam3_Rich_Geometry_data.jpg beside the exe; writes
  _318_Sam3_Rich_Geometry_out.png, _run.log, _service.log and _screen.png into
  the same folder.

  Command line:
    --auto                       the point run, then exit
    --auto=point|neg|box|twobox|combo|session
    --hold                       keep the window after the run }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _318_Sam3_Rich_GeometryForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 318 Rich Geometry';
  Application.CreateForm(T318RichGeometryForm, Sam3RichGeometryForm);
  Application.Run;
end.
