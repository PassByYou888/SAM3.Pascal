program _327_Sam3_Mask_Intersect;

{ Demo _327 - two concepts in one session, compared pixel by pixel.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _327_Sam3_Mask_Intersect_Frm in '_327_Sam3_Mask_Intersect_Frm.pas'
    {_327_Sam3_Mask_Intersect_Form: T_327_Sam3_Mask_Intersect_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_327_Sam3_Mask_Intersect_Form,
    _327_Sam3_Mask_Intersect_Form);
  Application.Run;
end.