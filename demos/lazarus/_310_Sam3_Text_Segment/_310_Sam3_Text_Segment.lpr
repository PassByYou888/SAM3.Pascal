program _310_Sam3_Text_Segment;

{ Demo 310 - SAM3 text prompt segmentation (Lazarus / FPC port of the Delphi
  13 / FMX demo of the same name).

  Self contained: the only file read at startup is
  _310_Sam3_Text_Segment_data.jpg next to the executable, and it work beside
  sam3_service.exe, LingoFuse64.dll, mimalloc64.dll, sam3_model.gguf,
  sam3_model.gguf.tensor_map.json and sam3_bpe.txt.gz in that same folder.
  Closing writes _310_Sam3_Text_Segment_run.log,
  _310_Sam3_Text_Segment_out.png and _310_Sam3_Text_Segment_screen.png next to
  the exe.

  Command line:
    --auto / --auto=<prompt>   segment once, save, close
    --morph=<list>             denoise,morph,prune,smooth,all
    --noboot                   skip the boot probe
    --no-shot                  skip the exit screenshot }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _310_Sam3_Text_SegmentForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 310 Text Segment';
  Application.CreateForm(T310TextSegmentForm, Sam3TextSegmentForm);
  Application.Run;
end.
