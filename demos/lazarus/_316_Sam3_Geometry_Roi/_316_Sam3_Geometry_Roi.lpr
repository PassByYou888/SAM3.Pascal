program _316_Sam3_Geometry_Roi;

{ Demo 316 - geometry drives the next step, not the mask
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One prompt, one mask, one polygon graph.  The graph's bounding box, padded and
  clipped to the frame, becomes a real crop of the photo; the left pane shows the
  photo with the mask tinted, the graph stroked, the ROI box and the centroid
  cross, the right pane shows the crop itself.

  Reads _316_Sam3_Geometry_Roi_data.jpg beside the exe; writes
  _316_Sam3_Geometry_Roi_roi.png, _roi.json, _run.log, _service.log and
  _screen.png there.

  Command line:
    --auto                                  segment "swimming pool", cut, exit
    --prompt=text                           segment something else
    --pad=N                                 air around the object, default 14
    --morph=denoise,morph,prune,smooth      mask clean-up switches }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _316_Sam3_Geometry_RoiForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 316 Geometry ROI';
  Application.CreateForm(T316GeometryRoiForm, Sam3GeometryRoiForm);
  Application.Run;
end.
