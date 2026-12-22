unit _335_Sam3_Mask_Morph_Frm;

{ ******************************************************************************
  Demo _335 - morphology clean-up: erode, dilate, open, close.

  What it shows
    One text prompt -> one mask -> the mask is pushed through the four classic
    binary morphology passes (erode 1, dilate 1, open = erode+dilate,
    close = dilate+erode) with a 4-neighbour structuring element. Every variant
    reports its pixel count, its area relative to the raw mask, and its IoU
    against the raw mask. A 3x2 contact sheet shows raw / erode / dilate /
    open / close next to the source photo.

  Why it matters
    Raw SAM masks come with 1-pixel spikes and pinholes. Erode kills the spikes
    but eats thin structures; dilate fills pinholes but fattens the silhouette.
    Open and close are the two "keep the shape, drop the noise" answers, and the
    table says exactly what each one costs in area and IoU.

  Command line
    _335_Sam3_Mask_Morph.exe          interactive
    _335_Sam3_Mask_Morph.exe --auto   prompt "person", run all passes, screenshot, exit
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

  T_335_Sam3_Mask_Morph_Form = class(TForm)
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
    FPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FRows: array of TMorph_Row;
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    FJson_Path: string;
    FMontage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Morph_Worker;
    procedure Bits_From_Raster(const Mask: TMRaster; out Bits: TMask_Bits);
    procedure Bits_Erode(const Src: TMask_Bits; W, H: Integer; out Dst: TMask_Bits);
    procedure Bits_Dilate(const Src: TMask_Bits; W, H: Integer; out Dst: TMask_Bits);
    function Bits_Count(const Bits: TMask_Bits): Integer;
    function Bits_IoU(const A, B: TMask_Bits): Single;
    function Bits_To_Raster(const Bits: TMask_Bits; W, H: Integer): TMRaster;
    procedure Build_Montage(const Parts: array of TMRaster; Dst: TMRaster);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _335_Sam3_Mask_Morph_Form: T_335_Sam3_Mask_Morph_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_335_Sam3_Mask_Morph';
  C_Data_File     = '_335_Sam3_Mask_Morph_data.jpg';
  C_Log_File      = '_335_Sam3_Mask_Morph_run.log';
  C_Shot_File     = '_335_Sam3_Mask_Morph_screen.png';
  C_Json_File     = '_335_Sam3_Mask_Morph_result.json';
  C_Montage_File  = '_335_Sam3_Mask_Morph_montage.png';
  C_Out_File: array[0..4] of string = (
    '_335_Sam3_Mask_Morph_raw.png',
    '_335_Sam3_Mask_Morph_erode.png',
    '_335_Sam3_Mask_Morph_dilate.png',
    '_335_Sam3_Mask_Morph_open.png',
    '_335_Sam3_Mask_Morph_close.png');
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

procedure T_335_Sam3_Mask_Morph_Form.Log(const S: string);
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

procedure T_335_Sam3_Mask_Morph_Form.Flush_Log_To_Memo;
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

procedure T_335_Sam3_Mask_Morph_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_335_Sam3_Mask_Morph_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一句话出掩膜，再对掩膜做腐蚀、膨胀、开运算（先腐后膨）、闭运算（先膨后腐）四种 3x3 形态学处理，每种都算像素数、相对面积和跟原掩膜的 IoU。');
    MemoIntro.Lines.Add('操作：点「开始清理」；命令行加 --auto 无人值守跑完退出，--prompt=xxx 换提示词。');
    MemoIntro.Lines.Add('怎么看：右下 3x2 拼图依次是「原掩膜 / 腐蚀 / 膨胀 / 开 / 闭 / 原照片」。看「相对面积」和「IoU」两列：面积几乎不变而 IoU 仍在 0.99 以上的那一档，才是「只去噪不改形」。');
    MemoIntro.Lines.Add('预期：腐蚀吃掉 1~2% 面积并削掉毛刺，膨胀补回并多出 1~2%，开运算面积基本回到原值但毛刺没了，闭运算把针孔补上。');
    MemoIntro.Lines.Add('产物：五张掩膜 PNG + 3x2 拼图 + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_335_Sam3_Mask_Morph_Form.Show_Table;
var
  i: Integer;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑完（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"：掩膜 %d x %d，%d px，推理 %d ms，端到端 %d ms',
      [FPrompt, FMask_W, FMask_H, FMask_Px, FInfer_Ms, FTotal_Ms]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('档位        像素数   相对面积   对原IoU   耗时ms');
    for i := 0 to High(FRows) do
      if FRows[i].Ok then
        MemoIntro.Lines.Add(Format('%-8s  %8d   %7.2f%%   %.4f   %6d',
          [FRows[i].Tag, FRows[i].Px, FRows[i].Rel_Pct, FRows[i].IoU,
           FRows[i].Ms]))
      else
        MemoIntro.Lines.Add(Format('%-8s  %s', [FRows[i].Tag, FRows[i].Note]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：「相对面积」= 本档像素 / 原掩膜像素，腐蚀必然小于 100%，膨胀必然大于 100%。');
    MemoIntro.Lines.Add('开运算的价值在于面积几乎回到 100% 的同时把 1 px 毛刺削掉；闭运算则相反，专治掩膜里的针孔。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_335_Sam3_Mask_Morph_Form.FormCreate(Sender: TObject);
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
  FMontage_Path := Demo_Dir + C_Montage_File;

  FAuto := False;
  FPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if Copy(arg, 1, 9) = '--prompt=' then
        FPrompt := Copy(arg, 10, Length(arg));
    end;

  FRan := False;
  FTotal_Ms := 0;
  FInfer_Ms := 0;
  FMask_Px := 0;
  FMask_W := 0;
  FMask_H := 0;
  SetLength(FRows, 0);

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_335_morph_client');

  Show_Intro;
  Log('=== 演示 _335  掩膜形态学清理 ===');
  Log('演示作用    : 腐蚀 / 膨胀 / 开 / 闭 四档 3x3 处理，用面积与 IoU 说明「去噪」到底改了多少形状');
  Log('操作        : 点「开始清理」；--auto 无人值守跑完退出；--prompt=xxx 换提示词');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_335_Sam3_Mask_Morph_Form.FormClose(Sender: TObject;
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

procedure T_335_Sam3_Mask_Morph_Form.Load_Source_Image;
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

procedure T_335_Sam3_Mask_Morph_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_335_Sam3_Mask_Morph_Form.Boot_Worker;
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

procedure T_335_Sam3_Mask_Morph_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_335_Sam3_Mask_Morph_Form.Start_Run;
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
  SetLength(FRows, 0);
  Set_Status('正在做四种形态学处理...');
  Log('请求: ' + FPrompt + '（掩膜 -> 四档形态学 + 3x2 拼图）');
  TCompute.RunM_NP(Morph_Worker);
end;

procedure T_335_Sam3_Mask_Morph_Form.Bits_From_Raster(const Mask: TMRaster;
  out Bits: TMask_Bits);
var
  x, y: Integer;
begin
  SetLength(Bits, Mask.Width * Mask.Height);
  for y := 0 to Mask.Height - 1 do
    for x := 0 to Mask.Width - 1 do
      if Byte((Mask.PixelDirect[x, y] shr 16) and $FF) >= C_Mask_Gray then
        Bits[y * Mask.Width + x] := 1
      else
        Bits[y * Mask.Width + x] := 0;
end;

procedure T_335_Sam3_Mask_Morph_Form.Bits_Erode(const Src: TMask_Bits;
  W, H: Integer; out Dst: TMask_Bits);
var
  x, y, i: Integer;
  v: Boolean;
begin
  SetLength(Dst, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        i := y * W + x;
        if Src[i] = 0 then
          begin
            Dst[i] := 0;
            Continue;
          end;
        v := (x > 0) and (Src[i - 1] = 1) and (x < W - 1) and
          (Src[i + 1] = 1) and (y > 0) and (Src[i - W] = 1) and
          (y < H - 1) and (Src[i + W] = 1);
        if v then
          Dst[i] := 1
        else
          Dst[i] := 0;
      end;
end;

procedure T_335_Sam3_Mask_Morph_Form.Bits_Dilate(const Src: TMask_Bits;
  W, H: Integer; out Dst: TMask_Bits);
var
  x, y, i: Integer;
begin
  SetLength(Dst, W * H);
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        i := y * W + x;
        if Src[i] = 1 then
          begin
            Dst[i] := 1;
            Continue;
          end;
        if ((x > 0) and (Src[i - 1] = 1)) or ((x < W - 1) and (Src[i + 1] = 1)) or
          ((y > 0) and (Src[i - W] = 1)) or ((y < H - 1) and (Src[i + W] = 1)) then
          Dst[i] := 1
        else
          Dst[i] := 0;
      end;
end;

function T_335_Sam3_Mask_Morph_Form.Bits_Count(const Bits: TMask_Bits): Integer;
var
  i: Integer;
begin
  Result := 0;
  for i := 0 to High(Bits) do
    if Bits[i] = 1 then
      Inc(Result);
end;

function T_335_Sam3_Mask_Morph_Form.Bits_IoU(const A, B: TMask_Bits): Single;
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

function T_335_Sam3_Mask_Morph_Form.Bits_To_Raster(const Bits: TMask_Bits;
  W, H: Integer): TMRaster;
var
  x, y: Integer;
begin
  Result := NewRaster;
  Result.SetSize(W, H, RColor(0, 0, 0));
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      if Bits[y * W + x] = 1 then
        Result.PixelDirect[x, y] := RColor(255, 255, 255);
end;

procedure T_335_Sam3_Mask_Morph_Form.Build_Montage(
  const Parts: array of TMRaster; Dst: TMRaster);
var
  i, x, y, cw, ch, ox, oy, sx, sy, cols: Integer;
  p: TMRaster;
begin
  if Length(Parts) < 6 then
    Exit;
  cols := 3;
  cw := Parts[0].Width div 2;
  ch := Parts[0].Height div 2;
  Dst.SetSize(cw * cols + 4 * (cols + 1), ch * 2 + 4 * 3, RColor(18, 18, 22));
  for i := 0 to 5 do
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
end;

procedure T_335_Sam3_Mask_Morph_Form.Morph_Worker;
var
  total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask: TMRaster;
  mi, i, w, h: Integer;
  raw, ero, dil, opn, cls: TMask_Bits;
  raw_px: Integer;
  parts: array[0..5] of TMRaster;
  montage: TMRaster;
  sw: TStopwatch;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  mask := nil;
  for i := 0 to 5 do
    parts[i] := nil;
  SetLength(raw, 0);

  sw := TStopwatch.StartNew;
  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_None;
  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FInfer_Ms := sw.ElapsedMilliseconds;

  if ok and job.Ok then
    begin
      Log(Format('推理: presence %.4f，实例 %d，%d ms', [job.Presence,
        Length(job.Detections), FInfer_Ms]));
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
    end
  else if ok then
    Log('服务错误: ' + job.Error_)
  else
    Log('传输失败: ' + FClient.Last_Error);

  if mask = nil then
    begin
      FTotal_Ms := total_sw.ElapsedMilliseconds;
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
  if raw_px <= 0 then
    raw_px := 1;

  SetLength(FRows, 5);

  { raw }
  FRows[0].Tag := '原掩膜';
  FRows[0].Px := raw_px;
  FRows[0].Rel_Pct := 100;
  FRows[0].IoU := 1;
  FRows[0].Ms := 0;
  FRows[0].Ok := True;
  FRows[0].Note := '';
  parts[0] := Bits_To_Raster(raw, w, h);
  parts[0].SaveToFile(Demo_Dir + C_Out_File[0]);

  { erode }
  sw := TStopwatch.StartNew;
  Bits_Erode(raw, w, h, ero);
  FRows[1].Tag := '腐蚀1';
  FRows[1].Px := Bits_Count(ero);
  FRows[1].Rel_Pct := FRows[1].Px / raw_px * 100;
  FRows[1].IoU := Bits_IoU(raw, ero);
  FRows[1].Ok := True;
  FRows[1].Note := '';
  parts[1] := Bits_To_Raster(ero, w, h);
  parts[1].SaveToFile(Demo_Dir + C_Out_File[1]);
  sw.Stop;
  FRows[1].Ms := sw.ElapsedMilliseconds;
  Log(Format('腐蚀1: %d px（%.2f%%），IoU %.4f，%d ms', [FRows[1].Px,
    FRows[1].Rel_Pct, FRows[1].IoU, FRows[1].Ms]));

  { dilate }
  sw := TStopwatch.StartNew;
  Bits_Dilate(raw, w, h, dil);
  FRows[2].Tag := '膨胀1';
  FRows[2].Px := Bits_Count(dil);
  FRows[2].Rel_Pct := FRows[2].Px / raw_px * 100;
  FRows[2].IoU := Bits_IoU(raw, dil);
  FRows[2].Ok := True;
  FRows[2].Note := '';
  parts[2] := Bits_To_Raster(dil, w, h);
  parts[2].SaveToFile(Demo_Dir + C_Out_File[2]);
  sw.Stop;
  FRows[2].Ms := sw.ElapsedMilliseconds;
  Log(Format('膨胀1: %d px（%.2f%%），IoU %.4f，%d ms', [FRows[2].Px,
    FRows[2].Rel_Pct, FRows[2].IoU, FRows[2].Ms]));

  { open = erode then dilate }
  sw := TStopwatch.StartNew;
  Bits_Dilate(ero, w, h, opn);
  FRows[3].Tag := '开运算';
  FRows[3].Px := Bits_Count(opn);
  FRows[3].Rel_Pct := FRows[3].Px / raw_px * 100;
  FRows[3].IoU := Bits_IoU(raw, opn);
  FRows[3].Ok := True;
  FRows[3].Note := '';
  parts[3] := Bits_To_Raster(opn, w, h);
  parts[3].SaveToFile(Demo_Dir + C_Out_File[3]);
  sw.Stop;
  FRows[3].Ms := sw.ElapsedMilliseconds;
  Log(Format('开运算: %d px（%.2f%%），IoU %.4f，%d ms', [FRows[3].Px,
    FRows[3].Rel_Pct, FRows[3].IoU, FRows[3].Ms]));

  { close = dilate then erode }
  sw := TStopwatch.StartNew;
  Bits_Erode(dil, w, h, cls);
  FRows[4].Tag := '闭运算';
  FRows[4].Px := Bits_Count(cls);
  FRows[4].Rel_Pct := FRows[4].Px / raw_px * 100;
  FRows[4].IoU := Bits_IoU(raw, cls);
  FRows[4].Ok := True;
  FRows[4].Note := '';
  parts[4] := Bits_To_Raster(cls, w, h);
  parts[4].SaveToFile(Demo_Dir + C_Out_File[4]);
  sw.Stop;
  FRows[4].Ms := sw.ElapsedMilliseconds;
  Log(Format('闭运算: %d px（%.2f%%），IoU %.4f，%d ms', [FRows[4].Px,
    FRows[4].Rel_Pct, FRows[4].IoU, FRows[4].Ms]));

  parts[5] := FSource;

  montage := NewRaster;
  Build_Montage(parts, montage);
  try
    montage.SaveToFile(FMontage_Path);
  except
    on e: Exception do
      Log('拼图保存失败: ' + e.Message);
  end;
  DisposeObject([FWorker_Preview]);
  FWorker_Preview := montage;

  for i := 0 to 4 do
    DisposeObject([parts[i]]);
  DisposeObject([mask]);
  SetLength(raw, 0);
  SetLength(ero, 0);
  SetLength(dil, 0);
  SetLength(opn, 0);
  SetLength(cls, 0);

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('清理结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_335_Sam3_Mask_Morph_Form.Draw_One(Box: TPaintBox;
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

procedure T_335_Sam3_Mask_Morph_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_335_Sam3_Mask_Morph_Form.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('清理完成：5 档，总耗时 %d ms', [FTotal_Ms]));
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

procedure T_335_Sam3_Mask_Morph_Form.Save_Exit_Files;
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
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "mask": [%d, %d, %d],', [FMask_W, FMask_H, FMask_Px]));
        json.Add(Format('  "infer_ms": %d,', [FInfer_Ms]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "tag": "%s",', [FRows[i].Tag]));
            json.Add(Format('      "ok": %s,', [Str_Bool(FRows[i].Ok)]));
            json.Add(Format('      "px": %d,', [FRows[i].Px]));
            json.Add(Format('      "rel_pct": %.2f,', [FRows[i].Rel_Pct]));
            json.Add(Format('      "iou": %.4f,', [FRows[i].IoU]));
            json.Add(Format('      "ms": %d', [FRows[i].Ms]));
            if i < High(FRows) then
              json.Add('    },')
            else
              json.Add('    }');
          end;
        json.Add('  ]');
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
  Log('=== 演示 _335 结束 ===');
end;

end.
