program _312_Sam3_Prompt_Sweep;

{ Demo 312 - SAM3 prompt sweep (Lazarus / FPC port of the Delphi 13 / FMX demo).

  Three prompts, one photo, three labelled previews. Reads
  _312_Sam3_Prompt_Sweep_data.jpg beside the exe, writes _out.png /
  _screen.png / _run.log / _service.log there.

  Command line:
    --auto                       run the three prompts and exit
    --morph=<list>               denoise,morph,prune,smooth,all }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _312_Sam3_Prompt_SweepForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 312 Prompt Sweep';
  Application.CreateForm(T312PromptSweepForm, Sam3PromptSweepForm);
  Application.Run;
end.
