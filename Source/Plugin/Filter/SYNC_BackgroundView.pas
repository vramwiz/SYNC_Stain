unit SYNC_BackgroundView;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// GPU から読み戻したプレビューを表示する VCL 部品。独自の編集操作はイベントで追加する。

interface

uses System.Classes, System.Types, Winapi.Windows, Winapi.Messages,
  Vcl.Controls, Vcl.Forms, Vcl.Graphics, Vcl.Menus, Vcl.StdCtrls,
  SYNC_BackgroundCapture;

type
  TSyncPaintOverlay = procedure(Sender: TObject; Canvas: TCanvas;
    const ImageBounds: TRectF) of object;

  TSyncBackgroundView = class(TCustomControl)
  private
    FBitmap: TBitmap;
    FCanvasWidth, FCanvasHeight: Integer;
    FZoom: Single;
    FPan: TPointF;
    FPanning: Boolean;
    FLastMouse: TPoint;
    FPreviousCursor: TCursor;
    FOnViewChanged: TNotifyEvent;
    FOnPaintOverlay: TSyncPaintOverlay;
    procedure CancelPan;
    procedure UpdateView;
    procedure DrawChecker(const Dest: TRect);
    procedure WMCaptureChanged(var Message: TMessage); message WM_CAPTURECHANGED;
  protected
    procedure Paint; override;
    function DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
      MousePos: TPoint): Boolean; override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    // UI スレッドで呼ぶ。RGBA を VCL の乗算済み BGRA DIB に転記し、表示変換を初期化する。
    procedure SetFrame(const Frame: TSyncBackgroundFrame);
    // 画像全体が表示される倍率と位置へ戻し、表示変更イベントを発行する。
    procedure Fit;
    function HasImage: Boolean;
    // 編集キャンバス上の表示矩形をピクセルで返す。ズーム時は表示領域を越えることがある。
    function ImageBounds: TRectF;
    // 画像左上=(0,0)、右下=(1,1)。領域外でも座標を返し、戻り値は領域内かを示す。
    function ClientToImage(const Position: TPointF; out Normalized: TPointF): Boolean;
    function ImageToClient(const Normalized: TPointF): TPointF;
    property CanvasWidth: Integer read FCanvasWidth;
    property CanvasHeight: Integer read FCanvasHeight;
    property Zoom: Single read FZoom;
    property OnViewChanged: TNotifyEvent read FOnViewChanged write FOnViewChanged;
    property OnPaintOverlay: TSyncPaintOverlay read FOnPaintOverlay write FOnPaintOverlay;
  published
    property Align;
    property PopupMenu;
    property OnMouseDown;
    property OnMouseMove;
    property OnMouseUp;
  end;

  TSyncDarkPopupMenu = class(TPopupMenu)
  private
    FBackground: HBRUSH;
    FPPI: Integer;
    function Scale(Value: Integer): Integer;
    procedure MeasureItem(Sender: TObject; Canvas: TCanvas; var Width, Height: Integer);
    procedure DrawItem(Sender: TObject; Canvas: TCanvas; Rect: TRect; State: TOwnerDrawState);
  protected
    procedure DoPopup(Sender: TObject); override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
    // Parent=nil で直下に追加する。既存項目を Parent に渡すとサブメニューになる。
    function AddItem(const Caption: string; Action: TNotifyEvent = nil;
      Parent: TMenuItem = nil): TMenuItem;
  end;

  TSyncBackgroundForm = class(TForm)
  private
    FOwnerWindow: HWND;
    FView: TSyncBackgroundView;
    FCommands: TSyncDarkPopupMenu;
    FStatus, FHintLabel: TLabel;
    FFitMenuItem: TMenuItem;
    procedure FitClick(Sender: TObject);
    procedure ViewChanged(Sender: TObject);
  protected
    procedure CreateParams(var Params: TCreateParams); override;
    procedure CreateWnd; override;
    // 派生フォームの操作案内を下端に表示する。
    procedure SetFooterHint(const Text: string);
    property FitMenuItem: TMenuItem read FFitMenuItem;
  public
    // 親ウィンドウと参照画像からフォームを作る。GUI スレッドで呼ぶ。
    constructor CreatePreview(OwnerWindow: HWND; const Frame: TSyncBackgroundFrame;
      const WindowTitle: string = '背景プレビュー');
    property Viewport: TSyncBackgroundView read FView;
    property Commands: TSyncDarkPopupMenu read FCommands;
  end;

