unit Sam3Port.Audit;

{ ******************************************************************************
  Sam3Port.Audit - machine checked UI review for the SAM3 demo port.

  Why this unit exists
  --------------------
  The porting rules say the UI has to be looked at: no overlapping widgets, no
  clipped captions, nothing below twelve points, and children must follow a form
  resize (the anchor rule).  Looking at a screenshot answers that only when the
  screenshot can be read, and during this batch the image channel was down
  (`RESOURCE_UPLOAD_UNKNOWN_ERROR` on every freshly written PNG/JPG while older
  files still loaded).  A demo that measures its own window is both a fallback
  and a stronger check: it is reproducible, it names the offending control, and
  it runs on every automatic demo run instead of only when somebody looks.

  What is checked
  ---------------
  * every visible control: class, name, bounds, anchors, effective font size and
    the caption it shows, one line each, so a log explains the layout;
  * font below 12 pt on anything that shows text;
  * a caption wider than the control that has to show it (horizontal clipping);
  * caption line count times line height taller than the control (vertical
    clipping), which is what a multi line TLabel does when it is too short;
  * two siblings whose rectangles intersect, which is how a status label ends up
    painted underneath a button;
  * a control that extends outside its parent's client area;
  * after a resize: every child that carries akRight / akBottom has to move or
    grow, otherwise the anchor was never set and the window looks broken the
    moment a human drags its corner.

  The output goes through TSam3PortLog, so the lines land in the same
  "<exe>_run.log" as the rest of the run and the file stays the single evidence
  source for a demo.
  ****************************************************************************** }

{$mode objfpc}{$H+}
{$CODEPAGE UTF8}

interface

uses
  SysUtils, Classes, Controls, Forms, Graphics, StdCtrls, ExtCtrls, Buttons,
  ComCtrls, Sam3Port.Kit;

const
  { The porting rules require twelve points; LCL reports points, not pixels. }
  C_AuditMinPt = 12;

type
  { One collected control plus the numbers the checks need. }
  TAuditItem = class
  public
    Ctl: TControl;
    Path: string;
    Text: string;
    FontPt: Integer;
    FontPx: Integer;
    { Bounds captured before the resize passes, so the resize check can compare
      actual movement against the movement the anchors promise. }
    L0, T0, W0, H0: Integer;
    BaseWarned: Boolean;
  end;

{ Logs the whole window and every warning it can prove. Safe to call more than
  once; the caller decides when (the demos call it on the first timer tick, so
  the layout is final and the audit is in the log before any inference). }
procedure Sam3AuditLayout(AForm: TForm; const ATag: string; ALog: TSam3PortLog);

