program _321_Sam3_Export_Pack;

{ Demo _321 - one inference, four files that the next tool can actually use.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _321_Sam3_Export_Pack_Frm in '_321_Sam3_Export_Pack_Frm.pas'
    {_321_Sam3_Export_Pack_Form: T_321_Sam3_Export_Pack_Form};

{$R *.res}

procedure Mark(const S: string);
begin
  try
    TFile.AppendAllText(IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
      '_321_dpr.txt', S + sLineBreak);
  except
  end;
end;

begin
  Mark('dpr: start');
  try
    Application.Initialize;
    Application.CreateForm(T_321_Sam3_Export_Pack_Form,
      _321_Sam3_Export_Pack_Form);
    Application.Run;
  except
    on e: Exception do
      begin
        Mark('dpr: EXCEPTION ' + e.ClassName + ': ' + e.Message);
        raise;
      end;
  end;
end.
