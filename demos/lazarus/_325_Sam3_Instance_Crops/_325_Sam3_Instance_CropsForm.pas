unit _325_Sam3_Instance_CropsForm;

{ Demo 325 - one shot, one folder of crops (Lazarus / LCL port).

  What the user sees
    The result pane shows the mask overlay the service composed on the photo.  The
    table below the prompt is the manifest of what actually landed on disk: for
    every instance its index, score, mask area, the mask box, the padded crop size
    and the three file stems.  A folder of pieces is only useful if each piece can
    be traced back to the photo, and the table is that link in human form while
    manifest.csv is the same link in machine form.

  Why a segmentation that draws on screen is not a tool
    A picture proves the model works.  A folder of named, cropped, alpha-cut files
    is what an album, a catalogue or a dataset can consume.  Two details decide
    whether the crops are usable:
      * padding - a tight box clips hair and cloth, so every side gets 14 px;
      * the alpha cutout - a plain crop still carries the background, so the mask
        becomes the crop's alpha channel and nothing else survives.

  What the port changed
    * TPaintBox -> one TDrawEngine_OpenGL surface, render bound in FormCreate,
      class registered in initialization
    * TStopwatch -> GetTickCount64
    * TFile.ReadAllBytes / TStringList.SaveToFile -> Sam3ReadFileBytes /
      Sam3WriteFileText (UTF-8, CR+LF, never raises on a read-only folder)
    * the crop folder is built from Sam3ExeDir, and every path logged or written
      into manifest.csv stays relative to it - no absolute path anywhere
    * safe-name fallback is logged, because a prompt made only of non-ASCII
      characters all collapse to "prompt" and the caller deserves to know
    * the mask file is cropped with the same rectangle as the photo and the
      cutout; the FMX demo wrote the full canvas mask here, so its three files
      did not line up (documented in the KB, deliberate deviation)

  Files, all beside the exe:
    _325_Sam3_Instance_Crops_data.jpg              in
    _325_Sam3_Instance_Crops_manifest.csv          the manifest, machine readable
    _325_crops\<prompt>\<prompt>_<i>_photo.png     padded photo crop
    _325_crops\<prompt>\<prompt>_<i>_mask.png      the instance mask, same rect
    _325_crops\<prompt>\<prompt>_<i>_cutout.png    RGBA cutout, background gone
    _325_Sam3_Instance_Crops_result.json           the numbers in the table
    _325_Sam3_Instance_Crops_run.log               log
    _325_Sam3_Instance_Crops_service.log           service stdout, when launched
    _325_Sam3_Instance_Crops_screen.png            screenshot of this window }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Types, Math, StdCtrls, ExtCtrls, Forms, Controls, Graphics,
  LCLType, LCLIntf,
  Z.Core, Z.UnicodeMixedLib, Z.MemoryRaster, Z.DrawEngine,
  Z.DrawEngine.LCL.OpenGL,
  Z.Sam3.API, Z.Sam3.Raster, Z.Sam3.Runtime,
  Sam3Port.Kit, Sam3Port.Audit;

const
  C_Demo_Prefix   = '_325_Sam3_Instance_Crops';
  C_Data_File     = '_325_Sam3_Instance_Crops_data.jpg';
  C_Log_File      = '_325_Sam3_Instance_Crops_run.log';
  C_Shot_File     = '_325_Sam3_Instance_Crops_screen.png';
  C_Json_File     = '_325_Sam3_Instance_Crops_result.json';
  C_Manifest_File = '_325_Sam3_Instance_Crops_manifest.csv';
  C_Crop_Root     = '_325_crops';
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;
  C_Max_Keep      = 5;
  { Every side of the mask box grows by this many pixels: a tight box cuts hair
    and cloth off the crop. }
  C_Pad           = 14;

