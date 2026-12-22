program _335_Sam3_Mask_Morph;

{ Demo _335 - erode / dilate / open / close on a raw SAM mask. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _335_Sam3_Mask_Morph_Frm in '_335_Sam3_Mask_Morph_Frm.pas'
    {_335_Sam3_Mask_Morph_Form: T_335_Sam3_Mask_Morph_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_335_Sam3_Mask_Morph_Form, _335_Sam3_Mask_Morph_Form);
  Application.Run;
end.