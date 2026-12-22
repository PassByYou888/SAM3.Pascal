program _317_Sam3_Rich_Presence;

{ Demo 317 - the rich prompt: presence, semantic map, top-k instances
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  The text API answers "where is it"; the rich API also answers "is it there at
  all" (Presence), "roughly where, as a soft probability field" (a 288x288
  semantic map) and "show me at most N instances" (Max_Keep).  The demo shows
  all three in one window: photo on the left, service overlay plus the semantic
  map on the right, one line of presence above them.

  Reads _317_Sam3_Rich_Presence_data.jpg beside the exe; writes
  _317_Sam3_Rich_Presence_out.png, _semantic.png, _run.log, _service.log and
  _screen.png into the same folder.

  Command line:
    --auto                                  segment "person", then exit
    --auto=dog                              another concept
    --keep=N                                top-k instances, 0 = all
    --threshold=V                            < 0 lets the service decide
    --semantic=0|1  --masks=0|1             switch the rich flags }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _317_Sam3_Rich_PresenceForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 317 Rich Presence';
  Application.CreateForm(T317RichPresenceForm, Sam3RichPresenceForm);
  Application.Run;
end.
