unit Stain_Surface;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 固定座標に汚れを生成する。局所の距離場と全体の質感を合成した画素を返す。

interface

uses System.Types, Stain_Style, Stain_Strokes;

// Layer は呼出側の再利用バッファ。DirtyBounds は実際に不透明度がある格子範囲。
function BuildSurface(Width, Height: Integer; const Settings: TStainSettings;
  const Strokes: TStainStrokes; var Layer: TStainLayer; out DirtyBounds: TRect): Boolean;

implementation

uses System.Math, AviUtl2FilterTypes;

type
  TDistances = TArray<Word>;
  TNoiseGrid = record
    Cells: TArray<Single>;
    Columns: Integer;
    Frequency: Single;
    procedure Build(Width, Height: Integer; Size: Single; Seed: Cardinal);
    function Sample(X, Y: Integer): Single;
  end;

  TRgb = record
    R, G, B: Integer;
  end;
  TPalette = record
    Dark, Light: TRgb;
  end;

const
  Palettes: array[TStainKind] of TPalette = (
    (Dark:(R:45; G:26; B:14); Light:(R:155; G:108; B:66)),
    (Dark:(R:70; G:35; B:22); Light:(R:168; G:115; B:69)),
    (Dark:(R:19; G:25; B:16); Light:(R:108; G:122; B:56)),
    (Dark:(R:74; G:29; B:19); Light:(R:218; G:104; B:44)),
    (Dark:(R:152; G:147; B:132); Light:(R:246; G:238; B:221)),
    (Dark:(R:153; G:169; B:165); Light:(R:248; G:249; B:230)),
    (Dark:(R:12; G:13; B:15); Light:(R:88; G:82; B:73)),
    (Dark:(R:124; G:110; B:83); Light:(R:233; G:224; B:199)));

procedure TNoiseGrid.Build(Width, Height: Integer; Size: Single; Seed: Cardinal);
var
  X, Y, Rows: Integer;
begin
  Frequency := 1 / Max(1.4, Size);
  Columns := Ceil(Width * Frequency) + 2;
  Rows := Ceil(Height * Frequency) + 2;
  SetLength(Cells, Rows * Columns);
  for Y := 0 to Rows - 1 do
    for X := 0 to Columns - 1 do
      Cells[Y * Columns + X] := CellValue(X, Y, Seed);
end;

function TNoiseGrid.Sample(X, Y: Integer): Single;
var
  GX, GY, FX, FY, Upper, Lower: Single;
  CX, CY, Index: Integer;
begin
  GX := X * Frequency;
  GY := Y * Frequency;
  CX := Trunc(GX);
  CY := Trunc(GY);
  FX := Ease(GX - CX);
  FY := Ease(GY - CY);
  Index := CY * Columns + CX;
  Upper := Cells[Index] + (Cells[Index + 1] - Cells[Index]) * FX;
  Inc(Index, Columns);
  Lower := Cells[Index] + (Cells[Index + 1] - Cells[Index]) * FX;
  Result := Upper + (Lower - Upper) * FY;
end;

procedure Trace(var Distances: TDistances; Pitch, X, Y, ToX, ToY: Integer);
var
  DX, DY, StepX, StepY, Error, StepError: Integer;
begin
  DX := Abs(ToX - X);
  DY := -Abs(ToY - Y);
  StepX := 1;
  StepY := 1;
  if ToX < X then StepX := -1;
  if ToY < Y then StepY := -1;
  Error := DX + DY;
  repeat
    Distances[(Y + 1) * Pitch + (X + 1)] := 0;
    if (X = ToX) and (Y = ToY) then Break;
    StepError := 2 * Error;
    if StepError >= DY then
    begin
      Inc(Error, DY);
      Inc(X, StepX);
    end;
    if StepError <= DX then
    begin
      Inc(Error, DX);
      Inc(Y, StepY);
    end;
  until False;
end;

function StrokeDistances(Width, Height: Integer; const Strokes: TStainStrokes): TDistances;
var
  Stroke: TStainStroke;
  Point: TPointF;
  Pitch, X, Y, LastX, LastY, Index: Integer;
