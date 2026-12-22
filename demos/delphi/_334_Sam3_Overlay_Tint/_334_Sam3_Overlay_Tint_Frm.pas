unit _334_Sam3_Overlay_Tint_Frm;

{ ******************************************************************************
  Demo _334 - mask tinting: four opacity levels on the real photo.

  What it shows
    One text prompt -> one mask -> the mask is painted onto the source photo
    with four different opacities (25 / 50 / 75 / 100 %). Each version is saved
    as a PNG and a 2x2 contact sheet is assembled for quick visual review. The
    table reports how many pixels were painted and how much the average
    luminance inside the mask moved.

  Why it matters
    The overlay is what a user actually sees in a product. At 25 % the photo
    still reads clearly but the mask edge is weak; at 100 % the geometry is
    obvious but the photo is gone. The luminance delta is the number that tells
    you where the breaking point is, instead of arguing about taste.

  Command line
    _334_Sam3_Overlay_Tint.exe          interactive
    _334_Sam3_Overlay_Tint.exe --auto   prompt "person", render 4 levels, screenshot, exit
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
  TTint_Row = record
    Alpha: Single;
    Paint_Px: Integer;
    Avg_Delta: Single;
    Max_Delta: Single;
    Ms: Int64;
    Ok: Boolean;
    Note: string;
  end;

  T_334_Sam3_Overlay_Tint_Form = class(TForm)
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
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FImage_Path: string;
    FJson_Path: string;
    FMontage_Path: string;
    FOverlay_Paths: array[0..3] of string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Tint_Worker;
    procedure Tint_One(const Photo, Mask: TMRaster; Alpha: Single;
      const Png_Path: string; out Row: TTint_Row; out Out_Raster: TMRaster);
    procedure Build_Montage(const Parts: array of TMRaster; Dst: TMRaster);
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _334_Sam3_Overlay_Tint_Form: T_334_Sam3_Overlay_Tint_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_334_Sam3_Overlay_Tint';
  C_Data_File     = '_334_Sam3_Overlay_Tint_data.jpg';
  C_Log_File      = '_334_Sam3_Overlay_Tint_run.log';
  C_Shot_File     = '_334_Sam3_Overlay_Tint_screen.png';
  C_Json_File     = '_334_Sam3_Overlay_Tint_result.json';
  C_Montage_File  = '_334_Sam3_Overlay_Tint_montage.png';
  C_Overlay_File: array[0..3] of string = (
    '_334_Sam3_Overlay_Tint_a25.png',
    '_334_Sam3_Overlay_Tint_a50.png',
    '_334_Sam3_Overlay_Tint_a75.png',
    '_334_Sam3_Overlay_Tint_a100.png');
  C_Alpha: array[0..3] of Single = (0.25, 0.50, 0.75, 1.00);
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Mask_Gray     = 128;
  C_Tint_R        = 57;
  C_Tint_G        = 208;
  C_Tint_B        = 255;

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

function Color_Delta(c1, c2: TRColor): Single;
var
  r1, g1, b1, r2, g2, b2: Integer;
begin
  r1 := (c1 shr 16) and $FF;
  g1 := (c1 shr 8) and $FF;
  b1 := c1 and $FF;
  r2 := (c2 shr 16) and $FF;
  g2 := (c2 shr 8) and $FF;
  b2 := c2 and $FF;
  Result := (Abs(r1 - r2) + Abs(g1 - g2) + Abs(b1 - b2)) / 3;
end;

procedure T_334_Sam3_Overlay_Tint_Form.Log(const S: string);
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

procedure T_334_Sam3_Overlay_Tint_Form.Flush_Log_To_Memo;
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

procedure T_334_Sam3_Overlay_Tint_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_334_Sam3_Overlay_Tint_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一句话出掩膜，把掩膜按 25% / 50% / 75% / 100% 四档透明度直接染到原照片上，四种结果各存一张 PNG，再拼成一张 2x2 对比图。');
    MemoIntro.Lines.Add('操作：点「开始合成」；命令行加 --auto 无人值守跑完退出，--prompt=xxx 换提示词。');
    MemoIntro.Lines.Add('怎么看：先看 2x2 拼图——四档里哪一档既看得清人又看得清照片；再看表里「平均色差」列，它就是透明度对画面破坏程度的量。');
    MemoIntro.Lines.Add('预期：25% 几乎不破坏照片，100% 只剩纯色块；实用区间通常在 40%~60%，平均色差 50~70。');
    MemoIntro.Lines.Add('产物：四张 overlay PNG + montage 拼图 + result.json + 截图 + 日志。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_334_Sam3_Overlay_Tint_Form.Show_Table;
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
    MemoIntro.Lines.Add('透明度   染色px   平均色差   峰值色差   耗时ms');
    for i := 0 to High(FRows) do
      if FRows[i].Ok then
        MemoIntro.Lines.Add(Format('%5.0f%%  %8d   %8.1f   %8.1f   %6d',
          [FRows[i].Alpha * 100, FRows[i].Paint_Px, FRows[i].Avg_Delta,
           FRows[i].Max_Delta, FRows[i].Ms]))
      else
        MemoIntro.Lines.Add(Format('%5.0f%%  %s', [FRows[i].Alpha * 100,
          FRows[i].Note]));
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('读法：色差 = 掩膜内每个像素「染色后与染色前」的 RGB 平均绝对差，按 0~255 计。');
    MemoIntro.Lines.Add('平均色差 25 上下照片基本没被破坏，60 上下开始明显染色，100 以上细节已被盖住，只适合当选中提示。');
  finally
    MemoIntro.Lines.EndUpdate;
    MemoIntro.GoToTextBegin;
  end;
end;

procedure T_334_Sam3_Overlay_Tint_Form.FormCreate(Sender: TObject);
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
  for i := 0 to 3 do
    FOverlay_Paths[i] := Demo_Dir + C_Overlay_File[i];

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

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_334_tint_client');

  Show_Intro;
  Log('=== 演示 _334  掩膜染色与透明度 ===');
  Log('演示作用    : 同一掩膜用四档透明度染到真实照片上，量化「看得清人」与「看得清照片」之间的取舍');
  Log('操作        : 点「开始合成」；--auto 无人值守跑完退出；--prompt=xxx 换提示词');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_334_Sam3_Overlay_Tint_Form.FormClose(Sender: TObject;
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

procedure T_334_Sam3_Overlay_Tint_Form.Load_Source_Image;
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

procedure T_334_Sam3_Overlay_Tint_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_334_Sam3_Overlay_Tint_Form.Boot_Worker;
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

procedure T_334_Sam3_Overlay_Tint_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_334_Sam3_Overlay_Tint_Form.Start_Run;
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
  Set_Status('正在合成四档透明度...');
  Log('请求: ' + FPrompt + '（掩膜 -> 四档染色 + 2x2 拼图）');
  TCompute.RunM_NP(Tint_Worker);
end;

procedure T_334_Sam3_Overlay_Tint_Form.Tint_One(const Photo, Mask: TMRaster;
  Alpha: Single; const Png_Path: string; out Row: TTint_Row;
  out Out_Raster: TMRaster);
var
  x, y, w, h, painted: Integer;
  cs, cm, cn: TRColor;
  r0, g0, b0, sr, sg, sb, dlt, max_d: Single;
  sum_d: Double;
  sw: TStopwatch;
begin
  Row.Alpha := Alpha;
  Row.Paint_Px := 0;
  Row.Avg_Delta := 0;
  Row.Max_Delta := 0;
  Row.Ms := 0;
  Row.Ok := False;
  Row.Note := '';
  Out_Raster := nil;

  sw := TStopwatch.StartNew;
  w := Min(Photo.Width, Mask.Width);
  h := Min(Photo.Height, Mask.Height);
  if (w <= 0) or (h <= 0) then
    begin
      Row.Note := '尺寸不匹配';
      Exit;
    end;

  Out_Raster := NewRaster;
  Out_Raster.SetSize(w, h, RColor(0, 0, 0));

  painted := 0;
  sum_d := 0;
  max_d := 0;
  for y := 0 to h - 1 do
    for x := 0 to w - 1 do
      begin
        cs := Photo.PixelDirect[x, y];
        cm := Mask.PixelDirect[x, y];
        if Byte((cm shr 16) and $FF) >= C_Mask_Gray then
          begin
            r0 := (cs shr 16) and $FF;
            g0 := (cs shr 8) and $FF;
            b0 := cs and $FF;
            sr := r0 * (1 - Alpha) + C_Tint_R * Alpha;
            sg := g0 * (1 - Alpha) + C_Tint_G * Alpha;
            sb := b0 * (1 - Alpha) + C_Tint_B * Alpha;
            cn := RColor(Round(sr), Round(sg), Round(sb));
            Out_Raster.PixelDirect[x, y] := cn;
            dlt := Color_Delta(cs, cn);
            sum_d := sum_d + dlt;
            if dlt > max_d then
              max_d := dlt;
            Inc(painted);
          end
        else
          Out_Raster.PixelDirect[x, y] := cs;
      end;

  Row.Paint_Px := painted;
  if painted > 0 then
    Row.Avg_Delta := sum_d / painted;
  Row.Max_Delta := max_d;

  try
    Out_Raster.SaveToFile(Png_Path);
  except
    on e: Exception do
      Log('染色图保存失败: ' + e.Message);
  end;

  sw.Stop;
  Row.Ms := sw.ElapsedMilliseconds;
  Row.Ok := True;

  Log(Format('透明度 %.0f%%: 染色 %d px，平均色差 %.1f，峰值色差 %.1f，%d ms',
    [Alpha * 100, Row.Paint_Px, Row.Avg_Delta, Row.Max_Delta, Row.Ms]));
end;

procedure T_334_Sam3_Overlay_Tint_Form.Build_Montage(
  const Parts: array of TMRaster; Dst: TMRaster);
var
  i, x, y, cw, ch, ox, oy, sx, sy: Integer;
  p: TMRaster;
begin
  if Length(Parts) < 4 then
    Exit;
  cw := Parts[0].Width div 2;
  ch := Parts[0].Height div 2;
  Dst.SetSize(cw * 2 + 12, ch * 2 + 12, RColor(18, 18, 22));
  for i := 0 to 3 do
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
end;

procedure T_334_Sam3_Overlay_Tint_Form.Tint_Worker;
var
  sw, total_sw: TStopwatch;
  ok: Boolean;
  err: string;
  job: TSam3_Job;
  p: TSam3_Rich_Prompt;
  mask, over: TMRaster;
  mi, i: Integer;
  row: TTint_Row;
  parts: array[0..3] of TMRaster;
  montage: TMRaster;
begin
  err := '';
  total_sw := TStopwatch.StartNew;
  mask := nil;
  for i := 0 to 3 do
    parts[i] := nil;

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

  FMask_W := mask.Width;
  FMask_H := mask.Height;
  if Length(job.Detections) > 0 then
    FMask_Px := job.Detections[0].Mask_Area
  else
    FMask_Px := 0;
  if FMask_Px <= 0 then
    FMask_Px := 1;

  SetLength(FRows, 4);
  for i := 0 to 3 do
    begin
      Tint_One(FSource, mask, C_Alpha[i], FOverlay_Paths[i], row, over);
      FRows[i] := row;
      parts[i] := over;
    end;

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

  for i := 0 to 3 do
    DisposeObject([parts[i]]);
  DisposeObject([mask]);

  FTotal_Ms := total_sw.ElapsedMilliseconds;
  Log(Format('合成结束: 总耗时 %d ms（含推理 %d ms）', [FTotal_Ms, FInfer_Ms]));
  FRan := True;
  FWorker_Done := True;
end;

procedure T_334_Sam3_Overlay_Tint_Form.Draw_One(Box: TPaintBox;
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

procedure T_334_Sam3_Overlay_Tint_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_334_Sam3_Overlay_Tint_Form.Timer1Timer(Sender: TObject);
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
      Set_Status(Format('合成完成：4 档，总耗时 %d ms', [FTotal_Ms]));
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

procedure T_334_Sam3_Overlay_Tint_Form.Save_Exit_Files;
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
        json.Add(Format('  "tint_rgb": [%d, %d, %d],', [C_Tint_R, C_Tint_G, C_Tint_B]));
        json.Add('  "rows": [');
        for i := 0 to High(FRows) do
          begin
            json.Add('    {');
            json.Add(Format('      "alpha": %.2f,', [FRows[i].Alpha]));
            json.Add(Format('      "ok": %s,', [Str_Bool(FRows[i].Ok)]));
            json.Add(Format('      "paint_px": %d,', [FRows[i].Paint_Px]));
            json.Add(Format('      "avg_delta": %.2f,', [FRows[i].Avg_Delta]));
            json.Add(Format('      "max_delta": %.2f,', [FRows[i].Max_Delta]));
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
  Log('=== 演示 _334 结束 ===');
end;

end.
