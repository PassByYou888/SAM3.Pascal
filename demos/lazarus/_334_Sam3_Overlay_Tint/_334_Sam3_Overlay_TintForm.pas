unit _334_Sam3_Overlay_TintForm;

{ Demo 334 - mask tinting at four opacities (LCL port).

  What the user sees
    Four tinted copies of the same photo at 25 / 50 / 75 / 100 %, a 2x2 sheet of them
    in the pane, and a table of painted pixels plus the mean and peak colour delta
    inside the mask.

  What the port changed, and why
    * the painted pixel count is the mask's own area, so it must be identical on all
      four rows.  The port checks that and logs it; in the FMX demo a drifting count
      would have been invisible in the table
    * the four mean deltas are cross checked against the arithmetic they must obey:
      at alpha a the delta is a * (delta at alpha 1).  The port prints measured vs
      predicted for the three lower levels, so a broken blend is caught by data
      instead of by eye
    * the montage builder skips a nil part and takes the cell size from the first
      part that exists; the FMX version read Parts[0] before checking anything, and a
      failed level would have raised inside the worker thread
    * the prompt has an edit box; in the FMX demo it could only be set on the command
      line
    * TStopwatch -> GetTickCount64, TFile.ReadAllBytes -> Sam3ReadFileBytes,
      Sam3_Capture_Window_Png -> Sam3CaptureForm, TPaintBox + FMX surface -> one
      TDrawEngine_OpenGL with the render bound in code (OnRender is not a published
      property in this build, so it cannot live in the .lfm)
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service

  Library calls used: Sam3_Raster_From_File / From_Bytes, PixelDirect, SetSize,
  SaveToPNGFile, TSam3_Client.Segment_Rich, TSam3_Job.Find_Detection_Mask. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_334_Sam3_Overlay_Tint';
  C_Log_File      = '_334_Sam3_Overlay_Tint_run.log';
  C_Shot_File     = '_334_Sam3_Overlay_Tint_screen.png';
  C_Json_File     = '_334_Sam3_Overlay_Tint_result.json';
  C_Montage_File  = '_334_Sam3_Overlay_Tint_montage.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  { The tint colour is the pale cyan this demo has always used; the levels are the
    product question (how much of the photo survives), so they are fixed rather than
    exposed as a parameter. }
  C_Tint_R        = 57;
  C_Tint_G        = 208;
  C_Tint_B        = 255;
  C_Levels        = 4;

type
  TTint_Row = record
    Alpha: Single;
    Paint_Px: Integer;
    Avg_Delta: Single;
    Max_Delta: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T334OverlayTintForm = class(TForm)
    pnlTop: TPanel;
    lblWords: TLabel;
    edWords: TEdit;
    btnRun: TButton;
    lblStatus: TLabel;
    memoIntro: TMemo;
    pnlLog: TPanel;
    memoLog: TMemo;
    pnlResult: TPanel;
    glResult: TDrawEngine_OpenGL;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var CloseAction: TCloseAction);
    procedure btnRunClick(Sender: TObject);
    procedure glResultRender(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TTint_Row;
    FMask_Px: Integer;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
    FTotal_Ms: Int64;
    FRan: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Image: TBytes;
    FWorker_Preview: TMRaster;
    FWorker_Done: Boolean;
    FApplied: Boolean;
    FExit_At: UInt64;
    FFinished: Boolean;
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Tint_Worker;
    procedure Tint_One(const APhoto, AMask: TMRaster; AAlpha: Single;
      const APng_File: string; out ARow: TTint_Row; out AOut: TMRaster);
    procedure Build_Montage(const Parts: array of TMRaster; Dst: TMRaster);
    procedure Check_Rows;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3OverlayTintForm: T334OverlayTintForm;

implementation

{$R *.lfm}

const
  C_Alpha: array[0..C_Levels - 1] of Single = (0.25, 0.50, 0.75, 1.00);
  C_Level_File: array[0..C_Levels - 1] of string = ('_a25.png', '_a50.png',
    '_a75.png', '_a100.png');

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ Mean absolute RGB difference, 0..255.  The number the table quotes. }
function Color_Delta(AC1, AC2: TRColor): Single;
var
  r1, g1, b1, r2, g2, b2: Integer;
