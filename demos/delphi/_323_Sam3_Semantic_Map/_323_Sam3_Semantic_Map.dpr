program _323_Sam3_Semantic_Map;

{ Demo _323 - semantic map next to the mask.
  One rich call asks for the low resolution semantic map as well as the mask, so
  the difference between "where roughly" and "exactly which pixels" is visible
  in one picture.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _323_Sam3_Semantic_Map_Frm in '_323_Sam3_Semantic_Map_Frm.pas'
    {_323_Sam3_Semantic_Map_Form: T_323_Sam3_Semantic_Map_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_323_Sam3_Semantic_Map_Form,
    _323_Sam3_Semantic_Map_Form);
  Application.Run;
end.
