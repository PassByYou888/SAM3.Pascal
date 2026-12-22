unit Z.Sam3.API;

{ ******************************************************************************
  Z.Sam3.API - Pascal client side of the SAM3 segmentation service.

  The service is a standalone native executable (sam3_service.exe) that hosts
  the SAM3 image model behind a LingoFuse app called "sam3_api". This unit owns
  everything that is language/transport specific:

    * the binary request layout (little endian, see Sam3_Build_* below)
    * the JSON response schema (Z.Json, the repo's cross compiler JSON layer:
      Delphi tree in Delphi, fpjson in FPC - no System.JSON, no third party)
    * text <-> bytes conversion done in unit (FPC has no TEncoding)
    * the artifact channel (service pushes PNG files through UID notify)
    * a thin, thread safe TSam3_Client wrapper around LF_Call

  It deliberately has no UI and no raster dependency: demos can use it from a
  worker thread and hand the raw bytes to Z.Sam3.Raster for display.
  ****************************************************************************** }

{$DEFINE FPC_DELPHI_MODE}
{$I Z.Define.inc}

interface

uses
  SysUtils, Classes,
  {$IFDEF MSWINDOWS}Windows,{$ENDIF}
  Z.Core, Z.PascalStrings, Z.Json, lingofuse_import;

const
  { Wire magic values, mirrored by sam3_api.hpp / sam3_service.cpp on the C++
    side. }
  C_Sam3_Magic_Text   = $53414754; { 'SAGT' }
  C_Sam3_Magic_Seg    = $53414753; { 'SAGS' }
  C_Sam3_Magic_Notify = $53414E50; { 'SANP' }
  C_Sam3_Magic_Rich   = $53414752; { 'SAGR' }

  { Prompt modes accepted by the "sam3_segment" API. }
  C_Sam3_Mode_Point = 0;
  C_Sam3_Mode_Box   = 1;

  { "sam3_rich" flags. 0 lets the service pick the default subset. }
  C_Sam3_Rich_Want_Masks    = $00000001;
  C_Sam3_Rich_Want_Semantic = $00000002;
  C_Sam3_Rich_Want_Overlay  = $00000004;
  C_Sam3_Rich_Want_Det_Png  = $00000008;
  C_Sam3_Rich_Default       = C_Sam3_Rich_Want_Masks or C_Sam3_Rich_Want_Overlay
    or C_Sam3_Rich_Want_Det_Png;

  { Session modes of "sam3_rich". }
  C_Sam3_Session_None = 0;
  C_Sam3_Session_Open = 1;
  C_Sam3_Session_Close = 2;

  { Default LingoFuse names. The service registers exactly these. }
  C_Sam3_Default_Endpoint   = '127.0.0.1:32768';
  C_Sam3_Default_App        = 'sam3_api';
  C_Sam3_Default_Notify_Api = 'sam3_notify_from_service';
  C_Sam3_Api_Text           = 'sam3_text_segment';
  C_Sam3_Api_Seg            = 'sam3_segment';
  C_Sam3_Api_Rich           = 'sam3_rich';
  C_Sam3_Api_Info           = 'sam3_info';

