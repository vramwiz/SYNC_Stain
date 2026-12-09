unit Stain_Editor;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 入力プレビュー上で自由線だけを編集する。表示や選択の状態は保存しない。

interface

uses Winapi.Windows, SYNC_BackgroundCapture, Stain_Strokes;

// 編集フォームを閉じた時点の自由線を Strokes に返す。ホストへの保存は呼出側が行う。
procedure EditStainStrokes(OwnerWindow: HWND; const Frame: TSyncBackgroundFrame;
  var Strokes: TStainStrokes);

implementation

uses System.Classes, System.Generics.Collections, System.Math, System.Types, System.SysUtils,
  Winapi.Messages, Vcl.Controls, Vcl.Graphics, Vcl.Menus, SYNC_BackgroundView;

type
  TStrokeMode = (smDraw, smSelect);
  TStrokeEditor = class(TSyncBackgroundForm)
  private
    FStrokes: TStainStrokes;
    FUndo, FRedo: TList<TStainStrokes>; // 履歴が共有する点列は、登録後に書き換えない。
    FPending: TList<TPointF>;
    FSelected: TArray<Boolean>;
    FMode: TStrokeMode;
    FDragging, FAdding: Boolean;
    FStart, FEnd, FLast: TPoint;
    FUndoItem, FRedoItem, FDeleteItem, FClearItem: TMenuItem;
    FDrawItem, FSelectItem, FSelectAllItem: TMenuItem;
    procedure BuildMenu;
    procedure DrawOverlay(Sender: TObject; Target: TCanvas; const ImageBounds: TRectF);
    procedure StartDrag(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure Drag(Sender: TObject; Shift: TShiftState; X, Y: Integer);
    procedure FinishDrag(Sender: TObject; Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
    procedure KeyPressed(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure DrawMode(Sender: TObject);
    procedure SelectMode(Sender: TObject);
    procedure SelectAll(Sender: TObject);
    procedure CloseEditor(Sender: TObject);
    procedure DeleteSelected(Sender: TObject);
    procedure ClearAll(Sender: TObject);
    procedure Undo(Sender: TObject);
    procedure Redo(Sender: TObject);
    procedure ChangeStrokes(const Updated: TStainStrokes);
    procedure ClearSelection;
    procedure Refresh;
    procedure AddPoint(X, Y: Integer);
    procedure CommitPendingStroke;
    procedure FinishSelection;
    function PointCount: Integer;
  protected
    function IsShortCut(var Message: TWMKey): Boolean; override;
  public
    // 参照背景を表示に取り込み、保存済みの自由線から編集を始める。
    constructor CreateEditor(OwnerWindow: HWND; const Frame: TSyncBackgroundFrame;
      const Strokes: TStainStrokes);
    destructor Destroy; override;
  end;

const
  MaxHistory = 40;

function DistanceSquared(const P, A, B: TPointF): Single;
var
  D: TPointF;
  L, T: Single;
begin
  D := B - A;
  L := Sqr(D.X) + Sqr(D.Y);
  if L = 0 then Exit(Sqr(P.X-A.X) + Sqr(P.Y-A.Y));
  T := EnsureRange(((P.X-A.X)*D.X + (P.Y-A.Y)*D.Y) / L, 0.0, 1.0);
  Result := Sqr(P.X-A.X-D.X*T) + Sqr(P.Y-A.Y-D.Y*T);
end;

function Intersects(const A, B: TPointF; const Area: TRectF): Boolean;
var
  Near, Far: Single;

  function Clip(FromValue, ToValue, Lo, Hi: Single): Boolean;
  var
    V, P, Q: Single;
  begin
    V := ToValue - FromValue;
    if V = 0 then Exit((FromValue >= Lo) and (FromValue <= Hi));
    P := (Lo - FromValue) / V;
    Q := (Hi - FromValue) / V;
    Near := Max(Near, Min(P, Q));
    Far := Min(Far, Max(P, Q));
    Result := Near <= Far;
  end;

begin
  Near := 0;
  Far := 1;
  Result := Clip(A.X,B.X,Area.Left,Area.Right) and Clip(A.Y,B.Y,Area.Top,Area.Bottom);
end;

constructor TStrokeEditor.CreateEditor(OwnerWindow: HWND; const Frame: TSyncBackgroundFrame;
  const Strokes: TStainStrokes);
begin
  inherited CreatePreview(OwnerWindow, Frame, '汚れ演出 - 局所汚れの指定');
  FUndo := TList<TStainStrokes>.Create;
  FRedo := TList<TStainStrokes>.Create;
  FPending := TList<TPointF>.Create;
  FStrokes := Strokes;
  ClearSelection;
  BuildMenu;
  Viewport.OnPaintOverlay := DrawOverlay;
  Viewport.OnMouseDown := StartDrag;
  Viewport.OnMouseMove := Drag;
  Viewport.OnMouseUp := FinishDrag;
  KeyPreview := True;
  OnKeyDown := KeyPressed;
  Viewport.Cursor := crCross;
  Refresh;
end;

destructor TStrokeEditor.Destroy;
begin
  if Viewport <> nil then Viewport.OnPaintOverlay := nil;
  if Viewport <> nil then Viewport.OnMouseDown := nil;
  if Viewport <> nil then Viewport.OnMouseMove := nil;
  if Viewport <> nil then Viewport.OnMouseUp := nil;
  FPending.Free;
  FRedo.Free;
  FUndo.Free;
  inherited;
end;

procedure TStrokeEditor.BuildMenu;

  function AddCommand(const Caption: string; Key: Word; Action: TNotifyEvent;
    Shift: TShiftState = []): TMenuItem;
  begin
    Result := Commands.AddItem(Caption, Action);
    Result.ShortCut := ShortCut(Key, Shift);
  end;

begin
  FDrawItem := AddCommand('描画', Ord('F'), DrawMode);
  FSelectItem := AddCommand('選択', Ord('S'), SelectMode);
  Commands.AddItem('-');
  FUndoItem := AddCommand('元に戻す', Ord('Z'), Undo);
  FRedoItem := AddCommand('やり直す', Ord('Y'), Redo);
  FSelectAllItem := AddCommand('全選択', Ord('A'), SelectAll, [ssCtrl]);
  FDeleteItem := AddCommand('選択を削除', VK_DELETE, DeleteSelected);
  FClearItem := AddCommand('全削除', VK_DELETE, ClearAll, [ssShift]);
  Commands.AddItem('-');
  FitMenuItem.MenuIndex := Commands.Items.Count - 1;
  FitMenuItem.ShortCut := ShortCut(Ord('0'), []);
  AddCommand('閉じる', VK_ESCAPE, CloseEditor);
end;

procedure TStrokeEditor.DrawOverlay(Sender: TObject; Target: TCanvas;
  const ImageBounds: TRectF);
var
  I, Clipping: Integer;
  Area: TRect;

  procedure DrawLine(const Line: TStainStroke; LineColor: TColor);
  var
    ClientPoints: TArray<TPoint>;
    P: TPointF;
    J: Integer;
  begin
    SetLength(ClientPoints, Length(Line));
    for J := 0 to High(Line) do
    begin
      P := PointF(ImageBounds.Left + Line[J].X*ImageBounds.Width,
        ImageBounds.Top + Line[J].Y*ImageBounds.Height);
      ClientPoints[J] := Point(Round(P.X), Round(P.Y));
    end;
    Target.Pen.Color := LineColor;
    if Length(Line) > 1 then Target.Polyline(ClientPoints)
    else
    begin
      Target.Brush.Color := LineColor;
      Target.Brush.Style := bsSolid;
      Target.Ellipse(ClientPoints[0].X-1, ClientPoints[0].Y-1,
        ClientPoints[0].X+2, ClientPoints[0].Y+2);
    end;
  end;

begin
  Clipping := SaveDC(Target.Handle);
  try
    if Clipping <> 0 then
      IntersectClipRect(Target.Handle, Floor(ImageBounds.Left), Floor(ImageBounds.Top),
        Ceil(ImageBounds.Right), Ceil(ImageBounds.Bottom));
    Target.Pen.Style := psSolid;
    Target.Pen.Width := Max(2, MulDiv(2, CurrentPPI, 96));
    for I := 0 to High(FStrokes) do
      if FSelected[I] then DrawLine(FStrokes[I], TColor($69CEFF))
      else DrawLine(FStrokes[I], TColor($F1DF6C));
    if FPending.Count > 0 then DrawLine(FPending.ToArray, TColor($C4FFF2));
  finally
    if Clipping <> 0 then RestoreDC(Target.Handle, Clipping);
  end;
  if FDragging and (FMode = smSelect) then
  begin
    Area := Rect(Min(FStart.X,FEnd.X),Min(FStart.Y,FEnd.Y),
      Max(FStart.X,FEnd.X),Max(FStart.Y,FEnd.Y));
    Target.Brush.Style := bsClear;
    Target.Pen.Width := 1;
    Target.Pen.Style := psDot;
    Target.Pen.Color := clWhite;
    Target.Rectangle(Area);
    Target.Pen.Style := psSolid;
    Target.Brush.Style := bsSolid;
  end;
end;

function TStrokeEditor.PointCount: Integer;
var
  Line: TStainStroke;
begin
  Result := 0;
  for Line in FStrokes do Inc(Result, Length(Line));
end;

procedure TStrokeEditor.AddPoint(X, Y: Integer);
var
  P: TPointF;
begin
  Viewport.ClientToImage(PointF(X,Y), P);
  P.X := EnsureRange(P.X, 0.0, 1.0);
  P.Y := EnsureRange(P.Y, 0.0, 1.0);
  if (FPending.Count > 0) and (FPending.Last = P) then Exit;
  FPending.Add(P);
  FLast := Point(X,Y);
end;

procedure TStrokeEditor.StartDrag(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
var
  P: TPointF;
begin
  if (Button <> mbLeft) or (ssMiddle in Shift) then Exit;
  if FMode = smDraw then
  begin
    if (Length(FStrokes) >= MaxStrokeCount) or (PointCount >= MaxStrokePoints) then
    begin
      SetFooterHint('自由線の保存上限に達しました。');
      Exit;
    end;
    if not Viewport.ClientToImage(PointF(X,Y), P) then Exit;
    FPending.Clear;
    AddPoint(X,Y);
  end;
  FDragging := True;
  FAdding := ssCtrl in Shift;
  FStart := Point(X,Y);
  FEnd := FStart;
  Refresh;
end;

procedure TStrokeEditor.Drag(Sender: TObject; Shift: TShiftState; X, Y: Integer);
begin
  if not FDragging then Exit;
  if not (ssLeft in Shift) then
  begin
    FDragging := False;
    FPending.Clear;
    Refresh;
    Exit;
  end;
  FEnd := Point(X,Y);
  if (FMode = smDraw) and (FPending.Count + PointCount < MaxStrokePoints) and
    (Sqr(X-FLast.X) + Sqr(Y-FLast.Y) >= 4) then AddPoint(X,Y);
  Viewport.Invalidate;
end;

procedure TStrokeEditor.FinishDrag(Sender: TObject; Button: TMouseButton;
  Shift: TShiftState; X, Y: Integer);
begin
  if (Button <> mbLeft) or not FDragging then Exit;
  FDragging := False;
  FEnd := Point(X,Y);
  if FMode = smSelect then
  begin
    FinishSelection;
    Refresh;
  end
  else
  begin
    if FPending.Count + PointCount < MaxStrokePoints then AddPoint(X,Y);
    CommitPendingStroke;
  end;
end;

procedure TStrokeEditor.CommitPendingStroke;
var
  Updated: TStainStrokes;
begin
  if FPending.Count = 0 then Exit;
  FDragging := False;
  Updated := Copy(FStrokes);
  SetLength(Updated, Length(Updated)+1);
  Updated[High(Updated)] := FPending.ToArray;
  FPending.Clear;
  ChangeStrokes(Updated);
end;

procedure TStrokeEditor.FinishSelection;
var
  Area: TRectF;
  Click, A, B: TPointF;
  IsBox: Boolean;
  I, J, Best: Integer;
  Nearest, Distance: Single;
begin
  if not FAdding then ClearSelection;
  IsBox := (Abs(FStart.X-FEnd.X) > 4) or (Abs(FStart.Y-FEnd.Y) > 4);
  Area := RectF(Min(FStart.X,FEnd.X)-1, Min(FStart.Y,FEnd.Y)-1,
    Max(FStart.X,FEnd.X)+1, Max(FStart.Y,FEnd.Y)+1);
  Click := PointF(FEnd.X,FEnd.Y);
  Best := -1;
  Nearest := Sqr(MulDiv(7, CurrentPPI, 96));
  for I := High(FStrokes) downto 0 do
  begin
    A := Viewport.ImageToClient(FStrokes[I][0]);
    for J := 0 to High(FStrokes[I]) do
    begin
      B := Viewport.ImageToClient(FStrokes[I][J]);
      if IsBox then
      begin
        if Intersects(A,B,Area) then
        begin
          FSelected[I] := True;
          Break;
        end;
      end
      else
      begin
        Distance := DistanceSquared(Click,A,B);
        if Distance < Nearest then
        begin
          Nearest := Distance;
          Best := I;
        end;
      end;
      A := B;
    end;
  end;
  if Best >= 0 then FSelected[Best] := not FSelected[Best];
end;

procedure TStrokeEditor.ClearSelection;
begin
  FSelected := nil;
  SetLength(FSelected, Length(FStrokes));
end;

procedure TStrokeEditor.Refresh;
var
  Selected: Boolean;
  ModeText, StateText: string;
begin
  FDrawItem.Checked := FMode = smDraw;
  FSelectItem.Checked := FMode = smSelect;
  FUndoItem.Enabled := not FDragging and (FUndo.Count > 0);
  FRedoItem.Enabled := not FDragging and (FRedo.Count > 0);
  FSelectAllItem.Enabled := not FDragging and (Length(FStrokes) > 0);
  FClearItem.Enabled := FSelectAllItem.Enabled;
  FDeleteItem.Enabled := False;
  if not FDragging then
    for Selected in FSelected do
      if Selected then
      begin
        FDeleteItem.Enabled := True;
        Break;
      end;
  if FMode = smDraw then ModeText := '描画 (F)' else ModeText := '選択 (S)';
  if Length(FStrokes) = 0 then StateText := '自由線なし'
  else StateText := '自由線 ' + IntToStr(Length(FStrokes)) + ' 本';
  SetFooterHint(ModeText + '　／　' + StateText + '　／　右クリックでメニュー');
  Viewport.Invalidate;
end;

procedure TStrokeEditor.ChangeStrokes(const Updated: TStainStrokes);
begin
  if FUndo.Count >= MaxHistory then FUndo.Delete(0);
  FUndo.Add(FStrokes);
  FRedo.Clear;
  FStrokes := Updated;
  ClearSelection;
  Refresh;
end;

procedure TStrokeEditor.DeleteSelected(Sender: TObject);
var
  I, Count: Integer;
  Updated: TStainStrokes;
begin
  if not FDeleteItem.Enabled then Exit;
  Count := 0;
  SetLength(Updated, Length(FStrokes));
  for I := 0 to High(FStrokes) do
    if not FSelected[I] then
    begin
      Updated[Count] := FStrokes[I];
      Inc(Count);
    end;
  SetLength(Updated, Count);
  ChangeStrokes(Updated);
end;

procedure TStrokeEditor.ClearAll(Sender: TObject);
begin
  if FClearItem.Enabled then ChangeStrokes(nil);
end;

procedure TStrokeEditor.Undo(Sender: TObject);
begin
  if FDragging or (FUndo.Count = 0) then Exit;
  FRedo.Add(FStrokes);
  FStrokes := FUndo.Last;
  FUndo.Delete(FUndo.Count-1);
  ClearSelection;
  Refresh;
end;

procedure TStrokeEditor.Redo(Sender: TObject);
begin
  if FDragging or (FRedo.Count = 0) then Exit;
  FUndo.Add(FStrokes);
  FStrokes := FRedo.Last;
  FRedo.Delete(FRedo.Count-1);
  ClearSelection;
  Refresh;
end;

procedure TStrokeEditor.DrawMode(Sender: TObject);
begin
  if FDragging then Exit;
  FMode := smDraw;
  ClearSelection;
  Viewport.Cursor := crCross;
  Refresh;
end;

procedure TStrokeEditor.SelectMode(Sender: TObject);
begin
  if FDragging then Exit;
  FMode := smSelect;
  Viewport.Cursor := crDefault;
  Refresh;
end;

procedure TStrokeEditor.SelectAll(Sender: TObject);
var
  I: Integer;
begin
  if not FSelectAllItem.Enabled then Exit;
  for I := 0 to High(FSelected) do
    FSelected[I] := True;
  SelectMode(Sender);
end;

procedure TStrokeEditor.CloseEditor(Sender: TObject);
begin
  Close;
end;

function TStrokeEditor.IsShortCut(var Message: TWMKey): Boolean;
begin
  // DLL の VCL ではアプリケーションハンドルがない場合も、メニューのキー割当を使う。
  Result := ((Commands <> nil) and Commands.IsShortCut(Message)) or inherited IsShortCut(Message);
end;

procedure TStrokeEditor.KeyPressed(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  // 単独キーはメニュー項目が処理し、従来の Ctrl 付き操作も受け付ける。
  if not (ssCtrl in Shift) then Exit;
  case Key of
    Ord('Z'): if ssShift in Shift then Redo(Self) else Undo(Self);
    Ord('Y'): Redo(Self);
    else Exit;
  end;
  Key := 0;
end;

procedure EditStainStrokes(OwnerWindow: HWND; const Frame: TSyncBackgroundFrame;
  var Strokes: TStainStrokes);
var
  Editor: TStrokeEditor;
begin
  Editor := TStrokeEditor.CreateEditor(OwnerWindow, Frame, Strokes);
  try
    Editor.ShowModal;
    Editor.CommitPendingStroke;
    Strokes := Editor.FStrokes;
  finally
    Editor.Free;
  end;
end;

end.