begin
  Pitch := Width + 2;
  SetLength(Result, Pitch * (Height + 2));
  FillChar(Result[0], Length(Result) * SizeOf(Word), $FF);
  for Stroke in Strokes do
  begin
    LastX := Round(Stroke[0].X * (Width - 1));
    LastY := Round(Stroke[0].Y * (Height - 1));
    for Point in Stroke do
    begin
      X := Round(Point.X * (Width - 1));
      Y := Round(Point.Y * (Height - 1));
      Trace(Result, Pitch, LastX, LastY, X, Y);
      LastX := X;
      LastY := Y;
    end;
  end;
  // 縦横に3、斜めに4の重みを使い、交差部でも汚れの強さを加算しない。
  for Y := 1 to Height do
    for X := 1 to Width do
    begin
      Index := Y * Pitch + X;
      Result[Index] := Min(Result[Index], Min(Min(Result[Index - 1], Result[Index - Pitch]) + 3,
        Min(Result[Index - Pitch - 1], Result[Index - Pitch + 1]) + 4));
    end;
  for Y := Height downto 1 do
    for X := Width downto 1 do
    begin
      Index := Y * Pitch + X;
      Result[Index] := Min(Result[Index], Min(Min(Result[Index + 1], Result[Index + Pitch]) + 3,
        Min(Result[Index + Pitch - 1], Result[Index + Pitch + 1]) + 4));
    end;
end;

procedure SpotCoordinates(X, Y: Integer; Spacing, Wide, Medium, Detail: Single; Seed: Cardinal;
  out U, V, Variant: Single);
var
  CX, CY: Integer;
  GX, GY: Single;
begin
  GX := (X * 0.89 + Y * 0.46) / Spacing + 1.38 * Wide + 0.62 * Medium;
  GY := (Y * 0.89 - X * 0.46) / Spacing + 1.28 * Medium + 0.40 * Detail;
  CX := Floor(GX);
  CY := Floor(GY);
  U := GX - CX - (0.27 + CellValue(CX, CY, Seed xor $1D221) * 0.46);
  V := GY - CY - (0.27 + CellValue(CX, CY, Seed xor $6037) * 0.46);
  Variant := CellValue(CX, CY, Seed xor $3895);
end;

procedure TextureAt(Kind: TStainKind; X, Y: Integer; Wide, Medium, Detail, Grain,
  Scale, Density: Single; Seed: Cardinal; out Local, Global, Tint: Single);
var
  U, V, Variant, Spot, Edge, Ridge, Threshold, Cluster: Single;
