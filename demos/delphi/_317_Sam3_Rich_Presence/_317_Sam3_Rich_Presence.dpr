program _317_Sam3_Rich_Presence;

{ SAM3 rich prompt demo: presence / semantic map / multi instance.

  Build: msbuild _317_Sam3_Rich_Presence.dproj /t:Build /p:Config=Release /p:Platform=Win64 }

uses
  System.StartUpCopy,
  FMX.Forms,
  _317_Sam3_Rich_Presence_Frm in '_317_Sam3_Rich_Presence_Frm.pas'
    {_317_Sam3_Rich_Presence_Form: T_317_Sam3_Rich_Presence_Form};

{$R *.res}

begin
  Application.Initialize;
  Application.CreateForm(T_317_Sam3_Rich_Presence_Form, _317_Sam3_Rich_Presence_Form);
  Application.Run;
end.
