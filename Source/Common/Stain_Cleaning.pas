unit Stain_Cleaning;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 汚れの範囲から道具の動きを作り、通過範囲と道具の描画を同じ姿勢で評価する。

interface

uses System.Types, Stain_Style;

type
  TToolPose = record
    Center: TPointF;
    Cosine, Sine: Single;
  end;

  TStainCleaning = class
  private
    FWidth, FHeight, FExtent, FPitch: Integer;
    FDirty: TRect;
    FHalfWidth, FHalfHeight, FStep, FDistance: Single;
    FTool: TToolKind;
    FSeed: Cardinal;
    FPoses: TArray<TToolPose>;
    FPrefix, FFull: TArray<Integer>;
    FGrain: TArray<Byte>;
    FPrefixStep, FLastPass, FLastStep: Integer;
    procedure BuildRoute(const Settings: TWipeSettings);
    procedure Deposit(var Pressure: TArray<Integer>; Index, Direction: Integer);
    procedure MovePrefix(ToStep: Integer);
    procedure BuildCleaned(Passes, Step: Integer; const DirtyLayer: TStainLayer;
      var Cleaned: TStainLayer);
    procedure DrawTool(const Pose: TToolPose; Opacity: Single; var Layer: TStainLayer);
  public
    // 汚れの範囲と設定が変化したときだけ呼び、道具の経路と拭き跡キャッシュを更新する。
    procedure Configure(Width, Height: Integer; const Bounds: TRect; Tool: TToolKind;
      Seed: Cardinal; const Settings: TWipeSettings);
    // 時刻から拭き跡と道具を返す。レイヤーを呼出側で保持し、次回も同じ変数を渡す。
    procedure Render(Elapsed, Duration: Double; const Settings: TWipeSettings;
      const DirtyLayer: TStainLayer; var Cleaned, ToolLayer: TStainLayer);
  end;

implementation

uses System.Generics.Collections, System.Math, System.SysUtils, AviUtl2FilterTypes;

function ToolEdge(Tool: TToolKind; U, V: Single): Single; inline;
var
  A, B, Shorter: Single;
begin
  case Tool of
    tkRag:
      begin
        V := V + U * (U * 0.12 + 0.07);
        U := U + V * (0.13 - 0.12 * V);
      end;
    tkCloth:
      begin
        U := U - V * 0.16;
        V := V + U * U * 0.07;
      end;
  end;
  A := Abs(U);
  B := Abs(V);
  Shorter := Min(A, B);
  Result := Max(A,B) + Sqr(Shorter) * (0.18 + 0.12 * Shorter);
end;

procedure TStainCleaning.Configure(Width, Height: Integer; const Bounds: TRect; Tool: TToolKind;
  Seed: Cardinal; const Settings: TWipeSettings);
var
  ShortSide: Single;
  X, Y: Integer;
begin
  FWidth := Width;
  FHeight := Height;
  FDirty := Bounds;
  FTool := Tool;
  FSeed := Seed;
  ShortSide := Max(Min(Width, Height), Max(Width, Height) * 0.42);
  case Tool of
    tkRag: begin FHalfWidth := 0.161; FHalfHeight := 0.113 end;
    tkCloth: begin FHalfWidth := 0.177; FHalfHeight := 0.112 end;
  else
    FHalfWidth := 0.137;
    FHalfHeight := 0.095;
  end;
  FHalfWidth := Max(2.0, ShortSide * FHalfWidth * Settings.ToolSize * Sqrt(Sqrt(Settings.Width)));
  FHalfHeight := Max(1.6, ShortSide * FHalfHeight * Settings.ToolSize * Sqrt(Settings.Width));
  FExtent := Ceil(Hypot(FHalfWidth, FHalfHeight) * 1.24 + 4);
  BuildRoute(Settings);
  FPitch := Bounds.Width;
  FPrefix := nil;
  FFull := nil;
  SetLength(FPrefix, FPitch * Bounds.Height);
  SetLength(FGrain, Length(FPrefix));
  for Y := 0 to Bounds.Height - 1 do
    for X := 0 to FPitch - 1 do
      FGrain[Y * FPitch + X] := 75 + Round(105 * CellValue(
        (X + Bounds.Left) div 3, (Y + Bounds.Top) div 3, Seed xor $54A2));
  FPrefixStep := 0;
  FLastPass := -1;
  FLastStep := -1;