type
  { One detected instance. Coordinates are in source image pixels. }
  TSam3_Detection = record
    Score: Single;
    Box_XYXY: array [0 .. 3] of Single;    { prompt box, as returned by model }
    Mask_BBox: array [0 .. 3] of Integer;  { tight bbox of the binary mask }
    Mask_Area: Integer;
    Mask_Index: Integer;
  end;

  TSam3_Detections = array of TSam3_Detection;

  { A binary side product pushed by the service, e.g. "overlay.png" or
    "det_0.mask.png". Data is a complete file image, never a partial chunk. }
  TSam3_Artifact = record
    Name: string;
    Data: TBytes;
  end;

  TSam3_Artifacts = array of TSam3_Artifact;

  { One "sam3_rich" prompt: any mix of text, points (1 = positive, 0 =
    negative), boxes (cx, cy, w, h normalized to 0..1, same label rule).
    Threshold < 0 lets the service pick the per-modality default. }
  TSam3_Rich_Prompt = record
    Text: string;
    Points_XY: array of Single;          { x1,y1,x2,y2,... normalized }
    Point_Labels: array of Integer;
    Boxes_CXCYWH: array of Single;       { cx,cy,w,h normalized }
    Box_Labels: array of Integer;
    Threshold: Single;
    Max_Keep: Integer;                   { 0 = keep all }
    Want_Semantic: Boolean;
    Want_Detection_Masks: Boolean;
    Want_Overlay: Boolean;
    Want_Det_Png: Boolean;
    Session_Mode: Integer;               { 0 none, 1 open/reuse, 2 close }
    Session_ID: Integer;                 { 0 = let the service allocate }
  end;

  { Everything one inference call produced. }
  TSam3_Job = record
    Ok: Boolean;
    Task_ID: UInt64;
    Width: Integer;
    Height: Integer;
    Error_: string;
    Detections: TSam3_Detections;
    Artifacts: TSam3_Artifacts;

    { "sam3_rich" only. Presence is the model's own answer to "is this
      concept in the picture at all" (0..1, already folded into Score). }
    Presence: Single;
    Threshold: Single;
    Max_Keep: Integer;
    Session_ID: Integer;
    Cached: Boolean;
    Encode_MS: Integer;
    Infer_MS: Integer;
    Semantic_W: Integer;
    Semantic_H: Integer;
    Notify_Attempted: Integer;

    function Find_Artifact(const Name_: string): Integer;
    { Convenience: finds "det_<n>.mask.png" by the detection index. }
    function Find_Detection_Mask(Index: Integer): Integer;
    function Find_Semantic: Integer;
  end;

  { Connection state of one client instance. }
  TSam3_Client_State = (scs_Idle, scs_Preparing, scs_Ready, scs_Closed);

  { Internal slot used by the notification sink. Unit level so that the cdecl
    callback can name it without touching class private types. }
  TSam3_Artifact_Slot = record
    Task_ID: UInt64;
    Artifact: TSam3_Artifact;
  end;

  TSam3_Client = class(TObject)
  private
  FLock: TCritical;
    FApp: TAppHnd___;
    FApp_Name: string;
    FEndpoint: string;
    FNotify_Api: string;
    FState: TSam3_Client_State;
    FLast_Error: string;
    FSlots: array of TSam3_Artifact_Slot;
    procedure Lock_Artifacts(const Task_ID: UInt64; out Result_: TSam3_Artifacts);
    procedure Clear_Artifacts;
    function Extract_Artifacts(Task_ID: UInt64; Expected: Integer;
      Wait_Ms: Integer; out Result_: TSam3_Artifacts): Boolean;
    function Internal_Call(const Api_Name: string; const Payload: TBytes;
      Timeout_Ms: UInt64; out Response_: string): Boolean;
    procedure On_Artifact(const Slot: TSam3_Artifact_Slot);
  public
    constructor Create(const Endpoint_: string = C_Sam3_Default_Endpoint;
      const App_Name: string = 'sam3_client';
      const Notify_Api: string = C_Sam3_Default_Notify_Api);
    destructor Destroy; override;

    { Prepares the LingoFuse runtime, opens the client tunnel and binds the
      local notification app. Safe to call once per process lifetime. }
    function Start(out Error_: string): Boolean;
    procedure Stop;

    { Cheap status probe. Returns the raw JSON so callers can show whatever
      subset they care about (model path, busy flag, last inference time). }
    function Query_Info(out Json: string): Boolean;

    { Text prompt ("person", "red car", ...). }
    function Segment_Text(const Prompt: string; const Image_Bytes: TBytes;
      Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;

    { Point prompt: Points is "x1,y1,x2,y2,..." in pixels. }
    function Segment_Point(const Points: string; const Image_Bytes: TBytes;
      Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;

    { Box prompt: Box is "x1,y1,x2,y2" in pixels. }
    function Segment_Box(const Box: string; const Image_Bytes: TBytes;
      Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;

    { Unified prompt: text + points + boxes + negative labels in one call,
      optional semantic map, explicit threshold/top-k and an optional cached
      image session. This is the entry that exposes every model capability the
      legacy text/point/box APIs left on the table. }
    function Segment_Rich(const Prompt: TSam3_Rich_Prompt; const Image_Bytes: TBytes;
      Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;

    property State: TSam3_Client_State read FState;
    property Last_Error: string read FLast_Error;
    property Endpoint: string read FEndpoint;
    property App_Name: string read FApp_Name;
  end;

{ ----------------------------------------------------------------------------
  Library level automation hook.

  Starting the service means probing the process table, spawning an exe and
  waiting for a model to load - all of that needs Z.Sam3.Runtime, which in turn
  depends on this unit. To keep the dependency one-way, Runtime installs its
  Sam3_Boot implementation here at unit initialisation. When the hook is
  present, the first call from a client that is not connected yet will boot the
  service on its own, so application code can simply create a client and ask
  for a job.
  ---------------------------------------------------------------------------- }
type
  TSam3_Boot_Hook = function(const Client: TSam3_Client;
    const Endpoint: string; out Error_: string): Boolean;

var
  Sam3_Boot_Hook: TSam3_Boot_Hook = nil;

{ ----------------------------------------------------------------------------
  Payload builders. Exposed so that a demo can craft a request manually or
  replay a captured one without going through TSam3_Client.
  ---------------------------------------------------------------------------- }
function Sam3_Build_Text_Request(Task_ID: UInt64; const Prompt_UTF8: TBytes;
  const Image_Bytes: TBytes): TBytes;
function Sam3_Build_Seg_Request(Task_ID: UInt64; Mode: Byte; const Coords: string;
  const Image_Bytes: TBytes): TBytes;
function Sam3_Build_Rich_Request(Task_ID: UInt64; const Prompt_UTF8: TBytes;
  const Points_XY: array of Single; const Point_Labels: array of Integer;
  const Boxes_CXCYWH: array of Single; const Box_Labels: array of Integer;
  Threshold: Single; Max_Keep, Flags, Session_Mode, Session_ID: Integer;
  const Image_Bytes: TBytes): TBytes;

{ Neutral rich prompt: automatic threshold, keep everything, masks plus the
  baked overlay, semantic map off. Demos start from this and then tweak only
  the fields the user actually asked for. }
function Sam3_Default_Rich_Prompt: TSam3_Rich_Prompt;

{ Monotonic task id: process start tick plus a counter so that two calls inside
  the same millisecond stay unique. }
function Sam3_New_Task_ID: UInt64;

{ Parses one response JSON document into Job (ok flag, error text, detections). }
procedure Sam3_Parse_Response(const Json_Text: string; var Job: TSam3_Job);

implementation

var
  G_Task_Counter: UInt64 = 0;
  G_Task_Base: UInt64 = 0;
  G_Sink_Owner: TSam3_Client = nil;

{ --------------------------------------------------------------------------
  TSam3_Job
  -------------------------------------------------------------------------- }
function TSam3_Job.Find_Artifact(const Name_: string): Integer;
var
  i: Integer;
begin
  for i := 0 to Length(Artifacts) - 1 do
    if SameText(Artifacts[i].Name, Name_) then
      Exit(i);
  Result := -1;
end;

function TSam3_Job.Find_Detection_Mask(Index: Integer): Integer;
begin
  Result := Find_Artifact('det_' + IntToStr(Index) + '.mask.png');
end;

function TSam3_Job.Find_Semantic: Integer;
begin
  Result := Find_Artifact('semantic.png');
end;

{ --------------------------------------------------------------------------
  Byte helpers - the wire format is little endian on every platform we target.
  -------------------------------------------------------------------------- }
procedure Put_U32(var b: TBytes; v: Cardinal); inline;
var
  n: Integer;
begin
  n := Length(b);
  SetLength(b, n + 4);
  b[n + 0] := Byte(v);
  b[n + 1] := Byte(v shr 8);
  b[n + 2] := Byte(v shr 16);
  b[n + 3] := Byte(v shr 24);
end;

procedure Put_U64(var b: TBytes; v: UInt64); inline;
begin
  Put_U32(b, Cardinal(v and $FFFFFFFF));
  Put_U32(b, Cardinal(v shr 32));
end;

procedure Put_Raw(var b: TBytes; const src: TBytes); inline;
var
  n: Integer;
begin
  if Length(src) = 0 then
    Exit;
  n := Length(b);
  SetLength(b, n + Length(src));
  Move(src[0], b[n], Length(src));
end;

procedure Put_Four_Pad(var b: TBytes; mode: Byte); inline;
var
  pad: TBytes;
begin
  SetLength(pad, 4);
  pad[0] := mode;
  pad[1] := 0;
  pad[2] := 0;
  pad[3] := 0;
  Put_Raw(b, pad);
end;

procedure Put_F32(var b: TBytes; v: Single); inline;
var
  u: Cardinal;
begin
  Move(v, u, SizeOf(u));
  Put_U32(b, u);
end;

{ Text <-> bytes. Delphi's TEncoding does not exist in FPC, so the library does
  the conversion itself with the two routines both compilers share. }
function Utf8_Bytes(const S: string): TBytes;
var
  u: UTF8String;
begin
  u := UTF8String(S);
  Result := nil;
  SetLength(Result, Length(u));
  if Length(u) > 0 then
    Move(u[1], Result[0], Length(u));
end;

function Utf8_Text(const B: TBytes): string;
var
  u: UTF8String;
begin
  u := '';
  if Length(B) > 0 then
    begin
      SetLength(u, Length(B));
      Move(B[0], u[1], Length(B));
    end;
  Result := string(u);
end;

function Ansi_Text(const B: TBytes): string;
var
  a: AnsiString;
begin
  a := '';
  if Length(B) > 0 then
    begin
      SetLength(a, Length(B));
      Move(B[0], a[1], Length(B));
    end;
  Result := string(a);
end;

function Get_U32(p: PByte): Cardinal; inline;
begin
  Result := Cardinal(p[0]) or (Cardinal(p[1]) shl 8) or
    (Cardinal(p[2]) shl 16) or (Cardinal(p[3]) shl 24);
end;

function Get_U64(p: PByte): UInt64; inline;
begin
  Result := UInt64(Get_U32(p)) or (UInt64(Get_U32(p + 4)) shl 32);
end;

{ --------------------------------------------------------------------------
  Payload builders
  -------------------------------------------------------------------------- }
function Sam3_Build_Text_Request(Task_ID: UInt64; const Prompt_UTF8: TBytes;
  const Image_Bytes: TBytes): TBytes;
begin
  { Text layout has no mode word: magic, task id, prompt, image. }
  Result := nil;
  Put_U32(Result, C_Sam3_Magic_Text);
  Put_U64(Result, Task_ID);
  Put_U32(Result, Cardinal(Length(Prompt_UTF8)));
  Put_Raw(Result, Prompt_UTF8);
  Put_U32(Result, Cardinal(Length(Image_Bytes)));
  Put_Raw(Result, Image_Bytes);
end;

function Sam3_Build_Seg_Request(Task_ID: UInt64; Mode: Byte; const Coords: string;
  const Image_Bytes: TBytes): TBytes;
var
  coords_utf8: TBytes;
begin
  Result := nil;
  coords_utf8 := Utf8_Bytes(Coords);
  Put_U32(Result, C_Sam3_Magic_Seg);
  Put_U64(Result, Task_ID);
  Put_Four_Pad(Result, Mode);
  Put_U32(Result, Cardinal(Length(coords_utf8)));
  Put_Raw(Result, coords_utf8);
  Put_U32(Result, Cardinal(Length(Image_Bytes)));
  Put_Raw(Result, Image_Bytes);
end;

function Sam3_New_Task_ID: UInt64;
begin
  if G_Task_Base = 0 then
    G_Task_Base := UInt64(GetTickCount64);
  Inc(G_Task_Counter);
  Result := G_Task_Base + G_Task_Counter;
end;

function Sam3_Default_Rich_Prompt: TSam3_Rich_Prompt;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Threshold := -1;
  Result.Max_Keep := 0;
  Result.Want_Detection_Masks := True;
  Result.Want_Overlay := True;
  Result.Want_Det_Png := True;
  Result.Want_Semantic := False;
  Result.Session_Mode := C_Sam3_Session_None;
  Result.Session_ID := 0;
end;

function Sam3_Build_Rich_Request(Task_ID: UInt64; const Prompt_UTF8: TBytes;
  const Points_XY: array of Single; const Point_Labels: array of Integer;
  const Boxes_CXCYWH: array of Single; const Box_Labels: array of Integer;
  Threshold: Single; Max_Keep, Flags, Session_Mode, Session_ID: Integer;
  const Image_Bytes: TBytes): TBytes;
var
  i: Integer;
  point_count, box_count: Integer;
begin
  point_count := Length(Point_Labels);
  box_count := Length(Box_Labels);

  Result := nil;
  Put_U32(Result, C_Sam3_Magic_Rich);
  Put_U64(Result, Task_ID);

  Put_U32(Result, Cardinal(Length(Prompt_UTF8)));
  Put_Raw(Result, Prompt_UTF8);

  Put_U32(Result, Cardinal(point_count));
  for i := 0 to point_count - 1 do
    Put_U32(Result, Cardinal(Point_Labels[i]));
  for i := 0 to point_count * 2 - 1 do
    Put_F32(Result, Points_XY[i]);

  Put_U32(Result, Cardinal(box_count));
  for i := 0 to box_count - 1 do
    Put_U32(Result, Cardinal(Box_Labels[i]));
  for i := 0 to box_count * 4 - 1 do
    Put_F32(Result, Boxes_CXCYWH[i]);

  Put_F32(Result, Threshold);
  Put_U32(Result, Cardinal(Max_Keep));
  Put_U32(Result, Cardinal(Flags));
  Put_U32(Result, Cardinal(Session_Mode));
  Put_U32(Result, Cardinal(Session_ID));

  Put_U32(Result, Cardinal(Length(Image_Bytes)));
  Put_Raw(Result, Image_Bytes);
end;

{ --------------------------------------------------------------------------
  Response parsing. The schema is fixed and small. Per detection we read
  score, box_xyxy (4 floats), mask_area, mask_bbox (4 ints) and mask_index;
  the document also carries ok, task_id, width, height and notify_attempted.
  -------------------------------------------------------------------------- }
procedure Sam3_Parse_Response(const Json_Text: string; var Job: TSam3_Job);
var
  root: TZ_JsonObject;
  arr: TZ_JsonArray;
  item: TZ_JsonObject;
  fa: TZ_JsonArray;
  doc: TZ_JsonString;
  i, k: Integer;
begin
  Job.Ok := False;
  Job.Error_ := '';
  Job.Detections := nil;

  { Z.Json is the cross compiler JSON layer of this repo: same call on Delphi
    (its own tree) and on FPC (fpjson). Parsing stays in one place so the demo
    side never touches a JSON library directly. }
  root := TZ_JsonObject.Create();
  try
    { Json_Text is already decoded to the native string, so no UTF-8 pass. }
    doc.Text := Json_Text;
    if not root.ParseText(doc, False) then
      begin
        Job.Error_ := 'invalid JSON response';
        Exit;
      end;
    { ParseText reports "no exception", not "valid document": a structural check
      is still required. }
    if (root.Count = 0) or (not root.Exists('ok')) then
      begin
        Job.Error_ := 'response is not a JSON object';
        Exit;
      end;

    Job.Ok := root.B['ok'];
    Job.Task_ID := UInt64(root.L['task_id']);
    Job.Width := root.I['width'];
    Job.Height := root.I['height'];
    if not Job.Ok then
      Job.Error_ := root.Get_Default_S('error', 'unknown service error');

    { Rich-path telemetry. All fields are optional so the legacy APIs keep
      parsing into the same structure. }
    if root.Exists('notify_attempted') then
      Job.Notify_Attempted := root.I['notify_attempted'];
    if root.Exists('presence') then
      Job.Presence := root.F['presence'];
    if root.Exists('threshold') then
      Job.Threshold := root.F['threshold'];
    if root.Exists('max_keep') then
      Job.Max_Keep := root.I['max_keep'];
    if root.Exists('session_id') then
      Job.Session_ID := root.I['session_id'];
    if root.Exists('cached') then
      Job.Cached := root.B['cached'];
    if root.Exists('encode_ms') then
      Job.Encode_MS := root.I['encode_ms'];
    if root.Exists('infer_ms') then
      Job.Infer_MS := root.I['infer_ms'];
    if root.Exists('semantic_w') then
      Job.Semantic_W := root.I['semantic_w'];
    if root.Exists('semantic_h') then
      Job.Semantic_H := root.I['semantic_h'];

    if root.Exists('detections') then
      begin
        arr := root.A['detections'];
        SetLength(Job.Detections, arr.Count);
        for i := 0 to arr.Count - 1 do
          begin
            item := arr.O[i];
            Job.Detections[i].Score := item.F['score'];
            Job.Detections[i].Mask_Area := item.I['mask_area'];
            if item.Exists('mask_index') then
              Job.Detections[i].Mask_Index := item.I['mask_index']
            else
              Job.Detections[i].Mask_Index := i;
            if item.Exists('box_xyxy') then
              begin
                fa := item.A['box_xyxy'];
                for k := 0 to 3 do
                  if k < fa.Count then
                    Job.Detections[i].Box_XYXY[k] := fa.F[k];
              end;
            if item.Exists('mask_bbox') then
              begin
                fa := item.A['mask_bbox'];
                for k := 0 to 3 do
                  if k < fa.Count then
                    Job.Detections[i].Mask_BBox[k] := fa.I[k];
              end;
          end;
      end;
  finally
    root.Free;
  end;
end;

{ --------------------------------------------------------------------------
  TSam3_Client
  -------------------------------------------------------------------------- }
constructor TSam3_Client.Create(const Endpoint_: string; const App_Name: string;
  const Notify_Api: string);
begin
  inherited Create;
  FLock := TCritical.Create;
  FEndpoint := Endpoint_;
  FApp_Name := App_Name;
  FNotify_Api := Notify_Api;
  FState := scs_Idle;
end;

destructor TSam3_Client.Destroy;
begin
  Stop;
  FLock.Free;
  inherited Destroy;
end;

procedure TSam3_Client.On_Artifact(const Slot: TSam3_Artifact_Slot);
begin
  FLock.Enter;
  try
    SetLength(FSlots, Length(FSlots) + 1);
    FSlots[High(FSlots)] := Slot;
  finally
    FLock.Leave;
  end;
end;

{ The notification callback runs on the LingoFuse dispatch thread. It must only
  copy bytes and return: touching UI from here would race with the worker
  thread that is waiting for the call result. }
procedure Sam3_Notify_Sink(Trigger: Pointer; Input: Pointer); cdecl;
var
  buf: PByte;
  size: Int64;
  name_len, data_len: Cardinal;
  p: PByte;
  slot: TSam3_Artifact_Slot;
  name_bytes: TBytes;
begin
  if G_Sink_Owner = nil then
    Exit;
  size := LF_GetSize(Input);
  if size < 24 then
    Exit;
  buf := PByte(LF_GetBuffer(Input));
  if Get_U32(buf) <> C_Sam3_Magic_Notify then
    Exit;
  slot.Task_ID := Get_U64(buf + 4);
  name_len := Get_U32(buf + 12);
  if Int64(16) + Int64(name_len) + 4 > size then
    Exit;
  p := buf + 16;

  SetLength(name_bytes, name_len);
  if name_len > 0 then
    Move(p^, name_bytes[0], name_len);
  slot.Artifact.Name := Ansi_Text(name_bytes);

  p := p + name_len;
  data_len := Get_U32(p);
  Inc(p, 4);
  if Int64(16) + Int64(name_len) + 4 + Int64(data_len) > size then
    Exit;
  SetLength(slot.Artifact.Data, data_len);
  if data_len > 0 then
    Move(p^, slot.Artifact.Data[0], data_len);

  G_Sink_Owner.On_Artifact(slot);
end;

function TSam3_Client.Start(out Error_: string): Boolean;
var
  rc: Integer;
  saved_err, probe_resp: string;
begin
  Result := False;
  Error_ := '';
  if FState = scs_Ready then
    Exit(True);
  if FState = scs_Preparing then
    begin
      Error_ := 'client is already preparing';
      Exit;
    end;

  FState := scs_Preparing;
  FLast_Error := '';
  G_Sink_Owner := Self;

  FApp := LF_CreateApp(PAnsiChar(AnsiString(FApp_Name)), 'sam3 pascal client');
  if FApp = nil then
    begin
      FState := scs_Closed;
      Error_ := 'LF_CreateApp failed';
      FLast_Error := Error_;
      Exit;
    end;
  LF_RegisterNotify(FApp, PAnsiChar(AnsiString(FNotify_Api)), 'sam3 artifact sink',
    nil, Sam3_Notify_Sink);

  LF_ResetPrepare;
  rc := LF_PrepareClient(PAnsiChar(AnsiString(FEndpoint)), FApp);
  if rc < 0 then
    begin
      { Release the app we created so a retry (service just started) can build
        a clean client tunnel. }
      LF_FreeApp(FApp);
      FApp := nil;
      if G_Sink_Owner = Self then
        G_Sink_Owner := nil;
      FState := scs_Closed;
      Error_ := 'LF_PrepareClient rejected the endpoint: ' + FEndpoint;
      FLast_Error := Error_;
      Exit;
    end;
  rc := LF_PrepareDone;
  if rc <> 1 then
    begin
      LF_FreeApp(FApp);
      FApp := nil;
      if G_Sink_Owner = Self then
        G_Sink_Owner := nil;
      FState := scs_Closed;
      Error_ := 'LF_PrepareDone failed, service not reachable at ' + FEndpoint;
      FLast_Error := Error_;
      Exit;
    end;

  FState := scs_Ready;
  Result := True;

  { Empty probe right after the tunnel is up. It costs one round trip and it is
    what arms the service side idle checker (the checker does not exist until
    the first call arrives), so a client that connects and then keeps quiet for
    a while still gets the service shut down behind it.
    The probe is best effort: while the service is still loading the app it is
    not registered yet, and that must not look like a connection failure, hence
    the short timeout and the restored Last_Error. }
  try
    saved_err := FLast_Error;
    Internal_Call(C_Sam3_Api_Info, nil, 1500, probe_resp);
    FLast_Error := saved_err;
  except
    FLast_Error := saved_err;
  end;
end;

procedure TSam3_Client.Stop;
begin
  if FState = scs_Closed then
    Exit;
  FState := scs_Closed;
  if FApp <> nil then
    begin
      LF_Unregister(FApp, PAnsiChar(AnsiString(FNotify_Api)));
      LF_FreeApp(FApp);
      FApp := nil;
    end;
  if G_Sink_Owner = Self then
    G_Sink_Owner := nil;
  Clear_Artifacts;
end;

procedure TSam3_Client.Clear_Artifacts;
begin
  FLock.Enter;
  try
    FSlots := nil;
  finally
    FLock.Leave;
  end;
end;

procedure TSam3_Client.Lock_Artifacts(const Task_ID: UInt64; out Result_: TSam3_Artifacts);
var
  i, n: Integer;
begin
  Result_ := nil;
  FLock.Enter;
  try
    n := 0;
    for i := 0 to Length(FSlots) - 1 do
      if FSlots[i].Task_ID = Task_ID then
        Inc(n);
    SetLength(Result_, n);
    n := 0;
    for i := 0 to Length(FSlots) - 1 do
      if FSlots[i].Task_ID = Task_ID then
        begin
          Result_[n] := FSlots[i].Artifact;
          Inc(n);
        end;
  finally
    FLock.Leave;
  end;
end;

function TSam3_Client.Extract_Artifacts(Task_ID: UInt64; Expected: Integer;
  Wait_Ms: Integer; out Result_: TSam3_Artifacts): Boolean;
var
  deadline: UInt64;
  wait: Integer;
begin
  wait := Wait_Ms;
  if wait < 0 then
    wait := 0;
  deadline := GetTickCount64 + UInt64(wait);
  repeat
    Lock_Artifacts(Task_ID, Result_);
    if Length(Result_) >= Expected then
      Break;
    Sleep(15);
  until GetTickCount64 >= deadline;
  Result := (Expected = 0) or (Length(Result_) >= Expected);
end;

function TSam3_Client.Internal_Call(const Api_Name: string; const Payload: TBytes;
  Timeout_Ms: UInt64; out Response_: string): Boolean;
var
  req, resp: TDataHnd___;
  raw: TBytes;
  boot_err: string;
begin
  Result := False;
  Response_ := '';

  { Auto boot: an unconnected client asks the library to bring the service up.
    Sam3_Boot is idempotent (it reuses a running service) and serialised by a
    named mutex, so the first call is also the only place this can happen. }
  if (FState <> scs_Ready) and Assigned(Sam3_Boot_Hook) then
    begin
      Sam3_Boot_Hook(Self, FEndpoint, boot_err);
    end;

  if FState <> scs_Ready then
    begin
      FLast_Error := 'client is not connected';
      Exit;
    end;

  req := LF_CreateData(PAnsiChar(AnsiString(Api_Name)));
  if req = nil then
    begin
      FLast_Error := 'LF_CreateData failed';
      Exit;
    end;
  try
    if Length(Payload) > 0 then
      LF_WriteBuffer(req, @Payload[0], Length(Payload));
    resp := LF_Call(PAnsiChar(AnsiString(C_Sam3_Default_App)), req, Timeout_Ms);
    if resp = nil then
      begin
        FLast_Error := 'LF_Call returned no handle (timeout or service gone)';
        Exit;
      end;
    try
      SetLength(raw, LF_GetSize(resp));
      if Length(raw) > 0 then
        Move(LF_GetBuffer(resp)^, raw[0], Length(raw));
      Response_ := Utf8_Text(raw);
      Result := True;
    finally
      LF_FreeData(resp);
    end;
  finally
    LF_FreeData(req);
  end;
end;

function TSam3_Client.Query_Info(out Json: string): Boolean;
var
  payload: TBytes;
begin
  payload := nil;
  Result := Internal_Call(C_Sam3_Api_Info, payload, 5000, Json);
  if not Result then
    Json := '';
end;

function TSam3_Client.Segment_Text(const Prompt: string; const Image_Bytes: TBytes;
  Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;
var
  task_id: UInt64;
  payload: TBytes;
  json: string;
begin
  FillChar(Job, SizeOf(Job), 0);
  Job.Detections := nil;
  Job.Artifacts := nil;

  Clear_Artifacts;
  task_id := Sam3_New_Task_ID;
  payload := Sam3_Build_Text_Request(task_id, Utf8_Bytes(Prompt), Image_Bytes);
  Result := Internal_Call(C_Sam3_Api_Text, payload, Timeout_Ms, json);
  if not Result then
    begin
      Job.Error_ := FLast_Error;
      Exit;
    end;
  Sam3_Parse_Response(json, Job);
  if Job.Ok then
    Extract_Artifacts(task_id, 1 + Length(Job.Detections), Artifact_Wait_Ms, Job.Artifacts);
end;

function TSam3_Client.Segment_Point(const Points: string; const Image_Bytes: TBytes;
  Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;
var
  task_id: UInt64;
  payload: TBytes;
  json: string;
begin
  FillChar(Job, SizeOf(Job), 0);
  Job.Detections := nil;
  Job.Artifacts := nil;

  Clear_Artifacts;
  task_id := Sam3_New_Task_ID;
  payload := Sam3_Build_Seg_Request(task_id, C_Sam3_Mode_Point, Points, Image_Bytes);
  Result := Internal_Call(C_Sam3_Api_Seg, payload, Timeout_Ms, json);
  if not Result then
    begin
      Job.Error_ := FLast_Error;
      Exit;
    end;
  Sam3_Parse_Response(json, Job);
  if Job.Ok then
    Extract_Artifacts(task_id, 1 + Length(Job.Detections), Artifact_Wait_Ms, Job.Artifacts);
end;

function TSam3_Client.Segment_Box(const Box: string; const Image_Bytes: TBytes;
  Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer; out Job: TSam3_Job): Boolean;
var
  task_id: UInt64;
  payload: TBytes;
  json: string;
begin
  FillChar(Job, SizeOf(Job), 0);
  Job.Detections := nil;
  Job.Artifacts := nil;

  Clear_Artifacts;
  task_id := Sam3_New_Task_ID;
  payload := Sam3_Build_Seg_Request(task_id, C_Sam3_Mode_Box, Box, Image_Bytes);
  Result := Internal_Call(C_Sam3_Api_Seg, payload, Timeout_Ms, json);
  if not Result then
    begin
      Job.Error_ := FLast_Error;
      Exit;
    end;
  Sam3_Parse_Response(json, Job);
  if Job.Ok then
    Extract_Artifacts(task_id, 1 + Length(Job.Detections), Artifact_Wait_Ms, Job.Artifacts);
end;

function TSam3_Client.Segment_Rich(const Prompt: TSam3_Rich_Prompt;
  const Image_Bytes: TBytes; Timeout_Ms: UInt64; Artifact_Wait_Ms: Integer;
  out Job: TSam3_Job): Boolean;
var
  task_id: UInt64;
  payload: TBytes;
  json: string;
  flags, expected: Integer;
begin
  FillChar(Job, SizeOf(Job), 0);
  Job.Detections := nil;
  Job.Artifacts := nil;
  Job.Threshold := Prompt.Threshold;
  Job.Session_ID := Prompt.Session_ID;
  Job.Max_Keep := Prompt.Max_Keep;

  flags := 0;
  if Prompt.Want_Detection_Masks then
    flags := flags or C_Sam3_Rich_Want_Masks;
  if Prompt.Want_Semantic then
    flags := flags or C_Sam3_Rich_Want_Semantic;
  if Prompt.Want_Overlay then
    flags := flags or C_Sam3_Rich_Want_Overlay;
  if Prompt.Want_Det_Png then
    flags := flags or C_Sam3_Rich_Want_Det_Png;

  Clear_Artifacts;
  task_id := Sam3_New_Task_ID;
  payload := Sam3_Build_Rich_Request(task_id, Utf8_Bytes(Prompt.Text),
    Prompt.Points_XY, Prompt.Point_Labels,
    Prompt.Boxes_CXCYWH, Prompt.Box_Labels,
    Prompt.Threshold, Prompt.Max_Keep, flags,
    Prompt.Session_Mode, Prompt.Session_ID, Image_Bytes);
  Result := Internal_Call(C_Sam3_Api_Rich, payload, Timeout_Ms, json);
  if not Result then
    begin
      Job.Error_ := FLast_Error;
      Exit;
    end;
  Sam3_Parse_Response(json, Job);
  if Job.Ok then
    begin
      { notify_attempted is the exact number of artifacts the service pushed,
        so it beats guessing 1 + detections (close-only answers have none). }
      expected := Job.Notify_Attempted;
      if expected <= 0 then
        expected := 1 + Length(Job.Detections);
      if expected > 0 then
        Extract_Artifacts(task_id, expected, Artifact_Wait_Ms, Job.Artifacts);
    end;
end;

initialization
  G_Task_Base := 0;
  G_Task_Counter := 0;

end.
