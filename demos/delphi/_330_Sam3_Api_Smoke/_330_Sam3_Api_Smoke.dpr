program _330_Sam3_Api_Smoke;

{ Demo _330 - deployment self check for the SAM3 chain.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _330_Sam3_Api_Smoke_Frm in '_330_Sam3_Api_Smoke_Frm.pas'
    {_330_Sam3_Api_Smoke_Form: T_330_Sam3_Api_Smoke_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_330_Sam3_Api_Smoke_Form, _330_Sam3_Api_Smoke_Form);
  Application.Run;
end.