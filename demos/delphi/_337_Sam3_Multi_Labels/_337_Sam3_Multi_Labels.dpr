program _337_Sam3_Multi_Labels;

{ Demo _337 - several instances from one point prompt, one label per object. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _337_Sam3_Multi_Labels_Frm in '_337_Sam3_Multi_Labels_Frm.pas'
    {_337_Sam3_Multi_Labels_Form: T_337_Sam3_Multi_Labels_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_337_Sam3_Multi_Labels_Form, _337_Sam3_Multi_Labels_Form);
  Application.Run;
end.