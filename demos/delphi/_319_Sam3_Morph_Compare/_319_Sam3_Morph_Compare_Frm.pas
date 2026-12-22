unit _319_Sam3_Morph_Compare_Frm;

{ ******************************************************************************
  Demo _319 - SAM3 mask clean-up chain, five stages side by side.

  What it shows
    1. One text-prompt inference, then the SAME returned mask is pushed through
       five different stages of Z.Sam3.Morph, so the picture difference comes
       only from the clean-up chain and never from a second model run.
    2. Each stage is measured (pixels, polygon area, holes, vertices, time), and
       the numbers are compared against stage 1 (mask as the model produced it).
    3. The five composed previews are written next to the exe together with a
       JSON table, so the demo doubles as a way to pick a chain for production.

  Why it matters
    The raw mask from a soft model boundary always carries speckles, pinholes and
    a hairy edge. Which of those you remove changes both the picture and every
    number computed on top of it - area, solidity, hole count. Seeing all five
    stages of the very same mask is the only honest way to choose.

  Command line
    _319_Sam3_Morph_Compare.exe               interactive
    _319_Sam3_Morph_Compare.exe --auto        segment once, build five stages, save, exit
    _319_Sam3_Morph_Compare.exe --auto=car    same with another prompt
  ****************************************************************************** }

interface

uses
  System.SysUtils, System.Types, System.UITypes, System.Classes, System.Variants,
  System.SyncObjs, System.IOUtils, System.Diagnostics,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  FMX.Types, FMX.Controls, FMX.Forms, FMX.Graphics, FMX.Dialogs, FMX.StdCtrls,
  FMX.Edit, FMX.Memo, FMX.Memo.Types, FMX.Objects, FMX.Controls.Presentation,
  FMX.ScrollBox, FMX.Platform, FMX.Platform.Win,

  Z.Core, Z.UnicodeMixedLib, Z.Geometry2D, Z.DrawEngine, Z.MemoryRaster,
  Z.DrawEngine.SlowFMX,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.Morph, Z.Sam3.Geometry,
  Z.Sam3.FMX;

type
  T_319_Sam3_Morph_Compare_Form = class(TForm)
    PanelTop: TPanel;
    LblPrompt: TLabel;
    EdPrompt: TEdit;
    BtnRun: TButton;
    LblStatus: TLabel;
    MemoIntro: TMemo;
    PanelLog: TPanel;
    MemoLog: TMemo;
    PanelSource: TPanel;
    BoxSource: TPaintBox;
    PanelVariants: TPanel;
    Lbl0: TLabel;
    Lbl1: TLabel;
    Lbl2: TLabel;
    Lbl3: TLabel;
    Lbl4: TLabel;
    Box0: TPaintBox;
    Box1: TPaintBox;
    Box2: TPaintBox;
    Box3: TPaintBox;
    Box4: TPaintBox;
    Timer1: TTimer;
    procedure FormCreate(Sender: TObject);
    procedure FormClose(Sender: TObject; var Action: TCloseAction);
    procedure BtnRunClick(Sender: TObject);
    procedure BoxSourcePaint(Sender: TObject);
    procedure Box0Paint(Sender: TObject);
    procedure Box1Paint(Sender: TObject);
    procedure Box2Paint(Sender: TObject);
    procedure Box3Paint(Sender: TObject);
    procedure Box4Paint(Sender: TObject);
    procedure Timer1Timer(Sender: TObject);
  private
    FAuto: Boolean;
    FAutoPrompt: string;
    FDraw_Src: TDrawEngineInterface_FMX;
    FDraw_Var: array [0 .. 4] of TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FVar: array [0 .. 4] of TMRaster;
    FStat: array [0 .. 4] of TSam3_Geo_Stats;
    FVar_Ms: array [0 .. 4] of Int64;
    FVar_Scale: array [0 .. 4] of Single;
    FVariant_Ready: Boolean;
    FClient: TSam3_Client;
    FBoot_Started: Boolean;
    FBooted: Boolean;
    FBoot_Error: string;
    FBusy: Boolean;
    FAuto_Queued: Boolean;
    FRequest_Prompt: string;
    FRequest_Image: TBytes;
    FJob: TSam3_Job;
    FWorker_Job: TSam3_Job;
    FWorker_Elapsed_Ms: Int64;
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
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Segment_Worker;
    procedure Build_Variants;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster; const Caption: string);
  public
  end;

