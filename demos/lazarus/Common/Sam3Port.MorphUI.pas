unit Sam3Port.MorphUI;

{ ******************************************************************************
  Sam3Port.MorphUI - the LCL half of the mask clean-up switches.

  Port of the Delphi suite Common\Z.Sam3.MorphUI.pas (FMX). The upstream unit
  could not simply be re-used: it binds FMX.StdCtrls.TCheckBox/TLabel and stores
  the change callback in FMX's TProc. Here the same wiring is bound to
  StdCtrls.TCheckBox / TLabel and to a plain `procedure`, and the form owns the
  lifetime exactly as before.

  Why the wiring lives in one unit at all (kept from the original): the four
  boxes are stages of the CV chain in Z.Sam3.Morph, not four morphology
  operators -

      Denoise  median 3x3 + light gaussian before the threshold
      Morph    open then close with a 3x3 element
      Prune    fill enclosed holes, drop islands under 96 px
      Smooth   gaussian on the raster edge + spline on the extracted contour

  Five hand written copies of that mapping would drift, and a caption that claims
  a clean-up which is not running is worse than no caption. Options is always
  derived from the boxes, Summary always from Options.
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, StdCtrls,
  Z.Sam3.Morph;

type
  { Binds the four check boxes and the caption label of one form. }
  TSam3MorphSwitch = class
  private
    FDenoise: TCheckBox;
    FMorph: TCheckBox;
    FPrune: TCheckBox;
    FSmooth: TCheckBox;
    FInfo: TLabel;
    FSync: Boolean;
    FOnChanged: TProcedure;
    function GetOptions: TSam3_Morph_Options;
    procedure ApplyItem(const Item: string);
  public
    constructor Create(ADenoise, AMorph, APrune, ASmooth: TCheckBox; AInfo: TLabel);

    { Clears the boxes without firing the change handler, then applies an
      optional "--morph=denoise,morph" spec. Legacy operator names
      (open/close/erode/dilate) still parse and land on the stage that owns
      them, so old command lines keep working. }
    procedure Reset(const Spec: string);

    { Call from the boxes' OnChange. True means the state really changed and the
      caller may recompose its preview. }
    function Sync: Boolean;

    property Options: TSam3_Morph_Options read GetOptions;
    property OnChanged: TProcedure read FOnChanged write FOnChanged;
  end;

implementation

constructor TSam3MorphSwitch.Create(ADenoise, AMorph, APrune, ASmooth: TCheckBox;
  AInfo: TLabel);
begin
  inherited Create;
  FDenoise := ADenoise;
  FMorph := AMorph;
  FPrune := APrune;
  FSmooth := ASmooth;
  FInfo := AInfo;
  FSync := False;
end;

function TSam3MorphSwitch.GetOptions: TSam3_Morph_Options;
begin
  Result := C_Sam3_Morph_Off;
  Result.Threshold := 128;

  if FDenoise.Checked then
    Result.Median_Passes := 1;

  if FMorph.Checked then
  begin
    Result.Kernel := 3;
    Result.Open_Iter := 1;
    Result.Close_Iter := 1;
  end;

  if FPrune.Checked then
  begin
    Result.Fill_Holes := True;
    { Max_Hole_Area = 0 fills every enclosed pocket; the 96 px floor keeps the
      speckle that the median pass leaves behind from becoming an island. }
    Result.Max_Hole_Area := 0;
    Result.Min_Island_Area := 96;
  end;

  { One switch drives both halves of "smooth": the gaussian rounds the raster
    edge, the spline rounds the extracted contour. Raster only demos see the
    first, geometry demos see both. }
  if FSmooth.Checked then
  begin
    Result.Gaussian_Sigma := 1.2;
    Result.Smooth_Contour := True;
  end;

  Result.Enabled := FDenoise.Checked or FMorph.Checked or FPrune.Checked or
    FSmooth.Checked;
end;

procedure TSam3MorphSwitch.ApplyItem(const Item: string);
begin
  if (Item = 'denoise') or (Item = 'median') then
    FDenoise.Checked := True
  else if (Item = 'morph') or (Item = 'open') or (Item = 'close') or
    (Item = 'openclose') then
    FMorph.Checked := True
  else if (Item = 'prune') or (Item = 'fill') or (Item = 'erode') or
    (Item = 'dilate') then
    FPrune.Checked := True
  else if (Item = 'smooth') or (Item = 'blur') then
    FSmooth.Checked := True
  else if (Item = 'all') or (Item = 'on') then
  begin
    FDenoise.Checked := True;
    FMorph.Checked := True;
    FPrune.Checked := True;
    FSmooth.Checked := True;
  end;
end;

procedure TSam3MorphSwitch.Reset(const Spec: string);
var
  s, item: string;
  p: Integer;
begin
  FSync := True;
  try
    FDenoise.Checked := False;
    FMorph.Checked := False;
    FPrune.Checked := False;
    FSmooth.Checked := False;
    if Trim(Spec) <> '' then
    begin
      s := LowerCase(Trim(Spec));
      repeat
        p := Pos(',', s);
        if p > 0 then
        begin
          item := Trim(Copy(s, 1, p - 1));
          Delete(s, 1, p);
        end
        else
        begin
          item := Trim(s);
          s := '';
        end;
        ApplyItem(item);
      until s = '';
    end;
  finally
    FSync := False;
  end;
  if FInfo <> nil then
    FInfo.Caption := 'applied: ' + Sam3_Morph_Summary(GetOptions);
end;

function TSam3MorphSwitch.Sync: Boolean;
var
  opt: TSam3_Morph_Options;
begin
  Result := False;
  if FSync then
    Exit;
  opt := GetOptions;
  if FInfo <> nil then
    FInfo.Caption := 'applied: ' + Sam3_Morph_Summary(opt);
  Result := True;
  if Assigned(FOnChanged) then
    FOnChanged();
end;

end.
