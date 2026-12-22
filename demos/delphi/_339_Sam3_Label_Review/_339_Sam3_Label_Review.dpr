program _339_Sam3_Label_Review;

{ Demo _339 - several instances from one point prompt, one label per object. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _339_Sam3_Label_Review_Frm in '_339_Sam3_Label_Review_Frm.pas'
    {_339_Sam3_Label_Review_Form: T_339_Sam3_Label_Review_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_339_Sam3_Label_Review_Form, _339_Sam3_Label_Review_Form);
  Application.Run;
end.