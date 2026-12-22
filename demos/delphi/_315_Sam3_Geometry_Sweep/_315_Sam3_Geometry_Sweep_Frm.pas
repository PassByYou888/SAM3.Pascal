unit _315_Sam3_Geometry_Sweep_Frm;

{ ******************************************************************************
  Demo _315 - the same mask stream, measured three times.

  _314 proved that one mask can be turned into a polygon graph. This demo runs
  the same conversion over three prompts and lines the results up, because that
  is where geometry starts to pay off: numbers become comparable across
  prompts, and an empty detection is visible as an empty graph instead of a
  grey thumbnail nobody inspects.

  For every prompt the worker does, in order:

      text prompt -> mask PNG -> binary -> segmentation -> polygon graph
                  -> measurements -> silhouette raster

  All three silhouettes are drawn from the graph, not from the mask, so the
  panels show what the geometry kept. A prompt that finds nothing contributes a
  row with zero geometry, which is exactly the signal a sweep is looking for.

  Command line:
    _315_Sam3_Geometry_Sweep.exe          interactive
    _315_Sam3_Geometry_Sweep.exe --auto   run all three, save artifacts, exit
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics, System.Math, System.StrUtils,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph,
  Z.Sam3.MorphUI, Z.Sam3.FMX;

type
  { One prompt's outcome. The raster is a graph rendering, kept so the UI can
    paint it without holding the graph alive. }
  T_Sweep_Slot = record
    Prompt: string;
    Ok: Boolean;
    Error_: string;
    Stats: TSam3_Geo_Stats;
    Infer_Ms: Int64;
    Geom_Ms: Int64;
    Geom: TMRaster;
  end;

  T_315_Sam3_Geometry_Sweep_Form = class(TForm)
    PanelTop: TPanel;
    BtnRun: TButton;
    BtnSave: TButton;
    LblHint: TLabel;
    LblStatus: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelA: TPanel;
    BoxA: TPaintBox;
    LblA: TLabel;
    PanelB: TPanel;
    BoxB: TPaintBox;
    LblB: TLabel;
    PanelC: TPanel;
    BoxC: TPaintBox;
    LblC: TLabel;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BtnSaveClick(Sender: TObject);
    procedure BoxAPaint(Sender: TObject);
    procedure BoxBPaint(Sender: TObject);
    procedure BoxCPaint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
    FMorph_Switch: TSam3_Morph_Switch;
    FRequest_Morph: TSam3_Morph_Options;
    FDraw_A: TDrawEngineInterface_FMX;
    FDraw_B: TDrawEngineInterface_FMX;
    FDraw_C: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FDone: Boolean;
    FApplied: Boolean;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FExit_At: UInt64;
    FRequest_Image: TBytes;
    FSlots: array [0 .. 2] of T_Sweep_Slot;
    FWorker_Slots: array [0 .. 2] of T_Sweep_Slot;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FJson_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Sweep;
    procedure Sweep_Worker;
    procedure Clear_Slots(var Slots: array of T_Sweep_Slot);
    procedure Apply_Result;
    function Slot_Label(const S: T_Sweep_Slot): string;
    procedure Save_Artifacts;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    procedure Save_Exit_Files;
  public
  end;

var
  _315_Sam3_Geometry_Sweep_Form: T_315_Sam3_Geometry_Sweep_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_315_Sam3_Geometry_Sweep_data.jpg';
  C_Log_File = '_315_Sam3_Geometry_Sweep_run.log';
  C_Shot_File = '_315_Sam3_Geometry_Sweep_screen.png';
  C_Json_File = '_315_Sam3_Geometry_Sweep_table.json';
  C_Slot_Prefix = '_315_Sam3_Geometry_Sweep_slot';
  C_Infer_Timeout = 300000;
  C_Noise_Px = 400;
  C_Hole_Min = 64;
  C_Reduction = 1.0;

  { The photo has one person, a pool and very little clothing texture: three
    prompts that should not all succeed, which makes the sweep honest. }
  C_Prompts: array [0 .. 2] of string = ('person', 'swimming pool', 'shirt');

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.Log(const S: string);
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
      FLog_File.SaveToFile(FLog_Path);
    except
      { read only folder: keep going, the memo still shows everything }
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Flush_Log_To_Memo;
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

procedure T_315_Sam3_Geometry_Sweep_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.FormCreate(Sender: TObject);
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
  FJson_Path := Demo_Dir + C_Json_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Morph := '';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
        FAuto_Morph := Copy(arg, 9, MaxInt);
    end;

  FillChar(FSlots, SizeOf(FSlots), 0);
  FillChar(FWorker_Slots, SizeOf(FWorker_Slots), 0);
  for i := 0 to 2 do
    begin
      FSlots[i].Prompt := C_Prompts[i];
      FWorker_Slots[i].Prompt := C_Prompts[i];
    end;

  FDraw_A := TDrawEngineInterface_FMX.Create;
  FDraw_B := TDrawEngineInterface_FMX.Create;
  FDraw_C := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_315_sweep_client');

  { One switch set for all three slots: the geometry of every prompt is traced
    from a mask cleaned with the same operators. }
  FMorph_Switch := TSam3_Morph_Switch.Create(ChkMorphOpen, ChkMorphClose,
    ChkMorphErode, ChkMorphDilate, LblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  Log('=== 演示 _315  SAM3 几何扫掠 ===');

  Log('演示作用：三个词的几何剪影合成一张表，横向比较不同提示词的形状与度量，便于挑选可用的那一个。');

  Log('操作：填三个词 → 点「开始」→ 看表格与剪影。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式 : ' + BoolToStr(FAuto, True));
  Log(Format('提示词     : %s | %s | %s', [C_Prompts[0], C_Prompts[1],
    C_Prompts[2]]));

  LblA.Text := C_Prompts[0] + #13#10'等待中';
  LblB.Text := C_Prompts[1] + #13#10'等待中';
  LblC.Text := C_Prompts[2] + #13#10'等待中';

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
begin
  guard := GetTickCount64 + 120000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(50);
    end;

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FMorph_Switch <> nil then
    FreeAndNil(FMorph_Switch);

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { The geometry sweep queues many jobs on one tunnel, so the framework is
    released exactly once, after the client is gone. }
  Sam3_Shutdown;

  EnginePool.Clear;
  Clear_Slots(FSlots);
  Clear_Slots(FWorker_Slots);
  DisposeObject([FDraw_A, FDraw_B, FDraw_C, FBackdrop, FSource]);

  FLog_Lock.Enter;
  try
    try
      FLog_File.SaveToFile(FLog_Path);
    except
    end;
  finally
    FLog_Lock.Leave;
  end;
  FreeAndNil(FLog_File);
  FreeAndNil(FLog_Buffer);
  FreeAndNil(FLog_Lock);
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Clear_Slots(
  var Slots: array of T_Sweep_Slot);
var
  i: Integer;
begin
  for i := 0 to High(Slots) do
    begin
      if Slots[i].Geom <> nil then
        FreeAndNil(Slots[i].Geom);
      Slots[i].Ok := False;
      Slots[i].Error_ := '';
      FillChar(Slots[i].Stats, SizeOf(Slots[i].Stats), 0);
      Slots[i].Infer_Ms := 0;
      Slots[i].Geom_Ms := 0;
    end;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Load_Source_Image;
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
      Exit;
    end;
  Log(Format('素材图: %s (%dx%d)', [ExtractFileName(FImage_Path),
    FSource.Width, FSource.Height]));
  Set_Status('图片已载入 - 点“开始扫掠”');
end;

{ --------------------------------------------------------------------------
  boot + sweep
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Boot_Worker;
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

procedure T_315_Sam3_Geometry_Sweep_Form.BtnRunClick(Sender: TObject);
begin
  Start_Sweep;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Start_Sweep;
begin
  if FBusy then
    Exit;
  if not FBooted then
    begin
      if FBoot_Error <> '' then
        Set_Status('服务未就绪: ' + FBoot_Error)
      else
        Set_Status('服务还在启动，请稍候...');
      Exit;
    end;
  if FSource = nil then
    Exit;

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

  Clear_Slots(FWorker_Slots);
  FBusy := True;
  FDone := False;
  FApplied := False;
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status('正在对三个提示扫掠...');
  Log('扫掠: 开始');
  TCompute.RunM_NP(Sweep_Worker);
end;

{ One worker, three sequential prompts: the service serialises inferences
  anyway, and this keeps the mask/geometry work off the UI thread. }
procedure T_315_Sam3_Geometry_Sweep_Form.Sweep_Worker;
var
  i, idx: Integer;
  job: TSam3_Job;
  mask, clean: TMRaster;
  err: string;
  sw: TStopwatch;
  graph: T2DPolygonGraph;
begin
  for i := 0 to 2 do
    begin
      FWorker_Slots[i].Ok := False;
      FWorker_Slots[i].Error_ := '';
      FWorker_Slots[i].Geom := nil;
      graph := nil;

      sw := TStopwatch.StartNew;
      if not FClient.Segment_Text(C_Prompts[i], FRequest_Image, C_Infer_Timeout,
        3000, job) then
        begin
          FWorker_Slots[i].Error_ := 'transport: ' + FClient.Last_Error;
          Log(Format('扫掠[%d] %s: %s', [i, C_Prompts[i],
            FWorker_Slots[i].Error_]));
          Continue;
        end;
      FWorker_Slots[i].Infer_Ms := sw.ElapsedMilliseconds;

      if (not job.Ok) or (Length(job.Detections) = 0) then
        begin
          if job.Ok then
            FWorker_Slots[i].Error_ := 'no detection'
          else
            FWorker_Slots[i].Error_ := 'service: ' + job.Error_;
          Log(Format('扫掠[%d] %s: %s（%d ms）', [i, C_Prompts[i],
            FWorker_Slots[i].Error_, FWorker_Slots[i].Infer_Ms]));
          Continue;
        end;

      idx := job.Find_Artifact('det_0.mask.png');
      if idx < 0 then
        begin
          FWorker_Slots[i].Error_ := 'mask artifact missing';
          Continue;
        end;
      mask := Sam3_Raster_From_Bytes(job.Artifacts[idx].Data, err);
      if mask = nil then
        begin
          FWorker_Slots[i].Error_ := 'mask decode: ' + err;
          Continue;
        end;
      { Every slot goes through the same clean-up so the sweep still compares
        prompts and not switch states. }
      if Sam3_Morph_Active(FRequest_Morph) then
        begin
          clean := Sam3_Morph_Apply(mask, FRequest_Morph);
          if clean <> nil then
            begin
              FreeAndNil(mask);
              mask := clean;
            end;
        end;
      try
        sw := TStopwatch.StartNew;
        if not Sam3_Geometry_From_Mask(mask, C_Reduction, C_Noise_Px, graph,
          FWorker_Slots[i].Stats) then
          begin
            if graph <> nil then
              FreeAndNil(graph);
            FWorker_Slots[i].Error_ := 'empty polygon';
            Continue;
          end;
        Sam3_Geo_Prune_Small_Holes(graph, C_Hole_Min);
        { vector half of the clean-up chain, on for every slot so the sweep
          keeps comparing prompts rather than switch states }
        if FRequest_Morph.Smooth_Contour then
          Sam3_Morph_Smooth_Graph(graph);
        Sam3_Geo_Stats_Of(graph, FWorker_Slots[i].Stats.Mask_Px, FWorker_Slots[i].Stats);
        FWorker_Slots[i].Geom_Ms := sw.ElapsedMilliseconds;
        FWorker_Slots[i].Geom := Sam3_Geo_Render(graph, mask.Width,
          mask.Height, Sam3_RGBA(16, 16, 20, 255), Sam3_RGBA(40, 120, 180, 255),
          Sam3_RGBA(120, 255, 170, 255));
        FreeAndNil(graph);
        FWorker_Slots[i].Ok := True;
        Log(Format('扫掠[%d] %s: 顶点=%d 面积=%.0f 实心度=%.3f ' +
          'infer=%d ms geom=%d ms', [i, C_Prompts[i],
          FWorker_Slots[i].Stats.Vertices,
          Abs(FWorker_Slots[i].Stats.Poly_Area),
          FWorker_Slots[i].Stats.Solidity, FWorker_Slots[i].Infer_Ms,
          FWorker_Slots[i].Geom_Ms]));
      finally
        FreeAndNil(mask);
      end;
    end;
  FDone := True;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Apply_Result;
var
  i: Integer;
begin
  FBusy := False;
  FApplied := True;

  Clear_Slots(FSlots);
  for i := 0 to 2 do
    begin
      FSlots[i].Ok := FWorker_Slots[i].Ok;
      FSlots[i].Error_ := FWorker_Slots[i].Error_;
      FSlots[i].Stats := FWorker_Slots[i].Stats;
      FSlots[i].Infer_Ms := FWorker_Slots[i].Infer_Ms;
      FSlots[i].Geom_Ms := FWorker_Slots[i].Geom_Ms;
      FSlots[i].Geom := FWorker_Slots[i].Geom;
      FWorker_Slots[i].Geom := nil;
    end;

  LblA.Text := Slot_Label(FSlots[0]);
  LblB.Text := Slot_Label(FSlots[1]);
  LblC.Text := Slot_Label(FSlots[2]);
  BoxA.Repaint;
  BoxB.Repaint;
  BoxC.Repaint;

  Set_Status(Format('扫掠完成: 3 个提示中有 %d 个生成了几何',
    [Ord(FSlots[0].Ok) + Ord(FSlots[1].Ok) + Ord(FSlots[2].Ok)]));
end;

function T_315_Sam3_Geometry_Sweep_Form.Slot_Label(
  const S: T_Sweep_Slot): string;
begin
  Result := '  ' + S.Prompt;
  if not S.Ok then
    begin
      Result := Result + #13#10 + 'no geometry';
      if S.Error_ <> '' then
        Result := Result + #13#10 + S.Error_;
      if S.Infer_Ms > 0 then
        Result := Result + Format(#13#10'infer %d ms', [S.Infer_Ms]);
      Exit;
    end;
  Result := Result + Format(#13#10'verts %d  holes %d  mask %d px',
    [S.Stats.Vertices, S.Stats.Holes, S.Stats.Mask_Px]) +
    Format(#13#10'area %.0f  perim %.0f', [Abs(S.Stats.Poly_Area),
      S.Stats.Perimeter]) +
    Format(#13#10'solidity %.3f  compact %.3f', [S.Stats.Solidity,
      S.Stats.Compactness]) +
    Format(#13#10'infer %d ms  graph %d ms', [S.Infer_Ms, S.Geom_Ms]);
end;

{ --------------------------------------------------------------------------
  artifacts
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.BtnSaveClick(Sender: TObject);
begin
  Save_Artifacts;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Save_Artifacts;
var
  sb: TStringBuilder;
  i, n: Integer;
  path: string;
begin
  if not FApplied then
    begin
      Set_Status('没有可保存的内容 - 请先扫掠');
      Exit;
    end;

  for i := 0 to 2 do
    if FSlots[i].Geom <> nil then
      begin
        path := Demo_Dir + C_Slot_Prefix + IntToStr(i) + '.png';
        try
          FSlots[i].Geom.SaveToPNGFile(path);
          Log('分片已保存: ' + ExtractFileName(path));
        except
          on e: Exception do
            Log('分片保存失败: ' + e.Message);
        end;
      end;

  { One table for all three prompts: this file is what a downstream tool would
    consume, the rasters are only for humans. }
  sb := TStringBuilder.Create;
  try
    sb.Append('{"image":"');
    sb.Append(ExtractFileName(FImage_Path));
    sb.Append('","reduction":');
    sb.Append(Format('%.1f', [C_Reduction]));
    sb.Append(',"slots":[');
    n := 0;
    for i := 0 to 2 do
      begin
        if n > 0 then
          sb.Append(',');
        Inc(n);
        sb.Append('{');
        if FSlots[i].Ok then
          sb.Append('"ok":true,')
        else
          sb.Append('"ok":false,');
        sb.Append('"prompt":"');
        sb.Append(FSlots[i].Prompt);
        sb.Append('",');
        sb.Append(Format('"vertices":%d,"holes":%d,"mask_px":%d,"pool_px":%d,',
          [FSlots[i].Stats.Vertices, FSlots[i].Stats.Holes,
          FSlots[i].Stats.Mask_Px, FSlots[i].Stats.Pool_Px]));
        sb.Append(Format('"area":%.1f,"perimeter":%.1f,"solidity":%.4f,' +
          '"compactness":%.4f,"rect_fill":%.4f,',
          [Abs(FSlots[i].Stats.Poly_Area), FSlots[i].Stats.Perimeter,
          FSlots[i].Stats.Solidity, FSlots[i].Stats.Compactness,
          FSlots[i].Stats.Rect_Fill]));
        sb.Append(Format('"centroid":[%.1f,%.1f],',
          [FSlots[i].Stats.Centroid[0], FSlots[i].Stats.Centroid[1]]));
        sb.Append(Format('"infer_ms":%d,"graph_ms":%d', [FSlots[i].Infer_Ms,
          FSlots[i].Geom_Ms]));
        if FSlots[i].Error_ <> '' then
          begin
            sb.Append(',"error":"');
            sb.Append(FSlots[i].Error_.Replace('"', ''''));
            sb.Append('"');
          end;
        sb.Append('}');
      end;
    sb.Append(']}');
    try
      TFile.WriteAllText(FJson_Path, sb.ToString(), TEncoding.UTF8);
      Log('表格已保存: ' + ExtractFileName(FJson_Path));
    except
      on e: Exception do
        Log('表格保存失败: ' + e.Message);
    end;
  finally
    sb.Free;
  end;
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.Draw_One(Box: TPaintBox;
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

procedure T_315_Sam3_Geometry_Sweep_Form.BoxAPaint(Sender: TObject);
begin
  Draw_One(BoxA, FDraw_A, FSlots[0].Geom);
end;

procedure T_315_Sam3_Geometry_Sweep_Form.BoxBPaint(Sender: TObject);
begin
  Draw_One(BoxB, FDraw_B, FSlots[1].Geom);
end;

procedure T_315_Sam3_Geometry_Sweep_Form.BoxCPaint(Sender: TObject);
begin
  Draw_One(BoxC, FDraw_C, FSlots[2].Geom);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_315_Sam3_Geometry_Sweep_Form.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    ' (applies to the next sweep)');
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 点“开始扫掠”');
      if FAuto then
        begin
          FAuto_Queued := True;
          Log('自动: 排队扫掠');
          Start_Sweep;
        end;
    end;

  if FDone and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      Save_Artifacts;
      FExit_At := GetTickCount64 + 1600;
      Log('自动: 扫掠结果已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_315_Sam3_Geometry_Sweep_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _315 结束 ===');
end;

end.