begin
  Threshold := 0.16 * (1 - Density);
  case Kind of
    skMud:
      begin
        SpotCoordinates(X, Y, Max(4, Scale * 0.065), Wide, Medium, Detail, Seed, U, V, Variant);
        Cluster := Ease((Wide * 0.55 + Medium * 0.38 + Variant * 0.30 - 0.43 - Threshold) * 2.7);
        Spot := Ease((0.019 + 0.081 * Sqr(Variant) - Sqr(U) - Sqr(V) * 1.12) * 28) * Cluster;
        Local := 0.56 * Ease((Medium + Detail * 0.32 - 0.30 - Threshold) * 2.6) + 0.41 * Spot;
        Global := 0.16 + 0.44 * Ease((Wide * 0.55 + Medium * 0.45 - 0.18 - Threshold) * 1.8);
        Tint := 0.22 + Detail * 0.43 + Grain * 0.26 - Spot * 0.18;
      end;
    skSpot:
      begin
        Edge := Wide * 0.49 + Medium * 0.42 + Detail * 0.09 - Threshold;
        Ridge := Ease(1 - Abs(Edge - 0.48) * 16);
        Local := 0.17 + Ease((Edge - 0.33) * 4.1) * 0.48 + Ridge * 0.28;
        Global := 0.10 + Ease((Edge - 0.16) * 2.3) * 0.52 + Ridge * 0.13;
        Tint := 0.20 + Medium * 0.57 - Ridge * 0.15;
      end;
    skMold:
      begin
        SpotCoordinates(X, Y, Max(4, Scale * 0.038), Wide, Medium, Detail, Seed, U, V, Variant);
        Cluster := Ease((Wide * 0.66 + Medium * 0.38 + Variant * 0.30 - 0.55 - Threshold) * 4.4);
        Spot := Sqr(U) * 0.78 + Sqr(V) * 1.13 + (Grain - 0.5) * 0.03;
        Edge := 0.015 + Variant * 0.050 + Medium * 0.030 - Threshold * 0.16;
        Ridge := Ease((Edge - Spot) * 30) * Cluster;
        Local := Ridge * (0.72 + Detail * 0.33) + 0.44 * Ease((Wide + Medium * 0.46 - 0.43) * 2.5);
        Global := 0.07 + 0.91 * Ridge + 0.16 * Ease((Wide + Medium * 0.52 - 0.44) * 2.6);
        Tint := 0.29 * Grain + 0.47 * Detail + 0.18 * (1 - Ridge);
      end;
    skRust:
      begin
        Edge := Medium * 0.45 + Detail * 0.37 + Grain * 0.18 - Threshold;
        Ridge := Ease((Edge - 0.29) * 2.85);
        Local := 0.14 + 0.82 * Ridge;
        Global := 0.10 + 0.68 * Ridge * Ease((Wide - 0.07) * 1.72);
        Tint := 0.10 + 0.59 * Detail + 0.33 * Grain;
      end;
    skDust:
      begin
        Spot := Sqr(Grain) * Grain;
        Local := 0.12 + 0.47 * Ease((Medium + Detail * 0.53 - 0.38 - Threshold) * 2.0) +
          0.36 * Spot;
        Global := 0.19 + 0.40 * Wide + 0.28 * Spot;
        Tint := 0.34 + 0.28 * Detail + 0.37 * Grain;
      end;
    skScale:
      begin
        SpotCoordinates(X, Y, Max(5, Scale * 0.104), Wide * 0.68, Medium * 0.54,
          Detail * 0.50, Seed, U, V, Variant);
        Spot := Sqr(U) * 0.91 + Sqr(V) * (0.84 + Variant * 0.38) + (Detail - 0.5) * 0.028;
        Edge := 0.014 + Sqr(Variant) * 0.063;
        Cluster := Ease((Wide * 0.40 + Medium * 0.28 + Variant * 0.44 - 0.33 - Threshold) * 3.2);
        Ridge := Ease(1 - Abs(Spot - Edge) * (33 + Variant * 25)) * Cluster;
        Local := 0.19 + 0.68 * Ridge + 0.20 * Ease((Edge - Spot) * 35);
        Global := 0.15 + Wide * 0.34 + 0.37 * Ridge;
        Tint := 0.38 + 0.55 * Ridge + 0.06 * Grain;
      end;
    skSoot:
      begin
        Edge := 0.53 * Wide + 0.27 * Medium + 0.20 * Detail - Threshold;
        Local := 0.21 + Ease((Edge - 0.15) * 2.55) * 0.76;
        Global := 0.13 + Ease((Edge - 0.11) * 2.25) * 0.69;
        Tint := 0.08 + 0.31 * Detail + 0.24 * Grain;
      end;
    skFinger:
      begin
        SpotCoordinates(X, Y, Max(8, Scale * 0.207), Wide * 0.33, Medium * 0.27,
          Detail * 0.19, Seed, U, V, Variant);
        Spot := Sqr((U + V * (Variant - 0.3)) * 1.48) + Sqr(V - U * 0.12);
        Cluster := Ease((Wide * 0.55 + Medium * 0.28 + Variant * 0.44 - 0.46 - Threshold) * 4.3);
        Ridge := Ease(1 - Spot * (6.7 + 13 * Variant)) * Cluster *
          (0.47 + 0.53 * Sin(Sqrt(Spot) * (83 + 22 * Variant) + Medium * 0.9));
        Local := 0.16 + 0.78 * Ridge + 0.22 * Ease((Medium + Wide * 0.36 - 0.42) * 2.4);
        Global := 0.13 + 0.43 * Wide + 0.30 * Ridge;
        Tint := 0.28 + 0.62 * Ridge + 0.10 * Wide;
      end;
  else
    Local := 0;
    Global := 0;
    Tint := 0;
  end;