type
  T325InstanceCropsForm = class(TForm)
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
    FAutoPrompt: string;
    FBackdrop: TMRaster;
    FSource: TMRaster;
    FPreview: TMRaster;
    FPrompt: string;
    FPresence: Single;
    FInstances: Integer;
    FSaved_Files: Integer;
    FCrop_Dir: string;
    FCrop_Rel: string;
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
    FAudit_Done: Boolean;
    FLog: TSam3PortLog;
    FDetail: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Crop_Worker;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3InstanceCropsForm: T325InstanceCropsForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ The prompt becomes a folder and file name, so keep it to what a file system on
  every platform accepts.  Written as explicit range tests instead of CharInSet:
  the set based form needs SysUtils.CharInSet, which is a Delphi compatibility
  helper and one more thing to get wrong in a port. }
function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if ((c >= 'a') and (c <= 'z')) or ((c >= 'A') and (c <= 'Z')) or
        ((c >= '0') and (c <= '9')) or (c = '-') or (c = '_') then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

{ Copies a rectangle out of a raster.

  The library has ProjectionTo for rect-to-rect copies, but it maps through float
  rectangles and may resample; this demo promises pixel exactness (the manifest
  lists the box that was used), so the copy stays a plain loop.  A few hundred
  thousand pixels per instance is nothing next to the inference it follows. }
function Crop_Rect(Src: TMRaster; L, T, W, H: Integer): TMRaster;
var
  dst: TMRaster;
  x, y: Integer;
begin
  Result := nil;
  if (Src = nil) or (W <= 0) or (H <= 0) then
    Exit;
  if (L < 0) or (T < 0) or (L + W > Src.Width) or (T + H > Src.Height) then
    Exit;
  dst := NewRaster();
  dst.SetSize(W, H, RColor(0, 0, 0, 0));
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      dst.PixelDirect[x, y] := Src.PixelDirect[L + x, T + y];
  Result := dst;
end;

{ Same rectangle, but the mask becomes the alpha channel: covered pixels keep the
  photo, background pixels become fully transparent.

  The alpha is written through PixelAlpha rather than by packing a colour by hand
  (the FMX demo did `c shr 16` / `c shr 8` bit math).  Channel order in a packed
  TRColor is a layout assumption; PixelAlpha is a promise. }
function Cutout_Rect(Src, Mask: TMRaster; L, T, W, H: Integer): TMRaster;
var
  dst: TMRaster;
  x, y: Integer;
  cov: Byte;
begin
  Result := nil;
  if (Src = nil) or (Mask = nil) or (W <= 0) or (H <= 0) then
    Exit;
  if (L < 0) or (T < 0) or (L + W > Src.Width) or (T + H > Src.Height) then
    Exit;
  dst := NewRaster();
  dst.SetSize(W, H, RColor(0, 0, 0, 0));
  for y := 0 to H - 1 do
    for x := 0 to W - 1 do
      begin
        cov := Mask.PixelRed[L + x, T + y];
        dst.PixelDirect[x, y] := Src.PixelDirect[L + x, T + y];
        if cov >= 128 then
          dst.PixelAlpha[x, y] := 255
        else
          dst.PixelAlpha[x, y] := 0;
      end;
  Result := dst;
end;

