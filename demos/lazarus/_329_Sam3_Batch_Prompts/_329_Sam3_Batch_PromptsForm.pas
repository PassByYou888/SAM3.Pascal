unit _329_Sam3_Batch_PromptsForm;

{ Demo 329 - a prompt list in, a labelled batch out (LCL port).

  What the user sees
    A contact sheet: every prompt's returned overlay scaled into one cell, laid out
    two per row, separated by thin rules.  Plus a table with one row per prompt:
    presence, instance count, best score, mask area, share of the frame, whether
    the visual encoding was cached, and the wall time.

  What the port changed, and why
    * the FMX demo always built a fixed 2x2 sheet although the list may hold up to
      eight prompts: prompts 5..8 were painted outside the sheet and lost.  The grid
      now grows rows to fit the list (still two columns), so the picture always
      shows what the table reports
    * the session is closed when the batch ends.  The FMX demo opened a session and
      never closed it, so the service kept the encoder cached until it exited;
      closing is one cheap call and it makes the next demo start clean
    * the time of a request is measured per item with GetTickCount64 rather than
      TStopwatch (not in FPC), and the total is measured around the whole loop, so
      "sum of items" and "total" are visibly two different numbers
    * column layout is done with explicit padding instead of "%-12s": the padding
      helpers keep the columns aligned whatever the prompt length, and they cannot
      raise the formatting exception a stray width would
    * the dimmed photo cell that fills in for a prompt with no overlay, and the
      overlay cell itself, both come from PixelRed/Green/Blue, not bit math
    * Sam3_Boot -> Sam3BootOrLaunch, so one exe copied anywhere can start the
      service itself

  Files written are listed in the .lpr header; every one of them lives beside the
  exe, and the per prompt pictures live in the _329_batch sub folder of that same
  folder. }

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
  C_Demo_Prefix   = '_329_Sam3_Batch_Prompts';
  C_Log_File      = '_329_Sam3_Batch_Prompts_run.log';
  C_Shot_File     = '_329_Sam3_Batch_Prompts_screen.png';
  C_Json_File     = '_329_Sam3_Batch_Prompts_result.json';
  C_Csv_File      = '_329_Sam3_Batch_Prompts_summary.csv';
  C_Sheet_File    = '_329_Sam3_Batch_Prompts_contact_sheet.png';
  C_Out_Subdir    = '_329_batch';
  C_Max_Prompts   = 8;
  C_Sheet_Cols    = 2;
  C_Infer_Timeout = 300000;
  C_Artifact_Wait = 6000;

type
  { One row of the batch: everything the table and the CSV need, collected while
    the worker runs so the UI thread never touches the job object. }
  TBatch_Item = record
    Text: string;
    Presence: Single;
    Count: Integer;
    Best: Single;
    Mask_Px: Int64;
    Ms: Int64;
    Cached: Boolean;
    Ok: Boolean;
    Note_: string;
  end;

  T329BatchPromptsForm = class(TForm)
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
    FPrompts: TStringList;
    FItems: array of TBatch_Item;
    FTotal_Ms: Int64;
    FSid: Integer;
    FSession_Closed: Boolean;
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
    FOut_Dir: string;
    procedure Log(const S: string);
    procedure Set_Status(const S: string);
    procedure Load_Source_Image;
    procedure Parse_Prompts;
    procedure Start_Boot_Worker;
    procedure Boot_Worker;
    procedure Start_Run;
    procedure Batch_Worker;
    procedure Close_Session;
    procedure Show_Intro;
    procedure Show_Table;
    procedure Save_Exit_Files;
  public
  end;

var
  Sam3BatchPromptsForm: T329BatchPromptsForm;

implementation

{$R *.lfm}

function Str_Bool(V: Boolean): string;
begin
  if V then
    Result := 'true'
  else
    Result := 'false';
end;

{ Right pad for the text columns and left pad for the numeric ones.  Doing this by
  hand instead of with "%-12s" keeps the table readable for any prompt length and
  cannot raise the formatting exception a wrong width specifier would. }
function Pad_R(const S: string; N: Integer): string;
begin
  Result := S;
  while Length(Result) < N do
    Result := Result + ' ';
end;

function Pad_L(const S: string; N: Integer): string;
begin
  Result := S;
  while Length(Result) < N do
    Result := ' ' + Result;
end;

