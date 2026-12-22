program _315_Sam3_Geometry_Sweep;

{ Demo 315 - the same mask stream, measured three times
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  Three prompts run one after another; each mask becomes a polygon graph and a
  silhouette drawn from that graph, so the three panels can be compared by shape
  and number.  A prompt that finds nothing leaves an empty panel with the reason.

  Reads _315_Sam3_Geometry_Sweep_data.jpg beside the exe; writes
  _315_Sam3_Geometry_Sweep_slot0..2.png, _table.json, _run.log, _service.log and
  _screen.png there.

  Command line:
    --auto                                  sweep all three prompts, save, exit
    --morph=denoise,morph,prune,smooth      mask clean-up switches }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _315_Sam3_Geometry_SweepForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 315 Geometry Sweep';
  Application.CreateForm(T315GeometrySweepForm, Sam3GeometrySweepForm);
  Application.Run;
end.