implementation

uses System.Math, System.SysUtils, Winapi.Dwmapi, Vcl.ExtCtrls;

const
  WorkspaceColor = TColor($1F1A16);
  StatusColor = TColor($26211D);
  MenuColor = TColor($302B26);
  SelectionColor = TColor($544237);
  SeparatorColor = TColor($49423C);
  TextColor = TColor($F1EBE4);
  DetailColor = TColor($BEB3A9);
  DisabledColor = TColor($8A837B);
  AccentColor = TColor($EBCA81);

constructor TSyncBackgroundView.Create(AOwner: TComponent);
begin
  inherited;
  ControlStyle := ControlStyle + [csOpaque, csCaptureMouse];
  DoubleBuffered := True;
  TabStop := True;
  FBitmap := TBitmap.Create;
  FCanvasWidth := 1920;
  FCanvasHeight := 1080;
  FZoom := 1;
end;

destructor TSyncBackgroundView.Destroy;
begin
  FBitmap.Free;
  inherited;
end;

procedure TSyncBackgroundView.SetFrame(const Frame: TSyncBackgroundFrame);
var
  X, Y: Integer;
  Source: PByte;
  Pixel: PRGBQuad;
begin
  FBitmap.SetSize(0,0);
  FCanvasWidth := Frame.CanvasWidth;
  FCanvasHeight := Frame.CanvasHeight;
  if (FCanvasWidth <= 0) or (FCanvasHeight <= 0) then
    if (Frame.Width > 0) and (Frame.Height > 0) then
    begin
      FCanvasWidth := Frame.Width;
      FCanvasHeight := Frame.Height;
    end
    else
    begin
      FCanvasWidth := 1920;
      FCanvasHeight := 1080;
    end;
  if (Frame.Width > 0) and (Frame.Height > 0) and
    (Length(Frame.Pixels) = Int64(Frame.Width)*Frame.Height*4) then
  begin
    FBitmap.PixelFormat := pf32bit;
    FBitmap.SetSize(Frame.Width, Frame.Height);
    FBitmap.AlphaFormat := afPremultiplied;
    for Y := 0 to Frame.Height-1 do
    begin
      Pixel := FBitmap.ScanLine[Y];
      Source := @Frame.Pixels[NativeInt(Y)*Frame.Width*4];
      for X := 0 to Frame.Width-1 do
      begin
        Pixel^.rgbBlue := Source[2];
        Pixel^.rgbGreen := Source[1];
        Pixel^.rgbRed := Source[0];
        Pixel^.rgbReserved := Source[3];
        Inc(Pixel);
        Inc(Source, 4);
      end;
    end;
  end;
  Fit;
end;

procedure TSyncBackgroundView.UpdateView;
begin
  Invalidate;
  if Assigned(FOnViewChanged) then FOnViewChanged(Self);
end;

procedure TSyncBackgroundView.Fit;
begin
  FZoom := 1;
  FPan := PointF(0,0);
  UpdateView;
end;

function TSyncBackgroundView.HasImage: Boolean;
begin
  Result := not FBitmap.Empty;
end;

function TSyncBackgroundView.ImageBounds: TRectF;
var Factor, Width, Height, X, Y: Single;
begin
  Factor := Min(Max(1, ClientWidth-36) / FCanvasWidth,
    Max(1, ClientHeight-36) / FCanvasHeight) * FZoom;
  Width := FCanvasWidth * Factor;
  Height := FCanvasHeight * Factor;
  X := (ClientWidth-Width)*0.5 + FPan.X;
  Y := (ClientHeight-Height)*0.5 + FPan.Y;
  Result := RectF(X,Y,X+Width,Y+Height);
end;

function TSyncBackgroundView.ClientToImage(const Position: TPointF;
  out Normalized: TPointF): Boolean;
var Bounds: TRectF;
begin
  Bounds := ImageBounds;
  Normalized := PointF((Position.X-Bounds.Left)/Bounds.Width,
    (Position.Y-Bounds.Top)/Bounds.Height);
  Result := Bounds.Contains(Position);
end;

function TSyncBackgroundView.ImageToClient(const Normalized: TPointF): TPointF;
var Bounds: TRectF;
begin
  Bounds := ImageBounds;
  Result := PointF(Bounds.Left + Normalized.X*Bounds.Width,
    Bounds.Top + Normalized.Y*Bounds.Height);
end;

