program _313_Sam3_Service_Monitor;

{ Demo 313 - SAM3 service monitor
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  Polls sam3_info and paints a live dashboard with Z.DrawEngine: lamp
  (online / idle / busy / offline), the service fact table, and a rolling
  last_ms chart.  No inference is spent, so this demo is the cheapest proof that
  the service stays resident between demos.

  It reads nothing but the exe folder and writes _313_Sam3_Service_Monitor_run.log,
  _service.log and _screen.png beside the exe.

  Command line:
    --auto   boot, poll for ~9 s, take the screenshot and exit }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _313_Sam3_Service_MonitorForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 313 Service Monitor';
  Application.CreateForm(T313ServiceMonitorForm, Sam3ServiceMonitorForm);
  Application.Run;
end.
