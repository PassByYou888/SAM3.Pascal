program _325_Sam3_Instance_Crops;

{ Demo _325 - one crop per instance: photo / mask / alpha cutout files plus a manifest.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _325_Sam3_Instance_Crops_Frm in '_325_Sam3_Instance_Crops_Frm.pas'
    {_325_Sam3_Instance_Crops_Form: T_325_Sam3_Instance_Crops_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_325_Sam3_Instance_Crops_Form,
    _325_Sam3_Instance_Crops_Form);
  Application.Run;
end.