{ Only [A-Za-z0-9_-] survives; spaces become underscores.  The prompt goes into a
  file name, and a name that depends on the locale's idea of a letter is a name
  that breaks on the next machine. }
function Safe_Name(const S: string): string;
var
  i: Integer;
  c: Char;
begin
  Result := '';
  for i := 1 to Length(S) do
    begin
      c := S[i];
      if (c in ['a'..'z', 'A'..'Z', '0'..'9', '-', '_']) then
        Result := Result + c
      else if c = ' ' then
        Result := Result + '_';
    end;
  if Result = '' then
    Result := 'prompt';
end;

procedure T329BatchPromptsForm.Log(const S: string);
begin
  FLog.Note(S);
end;

procedure T329BatchPromptsForm.Set_Status(const S: string);
begin
  lblStatus.Caption := S;
end;

procedure T329BatchPromptsForm.Show_Intro;
begin
  memoIntro.Lines.BeginUpdate;
  try
    memoIntro.Lines.Clear;
    memoIntro.Lines.Add('这个演示做什么：一次跑一批提示词（默认 person|hair|water|lamp），每个词各自出叠加图、掩膜、汇总行。');
    memoIntro.Lines.Add('操作路径：在「提示词表」里用竖线或逗号分隔多个概念 → 点【开始批处理】→ 拼图 + summary.csv 逐词给 presence / 实例 / 最高分 / 掩膜像素 / 耗时。');
    memoIntro.Lines.Add('为什么要看：单条 demo 只证明接口通；批处理才证明服务能长时间活着、单个词失败不影响其他词。');
    memoIntro.Lines.Add('会话复用：只有第一个词付视觉编码的钱，后面的词命中缓存，耗时掉到 1/3 左右；批处理结束会主动关会话。');
    memoIntro.Lines.Add('怎么看：拼图是每张叠加图缩到格子里拼起来的（两列，行数按词数长），表格给 presence / 实例 / 最高分 / 掩膜像素 / 耗时。');
    memoIntro.Lines.Add('产物：contact_sheet.png 拼图 + _329_batch\<词>_overlay.png 与 _mask.png + summary.csv + 结果 JSON。');
  finally
    memoIntro.Lines.EndUpdate;
  end;
end;

procedure T329BatchPromptsForm.Show_Table;
var
  total_px: Int64;
  i, done: Integer;
  rows: TStringList;
  s: string;
begin
  if FSource = nil then
    Exit;
  total_px := Int64(FSource.Width) * Int64(FSource.Height);
  if total_px <= 0 then
    total_px := 1;

  rows := TStringList.Create;
  try
    rows.LineBreak := #13#10;
    if not FRan then
      rows.Add('本次没有跑出结果（服务未就绪或出错），详见下方日志。')
    else
      begin
        done := 0;
        for i := 0 to High(FItems) do
          if FItems[i].Ok then
            Inc(done);
        rows.Add(Format('批处理 %d 个提示词，成功 %d 个，总耗时 %d ms（会话号 %d）',
          [Length(FItems), done, FTotal_Ms, FSid]));
        rows.Add('');
        rows.Add(Pad_R('提示词', 14) + Pad_L('presence', 10) + Pad_L('实例', 6) +
          Pad_L('最高分', 9) + Pad_L('掩膜 px', 10) + Pad_L('占画面', 9) +
          Pad_L('缓存', 6) + Pad_L('耗时', 10));
        for i := 0 to High(FItems) do
          if FItems[i].Ok then
            rows.Add(Pad_R(FItems[i].Text, 14) +
              Pad_L(Format('%.4f', [FItems[i].Presence]), 10) +
              Pad_L(IntToStr(FItems[i].Count), 6) +
              Pad_L(Format('%.4f', [FItems[i].Best]), 9) +
              Pad_L(IntToStr(FItems[i].Mask_Px), 10) +
              Pad_L(Format('%.2f%%', [FItems[i].Mask_Px * 100.0 / total_px]), 9) +
              Pad_L(Str_Bool(FItems[i].Cached), 6) +
              Pad_L(IntToStr(FItems[i].Ms) + ' ms', 10))
          else
            rows.Add(Pad_R(FItems[i].Text, 14) + '---- 未出结果: ' + FItems[i].Note_);
        rows.Add('');
        rows.Add('读法：presence 低的词（比如画面里没有 lamp）会给出 0 实例，这不是失败，是模型在说「没有」；');
        rows.Add('同一张图换个词不用重新编码，所以后几个词的耗时只有第一个词的 1/3 左右。');
      end;

    memoIntro.Lines.BeginUpdate;
    try
      memoIntro.Lines.Clear;
      memoIntro.Lines.AddStrings(rows);
    finally
      memoIntro.Lines.EndUpdate;
    end;
    for i := 0 to rows.Count - 1 do
      begin
        s := rows[i];
        if s <> '' then
          Log('table: ' + s);
      end;
  finally
    rows.Free;
  end;