procedure T325InstanceCropsForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T325InstanceCropsForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T325InstanceCropsForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次提示词分割出最多 5 个实例，然后逐个裁出「带边距原图 + 掩膜 + 透明底抠图」三件套。');
    memoIntro.Lines.Add('操作路径：在「提示词」里填概念 → 点【开始裁片】→ 左侧看首个实例，_325_crops\ 下每个实例出 3 张 PNG 与 manifest.csv。');
    memoIntro.Lines.Add('为什么要看：分割只画在屏幕上只是演示；落成命名规范的一堆裁片，才是能进相册、目录、数据集的东西。');
    memoIntro.Lines.Add('边距为什么要有：bbox 紧贴像素，头发、衣角会被切掉一截，所以每个方向留 14 px。');
    memoIntro.Lines.Add('产物：_325_crops\ 下每个实例 3 个 PNG + manifest.csv + 截图。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T325InstanceCropsForm.Show_Table;
var
  rows: TStringList;
  i: Integer;
begin
  if FSource = nil then
    Exit;

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。')
    else
      begin
        rows.Add(Format('提示词 "%s"   画面 %dx%d   presence %.4f',
          [FPrompt, FSource.Width, FSource.Height, FPresence]));
        rows.Add(Format('实例 %d 个（max_keep=%d），端到端 %d ms，落盘 %d 个文件',
          [FInstances, C_Max_Keep, FTotal_Ms, FSaved_Files]));
        rows.Add('');
        for i := 0 to FManifest.Count - 1 do
          rows.Add(FManifest[i]);
        rows.Add('');
        rows.Add('目录：' + FCrop_Rel);
        rows.Add('每行对应 <提示词>_<序号>_photo.png / _mask.png / _cutout.png 三件；manifest.csv 是同一张表的机器可读版。');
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

procedure T325InstanceCropsForm.FormCreate(Sender: TObject);
var
  img_path: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _325  SAM3 instance crops ===');

  FManifest := TStringList.Create;
  FManifest.LineBreak := #13#10;
  FCsv := TStringList.Create;
  FCsv.LineBreak := #13#10;

  FAuto := HasCmd('auto');
  FAutoPrompt := CmdValue('auto', 'person');
  edWords.Text := FAutoPrompt;
  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    FPrompt := 'person';

  FRan := False;
  FPresence := 0;
  FInstances := 0;
  FSaved_Files := 0;
  FTotal_Ms := 0;
  FCrop_Dir := Sam3ExeDir + C_Crop_Root;
  FCrop_Rel := C_Crop_Root + PathDelim;

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_325_crops_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : one request, up to five instances, three files per instance');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt      : ' + FPrompt);
  Log('safe name   : ' + Safe_Name(FPrompt) + '  (folder and file stem)');
  if Safe_Name(FPrompt) = 'prompt' then
    Log('note        : the prompt has no ASCII letters of its own, so every ' +
      'file would be named prompt_<i>_*; tell the two runs apart by folder.');
  Log('auto mode   : ' + Str_Bool(FAuto));

  img_path := Sam3SideFile('_data.jpg');
  if not FileExists(img_path) then
    begin
      Log('source image missing: ' + img_path);
      Set_Status('缺少素材图: ' + ExtractFileName(img_path));
      Exit;
    end;
  Load_Source_Image;
  Start_Boot_Worker;
end;