procedure TSyncBackgroundView.DrawChecker(const Dest: TRect);
const Cell = 16;
var Area: TRect; X, Y: Integer;
begin
  if not IntersectRect(Area, Dest, ClientRect) then Exit;
  Canvas.Brush.Color := TColor($342E29);
  Canvas.FillRect(Area);
  Canvas.Brush.Color := TColor($413A33);
  for Y := (Area.Top-Dest.Top) div Cell to (Area.Bottom-Dest.Top-1) div Cell do
    for X := (Area.Left-Dest.Left) div Cell to (Area.Right-Dest.Left-1) div Cell do
      if Odd(X+Y) then
        Canvas.FillRect(Rect(Max(Area.Left,Dest.Left+X*Cell),
          Max(Area.Top,Dest.Top+Y*Cell), Min(Area.Right,Dest.Left+(X+1)*Cell),
          Min(Area.Bottom,Dest.Top+(Y+1)*Cell)));
end;

procedure TSyncBackgroundView.Paint;
var Bounds: TRectF; Dest: TRect; Blend: BLENDFUNCTION;
begin
  Canvas.Brush.Color := WorkspaceColor;
  Canvas.FillRect(ClientRect);
  Bounds := ImageBounds;
  Dest := Rect(Round(Bounds.Left),Round(Bounds.Top),Round(Bounds.Right),Round(Bounds.Bottom));
  DrawChecker(Dest);
  if HasImage and (Dest.Width > 0) and (Dest.Height > 0) then
  begin
    Blend.BlendOp := AC_SRC_OVER;
    Blend.BlendFlags := 0;
    Blend.SourceConstantAlpha := 255;
    Blend.AlphaFormat := AC_SRC_ALPHA;
    Winapi.Windows.AlphaBlend(Canvas.Handle, Dest.Left, Dest.Top, Dest.Width, Dest.Height,
      FBitmap.Canvas.Handle, 0, 0, FBitmap.Width, FBitmap.Height, Blend);
  end;
  if Assigned(FOnPaintOverlay) then FOnPaintOverlay(Self, Canvas, Bounds);
end;

function TSyncBackgroundView.DoMouseWheel(Shift: TShiftState; WheelDelta: Integer;
  MousePos: TPoint): Boolean;
var At: TPoint; Position, Anchor: TPointF; NewZoom: Single;
begin
  At := ScreenToClient(MousePos);
  if not PtInRect(ClientRect, At) then Exit(inherited DoMouseWheel(Shift, WheelDelta, MousePos));
  Position := PointF(At.X,At.Y);
  ClientToImage(Position, Anchor);
  NewZoom := EnsureRange(FZoom*Power(1.2, WheelDelta/WHEEL_DELTA), 0.15, 24.0);
  if NewZoom <> FZoom then
  begin
    FZoom := NewZoom;
    FPan := FPan + Position - ImageToClient(Anchor);
    UpdateView;
  end;
  Result := True;
end;

procedure TSyncBackgroundView.MouseDown(Button: TMouseButton; Shift: TShiftState; X,Y: Integer);
begin
  if Button <> mbMiddle then
  begin
    inherited;
    Exit;
  end;
  if FPanning then Exit;
  if CanFocus then SetFocus;
  FPreviousCursor := Cursor;
  Cursor := crSizeAll;
  FLastMouse := Point(X,Y);
  FPanning := True;
  MouseCapture := True;
end;

procedure TSyncBackgroundView.MouseMove(Shift: TShiftState; X,Y: Integer);
begin
  if not FPanning then
  begin
    inherited;
    Exit;
  end;
  if not (ssMiddle in Shift) then
  begin
    CancelPan;
    Exit;
  end;
  FPan := FPan + PointF(X-FLastMouse.X,Y-FLastMouse.Y);
  FLastMouse := Point(X,Y);
  UpdateView;
end;

procedure TSyncBackgroundView.MouseUp(Button: TMouseButton; Shift: TShiftState; X,Y: Integer);
begin
  if Button = mbMiddle then CancelPan
  else inherited;
end;

procedure TSyncBackgroundView.CancelPan;
begin
  if not FPanning then Exit;
  FPanning := False;
  Cursor := FPreviousCursor;
  if MouseCapture then MouseCapture := False;
end;

procedure TSyncBackgroundView.WMCaptureChanged(var Message: TMessage);
begin
  inherited;
  if HWND(Message.LParam) <> Handle then CancelPan;
end;

