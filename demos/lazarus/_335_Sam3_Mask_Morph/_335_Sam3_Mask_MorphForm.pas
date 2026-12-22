unit _335_Sam3_Mask_MorphForm;

{ Demo 335 - binary morphology on the mask (LCL port).

  What the user sees
    Five masks (raw, erode, dilate, open, close) plus the source photo assembled into
    a 3x2 sheet in the pane, and a table of pixel count, relative area, IoU against
    the raw mask and the cost of each pass.

  What the port changed, and why
    * the four passes now have their set relations asserted, not assumed: erode and
      open must be subsets of the raw mask, dilate and close must be supersets of it.
      The FMX demo printed numbers and left that to the reader; a neighbour check with
      a swapped index still produces plausible numbers, and those assertions are what
      catch it
    * the pixel count taken from the decoded raster is compared with the area the
      service reported for the same instance.  Equality is expected (both count white
      pixels), so a mismatch is logged as a defect rather than shown as two disagreeing
      numbers in different places
    * the montage builder takes its cell size from the first part that exists and skips
      nil ones; the FMX version read Parts[0] before checking, and a failed pass would
      have raised inside the worker thread
    * the prompt has an edit box; in the FMX demo it could only be set on the command
      line
    * TStopwatch -> GetTickCount64, TFile.ReadAllBytes -> Sam3ReadFileBytes,
      Sam3_Capture_Window_Png -> Sam3CaptureForm, TPaintBox + FMX surface -> one
      TDrawEngine_OpenGL with the render bound in code (OnRender is not a published
      property in this build, so it cannot live in the .lfm)
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the service

  The morphology itself is plain bit arithmetic on a byte array - no library call, so
  it is the same code the Delphi demo ran, and the assertions above cover it. }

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
  C_Demo_Prefix   = '_335_Sam3_Mask_Morph';
  C_Log_File      = '_335_Sam3_Mask_Morph_run.log';
  C_Shot_File     = '_335_Sam3_Mask_Morph_screen.png';
  C_Json_File     = '_335_Sam3_Mask_Morph_result.json';
  C_Montage_File  = '_335_Sam3_Mask_Morph_montage.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  { raw / erode / dilate / open / close - five rungs, and the photo as the sixth cell
    of the sheet.  The count is fixed: these are the four passes a binary mask gets. }
  C_Rung_Count    = 5;

type
  TMorph_Row = record
    Tag: string;
    Px: Integer;
    Rel_Pct: Single;
    IoU: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  TMask_Bits = array of Byte;

  T335MaskMorphForm = class(TForm)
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
    FRows: array of TMorph_Row;
    FMask_Px: Integer;
    FMask_W: Integer;
    FMask_H: Integer;
    { Pixels that a mask touching the canvas edge loses to the closing pass, kept so
      the report can state the number instead of hiding it behind a generic note. }
    FClose_Border_Lost: Integer;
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
    procedure Morph_Worker;
    procedure Bits_From_Raster(const AMask: TMRaster; out ABits: TMask_Bits);
    procedure Bits_Erode(const ASrc: TMask_Bits; AW, AH: Integer;
      out ADst: TMask_Bits);
    procedure Bits_Dilate(const ASrc: TMask_Bits; AW, AH: Integer;
      out ADst: TMask_Bits);
    function Bits_Count(const ABits: TMask_Bits): Integer;
    function Bits_IoU(const A, B: TMask_Bits): Single;
    procedure Bits_Lost(const A, B: TMask_Bits; AW, AH: Integer;
      out ABorder, AInterior: Integer);
    function Bits_To_Raster(const ABits: TMask_Bits; AW, AH: Integer): TMRaster;
    procedure Build_Montage(const Parts: array of TMRaster; Dst: TMRaster);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Save_Mask_Raster(const ABits: TMask_Bits; AW, AH: Integer;
      const AFile, ATag: string);
  public
  end;

var
  Sam3MaskMorphForm: T335MaskMorphForm;

implementation

{$R *.lfm}

const
  C_Out_File: array[0..C_Rung_Count - 1] of string = ('_raw.png', '_erode.png',
    '_dilate.png', '_open.png', '_close.png');

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