procedure T325InstanceCropsForm.FormClose(Sender: TObject;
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
  FreeAndNil(FCsv);
  FreeAndNil(FManifest);
end;

procedure T325InstanceCropsForm.Load_Source_Image;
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
      Exit;
    end;
  Log(Format('source image: %s (%dx%d)', [ExtractFileName(img_path),
    FSource.Width, FSource.Height]));
  Set_Status(Format('图片已载入 %dx%d', [FSource.Width, FSource.Height]));
end;

procedure T325InstanceCropsForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T325InstanceCropsForm.Boot_Worker;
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

procedure T325InstanceCropsForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T325InstanceCropsForm.Start_Run;
var
  img_path: string;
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

  FPrompt := Trim(edWords.Text);
  if FPrompt = '' then
    begin
      Set_Status('请先填一个提示词，例如 person');
      Exit;
    end;

  img_path := Sam3SideFile('_data.jpg');
  FRequest_Image := Sam3ReadFileBytes(img_path);
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing: ' + img_path);
      Set_Status('读取素材图失败');
      Exit;
    end;

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  Set_Status('正在分割并裁片...');
  Log(Format('request: prompt "%s" masks=on want_det_png=on max_keep=%d pad=%d',
    [FPrompt, C_Max_Keep, C_Pad]));
  TCompute.RunM_NP(@Crop_Worker);
end;

{ One request, then one folder.

  Want_Det_Png (flag 8) is what makes the service push det_<n>.mask.png for every
  instance; flag 1 alone only computes mask_area and mask_bbox.  Without it there
  is nothing to crop, which is why the loop logs a skip per missing artifact
  instead of quietly writing fewer files. }
procedure T325InstanceCropsForm.Crop_Worker;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t0: UInt64;
  ok: Boolean;
  err: string;
  composed, mask, mask_crop, photo, cut: TMRaster;
  mi, i, x1, y1, x2, y2, w, h, saved: Integer;
  base, stem, safe: string;
begin
  composed := nil;
  mask := nil;
  err := '';
  t0 := GetTickCount64;

  p := Sam3_Default_Rich_Prompt;
  p.Text := FPrompt;
  p.Threshold := -1;
  p.Max_Keep := C_Max_Keep;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := True;
  p.Want_Det_Png := True;
  p.Want_Overlay := True;
  p.Session_Mode := C_Sam3_Session_None;

  ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
    C_Artifact_Wait, job);
  FTotal_Ms := Int64(GetTickCount64 - t0);

  if not ok then
    begin
      Log('transport failed: ' + FClient.Last_Error);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;
  if not job.Ok then
    begin
      Log('service error: ' + job.Error_);
      FWorker_Preview := nil;
      FWorker_Done := True;
      Exit;
    end;

  FPresence := job.Presence;
  FInstances := Length(job.Detections);

  safe := Safe_Name(FPrompt);
  base := Sam3ExeDir + C_Crop_Root + PathDelim + safe;
  FCrop_Rel := C_Crop_Root + PathDelim + safe + PathDelim;
  if not ForceDirectories(base) then
    Log('creating the crop folder failed: ' + FCrop_Rel);
  FCrop_Dir := base;

  { FManifest holds the per-instance rows only: the prompt, the counts and the
    folder are already in the table header Show_Table builds.  Same rows feed the
    CSV below, so the human table and the machine table cannot disagree. }
  FManifest.Clear;
  FCsv.Clear;
  FCsv.Add('index,score,mask_area_px,bbox_x0,bbox_y0,bbox_x1,bbox_y1,' +
    'crop_w,crop_h,photo,mask,cutout');
  saved := 0;

  for i := 0 to FInstances - 1 do
    begin
      mi := job.Find_Detection_Mask(i);
      if mi < 0 then
        begin
          Log(Format('instance %d has no mask artifact, skipped', [i]));
          Continue;
        end;
      mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
      if mask = nil then
        begin
          Log(Format('instance %d: mask decode failed: %s', [i, err]));
          Continue;
        end;

      { bbox is inclusive on both ends in the service (2,10,853,599 on a 904x600
        photo), so the width is x2-x1+1.  Padding is clamped to the photo; the
        crop then goes through Crop_Rect, which refuses a rectangle that would
        read outside the raster instead of trusting the clamp alone. }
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
          Log(Format('instance %d: the box is empty after clamping, skipped', [i]));
          DisposeObject([mask]);
          mask := nil;
          Continue;
        end;

      if (mask.Width <> FSource.Width) or (mask.Height <> FSource.Height) then
        Log(Format('note: instance %d mask is %dx%d while the photo is %dx%d',
          [i, mask.Width, mask.Height, FSource.Width, FSource.Height]));

      stem := Format('%s_%d', [safe, i]);
      photo := Crop_Rect(FSource, x1, y1, w, h);
      if photo <> nil then
        begin
          try
            photo.SaveToPNGFile(base + PathDelim + stem + '_photo.png');
            Inc(saved);
          except
            on e: Exception do
              Log('saving the photo crop failed: ' + e.Message);
          end;
          FreeAndNil(photo);
        end
      else
        Log(Format('instance %d: photo crop refused, rect %d,%d %dx%d', [i, x1,
          y1, w, h]));

      cut := Cutout_Rect(FSource, mask, x1, y1, w, h);
      if cut <> nil then
        begin
          try
            cut.SaveToPNGFile(base + PathDelim + stem + '_cutout.png');
            Inc(saved);
          except
            on e: Exception do
              Log('saving the cutout failed: ' + e.Message);
          end;
          FreeAndNil(cut);
        end;

      { The FMX demo saved the *whole* mask raster here (mask.Width x mask.Height,
        i.e. the full photo canvas) while the photo crop and the cutout were the
        padded box.  Three files that are supposed to be one rectangle then do not
        line up in any editor: the mask is 904x600, the crop 868x600, and nothing
        warns.  The port crops the mask with the same rectangle, so all three
        files share one coordinate system.  Deviation from the source, on purpose. }
      mask_crop := Crop_Rect(mask, x1, y1, w, h);
      if mask_crop <> nil then
        begin
          try
            mask_crop.SaveToPNGFile(base + PathDelim + stem + '_mask.png');
            Inc(saved);
          except
            on e: Exception do
              Log('saving the mask crop failed: ' + e.Message);
          end;
          FreeAndNil(mask_crop);
        end
      else
        Log(Format('instance %d: mask crop refused, rect %d,%d %dx%d', [i, x1,
          y1, w, h]));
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
         stem + '_photo.png',
         stem + '_mask.png',
         stem + '_cutout.png']));
      Log(Format('instance %d: crop %dx%d, mask %d px, score %.4f', [i, w, h,
        job.Detections[i].Mask_Area, job.Detections[i].Score]));
    end;

  FSaved_Files := saved;

  mi := job.Find_Artifact('overlay.png');
  if mi >= 0 then
    composed := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err);
  if composed = nil then
    composed := Sam3_Compose_Preview(FSource, job, C_Sam3_Default_Compose);

  FRan := True;
  Log(Format('done: instances=%d files=%d end_to_end=%d ms',
    [FInstances, saved, FTotal_Ms]));
  FWorker_Preview := composed;
  FWorker_Done := True;
