program _338_Sam3_Cutout_Pack;

{ Demo _338 - several instances from one point prompt, one label per object. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _338_Sam3_Cutout_Pack_Frm in '_338_Sam3_Cutout_Pack_Frm.pas'
    {_338_Sam3_Cutout_Pack_Form: T_338_Sam3_Cutout_Pack_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_338_Sam3_Cutout_Pack_Form, _338_Sam3_Cutout_Pack_Form);
  Application.Run;
end.