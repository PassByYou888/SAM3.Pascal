program _326_Sam3_HTML_Report;

{ Demo _326 - one segmentation, one self contained HTML report folder.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _326_Sam3_HTML_Report_Frm in '_326_Sam3_HTML_Report_Frm.pas'
    {_326_Sam3_HTML_Report_Form: T_326_Sam3_HTML_Report_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_326_Sam3_HTML_Report_Form,
    _326_Sam3_HTML_Report_Form);
  Application.Run;
end.