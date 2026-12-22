program _329_Sam3_Batch_Prompts;

{ Demo _329 - a prompt list in, a labelled batch out.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _329_Sam3_Batch_Prompts_Frm in '_329_Sam3_Batch_Prompts_Frm.pas'
    {_329_Sam3_Batch_Prompts_Form: T_329_Sam3_Batch_Prompts_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_329_Sam3_Batch_Prompts_Form,
    _329_Sam3_Batch_Prompts_Form);
  Application.Run;
end.