end;

procedure T329BatchPromptsForm.Parse_Prompts;
var
  raw: string;
  i: Integer;
  c: Char;
  cur: string;

  procedure Flush;
  begin
    cur := Trim(cur);
    if (cur <> '') and (FPrompts.Count < C_Max_Prompts) then
      FPrompts.Add(cur);
    cur := '';
  end;

begin
  FPrompts.Clear;
  raw := Trim(edWords.Text);
  cur := '';
  for i := 1 to Length(raw) do
    begin
      c := raw[i];
      if c in ['|', ',', ';', #13, #10] then
        Flush
      else
        cur := cur + c;
    end;
  Flush;
  if FPrompts.Count = 0 then
    FPrompts.Add('person');
  if FPrompts.Count > C_Max_Prompts then
    Log(Format('prompt list cut to %d entries', [C_Max_Prompts]));
end;

procedure T329BatchPromptsForm.FormCreate(Sender: TObject);
var
  list_arg: string;
begin
  FLog := TSam3PortLog.Create(Sam3SideFile('_run.log'));
  FLog.Note('=== demo _329  SAM3 batch prompts ===');

  FPrompts := TStringList.Create;
  FOut_Dir := Sam3ExeDir + C_Out_Subdir + PathDelim;

  FAuto := HasCmd('auto');
  list_arg := CmdValue('auto', 'person|hair|water|lamp');
  edWords.Text := list_arg;

  FRan := False;
  FTotal_Ms := 0;
  FSid := 0;
  FSession_Closed := False;
  SetLength(FItems, 0);

  FBackdrop := NewRaster();
  FBackdrop.SetSize(128, 128, RColor(24, 24, 28));
  FillBlackGrayBackgroundTexture(FBackdrop, 16);

  FClient := TSam3_Client.Create(Sam3_Endpoint, '_329_batch_client');
  glResult.OnRender := @glResultRender;

  Show_Intro;
  Log('role        : run a list of prompts on one session, label every item');
  Log('exe dir     : ' + Sam3ExeDir);
  Log('endpoint    : ' + Sam3_Endpoint);
  Log('prompt list : ' + edWords.Text);
  Log(Format('limits      : %d prompts, %d sheet columns', [C_Max_Prompts, C_Sheet_Cols]));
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

procedure T329BatchPromptsForm.FormClose(Sender: TObject;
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
  FreeAndNil(FPrompts);

  FLog.CloseFile;
  FreeAndNil(FLog);
end;

procedure T329BatchPromptsForm.Load_Source_Image;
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

procedure T329BatchPromptsForm.Start_Boot_Worker;
begin
  if FBoot_Started then
    Exit;
  FBoot_Started := True;
  Set_Status('正在连接 SAM3 服务...');
  TCompute.RunM_NP(@Boot_Worker);
end;

procedure T329BatchPromptsForm.Boot_Worker;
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

procedure T329BatchPromptsForm.btnRunClick(Sender: TObject);
begin
  Start_Run;
end;

procedure T329BatchPromptsForm.Start_Run;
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

  Parse_Prompts;
  if FPrompts.Count = 0 then
    begin
      Set_Status('至少填一个提示词');
      Exit;
    end;

  FRequest_Image := Sam3ReadFileBytes(Sam3SideFile('_data.jpg'));
  if Length(FRequest_Image) = 0 then
    begin
      Log('reading the source image returned nothing');
      Set_Status('读取素材图失败');
      Exit;
    end;

  if not DirectoryExists(FOut_Dir) then
    if not ForceDirectories(FOut_Dir) then
      Log('could not create ' + C_Out_Subdir + ', the overlays will not be saved');

  FBusy := True;
  FWorker_Done := False;
  FApplied := False;
  FRan := False;
  FSid := 0;
  FSession_Closed := False;
  Set_Status(Format('正在批处理 %d 个提示词...', [FPrompts.Count]));
  Log(Format('request: %d prompt(s) -> %s', [FPrompts.Count, FPrompts.DelimitedText]));
  TCompute.RunM_NP(@Batch_Worker);
end;

{ Ends the session the batch opened.  A closed session drops the cached encoder
  inside the service, which is the difference between "the next demo is fast" and
  "the next demo inherits whatever this one left behind". }
procedure T329BatchPromptsForm.Close_Session;
var
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
begin
  FSession_Closed := False;
  if FSid = 0 then
    begin
      Log('session close: skipped, the service never assigned an id');
      Exit;
    end;
  p := Sam3_Default_Rich_Prompt;
  p.Text := 'close';
  p.Threshold := -1;
  p.Max_Keep := 1;
  p.Want_Semantic := False;
  p.Want_Detection_Masks := False;
  p.Want_Det_Png := False;
  p.Want_Overlay := False;
  p.Session_Mode := C_Sam3_Session_Close;
  p.Session_ID := FSid;
  Log('session close: requesting id=' + IntToStr(FSid));
  if FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout, C_Artifact_Wait,
    job) and job.Ok then
    begin
      FSession_Closed := True;
      Log(Format('session close: ok id=%d (no inference was run)', [FSid]));
    end
  else
    Log('session close: failed (the batch result is unaffected): ' + FClient.Last_Error);
end;

{ The batch itself.  Runs on a worker thread: the service call blocks for tens of
  seconds per prompt, and the UI must keep repainting the log meanwhile.

  Item failures are per prompt by design - a prompt that finds nothing still has a
  row, and the loop continues.  Only the loop end and the sheet are global. }
procedure T329BatchPromptsForm.Batch_Worker;
var
  i, mi, x, y, cx, cy, sx, sy: Integer;
  p: TSam3_Rich_Prompt;
  job: TSam3_Job;
  t_item, t_all: UInt64;
  ok: Boolean;
  err: string;
  mask, overlay, sheet: TMRaster;
  cell_w, cell_h, rows: Integer;
  sheet_saved: Boolean;
begin
  err := '';
  t_all := GetTickCount64;

  SetLength(FItems, FPrompts.Count);
  for i := 0 to FPrompts.Count - 1 do
    begin
      FItems[i].Text := FPrompts[i];
      FItems[i].Presence := 0;
      FItems[i].Count := 0;
      FItems[i].Best := 0;
      FItems[i].Mask_Px := 0;
      FItems[i].Ms := 0;
      FItems[i].Cached := False;
      FItems[i].Ok := False;
      FItems[i].Note_ := '';
    end;

  { The sheet is the size of the source picture; the number of rows follows the
    number of prompts, so a five prompt batch no longer paints the fifth cell off
    the edge of a fixed 2x2 grid. }
  rows := (FPrompts.Count + C_Sheet_Cols - 1) div C_Sheet_Cols;
  if rows < 1 then
    rows := 1;
  cell_w := FSource.Width div C_Sheet_Cols;
  cell_h := FSource.Height div rows;
  if cell_w < 1 then
    cell_w := 1;
  if cell_h < 1 then
    cell_h := 1;

  sheet := NewRaster();
  sheet.SetSize(FSource.Width, FSource.Height, RColor(16, 16, 20));
  Log(Format('sheet: %dx%d, %d cell(s) of %dx%d',
    [sheet.Width, sheet.Height, FPrompts.Count, cell_w, cell_h]));

  for i := 0 to FPrompts.Count - 1 do
    begin
      p := Sam3_Default_Rich_Prompt;
      p.Text := FItems[i].Text;
      p.Threshold := -1;
      p.Max_Keep := 1;
      p.Want_Semantic := False;
      p.Want_Detection_Masks := True;
      p.Want_Det_Png := True;
      p.Want_Overlay := True;
      p.Session_Mode := C_Sam3_Session_Open;
      p.Session_ID := FSid;

      t_item := GetTickCount64;
      ok := FClient.Segment_Rich(p, FRequest_Image, C_Infer_Timeout,
        C_Artifact_Wait, job);
      FItems[i].Ms := Int64(GetTickCount64 - t_item);

      if (not ok) or (not job.Ok) then
        begin
          if ok then
            FItems[i].Note_ := job.Error_
          else
            FItems[i].Note_ := FClient.Last_Error;
          Log(Format('[%d/%d] %s failed: %s', [i + 1, FPrompts.Count,
            FItems[i].Text, FItems[i].Note_]));
          Continue;
        end;

      if job.Session_ID <> 0 then
        FSid := job.Session_ID;
      FItems[i].Ok := True;
      FItems[i].Presence := job.Presence;
      FItems[i].Count := Length(job.Detections);
      FItems[i].Cached := job.Cached;
      if FItems[i].Count > 0 then
        begin
          FItems[i].Best := job.Detections[0].Score;
          FItems[i].Mask_Px := job.Detections[0].Mask_Area;
        end;

      { Mask file. }
      mi := job.Find_Detection_Mask(0);
      if mi >= 0 then
        mask := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err)
      else
        mask := nil;
      if mask <> nil then
        begin
          try
            mask.SaveToPNGFile(FOut_Dir + Safe_Name(FItems[i].Text) + '_mask.png');
          except
            on e: Exception do
              Log('saving the mask failed: ' + e.Message);
          end;
          DisposeObject([mask]);
        end
      else
        Log(Format('[%d/%d] %s: no mask pushed', [i + 1, FPrompts.Count,
          FItems[i].Text]));

      { Overlay file and its cell in the sheet. }
      mi := job.Find_Artifact('overlay.png');
      if mi >= 0 then
        overlay := Sam3_Raster_From_Bytes(job.Artifacts[mi].Data, err)
      else
        overlay := nil;

      cx := (i mod C_Sheet_Cols) * cell_w;
      cy := (i div C_Sheet_Cols) * cell_h;

      if overlay <> nil then
        begin
          try
            overlay.SaveToPNGFile(FOut_Dir + Safe_Name(FItems[i].Text) + '_overlay.png');
          except
            on e: Exception do
              Log('saving the overlay failed: ' + e.Message);
          end;
          for y := 0 to cell_h - 1 do
            begin
              sy := y * overlay.Height div cell_h;
              if sy > overlay.Height - 1 then
                sy := overlay.Height - 1;
              for x := 0 to cell_w - 1 do
                begin
                  sx := x * overlay.Width div cell_w;
                  if sx > overlay.Width - 1 then
                    sx := overlay.Width - 1;
                  sheet.PixelDirect[cx + x, cy + y] := overlay.PixelDirect[sx, sy];
                end;
            end;
          DisposeObject([overlay]);
        end
      else
        begin
          { No overlay for this prompt: dim the photo instead, so the cell says
            "this prompt returned nothing" without leaving a hole. }
          for y := 0 to cell_h - 1 do
            for x := 0 to cell_w - 1 do
              sheet.PixelDirect[cx + x, cy + y] := RColor(
                FSource.PixelRed[x * FSource.Width div cell_w,
                  y * FSource.Height div cell_h] div 3,
                FSource.PixelGreen[x * FSource.Width div cell_w,
                  y * FSource.Height div cell_h] div 3,
                FSource.PixelBlue[x * FSource.Width div cell_w,
                  y * FSource.Height div cell_h] div 3, 255);
        end;

      Log(Format('[%d/%d] %s: presence %.4f, instances %d, mask %d px, %d ms, cached=%s',
        [i + 1, FPrompts.Count, FItems[i].Text, FItems[i].Presence,
         FItems[i].Count, FItems[i].Mask_Px, FItems[i].Ms,
         Str_Bool(FItems[i].Cached)]));
    end;

  { Close the session before building the sheet: the service work is over, and a
    failure here must not cost the pictures. }
  Close_Session;

  FTotal_Ms := Int64(GetTickCount64 - t_all);

  { Rules between the cells. }
  for i := 1 to rows - 1 do
    for y := i * cell_h - 1 to i * cell_h do
      if (y >= 0) and (y < sheet.Height) then
        for x := 0 to sheet.Width - 1 do
          sheet.PixelDirect[x, y] := RColor(60, 60, 70, 255);
  for i := 1 to C_Sheet_Cols - 1 do
    for x := i * cell_w - 1 to i * cell_w do
      if (x >= 0) and (x < sheet.Width) then
        for y := 0 to sheet.Height - 1 do
          sheet.PixelDirect[x, y] := RColor(60, 60, 70, 255);

  sheet_saved := True;
  try
    sheet.SaveToPNGFile(Sam3SideFile('_contact_sheet.png'));
  except
    on e: Exception do
      begin
        sheet_saved := False;
        Log('saving the contact sheet failed: ' + e.Message);
      end;
  end;
  if sheet_saved then
    Log('contact sheet saved: ' + C_Sheet_File);

  Log(Format('done: %d prompt(s), total %d ms', [FPrompts.Count, FTotal_Ms]));
  FRan := True;
  FWorker_Preview := sheet;
  FWorker_Done := True;