end;

procedure T325InstanceCropsForm.glResultRender(Sender: TObject);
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

procedure T325InstanceCropsForm.Timer1Timer(Sender: TObject);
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

procedure T325InstanceCropsForm.Save_Exit_Files;
var
  json: TStringList;
begin
  if FRan then
    begin
      { Relative file names only: the manifest must stay valid after the whole
        folder is copied somewhere else, and an absolute path would pin it to the
        machine that wrote it. }
      if Sam3WriteFileText(Sam3SideFile('_manifest.csv'), FCsv.Text) then
        Log('manifest saved: ' + C_Manifest_File)
      else
        Log('manifest could not be written');

      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "prompt": "%s",', [FPrompt]));
        json.Add(Format('  "safe_name": "%s",', [Safe_Name(FPrompt)]));
        json.Add(Format('  "presence": %.4f,', [FPresence]));
        json.Add(Format('  "instances": %d,', [FInstances]));
        json.Add(Format('  "saved_files": %d,', [FSaved_Files]));
        json.Add(Format('  "max_keep": %d,', [C_Max_Keep]));
        json.Add(Format('  "pad_px": %d,', [C_Pad]));
        json.Add(Format('  "crop_dir": "%s",',
          [StringReplace(FCrop_Rel, '\', '/', [rfReplaceAll])]));
        json.Add(Format('  "total_ms": %d', [FTotal_Ms]));
        json.Add('}');
        if Sam3WriteFileText(Sam3SideFile('_result.json'), json.Text) then
          Log('result saved: ' + C_Json_File)
        else
          Log('result could not be written');
      finally
        json.Free;
      end;
    end;

  if Sam3CaptureForm(Self, Sam3SideFile('_screen.png'), FDetail) then
    Log('screenshot saved: ' + C_Shot_File)
  else
    Log('screenshot failed: ' + FDetail);
  Log('=== demo _325 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
