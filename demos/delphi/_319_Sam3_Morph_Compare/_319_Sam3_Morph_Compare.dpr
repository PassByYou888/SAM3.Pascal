program _319_Sam3_Morph_Compare;

{ Demo _319 - one mask, five clean-up stages, measured side by side.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _319_Sam3_Morph_Compare_Frm in '_319_Sam3_Morph_Compare_Frm.pas'
    {_319_Sam3_Morph_Compare_Form: T_319_Sam3_Morph_Compare_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_319_Sam3_Morph_Compare_Form,
    _319_Sam3_Morph_Compare_Form);
  Application.Run;
end.
