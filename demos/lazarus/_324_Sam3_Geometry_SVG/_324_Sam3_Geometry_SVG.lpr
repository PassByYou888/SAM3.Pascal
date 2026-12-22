program _324_Sam3_Geometry_SVG;

{ Demo 324 - mask to vector SVG
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt yields a detection mask; the mask is traced into a polygon
  graph; the graph is written as an SVG file.  What the window shows is the
  polygon graph rasterised again by this program - not the photo - so a correct
  picture proves the vector really carries the shape on its own.

  Holes are appended to the very same path and painted with fill-rule evenodd,
  which keeps a ring shaped mask a ring instead of a filled disc.

  Reads _324_Sam3_Geometry_SVG_data.jpg beside the exe; writes
  _324_Sam3_Geometry_SVG_outline.svg, _render.png, _result.json, _run.log,
  _service.log and _screen.png into the same folder.

  Command line:
    --auto                    trace "person", then exit
    --auto=shirt              any single prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _324_Sam3_Geometry_SVGForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 324 Geometry SVG';
  Application.CreateForm(T324GeometrySvgForm, Sam3GeometrySvgForm);
  Application.Run;
end.
