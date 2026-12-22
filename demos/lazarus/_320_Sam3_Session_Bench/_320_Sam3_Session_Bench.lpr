program _320_Sam3_Session_Bench;

{ Demo 320 - session reuse benchmark
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  Three text prompts run one after another on the same image session.  The first
  call pays the vision encoder, the next two hand the session id back and the
  service reports cached=True.  Every call is timed end to end and the table
  shows the speed-up against call 1, so the claim "the second word is faster" is
  a number and not a feeling.  The last overlay is on screen, so the benchmark
  cannot quietly trade quality for speed.

  Reads _320_Sam3_Session_Bench_data.jpg beside the exe; writes
  _320_Sam3_Session_Bench_last.png, _result.json, _run.log, _service.log and
  _screen.png into the same folder.

  Command line:
    --auto                    person,shirt,swimming pool, then exit
    --auto=a,b,c              any three words }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _320_Sam3_Session_BenchForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 320 Session Bench';
  Application.CreateForm(T320SessionBenchForm, Sam3SessionBenchForm);
  Application.Run;
end.
