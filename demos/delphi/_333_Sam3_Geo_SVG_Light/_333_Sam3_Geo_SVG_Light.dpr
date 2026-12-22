program _333_Sam3_Geo_SVG_Light;

{ Demo _333 - light SVG export and the accuracy it costs.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _333_Sam3_Geo_SVG_Light_Frm in '_333_Sam3_Geo_SVG_Light_Frm.pas'
    {_333_Sam3_Geo_SVG_Light_Form: T_333_Sam3_Geo_SVG_Light_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_333_Sam3_Geo_SVG_Light_Form, _333_Sam3_Geo_SVG_Light_Form);
  Application.Run;
end.