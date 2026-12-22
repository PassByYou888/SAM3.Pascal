program _331_Sam3_Geometry_Simplify;

{ Demo _331 - polygon simplification ladder for one SAM3 mask.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _331_Sam3_Geometry_Simplify_Frm in '_331_Sam3_Geometry_Simplify_Frm.pas'
    {_331_Sam3_Geometry_Simplify_Form: T_331_Sam3_Geometry_Simplify_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_331_Sam3_Geometry_Simplify_Form, _331_Sam3_Geometry_Simplify_Form);
  Application.Run;
end.