end;

function BuildSurface(Width, Height: Integer; const Settings: TStainSettings;
  const Strokes: TStainStrokes; var Layer: TStainLayer; out DirtyBounds: TRect): Boolean;
var
  Distances: TDistances;
  Wide, Medium, Detail, Grain: TNoiseGrid;
  Palette: TPalette;
  X, Y, Index: Integer;
  Scale, Radius, Distance, LocalMask, Density, GlobalScale, Local, Global,
    Coarse, Mid, Fine, GrainValue, Tint, Alpha: Single;
  Pixel: TPIXEL_RGBA;
  HasLocal: Boolean;
begin
  DirtyBounds := Rect(Width, Height, 0, 0);
  Layer.Bounds := Rect(0, 0, Width, Height);
  HasLocal := (Length(Strokes) > 0) and (Settings.LocalStrength > 0);
  Result := False;
  if (Settings.Density <= 0) or (not HasLocal and (Settings.GlobalStrength <= 0)) then Exit;
  SetLength(Layer.Pixels, Width * Height);
  if HasLocal then Distances := StrokeDistances(Width, Height, Strokes);
  Scale := Max(Min(Width, Height), Max(Width, Height) * 0.45);
  Radius := Max(1.25, Scale * 0.070 * Settings.Spread);
  Density := Settings.Density;
  GlobalScale := Settings.GlobalStrength * (0.74 + 0.26 * Clamp01(Settings.Spread));
  Wide.Build(Width, Height, Scale * 0.185, Settings.Seed xor $890FD);
  Medium.Build(Width, Height, Scale * 0.050, Settings.Seed xor $D52C4);
  Detail.Build(Width, Height, Scale * 0.015, Settings.Seed xor $C71A);
  Grain.Build(Width, Height, Scale * 0.0035, Settings.Seed xor $F1AA4);
  Palette := Palettes[Settings.Kind];
  for Y := 0 to Height - 1 do
    for X := 0 to Width - 1 do
    begin
      Index := Y * Width + X;
      LocalMask := 0;
      Distance := 10;
      if HasLocal then
        Distance := Distances[(Y + 1) * (Width + 2) + X + 1] / (Radius * 3);
      Layer.Pixels[Index] := Default(TPIXEL_RGBA);
      if (Distance > 1.95) and (GlobalScale <= 0) then Continue;
      Coarse := Wide.Sample(X, Y);
      Mid := Medium.Sample(X, Y);
      Fine := Detail.Sample(X, Y);
      GrainValue := Grain.Sample(X, Y);
      if HasLocal then
        LocalMask := Ease((0.37 + Mid * 0.88 + Coarse * 0.52 + Fine * 0.32 - Distance) * 1.63);
      TextureAt(Settings.Kind, X, Y, Coarse, Mid, Fine, GrainValue, Scale, Density,
        Settings.Seed, Local, Global, Tint);
      Local := Clamp01(Local * LocalMask * Settings.LocalStrength * Density * 1.20);
      Global := Clamp01(Global * GlobalScale * Density);
      Alpha := Local + Global * (1 - Local);
      if Alpha < (0.5 / 255) then Continue;
      // 付着量の多いところは色も濃くする。
      Tint := Clamp01(Tint - Local * 0.13 + (1 - Global) * 0.07);
      Pixel := LayerPixel(Palette.Dark.R + (Palette.Light.R - Palette.Dark.R) * Tint,
        Palette.Dark.G + (Palette.Light.G - Palette.Dark.G) * Tint,
        Palette.Dark.B + (Palette.Light.B - Palette.Dark.B) * Tint, Alpha);
      Layer.Pixels[Index] := Pixel;
      DirtyBounds.Left := Min(DirtyBounds.Left, X);
      DirtyBounds.Top := Min(DirtyBounds.Top, Y);
      DirtyBounds.Right := Max(DirtyBounds.Right, X + 1);
      DirtyBounds.Bottom := Max(DirtyBounds.Bottom, Y + 1);
      Result := True;
    end;
end;

end.
