program _324_Sam3_Geometry_SVG;

{ Demo _324 - mask to vector SVG.
  The mask is traced into a polygon graph, the graph is written as an SVG path
  (holes kept, filled with the even-odd rule) and the same graph is rasterised
  back so the screen shows what the file contains.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _324_Sam3_Geometry_SVG_Frm in '_324_Sam3_Geometry_SVG_Frm.pas'
    {_324_Sam3_Geometry_SVG_Form: T_324_Sam3_Geometry_SVG_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_324_Sam3_Geometry_SVG_Form,
    _324_Sam3_Geometry_SVG_Form);
  Application.Run;
end.
