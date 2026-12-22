program _325_Sam3_Instance_Crops;

{ Demo 325 - one shot, one folder of crops
  (Lazarus / FPC port of the Delphi 13 / FMX demo of the same name).

  One text prompt with max_keep = 5 returns up to five instances.  Every instance
  is cut out of the photo three ways - a padded photo crop, its own mask crop and
  an alpha cutout - and written into _325_crops\<prompt>\ beside the exe, with a
  manifest.csv that maps each file back to its score, mask area and box.

  Reads _325_Sam3_Instance_Crops_data.jpg beside the exe; writes the crop folder,
  _325_Sam3_Instance_Crops_manifest.csv, _result.json, _run.log, _service.log and
  _screen.png into the same folder.

  Command line:
    --auto                    crop "person", then exit
    --auto=shirt              any single prompt }

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  {$ENDIF}
  Interfaces, Forms,
  _325_Sam3_Instance_CropsForm;

begin
  RequireDerivedFormResource := True;
  Application.Scaled := True;
  Application.Initialize;
  Application.Title := 'SAM3 325 Instance Crops';
  Application.CreateForm(T325InstanceCropsForm, Sam3InstanceCropsForm);
  Application.Run;
end.
