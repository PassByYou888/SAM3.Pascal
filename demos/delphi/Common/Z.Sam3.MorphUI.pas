unit Z.Sam3.MorphUI;

{ ******************************************************************************
  Z.Sam3.MorphUI - the FMX half of the mask clean-up switches.

  Every SAM3 demo shows the same four check boxes plus one caption that states
  what is currently applied. The four boxes are stages of the CV chain that
  lives in Z.Sam3.Morph, not individual morphology operators:

      Denoise    median 3x3 + light gaussian before the threshold
      Morph      open then close with a 3x3 element
      Prune      fill enclosed holes, drop islands under 96 px
      Smooth     spline smoothing of the extracted contour (geometry demos)

  Writing that wiring five times invites drift, so the wiring lives here and the
  demo keeps only the .fmx layout and three short methods. FMX only, hence it
  sits next to Z.Sam3.FMX in the demo side Common folder and not inside the
  platform neutral library tree.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  System.SysUtils, System.Classes,
  FMX.StdCtrls,
  Z.Sam3.Morph;

type
  { Binds the four check boxes and the caption label of one form. The owner
    keeps the record; this class only translates UI state into options and
    updates the caption so the UI cannot claim a clean-up that is not running. }
  TSam3_Morph_Switch = class
  private
    FDenoise: TCheckBox;
    FMorph: TCheckBox;
    FPrune: TCheckBox;
    FSmooth: TCheckBox;
    FInfo: TLabel;
    FSync: Boolean;
    FOnChanged: TProc;
    function GetOptions: TSam3_Morph_Options;
  public
    constructor Create(Denoise_, Morph_, Prune_, Smooth_: TCheckBox;
      Info: TLabel);

    { Call from the form's FormCreate: clears the boxes without firing the
      change handler, then applies an optional "--morph=denoise,morph" spec.
      Legacy operator names (open/close/erode/dilate) still parse so old command
      lines keep working, they just map onto the stage that now owns them. }
    procedure Reset(const Spec: string);

    { Call from the check boxes OnChange handler. Returns True when the state
      really changed and the caller should recompose its preview. }
    function Sync: Boolean;

    property Options: TSam3_Morph_Options read GetOptions;
    property OnChanged: TProc read FOnChanged write FOnChanged;
  end;

implementation

constructor TSam3_Morph_Switch.Create(Denoise_, Morph_, Prune_, Smooth_: TCheckBox;
  Info: TLabel);
begin
  inherited Create;
  FDenoise := Denoise_;
  FMorph := Morph_;
  FPrune := Prune_;
  FSmooth := Smooth_;
  FInfo := Info;
  FSync := False;
end;

function TSam3_Morph_Switch.GetOptions: TSam3_Morph_Options;
begin
  Result := C_Sam3_Morph_Off;
  Result.Threshold := 128;

  if FDenoise.IsChecked then
    Result.Median_Passes := 1;

  if FMorph.IsChecked then
    begin
      Result.Kernel := 3;
      Result.Open_Iter := 1;
      Result.Close_Iter := 1;
    end;

  if FPrune.IsChecked then
    begin
      Result.Fill_Holes := True;
      Result.Max_Hole_Area := 0;   { fill every enclosed pocket }
      Result.Min_Island_Area := 96;
    end;

  { One switch drives both halves of "smooth": the gaussian rounds the raster
    edge, the spline rounds the extracted contour. Raster-only demos see the
    first, geometry demos see both. }
  if FSmooth.IsChecked then
    begin
      Result.Gaussian_Sigma := 1.2;
      Result.Smooth_Contour := True;
    end;

  Result.Enabled := FDenoise.IsChecked or FMorph.IsChecked or FPrune.IsChecked or
    FSmooth.IsChecked;
end;

procedure TSam3_Morph_Switch.Reset(const Spec: string);

  procedure Apply_Item(const Item: string);
  begin
    if (Item = 'denoise') or (Item = 'median') then
      FDenoise.IsChecked := True
    else if (Item = 'morph') or (Item = 'open') or (Item = 'close') or
      (Item = 'openclose') then
      FMorph.IsChecked := True
    else if (Item = 'prune') or (Item = 'fill') or (Item = 'erode') or
      (Item = 'dilate') then
      FPrune.IsChecked := True
    else if (Item = 'smooth') or (Item = 'blur') then
      FSmooth.IsChecked := True
    else if (Item = 'all') or (Item = 'on') then
      begin
        FDenoise.IsChecked := True;
        FMorph.IsChecked := True;
        FPrune.IsChecked := True;
        FSmooth.IsChecked := True;
      end;
  end;

var
  s, item: string;
  p: Integer;
begin
  FSync := True;
  try
    FDenoise.IsChecked := False;
    FMorph.IsChecked := False;
    FPrune.IsChecked := False;
    FSmooth.IsChecked := False;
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
          Apply_Item(item);
        until s = '';
      end;
  finally
    FSync := False;
  end;
  if FInfo <> nil then
    FInfo.Text := 'applied: ' + Sam3_Morph_Summary(GetOptions);
end;

function TSam3_Morph_Switch.Sync: Boolean;
var
  opt: TSam3_Morph_Options;
begin
  Result := False;
  if FSync then
    Exit;
  opt := GetOptions;
  if FInfo <> nil then
    FInfo.Text := 'applied: ' + Sam3_Morph_Summary(opt);
  Result := True;
  if Assigned(FOnChanged) then
    FOnChanged();
end;

end.
