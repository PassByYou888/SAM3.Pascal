program _315_Sam3_Geometry_Sweep;

{ SAM3 geometry sweep demo: three prompts, three polygon graphs, one table.
  Build: msbuild _315_Sam3_Geometry_Sweep.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _315_Sam3_Geometry_Sweep_Frm in '_315_Sam3_Geometry_Sweep_Frm.pas'
    {_315_Sam3_Geometry_Sweep_Form: T_315_Sam3_Geometry_Sweep_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_315_Sam3_Geometry_Sweep_Form, _315_Sam3_Geometry_Sweep_Form);
  Application.Run;
end.
