program _314_Sam3_Mask_Geometry;

{ SAM3 mask -> Z geometry demo.
  Build: msbuild _314_Sam3_Mask_Geometry.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _314_Sam3_Mask_Geometry_Frm in '_314_Sam3_Mask_Geometry_Frm.pas'
    {_314_Sam3_Mask_Geometry_Form: T_314_Sam3_Mask_Geometry_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_314_Sam3_Mask_Geometry_Form, _314_Sam3_Mask_Geometry_Form);
  Application.Run;
end.