end;

procedure T329BatchPromptsForm.glResultRender(Sender: TObject);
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

procedure T329BatchPromptsForm.Timer1Timer(Sender: TObject);
var
  done, k: Integer;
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
      Set_Status('服务就绪 - 待批处理');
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
      done := 0;
      for k := 0 to High(FItems) do
        if FItems[k].Ok then
          Inc(done);
      Set_Status(Format('完成：%d/%d 个词出结果，总计 %d ms', [done,
        Length(FItems), FTotal_Ms]));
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

procedure T329BatchPromptsForm.Save_Exit_Files;
var
  csv, json: TStringList;
  i, done: Integer;
  total_px: Int64;
begin
  if FRan then
    begin
      total_px := 1;
      if FSource <> nil then
        total_px := Int64(FSource.Width) * Int64(FSource.Height);

      csv := TStringList.Create;
      try
        csv.LineBreak := #13#10;
        csv.Add('prompt,presence,instances,best_score,mask_px,area_pct,cached,ms,ok,note');
        for i := 0 to High(FItems) do
          csv.Add(Format('%s,%.4f,%d,%.4f,%d,%.2f,%s,%d,%s,%s',
            [FItems[i].Text, FItems[i].Presence, FItems[i].Count, FItems[i].Best,
             FItems[i].Mask_Px, FItems[i].Mask_Px * 100.0 / total_px,
             Str_Bool(FItems[i].Cached), FItems[i].Ms,
             Str_Bool(FItems[i].Ok), FItems[i].Note_]));
        if Sam3WriteFileText(Sam3SideFile('_summary.csv'), csv.Text) then
          Log('summary saved: ' + C_Csv_File)
        else
          Log('the summary could not be written');
      finally
        csv.Free;
      end;

      done := 0;
      for i := 0 to High(FItems) do
        if FItems[i].Ok then
          Inc(done);

      json := TStringList.Create;
      try
        json.LineBreak := #13#10;
        json.Add('{');
        json.Add(Format('  "demo": "%s",', [C_Demo_Prefix]));
        json.Add(Format('  "source": "%s",', [C_Demo_Prefix + '_data.jpg']));
        json.Add(Format('  "session_id": %d,', [FSid]));
        json.Add(Format('  "session_closed": %s,', [Str_Bool(FSession_Closed)]));
        json.Add(Format('  "prompts": %d,', [Length(FItems)]));
        json.Add(Format('  "succeeded": %d,', [done]));
        json.Add(Format('  "total_ms": %d,', [FTotal_Ms]));
        json.Add('  "items": [');
        for i := 0 to High(FItems) do
          begin
            if i < High(FItems) then
              json.Add(Format('    {"prompt": "%s", "presence": %.4f, "instances": %d, ' +
                '"best_score": %.4f, "mask_px": %d, "cached": %s, "ms": %d, "ok": %s},',
                [FItems[i].Text, FItems[i].Presence, FItems[i].Count,
                 FItems[i].Best, FItems[i].Mask_Px, Str_Bool(FItems[i].Cached),
                 FItems[i].Ms, Str_Bool(FItems[i].Ok)]))
            else
              json.Add(Format('    {"prompt": "%s", "presence": %.4f, "instances": %d, ' +
                '"best_score": %.4f, "mask_px": %d, "cached": %s, "ms": %d, "ok": %s}',
                [FItems[i].Text, FItems[i].Presence, FItems[i].Count,
                 FItems[i].Best, FItems[i].Mask_Px, Str_Bool(FItems[i].Cached),
                 FItems[i].Ms, Str_Bool(FItems[i].Ok)]));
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
  Log('=== demo _329 done ===');
end;

initialization
  if Classes.GetClass('TDrawEngine_OpenGL') = nil then
    Classes.RegisterClass(TDrawEngine_OpenGL);

end.