begin
  r1 := (AC1 shr 16) and $FF;
  g1 := (AC1 shr 8) and $FF;
  b1 := AC1 and $FF;
  r2 := (AC2 shr 16) and $FF;
  g2 := (AC2 shr 8) and $FF;
  b2 := AC2 and $FF;
  Result := (Abs(r1 - r2) + Abs(g1 - g2) + Abs(b1 - b2)) / 3;
end;

procedure T334OverlayTintForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T334OverlayTintForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T334OverlayTintForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，把掩膜按 25% / 50% / 75% / 100% 四档透明度直接染到原照片上，四种结果各存一张 PNG，再拼成一张 2x2 对比图。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始合成】→ 四张不同透明度的叠加图 + 2x2 拼图，表格给每档染色像素与平均色差。');
    memoIntro.Lines.Add('怎么看：先看 2x2 拼图——四档里哪一档既看得清人又看得清照片；再看表里「平均色差」列，它就是透明度对画面破坏程度的量。');
    memoIntro.Lines.Add('预期：25% 几乎不破坏照片，100% 只剩纯色块；实用区间通常在 40%~60%，平均色差 50~70。');
    memoIntro.Lines.Add('自检口径：四档染的是同一张掩膜，所以「染色px」四行必须完全相等；平均色差必须与更透明度成正比（表后日志给出实测/预测比）。');
    memoIntro.Lines.Add('产物：四张 overlay PNG + montage 拼图 + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T334OverlayTintForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
begin
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms，端到端 %d ms',
          [Trim(edWords.Text), FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms]));
        rows.Add('');
        rows.Add('透明度   染色px   平均色差   峰值色差   耗时ms');
        for i := 0 to High(FRows) do
          if FRows[i].Ok then
            rows.Add(Format('%5.0f%%  %8d   %8.1f   %8.1f   %6d',
              [FRows[i].Alpha * 100, FRows[i].Paint_Px, FRows[i].Avg_Delta,
               FRows[i].Max_Delta, FRows[i].Ms]))
          else
            rows.Add(Format('%5.0f%%  %s', [FRows[i].Alpha * 100, FRows[i].Note]));
        rows.Add('');
        rows.Add('读法：色差 = 掩膜内每个像素「染色后与染色前」的 RGB 平均绝对差，按 0~255 计。');
        rows.Add('平均色差 25 上下照片基本没被破坏，60 上下开始明显染色，100 以上细节已被盖住，只适合当选中提示。');
      end;

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    for i := 0 to rows.Count - 1 do
      if rows[i] <> '' then
        Log('table: ' + rows[i]);
  finally
    rows.Free;
  end;
end;

{ The two invariants the table relies on, checked instead of assumed:
  1. all four levels paint the same pixels (one mask, four alphas);
  2. the mean delta is linear in alpha, so level i must measure
     alpha_i * delta(alpha = 1).  Rounding to integer channels leaves a sub percent
     bias, anything larger means the blend or the mask comparison is wrong. }
procedure T334OverlayTintForm.Check_Rows;
var
  i: Integer;
  pred, ratio: Single;
  same: Boolean;
begin
  same := True;
  for i := 1 to High(FRows) do
    if (not FRows[i].Ok) or (not FRows[0].Ok) then
      same := False
    else if FRows[i].Paint_Px <> FRows[0].Paint_Px then
      same := False;

  if same then
    Log(Format('check: painted px equal on all %d levels (%d px each)',
      [Length(FRows), FRows[0].Paint_Px]))
  else
    Log('check: MISMATCH - the painted pixel count is not the same on every level');

  if (not FRows[High(FRows)].Ok) or (FRows[High(FRows)].Avg_Delta <= 0) then
    Exit;
  for i := 0 to High(FRows) - 1 do
    begin
      if not FRows[i].Ok then
        Continue;
      pred := FRows[High(FRows)].Avg_Delta * C_Alpha[i];
      if pred <= 0 then
        Continue;
      ratio := FRows[i].Avg_Delta / pred;
      if (ratio > 0.99) and (ratio < 1.01) then
        Log(Format('check: level %.0f%% delta %.1f vs predicted %.1f (ratio %.4f)',
          [C_Alpha[i] * 100, FRows[i].Avg_Delta, pred, ratio]))
      else
        Log(Format('check: MISMATCH - level %.0f%% delta %.1f vs predicted %.1f ' +
          '(ratio %.4f)', [C_Alpha[i] * 100, FRows[i].Avg_Delta, pred, ratio]));
    end;