var
  _319_Sam3_Morph_Compare_Form: T_319_Sam3_Morph_Compare_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_319_Sam3_Morph_Compare';
  C_Data_File     = '_319_Sam3_Morph_Compare_data.jpg';
  C_Log_File      = '_319_Sam3_Morph_Compare_run.log';
  C_Shot_File     = '_319_Sam3_Morph_Compare_screen.png';
  C_Json_File     = '_319_Sam3_Morph_Compare_table.json';
  C_Infer_Timeout = 300000;

  C_Var_Names: array [0 .. 4] of string = (
    '① 关闭（模型原始掩膜）',
    '② 去噪 3x3（中值）',
    '③ 开+闭运算',
    '④ 剪枝+填充',
    '⑤ 全链（去噪+形态+剪枝+平滑）');

function Demo_Dir: string;
begin
  Result := IncludeTrailingPathDelimiter(Sam3_Exe_Dir);
end;

function Variant_Options(Index: Integer): TSam3_Morph_Options;
begin
  Result := C_Sam3_Morph_Off;
  Result.Threshold := 128;
  case Index of
    1:
      begin
        Result.Enabled := True;
        Result.Median_Passes := 1;
      end;
    2:
      begin
        Result.Enabled := True;
        Result.Open_Iter := 1;
        Result.Close_Iter := 1;
        Result.Kernel := 3;
      end;
    3:
      begin
        Result.Enabled := True;
        Result.Fill_Holes := True;
        Result.Max_Hole_Area := 0;
        Result.Min_Island_Area := 96;
      end;
    4:
      Result := C_Sam3_Morph_Clean;
  end;
end;

