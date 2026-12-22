program _311_Sam3_Point_Prompt;

{ Demo 311 - SAM3 point / box prompt segmentation
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  The prompt is a position, not a word: a click is a point prompt, a drag is a
  box prompt. Reads _311_Sam3_Point_Prompt_data.jpg beside the exe and writes
  _311_Sam3_Point_Prompt_out.png / _screen.png / _run.log / _service.log there.

  Command line:
    --auto            point prompt at the photo centre
    --auto=box        box prompt at the default rectangle
    --box=x1,y1,x2,y2 scripted rectangle (implies --auto)
    --morph=<list>    denoise,morph,prune,smooth,all }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _311_Sam3_Point_PromptForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 311 Point Prompt';
  Application.CreateForm(T311PointPromptForm, Sam3PointPromptForm);
  Application.Run;
end.
