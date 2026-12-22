unit _314_Sam3_Mask_Geometry_Frm;

{ ******************************************************************************
  Demo _314 - SAM3 mask becomes Z geometry.

  The service side of SAM3 is tiny: three calls, one PNG mask per detection. The
  data that comes back, however, is a raster, and a raster can be fed into the Z
  geometry stack instead of being thrown away as a picture:

      mask PNG -> TMorphologyBinaryzation -> TMorphologySegmentation
               -> TMorphologyPool.BuildGeometry -> T2DPolygonGraph

  What this demo shows:

    * left pane: the photo with the mask tinted and the polygon graph stroked on
      top, so the vector follows the silhouette instead of the raw pixels;
    * right pane: the same graph rasterised on an empty background - the shape is
      now owned by the geometry, not by the photo;
    * a measurement block (area, perimeter, holes, vertices, solidity,
      compactness, rect fill, centroid, bbox) that is only possible once the
      silhouette is a graph;
    * Detail button: rebuilds the graph from the cached mask at another
      simplification tolerance. No inference is involved, which is the point -
      geometry work downstream of the mask is cheap;
    * Export JSON: writes the graph and its measurements as a portable file.

  Command line:
    _314_Sam3_Mask_Geometry.exe          interactive
    _314_Sam3_Mask_Geometry.exe --auto   segment "person", build geometry, exit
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Geometry, Z.Sam3.Morph, Z.Sam3.Post,
  Z.Sam3.MorphUI, Z.Sam3.FMX;

type
  T_314_Sam3_Mask_Geometry_Form = class(TForm)
    PanelTop: TPanel;
    BtnSegment: TButton;
    BtnDetail: TButton;
    BtnExport: TButton;
    BtnClear: TButton;
    LblHint: TLabel;
    LblStatus: TLabel;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxOriginal: TPaintBox;
    PanelResult: TPanel;
    BoxGeometry: TPaintBox;
    LblStats: TLabel;
    LblMorph: TLabel;
    ChkMorphOpen: TCheckBox;
    ChkMorphClose: TCheckBox;
    ChkMorphErode: TCheckBox;
    ChkMorphDilate: TCheckBox;
    LblMorphInfo: TLabel;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnSegmentClick(Sender: TObject);
    procedure BtnDetailClick(Sender: TObject);
    procedure BtnExportClick(Sender: TObject);
    procedure BtnClearClick(Sender: TObject);
    procedure BoxOriginalPaint(Sender: TObject);
    procedure BoxGeometryPaint(Sender: TObject);
    procedure ChkMorphChange(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAuto_Morph: string;
  FAuto_Rule: string;
  FRules: TSam3_Post_Rules;
    FMorph_Switch: TSam3_Morph_Switch;
    FRequest_Morph: TSam3_Morph_Options;
    FDraw_Left: TDrawEngineInterface_FMX;
    FDraw_Right: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;        { photo + mask tint + vector outline }
    FGeom_Raster: TMRaster;    { graph rasterised on an empty background }
    FMask: TMRaster;           { cached detection mask, source of all rebuilds }
    FGraph: T2DPolygonGraph;
    FStats: TSam3_Geo_Stats;
    FPost: TSam3_Post_Result;  { blob statistics + rules verdict on the same mask }
    FReduction: TGeoFloat;
    FGeom_Ms: Int64;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FApplied: Boolean;
    FAuto_Queued: Boolean;
    FFinished: Boolean;
    FExit_At: UInt64;
    FRequest_Image: TBytes;
    FWorker_Mask: TMRaster;
    FWorker_Graph: T2DPolygonGraph;
    FWorker_Stats: TSam3_Geo_Stats;
    FWorker_Preview: TMRaster;
    FWorker_Geom: TMRaster;
    FWorker_Post: TSam3_Post_Result;  { produced by the worker, handed over in Apply }
    FWorker_Ms: Int64;
    FWorker_Error: string;
    FWorker_Done: Boolean;
    FLog_Lock: TCriticalSection;
    FLog_Buffer: TStringList;
    FLog_File: TStringList;
    FLog_Path: string;
    FShot_Path: string;
    FGeom_Path: string;
    FJson_Path: string;
    FImage_Path: string;
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Segment;
    procedure Segment_Worker;
    procedure Detail_Rebuild_Worker;
    procedure Build_Products(Mask: TMRaster; out Graph: T2DPolygonGraph;
      out Stats: TSam3_Geo_Stats; out Preview, Geom: TMRaster;
      out Ms: Int64; out Error_: string);
    procedure Apply_Result;
    procedure Update_Detail_Text;
    procedure Update_Stats_Text;
    procedure Export_Geometry;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
    procedure Save_Exit_Files;
  public
  end;

var
  _314_Sam3_Mask_Geometry_Form: T_314_Sam3_Mask_Geometry_Form;

implementation

{$R *.fmx}

const
  C_Data_File = '_314_Sam3_Mask_Geometry_data.jpg';
  C_Geom_File = '_314_Sam3_Mask_Geometry_geom.png';
  C_Json_File = '_314_Sam3_Mask_Geometry_geom.json';
  C_Log_File = '_314_Sam3_Mask_Geometry_run.log';
  C_Shot_File = '_314_Sam3_Mask_Geometry_screen.png';
  C_Infer_Timeout = 300000;
  C_Noise_Px = 400;
  C_Hole_Min = 64;       { px2, smaller enclosed pockets are treated as noise }
  C_Prompt = 'person';

  { Simplification tolerances offered by the Detail button. 0 keeps every pixel
    step of the silhouette, larger values collapse it into fewer, longer edges. }
  C_Reductions: array [0 .. 3] of TGeoFloat = (0.0, 1.0, 2.0, 4.0);

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.Log(const S: string);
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

procedure T_314_Sam3_Mask_Geometry_Form.Flush_Log_To_Memo;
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

procedure T_314_Sam3_Mask_Geometry_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.FormCreate(Sender: TObject);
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
  FGeom_Path := Demo_Dir + C_Geom_File;
  FJson_Path := Demo_Dir + C_Json_File;
  FImage_Path := Demo_Dir + C_Data_File;

  FAuto := False;
  FAuto_Morph := '';
  FAuto_Rule := '';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 8) and SameText(Copy(arg, 1, 8), '--morph=') then
        FAuto_Morph := Copy(arg, 9, MaxInt)
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--rule=') then
        FAuto_Rule := Copy(arg, 8, MaxInt);
    end;

  FReduction := 1.0;
  FDraw_Left := TDrawEngineInterface_FMX.Create;
  FDraw_Right := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_314_geometry_client');

  { Mask clean-up switches. Geometry is measured on the same mask that is
    displayed, so the switch changes the outline and the geometry together. }
  FMorph_Switch := TSam3_Morph_Switch.Create(ChkMorphOpen, ChkMorphClose,
    ChkMorphErode, ChkMorphDilate, LblMorphInfo);
  FMorph_Switch.Reset(FAuto_Morph);
  FRequest_Morph := FMorph_Switch.Options;

  { Business rules layer: data, never a compile time constant. --rule= overrides,
    an unparsable value keeps the object preset and says so in the log. }
  FRules := C_Sam3_Post_Rules_Object;
  if Trim(FAuto_Rule) <> '' then
    if not Sam3_Post_Rules_Parse(FAuto_Rule, FRules) then
      Log('规则解析失败: "' + FAuto_Rule + '", keeping the object preset');

  Log('=== 演示 _314  SAM3 掩膜转 Z 几何 ===');

  Log('演示作用：把像素掩膜变成矢量轮廓并给出度量（面积/周长/孔洞/实心度），说明掩膜怎么进入几何与报表流程。');

  Log('操作：输入提示词分段 → 在三个抽稀档位间切换 → 导出 JSON 查看顶点与度量。');
  Log('程序目录   : ' + Sam3_Exe_Dir);
  Log('自动模式 : ' + BoolToStr(FAuto, True));
  Log('规则       : ' + Sam3_Post_Rules_Summary(FRules));

  Update_Detail_Text;
  Update_Stats_Text;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_314_Sam3_Mask_Geometry_Form.FormClose(Sender: TObject;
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

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FMorph_Switch <> nil then
    FreeAndNil(FMorph_Switch);

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  { Geometry demo holds the raster engine and the LF tunnel in the same form;
    ordering at exit is client first, then the framework. }
  Sam3_Shutdown;

  EnginePool.Clear;
  if FGraph <> nil then
    FreeAndNil(FGraph);
  Sam3_Post_Dispose(FPost);
  Sam3_Post_Dispose(FWorker_Post);
  if FMask <> nil then
    FreeAndNil(FMask);
  if FWorker_Graph <> nil then
    FreeAndNil(FWorker_Graph);
  if FWorker_Mask <> nil then
    FreeAndNil(FWorker_Mask);
  if FWorker_Preview <> nil then
    FreeAndNil(FWorker_Preview);
  if FWorker_Geom <> nil then
    FreeAndNil(FWorker_Geom);
  DisposeObject([FDraw_Left, FDraw_Right, FBackdrop, FSource, FPreview,
    FGeom_Raster]);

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

procedure T_314_Sam3_Mask_Geometry_Form.Load_Source_Image;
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
  Set_Status('图片已载入 - 点“分割 person”');
  BoxOriginal.Repaint;
end;

procedure T_314_Sam3_Mask_Geometry_Form.Update_Detail_Text;
begin
  BtnDetail.Text := Format('细节: %.1f', [FReduction]);
  LblHint.Text := '掩膜 → 二值 → 分割 → 多边形图';
end;

procedure T_314_Sam3_Mask_Geometry_Form.Update_Stats_Text;
var
  verdict: string;
begin
  if (FPost.Ok) and (Length(FPost.Blobs) > 0) then
    verdict := Sam3_Post_Verdict_Text(FPost.Blobs[0].Verdict)
  else
    verdict := '-';
  if not FStats.Valid then
    begin
      LblStats.Text := '几何: 无'#13#10 +
        'Segment first, then the mask is converted into a polygon graph.';
      Exit;
    end;
  LblStats.Text :=
    Format('GEOMETRY  (reduction %.1f)  rules %s', [FReduction,
      Sam3_Post_Rules_Short(FRules)]) + #13#10 +
    Format('vertices %d   holes %d   mask %d px  pool %d', [FStats.Vertices,
      FStats.Holes, FStats.Mask_Px, FStats.Pool_Px]) + #13#10 +
    Format('area %.0f px2   perimeter %.0f px', [Abs(FStats.Poly_Area),
      FStats.Perimeter]) + #13#10 +
    Format('hull %.0f px2   solidity %.3f', [FStats.Hull_Area,
      FStats.Solidity]) + #13#10 +
    Format('compactness %.3f   rect fill %.3f', [FStats.Compactness,
      FStats.Rect_Fill]) + #13#10 +
    Format('centroid %.0f, %.0f', [FStats.Centroid[0], FStats.Centroid[1]]) + #13#10 +
    Format('bbox %.0f, %.0f - %.0f, %.0f', [FStats.Bounds[0][0],
      FStats.Bounds[0][1], FStats.Bounds[1][0], FStats.Bounds[1][1]]) + #13#10 +
    Format('graph build %d ms   blobs %d %s', [FGeom_Ms, Length(FPost.Blobs), verdict]);
end;

{ --------------------------------------------------------------------------
  boot + inference
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_314_Sam3_Mask_Geometry_Form.Boot_Worker;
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

procedure T_314_Sam3_Mask_Geometry_Form.BtnSegmentClick(Sender: TObject);
begin
  Start_Segment;
end;

procedure T_314_Sam3_Mask_Geometry_Form.Start_Segment;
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

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Error := '';
  FRequest_Morph := FMorph_Switch.Options;
  Set_Status(Format('正在分割 "%s" 并构建几何...', [C_Prompt]));
  Log('分段: 提示词=' + C_Prompt);
  TCompute.RunM_NP(Segment_Worker);
end;

{ Runs on a worker thread: inference, mask decode, geometry, both previews. }
procedure T_314_Sam3_Mask_Geometry_Form.Segment_Worker;
var
  job: TSam3_Job;
  mask, clean: TMRaster;
  idx: Integer;
  err: string;
  sw: TStopwatch;
begin
  sw := TStopwatch.StartNew;
  if not FClient.Segment_Text(C_Prompt, FRequest_Image, C_Infer_Timeout, 3000,
    job) then
    begin
      FWorker_Error := 'transport: ' + FClient.Last_Error;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      FWorker_Error := 'service: ' + job.Error_;
      FWorker_Done := True;
      Exit;
    end;

  Log(Format('推理完成: %d 个实例，%d ms',
    [Length(job.Detections), sw.ElapsedMilliseconds]));

  idx := job.Find_Artifact('det_0.mask.png');
  if idx < 0 then
    begin
      FWorker_Error := 'mask artifact missing';
      FWorker_Done := True;
      Exit;
    end;
  mask := Sam3_Raster_From_Bytes(job.Artifacts[idx].Data, err);
  if mask = nil then
    begin
      FWorker_Error := 'mask decode: ' + err;
      FWorker_Done := True;
      Exit;
    end;
  Log(Format('掩膜光栅: %dx%d', [mask.Width, mask.Height]));

  { Mask clean-up. The geometry is measured from this raster, so cleaning here
    changes the contour and every derived number, not just the tint. }
  if Sam3_Morph_Active(FRequest_Morph) then
    begin
      clean := Sam3_Morph_Apply(mask, FRequest_Morph);
      if clean <> nil then
        begin
          FreeAndNil(mask);
          mask := clean;
          Log('掩膜形态: ' + Sam3_Morph_Summary(FRequest_Morph));
        end;
    end;

  Build_Products(mask, FWorker_Graph, FWorker_Stats, FWorker_Preview,
    FWorker_Geom, FWorker_Ms, FWorker_Error);
  if FWorker_Graph = nil then
    begin
      FreeAndNil(mask);
      FWorker_Done := True;
      Exit;
    end;
  FWorker_Mask := mask;
  FWorker_Done := True;
end;

{ The shared tail of both paths: mask in, graph + measurements + two rasters
  out. Inference is not involved, so the Detail button can call this freely. }
procedure T_314_Sam3_Mask_Geometry_Form.Build_Products(Mask: TMRaster;
  out Graph: T2DPolygonGraph; out Stats: TSam3_Geo_Stats;
  out Preview, Geom: TMRaster; out Ms: Int64; out Error_: string);
var
  sw: TStopwatch;
  work: TMRaster;
  pts_before: Integer;
begin
  Graph := nil;
  Preview := nil;
  Geom := nil;
  Ms := 0;
  Error_ := '';
  FillChar(Stats, SizeOf(Stats), 0);

  sw := TStopwatch.StartNew;
  if not Sam3_Geometry_From_Mask(Mask, FReduction, C_Noise_Px, Graph, Stats) then
    begin
      Graph := nil;
      Error_ := 'mask produced no polygon (empty or too noisy)';
      Ms := sw.ElapsedMilliseconds;
      Exit;
    end;
  { Drop the swarm of tiny enclosed pockets before anything measures the
    graph, otherwise the outline looks hairy and the hole count is meaningless. }
  Sam3_Geo_Prune_Small_Holes(Graph, C_Hole_Min);

  { Contour smoothing is the vector half of the clean-up chain: the raster mask
    was already denoised before this call, here the spline takes out the pixel
    staircase so the measured outline stops zig-zagging. }
  if FRequest_Morph.Smooth_Contour then
    begin
      pts_before := Graph.Surround.Count;
      Sam3_Morph_Smooth_Graph(Graph);
      Log(Format('轮廓平滑: %d -> %d 点',
        [pts_before, Graph.Surround.Count]));
    end;

  Sam3_Geo_Stats_Of(Graph, Stats.Mask_Px, Stats);

  { Analysis + rules layer: the mask is already clean at this point, so the pass
    only measures connected components and turns them into a verdict. Keeping it
    separate from the geometry means the numbers below and the verdict can never
    disagree about what was segmented. }
  Sam3_Post_Dispose(FWorker_Post);
  FWorker_Post := Sam3_Post_Run(Mask, C_Sam3_Morph_Off, FRules);
  if FWorker_Post.Ok then
    begin
      Log(Sam3_Post_Report(FWorker_Post));
      Log(FWorker_Post.Notes);
    end
  else
    Log('后处理分析失败: ' + FWorker_Post.Error_);

  Ms := sw.ElapsedMilliseconds;

  { Left pane: photo, tinted mask, vector outline and centroid cross. }
  work := FSource.Clone;
  if work <> nil then
    begin
      Sam3_Blend_Mask(work, Mask, Sam3_RGBA(0, 170, 255, 255), 92);
      work.OpenAgg;
      work.Agg.LineWidth := 2;
      work.DrawPolygon(Graph, Sam3_RGBA(255, 255, 255, 255));
      Sam3_Draw_Box(work, Round(Stats.Centroid[0]) - 5,
        Round(Stats.Centroid[1]) - 5, Round(Stats.Centroid[0]) + 5,
        Round(Stats.Centroid[1]) + 5, Sam3_RGBA(255, 64, 64, 255), 1);
      Preview := work;
    end;

  { Right pane: the same graph with nothing else in the frame. }
  Geom := Sam3_Geo_Render(Graph, Mask.Width, Mask.Height,
    Sam3_RGBA(16, 16, 20, 255), Sam3_RGBA(40, 120, 180, 255),
    Sam3_RGBA(120, 255, 170, 255));
end;

procedure T_314_Sam3_Mask_Geometry_Form.BtnDetailClick(Sender: TObject);
begin
  if FBusy then
    Exit;
  if FMask = nil then
    begin
      Set_Status('没有缓存的掩膜 - 请先分割');
      Exit;
    end;
  { Next tolerance in the ring: 0 -> 1 -> 2 -> 4 -> 0 }
  if FReduction < 0.5 then
    FReduction := 1.0
  else if FReduction < 1.5 then
    FReduction := 2.0
  else if FReduction < 3.0 then
    FReduction := 4.0
  else
    FReduction := 0.0;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Error := '';
  Update_Detail_Text;
  Set_Status(Format('按细节 %.1f 重建几何...', [FReduction]));
  Log(Format('细节: 用缓存掩膜重建，细节 %.1f', [FReduction]));
  TCompute.RunM_NP(Detail_Rebuild_Worker);
end;

procedure T_314_Sam3_Mask_Geometry_Form.Detail_Rebuild_Worker;
begin
  Build_Products(FMask, FWorker_Graph, FWorker_Stats, FWorker_Preview,
    FWorker_Geom, FWorker_Ms, FWorker_Error);
  FWorker_Done := True;
end;

procedure T_314_Sam3_Mask_Geometry_Form.Apply_Result;
begin
  FBusy := False;
  FApplied := True;

  if (FWorker_Error <> '') or (FWorker_Graph = nil) then
    begin
      Log('应用: ' + FWorker_Error);
      Set_Status('几何构建失败: ' + FWorker_Error);
      if FWorker_Graph <> nil then
        FreeAndNil(FWorker_Graph);
      if FWorker_Preview <> nil then
        FreeAndNil(FWorker_Preview);
      if FWorker_Geom <> nil then
        FreeAndNil(FWorker_Geom);
      Exit;
    end;

  if FGraph <> nil then
    FreeAndNil(FGraph);
  Sam3_Post_Dispose(FPost);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FGeom_Raster <> nil then
    FreeAndNil(FGeom_Raster);
  if FMask <> nil then
    FreeAndNil(FMask);

  FGraph := FWorker_Graph;
  FWorker_Graph := nil;
  FStats := FWorker_Stats;
  FGeom_Ms := FWorker_Ms;
  { the verdict travels with the result; take it before the worker slot is
    cleared, otherwise the statistics label would show an empty post result }
  FPost := FWorker_Post;
  FWorker_Post := Default(TSam3_Post_Result);
  FPreview := FWorker_Preview;
  FWorker_Preview := nil;
  FGeom_Raster := FWorker_Geom;
  FWorker_Geom := nil;
  FMask := FWorker_Mask;
  FWorker_Mask := nil;

  Log(Format('几何: 顶点=%d 洞=%d 面积=%.0f 周长=%.0f 实心度=%.3f',
    [FStats.Vertices, FStats.Holes, Abs(FStats.Poly_Area), FStats.Perimeter,
    FStats.Solidity]));

  if FGeom_Raster <> nil then
    try
      FGeom_Raster.SaveToPNGFile(FGeom_Path);
      Log('几何光栅已保存: ' + ExtractFileName(FGeom_Path));
    except
      on e: Exception do
        Log('几何保存失败: ' + e.Message);
    end;

  Update_Stats_Text;
  Set_Status(Format('几何就绪: %d 个顶点，%d ms',
    [FStats.Vertices, FGeom_Ms]));
  BoxOriginal.Repaint;
  BoxGeometry.Repaint;
end;

{ --------------------------------------------------------------------------
  export
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.BtnExportClick(Sender: TObject);
begin
  Export_Geometry;
end;

procedure T_314_Sam3_Mask_Geometry_Form.Export_Geometry;
var
  json: string;
begin
  if FGraph = nil then
    begin
      Set_Status('没有可导出的内容 - 请先分割');
      Exit;
    end;
  json := Sam3_Geo_To_Json(FGraph, FStats, 600);
  try
    TFile.WriteAllText(FJson_Path, json, TEncoding.UTF8);
    Log(Format('JSON 已导出: %s（%d 字符）', [ExtractFileName(FJson_Path),
      Length(json)]));
    Set_Status('已导出 ' + ExtractFileName(FJson_Path));
  except
    on e: Exception do
      begin
        Log('JSON 导出失败: ' + e.Message);
        Set_Status('导出失败: ' + e.Message);
      end;
  end;
end;

procedure T_314_Sam3_Mask_Geometry_Form.BtnClearClick(Sender: TObject);
begin
  if FBusy then
    Exit;
  if FGraph <> nil then
    FreeAndNil(FGraph);
  Sam3_Post_Dispose(FPost);
  if FPreview <> nil then
    FreeAndNil(FPreview);
  if FGeom_Raster <> nil then
    FreeAndNil(FGeom_Raster);
  if FMask <> nil then
    FreeAndNil(FMask);
  FillChar(FStats, SizeOf(FStats), 0);
  FApplied := False;
  Update_Stats_Text;
  Set_Status('已清空');
  BoxOriginal.Repaint;
  BoxGeometry.Repaint;
  Log('已清空几何与缓存掩膜');
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.Draw_One(Box: TPaintBox;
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

procedure T_314_Sam3_Mask_Geometry_Form.BoxOriginalPaint(Sender: TObject);
begin
  if FPreview <> nil then
    Draw_One(BoxOriginal, FDraw_Left, FPreview)
  else
    Draw_One(BoxOriginal, FDraw_Left, FSource);
end;

procedure T_314_Sam3_Mask_Geometry_Form.BoxGeometryPaint(Sender: TObject);
begin
  Draw_One(BoxGeometry, FDraw_Right, FGeom_Raster);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_314_Sam3_Mask_Geometry_Form.ChkMorphChange(Sender: TObject);
begin
  if (FMorph_Switch = nil) or (not FMorph_Switch.Sync) then
    Exit;
  { Both paths rebuild from the cached mask, but the cached mask is already
    cleaned, so a change applies from the next Segment on. }
  Log('掩膜开关: ' + Sam3_Morph_Summary(FMorph_Switch.Options) +
    '（下次分割时生效）');
end;

procedure T_314_Sam3_Mask_Geometry_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 点“分割 person”');
      if FAuto then
        begin
          FAuto_Queued := True;
          Log('自动: 排队文本提示');
          Start_Segment;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    Apply_Result;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      { In auto mode also export the JSON once, so a regression run leaves the
        portable artifact behind without anyone pressing the button. }
      Export_Geometry;
      FExit_At := GetTickCount64 + 1400;
      Log('自动: 几何结果已应用，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

procedure T_314_Sam3_Mask_Geometry_Form.Save_Exit_Files;
begin
  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _314 结束 ===');
end;

end.
