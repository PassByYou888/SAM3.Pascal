program _328_Sam3_Semantic_vs_Mask;

{ Demo _328 - coarse semantic map vs exact mask.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _328_Sam3_Semantic_vs_Mask_Frm in '_328_Sam3_Semantic_vs_Mask_Frm.pas'
    {_328_Sam3_Semantic_vs_Mask_Form: T_328_Sam3_Semantic_vs_Mask_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_328_Sam3_Semantic_vs_Mask_Form,
    _328_Sam3_Semantic_vs_Mask_Form);
  Application.Run;
end.
