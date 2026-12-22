program _326_Sam3_HTML_Report;

{ Demo 326 - one segmentation, one self contained HTML report
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One prompt produces a folder a colleague can open with a double click:
  _326_report\index.html, the source photo, the service's overlay and every
  instance mask beside it.  The page is data, not prose - prompt, presence,
  threshold, per instance score / mask area / box, timings and the exact request
  flags - so the picture and the numbers in a review cannot come from two
  different runs.

  Nothing is fetched from the network and no absolute path is written, so the
  folder can be zipped and mailed.

  Reads _326_Sam3_HTML_Report_data.jpg beside the exe; writes the report folder,
  _result.json, _run.log, _service.log and _screen.png into the same folder.

  Command line:
    --auto                    report on "person", then exit
    --auto=shirt              any single prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _326_Sam3_HTML_ReportForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 326 HTML Report';
  Application.CreateForm(T326HtmlReportForm, Sam3HtmlReportForm);
  Application.Run;
end.
