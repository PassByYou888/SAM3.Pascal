program _332_Sam3_Mask_Union;

{ Demo _332 - merge every instance of one prompt into one union mask.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _332_Sam3_Mask_Union_Frm in '_332_Sam3_Mask_Union_Frm.pas'
    {_332_Sam3_Mask_Union_Form: T_332_Sam3_Mask_Union_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_332_Sam3_Mask_Union_Form, _332_Sam3_Mask_Union_Form);
  Application.Run;
end.