end;

procedure TStainCleaning.BuildRoute(const Settings: TWipeSettings);
const
  CornerMix = 0.20;
var
  Keys, Rounded: TList<TPointF>;
  Area: TRectF;
  A, B, Center, Heading: TPointF;
  SweepPitch, RX, RY, Angle, Radius, Progress, SegmentLength, Traversed,
    Wanted, Tilt, Distance: Single;
  I, Pass, Segment, Count, Turns, RotationSign: Integer;

  procedure AddSweep(Vertical, Slanted, DoubleBack: Boolean);
  var
    AlongFirst, AlongLast, AcrossFirst, AcrossLast, Across, Step, Slack: Single;
    Row, Rows: Integer;
    Forward: Boolean;

    procedure AddPoint(Along, Cross: Single);
    begin
      if Vertical then Keys.Add(PointF(Cross, Along))
      else Keys.Add(PointF(Along, Cross));
    end;

  begin
    if Vertical then
    begin
      AlongFirst := Area.Top;
      AlongLast := Area.Bottom;
      AcrossFirst := Area.Left;
      AcrossLast := Area.Right;
      Slack := FHalfHeight * 0.24;
    end
    else
    begin
      AlongFirst := Area.Left;
      AlongLast := Area.Right;
      AcrossFirst := Area.Top;
      AcrossLast := Area.Bottom;
      Slack := FHalfWidth * 0.24;
    end;
    Rows := EnsureRange(Ceil((AcrossLast - AcrossFirst) / SweepPitch) + 1, 2, 96);
    Step := (AcrossLast - AcrossFirst) / (Rows - 1);
    for Row := 0 to Rows - 1 do
    begin
      Across := AcrossFirst + Row * Step;
      Forward := not Odd(Row) or DoubleBack;
      if Forward then
      begin
        AddPoint(AlongFirst - Slack, Across);
        if Slanted then AddPoint((AlongFirst + AlongLast) * 0.5, Across + Step * 0.30);
        AddPoint(AlongLast + Slack, Across + Step * Ord(Slanted) * 0.42);
        if DoubleBack then
        begin
          AddPoint(AlongLast + Slack, Across + Step * 0.35);
          AddPoint(AlongFirst - Slack, Across + Step * 0.40);
        end;
      end
      else
      begin
        AddPoint(AlongLast + Slack, Across + Step * Ord(Slanted) * 0.42);
        if Slanted then AddPoint((AlongFirst + AlongLast) * 0.5, Across + Step * 0.10);
        AddPoint(AlongFirst - Slack, Across);
      end;
    end;
  end;

  procedure AddDiagonalSweep;
  const
    CornerRadius = 1.41421356237;
    ArcSegments = 32;
  var
    Origin, Position: TPointF;
    SpanX, SpanY, OuterScale, StartScale, EndScale, Scale, StartAngle,
      EndAngle, FirstAngle, ArcAngle, T: Single;
    Leg, LegCount, Sample: Integer;
    ReflectX, ReflectY: Boolean;

    function EdgeAngle(Radius: Single): Single;
    begin
      if Radius <= 1 then Exit(0);
      Result := ArcCos(1 / Radius);
    end;

  begin
    ReflectX := Settings.StartCorner in [wcTopRight, wcBottomRight];
    ReflectY := Settings.StartCorner in [wcBottomLeft, wcBottomRight];
    // 道具の中心を少し内側に寄せ、端で折り返すときも接触面を残す。
    Origin := PointF(FDirty.Right - Min(FDirty.Width * 0.17, FHalfWidth * 0.52),
      FDirty.Bottom - Min(FDirty.Height * 0.17, FHalfHeight * 0.52));
    SpanX := Origin.X - FDirty.Left - Min(FDirty.Width * 0.10, FHalfWidth * 0.25);
    SpanY := Origin.Y - FDirty.Top - Min(FDirty.Height * 0.10, FHalfHeight * 0.25);
    LegCount := EnsureRange(Ceil(CornerRadius * Max(SpanX / (FHalfWidth * 1.4),
      SpanY / (FHalfHeight * 1.4))), 2, 72);
    OuterScale := CornerRadius * (1 - 0.42 / LegCount);
    StartScale := OuterScale;
    StartAngle := EdgeAngle(StartScale);
    for Leg := 0 to LegCount - 1 do
    begin
      EndScale := OuterScale * (1 - (Leg + 1) / LegCount);
      EndAngle := EdgeAngle(EndScale);
      if not Odd(Leg) then EndAngle := Pi * 0.5 - EndAngle;
      for Sample := 0 to ArcSegments do
      begin
        // 前の終点から折り返し、次の折り返しまでの移動中に半径を縮める。
        if (Leg > 0) and (Sample = 0) then Continue;
        T := Sample / ArcSegments;
        Scale := StartScale + (EndScale - StartScale) * Ease(T);
        FirstAngle := EdgeAngle(Scale);
        // 弧の進行方向を保ち、道具が汚れの上端・左端を越えない角度に収める。
        ArcAngle := EnsureRange(StartAngle + (EndAngle - StartAngle) * T,
          FirstAngle, Pi * 0.5 - FirstAngle);
        Position := PointF(Origin.X - SpanX * Scale * Cos(ArcAngle),
          Origin.Y - SpanY * Scale * Sin(ArcAngle));
        // 左上起点の経路を汚れ範囲の中央で反転し、別の角から同じ拭き方を行う。
        if ReflectX then Position.X := FDirty.Left + FDirty.Right - Position.X;
        if ReflectY then Position.Y := FDirty.Top + FDirty.Bottom - Position.Y;
        Keys.Add(Position);
      end;
      StartScale := EndScale;
      StartAngle := EndAngle;
    end;
  end;