constructor TSyncDarkPopupMenu.Create(AOwner: TComponent);
begin
  inherited;
  OwnerDraw := True;
  AutoHotkeys := maManual;
  FPPI := 96;
  FBackground := CreateSolidBrush(ColorToRGB(MenuColor));
end;

destructor TSyncDarkPopupMenu.Destroy;
var Brush: HBRUSH;
begin
  Brush := FBackground;
  inherited;
  if Brush <> 0 then DeleteObject(Brush);
end;

function TSyncDarkPopupMenu.AddItem(const Caption: string; Action: TNotifyEvent;
  Parent: TMenuItem): TMenuItem;
begin
  if Parent = nil then Parent := Items;
  Result := TMenuItem.Create(Self);
  Result.Caption := Caption;
  Result.OnClick := Action;
  Result.OnMeasureItem := MeasureItem;
  Result.OnAdvancedDrawItem := DrawItem;
  Parent.Add(Result);
end;

procedure TSyncDarkPopupMenu.DoPopup(Sender: TObject);
var Info: TMenuInfo;
begin
  if PopupComponent is TWinControl then FPPI := TWinControl(PopupComponent).CurrentPPI
  else FPPI := Screen.PixelsPerInch;
  inherited;
  Info := Default(TMenuInfo);
  Info.cbSize := SizeOf(Info);
  Info.fMask := MIM_BACKGROUND or MIM_APPLYTOSUBMENUS;
  Info.hbrBack := FBackground;
  SetMenuInfo(Handle,Info);
end;

function TSyncDarkPopupMenu.Scale(Value: Integer): Integer;
begin
  Result := MulDiv(Value, FPPI, 96);
end;

procedure TSyncDarkPopupMenu.MeasureItem(Sender: TObject; Canvas: TCanvas;
  var Width, Height: Integer);
var Item: TMenuItem;
begin
  Item := TMenuItem(Sender);
  if Item.IsLine then
  begin
    Width := 0;
    Height := Scale(9);
    Exit;
  end;
  Canvas.Font.Name := 'Yu Gothic UI';
  Canvas.Font.Height := -Scale(12);
  Width := Canvas.TextWidth(Item.Caption) + Scale(45);
  if Item.ShortCut <> 0 then
    Inc(Width, Scale(24) + Canvas.TextWidth(ShortCutToText(Item.ShortCut)));
  Height := Max(Scale(26), Canvas.TextHeight(Item.Caption) + Scale(8));
end;

procedure TSyncDarkPopupMenu.DrawItem(Sender: TObject; Canvas: TCanvas;
  Rect: TRect; State: TOwnerDrawState);
