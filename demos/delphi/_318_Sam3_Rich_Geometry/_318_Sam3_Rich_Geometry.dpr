program _318_Sam3_Rich_Geometry;

{ SAM3 rich prompt demo: positive/negative points, multi box, text+box, session.

  Build: dcc64 build via the Delphi suite build script or msbuild with
  DCC_UnitSearchPath pointing at the Z sources. }

uses
  System.StartUpCopy,
  FMX.Forms,
  _318_Sam3_Rich_Geometry_Frm in '_318_Sam3_Rich_Geometry_Frm.pas'
    {_318_Sam3_Rich_Geometry_Form: T_318_Sam3_Rich_Geometry_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_318_Sam3_Rich_Geometry_Form, _318_Sam3_Rich_Geometry_Form);
  Application.Run;
end.