{ --------------------------------------------------------------------------
  logging
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Log(const S: string);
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
      { a read only folder must not kill the demo }
    end;
  finally
    FLog_Lock.Leave;
  end;
end;

procedure T_319_Sam3_Morph_Compare_Form.Flush_Log_To_Memo;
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

procedure T_319_Sam3_Morph_Compare_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

{ --------------------------------------------------------------------------
  the two memos: "what this demo is about" before the run, the measured table
  after it. Same control, so the window never needs a second column.
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次文本提示分割，把同一张掩膜送进 5 个清洗档位，并排看差异。');
    MemoIntro.Lines.Add('为什么这样比：只跑一次推理，五个结果都出自同一张掩膜，差异只可能来自清洗链，不会被两次推理的随机性干扰。');
    MemoIntro.Lines.Add('怎么看：左边原图；右边五格依次是 关闭 / 去噪 / 开+闭 / 剪枝填充 / 全链；下面日志里给出每档的像素数、多边形面积、孔洞、顶点、耗时与相对变化。');
    MemoIntro.Lines.Add('产物：每档一张 PNG（_v0.._v4）+ 一张对比表 JSON，都在 exe 同目录。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_319_Sam3_Morph_Compare_Form.Show_Table;
var
  i: Integer;
  base_area: Int64;
  s: string;
begin
  base_area := FStat[0].Mask_Px;
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add(Format('提示词 "%s"，%d 个实例；下表按同一张掩膜的五档清洗统计：',
      [FRequest_Prompt, Length(FJob.Detections)]));
    MemoIntro.Lines.Add('档位                     像素      面积      孔洞   顶点   耗时ms   像素变化');
    for i := 0 to 4 do
      begin
        if base_area > 0 then
          s := Format('%+.1f%%', [(FStat[i].Mask_Px - base_area) * 100 / base_area])
        else
          s := '-';
        MemoIntro.Lines.Add(Format('%-22s %8d %9.0f %6d %6d %8d   %s',
          [C_Var_Names[i], FStat[i].Mask_Px, FStat[i].Poly_Area, FStat[i].Holes,
           FStat[i].Vertices, FVar_Ms[i], s]));
      end;
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

{ --------------------------------------------------------------------------
  lifecycle
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.FormCreate(Sender: TObject);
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

  FAuto := False;
  FAutoPrompt := 'person';
  for i := 1 to ParamCount do
    begin
      arg := ParamStr(i);
      if SameText(arg, '--auto') then
        FAuto := True
      else if (Length(arg) > 7) and SameText(Copy(arg, 1, 7), '--auto=') then
        begin
          FAuto := True;
          FAutoPrompt := Copy(arg, Length('--auto=') + 1, MaxInt);
        end;
    end;
  if FAuto then
    EdPrompt.Text := FAutoPrompt;

  FDraw_Src := TDrawEngineInterface_FMX.Create;
  for i := 0 to 4 do
    FDraw_Var[i] := TDrawEngineInterface_FMX.Create;

  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_319_morph_client');

  Show_Intro;
  Log('=== 演示 _319  SAM3 掩膜清洗链对比 ===');
  Log('演示作用    : 同一张掩膜跑五个清洗档位，对比像素/面积/孔洞/顶点/耗时');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('自动模式    : ' + BoolToStr(FAuto, True));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_319_Sam3_Morph_Compare_Form.FormClose(Sender: TObject;
  var Action: TCloseAction);
var
  guard: UInt64;
  i: Integer;
begin
  guard := GetTickCount64 + 5000;
  while FBusy and (GetTickCount64 < guard) do
    begin
      Application.ProcessMessages;
      Sleep(20);
    end;

  Log('关闭演示，忙=' + BoolToStr(FBusy, True));
  Save_Exit_Files;

  if FClient <> nil then
    begin
      FClient.Stop;
      FreeAndNil(FClient);
    end;
  Sam3_Shutdown;

  EnginePool.Clear;
  DisposeObject([FDraw_Src, FBackdrop, FSource]);
  for i := 0 to 4 do
    begin
      DisposeObject(FDraw_Var[i]);
      if FVar[i] <> nil then
        FreeAndNil(FVar[i]);
    end;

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

{ --------------------------------------------------------------------------
  input photo + boot
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Load_Source_Image;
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
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
  BoxSource.Repaint;
end;

procedure T_319_Sam3_Morph_Compare_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_319_Sam3_Morph_Compare_Form.Boot_Worker;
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

{ --------------------------------------------------------------------------
  inference (one run only - that is the whole point of this demo)
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_319_Sam3_Morph_Compare_Form.Start_Run;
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

  FRequest_Prompt := Trim(EdPrompt.Text);
  if FRequest_Prompt = '' then
    begin
      Set_Status('提示词不能为空');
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
  FVariant_Ready := False;
  FWorker_Done := False;
  FApplied := False;
  FWorker_Job.Ok := False;
  Set_Status(Format('正在分割 "%s" ...', [FRequest_Prompt]));
  Log(Format('推理: 提示词="%s" 图像=%d 字节（本次演示只跑这一次推理）',
    [FRequest_Prompt, Length(FRequest_Image)]));
  TCompute.RunM_NP(Segment_Worker);
end;

procedure T_319_Sam3_Morph_Compare_Form.Segment_Worker;
var
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  i: Integer;
begin
  sw := TStopwatch.StartNew;
  ok := FClient.Segment_Text(FRequest_Prompt, FRequest_Image, C_Infer_Timeout, 3000, job);
  sw.Stop;
  FWorker_Elapsed_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('分段传输错误: ' + FClient.Last_Error);
      job.Ok := False;
      job.Error_ := FClient.Last_Error;
    end
  else if not job.Ok then
    Log('分段服务错误: ' + job.Error_)
  else
    begin
      Log(Format('推理完成: %d 个实例，%d ms',
        [Length(job.Detections), FWorker_Elapsed_Ms]));
      for i := 0 to Length(job.Detections) - 1 do
        Log(Format('  实例[%d] 置信度=%.4f 面积=%d',
          [i, job.Detections[i].Score, job.Detections[i].Mask_Area]));
    end;

  FWorker_Job := job;
  FWorker_Done := True;
end;

{ --------------------------------------------------------------------------
  five stages of the very same mask

  Compose_Preview runs the chain on the mask raster and blends it over the photo,
  so each picture is exactly what that stage would ship. The measurements run the
  chain a second time on the mask alone (cheap: a few ms) and ask the geometry
  unit for area / holes / vertices.
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Build_Variants;
var
  i, idx: Integer;
  opt: TSam3_Compose_Options;
  mopt: TSam3_Morph_Options;
  mask, morphed: TMRaster;
  graph: T2DPolygonGraph;
  stats: TSam3_Geo_Stats;
  err: string;
  t0: UInt64;
  base_area: Int64;
begin
  if not FWorker_Job.Ok then
    Exit;
  if Length(FWorker_Job.Detections) = 0 then
    begin
      Log('本图没有检出实例，五档对比没有可比较的掩膜');
      Set_Status('没有检出实例');
      Exit;
    end;

  idx := FWorker_Job.Find_Detection_Mask(0);
  if idx < 0 then
    begin
      Log('服务没有回传掩膜产物，无法做清洗对比');
      Set_Status('缺少掩膜产物');
      Exit;
    end;

  base_area := FWorker_Job.Detections[0].Mask_Area;
  for i := 0 to 4 do
    begin
      mopt := Variant_Options(i);
      t0 := GetTickCount64;
      opt := C_Sam3_Default_Compose;
      opt.Morph := mopt;
      if FVar[i] <> nil then
        FreeAndNil(FVar[i]);
      FVar[i] := Sam3_Compose_Preview(FSource, FWorker_Job, opt);

      FStat[i].Valid := False;
      FStat[i].Mask_Px := 0;
      FStat[i].Poly_Area := 0;
      FStat[i].Holes := 0;
      FStat[i].Vertices := 0;
      mask := Sam3_Raster_From_Bytes(FWorker_Job.Artifacts[idx].Data, err);
      if mask <> nil then
        begin
          morphed := Sam3_Morph_Apply(mask, mopt);
          if morphed <> nil then
            begin
              graph := nil;
              if Sam3_Geometry_From_Mask(morphed, 0.5, 24, graph, stats) then
                FStat[i] := stats
              else
                Log(Format('第 %d 档几何提取失败（掩膜可能太小）', [i + 1]));
              if graph <> nil then
                DisposeObject(graph);
              FreeAndNil(morphed);
            end;
          FreeAndNil(mask);
        end
      else
        Log(Format('第 %d 档掩膜解码失败: %s', [i + 1, err]));

      FVar_Ms[i] := GetTickCount64 - t0;
      if base_area > 0 then
        FVar_Scale[i] := (FStat[i].Mask_Px - base_area) / base_area
      else
        FVar_Scale[i] := 0;
      Log(Format('档位 %s: 像素=%d 面积=%.0f 孔洞=%d 顶点=%d 耗时=%d ms',
        [C_Var_Names[i], FStat[i].Mask_Px, FStat[i].Poly_Area, FStat[i].Holes,
         FStat[i].Vertices, FVar_Ms[i]]));
    end;

  FVariant_Ready := True;
  Box0.Repaint;
  Box1.Repaint;
  Box2.Repaint;
  Box3.Repaint;
  Box4.Repaint;
  Show_Table;
  Set_Status(Format('五档就绪（推理 %d ms，本图 %d 个实例）',
    [FWorker_Elapsed_Ms, Length(FWorker_Job.Detections)]));
end;

{ --------------------------------------------------------------------------
  painting
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Draw_One(Box: TPaintBox;
  Intf: TDrawEngineInterface_FMX; Raster: TMRaster; const Caption: string);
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

procedure T_319_Sam3_Morph_Compare_Form.BoxSourcePaint(Sender: TObject);
begin
  Draw_One(BoxSource, FDraw_Src, FSource, '原图');
end;

procedure T_319_Sam3_Morph_Compare_Form.Box0Paint(Sender: TObject);
begin
  Draw_One(Box0, FDraw_Var[0], FVar[0], C_Var_Names[0]);
end;

procedure T_319_Sam3_Morph_Compare_Form.Box1Paint(Sender: TObject);
begin
  Draw_One(Box1, FDraw_Var[1], FVar[1], C_Var_Names[1]);
end;

procedure T_319_Sam3_Morph_Compare_Form.Box2Paint(Sender: TObject);
begin
  Draw_One(Box2, FDraw_Var[2], FVar[2], C_Var_Names[2]);
end;

procedure T_319_Sam3_Morph_Compare_Form.Box3Paint(Sender: TObject);
begin
  Draw_One(Box3, FDraw_Var[3], FVar[3], C_Var_Names[3]);
end;

procedure T_319_Sam3_Morph_Compare_Form.Box4Paint(Sender: TObject);
begin
  Draw_One(Box4, FDraw_Var[4], FVar[4], C_Var_Names[4]);
end;

{ --------------------------------------------------------------------------
  timer + auto driver
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + Trim(EdPrompt.Text));
      if FAuto then
        begin
          FAuto_Queued := True;
          Start_Run;
        end;
    end;

  if FWorker_Done and (not FApplied) then
    begin
      FJob := FWorker_Job;
      FApplied := True;
      FBusy := False;
      Build_Variants;
    end;

  if FAuto and FApplied and (not FFinished) then
    begin
      FFinished := True;
      FExit_At := GetTickCount64 + 1500;
      Log('自动模式: 五档已生成，即将关闭');
    end;

  if FExit_At > 0 then
    begin
      if GetTickCount64 >= FExit_At then
        Close
      else
        Invalidate;
    end;
end;

{ --------------------------------------------------------------------------
  artifacts: five PNGs + one JSON table + screenshot
  -------------------------------------------------------------------------- }
procedure T_319_Sam3_Morph_Compare_Form.Save_Exit_Files;
var
  i: Integer;
  json: TStringList;
  path: string;
  s_line, s_sep: string;
begin
  if FVariant_Ready then
    for i := 0 to 4 do
      if FVar[i] <> nil then
        begin
          path := Demo_Dir + Format('%s_v%d.png', [C_Demo_Prefix, i]);
          try
            FVar[i].SaveToPNGFile(path);
            Log('档位图已保存: ' + ExtractFileName(path));
          except
            on e: Exception do
              Log('档位图保存失败: ' + e.Message);
          end;
        end;

  if FVariant_Ready then
    begin
      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FRequest_Prompt]));
        json.Add(Format('  "detections": %d,', [Length(FJob.Detections)]));
        json.Add(Format('  "infer_ms": %d,', [FWorker_Elapsed_Ms]));
        json.Add('  "variants": [');
        for i := 0 to 4 do
          begin
            if i < 4 then
              s_sep := ','
            else
              s_sep := '';
            s_line := '    { "index": ' + IntToStr(i) +
              ', "name": "' + C_Var_Names[i] + '"' +
              ', "mask_px": ' + IntToStr(FStat[i].Mask_Px) +
              ', "poly_area": ' + Format('%.1f', [FStat[i].Poly_Area]) +
              ', "holes": ' + IntToStr(FStat[i].Holes) +
              ', "vertices": ' + IntToStr(FStat[i].Vertices) +
              ', "ms": ' + IntToStr(FVar_Ms[i]) +
              ', "px_delta": ' + Format('%.4f', [FVar_Scale[i]]) +
              ' }' + s_sep;
            json.Add(s_line);
          end;
        json.Add('  ]');
        json.Add('}');
        try
          json.SaveToFile(Demo_Dir + C_Json_File);
          Log('对比表已保存: ' + C_Json_File);
        except
          on e: Exception do
            Log('对比表保存失败: ' + e.Message);
        end;
      finally
        json.Free;
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _319 结束 ===');
end;

end.
