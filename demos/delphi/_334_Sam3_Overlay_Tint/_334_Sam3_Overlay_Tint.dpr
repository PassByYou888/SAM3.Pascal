program _334_Sam3_Overlay_Tint;

{ Demo _334 - mask tinting at four opacities, and the 2x2 contact sheet. }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _334_Sam3_Overlay_Tint_Frm in '_334_Sam3_Overlay_Tint_Frm.pas'
    {_334_Sam3_Overlay_Tint_Form: T_334_Sam3_Overlay_Tint_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_334_Sam3_Overlay_Tint_Form, _334_Sam3_Overlay_Tint_Form);
  Application.Run;
end.