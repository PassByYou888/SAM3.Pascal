unit _338_Sam3_Cutout_PackForm;

{ Demo 338 - matte / RGBA cutout / green plate / white plate (LCL port).

  What the user sees
    One button and a status line, the 2x2 sheet in the middle (matte, white plate,
    green plate, source photo), the table above it and the log below.

  What the port changed, and why
    * the FMX demo counted "alpha outside the mask is zero" immediately after it had
      written zero into that very buffer, so the row could never fail and never saw
      the file.  The count here comes from re-opening _cutout.png from disk.
    * one inside probe and one outside probe prove very little about a 900x600
      image, so the port samples 64 deterministic points, decides each one from the
      mask, and requires the alpha written to disk to agree at every one of them.
    * the two plates are now checked where they matter - in the background, sampled
      at points the mask says are outside - instead of being assumed from the colour
      they were cleared with.
    * the two "row that always passes" entries (blobs cleaned, holes filled) are
      logged as facts instead of being dressed up as checks.
    * TStopwatch -> GetTickCount64; IfThen(string) -> branches; TPaintBox -> one
      TDrawEngine_OpenGL surface rendered from an OnRender bound in code;
      Sam3_Boot -> Sam3BootOrLaunch so one exe copied anywhere starts its service.

  Files are listed in the .lpr header; all of them live beside the exe. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StrUtils, StdCtrls, ExtCtrls, Forms, Controls,
  Graphics, LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_338_Sam3_Cutout_Pack';
  C_Log_File      = '_338_Sam3_Cutout_Pack_run.log';
  C_Shot_File     = '_338_Sam3_Cutout_Pack_screen.png';
  C_Json_File     = '_338_Sam3_Cutout_Pack_result.json';
  C_Report_File   = '_338_Sam3_Cutout_Pack_report.txt';
  C_Matte_File    = '_338_Sam3_Cutout_Pack_matte.png';
  C_Cutout_File   = '_338_Sam3_Cutout_Pack_cutout.png';
  C_Green_File    = '_338_Sam3_Cutout_Pack_on_green.png';
  C_White_File    = '_338_Sam3_Cutout_Pack_on_white.png';
  C_Sheet_File    = '_338_Sam3_Cutout_Pack_sheet.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Min_Area      = 4000;
  { A speck smaller than this is not part of the subject; a gap smaller than this is
    a hole a matte should close.  Both are reported, not hidden. }
  C_Min_Blob      = 300;
  C_Min_Hole      = 300;
  C_Green_R       = 0;
  C_Green_G       = 177;
  C_Green_B       = 64;
  { Deterministic sample points for the round trip; two odd primes so the walk
    covers the frame instead of one diagonal line. }
  C_Samples       = 64;
  C_Sample_Step_X = 7919;
  C_Sample_Step_Y = 104729;

type
  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  T338CutoutPackForm = class(TForm)
    pnlTop: TPanel;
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
    FPoint_X: Single;
    FPoint_Y: Single;
    FUse_Point: Boolean;
    FThreshold: Single;
    FText_Prompt: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FChecks: array of TCheck_Row;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
    FTotal_Ms: Int64;
    FPass_Count: Integer;
    FCand: Integer;
    FUse_Idx: Integer;
    FMask_Area: Integer;
    FRaw_Area: Integer;
    FAlpha_Inside: Integer;
    FAlpha_Outside: Integer;
    FBorder_Px: Integer;
    FBx, FBy, FBw, FBh: Integer;
    FSize_Matte: Int64;
    FSize_Cutout: Int64;
    FSize_Green: Int64;
    FSize_White: Int64;
    FProbe_In_Alpha: Integer;
    FProbe_Out_Alpha: Integer;
    FProbe_In_X: Integer;
    FProbe_In_Y: Integer;
    FProbe_Out_X: Integer;
    FProbe_Out_Y: Integer;
    FSamples_Agree: Integer;
    FSamples_Checked: Integer;
    FGreen_Bad: Integer;
    FWhite_Bad: Integer;
    FBlobs_Removed: Integer;
    FBlobs_Removed_Px: Integer;
    FFilled_Holes: Integer;
    FFilled_Px: Integer;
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
    procedure Cutout_Worker;
    procedure Clean_Small_Blobs(AMask: TMRaster; AW, AH, AMin_Px: Integer;
      out ARemoved_Count, ARemoved_Px: Integer);
    procedure Fill_Small_Holes(AMask: TMRaster; AW, AH, AMin_Px: Integer;
      out AFilled_Count, AFilled_Px: Integer);
    function Mask_Of(const AMask: TMRaster; X, Y: Integer): Boolean;
    procedure Add_Check(const AName, AValue, AExpect: string; APass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3CutoutPackForm: T338CutoutPackForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Pass_Word(V: Boolean): string;
begin
  if V then
    Result := 'PASS'
  else
    Result := 'FAIL';
end;

{ RColor is ARGB with the alpha byte last, verified by probe before this port was
  written: RColor(1,2,3,4) packs as $04 01 02 03.  Spelling all four bytes out keeps
  the intent readable and avoids the default-alpha question entirely. }
function ARGB32(A, R, G, B: Integer): Cardinal;
begin
  Result := (Cardinal(A and $FF) shl 24) or (Cardinal(R and $FF) shl 16) or
    (Cardinal(G and $FF) shl 8) or Cardinal(B and $FF);
end;

function Alpha_Of(C: Cardinal): Integer;
begin
  Result := Integer((C shr 24) and $FF);
end;

function Fmt_Settings: TFormatSettings;
begin
  Result := DefaultFormatSettings;
  Result.DecimalSeparator := '.';
end;

function File_Bytes(const Path: string): Int64;
begin
  Result := 0;
  try
    if FileExists(Path) then
      Result := Length(Sam3ReadFileBytes(Path));
  except
  end;
end;

procedure T338CutoutPackForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T338CutoutPackForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T338CutoutPackForm.Add_Check(const AName, AValue, AExpect: string;
  APass: Boolean);
var
  n: Integer;
begin
  n := Length(FChecks);
  SetLength(FChecks, n + 1);
  FChecks[n].Name := AName;
  FChecks[n].Value := AValue;
  FChecks[n].Expect := AExpect;
  FChecks[n].Pass := APass;
  if APass then
    Inc(FPass_Count);
end;

function T338CutoutPackForm.Mask_Of(const AMask: TMRaster; X, Y: Integer): Boolean;
begin
  Result := False;
  if (AMask = nil) or (X < 0) or (Y < 0) or (X >= AMask.Width) or
    (Y >= AMask.Height) then
    Exit;
  Result := Byte((AMask.PixelDirect[X, Y] shr 16) and $FF) >= C_Mask_Gray;
end;

procedure T338CutoutPackForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一句话出掩膜，把掩膜变成四份现成素材——黑白 matte、透明底 cutout（RGBA）、绿幕底、白底，可直接进抠图/合成/数据集流程。');
    memoIntro.Lines.Add('操作路径：本台不用填提示词 → 直接点【抠图打包】→ 中间是 2x2 对照拼图，四份素材（matte / cutout / 绿幕 / 白底）落到 exe 同目录。');
    memoIntro.Lines.Add('怎么看：中间是 2x2 对照（黑白 matte / 白底 / 绿幕 / 原图）。表里先看掩膜面积与占比，再看「回读 cutout.png」的 alpha 是否与掩膜一致——一致性是拿磁盘上的文件量的，不是拿内存变量自己比自己。');
    memoIntro.Lines.Add('预期：掩膜内 alpha=255、掩膜外 alpha=0；绿幕底掩膜外为 (0,177,64)，白底掩膜外为纯白；64 个抽样点全部与掩膜判断一致。');
    memoIntro.Lines.Add('产物：matte.png / cutout.png / on_green.png / on_white.png / report.txt / sheet.png + result.json + 截图 + 日志。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T338CutoutPackForm.Show_Table;
var
  i: Integer;
  rows: TStringList;
  ratio, fill: Single;
  fs: TFormatSettings;
begin
  fs := Fmt_Settings;
  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑完（服务未就绪或出错），详见下方日志。')
    else
      begin
        ratio := 0;
        if (FMask_W > 0) and (FMask_H > 0) then
          ratio := FMask_Area / (FMask_W * FMask_H) * 100;
        fill := 0;
        if FBw * FBh > 0 then
          fill := FMask_Area / (FBw * FBh);
        rows.Add(Format('文本「%s」/ 阈值 %.2f：候选 %d，选用 #%d，画面 %d x %d，推理 %d ms，端到端 %d ms',
          [FText_Prompt, FThreshold, FCand, FUse_Idx, FMask_W, FMask_H,
           FInfer_Ms, FTotal_Ms]));
        rows.Add('');
        rows.Add(Format('掩膜面积       %8d px   占全图 %.2f%%', [FMask_Area, ratio]));
        rows.Add(Format('掩膜包围盒     [%d,%d,%d,%d]   框内填充率 %.4f',
          [FBx, FBy, FBw, FBh, fill]));
        rows.Add(Format('边缘像素       %8d px（掩膜内但与外部相邻）', [FBorder_Px]));
        rows.Add(Format('去噪 / 补洞    清理 %d 个碎块 %d px，填补 %d 个孔洞 %d px',
          [FBlobs_Removed, FBlobs_Removed_Px, FFilled_Holes, FFilled_Px]));
        rows.Add(Format('透明底 alpha   %8d px   掩膜外 alpha 非零 %d px（回读统计）',
          [FAlpha_Inside, FAlpha_Outside]));
        rows.Add(Format('回读 cutout    内 (%d,%d) alpha=%d ，外 (%d,%d) alpha=%d',
          [FProbe_In_X, FProbe_In_Y, FProbe_In_Alpha, FProbe_Out_X, FProbe_Out_Y,
           FProbe_Out_Alpha]));
        rows.Add(Format('抽样一致性     %d / %d 个点 alpha 与掩膜一致',
          [FSamples_Agree, FSamples_Checked]));
        rows.Add('');
        rows.Add('文件                 尺寸          大小');
        rows.Add(Format('matte.png          %4d x %-4d  %8.1f KB',
          [FMask_W, FMask_H, FSize_Matte / 1024]));
        rows.Add(Format('cutout.png         %4d x %-4d  %8.1f KB',
          [FMask_W, FMask_H, FSize_Cutout / 1024]));
        rows.Add(Format('on_green.png       %4d x %-4d  %8.1f KB',
          [FMask_W, FMask_H, FSize_Green / 1024]));
        rows.Add(Format('on_white.png       %4d x %-4d  %8.1f KB',
          [FMask_W, FMask_H, FSize_White / 1024]));
        rows.Add('');
        rows.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
        for i := 0 to High(FChecks) do
          rows.Add(Format('  %-24s %-20s %-18s %s',
            [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
             Pass_Word(FChecks[i].Pass)]));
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

procedure T338CutoutPackForm.FormCreate(Sender: TObject);
var
  pt_txt, thr_txt: string;
  comma_pos: Integer;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _338  cutout pack ===');

  FAuto := HasCmd('auto');
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.50;
  FText_Prompt := Trim(CmdValue('text', 'person'));
  if FText_Prompt = '' then
    FText_Prompt := 'person';

  pt_txt := Trim(CmdValue('point', ''));
  if pt_txt = '' then
    pt_txt := Trim(CmdValue('pt', ''));
  comma_pos := Pos(',', pt_txt);
  FUse_Point := comma_pos > 1;
  if FUse_Point then
    begin
      FPoint_X := StrToFloatDef(Trim(Copy(pt_txt, 1, comma_pos - 1)), 0.62);
      FPoint_Y := StrToFloatDef(Trim(Copy(pt_txt, comma_pos + 1, MaxInt)), 0.42);
      { A point prompt only makes sense if it was asked for; without --text the
        report still needs a word for what drove inference. }
      if Trim(CmdValue('text', '')) = '' then
        FText_Prompt := '(point prompt)';
    end;

  thr_txt := Trim(CmdValue('threshold', ''));
  if thr_txt = '' then
    thr_txt := Trim(CmdValue('thr', ''));
  if thr_txt <> '' then
    begin
      if Pos('.', thr_txt) > 0 then
        FThreshold := StrToFloatDef(thr_txt, 0.50)
      else
        FThreshold := StrToIntDef(thr_txt, 50) / 100.0;
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FPass_Count := 0;
  FMask_W := 0;
  FMask_H := 0;
  FCand := 0;
  FUse_Idx := -1;
  FMask_Area := 0;
  FRaw_Area := 0;
  FAlpha_Inside := 0;
  FAlpha_Outside := 0;
  FBorder_Px := 0;
  FBx := 0;
  FBy := 0;
  FBw := 0;
  FBh := 0;
  FSize_Matte := 0;
  FSize_Cutout := 0;
  FSize_Green := 0;
  FSize_White := 0;
  FProbe_In_Alpha := -1;
  FProbe_Out_Alpha := -1;
  FProbe_In_X := 0;
  FProbe_In_Y := 0;
  FProbe_Out_X := 2;
  FProbe_Out_Y := 2;
  FSamples_Agree := 0;
  FSamples_Checked := 0;
  FGreen_Bad := 0;
  FWhite_Bad := 0;
  FBlobs_Removed := 0;
  FBlobs_Removed_Px := 0;
  FFilled_Holes := 0;
  FFilled_Px := 0;
  SetLength(FChecks, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28, 255));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_338_cutout_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : one mask -> matte / RGBA cutout / green plate / white plate');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log(Format('text / thr  : %s / %.2f', [FText_Prompt, FThreshold]));
  Log(Format('point       : (%.2f,%.2f)  (used only when --point is given)',
    [FPoint_X, FPoint_Y]));
  Log(Format('clean       : drop blobs < %d px, fill holes < %d px',
    [C_Min_Blob, C_Min_Hole]));
  Log('auto mode   : ' + Str_Bool(FAuto));

  if not FileExists(Sam3SideFile('_data.jpg')) then
    begin
      Log('source image missing: ' + Sam3SideFile('_data.jpg'));
      Set_Status('缺少素材图');
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T338CutoutPackForm.FormClose(Sender: TObject;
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

procedure T338CutoutPackForm.Load_Source_Image;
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

procedure T338CutoutPackForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T338CutoutPackForm.Boot_Worker;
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

procedure T338CutoutPackForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T338CutoutPackForm.Start_Run;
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
  if (FThreshold <= 0) or (FThreshold > 1) then
    begin
      Set_Status('阈值必须落在 0..1 之间');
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
  FPass_Count := 0;
  FSamples_Agree := 0;
  FSamples_Checked := 0;
  FGreen_Bad := 0;
  FWhite_Bad := 0;
  SetLength(FChecks, 0);
  Set_Status('正在抠图打包...');
  Log(Format('request: text "%s", threshold %.2f', [FText_Prompt, FThreshold]));
  TCompute.RunM_NP(@Cutout_Worker);
end;

{ Drop connected components smaller than AMin_Px.  A text prompt mask is clean at
  the subject and still carries specks in the background; a matte must not. }
procedure T338CutoutPackForm.Clean_Small_Blobs(AMask: TMRaster; AW, AH,
  AMin_Px: Integer; out ARemoved_Count, ARemoved_Px: Integer);
var
  seen: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, nx, ny, cnt, k: Integer;
begin
  ARemoved_Count := 0;
  ARemoved_Px := 0;
  if (AMask = nil) or (AW <= 0) or (AH <= 0) then
    Exit;
  SetLength(seen, AW * AH);
  SetLength(q, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      seen[y * AW + x] := Mask_Of(AMask, x, y);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        idx := y * AW + x;
        if not seen[idx] then
          Continue;
        head := 0;
        tail := 0;
        q[0] := idx;
        seen[idx] := False;
        while head <= tail do
          begin
            nx := q[head] mod AW;
            ny := q[head] div AW;
            Inc(head);
            if (nx > 0) and seen[ny * AW + nx - 1] then
              begin
                seen[ny * AW + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx - 1;
              end;
            if (nx < AW - 1) and seen[ny * AW + nx + 1] then
              begin
                seen[ny * AW + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx + 1;
              end;
            if (ny > 0) and seen[(ny - 1) * AW + nx] then
              begin
                seen[(ny - 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * AW + nx;
              end;
            if (ny < AH - 1) and seen[(ny + 1) * AW + nx] then
              begin
                seen[(ny + 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * AW + nx;
              end;
          end;
        cnt := tail + 1;
        if cnt < AMin_Px then
          begin
            Inc(ARemoved_Count);
            Inc(ARemoved_Px, cnt);
            for k := 0 to tail do
              AMask.PixelDirect[q[k] mod AW, q[k] div AW] := RColor(0, 0, 0, 0);
          end;
      end;
end;

{ Fill interior holes smaller than AMin_Px.  A hole that touches the frame is not a
  hole, it is background, so the flood fill records whether it reached an edge. }
procedure T338CutoutPackForm.Fill_Small_Holes(AMask: TMRaster; AW, AH,
  AMin_Px: Integer; out AFilled_Count, AFilled_Px: Integer);
var
  seen: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, nx, ny, cnt, k: Integer;
  touches: Boolean;
begin
  AFilled_Count := 0;
  AFilled_Px := 0;
  if (AMask = nil) or (AW <= 0) or (AH <= 0) then
    Exit;
  SetLength(seen, AW * AH);
  SetLength(q, AW * AH);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      seen[y * AW + x] := not Mask_Of(AMask, x, y);
  for y := 0 to AH - 1 do
    for x := 0 to AW - 1 do
      begin
        idx := y * AW + x;
        if not seen[idx] then
          Continue;
        head := 0;
        tail := 0;
        q[0] := idx;
        seen[idx] := False;
        touches := False;
        while head <= tail do
          begin
            nx := q[head] mod AW;
            ny := q[head] div AW;
            Inc(head);
            if (nx = 0) or (ny = 0) or (nx = AW - 1) or (ny = AH - 1) then
              touches := True;
            if (nx > 0) and seen[ny * AW + nx - 1] then
              begin
                seen[ny * AW + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx - 1;
              end;
            if (nx < AW - 1) and seen[ny * AW + nx + 1] then
              begin
                seen[ny * AW + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * AW + nx + 1;
              end;
            if (ny > 0) and seen[(ny - 1) * AW + nx] then
              begin
                seen[(ny - 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * AW + nx;
              end;
            if (ny < AH - 1) and seen[(ny + 1) * AW + nx] then
              begin
                seen[(ny + 1) * AW + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * AW + nx;
              end;
          end;
        cnt := tail + 1;
        if (not touches) and (cnt < AMin_Px) then
          begin
            Inc(AFilled_Count);
            Inc(AFilled_Px, cnt);
            for k := 0 to tail do
              AMask.PixelDirect[q[k] mod AW, q[k] div AW] := RColor(255, 255, 255, 255);
          end;
      end;
end;

{ One request, one mask, four files - then the files are re-opened and checked.

  Every acceptance number below is measured on what was written, not on the buffer
  that was written from: that is the whole point of a cut-out deliverable. }
procedure T338CutoutPackForm.Cutout_Worker;
var
  t_all, t_infer: UInt64;
  fs: TFormatSettings;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  cur, nrm, matte, cutout, green, white, sheet: TMRaster;
  back_cut, back_green, back_white: TMRaster;
  mi, i, x, y, w, h, best_area: Integer;
  pc: Cardinal;
  r, g, b: Integer;
  cw, ch, ox, oy, cell, src_x, src_y: Integer;
  rep: TStringList;
  sx, sy: Integer;
  expect_on: Boolean;
  in_alpha, out_alpha: Integer;
  agree: Integer;
  checked: Integer;
  green_bad, white_bad: Integer;
  probe_err: string;
begin
  err := '';
  fs := Fmt_Settings;
  t_all := GetTickCount64;
  matte := nil;
  cutout := nil;
  green := nil;
  white := nil;
  nrm := nil;

  p := Sam3_Default_Rich_Prompt;
  if FUse_Point then
    begin
      SetLength(p.Points_XY, 2);
      p.Points_XY[0] := FPoint_X;
      p.Points_XY[1] := FPoint_Y;
      SetLength(p.Point_Labels, 1);
      p.Point_Labels[0] := 1;
      p.Text := '';
      Log(Format('prompt: point (%.2f,%.2f)', [FPoint_X, FPoint_Y]));
    end
  else
    begin
      p.Text := FText_Prompt;
      SetLength(p.Points_XY, 0);
      SetLength(p.Point_Labels, 0);
      Log('prompt: text "' + FText_Prompt + '"');
    end;
  p.Threshold := FThreshold;
  p.Max_Keep := 12;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;

  t_infer := GetTickCount64;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait, job);
  FInfer_Ms := Int64(GetTickCount64 - t_infer);

  if not (ok and job.Ok) then
    begin
      if ok then
        Log('service error: ' + job.Error_)
      else
        Log('transport failed: ' + FClient.Last_Error);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  FCand := Length(job.Detections);
  w := job.Width;
  h := job.Height;
  if (w <= 0) or (h <= 0) then
    begin
      w := FSource.Width;
      h := FSource.Height;
    end;
  FMask_W := w;
  FMask_H := h;
  Log(Format('inference: presence %.4f, %d candidate(s), %d artifact(s), %d ms',
    [job.Presence, FCand, Length(job.Artifacts), FInfer_Ms]));

  if FCand <= 0 then
    begin
      Log('no candidate: lower the threshold (for example --threshold=0.20) or move the point');
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  { biggest candidate: a cut-out wants the subject, not the speckle }
  best_area := -1;
  FUse_Idx := 0;
  for i := 0 to FCand - 1 do
    begin
      Log(Format('candidate %d: score %.4f, mask %d px, bbox %dx%d',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));
      if job.Detections[i].Mask_Area > best_area then
        begin
          best_area := job.Detections[i].Mask_Area;
          FUse_Idx := i;
        end;
    end;
  Log(Format('using #%d (largest mask, %d px)', [FUse_Idx, best_area]));

  mi := job.Find_Detection_Mask(FUse_Idx);
  if mi < 0 then
    begin
      Log('the chosen candidate has no mask artifact');
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;
  cur := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if cur = nil then
    begin
      Log('mask decode failed: ' + err);
      FTotal_Ms := Int64(GetTickCount64 - t_all);
      FWorker_Done := True;
      Exit;
    end;

  { Masks from the service are 8 bit art; everything downstream reads the 32 bit
    black/white copy, because PixelRed on 8 bit art is not trustworthy.  Alpha is
    spelled out on both sides. }
  nrm := NewRaster();
  nrm.SetSize(w, h, RColor(0, 0, 0, 0));
  for y := 0 to Min(h, cur.Height) - 1 do
    for x := 0 to Min(w, cur.Width) - 1 do
      if Byte((cur.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        nrm.PixelDirect[x, y] := RColor(255, 255, 255, 255);
  DisposeObject([cur]);
  Log(Format('mask normalised: %dx%d', [w, h]));

  { what the service actually handed over, before this demo touches it }
  FRaw_Area := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if Mask_Of(nrm, x, y) then
        Inc(FRaw_Area);
  Log(Format('service mask: %d px (before cleaning)', [FRaw_Area]));

  Clean_Small_Blobs(nrm, w, h, C_Min_Blob, FBlobs_Removed, FBlobs_Removed_Px);
  Log(Format('clean: removed %d blob(s), %d px (threshold %d px)',
    [FBlobs_Removed, FBlobs_Removed_Px, C_Min_Blob]));
  Fill_Small_Holes(nrm, w, h, C_Min_Hole, FFilled_Holes, FFilled_Px);
  Log(Format('holes: filled %d hole(s), %d px (threshold %d px)',
    [FFilled_Holes, FFilled_Px, C_Min_Hole]));
  Log(Format('arithmetic: %d - %d + %d = %d (must equal the mask area below)',
    [FRaw_Area, FBlobs_Removed_Px, FFilled_Px,
     FRaw_Area - FBlobs_Removed_Px + FFilled_Px]));

  { ---- measure the mask itself ---- }
  FMask_Area := 0;
  FBx := w;
  FBy := h;
  FBw := 0;
  FBh := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if Mask_Of(nrm, x, y) then
        begin
          Inc(FMask_Area);
          if x < FBx then
            FBx := x;
          if y < FBy then
            FBy := y;
          if x > FBw then
            FBw := x;
          if y > FBh then
            FBh := y;
        end;
  if FMask_Area > 0 then
    begin
      FBw := FBw - FBx + 1;
      FBh := FBh - FBy + 1;
    end
  else
    begin
      FBx := 0;
      FBy := 0;
      FBw := 0;
      FBh := 0;
    end;

  FBorder_Px := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if Mask_Of(nrm, x, y) then
        if (not Mask_Of(nrm, x - 1, y)) or (not Mask_Of(nrm, x + 1, y)) or
          (not Mask_Of(nrm, x, y - 1)) or (not Mask_Of(nrm, x, y + 1)) then
          Inc(FBorder_Px);
  Log(Format('mask: %d px, bbox [%d,%d,%d,%d], border %d px',
    [FMask_Area, FBx, FBy, FBw, FBh, FBorder_Px]));

  { ---- the four deliverables ---- }
  matte := NewRaster();
  matte.SetSize(w, h, ARGB32(255, 0, 0, 0));
  cutout := NewRaster();
  cutout.SetSize(w, h, ARGB32(0, 0, 0, 0));
  green := NewRaster();
  green.SetSize(w, h, ARGB32(255, C_Green_R, C_Green_G, C_Green_B));
  white := NewRaster();
  white.SetSize(w, h, ARGB32(255, 255, 255, 255));

  FAlpha_Inside := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        if (x >= FSource.Width) or (y >= FSource.Height) then
          Continue;
        pc := FSource.PixelDirect[x, y];
        r := Byte((pc shr 16) and $FF);
        g := Byte((pc shr 8) and $FF);
        b := Byte(pc and $FF);
        if Mask_Of(nrm, x, y) then
          begin
            matte.PixelDirect[x, y] := ARGB32(255, 255, 255, 255);
            cutout.PixelDirect[x, y] := ARGB32(255, r, g, b);
            green.PixelDirect[x, y] := ARGB32(255, r, g, b);
            white.PixelDirect[x, y] := ARGB32(255, r, g, b);
            Inc(FAlpha_Inside);
          end
        else
          begin
            matte.PixelDirect[x, y] := ARGB32(255, 0, 0, 0);
            cutout.PixelDirect[x, y] := ARGB32(0, 0, 0, 0);
          end;
      end;

  { one probe inside and one outside, found deterministically, for the first two
    round trip rows }
  FProbe_In_X := FBx + FBw div 2;
  FProbe_In_Y := FBy + FBh div 2;
  i := 0;
  while (i < 400) and (not Mask_Of(nrm, FProbe_In_X, FProbe_In_Y)) do
    begin
      Inc(i);
      FProbe_In_X := FBx + (FBw div 2) + (i mod 17) - 8;
      FProbe_In_Y := FBy + (FBh div 2) + (i div 17) - 12;
    end;
  FProbe_Out_X := 2;
  FProbe_Out_Y := 2;
  i := 0;
  while (i < 200000) and Mask_Of(nrm, FProbe_Out_X, FProbe_Out_Y) do
    begin
      Inc(i);
      FProbe_Out_X := (i * 7) mod w;
      FProbe_Out_Y := (i * 13) mod h;
    end;

  try
    matte.SaveToPNGFile(Sam3SideFile('_matte.png'));
  except
    on e: Exception do
      Log('saving the matte failed: ' + e.Message);
  end;
  try
    cutout.SaveToPNGFile(Sam3SideFile('_cutout.png'));
  except
    on e: Exception do
      Log('saving the cutout failed: ' + e.Message);
  end;
  try
    green.SaveToPNGFile(Sam3SideFile('_on_green.png'));
  except
    on e: Exception do
      Log('saving the green plate failed: ' + e.Message);
  end;
  try
    white.SaveToPNGFile(Sam3SideFile('_on_white.png'));
  except
    on e: Exception do
      Log('saving the white plate failed: ' + e.Message);
  end;

  FSize_Matte := File_Bytes(Sam3SideFile('_matte.png'));
  FSize_Cutout := File_Bytes(Sam3SideFile('_cutout.png'));
  FSize_Green := File_Bytes(Sam3SideFile('_on_green.png'));
  FSize_White := File_Bytes(Sam3SideFile('_on_white.png'));
  Log(Format('written: matte %.1f KB / cutout %.1f KB / green %.1f KB / white %.1f KB',
    [FSize_Matte / 1024, FSize_Cutout / 1024, FSize_Green / 1024, FSize_White / 1024]));

  { ---- read every deliverable back and measure it ---- }
  FProbe_In_Alpha := -1;
  FProbe_Out_Alpha := -1;
  FAlpha_Outside := 0;
  FSamples_Agree := 0;
  FSamples_Checked := 0;
  FGreen_Bad := 0;
  FWhite_Bad := 0;
  probe_err := '';
  back_cut := Sam3_Raster_From_File(Sam3SideFile('_cutout.png'), probe_err);
  if back_cut = nil then
    Log('reading cutout.png back failed: ' + probe_err)
  else
    begin
      try
        if (FProbe_In_X < back_cut.Width) and (FProbe_In_Y < back_cut.Height) then
          FProbe_In_Alpha := Alpha_Of(back_cut.PixelDirect[FProbe_In_X, FProbe_In_Y]);
        if (FProbe_Out_X < back_cut.Width) and (FProbe_Out_Y < back_cut.Height) then
          FProbe_Out_Alpha := Alpha_Of(back_cut.PixelDirect[FProbe_Out_X, FProbe_Out_Y]);
        Log(Format('cutout.png read back: inside (%d,%d) alpha=%d, outside (%d,%d) alpha=%d',
          [FProbe_In_X, FProbe_In_Y, FProbe_In_Alpha, FProbe_Out_X, FProbe_Out_Y,
           FProbe_Out_Alpha]));

        { the alpha census now comes from the file, not from the buffer that was
          filled with zeros and then asked whether it holds zeros }
        in_alpha := 0;
        out_alpha := 0;
        for y := 0 to back_cut.Height - 1 do
          for x := 0 to back_cut.Width - 1 do
            if Alpha_Of(back_cut.PixelDirect[x, y]) > 0 then
              Inc(in_alpha)
            else
              Inc(out_alpha);
        FAlpha_Inside := in_alpha;
        FAlpha_Outside := 0;
        for y := 0 to back_cut.Height - 1 do
          for x := 0 to back_cut.Width - 1 do
            if (Alpha_Of(back_cut.PixelDirect[x, y]) > 0) and
              (not Mask_Of(nrm, x, y)) then
              Inc(FAlpha_Outside);
        Log(Format('alpha census from disk: %d px opaque, %d px opaque outside the mask',
          [in_alpha, FAlpha_Outside]));

        { 64 deterministic samples: does the file agree with the mask everywhere? }
        agree := 0;
        checked := 0;
        for i := 0 to C_Samples - 1 do
          begin
            sx := (i * C_Sample_Step_X + 17) mod back_cut.Width;
            sy := (i * C_Sample_Step_Y + 29) mod back_cut.Height;
            expect_on := Mask_Of(nrm, sx, sy);
            if (Alpha_Of(back_cut.PixelDirect[sx, sy]) > 0) = expect_on then
              Inc(agree);
            Inc(checked);
          end;
        FSamples_Agree := agree;
        FSamples_Checked := checked;
        Log(Format('round trip: %d / %d sampled points agree with the mask',
          [agree, checked]));
      finally
        DisposeObject([back_cut]);
      end;
    end;

  back_green := Sam3_Raster_From_File(Sam3SideFile('_on_green.png'), probe_err);
  if back_green = nil then
    Log('reading on_green.png back failed: ' + probe_err)
  else
    begin
      try
        green_bad := 0;
        for i := 0 to 7 do
          begin
            sx := (i * 97 + 3) mod back_green.Width;
            sy := (i * 61 + 5) mod back_green.Height;
            if not Mask_Of(nrm, sx, sy) then
              if (back_green.PixelRed[sx, sy] <> C_Green_R) or
                (back_green.PixelGreen[sx, sy] <> C_Green_G) or
                (back_green.PixelBlue[sx, sy] <> C_Green_B) then
                Inc(green_bad);
          end;
        FGreen_Bad := green_bad;
        Log(Format('green plate: %d of 8 sampled background points off colour (want %d,%d,%d)',
          [green_bad, C_Green_R, C_Green_G, C_Green_B]));
      finally
        DisposeObject([back_green]);
      end;
    end;

  back_white := Sam3_Raster_From_File(Sam3SideFile('_on_white.png'), probe_err);
  if back_white = nil then
    Log('reading on_white.png back failed: ' + probe_err)
  else
    begin
      try
        white_bad := 0;
        for i := 0 to 7 do
          begin
            sx := (i * 89 + 7) mod back_white.Width;
            sy := (i * 53 + 11) mod back_white.Height;
            if not Mask_Of(nrm, sx, sy) then
              if (back_white.PixelRed[sx, sy] <> 255) or
                (back_white.PixelGreen[sx, sy] <> 255) or
                (back_white.PixelBlue[sx, sy] <> 255) then
                Inc(white_bad);
          end;
        FWhite_Bad := white_bad;
        Log(Format('white plate: %d of 8 sampled background points off white', [white_bad]));
      finally
        DisposeObject([back_white]);
      end;
    end;

  { ---- checks ---- }
  SetLength(FChecks, 0);
  FPass_Count := 0;
  Add_Check('mask area', IntToStr(FMask_Area), Format('>= %d px', [C_Min_Area]),
    FMask_Area >= C_Min_Area);
  Add_Check('opaque px in cutout', IntToStr(FAlpha_Inside), '= mask area',
    FAlpha_Inside = FMask_Area);
  Add_Check('opaque px outside mask', IntToStr(FAlpha_Outside), '= 0',
    FAlpha_Outside = 0);
  Add_Check('four images same size', Format('%dx%d', [w, h]),
    Format('%dx%d', [FSource.Width, FSource.Height]),
    (w = FSource.Width) and (h = FSource.Height));
  Add_Check('round trip alpha inside', IntToStr(FProbe_In_Alpha), '= 255',
    FProbe_In_Alpha = 255);
  Add_Check('round trip alpha outside', IntToStr(FProbe_Out_Alpha), '= 0',
    FProbe_Out_Alpha = 0);
  Add_Check('64 point alpha agreement', Format('%d / %d', [FSamples_Agree,
    FSamples_Checked]), 'all agree', (FSamples_Checked > 0) and
    (FSamples_Agree = FSamples_Checked));
  Add_Check('green plate background', Format('%d of 8 off', [FGreen_Bad]),
    Format('(%d,%d,%d)', [C_Green_R, C_Green_G, C_Green_B]), FGreen_Bad = 0);
  Add_Check('white plate background', Format('%d of 8 off', [FWhite_Bad]),
    '(255,255,255)', FWhite_Bad = 0);
  Add_Check('four files written', Format('cutout %.1f KB', [FSize_Cutout / 1024],
    fs), 'all > 0', (FSize_Matte > 0) and (FSize_Cutout > 0) and (FSize_Green > 0) and
    (FSize_White > 0));
  { the cleaning steps must account for the difference between what the service sent
    and what this demo calls the mask; if they do not, something is silently
    rewriting pixels }
  Add_Check('mask arithmetic', Format('%d - %d + %d', [FRaw_Area, FBlobs_Removed_Px,
    FFilled_Px]), IntToStr(FMask_Area), (FRaw_Area - FBlobs_Removed_Px + FFilled_Px) =
    FMask_Area);
  Log(Format('self check: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- 2x2 sheet: matte / white plate / green plate / source ---- }
  cw := w div 2;
  ch := h div 2;
  sheet := NewRaster();
  sheet.SetSize(cw * 2 + 12, ch * 2 + 12, RColor(18, 18, 22, 255));
  begin
    for cell := 0 to 3 do
      begin
        ox := 4 + (cell mod 2) * (cw + 4);
        oy := 4 + (cell div 2) * (ch + 4);
        for y := 0 to ch - 1 do
          for x := 0 to cw - 1 do
            begin
              src_x := x * 2;
              src_y := y * 2;
              if (src_x >= w) or (src_y >= h) then
                Continue;
              if cell = 0 then
                sheet.PixelDirect[ox + x, oy + y] := matte.PixelDirect[src_x, src_y]
              else if cell = 1 then
                sheet.PixelDirect[ox + x, oy + y] := white.PixelDirect[src_x, src_y]
              else if cell = 2 then
                sheet.PixelDirect[ox + x, oy + y] := green.PixelDirect[src_x, src_y]
              else if (src_x < FSource.Width) and (src_y < FSource.Height) then
                sheet.PixelDirect[ox + x, oy + y] := FSource.PixelDirect[src_x, src_y]
              else
                sheet.PixelDirect[ox + x, oy + y] := ARGB32(255, 0, 0, 0);
            end;
      end;
    FWorker_Preview := sheet;
    try
      sheet.SaveToPNGFile(Sam3SideFile('_sheet.png'));
      Log(Format('sheet: %dx%d, four quarter-size cells', [sheet.Width, sheet.Height]));
    except
      on e: Exception do
        Log('saving the sheet failed: ' + e.Message);
    end;
  end;

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(C_Demo_Prefix + '  -  cutout pack report');
    rep.Add(Format('text      : %s   threshold %.2f', [FText_Prompt, FThreshold], fs));
    rep.Add(Format('image     : %s  %dx%d', [C_Demo_Prefix + '_data.jpg', w, h]));
    rep.Add(Format('candidates: %d   used: #%d', [FCand, FUse_Idx]));
    rep.Add(Format('mask      : %d px   bbox [%d,%d,%d,%d]   border %d px',
      [FMask_Area, FBx, FBy, FBw, FBh, FBorder_Px]));
    rep.Add(Format('service   : %d px raw, %d - %d + %d = %d after cleaning',
      [FRaw_Area, FRaw_Area, FBlobs_Removed_Px, FFilled_Px, FMask_Area]));
    rep.Add(Format('clean     : %d blob(s) / %d px removed, %d hole(s) / %d px filled',
      [FBlobs_Removed, FBlobs_Removed_Px, FFilled_Holes, FFilled_Px]));
    rep.Add(Format('alpha     : %d px opaque, %d px opaque outside the mask (from disk)',
      [FAlpha_Inside, FAlpha_Outside]));
    rep.Add(Format('roundtrip : inside (%d,%d) alpha=%d   outside (%d,%d) alpha=%d',
      [FProbe_In_X, FProbe_In_Y, FProbe_In_Alpha, FProbe_Out_X, FProbe_Out_Y,
       FProbe_Out_Alpha]));
    rep.Add(Format('samples   : %d / %d agree with the mask', [FSamples_Agree,
      FSamples_Checked]));
    rep.Add(Format('plates    : green %d of 8 off, white %d of 8 off',
      [FGreen_Bad, FWhite_Bad]));
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-28s %-22s %-18s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         Pass_Word(FChecks[i].Pass)]));
    rep.Add('');
    rep.Add(Format('summary   : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    if not Sam3WriteFileText(Sam3SideFile('_report.txt'), rep.Text) then
      Log('report.txt could not be written');
  finally
    rep.Free;
  end;

  DisposeObject([nrm, matte, cutout, green, white]);

  FTotal_Ms := Int64(GetTickCount64 - t_all);
  Log(Format('done: total %d ms (inference %d ms)', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T338CutoutPackForm.glResultRender(Sender: TObject);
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

procedure T338CutoutPackForm.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 可开始抠图打包');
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
      { Kept short: this label shares the top bar with the button, so at the 1150 px
        minimum width a long sentence would be clipped. }
      Set_Status(Format('完成 %d px / %d 项', [FMask_Area, FPass_Count]));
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

procedure T338CutoutPackForm.Save_Exit_Files;
var
  json: TStringList;
  fs: TFormatSettings;
  i: Integer;
begin
  fs := Fmt_Settings;
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "text": "%s",', [FText_Prompt]));
        json.Add(Format('  "threshold": %.2f,', [FThreshold], fs));
        json.Add(Format('  "size": [%d, %d],', [FMask_W, FMask_H]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "candidates": %d,', [FCand]));
        json.Add(Format('  "used_index": %d,', [FUse_Idx]));
        json.Add(Format('  "raw_mask_area": %d,', [FRaw_Area]));
        json.Add(Format('  "mask_area": %d,', [FMask_Area]));
        json.Add(Format('  "bbox": [%d, %d, %d, %d],', [FBx, FBy, FBw, FBh]));
        json.Add(Format('  "border_px": %d,', [FBorder_Px]));
        json.Add(Format('  "alpha_inside": %d,', [FAlpha_Inside]));
        json.Add(Format('  "alpha_outside": %d,', [FAlpha_Outside]));
        json.Add(Format('  "probe_in_alpha": %d,', [FProbe_In_Alpha]));
        json.Add(Format('  "probe_out_alpha": %d,', [FProbe_Out_Alpha]));
        json.Add(Format('  "samples_agree": %d,', [FSamples_Agree]));
        json.Add(Format('  "samples_checked": %d,', [FSamples_Checked]));
        json.Add(Format('  "green_off": %d,', [FGreen_Bad]));
        json.Add(Format('  "white_off": %d,', [FWhite_Bad]));
        json.Add(Format('  "blobs_removed": %d,', [FBlobs_Removed]));
        json.Add(Format('  "holes_filled": %d,', [FFilled_Holes]));
        json.Add(Format('  "files_kb": [%.1f, %.1f, %.1f, %.1f],',
          [FSize_Matte / 1024, FSize_Cutout / 1024, FSize_Green / 1024,
           FSize_White / 1024], fs));
        json.Add(Format('  "pass": "%d/%d",', [FPass_Count, Length(FChecks)]));
        json.Add('  "checks": [');
        for i := 0 to High(FChecks) do
          begin
            if i < High(FChecks) then
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", "pass": %s},',
                [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
                 Str_Bool(FChecks[i].Pass)]))
            else
              json.Add(Format('    {"name": "%s", "value": "%s", "expect": "%s", "pass": %s}',
                [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
                 Str_Bool(FChecks[i].Pass)]));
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
  Log('=== demo _338 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