begin
  Center := FDirty.CenterPoint;
  RX := Max(1.0, FDirty.Width * 0.5 - FHalfWidth * 0.36);
  RY := Max(1.0, FDirty.Height * 0.5 - FHalfHeight * 0.36);
  Area := RectF(Center.X - RX, Center.Y - RY, Center.X + RX, Center.Y + RY);
  SweepPitch := Max(1.5, FHalfHeight * 1.26);
  if Settings.Kind = wkVertical then SweepPitch := Max(1.5, FHalfWidth * 1.26);
  Keys := TList<TPointF>.Create;
  Rounded := TList<TPointF>.Create;
  try
    case Settings.Kind of
      wkFollow: AddSweep(False, True, False);
      wkReturn: AddSweep(False, False, True);
      wkVertical: AddSweep(True, False, False);
      wkHorizontal: AddSweep(False, False, False);
      wkDiagonal: AddDiagonalSweep;
      wkCircular:
        begin
          Turns := EnsureRange(Ceil(Max(RX, RY) / SweepPitch), 1, 36);
          Count := Turns * 48;
          // 画像は下向きが Y の正方向なので、角度を増やすと時計回りになる。
          RotationSign := 1;
          if Settings.CircleDirection = cdCounterClockwise then RotationSign := -1;
          for I := 0 to Count do
          begin
            Progress := I / Count;
            Radius := 1 - Progress;
            Angle := -Pi * 0.48 + RotationSign * (2 * Pi * Turns * Progress);
            Keys.Add(PointF(Center.X + Cos(Angle) * RX * Radius,
              Center.Y + Sin(Angle) * RY * Radius));
          end;
        end;
    end;
    if not (Settings.Kind in [wkCircular, wkDiagonal]) then
      // 折り返しの角を丸め、拭いている部分と端での接触を保つ。
      for Pass := 1 to 2 do
      begin
        Rounded.Clear;
        Rounded.Add(Keys[0]);
        for I := 1 to Keys.Count - 1 do
        begin
          A := Keys[I - 1];
          B := Keys[I];
          Rounded.Add(A + (B - A) * CornerMix);
          Rounded.Add(B + (A - B) * CornerMix);
        end;
        Rounded.Add(Keys.Last);
        Keys.Clear;
        Keys.AddRange(Rounded);
      end;

    Distance := 0;
    for I := 1 to Keys.Count - 1 do
      Distance := Distance + Keys[I - 1].Distance(Keys[I]);
    FDistance := Max(1.0, Distance);
    Count := EnsureRange(Ceil(FDistance / Max(1.25, Min(FHalfWidth, FHalfHeight) * 0.19)), 2, 2600);
    FStep := FDistance / Count;
    SetLength(FPoses, Count + 1);
    Segment := 1;
    Traversed := 0;
    A := Keys[0];
    B := Keys[1];
    SegmentLength := A.Distance(B);
    for I := 0 to Count do
    begin
      Wanted := I * FStep;
      while (Segment < Keys.Count - 1) and (Wanted > Traversed + SegmentLength) do
      begin
        Traversed := Traversed + SegmentLength;
        Inc(Segment);
        A := B;
        B := Keys[Segment];
        SegmentLength := A.Distance(B);
      end;
      Heading := B - A;
      FPoses[I].Center := A + Heading * Clamp01((Wanted - Traversed) / Max(0.001, SegmentLength));
      Tilt := 0.14 * Sin(Wanted * 0.09) + 0.17 * (2 * Heading.X * Heading.Y) /
        Max(0.001, Sqr(SegmentLength));
      FPoses[I].Cosine := Cos(Tilt);
      FPoses[I].Sine := Sin(Tilt);
    end;
  finally
    Rounded.Free;
    Keys.Free;
  end;
