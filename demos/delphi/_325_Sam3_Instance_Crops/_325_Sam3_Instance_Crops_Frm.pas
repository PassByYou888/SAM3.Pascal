unit _325_Sam3_Instance_Crops_Frm;

{ ******************************************************************************
  Demo _325 - one shot, one crop per instance.

  What it shows
    1. One text prompt with max_keep = 5: the service returns up to five
       instances, each with its own mask, score and mask bounding box.
    2. Every instance is cut out of the photo on its own: a padded photo crop, the
       matching mask crop, and a transparent-background cutout. Those three files
       are what a downstream pipeline (album, catalogue, dataset) actually wants.
    3. The table is the manifest: index, score, mask area, box, crop size - so a
       folder of pieces stays traceable back to the photo.

  Why it matters
    A segmentation that only draws on screen is a demo; a segmentation that
    leaves a folder of named, cropped, alpha cut files is a tool. Padding matters
    because a tight box clips hair and cloth, and the transparent cutout matters
    because the crop would otherwise still carry the background.

  Command line
    _325_Sam3_Instance_Crops.exe               interactive
    _325_Sam3_Instance_Crops.exe --auto        prompt "person", save, exit
    _325_Sam3_Instance_Crops.exe --auto=shirt  any single prompt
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
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime, Z.Sam3.FMX;

type
  T_325_Sam3_Instance_Crops_Form = class(TForm)
    PanelTop: TPanel;
    LblWords: TLabel;
    EdWords: TEdit;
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
    FAutoPrompt: string;
    FDraw: TDrawEngineInterface_FMX;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FInstances: Integer;
    FSaved_Files: Integer;
    FCrop_Dir: string;
    FManifest: TStringList;
    FCsv: TStringList;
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
    procedure Log(const S: string);
    procedure Flush_Log_To_Memo;
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Crop_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
    procedure Draw_One(Box: TPaintBox; Intf: TDrawEngineInterface_FMX;
      Raster: TMRaster);
  public
  end;

var
  _325_Sam3_Instance_Crops_Form: T_325_Sam3_Instance_Crops_Form;

implementation

{$R *.fmx}

const
  C_Demo_Prefix   = '_325_Sam3_Instance_Crops';
  C_Data_File     = '_325_Sam3_Instance_Crops_data.jpg';
  C_Log_File      = '_325_Sam3_Instance_Crops_run.log';
  C_Shot_File     = '_325_Sam3_Instance_Crops_screen.png';
  C_Manifest_File = '_325_Sam3_Instance_Crops_manifest.csv';
  C_Crop_Root     = '_325_crops';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Max_Keep      = 5;
  C_Pad           = 14;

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

{ Prompt text is used as a folder name, so keep it to what a file system likes. }
function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if CharInSet(c, ['a' .. 'z', 'A' .. 'Z', '0' .. '9', '-', '_']) then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

{ Copies a rectangle out of a raster. MemoryRaster has no Crop, but the direct
  pixel pointers are cheap enough for the few hundred thousand pixels involved. }
function Crop_Rect(Src: TMRaster; L, T, W, H: Integer): TMRaster;
var
  dst: TMRaster;
  x, y: Integer;
begin
  Result := nil;
  if (Src = nil) or (W <= 0) or (H <= 0) then
    Exit;
  dst := NewRaster;
  dst.SetSize(W, H, RColor(0, 0, 0, 0));
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      dst.PixelDirect[x, y] := Src.PixelDirect[L + x, T + y];
  Result := dst;
end;

{ Same rectangle, but the alpha channel is taken from the mask: covered pixels
  stay, background pixels become fully transparent. This is the file that can be
  dropped straight onto another background. }
function Cutout_Rect(Src, Mask: TMRaster; L, T, W, H: Integer): TMRaster;
var
  dst: TMRaster;
  x, y: Integer;
  cov: Byte;
  c: TRColor;
begin
  Result := nil;
  if (Src = nil) or (Mask = nil) or (W <= 0) or (H <= 0) then
    Exit;
  dst := NewRaster;
  dst.SetSize(W, H, RColor(0, 0, 0, 0));
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        cov := Mask.PixelRed[L + x, T + y];
        c := Src.PixelDirect[L + x, T + y];
        if cov >= 128 then
          dst.PixelDirect[x, y] := RColor(((c shr 16) and $FF),
            ((c shr 8) and $FF), (c and $FF), 255)
        else
          dst.PixelDirect[x, y] := RColor(0, 0, 0, 0);
      end;
  Result := dst;
end;

procedure T_325_Sam3_Instance_Crops_Form.Log(const S: string);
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

procedure T_325_Sam3_Instance_Crops_Form.Flush_Log_To_Memo;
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

procedure T_325_Sam3_Instance_Crops_Form.Set_Status(const S: string);
begin
  LblStatus.Text := S;
end;

procedure T_325_Sam3_Instance_Crops_Form.Show_Intro;
begin
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    MemoIntro.Lines.Add('这个演示做什么：一次提示词分割出最多 5 个实例，然后逐个裁出「带边距原图 + 掩膜 + 透明底抠图」三件套。');
    MemoIntro.Lines.Add('为什么要看：分割只画在屏幕上只是演示；落成命名规范的一堆裁片，才是能进相册、目录、数据集的东西。');
    MemoIntro.Lines.Add('边距为什么要有：bbox 紧贴像素，头发、衣角会被切掉一截，所以每个方向留 14 px。');
    MemoIntro.Lines.Add('产物：_325_crops\<提示词>\ 下每实例 3 个 PNG + manifest.csv + 截图。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_325_Sam3_Instance_Crops_Form.Show_Table;
var
  i: Integer;
begin
  if FSource = nil then
    Exit;
  MemoIntro.Lines.BeginUpdate;
  try
    MemoIntro.Lines.Clear;
    if not FRan then
      begin
        MemoIntro.Lines.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。');
        Exit;
      end;
    MemoIntro.Lines.Add(Format('提示词 "%s"   画面 %dx%d   presence %.4f',
      [FPrompt, FSource.Width, FSource.Height, FPresence]));
    MemoIntro.Lines.Add(Format('实例 %d 个（max_keep=%d），端到端 %d ms，落盘 %d 个文件',
      [FInstances, C_Max_Keep, FTotal_Ms, FSaved_Files]));
    MemoIntro.Lines.Add('');
    for i := 0 to FManifest.Count - 1 do
      MemoIntro.Lines.Add(FManifest[i]);
    MemoIntro.Lines.Add('');
    MemoIntro.Lines.Add('目录：' + FCrop_Dir);
    MemoIntro.Lines.Add('每行对应「提示词_序号_photo.png / _mask.png / _cutout.png」三件；manifest.csv 是同一张表的机器可读版。');
  finally
    MemoIntro.Lines.EndUpdate;
  end;
end;

procedure T_325_Sam3_Instance_Crops_Form.FormCreate(Sender: TObject);
var
  arg: string;
  i: Integer;
begin
  FLog_Lock := TCriticalSection.Create;
  FLog_Buffer := TStringList.Create;
  FLog_File := TStringList.Create;
  FLog_File.LineBreak := #13#10;
  FManifest := TStringList.Create;
  FCsv := TStringList.Create;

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
  EdWords.Text := FAutoPrompt;
  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FInstances := 0;
  FSaved_Files := 0;
  FTotal_Ms := 0;
  FCrop_Dir := Demo_Dir + C_Crop_Root;

  FDraw := TDrawEngineInterface_FMX.Create;
  FBackdrop := NewRaster;
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_325_crops_client');

  Show_Intro;
  Log('=== 演示 _325  SAM3 实例裁片导出 ===');
  Log('演示作用    : 一次分割的每个实例落成「原图裁片 + 掩膜裁片 + 透明底抠图」三件套，并给 manifest');
  Log('操作        : 填一个英文提示词 → 点「开始裁片」；--auto 无人值守跑完退出');
  Log('程序目录    : ' + Sam3_Exe_Dir);
  Log('端点        : ' + Sam3_Endpoint);
  Log('提示词      : ' + FPrompt);
  Log('自动模式    : ' + Str_Bool(FAuto));

  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T_325_Sam3_Instance_Crops_Form.FormClose(Sender: TObject;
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
  FreeAndNil(FCsv);
  FreeAndNil(FManifest);
  FreeAndNil(FLog_Lock);
end;

procedure T_325_Sam3_Instance_Crops_Form.Load_Source_Image;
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
  BoxResult.Repaint;
end;

procedure T_325_Sam3_Instance_Crops_Form.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(Boot_Worker);
end;

procedure T_325_Sam3_Instance_Crops_Form.Boot_Worker;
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

procedure T_325_Sam3_Instance_Crops_Form.BtnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T_325_Sam3_Instance_Crops_Form.Start_Run;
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

  FPrompt := Trim(EdWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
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
  Set_Status('正在分割并裁片...');
  Log(Format('请求: 提示词 "%s" 掩膜开 / 每实例 PNG 开 / max_keep=%d',
    [FPrompt, C_Max_Keep]));
  TCompute.RunM_NP(Crop_Worker);
end;

procedure T_325_Sam3_Instance_Crops_Form.Crop_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  sw: TStopwatch;
  ok: Boolean;
  err: string;
  composed, mask, photo, cut: TMRaster;
  mi, i, x1, y1, x2, y2, w, h, saved: Integer;
  base, stem: string;
begin
  composed := nil;
  mask := nil;
  err := '';
  sw := TStopwatch.StartNew;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  { flag 8 is what makes the service push det_<n>.mask.png; flag 1 alone only
    computes mask_area / mask_bbox. }
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  sw.Stop;
  FTotal_Ms := sw.ElapsedMilliseconds;

  if not ok then
    begin
      Log('传输失败: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('服务错误: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FInstances := Length(job.Detections);

  base := Demo_Dir + C_Crop_Root + PathDelim + Safe_Name(FPrompt);
  if not ForceDirectories(base) then
    Log('目录创建失败: ' + base);
  FCrop_Dir := base;

  FManifest.Clear;
  FManifest.Add(Format('提示词 "%s"，共 %d 个实例，目录 _325_crops\%s',
    [FPrompt, FInstances, Safe_Name(FPrompt)]));
  FManifest.Add('');
  FCsv.Clear;
  FCsv.Add('index,score,mask_area_px,bbox_x0,bbox_y0,bbox_x1,bbox_y1,crop_w,crop_h,photo,mask,cutout');
  saved := 0;

  for i := 0 to FInstances - 1 do
    begin
      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        begin
          Log(Format('实例 %d 没有掩膜 artifact，跳过', [i]));
          Continue;
        end;
      mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask = nil then
        begin
          Log(Format('实例 %d 掩膜解码失败: %s', [i, err]));
          Continue;
        end;

      x1 := job.Detections[i].Mask_BBox[0] - C_Pad;
      y1 := job.Detections[i].Mask_BBox[1] - C_Pad;
      x2 := job.Detections[i].Mask_BBox[2] + C_Pad;
      y2 := job.Detections[i].Mask_BBox[3] + C_Pad;
      if x1 < 0 then
        x1 := 0;
      if y1 < 0 then
        y1 := 0;
      if x2 > FSource.Width - 1 then
        x2 := FSource.Width - 1;
      if y2 > FSource.Height - 1 then
        y2 := FSource.Height - 1;
      w := x2 - x1 + 1;
      h := y2 - y1 + 1;
      if (w <= 0) or (h <= 0) then
        begin
          Log(Format('实例 %d bbox 无效，跳过', [i]));
          DisposeObject([mask]);
          mask := nil;
          Continue;
        end;

      if (mask.Width <> FSource.Width) or (mask.Height <> FSource.Height) then
        Log(Format('注意: 实例 %d 掩膜尺寸 %dx%d 与原图不一致', [i, mask.Width,
          mask.Height]));

      stem := Format('%s_%d', [Safe_Name(FPrompt), i]);
      photo := Crop_Rect(FSource, x1, y1, w, h);
      if photo <> nil then
        begin
          try
            photo.SaveToPNGFile(base + PathDelim + stem + '_photo.png');
            Inc(saved);
          except
            on e: Exception do
              Log('原图裁片保存失败: ' + e.Message);
          end;
          FreeAndNil(photo);
        end;
      cut := Cutout_Rect(FSource, mask, x1, y1, w, h);
      if cut <> nil then
        begin
          try
            cut.SaveToPNGFile(base + PathDelim + stem + '_cutout.png');
            Inc(saved);
          except
            on e: Exception do
              Log('抠图保存失败: ' + e.Message);
          end;
          FreeAndNil(cut);
        end;
      try
        mask.SaveToPNGFile(base + PathDelim + stem + '_mask.png');
        Inc(saved);
      except
        on e: Exception do
          Log('掩膜裁片保存失败: ' + e.Message);
      end;
      DisposeObject([mask]);
      mask := nil;

      FManifest.Add(Format('  %d  %.4f  %8d px  bbox [%d,%d,%d,%d]  裁片 %dx%d  %s',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3],
         w, h, stem + '_photo/_mask/_cutout.png']));
      FCsv.Add(Format('%d,%.4f,%d,%d,%d,%d,%d,%d,%d,%s,%s,%s',
        [i, job.Detections[i].Score, job.Detections[i].Mask_Area,
         job.Detections[i].Mask_BBox[0], job.Detections[i].Mask_BBox[1],
         job.Detections[i].Mask_BBox[2], job.Detections[i].Mask_BBox[3],
         w, h,
         Safe_Name(FPrompt) + PathDelim + stem + '_photo.png',
         Safe_Name(FPrompt) + PathDelim + stem + '_mask.png',
         Safe_Name(FPrompt) + PathDelim + stem + '_cutout.png']));
      Log(Format('实例 %d: 裁片 %dx%d，掩膜 %d px，分数 %.4f', [i, w, h,
        job.Detections[i].Mask_Area, job.Detections[i].Score]));
    end;

  FSaved_Files := saved;

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    composed := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if composed = nil then
    composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

  FRan := True;
  Log(Format('完成: 实例=%d 文件=%d 端到端=%d ms', [FInstances, saved, FTotal_Ms]));
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T_325_Sam3_Instance_Crops_Form.Draw_One(Box: TPaintBox;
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

procedure T_325_Sam3_Instance_Crops_Form.BoxResultPaint(Sender: TObject);
begin
  Draw_One(BoxResult, FDraw, FPreview);
end;

procedure T_325_Sam3_Instance_Crops_Form.Timer1Timer(Sender: TObject);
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
      Set_Status('服务就绪 - 提示词: ' + FPrompt);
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
      Set_Status(Format('完成：实例 %d，落盘 %d 个文件', [FInstances, FSaved_Files]));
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

procedure T_325_Sam3_Instance_Crops_Form.Save_Exit_Files;
begin
  if FRan then
    begin
      try
        FCsv.LineBreak := #13#10;
  FCsv.SaveToFile(Demo_Dir + C_Manifest_File, TEncoding.UTF8);
        Log('manifest 已保存: ' + C_Manifest_File);
      except
        on e: Exception do
          Log('manifest 保存失败: ' + e.Message);
      end;
    end;

  if Sam3_Capture_Window_Png(Handle, FShot_Path) then
    Log('截图已保存: ' + ExtractFileName(FShot_Path))
  else
    Log('截图失败');
  Log('=== 演示 _325 结束 ===');
end;

end.
