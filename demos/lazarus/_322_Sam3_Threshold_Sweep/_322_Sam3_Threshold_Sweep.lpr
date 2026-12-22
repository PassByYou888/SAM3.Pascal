program _322_Sam3_Threshold_Sweep;

{ Demo 322 - confidence threshold sweep
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One point prompt, five confidence thresholds (0.10 0.15 0.20 0.25 0.30).  Every
  call is a full rich request with detection masks on, so the mask pixels counted
  in the table are the bytes the service really produced.  The table lines up
  instance count, best score, mask pixels, share of the frame and inference time;
  the middle threshold (0.20) is drawn on the left so the numbers can be checked
  against a picture.

  Reads _322_Sam3_Threshold_Sweep_data.jpg beside the exe; writes
  _322_Sam3_Threshold_Sweep_mid.png, _result.json, _run.log, _service.log and
  _screen.png into the same folder.

  Command line:
    --auto                    point 0.50,0.50, then exit
    --auto=0.45,0.60          any normalized point }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _322_Sam3_Threshold_SweepForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 322 Threshold Sweep';
  Application.CreateForm(T322ThresholdSweepForm, Sam3ThresholdSweepForm);
  Application.Run;
end.