end;

procedure TStainCleaning.Deposit(var Pressure: TArray<Integer>; Index, Direction: Integer);
var
  Pose: TToolPose;
  DX, DY, U, V, Edge, Weight, InvWidth, InvHeight: Single;
  Left, Right, X, Y, Cell, Amount: Integer;
begin
  Pose := FPoses[Index];
  Left := Max(FDirty.Left, Floor(Pose.Center.X) - FExtent);
  Right := Min(FDirty.Right - 1, Ceil(Pose.Center.X) + FExtent);
  Weight := Min(120, 87 * FStep / Min(FHalfWidth, FHalfHeight));
  InvWidth := 1 / FHalfWidth;
  InvHeight := 1 / FHalfHeight;
  for Y := Max(FDirty.Top, Floor(Pose.Center.Y) - FExtent) to
    Min(FDirty.Bottom - 1, Ceil(Pose.Center.Y) + FExtent) do
  begin
    DY := Y + 0.5 - Pose.Center.Y;
    Cell := (Y - FDirty.Top) * FPitch + Left - FDirty.Left;
    for X := Left to Right do
    begin
      DX := X + 0.5 - Pose.Center.X;
      U := (DX * Pose.Cosine + DY * Pose.Sine) * InvWidth;
      V := (DY * Pose.Cosine - DX * Pose.Sine) * InvHeight;
      Edge := ToolEdge(FTool, U, V);
      if Edge < 1 then
      begin
        Amount := Round(Ease((1 - Edge) * 1.72) * Weight);
        Inc(Pressure[Cell], Direction * Amount);
      end;
      Inc(Cell);
    end;
  end;
end;

procedure TStainCleaning.MovePrefix(ToStep: Integer);
var
  I: Integer;
begin
  // 接触圧を整数で足し引きし、逆シークでも同じ履歴になる。
  if FPrefixStep - ToStep > ToStep then
  begin
    FillChar(FPrefix[0], Length(FPrefix) * SizeOf(Integer), 0);
    FPrefixStep := 0;
  end;
  for I := FPrefixStep + 1 to ToStep do Deposit(FPrefix, I, 1);
  for I := FPrefixStep downto ToStep + 1 do Deposit(FPrefix, I, -1);
  FPrefixStep := ToStep;
