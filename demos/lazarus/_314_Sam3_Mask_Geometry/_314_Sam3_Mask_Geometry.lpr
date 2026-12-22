program _314_Sam3_Mask_Geometry;

{ Demo 314 - SAM3 mask becomes Z geometry
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt, one mask, then the mask is turned into a polygon graph and
  measured: the left pane shows the photo with the tinted mask and the vector
  outline, the right pane shows the graph alone, the panel below it shows the
  measurements.  "Detail" rebuilds the graph at another simplification tolerance
  without spending another inference.

  Reads _314_Sam3_Mask_Geometry_data.jpg beside the exe; writes
  _314_Sam3_Mask_Geometry_geom.png, _geom.json, _run.log, _service.log and
  _screen.png there.

  Command line:
    --auto                                  segment "person", build, export, exit
    --morph=denoise,morph,prune,smooth      mask clean-up switches
    --rule=minarea:64,minfill:0.1,max:3     post rules for the blob verdict }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _314_Sam3_Mask_GeometryForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 314 Mask Geometry';
  Application.CreateForm(T314MaskGeometryForm, Sam3MaskGeometryForm);
  Application.Run;
end.
