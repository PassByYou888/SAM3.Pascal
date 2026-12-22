program _312_Sam3_Prompt_Sweep;

{ SAM3 prompt sweep demo: one photo, three prompts, three previews.
  Build: msbuild _312_Sam3_Prompt_Sweep.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _312_Sam3_Prompt_Sweep_Frm in '_312_Sam3_Prompt_Sweep_Frm.pas'
    {_312_Sam3_Prompt_Sweep_Form: T_312_Sam3_Prompt_Sweep_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_312_Sam3_Prompt_Sweep_Form, _312_Sam3_Prompt_Sweep_Form);
  Application.Run;
end.