{ Resizes the form twice (smaller, then larger) and logs how each child reacted,
  then restores the original size. This is the automated half of "drag the
  corner and watch the panes". }
procedure Sam3AuditResize(AForm: TForm; const ATag: string; ALog: TSam3PortLog);

implementation

type
  TAuditList = class(TList)
  private
    function GetItem(AIndex: Integer): TAuditItem;
  public
    destructor Destroy; override;
    property Items[AIndex: Integer]: TAuditItem read GetItem; default;
  end;

destructor TAuditList.Destroy;
var
  i: Integer;
begin
  for i := 0 to Count - 1 do
    TAuditItem(Self.Items[i]).Free;
  inherited Destroy;
end;

function TAuditList.GetItem(AIndex: Integer): TAuditItem;
begin
  Result := TAuditItem(inherited Items[AIndex]);
end;

{ The size a human sees: an unset Font.Size inherits from the parent, so walk up
  until somebody states a number. 0 means "nothing in the chain says", which the
  caller reports as inherited. }
function EffectiveFontPt(C: TControl): Integer;
var
  P: TControl;
begin
  P := C;
  while P <> nil do
  begin
    if P.Font.Size <> 0 then
      Exit(P.Font.Size);
    P := P.Parent;
  end;
  Result := 0;
end;

{ Caption of anything that shows text to a human. Empty for pure containers. }
function ControlText(C: TControl): string;
begin
  Result := '';
  if C is TCustomLabel then
    Result := TCustomLabel(C).Caption
  else if C is TButton then
    Result := TButton(C).Caption
  else if C is TCheckBox then
    Result := TCheckBox(C).Caption
  else if C is TRadioButton then
    Result := TRadioButton(C).Caption
  else if C is TGroupBox then
    Result := TGroupBox(C).Caption
  else if C is TCustomMemo then
    { A memo's caption is its first line: enough to identify the pane. }
    Result := TCustomMemo(C).Lines.Text
  else if C is TPanel then
    Result := '';
end;

function PathOf(C: TControl): string;
begin
  Result := C.Name;
  while C.Parent <> nil do
  begin
    C := C.Parent;
    Result := C.Name + '/' + Result;
  end;
end;

procedure Collect(ACtl: TControl; AList: TAuditList);
var
  i: Integer;
  it: TAuditItem;
  wc: TWinControl;
begin
  if ACtl = nil then
    Exit;
  it := TAuditItem.Create;
  it.Ctl := ACtl;
  it.Path := PathOf(ACtl);
  it.Text := ControlText(ACtl);
  it.FontPt := EffectiveFontPt(ACtl);
  it.FontPx := ACtl.Font.Height;
  if it.FontPx = 0 then
    it.FontPx := -Round(it.FontPt * 96 / 72);
  AList.Add(it);

  if ACtl is TWinControl then
  begin
    wc := TWinControl(ACtl);
    for i := 0 to wc.ControlCount - 1 do
      Collect(wc.Controls[i], AList);
  end;
end;

{ Width of one caption line in the control's own font, measured on a throwaway
  bitmap so no handle of the real control is disturbed. Multi line captions are
  measured line by line and the widest wins. }
function CaptionWidth(const S: string; AFont: TFont): Integer;
var
  bmp: TBitmap;
  parts: TStringList;
  i, w: Integer;
begin
  Result := 0;
  if (S = '') or (AFont = nil) then
    Exit;
  bmp := TBitmap.Create;
  try
    bmp.Canvas.Font.Assign(AFont);
    parts := TStringList.Create;
    try
      parts.Text := StringReplace(S, #13#10, #10, [rfReplaceAll]);
      parts.Text := StringReplace(parts.Text, #13, #10, [rfReplaceAll]);
      for i := 0 to parts.Count - 1 do
      begin
        w := bmp.Canvas.TextWidth(parts[i]);
        if w > Result then
          Result := w;
      end;
    finally
      parts.Free;
    end;
  finally
    bmp.Free;
  end;
end;

function CaptionLines(const S: string): Integer;
var
  i: Integer;
begin
  { Counts line breaks, treating CR LF as one. Written out instead of using a
    helper so the unit keeps compiling on both Delphi and FPC without a
    TStringHelper lookup. }
  Result := 1;
  i := 1;
  while i <= Length(S) do
  begin
    if S[i] = #13 then
    begin
      Inc(Result);
      if (i < Length(S)) and (S[i + 1] = #10) then
        Inc(i);
    end
    else if S[i] = #10 then
      Inc(Result);
    Inc(i);
  end;
end;

{ True when S contains a CJK or otherwise full width character.

  Why this matters for the layout check: LCL sizes such a caption to exactly
  characters * em, and a CJK glyph's ink spills one or two pixels past its
  character cell. A label auto sized around "掩膜修正" therefore arrives at 64 px
  and the last stroke of the last character is shaved off by the box; the
  caption is not "wider than the box", so the ordinary clipping test stays
  silent. Measured on _314 and _315 before this check existed. }
function Has_Wide_Char(const S: string): Boolean;
var
  i: Integer;
  u: UnicodeString;
begin
  Result := False;
  u := UnicodeString(S);
  for i := 1 to Length(u) do
    if Ord(u[i]) >= $2E80 then
      Exit(True);
end;

function RectOf(C: TControl): TRect;
begin
  Result := Rect(C.Left, C.Top, C.Left + C.Width, C.Top + C.Height);
end;

function IntersectNonEmpty(const A, B: TRect): Boolean;
begin
  Result := (A.Left < B.Right) and (B.Left < A.Right) and
    (A.Top < B.Bottom) and (B.Top < A.Bottom);
end;

function AnchorsText(const A: TAnchors): string;
begin
  Result := '';
  if akLeft in A then
    Result := Result + 'L';
  if akTop in A then
    Result := Result + 'T';
  if akRight in A then
    Result := Result + 'R';
  if akBottom in A then
    Result := Result + 'B';
end;

{ "+" or "-" for a delta, because FPC's Format has no %+d and a resize log
  without signs is unreadable. }
function SignWord(V: Integer): string;
begin
  if V < 0 then
    Result := '-'
  else
    Result := '+';
end;

procedure Sam3AuditLayout(AForm: TForm; const ATag: string; ALog: TSam3PortLog);
var
  list: TAuditList;
  i, j, warns, lines, needPx: Integer;
  it, jt: TAuditItem;
  c, p: TControl;
  r, rp: TRect;
  cw: Integer;
  state: string;
  seen: TStringList;
begin
  if (AForm = nil) or (ALog = nil) then
    Exit;
  list := TAuditList.Create;
  seen := TStringList.Create;
  try
    Collect(AForm, list);
    warns := 0;
    ALog.Note(Format('audit[%s]: %d control(s), form client %dx%d',
      [ATag, list.Count, AForm.ClientWidth, AForm.ClientHeight]));

    for i := 0 to list.Count - 1 do
    begin
      it := list[i];
      c := it.Ctl;
      if not c.Visible then
        state := 'hidden'
      else
        state := 'shown';
      ALog.Note(Format('audit[%s]: %-34s %-16s %4d,%4d %4dx%-4d anchor=%-4s %2dpt %s "%s"',
        [ATag, it.Path, c.ClassName, c.Left, c.Top, c.Width, c.Height,
        AnchorsText(c.Anchors), it.FontPt, state, it.Text]));

      { 1. twelve point floor, only for controls that show text }
      if (it.Text <> '') and (it.FontPt > 0) and (it.FontPt < C_AuditMinPt) then
      begin
        Inc(warns);
        ALog.Note(Format('audit[%s]: WARN font %dpt < %dpt: %s',
          [ATag, it.FontPt, C_AuditMinPt, it.Path]));
      end;

      { 2. horizontal clipping: a caption wider than the box that shows it.
           Buttons and labels are checked; memos scroll instead of clip. }
      if (it.Text <> '') and (not (c is TCustomMemo)) then
      begin
        cw := CaptionWidth(it.Text, c.Font);
        if (cw > 0) and (cw > c.ClientWidth + 2) then
        begin
          Inc(warns);
          ALog.Note(Format('audit[%s]: WARN caption %d px wider than %d px: %s',
            [ATag, cw, c.ClientWidth, it.Path]));
        end;

        { 2b. a CJK caption with no slack: the glyph ink spills past the
             character cell, so the box shaves the last stroke even though the
             measured text "fits". Auto sized CJK labels land exactly here. }
        if (cw > 0) and Has_Wide_Char(it.Text) and
          (c.ClientWidth - cw <= 3) then
        begin
          Inc(warns);
          ALog.Note(Format('audit[%s]: WARN CJK caption %d px in %d px box, ' +
            'ink may clip - leave 8 px: %s', [ATag, cw, c.ClientWidth,
            it.Path]));
        end;

        { 3. vertical clipping, the multi line TLabel trap. }
        lines := CaptionLines(it.Text);
        if lines > 1 then
        begin
          needPx := lines * Abs(it.FontPx) + 4;
          if needPx > c.ClientHeight then
          begin
            Inc(warns);
            ALog.Note(Format('audit[%s]: WARN %d caption line(s) need %d px, box has %d px: %s',
              [ATag, lines, needPx, c.ClientHeight, it.Path]));
          end;
        end;
      end;

      { 4. a control outside its parent's client area is clipped by the parent }
      p := c.Parent;
      if p <> nil then
      begin
        r := RectOf(c);
        rp := Rect(0, 0, p.ClientWidth, p.ClientHeight);
        if (r.Left < 0) or (r.Top < 0) or (r.Right > rp.Right + 2) or
          (r.Bottom > rp.Bottom + 2) then
        begin
          Inc(warns);
          ALog.Note(Format('audit[%s]: WARN outside parent client %dx%d: %s',
            [ATag, rp.Right, rp.Bottom, it.Path]));
        end;
      end;
    end;

    { 5. sibling overlap: two visible controls of one parent that intersect.
         Aligned children of a container are skipped because a TPanel that hosts
         an alClient child is the normal way to get a margin. }
    for i := 0 to list.Count - 1 do
    begin
      it := list[i];
      if (it.Ctl.Parent = nil) or (not it.Ctl.Visible) then
        Continue;
      for j := i + 1 to list.Count - 1 do
      begin
        jt := list[j];
        if (jt.Ctl.Parent <> it.Ctl.Parent) or (not jt.Ctl.Visible) then
          Continue;
        if (it.Ctl.Align <> alNone) or (jt.Ctl.Align <> alNone) then
          Continue;
        if (it.Ctl is TPanel) or (jt.Ctl is TPanel) then
          Continue;
        if not IntersectNonEmpty(RectOf(it.Ctl), RectOf(jt.Ctl)) then
          Continue;
        { TLabel over TLabel happens on purpose sometimes (a value painted over
          a caption); a label over a button or a memo is never on purpose. }
        state := it.Path + ' / ' + jt.Path;
        if seen.IndexOf(state) >= 0 then
          Continue;
        seen.Add(state);
        Inc(warns);
        ALog.Note(Format('audit[%s]: WARN overlap: %s', [ATag, state]));
      end;
    end;

    if warns = 0 then
      ALog.Note(Format('audit[%s]: PASS, no layout warning', [ATag]))
    else
      ALog.Note(Format('audit[%s]: %d warning(s)', [ATag, warns]));
  finally
    seen.Free;
    list.Free;
  end;
end;

procedure Sam3AuditResize(AForm: TForm; const ATag: string; ALog: TSam3PortLog);
var
  list: TAuditList;
  i, warns: Integer;
  baseCW, baseCH, baseW, baseH: Integer;
  dcw, dch: Integer;
  expL, expT, expW, expH: Integer;
  bad: Boolean;

  { One resize pass. DW/DH are applied to the form, then every child that
    carries akRight or akBottom is compared with where its anchor says it should
    be. A child that did not move while its anchor promised movement is the
    failure this whole check exists for: it means the window looks fine until a
    human drags the corner. }
  procedure Pass(const DName: string; DW, DH: Integer);
  var
    j: Integer;
    it: TAuditItem;
    right, bottom: Boolean;
    passWarn: Integer;
  begin
    AForm.Width := baseW + DW;
    AForm.Height := baseH + DH;
    { The window manager applies anchors while the size message is handled;
      giving the loop a turn makes the read back deterministic. }
    Application.ProcessMessages;
    dcw := AForm.ClientWidth - baseCW;
    dch := AForm.ClientHeight - baseCH;
    { FPC's Format has no %+d, so the sign is written by hand. }
    ALog.Note(Format('resize[%s]: %s form %dx%d (client %dx%d, delta %s%d,%s%d)',
      [ATag, DName, AForm.Width, AForm.Height, AForm.ClientWidth,
      AForm.ClientHeight, SignWord(dcw), Abs(dcw), SignWord(dch), Abs(dch)]));
    passWarn := 0;
    for j := 0 to list.Count - 1 do
    begin
      it := list[j];
      if not it.Ctl.Visible then
        Continue;
      { An aligned child is positioned by its parent's alignment logic, not by
        its own anchors: expecting it to follow akRight would be wrong. }
      if it.Ctl.Align <> alNone then
        Continue;
      right := akRight in it.Ctl.Anchors;
      bottom := akBottom in it.Ctl.Anchors;
      if (not right) and (not bottom) then
        Continue;
      expL := it.L0;
      expT := it.T0;
      expW := it.W0;
      expH := it.H0;
      if right then
      begin
        if akLeft in it.Ctl.Anchors then
          Inc(expW, dcw)
        else
          Inc(expL, dcw);
      end;
      if bottom then
      begin
        if akTop in it.Ctl.Anchors then
          Inc(expH, dch)
        else
          Inc(expT, dch);
      end;
      bad := (it.Ctl.Left <> expL) or (it.Ctl.Top <> expT) or
        (it.Ctl.Width <> expW) or (it.Ctl.Height <> expH);
      if bad then
        ALog.Note(Format('resize[%s]: %s %-30s got %4d,%4d %4dx%-4d want %4d,%4d %4dx%-4d anchor=%s  <-- MISMATCH',
          [ATag, DName, it.Path, it.Ctl.Left, it.Ctl.Top, it.Ctl.Width,
          it.Ctl.Height, expL, expT, expW, expH, AnchorsText(it.Ctl.Anchors)]))
      else
        ALog.Note(Format('resize[%s]: %s %-30s got %4d,%4d %4dx%-4d want %4d,%4d %4dx%-4d anchor=%s',
          [ATag, DName, it.Path, it.Ctl.Left, it.Ctl.Top, it.Ctl.Width,
          it.Ctl.Height, expL, expT, expW, expH, AnchorsText(it.Ctl.Anchors)]));
      if bad then
        Inc(passWarn);
    end;
    if passWarn = 0 then
      ALog.Note(Format('resize[%s]: %s anchors follow the form', [ATag, DName]))
    else
      ALog.Note(Format('resize[%s]: %s %d anchor mismatch(es)', [ATag, DName,
        passWarn]));
    Inc(warns, passWarn);
  end;

begin
  if (AForm = nil) or (ALog = nil) then
    Exit;
  list := TAuditList.Create;
  try
    Collect(AForm, list);
    baseW := AForm.Width;
    baseH := AForm.Height;
    baseCW := AForm.ClientWidth;
    baseCH := AForm.ClientHeight;
    warns := 0;
    ALog.Note(Format('resize[%s]: baseline %dx%d (client %dx%d)', [ATag, baseW,
      baseH, baseCW, baseCH]));
    for i := 0 to list.Count - 1 do
    begin
      list[i].L0 := list[i].Ctl.Left;
      list[i].T0 := list[i].Ctl.Top;
      list[i].W0 := list[i].Ctl.Width;
      list[i].H0 := list[i].Ctl.Height;
    end;

    Pass('grow', 160, 120);
    Pass('shrink', -320, -240);

    AForm.Width := baseW;
    AForm.Height := baseH;
    Application.ProcessMessages;
    ALog.Note(Format('resize[%s]: restored %dx%d, %d mismatch(es) in total',
      [ATag, AForm.Width, AForm.Height, warns]));
  finally
    list.Free;
  end;
end;

end.