program _316_Sam3_Geometry_Roi;

{ SAM3 geometry ROI demo: the polygon graph decides the crop.
  Build: msbuild _316_Sam3_Geometry_Roi.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _316_Sam3_Geometry_Roi_Frm in '_316_Sam3_Geometry_Roi_Frm.pas'
    {_316_Sam3_Geometry_Roi_Form: T_316_Sam3_Geometry_Roi_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_316_Sam3_Geometry_Roi_Form, _316_Sam3_Geometry_Roi_Form);
  Application.Run;
end.
