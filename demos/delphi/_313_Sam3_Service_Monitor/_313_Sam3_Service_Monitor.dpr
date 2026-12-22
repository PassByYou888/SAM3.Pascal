program _313_Sam3_Service_Monitor;

{ SAM3 service monitor demo: polls the sam3_info API and paints live telemetry.
  Build: msbuild _313_Sam3_Service_Monitor.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _313_Sam3_Service_Monitor_Frm in '_313_Sam3_Service_Monitor_Frm.pas'
    {_313_Sam3_Service_Monitor_Form: T_313_Sam3_Service_Monitor_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_313_Sam3_Service_Monitor_Form,
    _313_Sam3_Service_Monitor_Form);
  Application.Run;
end.
