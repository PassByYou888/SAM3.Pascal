program _311_Sam3_Point_Prompt;

{ SAM3 point / box prompt demo.
  Build: msbuild _311_Sam3_Point_Prompt.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _311_Sam3_Point_Prompt_Frm in '_311_Sam3_Point_Prompt_Frm.pas'
    {_311_Sam3_Point_Prompt_Form: T_311_Sam3_Point_Prompt_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_311_Sam3_Point_Prompt_Form, _311_Sam3_Point_Prompt_Form);
  Application.Run;
end.
