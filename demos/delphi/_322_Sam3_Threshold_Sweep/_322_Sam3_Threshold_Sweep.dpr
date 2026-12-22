program _322_Sam3_Threshold_Sweep;

{ Demo _322 - three prompts on one image session, timed, with the speed-up of
  the cached calls made explicit.
  Build: see ..\Temp\cc_demo.bat (dcc64 direct, the dproj path is legacy). }

uses
  System.SysUtils, System.IOUtils,
  System.StartUpCopy,
  FMX.Forms,
  _322_Sam3_Threshold_Sweep_Frm in '_322_Sam3_Threshold_Sweep_Frm.pas'
    {_322_Sam3_Threshold_Sweep_Form: T_322_Sam3_Threshold_Sweep_Form};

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
    Application.CreateForm(T_322_Sam3_Threshold_Sweep_Form,
      _322_Sam3_Threshold_Sweep_Form);
    Application.Run;
  except
    on e: Exception do
      begin
        Mark('dpr: EXCEPTION ' + e.ClassName + ': ' + e.Message);
        raise;
      end;
  end;
end.
