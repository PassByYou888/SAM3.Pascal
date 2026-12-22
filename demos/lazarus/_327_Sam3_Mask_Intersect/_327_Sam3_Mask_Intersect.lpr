program _327_Sam3_Mask_Intersect;

{ Demo 327 - two concepts, two masks, one set diagram
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One session, two prompts ("person" and "hair" by default).  The second call
  reuses the encoded image, so only the text branch runs again.  Both masks are
  then compared pixel by pixel: intersection, union, IoU, and what share of each
  concept sits inside the other - the check a single score cannot give.

  The picture colours three regions: A only (red), B only (blue), both (amber),
  over a dimmed photo.  An overlap that should exist shows up as one clean band;
  an overlap that should not exist shows up as noise.

  Reads _327_Sam3_Mask_Intersect_data.jpg beside the exe; writes
  _regions.png, _mask_a.png, _mask_b.png, _result.json, _run.log, _service.log
  and _screen.png into the same folder.

  Command line:
    --auto                    person vs hair, then exit
    --auto=person|hair        any pair, separated by | }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _327_Sam3_Mask_IntersectForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 327 Mask Intersect';
  Application.CreateForm(T327MaskIntersectForm, Sam3MaskIntersectForm);
  Application.Run;
end.
