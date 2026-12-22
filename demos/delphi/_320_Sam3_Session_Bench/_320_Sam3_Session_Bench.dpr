program _320_Sam3_Session_Bench;

{ Demo _320 - three prompts on one image session, timed, with the speed-up of
  the cached calls made explicit.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _320_Sam3_Session_Bench_Frm in '_320_Sam3_Session_Bench_Frm.pas'
    {_320_Sam3_Session_Bench_Form: T_320_Sam3_Session_Bench_Form};

{$R *.res}

procedure Mark(const S: string);
begin
  try
    TFile.AppendAllText(IncludeTrailingPathDelimiter(ExtractFilePath(ParamStr(0))) +
      '_320_dpr.txt', S + sLineBreak);
  except
  end;
end;

begin
  Mark('dpr: start');
  try
    Application.Initialize;
    Application.CreateForm(T_320_Sam3_Session_Bench_Form,
      _320_Sam3_Session_Bench_Form);
    Application.Run;
  except
    on e: Exception do
      begin
        Mark('dpr: EXCEPTION ' + e.ClassName + ': ' + e.Message);
        raise;
      end;
  end;
end.