var Item: TMenuItem; TextRect: TRect; X, Y: Integer; Text: string;
begin
  Item := TMenuItem(Sender);
  Canvas.Brush.Style := bsSolid;
  Canvas.Brush.Color := MenuColor;
  if (odSelected in State) and Item.Enabled then Canvas.Brush.Color := SelectionColor;
  Canvas.FillRect(Rect);
  Y := (Rect.Top+Rect.Bottom) div 2;
  if Item.IsLine then
  begin
    Canvas.Pen.Color := SeparatorColor;
    Canvas.MoveTo(Rect.Left+Scale(10),Y);
    Canvas.LineTo(Rect.Right-Scale(10),Y);
    Exit;
  end;
  Canvas.Font.Name := 'Yu Gothic UI';
  Canvas.Font.Height := -Scale(12);
  if Item.Enabled then Canvas.Font.Color := TextColor
  else Canvas.Font.Color := DisabledColor;
  Canvas.Brush.Style := bsClear;
  TextRect := Rect;
  Inc(TextRect.Left,Scale(27));
  Dec(TextRect.Right,Scale(16));
  Text := Item.Caption;
  DrawText(Canvas.Handle,PChar(Text),Length(Text),TextRect,
    DT_LEFT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  if Item.ShortCut <> 0 then
  begin
    if Item.Enabled then Canvas.Font.Color := DetailColor;
    Text := ShortCutToText(Item.ShortCut);
    DrawText(Canvas.Handle,PChar(Text),Length(Text),TextRect,
      DT_RIGHT or DT_VCENTER or DT_SINGLELINE or DT_NOPREFIX);
  end;
  if Item.Checked then
  begin
    Canvas.Pen.Color := AccentColor;
    Canvas.Pen.Width := Max(1, Scale(2));
    X := Rect.Left+Scale(10);
    Canvas.Polyline([Point(X,Y), Point(X+Scale(3),Y+Scale(3)), Point(X+Scale(9),Y-Scale(4))]);
    Canvas.Pen.Width := 1;
  end;
  if Item.Count > 0 then
  begin
    Canvas.Pen.Color := DetailColor;
    X := Rect.Right-Scale(15);
    Canvas.Polyline([Point(X,Y-Scale(4)), Point(X+Scale(4),Y), Point(X,Y+Scale(4))]);
  end;
end;

constructor TSyncBackgroundForm.CreatePreview(OwnerWindow: HWND;
  const Frame: TSyncBackgroundFrame; const WindowTitle: string);
var Footer: TPanel;
begin
  FOwnerWindow := OwnerWindow;
  inherited CreateNew(nil);
  Caption := WindowTitle;
  Position := poScreenCenter;
  Constraints.MinWidth := 560;
  Constraints.MinHeight := 360;
  ClientWidth := 1000;
  ClientHeight := 680;
  StyleElements := [];
  Color := WorkspaceColor;
  Font.Name := 'Yu Gothic UI';
  Font.Size := 9;
  Font.Color := TextColor;

  Footer := TPanel.Create(Self);
  Footer.Parent := Self;
  Footer.Align := alBottom;
  Footer.Height := 30;
  Footer.BevelOuter := bvNone;
  Footer.ParentBackground := False;
  Footer.StyleElements := [];
  Footer.Color := StatusColor;

  FStatus := TLabel.Create(Self);
  FStatus.Parent := Footer;
  FStatus.AlignWithMargins := True;
  FStatus.Margins.SetBounds(12,0,12,0);
  FStatus.Align := alRight;
  FStatus.Layout := tlCenter;
  FStatus.StyleElements := [];
  FStatus.Font.Color := TextColor;
  FHintLabel := TLabel.Create(Self);
  FHintLabel.Parent := Footer;
  FHintLabel.AlignWithMargins := True;
  FHintLabel.Margins.SetBounds(12,0,0,0);
  FHintLabel.Align := alClient;
  FHintLabel.Layout := tlCenter;
  FHintLabel.StyleElements := [];
  FHintLabel.Font.Color := DetailColor;
  SetFooterHint('右クリックでメニュー　／　ホイールで拡大縮小　／　中央ドラッグで移動');

  FCommands := TSyncDarkPopupMenu.Create(Self);
  FFitMenuItem := FCommands.AddItem('全体を表示', FitClick);
  PopupMenu := FCommands;
  FView := TSyncBackgroundView.Create(Self);
  FView.Parent := Self;
  FView.Align := alClient;
  FView.PopupMenu := FCommands;
  FView.OnViewChanged := ViewChanged;
  FView.SetFrame(Frame);
  ActiveControl := FView;
end;

procedure TSyncBackgroundForm.CreateParams(var Params: TCreateParams);
begin
  inherited;
  if FOwnerWindow <> 0 then Params.WndParent := FOwnerWindow;
end;

procedure TSyncBackgroundForm.CreateWnd;
var Dark: BOOL; CaptionColor, CaptionText, Border: COLORREF;
begin
  inherited;
  Dark := True;
  CaptionColor := ColorToRGB(StatusColor);
  CaptionText := ColorToRGB(TextColor);
  Border := ColorToRGB(SeparatorColor);
  DwmSetWindowAttribute(Handle, DWMWA_USE_IMMERSIVE_DARK_MODE, @Dark, SizeOf(Dark));
  DwmSetWindowAttribute(Handle, DWMWA_CAPTION_COLOR, @CaptionColor, SizeOf(CaptionColor));
  DwmSetWindowAttribute(Handle, DWMWA_TEXT_COLOR, @CaptionText, SizeOf(CaptionText));
  DwmSetWindowAttribute(Handle, DWMWA_BORDER_COLOR, @Border, SizeOf(Border));
end;

procedure TSyncBackgroundForm.FitClick(Sender: TObject);
begin
  FView.Fit;
end;

procedure TSyncBackgroundForm.SetFooterHint(const Text: string);
begin
  FHintLabel.Caption := Text;
end;

procedure TSyncBackgroundForm.ViewChanged(Sender: TObject);
begin
  FStatus.Caption := Format('%d%%', [Round(FView.Zoom*100)]);
  if not FView.HasImage then FStatus.Caption := FStatus.Caption + '　背景なし';
end;

end.