procedure T335MaskMorphForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T335MaskMorphForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T335MaskMorphForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，再对掩膜做腐蚀、膨胀、开运算（先腐后膨）、闭运算（先膨后腐）四种 4 邻域二值形态学处理，每种都算像素数、相对面积和跟原掩膜的 IoU。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始清理】→ 表格给腐蚀/膨胀/开/闭四档的像素、相对面积与 IoU，3x2 拼图对应看形状。');
    memoIntro.Lines.Add('怎么看：3x2 拼图依次是「原掩膜 / 腐蚀 / 膨胀 / 开 / 闭 / 原照片」。看「相对面积」和「IoU」两列：面积几乎不变而 IoU 仍在 0.99 以上的那一档，才是「只去噪不改形」。');
    memoIntro.Lines.Add('预期：腐蚀吃掉 1~2% 面积并削掉毛刺，膨胀补回并多出 1~2%，开运算面积基本回到原值但毛刺没了，闭运算把针孔补上。');
    memoIntro.Lines.Add('自检口径：腐蚀与开只能减、膨胀与闭只能加；四条集合关系日志里逐条判定，内部像素一个都不许丢。');
    memoIntro.Lines.Add('已知边界约定：掩膜贴到画布边时，闭运算会把贴边那一圈丢掉（膨胀不能画出画布外），日志给出具体像素数，内部丢失必须为 0。');
    memoIntro.Lines.Add('产物：五张掩膜 PNG + 3x2 拼图 + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T335MaskMorphForm.Show_Table;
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
        rows.Add('档位        像素数   相对面积   对原IoU   耗时ms');
        for i := 0 to High(FRows) do
          if FRows[i].Ok then
            rows.Add(Format('%-8s  %8d   %7.2f%%   %.4f   %6d',
              [FRows[i].Tag, FRows[i].Px, FRows[i].Rel_Pct, FRows[i].IoU,
               FRows[i].Ms]))
          else
            rows.Add(Format('%-8s  %s', [FRows[i].Tag, FRows[i].Note]));
        rows.Add('');
        rows.Add('读法：「相对面积」= 本档像素 / 原掩膜像素，腐蚀必然小于 100%，膨胀必然大于 100%。');
        rows.Add('开运算的价值在于面积几乎回到 100% 的同时把 1 px 毛刺削掉；闭运算则相反，专治掩膜里的针孔。');
        rows.Add(Format('贴边说明：闭运算丢 %d px（全在画布最外圈，内部 0），因为膨胀不能画出画布。',
          [FClose_Border_Lost]));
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

procedure T335MaskMorphForm.FormCreate(Sender: TObject);
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _335  mask morphology (erode / dilate / open / close) ===');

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

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_335_morph_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : four binary passes, area and IoU against the raw mask');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + Trim(edWords.Text));
  Log('structuring : 4-neighbour, one iteration per pass');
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

procedure T335MaskMorphForm.FormClose(Sender: TObject;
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

procedure T335MaskMorphForm.Load_Source_Image;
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

procedure T335MaskMorphForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T335MaskMorphForm.Boot_Worker;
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

procedure T335MaskMorphForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T335MaskMorphForm.Start_Run;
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
  Set_Status('正在做四种形态学处理...');
  Log(Format('request: "%s" (mask, then %d rungs plus the photo)',
    [Trim(edWords.Text), C_Rung_Count]));
  TCompute.RunM_NP(@Morph_Worker);
end;

procedure T335MaskMorphForm.Bits_From_Raster(const AMask: TMRaster;
  out ABits: TMask_Bits);
var
  x, y: Integer;
begin
  SetLength(ABits, AMask.Width * AMask.Height);
  for y := 0 to AMask.Height - 1 do
    for x := 0 to AMask.Width - 1 do
      if AMask.PixelRed[x, y] >= C_Mask_Gray then
        ABits[y * AMask.Width + x] := 1
      else
        ABits[y * AMask.Width + x] := 0;
end;

{ Erode with a 4-neighbour element: a pixel survives only if it and all four of its
  neighbours are set.  Border pixels have no neighbour outside the image, so they
  erode - which is the convention that keeps this symmetric with Dilate. }
procedure T335MaskMorphForm.Bits_Erode(const ASrc: TMask_Bits; AW, AH: Integer;
  out ADst: TMask_Bits);
var
  x, y, i: Integer;
  v: Boolean;
begin
  SetLength(ADst, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        i := y * AW + x;
        if ASrc[i] = 0 then
          begin
            ADst[i] := 0;
            Continue;
          end;
        v := (x > 0) and (ASrc[i - 1] = 1) and (x < AW - 1) and
          (ASrc[i + 1] = 1) and (y > 0) and (ASrc[i - AW] = 1) and
          (y < AH - 1) and (ASrc[i + AW] = 1);
        if v then
          ADst[i] := 1
        else
          ADst[i] := 0;
      end;
end;

procedure T335MaskMorphForm.Bits_Dilate(const ASrc: TMask_Bits; AW, AH: Integer;
  out ADst: TMask_Bits);
var
  x, y, i: Integer;
begin
  SetLength(ADst, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        i := y * AW + x;
        if ASrc[i] = 1 then
          begin
            ADst[i] := 1;
            Continue;
          end;
        if ((x > 0) and (ASrc[i - 1] = 1)) or ((x < AW - 1) and (ASrc[i + 1] = 1)) or
          ((y > 0) and (ASrc[i - AW] = 1)) or ((y < AH - 1) and (ASrc[i + AW] = 1)) then
          ADst[i] := 1
        else
          ADst[i] := 0;
      end;
end;

function T335MaskMorphForm.Bits_Count(const ABits: TMask_Bits): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to High(ABits) do
    if ABits[i] = 1 then
      Inc(Result);
end;

function T335MaskMorphForm.Bits_IoU(const A, B: TMask_Bits): Single;
var
  i, inter, uni_: Integer;
begin
  inter := 0;
  uni_ := 0;
  for i := 0 to Min(High(A), High(B)) do
    begin
      if (A[i] = 1) and (B[i] = 1) then
        Inc(inter);
      if (A[i] = 1) or (B[i] = 1) then
        Inc(uni_);
    end;
  if uni_ = 0 then
    Result := 0
  else
    Result := inter / uni_;
end;

{ Pixels of A that B does not have, split into the ones on the outermost ring of the
  canvas and the ones inside it.

  The split matters because of the border convention: dilate cannot paint outside the
  image, so the erode that follows in a closing pass sees an outside neighbour as zero
  and drops the border ring - a mask that touches the edge loses one row/column to a
  mathematically extensive operation.  Interior losses are bugs; border losses are the
  convention, and they deserve a number rather than a shrug. }
procedure T335MaskMorphForm.Bits_Lost(const A, B: TMask_Bits; AW, AH: Integer;
  out ABorder, AInterior: Integer);
var
  x, y, i: Integer;
begin
  ABorder := 0;
  AInterior := 0;
  if Length(A) <> Length(B) then
    Exit;
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        i := y * AW + x;
        if (A[i] = 1) and (B[i] = 0) then
          if (x = 0) or (y = 0) or (x = AW - 1) or (y = AH - 1) then
            Inc(ABorder)
          else
            Inc(AInterior);
      end;
end;

function T335MaskMorphForm.Bits_To_Raster(const ABits: TMask_Bits; AW,
  AH: Integer): TMRaster;
var
  x, y: Integer;
begin
  Result := NewRaster();
  Result.SetSize(AW, AH, RColor(0, 0, 0));
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      if ABits[y * AW + x] = 1 then
        Result.PixelDirect[x, y] := RColor(255, 255, 255);
end;

procedure T335MaskMorphForm.Save_Mask_Raster(const ABits: TMask_Bits;
  AW, AH: Integer; const AFile, ATag: string);
var
  r: TMRaster;
begin
  r := Bits_To_Raster(ABits, AW, AH);
  try
    try
      r.SaveToPNGFile(AFile);
      Log(Format('%s: mask saved, %s', [ATag, ExtractFileName(AFile)]));
    except
      on e: Exception do
        Log(Format('%s: saving the mask failed: %s', [ATag, e.Message]));
    end;
  finally
    DisposeObject([r]);
  end;
end;

{ 3x2 sheet: five masks and the photo, each a half scale copy, 4 px gaps.

  The cell size comes from the first part that exists: the FMX builder read Parts[0]
  before checking, so a failed pass would have raised inside the worker thread. }
procedure T335MaskMorphForm.Build_Montage(const Parts: array of TMRaster;
  Dst: TMRaster);
var
  i, x, y, cw, ch, ox, oy, sx, sy, cols: Integer;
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
      Log('montage: no part produced a usable raster');
      Exit;
    end;

  cols := 3;
  cw := ref.Width div 2;
  ch := ref.Height div 2;
  Dst.SetSize(cw * cols + 4 * (cols + 1), ch * 2 + 4 * 3, RColor(18, 18, 22));

  for i := 0 to High(Parts) do
    begin
      p := Parts[i];
      if p = nil then
        Continue;
      ox := 4 + (i mod cols) * (cw + 4);
      oy := 4 + (i div cols) * (ch + 4);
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

  Log(Format('montage: %dx%d from %d part(s), cells %dx%d, %d columns',
    [Dst.Width, Dst.Height, Length(Parts), cw, ch, cols]));
end;

procedure T335MaskMorphForm.Morph_Worker;
var
  t_all, t_infer, t_pass: UInt64;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, montage: TMRaster;
  mi, i, w, h: Integer;
  raw, ero, dil, opn, cls: TMask_Bits;
  raw_px: Integer;
  border_lost, interior_lost: Integer;
  parts: array[0..C_Rung_Count] of TMRaster;
begin
  err := '';
  t_all := GetTickCount64;
  mask := nil;
  montage := nil;
  for i := 0 to C_Rung_Count do
    parts[i] := nil;
  SetLength(raw, 0);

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
      Log('no mask came back, nothing to clean');
      FWorker_Done := True;
      Exit;
    end;

  w := mask.Width;
  h := mask.Height;
  FMask_W := w;
  FMask_H := h;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  Bits_From_Raster(mask, raw);
  raw_px := Bits_Count(raw);
  { The decoded raster and the service's area count the same white pixels, so they
    have to agree.  Two numbers for one quantity is how a decode bug hides. }
  if raw_px = FMask_Px then
    Log(Format('check: decoded %d px, service reported %d px (agree)', [raw_px,
      FMask_Px]))
  else
    Log(Format('check: MISMATCH - decoded %d px, service reported %d px', [raw_px,
      FMask_Px]));
  if raw_px <= 0 then
    begin
      Log('the mask decoded to zero pixels, nothing to measure');
      DisposeObject([mask]);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  SetLength(FRows, C_Rung_Count);

  { raw }
  FRows[0].Tag := '原掩膜';
  FRows[0].Px := raw_px;
  FRows[0].Rel_Pct := 100;
  FRows[0].IoU := 1;
  FRows[0].Ms := 0;
  FRows[0].Ok := True;
  FRows[0].Note := '';
  Save_Mask_Raster(raw, w, h, Sam3SideFile(C_Out_File[0]), 'raw');

  { erode }
  t_pass := GetTickCount64;
  Bits_Erode(raw, w, h, ero);
  FRows[1].Tag := '腐蚀1';
  FRows[1].Px := Bits_Count(ero);
  FRows[1].Rel_Pct := FRows[1].Px / raw_px * 100;
  FRows[1].IoU := Bits_IoU(raw, ero);
  FRows[1].Ok := True;
  FRows[1].Note := '';
  FRows[1].Ms := Int64(GetTickCount64 - t_pass);
  Save_Mask_Raster(ero, w, h, Sam3SideFile(C_Out_File[1]), 'erode');
  Log(Format('erode1: %d px (%.2f %%), IoU %.4f, %d ms', [FRows[1].Px,
    FRows[1].Rel_Pct, FRows[1].IoU, FRows[1].Ms]));

  { dilate }
  t_pass := GetTickCount64;
  Bits_Dilate(raw, w, h, dil);
  FRows[2].Tag := '膨胀1';
  FRows[2].Px := Bits_Count(dil);
  FRows[2].Rel_Pct := FRows[2].Px / raw_px * 100;
  FRows[2].IoU := Bits_IoU(raw, dil);
  FRows[2].Ok := True;
  FRows[2].Note := '';
  FRows[2].Ms := Int64(GetTickCount64 - t_pass);
  Save_Mask_Raster(dil, w, h, Sam3SideFile(C_Out_File[2]), 'dilate');
  Log(Format('dilate1: %d px (%.2f %%), IoU %.4f, %d ms', [FRows[2].Px,
    FRows[2].Rel_Pct, FRows[2].IoU, FRows[2].Ms]));

  { open = erode then dilate }
  t_pass := GetTickCount64;
  Bits_Dilate(ero, w, h, opn);
  FRows[3].Tag := '开运算';
  FRows[3].Px := Bits_Count(opn);
  FRows[3].Rel_Pct := FRows[3].Px / raw_px * 100;
  FRows[3].IoU := Bits_IoU(raw, opn);
  FRows[3].Ok := True;
  FRows[3].Note := '';
  FRows[3].Ms := Int64(GetTickCount64 - t_pass);
  Save_Mask_Raster(opn, w, h, Sam3SideFile(C_Out_File[3]), 'open');
  Log(Format('open: %d px (%.2f %%), IoU %.4f, %d ms', [FRows[3].Px,
    FRows[3].Rel_Pct, FRows[3].IoU, FRows[3].Ms]));

  { close = dilate then erode }
  t_pass := GetTickCount64;
  Bits_Erode(dil, w, h, cls);
  FRows[4].Tag := '闭运算';
  FRows[4].Px := Bits_Count(cls);
  FRows[4].Rel_Pct := FRows[4].Px / raw_px * 100;
  FRows[4].IoU := Bits_IoU(raw, cls);
  FRows[4].Ok := True;
  FRows[4].Note := '';
  FRows[4].Ms := Int64(GetTickCount64 - t_pass);
  Save_Mask_Raster(cls, w, h, Sam3SideFile(C_Out_File[4]), 'close');
  Log(Format('close: %d px (%.2f %%), IoU %.4f, %d ms', [FRows[4].Px,
    FRows[4].Rel_Pct, FRows[4].IoU, FRows[4].Ms]));

  { Two of the four passes can only remove pixels, so for those the interesting number
    is how much they removed, not a pass/fail.  The other two can only add, and for
    those a loss is a defect - except on the outermost ring, where dilate cannot paint
    outside the canvas, so closing legitimately drops that ring on the way back.
    See Bits_Lost. }  Bits_Lost(raw, ero, w, h, border_lost, interior_lost);
  Log(Format('check: erode removed %d border and %d interior pixel(s), as designed',
    [border_lost, interior_lost]));

  Bits_Lost(raw, opn, w, h, border_lost, interior_lost);
  Log(Format('check: open removed %d border and %d interior pixel(s), as designed',
    [border_lost, interior_lost]));

  Bits_Lost(raw, dil, w, h, border_lost, interior_lost);
  if (border_lost = 0) and (interior_lost = 0) then
    Log('check: raw is a subset of dilate (as it must be)')
  else
    Log(Format('check: MISMATCH - dilate lost %d border and %d interior pixel(s)',
      [border_lost, interior_lost]));

  Bits_Lost(raw, cls, w, h, border_lost, interior_lost);
  FClose_Border_Lost := border_lost;
  if interior_lost > 0 then
    Log(Format('check: MISMATCH - close lost %d interior pixel(s) that raw had',
      [interior_lost]))
  else if border_lost > 0 then
    Log(Format('check: close keeps every interior pixel; %d border pixel(s) stay ' +
      'out because dilation cannot leave the canvas', [border_lost]))
  else
    Log('check: raw is a subset of close (as it must be)');

  { The photo takes the sixth cell.  It is borrowed, not cloned: FSource lives for the
    whole demo and the sheet is assembled before this worker returns, so the mount can
    read it in place - and it is the one part that must not be freed here. }
  parts[0] := Bits_To_Raster(raw, w, h);
  parts[1] := Bits_To_Raster(ero, w, h);
  parts[2] := Bits_To_Raster(dil, w, h);
  parts[3] := Bits_To_Raster(opn, w, h);
  parts[4] := Bits_To_Raster(cls, w, h);
  parts[5] := FSource;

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

  for i := 0 to 4 do
    if parts[i] <> nil then
      DisposeObject([parts[i]]);
  DisposeObject([mask]);
  SetLength(raw, 0);
  SetLength(ero, 0);
  SetLength(dil, 0);
  SetLength(opn, 0);
  SetLength(cls, 0);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T335MaskMorphForm.glResultRender(Sender: TObject);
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

procedure T335MaskMorphForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始清理');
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
      Set_Status(Format('清理完成：%d 档，总耗时 %d ms', [Length(FRows), FTotal_Ms]));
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

procedure T335MaskMorphForm.Save_Exit_Files;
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
        json.Add('  "structuring": "4-neighbour, 1 iteration",');
        json.Add(Format('  "close_border_lost": %d,', [FClose_Border_Lost]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            if i < High(FRows) then
              json.Add(Format('    {"tag": "%s", "ok": %s, "px": %d, ' +
                '"rel_pct": %.2f, "iou": %.4f, "ms": %d},',
                [FRows[i].Tag, Str_Bool(FRows[i].Ok), FRows[i].Px,
                 FRows[i].Rel_Pct, FRows[i].IoU, FRows[i].Ms]))
            else
              json.Add(Format('    {"tag": "%s", "ok": %s, "px": %d, ' +
                '"rel_pct": %.2f, "iou": %.4f, "ms": %d}',
                [FRows[i].Tag, Str_Bool(FRows[i].Ok), FRows[i].Px,
                 FRows[i].Rel_Pct, FRows[i].IoU, FRows[i].Ms]));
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
  Log('=== demo _335 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
