program _310_Sam3_Text_Segment;

{ SAM3 text prompt segmentation demo.
  Build: msbuild _310_Sam3_Text_Segment.dproj /t:Build /p:Config=Release /p:Platform=Win64
  The executable lands in ..\binary, intermediates in ..\Temp\dcu. }

uses
  System.StartUpCopy,
  FMX.Forms,
  _310_Sam3_Text_Segment_Frm in '_310_Sam3_Text_Segment_Frm.pas'
    {_310_Sam3_Text_Segment_Form: T_310_Sam3_Text_Segment_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_310_Sam3_Text_Segment_Form,
    _310_Sam3_Text_Segment_Form);
  Application.Run;
end.
