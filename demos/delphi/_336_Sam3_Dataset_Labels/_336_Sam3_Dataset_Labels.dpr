program _336_Sam3_Dataset_Labels;

{ Demo _336 - mask to YOLO / COCO / polygon labels, plus a round-trip self check. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _336_Sam3_Dataset_Labels_Frm in '_336_Sam3_Dataset_Labels_Frm.pas'
    {_336_Sam3_Dataset_Labels_Form: T_336_Sam3_Dataset_Labels_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_336_Sam3_Dataset_Labels_Form, _336_Sam3_Dataset_Labels_Form);
  Application.Run;
end.