end;

procedure T334OverlayTintForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _334  mask tint over the photo ===');

  FAuto := HasCmd('auto');
  edWords.Text := CmdValue('prompt', 'person');
  if Trim(edWords.Text) = '' then
    edWords.Text := 'person';

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_334_tint_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : one mask, four opacities, colour delta per level');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + Trim(edWords.Text));
  Log(Format('levels      : %.0f / %.0f / %.0f / %.0f %%, tint rgb(%d,%d,%d)',
    [C_Alpha[0] * 100, C_Alpha[1] * 100, C_Alpha[2] * 100, C_Alpha[3] * 100,
     C_Tint_R, C_Tint_G, C_Tint_B]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图: ' + C_Demo_Prefix + '_data.jpg');
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T334OverlayTintForm.FormClose(Sender: TObject;
  var CloseAction: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('closing demo, busy=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T334OverlayTintForm.Load_Source_Image;
var
  err, img_path: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  img_path := Sam3SideFile('_data.jpg');
  FSource := Sam3_Raster_From_File(img_path, err);
  if FSource = nil then
    begin
      Log('source image failed: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T334OverlayTintForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T334OverlayTintForm.Boot_Worker;
begin
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, Sam3SideFile('_service.log'),
    60000, FDetail) then
    begin
      FBooted := True;
      Log('probe: ' + FDetail);
    end
  else
    begin
      FBoot_Error := FDetail;
      Log('probe failed: ' + FDetail);
    end;
end;

procedure T334OverlayTintForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T334OverlayTintForm.Start_Run;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在连接，请稍候...');
      Exit;
    end;
  if FSource = nil then
    begin
      Load_Source_Image;
      if FSource = nil then
        Exit;
    end;
  if Trim(edWords.Text) = '' then
    begin
      Set_Status('提示词不能为空，例如 person');
      Exit;
    end;

  FRequest_Image := Sam3ReadFileBytes(Sam3SideFile('_data.jpg'));
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing');
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  SetLength(FRows, 0);
  Set_Status('正在合成四档透明度...');
  Log(Format('request: "%s" (mask, then %d tint levels)', [Trim(edWords.Text),
    C_Levels]));
  TCompute.RunM_NP(@Tint_Worker);
end;

{ One level: paint the mask onto the photo at AAlpha, save it, measure the delta.

  The blend is done on plain integers, so a level can be reproduced with a pocket
  calculator from the photo and the tint colour - which is what makes the linearity
  check in Check_Rows meaningful. }
procedure T334OverlayTintForm.Tint_One(const APhoto, AMask: TMRaster;
  AAlpha: Single; const APng_File: string; out ARow: TTint_Row;
  out AOut: TMRaster);
var
  x, y, w, h, painted: Integer;
  cs, cm, cn: TRColor;
  r0, g0, b0, sr, sg, sb, dlt, max_d: Single;
  sum_d: Double;
  t0: UInt64;
  saved: Boolean;
begin
  ARow.Alpha := AAlpha;
  ARow.Paint_Px := 0;
  ARow.Avg_Delta := 0;
  ARow.Max_Delta := 0;
  ARow.Ms := 0;
  ARow.Ok := False;
  ARow.Note := '';
  AOut := nil;

  t0 := GetTickCount64;
  w := Min(APhoto.Width, AMask.Width);
  h := Min(APhoto.Height, AMask.Height);
  if (w <= 0) or (h <= 0) then
    begin
      ARow.Note := 'size mismatch between photo and mask';
      Exit;
    end;

  AOut := NewRaster();
  AOut.SetSize(w, h, RColor(0, 0, 0));

  painted := 0;
  sum_d := 0;
  max_d := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        cs := APhoto.PixelDirect[x, y];
        cm := AMask.PixelDirect[x, y];
        if ((cm shr 16) and $FF) >= C_Mask_Gray then
          begin
            r0 := (cs shr 16) and $FF;
            g0 := (cs shr 8) and $FF;
            b0 := cs and $FF;
            sr := r0 * (1 - AAlpha) + C_Tint_R * AAlpha;
            sg := g0 * (1 - AAlpha) + C_Tint_G * AAlpha;
            sb := b0 * (1 - AAlpha) + C_Tint_B * AAlpha;
            cn := RColor(Round(sr), Round(sg), Round(sb));
            AOut.PixelDirect[x, y] := cn;
            dlt := Color_Delta(cs, cn);
            sum_d := sum_d + dlt;
            if dlt > max_d then
              max_d := dlt;
            Inc(painted);
          end
        else
          AOut.PixelDirect[x, y] := cs;
      end;

  ARow.Paint_Px := painted;
  if painted > 0 then
    ARow.Avg_Delta := sum_d / painted;
  ARow.Max_Delta := max_d;

  saved := True;
  try
    AOut.SaveToPNGFile(APng_File);
  except
    on e: Exception do
      begin
        saved := False;
        Log(Format('alpha %.0f%%: saving the PNG failed: %s',
          [AAlpha * 100, e.Message]));
      end;
  end;
  if saved then
    Log(Format('alpha %.0f%%: saved %s', [AAlpha * 100, ExtractFileName(APng_File)]));

  ARow.Ms := Int64(GetTickCount64 - t0);
  ARow.Ok := True;

  Log(Format('alpha %.0f%%: painted %d px, mean delta %.1f, peak %.1f, %d ms',
    [AAlpha * 100, ARow.Paint_Px, ARow.Avg_Delta, ARow.Max_Delta, ARow.Ms]));
end;

{ 2x2 sheet, each cell a half scale copy, 4 px gaps on a dark background.

  The cell size comes from the first part that actually exists: the FMX builder read
  Parts[0] first and would have raised inside the worker thread if that level had
  failed, taking the whole demo down with it. }
procedure T334OverlayTintForm.Build_Montage(const Parts: array of TMRaster;
  Dst: TMRaster);
var
  i, x, y, cw, ch, ox, oy, sx, sy: Integer;
  p, ref: TMRaster;
begin
  ref := nil;
  for i := 0 to High(Parts) do
    if (Parts[i] <> nil) and (Parts[i].Width > 2) and (Parts[i].Height > 2) then
      begin
        ref := Parts[i];
        Break;
      end;
  if ref = nil then
    begin
      Log('montage: no level produced a usable raster');
      Exit;
    end;

  cw := ref.Width div 2;
  ch := ref.Height div 2;
  Dst.SetSize(cw * 2 + 12, ch * 2 + 12, RColor(18, 18, 22));

  for i := 0 to High(Parts) do
    begin
      p := Parts[i];
      if p = nil then
        Continue;
      ox := 4 + (i mod 2) * (cw + 4);
      oy := 4 + (i div 2) * (ch + 4);
      for y := 0 to ch - 1 do
        begin
          sy := y * 2;
          if sy >= p.Height then
            Break;
          for x := 0 to cw - 1 do
            begin
              sx := x * 2;
              if sx >= p.Width then
                Break;
              Dst.PixelDirect[ox + x, oy + y] := p.PixelDirect[sx, sy];
            end;
        end;
    end;

  Log(Format('montage: %dx%d from %d part(s), cells %dx%d',
    [Dst.Width, Dst.Height, Length(Parts), cw, ch]));
end;

procedure T334OverlayTintForm.Tint_Worker;
var
  t_all, t_infer: UInt64;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, over, montage: TMRaster;
  mi, i: Integer;
  row: TTint_Row;
  parts: array[0..C_Levels - 1] of TMRaster;
begin
  err := '';
  t_all := GetTickCount64;
  mask := nil;
  montage := nil;
  for i := 0 to C_Levels - 1 do
    parts[i] := nil;

  p := Sam3_Default_Rich_Prompt;
  p.Text := Trim(edWords.Text);
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if ok and job.Ok then
    begin
      Log(Format('inference: presence %.4f, %d instance(s), %d ms', [job.Presence,
        Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
    end
  else if ok then
    Log('service error: ' + job.Error_)
  else
    Log('transport failed: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      Log('no mask came back, nothing to tint');
      FWorker_Done := True;
      Exit;
    end;

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  SetLength(FRows, C_Levels);
  for i := 0 to C_Levels - 1 do
    begin
      Tint_One(FSource, mask, C_Alpha[i], Sam3SideFile(C_Level_File[i]), row, over);
      FRows[i] := row;
      parts[i] := over;
    end;

  montage := NewRaster();
  Build_Montage(parts, montage);
  try
    montage.SaveToPNGFile(Sam3SideFile('_montage.png'));
    Log('montage saved: ' + C_Montage_File);
  except
    on e: Exception do
      Log('montage could not be saved: ' + e.Message);
  end;

  if FWorker_Preview <> nil then
    DisposeObject([FWorker_Preview]);
  FWorker_Preview := montage;
  montage := nil;

  Check_Rows;

  for i := 0 to C_Levels - 1 do
    if parts[i] <> nil then
      DisposeObject([parts[i]]);
  DisposeObject([mask]);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T334OverlayTintForm.glResultRender(Sender: TObject);
var
  d: TDrawEngine;
begin
  d := glResult.Engine;
  if d = nil then
    Exit;
  d.ViewOptions := [];
  Sam3PaintRaster(d, FPreview, d.ScreenRect, FBackdrop);
  d.Flush;
end;

procedure T334OverlayTintForm.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();

  if not FAudit_Done then
    begin
      FAudit_Done := True;
      Sam3AuditLayout(Self, 'window', FLog);
      Sam3AuditResize(Self, 'window', FLog);
    end;

  FLog.DrainTo(memoLog);

  if (not FBooted) and (FBoot_Error <> '') then
    begin
      if not FAuto_Queued then
        begin
          FAuto_Queued := True;
          Set_Status('服务出错: ' + FBoot_Error);
          if FAuto then
            FExit_At := GetTickCount64 + 800;
        end;
    end
  else if FBooted and (not FBusy) and (not FApplied) and (not FAuto_Queued) then
    begin
      Set_Status('服务就绪 - 可开始合成');
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Run;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    begin
      FApplied := True;
      FBusy := False;
      if FPreview <> nil then
        FreeAndNil(FPreview);
      if FWorker_Preview <> nil then
        begin
          FPreview := FWorker_Preview;
          FWorker_Preview := nil;
        end;
      Show_Table;
      Set_Status(Format('合成完成：%d 档，总耗时 %d ms', [Length(FRows), FTotal_Ms]));
      glResult.InvalidateGL;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('auto mode: demo done, closing');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T334OverlayTintForm.Save_Exit_Files;
var
  json: TStringList;
  i: Integer;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [Trim(edWords.Text)]));
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Px]));
        json.Add(Format('  "tint_rgb": [%d, %d, %d],', [C_Tint_R, C_Tint_G, C_Tint_B]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            { FPC's IfThen does not cover the string overload this would need, so the
              separator is appended by hand - the same reason `_332` dropped it. }
            if i < High(FRows) then
              json.Add(Format('    {"alpha": %.2f, "ok": %s, "paint_px": %d, ' +
                '"avg_delta": %.2f, "max_delta": %.2f, "ms": %d},',
                [FRows[i].Alpha, Str_Bool(FRows[i].Ok), FRows[i].Paint_Px,
                 FRows[i].Avg_Delta, FRows[i].Max_Delta, FRows[i].Ms]))
            else
              json.Add(Format('    {"alpha": %.2f, "ok": %s, "paint_px": %d, ' +
                '"avg_delta": %.2f, "max_delta": %.2f, "ms": %d}',
                [FRows[i].Alpha, Str_Bool(FRows[i].Ok), FRows[i].Paint_Px,
                 FRows[i].Avg_Delta, FRows[i].Max_Delta, FRows[i].Ms]));
          end;
        json.Add('  ]');
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('the result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _334 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