end;

procedure TStainCleaning.BuildCleaned(Passes, Step: Integer; const DirtyLayer: TStainLayer;
  var Cleaned: TStainLayer);
var
  I, X, Y, Index, PrefixStep, Pressure, Remaining, CompletedPasses: Integer;
  Pixel: TPIXEL_RGBA;
  Reverse: Boolean;
begin
  if (FLastPass = Passes) and (FLastStep = Step) then Exit;
  Reverse := Odd(Passes);
  PrefixStep := Step;
  if Reverse then PrefixStep := High(FPoses) - Step;
  if (Passes > 0) and (FFull = nil) then
  begin
    MovePrefix(High(FPoses));
    FFull := Copy(FPrefix);
  end;
  MovePrefix(PrefixStep);
  Cleaned.Bounds := DirtyLayer.Bounds;
  SetLength(Cleaned.Pixels, Length(DirtyLayer.Pixels));
  Move(DirtyLayer.Pixels[0], Cleaned.Pixels[0], Length(DirtyLayer.Pixels) * SizeOf(TPIXEL_RGBA));
  CompletedPasses := Passes + Ord(Reverse);
  I := 0;
  for Y := FDirty.Top to FDirty.Bottom - 1 do
  begin
    Index := Y * FWidth + FDirty.Left;
    for X := FDirty.Left to FDirty.Right - 1 do
    begin
      Pressure := FPrefix[I];
      if Reverse then Pressure := -Pressure;
      if CompletedPasses > 0 then Inc(Pressure, CompletedPasses * FFull[I]);
      Pixel := DirtyLayer.Pixels[Index];
      if (Pixel.A <> 0) and (Pressure > 0) then
      begin
        Remaining := 20400 div (80 + (Pressure * FGrain[I]) div 128);
        Pixel.R := MulByte(Pixel.R, Remaining);
        Pixel.G := MulByte(Pixel.G, Remaining);
        Pixel.B := MulByte(Pixel.B, Remaining);
        Pixel.A := MulByte(Pixel.A, Remaining);
        Cleaned.Pixels[Index] := Pixel;
      end;
      Inc(I);
      Inc(Index);
    end;
  end;
  FLastPass := Passes;
  FLastStep := Step;
end;

procedure TStainCleaning.DrawTool(const Pose: TToolPose; Opacity: Single; var Layer: TStainLayer);
var
  DX, DY, U, V, Edge, ShadowEdge, Alpha, Shadow, Shade, Fold, Fiber, Grain,
    R, G, B, InvWidth, InvHeight: Single;
  X, Y, Index, Size: Integer;
  Pixel: TPIXEL_RGBA;
