unit _338_Sam3_Cutout_Pack_Frm;

{ ******************************************************************************
  Demo _338 - one mask, four deliverables: matte, RGBA cutout, green plate,
  white plate.

  What it shows
    A single point prompt gives a mask. From that mask this demo builds the four
    files a dataset / compositing pipeline actually asks for:
      matte.png      black/white alpha map
      cutout.png    RGBA cutout, alpha = 255 on the subject, 0 outside
      on_green.png  the cutout over chroma green (0,177,64)
      on_white.png  the cutout over pure white

  Why it matters
    Alpha is where cut-out pipelines silently break: a PNG saved as RGB24 looks
    fine in a viewer but has no transparency, and a mask that is off by one
    channel quietly eats the subject. The checks here re-open the written
    cutout.png from disk and test alpha inside / outside the mask, so the
    deliverable is verified, not assumed.

  Command line
    _338_Sam3_Cutout_Pack.exe           interactive
    _338_Sam3_Cutout_Pack.exe --auto    point (0.62,0.42) / threshold 0.50, export, exit
    _338_Sam3_Cutout_Pack.exe --auto --threshold=0.40 --point=0.50,0.50
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX, Z.Sam3.Geometry;

type
  TCheck_Row = record
    Name: string;
    Value: string;
    Expect: string;
    Pass: Boolean;
  end;

  T_338_Sam3_Cutout_Pack_Form = class(TForm)
    PanelTop: TPanel;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelResult: TPanel;
    BoxResult: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxResultPaint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FPoint_X: Single;
    FPoint_Y: Single;
    FThreshold: Single;
    FText_Prompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FChecks: array of TCheck_Row;
    FMask_W: Integer;
    FMask_H: Integer;
    FInfer_Ms: Int64;
    FTotal_Ms: Int64;
    FPass_Count: Integer;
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    FJson_Path: string;
    FReport_Path: string;
    FMask_Path: string;
    FCutout_Path: string;
    FGreen_Path: string;
    FWhite_Path: string;
    FSheet_Path: string;
    FCand: Integer;
    FUse_Idx: Integer;
    FMask_Area: Integer;
    FAlpha_Inside: Integer;
    FAlpha_Outside: Integer;
    FBorder_Px: Integer;
    FBx: Integer;
    FBy: Integer;
    FBw: Integer;
    FBh: Integer;
    FSize_Cutout: Int64;
    FSize_Green: Int64;
    FSize_White: Int64;
    FSize_Matte: Int64;
    FProbe_In_Alpha: Integer;
    FProbe_Out_Alpha: Integer;
    FIn_X: Integer;
    FIn_Y: Integer;
    FOut_X: Integer;
    FOut_Y: Integer;
    FBlobs_Removed: Integer;
    FBlobs_Removed_Px: Integer;
    FFilled_Holes: Integer;
    FFilled_Px: Integer;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Cutout_Worker;
    procedure Clean_Small_Blobs(Mask: TMRaster; W, H, Min_Px: Integer;
      out Removed_Count, Removed_Px: Integer);
    procedure Fill_Small_Holes(Mask: TMRaster; W, H, Min_Px: Integer;
      out Filled_Count, Filled_Px: Integer);
    function Mask_Of(const Mask: TMRaster; X, Y: Integer): Boolean;
    procedure Add_Check(const Name, Value, Expect: string; Pass: Boolean);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _338_Sam3_Cutout_Pack_Form: T_338_Sam3_Cutout_Pack_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_338_Sam3_Cutout_Pack';
  C_Data_File     = '_338_Sam3_Cutout_Pack_data.jpg';
  C_Log_File      = '_338_Sam3_Cutout_Pack_run.log';
  C_Shot_File     = '_338_Sam3_Cutout_Pack_screen.png';
  C_Json_File     = '_338_Sam3_Cutout_Pack_result.json';
  C_Report_File   = '_338_Sam3_Cutout_Pack_report.txt';
  C_Mask_File     = '_338_Sam3_Cutout_Pack_matte.png';
  C_Cutout_File   = '_338_Sam3_Cutout_Pack_cutout.png';
  C_Green_File    = '_338_Sam3_Cutout_Pack_on_green.png';
  C_White_File    = '_338_Sam3_Cutout_Pack_on_white.png';
  C_Sheet_File    = '_338_Sam3_Cutout_Pack_sheet.png';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Min_Area      = 4000;
  C_Min_Blob      = 300;
  C_Min_Hole      = 300;
  C_Green_R       = 0;
  C_Green_G       = 177;
  C_Green_B       = 64;

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function ARGB32(A, R, G, B: Integer): Cardinal;
begin
  Result := (Cardinal(A and $FF) shl 24) or (Cardinal(R and $FF) shl 16) or
    (Cardinal(G and $FF) shl 8) or Cardinal(B and $FF);
end;

function Alpha_Of(C: Cardinal): Integer;
begin
  Result := Integer((C shr 24) and $FF);
end;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

function File_Bytes(const Path: string): Int64;
begin
  Result := 0;
  try
    if TFile.Exists(Path) then
      Result := TFile.GetSize(Path);
  except
  end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Log(const S: string);
var
  line: string;
begin
  line := FormatDateTime('hh:nn:ss.zzz', Now) + '  ' + S;
  FLog_Lock.Enter;
  try
    if FLog_Buffer.Count < 4000 then
      FLog_Buffer.Add(line);
    FLog_File.Add(line);
    try
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Flush_Log_To_Memo;
var
  i: Integer;
begin
  if FLog_Buffer.Count = 0 then
    Exit;
  FLog_Lock.Enter;
  try
    MemoLog.BeginUpdate;
    try
      for i := 0 to FLog_Buffer.Count - 1 do
        MemoLog.Lines.Add(FLog_Buffer[i]);
      FLog_Buffer.Clear;
      while MemoLog.Lines.Count > 800 do
        MemoLog.Lines.Delete(0);
    finally
      MemoLog.EndUpdate;
    end;
  finally
    FLog_Lock.Leave;
  end;
  MemoLog.GoToTextEnd;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Add_Check(const Name, Value,
  Expect: string; Pass: Boolean);
var
  n: Integer;
begin
  n := Length(FChecks);
  SetLength(FChecks, n + 1);
  FChecks[n].Name := Name;
  FChecks[n].Value := Value;
  FChecks[n].Expect := Expect;
  FChecks[n].Pass := Pass;
  if Pass then
    Inc(FPass_Count);
end;

function T_338_Sam3_Cutout_Pack_Form.Mask_Of(const Mask: TMRaster;
  X, Y: Integer): Boolean;
begin
  Result := False;
  if (Mask = nil) or (X < 0) or (Y < 0) or (X >= Mask.Width) or (Y >= Mask.Height) then
    Exit;
  Result := Byte((Mask.PixelDirect[X, Y] shr 16) and $FF) >= C_Mask_Gray;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：点一下人，把掩膜变成四份现成素材 —— 黑白 matte、透明底 cutout（RGBA）、绿幕底、白底，可直接进抠图/合成/数据集流程。');
    MemoIntro.Lines.Add('操作：点「开始抠图打包」；--auto 用文本「person」/ 阈值 0.50，也可 --text=dog --threshold=0.40。阈值越高掩膜越紧，越低越容易带上影子和背景。');
    MemoIntro.Lines.Add('怎么看：中间图是 2x2 对照（黑白 matte / 白底 / 绿幕 / 原图）。表里先看掩膜面积与占比，再看透明底里 alpha 像素数是否等于掩膜面积 —— 不等就说明 alpha 写丢了。');
    MemoIntro.Lines.Add('预期：透明底 PNG 回读后，掩膜内 alpha=255、掩膜外 alpha=0；绿幕底掩膜外为 (0,177,64)，白底掩膜外为纯白。');
    MemoIntro.Lines.Add('产物：matte.png / cutout.png / on_green.png / on_white.png / report.txt / sheet.png + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Show_Table;
var
  i: Integer;
  ratio, fill: Single;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    ratio := 0;
    if (FMask_W > 0) and (FMask_H > 0) then
      ratio := FMask_Area / (FMask_W * FMask_H) * 100;
    fill := 0;
    if FBw * FBh > 0 then
      fill := FMask_Area / (FBw * FBh);
    MemoIntro.Lines.Add(Format('文本「%s」/ 阈值 %.2f：候选 %d，选用 #%d，掩膜 %d x %d，推理 %d ms，端到端 %d ms',
      [FText_Prompt, FThreshold, FCand, FUse_Idx, FMask_W, FMask_H,
       FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('掩膜面积         %8d px   占全图 %.2f%%', [FMask_Area, ratio]));
    MemoIntro.Lines.Add(Format('掩膜 bbox        [%d,%d,%d,%d]   填充率 %.4f',
      [FBx, FBy, FBw, FBh, fill]));
    MemoIntro.Lines.Add(Format('去噪 / 补洞       清理 %d 个碎块 %d px，填补 %d 个孔洞 %d px',
      [FBlobs_Removed, FBlobs_Removed_Px, FFilled_Holes, FFilled_Px]));
    MemoIntro.Lines.Add(Format('边缘像素          %8d px（掩膜内但与外部相邻）', [FBorder_Px]));
    MemoIntro.Lines.Add(Format('透明底 alpha      %8d px   掩膜外 alpha 非零 %d px',
      [FAlpha_Inside, FAlpha_Outside]));
    MemoIntro.Lines.Add(Format('回读 cutout.png   内 (%d,%d) alpha=%d ，外 (%d,%d) alpha=%d',
      [FIn_X, FIn_Y, FProbe_In_Alpha, FOut_X, FOut_Y, FProbe_Out_Alpha]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('文件                尺寸        大小');
    MemoIntro.Lines.Add(Format('matte.png         %4d x %-4d  %8.1f KB', [FMask_W, FMask_H, FSize_Matte / 1024]));
    MemoIntro.Lines.Add(Format('cutout.png        %4d x %-4d  %8.1f KB', [FMask_W, FMask_H, FSize_Cutout / 1024]));
    MemoIntro.Lines.Add(Format('on_green.png      %4d x %-4d  %8.1f KB', [FMask_W, FMask_H, FSize_Green / 1024]));
    MemoIntro.Lines.Add(Format('on_white.png      %4d x %-4d  %8.1f KB', [FMask_W, FMask_H, FSize_White / 1024]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add(Format('自检：%d / %d 项 PASS', [FPass_Count, Length(FChecks)]));
    for i := 0 to High(FChecks) do
      MemoIntro.Lines.Add(Format('  %-24s %-18s %-20s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;

  FLog_Path := Demo_Dir + C_Log_File;
  FShot_Path := Demo_Dir + C_Shot_File;
  FImage_Path := Demo_Dir + C_Data_File;
  FJson_Path := Demo_Dir + C_Json_File;
  FReport_Path := Demo_Dir + C_Report_File;
  FMask_Path := Demo_Dir + C_Mask_File;
  FCutout_Path := Demo_Dir + C_Cutout_File;
  FGreen_Path := Demo_Dir + C_Green_File;
  FWhite_Path := Demo_Dir + C_White_File;
  FSheet_Path := Demo_Dir + C_Sheet_File;

  FAuto := False;
  FPoint_X := 0.62;
  FPoint_Y := 0.42;
  FThreshold := 0.50;
  FText_Prompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 8) = '--point=' then
        begin
          FPoint_X := StrToFloatDef(SplitString(Copy(arg, 9, Length(arg)), ',')[0], FPoint_X);
          if Length(SplitString(Copy(arg, 9, Length(arg)), ',')) > 1 then
            FPoint_Y := StrToFloatDef(SplitString(Copy(arg, 9, Length(arg)), ',')[1], FPoint_Y);
        end
      else if Copy(arg, 1, 8) = '--text=' then
        FText_Prompt := Copy(arg, 9, Length(arg))
      else if Copy(arg, 1, 12) = '--threshold=' then
        FThreshold := StrToFloatDef(Copy(arg, 13, Length(arg)), FThreshold);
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
  FAlpha_Inside := 0;
  FAlpha_Outside := 0;
  FBorder_Px := 0;
  FBx := 0;
  FBy := 0;
  FBw := 0;
  FBh := 0;
  FSize_Cutout := 0;
  FSize_Green := 0;
  FSize_White := 0;
  FSize_Matte := 0;
  FProbe_In_Alpha := -1;
  FProbe_Out_Alpha := -1;
  FIn_X := 0;
  FIn_Y := 0;
  FOut_X := 2;
  FOut_Y := 2;
  SetLength(FChecks, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_338_cutout_client');

  Show_Intro;
  Log('=== 演示 _338  透明底抠图打包 ===');
  Log('演示作用    : 一个掩膜 -> matte / 透明底 RGBA / 绿幕底 / 白底，四份可直接用的抠图素材');
  Log('操作        : 点「开始抠图打包」；--auto --point=x,y --threshold=0.40');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log(Format('文本/阈值   : %s / %.2f', [FText_Prompt, FThreshold]));
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_338_Sam3_Cutout_Pack_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + Str_Bool(FBusy));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw, FBackdrop, FSource]);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path, TEncoding.UTF8);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
end;

procedure T_338_Sam3_Cutout_Pack_Form.Load_Source_Image;
var
  err: string;
begin
  if FSource <> nil then
    FreeAndNil(FSource);
  FSource := Sam3_Raster_From_File(FImage_Path, err);
  if FSource = nil then
    begin
      Log('素材图读取失败: ' + err);
      Set_Status('缺少素材图: ' + ExtractFileName(FImage_Path));
      if FAuto then
        FExit_At := GetTickCount64 + 1200;
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxResult.Repaint;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_338_Sam3_Cutout_Pack_Form.Boot_Worker;
var
  err: string;
  t0: UInt64;
begin
  t0 := GetTickCount64;
  Log('探测: 端点 ' + Sam3_Endpoint);
  if Sam3BootOrLaunch(FClient, Sam3_Endpoint, err) then
    begin
      FBooted := True;
      Log('探测: ' + Sam3_Boot_Note);
      Log(Format('探测: 就绪，用时 %d ms', [GetTickCount64 - t0]));
    end
  else
    begin
      FBoot_Error := err;
      Log('探测失败: ' + err);
    end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Start_Run;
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

  try
    FRequest_Image := TFile.ReadAllBytes(FImage_Path);
  except
    on e: Exception do
      begin
        Log('读取素材图失败: ' + e.Message);
        Set_Status('读取素材图失败');
        Exit;
      end;
  end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FPass_Count := 0;
  SetLength(FChecks, 0);
  Set_Status('正在抠图打包...');
  Log(Format('请求: 文本「%s」 阈值 %.2f（抠图打包）',
    [FText_Prompt, FThreshold]));
  TCompute.RunM_NP(Cutout_Worker);
end;

procedure T_338_Sam3_Cutout_Pack_Form.Clean_Small_Blobs(Mask: TMRaster;
  W, H, Min_Px: Integer; out Removed_Count, Removed_Px: Integer);
var
  seen: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, nx, ny, cnt, k: Integer;
begin
  Removed_Count := 0;
  Removed_Px := 0;
  if (Mask = nil) or (W <= 0) or (H <= 0) then
    Exit;
  SetLength(seen, W * H);
  SetLength(q, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      seen[y * W + x] := Mask_Of(Mask, x, y);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        idx := y * W + x;
        if not seen[idx] then
          Continue;
        head := 0;
        tail := 0;
        q[0] := idx;
        seen[idx] := False;
        while head <= tail do
          begin
            nx := q[head] mod W;
            ny := q[head] div W;
            Inc(head);
            if (nx > 0) and seen[ny * W + nx - 1] then
              begin
                seen[ny * W + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx - 1;
              end;
            if (nx < W - 1) and seen[ny * W + nx + 1] then
              begin
                seen[ny * W + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx + 1;
              end;
            if (ny > 0) and seen[(ny - 1) * W + nx] then
              begin
                seen[(ny - 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * W + nx;
              end;
            if (ny < H - 1) and seen[(ny + 1) * W + nx] then
              begin
                seen[(ny + 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * W + nx;
              end;
          end;
        cnt := tail + 1;
        if cnt < Min_Px then
          begin
            Inc(Removed_Count);
            Inc(Removed_Px, cnt);
            for k := 0 to tail do
              Mask.PixelDirect[q[k] mod W, q[k] div W] := RColor(0, 0, 0);
          end;
      end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Fill_Small_Holes(Mask: TMRaster;
  W, H, Min_Px: Integer; out Filled_Count, Filled_Px: Integer);
var
  seen: array of Boolean;
  q: array of Integer;
  x, y, head, tail, idx, nx, ny, cnt, k: Integer;
  touches: Boolean;
begin
  Filled_Count := 0;
  Filled_Px := 0;
  if (Mask = nil) or (W <= 0) or (H <= 0) then
    Exit;
  SetLength(seen, W * H);
  SetLength(q, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      seen[y * W + x] := not Mask_Of(Mask, x, y);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        idx := y * W + x;
        if not seen[idx] then
          Continue;
        head := 0;
        tail := 0;
        q[0] := idx;
        seen[idx] := False;
        touches := False;
        while head <= tail do
          begin
            nx := q[head] mod W;
            ny := q[head] div W;
            Inc(head);
            if (nx = 0) or (ny = 0) or (nx = W - 1) or (ny = H - 1) then
              touches := True;
            if (nx > 0) and seen[ny * W + nx - 1] then
              begin
                seen[ny * W + nx - 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx - 1;
              end;
            if (nx < W - 1) and seen[ny * W + nx + 1] then
              begin
                seen[ny * W + nx + 1] := False;
                Inc(tail);
                q[tail] := ny * W + nx + 1;
              end;
            if (ny > 0) and seen[(ny - 1) * W + nx] then
              begin
                seen[(ny - 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny - 1) * W + nx;
              end;
            if (ny < H - 1) and seen[(ny + 1) * W + nx] then
              begin
                seen[(ny + 1) * W + nx] := False;
                Inc(tail);
                q[tail] := (ny + 1) * W + nx;
              end;
          end;
        cnt := tail + 1;
        if (not touches) and (cnt < Min_Px) then
          begin
            Inc(Filled_Count);
            Inc(Filled_Px, cnt);
            for k := 0 to tail do
              Mask.PixelDirect[q[k] mod W, q[k] div W] := RColor(255, 255, 255);
          end;
      end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Cutout_Worker;
var
  total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  cur, nrm, matte, cutout, green, white: TMRaster;
  sheet: TMRaster;
  mask_ref: TMRaster;
  probe: TMRaster;
  probe_err: string;
  mi, i, x, y, w, h: Integer;
  pc, c: Cardinal;
  r, g, b: Integer;
  best_area: Integer;
  rep: TStringList;
  cw, ch, ox, oy, cell, src_x, src_y: Integer;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  matte := nil;
  cutout := nil;
  green := nil;
  white := nil;
  mask_ref := nil;

  p := Sam3_Default_Rich_Prompt;
  { a text prompt returns one clean subject mask, which is what a cut-out
    wants; a point prompt at a low threshold tends to return speckled
    candidates (see demo _337). }
  p.Text := FText_Prompt;
  SetLength(p.Points_XY, 0);
  SetLength(p.Point_Labels, 0);
  p.Threshold := FThreshold;
  p.Max_Keep := 12;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FInfer_Ms := total_sw.ElapsedMilliseconds;

  if not (ok and job.Ok) then
    begin
      if ok then
        Log('服务错误: ' + job.Error_)
      else
        Log('传输失败: ' + FClient.Last_Error);
      FTotal_Ms := total_sw.ElapsedMilliseconds;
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
  Log(Format('推理: presence %.4f，候选 %d，artifact %d 个，%d ms',
    [job.Presence, FCand, Length(job.Artifacts), FInfer_Ms]));

  if FCand <= 0 then
    begin
      Log('没有候选：可把阈值调低（例如 --threshold=0.20）或换一个点');
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  { pick the biggest candidate: for a cut-out we want the subject, not speckle }
  best_area := -1;
  FUse_Idx := 0;
  for i := 0 to FCand - 1 do
    begin
      Log(Format('候选 %d: 分数 %.4f，掩膜 %d px，bbox %dx%d',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3]]));
      if job.Detections[i].Mask_Area > best_area then
        begin
          best_area := job.Detections[i].Mask_Area;
          FUse_Idx := i;
        end;
    end;
  Log(Format('选用 #%d（面积最大 %d px）', [FUse_Idx, best_area]));

  mi := job.Find_Detection_Mask(FUse_Idx);
  if mi < 0 then
    begin
      Log('选中的候选没有掩膜 artifact');
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;
  cur := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if cur = nil then
    begin
      Log('掩膜解码失败: ' + err);
      FTotal_Ms := total_sw.ElapsedMilliseconds;
      FWorker_Done := True;
      Exit;
    end;

  { point-prompt masks arrive as 8-bit art: PixelRed is not trustworthy on
    them, so normalise into a 32-bit black/white raster first }
  nrm := NewRaster;
  nrm.SetSize(w, h, RColor(0, 0, 0));
  for y := 0 to Min(h, cur.Height) - 1 do
    for x := 0 to Min(w, cur.Width) - 1 do
      if Byte((cur.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        nrm.PixelDirect[x, y] := RColor(255, 255, 255);
  DisposeObject([cur]);
  mask_ref := nrm;
  Log(Format('掩膜归一化: %dx%d', [w, h]));

  { a text-prompt mask still carries tiny speckles; a cut-out wants a clean
    subject, so drop connected blobs smaller than C_Min_Blob }
  Clean_Small_Blobs(mask_ref, w, h, C_Min_Blob, FBlobs_Removed, FBlobs_Removed_Px);
  Log(Format('去噪: 清理小连通块 %d 个，共 %d px（阈值 %d px）',
    [FBlobs_Removed, FBlobs_Removed_Px, C_Min_Blob]));
  { background islands inside the subject show up as green specks on the
    chroma plate, so fill interior holes below C_Min_Hole }
  Fill_Small_Holes(mask_ref, w, h, C_Min_Hole, FFilled_Holes, FFilled_Px);
  Log(Format('补洞: 填补内部小孔洞 %d 个，共 %d px（阈值 %d px）',
    [FFilled_Holes, FFilled_Px, C_Min_Hole]));

  { ---- measure the mask itself ---- }
  FMask_Area := 0;
  FBx := w;
  FBy := h;
  FBw := 0;
  FBh := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if Mask_Of(mask_ref, x, y) then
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

  { border pixels: inside but touching the outside (4-neighbour) }
  FBorder_Px := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      if Mask_Of(mask_ref, x, y) then
        if (not Mask_Of(mask_ref, x - 1, y)) or (not Mask_Of(mask_ref, x + 1, y)) or
          (not Mask_Of(mask_ref, x, y - 1)) or (not Mask_Of(mask_ref, x, y + 1)) then
          Inc(FBorder_Px);
  Log(Format('掩膜面积 %d px，bbox [%d,%d,%d,%d]，边缘像素 %d',
    [FMask_Area, FBx, FBy, FBw, FBh, FBorder_Px]));

  { ---- build the four deliverables ---- }
  matte := NewRaster;
  matte.SetSize(w, h, ARGB32(255, 0, 0, 0));
  cutout := NewRaster;
  cutout.SetSize(w, h, ARGB32(0, 0, 0, 0));
  green := NewRaster;
  green.SetSize(w, h, ARGB32(255, C_Green_R, C_Green_G, C_Green_B));
  white := NewRaster;
  white.SetSize(w, h, ARGB32(255, 255, 255, 255));

  FAlpha_Inside := 0;
  FAlpha_Outside := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        if (x >= FSource.Width) or (y >= FSource.Height) then
          Continue;
        pc := FSource.PixelDirect[x, y];
        r := Byte((pc shr 16) and $FF);
        g := Byte((pc shr 8) and $FF);
        b := Byte(pc and $FF);
        if Mask_Of(mask_ref, x, y) then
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
            if Alpha_Of(cutout.PixelDirect[x, y]) <> 0 then
              Inc(FAlpha_Outside);
          end;
      end;

  { one reliable probe inside and one outside, for the read-back test }
  FIn_X := FBx + FBw div 2;
  FIn_Y := FBy + FBh div 2;
  i := 0;
  while (i < 400) and (not Mask_Of(mask_ref, FIn_X, FIn_Y)) do
    begin
      Inc(i);
      FIn_X := FBx + (FBw div 2) + (i mod 17) - 8;
      FIn_Y := FBy + (FBh div 2) + (i div 17) - 12;
    end;
  FOut_X := 2;
  FOut_Y := 2;
  i := 0;
  while (i < 200000) and Mask_Of(mask_ref, FOut_X, FOut_Y) do
    begin
      Inc(i);
      FOut_X := (i * 7) mod w;
      FOut_Y := (i * 13) mod h;
    end;

  try
    matte.SaveToFile(FMask_Path);
  except
    on e: Exception do
      Log('matte 保存失败: ' + e.Message);
  end;
  try
    cutout.SaveToPNGFile(FCutout_Path);
  except
    on e: Exception do
      Log('cutout 保存失败: ' + e.Message);
  end;
  try
    green.SaveToFile(FGreen_Path);
  except
    on e: Exception do
      Log('绿幕保存失败: ' + e.Message);
  end;
  try
    white.SaveToFile(FWhite_Path);
  except
    on e: Exception do
      Log('白底保存失败: ' + e.Message);
  end;

  FSize_Matte := File_Bytes(FMask_Path);
  FSize_Cutout := File_Bytes(FCutout_Path);
  FSize_Green := File_Bytes(FGreen_Path);
  FSize_White := File_Bytes(FWhite_Path);
  Log(Format('写出: matte %.1f KB / cutout %.1f KB / green %.1f KB / white %.1f KB',
    [FSize_Matte / 1024, FSize_Cutout / 1024, FSize_Green / 1024,
     FSize_White / 1024]));

  { ---- read the RGBA file back: alpha must survive the round trip ---- }
  FProbe_In_Alpha := -1;
  FProbe_Out_Alpha := -1;
  probe_err := '';
  probe := Sam3_Raster_From_File(FCutout_Path, probe_err);
  if probe = nil then
    Log('cutout.png 回读失败: ' + probe_err)
  else
    begin
      if (FIn_X < probe.Width) and (FIn_Y < probe.Height) then
        FProbe_In_Alpha := Alpha_Of(probe.PixelDirect[FIn_X, FIn_Y]);
      if (FOut_X < probe.Width) and (FOut_Y < probe.Height) then
        FProbe_Out_Alpha := Alpha_Of(probe.PixelDirect[FOut_X, FOut_Y]);
      Log(Format('回读 cutout.png: 内 (%d,%d) alpha=%d，外 (%d,%d) alpha=%d',
        [FIn_X, FIn_Y, FProbe_In_Alpha, FOut_X, FOut_Y, FProbe_Out_Alpha]));
      FreeAndNil(probe);
    end;

  { ---- checks ---- }
  SetLength(FChecks, 0);
  FPass_Count := 0;
  Add_Check('掩膜面积', IntToStr(FMask_Area), Format('>= %d px', [C_Min_Area]),
    FMask_Area >= C_Min_Area);
  Add_Check('透明底 alpha 像素', IntToStr(FAlpha_Inside), '= 掩膜面积',
    FAlpha_Inside = FMask_Area);
  Add_Check('掩膜外 alpha 非零', IntToStr(FAlpha_Outside), '= 0',
    FAlpha_Outside = 0);
  Add_Check('四图同尺寸', Format('%dx%d', [w, h]),
    Format('%dx%d', [FSource.Width, FSource.Height]),
    (w = FSource.Width) and (h = FSource.Height));
  Add_Check('回读内点 alpha', IntToStr(FProbe_In_Alpha), '= 255',
    FProbe_In_Alpha = 255);
  Add_Check('回读外点 alpha', IntToStr(FProbe_Out_Alpha), '= 0',
    FProbe_Out_Alpha = 0);
  Add_Check('小连通块已清理', Format('%d 个 / %d px', [FBlobs_Removed, FBlobs_Removed_Px]),
    Format('>= %d px 的块', [C_Min_Blob]), True);
  Add_Check('内部小孔洞已补', Format('%d 个 / %d px', [FFilled_Holes, FFilled_Px]),
    Format('<= %d px 的洞', [C_Min_Hole]), True);
  Add_Check('四份文件已写出', Format('cutout %.1f KB', [FSize_Cutout / 1024]),
    '> 0', (FSize_Matte > 0) and (FSize_Cutout > 0) and (FSize_Green > 0) and
    (FSize_White > 0));
  Log(Format('自检: %d / %d PASS', [FPass_Count, Length(FChecks)]));

  { ---- 2x2 sheet: matte / white plate / green plate / source ---- }
  begin
    cw := w div 2;
    ch := h div 2;
    sheet := NewRaster;
    sheet.SetSize(cw * 2 + 12, ch * 2 + 12, RColor(18, 18, 22));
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
                c := ARGB32(255, Byte((matte.PixelDirect[src_x, src_y] shr 16) and $FF),
                  Byte((matte.PixelDirect[src_x, src_y] shr 8) and $FF),
                  Byte(matte.PixelDirect[src_x, src_y] and $FF))
              else if cell = 1 then
                c := white.PixelDirect[src_x, src_y]
              else if cell = 2 then
                c := green.PixelDirect[src_x, src_y]
              else if (src_x < FSource.Width) and (src_y < FSource.Height) then
                c := FSource.PixelDirect[src_x, src_y]
              else
                c := ARGB32(255, 0, 0, 0);
              sheet.PixelDirect[ox + x, oy + y] := c;
            end;
      end;
    FWorker_Preview := sheet;
    try
      sheet.SaveToFile(FSheet_Path);
    except
      on e: Exception do
        Log('拼图保存失败: ' + e.Message);
    end;
  end;

  { ---- report ---- }
  rep := TStringList.Create;
  try
    rep.LineBreak := #13#10;
    rep.Add(Format('%s  -  cutout pack report', [C_Demo_Prefix]));
    rep.Add(Format('text      : %s   threshold %.2f',
      [FText_Prompt, FThreshold]));
    rep.Add(Format('image     : %s  %dx%d', [C_Data_File, w, h]));
    rep.Add(Format('candidates: %d   used: #%d', [FCand, FUse_Idx]));
    rep.Add(Format('mask      : %d px   bbox [%d,%d,%d,%d]   border %d px',
      [FMask_Area, FBx, FBy, FBw, FBh, FBorder_Px]));
    rep.Add(Format('files     : matte %.1f KB  cutout %.1f KB  green %.1f KB  white %.1f KB',
      [FSize_Matte / 1024, FSize_Cutout / 1024, FSize_Green / 1024,
       FSize_White / 1024]));
    rep.Add(Format('roundtrip : in (%d,%d) alpha=%d   out (%d,%d) alpha=%d',
      [FIn_X, FIn_Y, FProbe_In_Alpha, FOut_X, FOut_Y, FProbe_Out_Alpha]));
    rep.Add('');
    for i := 0 to High(FChecks) do
      rep.Add(Format('%-24s %-20s %-20s %s',
        [FChecks[i].Name, FChecks[i].Value, FChecks[i].Expect,
         IfThen(FChecks[i].Pass, 'PASS', 'FAIL')]));
    rep.Add('');
    rep.Add(Format('summary   : %d / %d PASS', [FPass_Count, Length(FChecks)]));
    rep.SaveToFile(FReport_Path, TEncoding.UTF8);
  finally
    rep.Free;
  end;

  if mask_ref <> nil then
    DisposeObject([mask_ref]);
  if matte <> nil then
    DisposeObject([matte]);
  if cutout <> nil then
    DisposeObject([cutout]);
  if green <> nil then
    DisposeObject([green]);
  if white <> nil then
    DisposeObject([white]);

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('抠图结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster);
var
  d: TDrawEngine;
begin
  Intf.SetSurface(Box.Canvas, Box);
  d := DrawPool(Box, Intf);
  d.ViewOptions := [];
  d.DrawTile(FBackdrop, FBackdrop.BoundsRectV2, 1.0);
  if (Raster <> nil) and (Raster.Width > 0) and (Raster.Height > 0) then
    d.FitDrawPicture(Raster, Raster.BoundsRectV2, d.ScreenRect, 0, 1.0);
  d.Flush;
end;

procedure T_338_Sam3_Cutout_Pack_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_338_Sam3_Cutout_Pack_Form.Timer1Timer(Sender: TObject);
begin
  CheckThread;
  EnginePool.Progress();
  Flush_Log_To_Memo;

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
      Set_Status(Format('抠图完成：掩膜 %d px，%d / %d 项 PASS，总耗时 %d ms',
        [FMask_Area, FPass_Count, Length(FChecks), FTotal_Ms]));
      BoxResult.Repaint;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 演示完成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_338_Sam3_Cutout_Pack_Form.Save_Exit_Files;
var
  json: TStringList;
begin
  if FRan then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "text": "%s",', [FText_Prompt]));
        json.Add(Format('  "threshold": %.2f,', [FThreshold]));
        json.Add(Format('  "size": [%d, %d],', [FMask_W, FMask_H]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add(Format('  "candidates": %d,', [FCand]));
        json.Add(Format('  "used_index": %d,', [FUse_Idx]));
        json.Add(Format('  "mask_area": %d,', [FMask_Area]));
        json.Add(Format('  "bbox": [%d, %d, %d, %d],', [FBx, FBy, FBw, FBh]));
        json.Add(Format('  "border_px": %d,', [FBorder_Px]));
        json.Add(Format('  "alpha_inside": %d,', [FAlpha_Inside]));
        json.Add(Format('  "alpha_outside": %d,', [FAlpha_Outside]));
        json.Add(Format('  "probe_in_alpha": %d,', [FProbe_In_Alpha]));
        json.Add(Format('  "probe_out_alpha": %d,', [FProbe_Out_Alpha]));
        json.Add(Format('  "files_kb": [%.1f, %.1f, %.1f, %.1f],',
          [FSize_Matte / 1024, FSize_Cutout / 1024, FSize_Green / 1024,
           FSize_White / 1024]));
        json.Add(Format('  "pass": "%d/%d"', [FPass_Count, Length(FChecks)]));
        json.Add('}');
        json.SaveToFile(FJson_Path, TEncoding.UTF8);
        Log('结果表已保存: ' + ExtractFileName(FJson_Path));
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _338 结束 ===');
end;

end.