begin
  Layer.Bounds := Default(TRect);
  if Opacity <= 0 then Exit;
  Layer.Bounds := Rect(Max(0, Floor(Pose.Center.X) - FExtent),
    Max(0, Floor(Pose.Center.Y) - FExtent), Min(FWidth, Ceil(Pose.Center.X) + FExtent + 1),
    Min(FHeight, Ceil(Pose.Center.Y) + FExtent + 1));
  if Layer.Bounds.IsEmpty then Exit;
  Size := Layer.Bounds.Width * Layer.Bounds.Height;
  if Length(Layer.Pixels) < Size then SetLength(Layer.Pixels, Size);
  InvWidth := 1 / FHalfWidth;
  InvHeight := 1 / FHalfHeight;
  Index := 0;
  for Y := Layer.Bounds.Top to Layer.Bounds.Bottom - 1 do
  begin
    DY := Y + 0.5 - Pose.Center.Y;
    for X := Layer.Bounds.Left to Layer.Bounds.Right - 1 do
    begin
      DX := X + 0.5 - Pose.Center.X;
      U := (DX * Pose.Cosine + DY * Pose.Sine) * InvWidth;
      V := (DY * Pose.Cosine - DX * Pose.Sine) * InvHeight;
      Edge := ToolEdge(FTool, U, V);
      ShadowEdge := ToolEdge(FTool, U - 0.07, V - 0.17);
      Shadow := Ease((1.13 - ShadowEdge) * 3.75) * 0.27;
      Alpha := Clamp01((1.01 - Edge) * Min(40, FHalfHeight));
      if Alpha > 0 then
      begin
        Grain := CellValue(Floor(U * FHalfWidth), Floor(V * FHalfHeight), FSeed xor $CFAD8);
        case FTool of
          tkRag:
            begin
              Fold := Abs(Sin(U * 6.2 + V * 3.7 + U * V * 2.5));
              Shade := 0.56 + 0.30 * Fold + 0.14 * Grain;
              R := 222 * Shade;
              G := 210 * Shade;
              B := 181 * Shade;
            end;
          tkCloth:
            begin
              Fold := Sin((V + U * U * 0.30) * 8.2) * 0.08;
              Fiber := Ease((0.94 - Edge) * 54);
              Shade := 0.74 + Fold + 0.15 * Fiber + 0.10 * Grain;
              R := 93 * Shade;
              G := 190 * Shade;
              B := 214 * Shade;
            end;
        else
          Shade := 0.77 + 0.23 * Sqr(Grain);
          if V > 0.55 + U * 0.085 then
          begin
            R := 38 * Shade;
            G := 122 * Shade;
            B := 96 * Shade;
          end
          else
          begin
            R := 239 * Shade;
            G := 197 * Shade;
            B := 75 * Shade;
          end;
        end;
        Pixel := LayerPixel(R, G, B, Alpha * Opacity);
      end
      else
        Pixel := Default(TPIXEL_RGBA);
      // 接触面の陰だけで位置を示し、柄や手は合成しない。
      Pixel.A := Min(255, Pixel.A + Round(255 * Shadow * (1 - Alpha) * Opacity));
      Layer.Pixels[Index] := Pixel;
      Inc(Index);
    end;
  end;
end;

procedure TStainCleaning.Render(Elapsed, Duration: Double; const Settings: TWipeSettings;
  const DirtyLayer: TStainLayer; var Cleaned, ToolLayer: TStainLayer);
var
  Passes, Step, Current, Next: Integer;
  Travel, Fraction, Phase, Turn, Delta, Fade, Blend: Single;
  Pose: TToolPose;
begin
  Travel := Elapsed * Max(FWidth, FHeight) * 1.50 * Settings.Speed / FDistance;
  if Settings.Kind in [wkCircular, wkDiagonal] then
  begin
    // 中心へ向かう経路は中心で止まり、清掃終了時に退出する。
    Passes := 0;
    Fraction := Min(Travel, 1.0);
  end
  else
  begin
    Passes := Floor(Travel);
    Fraction := Travel - Passes;
  end;
  // 折り返しの直前と直後を減速し、停止位置で道具が跳ねないようにする。
  Turn := Min(0.15, 10 / FDistance);
  if Fraction < Turn then Fraction := Fraction * Fraction / Turn
  else if Fraction > 1 - Turn then Fraction := 1 - Sqr(1 - Fraction) / Turn;
  Phase := Fraction * High(FPoses);
  Step := EnsureRange(Floor(Phase), 0, High(FPoses));
  BuildCleaned(Passes, Step, DirtyLayer, Cleaned);
  if Odd(Passes) then Phase := High(FPoses) - Phase;
  Current := EnsureRange(Floor(Phase), 0, High(FPoses));
  Next := Min(Current + 1, High(FPoses));
  Blend := Phase - Current;
  Pose.Center := FPoses[Current].Center + (FPoses[Next].Center - FPoses[Current].Center) * Blend;
  Pose.Cosine := FPoses[Current].Cosine + (FPoses[Next].Cosine - FPoses[Current].Cosine) * Blend;
  Pose.Sine := FPoses[Current].Sine + (FPoses[Next].Sine - FPoses[Current].Sine) * Blend;
  Delta := Min(0.32, Duration * 0.24);
  Fade := Ease(Min(Elapsed, Duration - Elapsed) / Delta);
  DrawTool(Pose, Fade, ToolLayer);
end;

end.
