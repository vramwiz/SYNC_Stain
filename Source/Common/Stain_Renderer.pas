unit Stain_Renderer;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// オブジェクト内の時刻から汚れ、拭き掃除、完了演出の画素を生成する。

interface

uses System.Types, Stain_Style, Stain_Strokes, Stain_Cleaning;

type
  TStainRenderer = class
  private
    FGridWidth, FGridHeight: Integer;
    FStrokes: TStainStrokes;
    FStainSettings: TStainSettings;
    FWipeSettings: TWipeSettings;
    FDirty, FCleaned, FTool, FFinish: TStainLayer;
    FBounds: TRect;
    FValid, FHasStain, FWipeValid: Boolean;
    FCleaning: TStainCleaning;
    function HaveSurface(Width, Height: Integer; const Settings: TStainSettings): Boolean;
    procedure BuildFinish(Progress: Single; const Settings: TStainSettingsSet);
  public
    destructor Destroy; override;
    // 参照を共有する点列。設定後は呼出側でも点を書き換えない。
    procedure SetStrokes(const Strokes: TStainStrokes);
    // 表面と道具を別レイヤーに返す。配列は次の Render まで有効。
    function Render(Width, Height: Integer; Time: Double; const Settings: TStainSettingsSet;
      out Surface, Tool: TStainLayer): Boolean;
    property GridWidth: Integer read FGridWidth;
    property GridHeight: Integer read FGridHeight;
  end;

// RGBA8 の画像をその場で更新する。KeepAlpha は透明領域に付着するのを防ぐ。
procedure CompositeLayer(var Image: TStainPixels; Width, Height, GridWidth, GridHeight: Integer;
  const Layer: TStainLayer; KeepAlpha: Boolean);

implementation

uses System.Math, AviUtl2FilterTypes, Stain_Surface;

const
  MaxGridSide = 896;

type
  TSampleAxis = record
    First, Last, Weight: Integer;
  end;

destructor TStainRenderer.Destroy;
begin
  FCleaning.Free;
  inherited;
end;

procedure TStainRenderer.SetStrokes(const Strokes: TStainStrokes);
begin
  FStrokes := Strokes;
  FValid := False;
end;

function TStainRenderer.HaveSurface(Width, Height: Integer; const Settings: TStainSettings): Boolean;
var
  Scale: Double;
  GridWidth, GridHeight: Integer;
begin
  Scale := Min(1.0, MaxGridSide / Max(Width, Height));
  GridWidth := Max(1, Round(Width * Scale));
  GridHeight := Max(1, Round(Height * Scale));
  if not FValid or (FGridWidth <> GridWidth) or (FGridHeight <> GridHeight) or
    not SameStain(FStainSettings, Settings) then
  begin
    FValid := False;
    FWipeValid := False;
    FGridWidth := GridWidth;
    FGridHeight := GridHeight;
    FHasStain := BuildSurface(GridWidth, GridHeight, Settings, FStrokes, FDirty, FBounds);
    FStainSettings := Settings;
    FValid := True;
  end;
  Result := FHasStain;
end;

procedure TStainRenderer.BuildFinish(Progress: Single; const Settings: TStainSettingsSet);
var
  W, H, X, Y, I, CX, CY, Radius, DX, DY, X0, X1, Y0, Y1: Integer;
  Light, Band, Pulse, PointAge, WidthScale, HeightScale, U, V, Star, Strength: Single;
  Pixel: TPIXEL_RGBA;
  Seed: Cardinal;
begin
  W := FGridWidth;
  H := FGridHeight;
  FFinish.Bounds := Rect(0, 0, W, H);
  SetLength(FFinish.Pixels, W * H);
  Strength := Settings.FinishStrength;
  if Settings.Finish = fkSparkles then
  begin
    FillChar(FFinish.Pixels[0], W * H * SizeOf(TPIXEL_RGBA), 0);
    Seed := Settings.Stain.Seed xor $4A186;
    for I := 0 to 17 do
    begin
      PointAge := (Progress - (0.12 + CellValue(I, 2, Seed) * 0.68)) * 3.8;
      Pulse := Ease(1 - Abs(PointAge)) * Strength;
      if Pulse <= 0 then Continue;
      CX := FBounds.Left + Round(CellValue(I, 0, Seed) * (FBounds.Width - 1));
      CY := FBounds.Top + Round(CellValue(I, 1, Seed) * (FBounds.Height - 1));
      Radius := Max(3, Round(Min(W, H) * (0.021 + CellValue(I, 3, Seed) * 0.051)));
      X0 := Max(0, CX - Radius);
      X1 := Min(W - 1, CX + Radius);
      Y0 := Max(0, CY - Radius);
      Y1 := Min(H - 1, CY + Radius);
      for Y := Y0 to Y1 do
        for X := X0 to X1 do
        begin
          DX := Abs(X - CX);
          DY := Abs(Y - CY);
          U := DX / Radius;
          V := DY / Radius;
          // Twinkle と同じく光条と芯、周囲に落ちる光を重ねる。
          Star := Max(Ease(1 - U) * Ease(1 - V * (7 + 12 * U)),
            Ease(1 - V) * Ease(1 - U * (7 + 12 * V)));
          Star := (Star + 0.34 * Ease(1 - 2.2 * Hypot(U, V))) * Pulse;
          Pixel := LayerPixel(255, 255, 255, Star);
          if Pixel.A > FFinish.Pixels[Y * W + X].A then FFinish.Pixels[Y * W + X] := Pixel;
        end;
    end;
    Exit;
  end;
  WidthScale := 1 / W;
  HeightScale := 1 / H;
  Pulse := Ease(Min(Progress * 5, (1 - Progress) * 3.2)) * Strength;
  Band := Progress * 1.82 - 0.23;
  for Y := 0 to H - 1 do
  begin
    V := (Y + 0.5) * HeightScale;
    for X := 0 to W - 1 do
    begin
      U := (X + 0.5) * WidthScale;
      if Settings.Finish = fkGloss then
      begin
        Light := Abs(U + 0.36 * (1 - V) - Band);
        Light := 0.78 * Ease(1 - Light * 38) + 0.28 * Ease(1 - Light * 12);
      end
      else
        Light := 0.27 + Ease(1 - 1.13 * (Sqr(U - 0.48) + Sqr(V - 0.43))) * 0.30;
      FFinish.Pixels[Y * W + X] := LayerPixel(255, 255, 255, Light * Pulse);
    end;
  end;
end;

function TStainRenderer.Render(Width, Height: Integer; Time: Double;
  const Settings: TStainSettingsSet; out Surface, Tool: TStainLayer): Boolean;
const
  TimeEpsilon = 1E-9;
var
  Elapsed, FinishTime: Double;
  Cleaning, Finishing: Boolean;
begin
  Surface := Default(TStainLayer);
  Tool := Default(TStainLayer);
  Result := False;
  if (Width <= 0) or (Height <= 0) then Exit;
  if IsNan(Time) or IsInfinite(Time) then Time := 0;
  Elapsed := Max(0, Time) - Settings.Delay;
  FinishTime := Elapsed - Settings.Duration;
  Cleaning := (Settings.Wipe.Kind <> wkNone) and (Elapsed >= 0) and (FinishTime < -TimeEpsilon);
  Finishing := (Settings.Wipe.Kind <> wkNone) and (FinishTime >= -TimeEpsilon);
  if Finishing and ((Settings.Finish = fkNone) or (Settings.FinishStrength <= 0) or
    (FinishTime <= 0) or (FinishTime >= Settings.FinishDuration - TimeEpsilon)) then Exit;
  if not HaveSurface(Width, Height, Settings.Stain) then Exit;
  if Finishing then
  begin
    BuildFinish(Clamp01(FinishTime / Settings.FinishDuration), Settings);
    Surface := FFinish;
  end
  else if Cleaning then
  begin
    if not FWipeValid or not SameWipe(FWipeSettings, Settings.Wipe) then
    begin
      FWipeValid := False;
      if FCleaning = nil then FCleaning := TStainCleaning.Create;
      FCleaning.Configure(FGridWidth, FGridHeight, FBounds, StainTool[Settings.Stain.Kind],
        Settings.Stain.Seed, Settings.Wipe);
      FWipeSettings := Settings.Wipe;
      FWipeValid := True;
    end;
    FCleaning.Render(Elapsed, Settings.Duration, Settings.Wipe, FDirty, FCleaned, FTool);
    Surface := FCleaned;
    Tool := FTool;
  end
  else
    Surface := FDirty;
  Result := True;
end;

function AxisSample(Pixel, Size, GridSize, First, Last: Integer): TSampleAxis;
var
  Value, Base: Integer;
begin
  Value := ((Int64(Pixel * 2 + 1) * GridSize) shl 7) div Size - 128;
  Base := Value shr 8;
  if Value < 0 then Base := -1;
  Result.First := EnsureRange(Base, First, Last) - First;
  Result.Last := EnsureRange(Base + 1, First, Last) - First;
  Result.Weight := Value and 255;
end;

function MixChannel(A, B, C, D, H, V: Integer): Integer; inline;
var
  Top, Bottom: Integer;
begin
  Top := (A shl 8) + (B - A) * H;
  Bottom := (C shl 8) + (D - C) * H;
  Result := ((Top shl 8) + (Bottom - Top) * V + 32768) shr 16;
end;

function SampleLayer(const Layer: TStainLayer; const Horizontal, Vertical: TSampleAxis): TPIXEL_RGBA; inline;
var
  Upper, Lower: Integer;
  A, B, C, D: TPIXEL_RGBA;
begin
  Upper := Vertical.First * Layer.Bounds.Width;
  Lower := Vertical.Last * Layer.Bounds.Width;
  A := Layer.Pixels[Upper + Horizontal.First];
  B := Layer.Pixels[Upper + Horizontal.Last];
  C := Layer.Pixels[Lower + Horizontal.First];
  D := Layer.Pixels[Lower + Horizontal.Last];
  Result.A := MixChannel(A.A, B.A, C.A, D.A, Horizontal.Weight, Vertical.Weight);
  if Result.A = 0 then Exit;
  Result.R := MixChannel(A.R, B.R, C.R, D.R, Horizontal.Weight, Vertical.Weight);
  Result.G := MixChannel(A.G, B.G, C.G, D.G, Horizontal.Weight, Vertical.Weight);
  Result.B := MixChannel(A.B, B.B, C.B, D.B, Horizontal.Weight, Vertical.Weight);
end;

procedure CompositeLayer(var Image: TStainPixels; Width, Height, GridWidth, GridHeight: Integer;
  const Layer: TStainLayer; KeepAlpha: Boolean);
var
  Left, Top, Right, Bottom, X, Y, Index, Rest, BaseAlpha, OutAlpha: Integer;
  Src: TPIXEL_RGBA;
  Dest: PPIXEL_RGBA;
  Horizontal: TArray<TSampleAxis>;
  Vertical: TSampleAxis;
  Unscaled: Boolean;
begin
  if Layer.Bounds.IsEmpty then Exit;
  Left := Ceil(Layer.Bounds.Left * (Width / GridWidth) - 0.5);
  Top := Ceil(Layer.Bounds.Top * (Height / GridHeight) - 0.5);
  Right := Ceil(Layer.Bounds.Right * (Width / GridWidth) - 0.5);
  Bottom := Ceil(Layer.Bounds.Bottom * (Height / GridHeight) - 0.5);
  Unscaled := (GridWidth = Width) and (GridHeight = Height);
  if not Unscaled then
  begin
    SetLength(Horizontal, Right - Left);
    for X := Left to Right - 1 do
      Horizontal[X - Left] := AxisSample(X, Width, GridWidth, Layer.Bounds.Left, Layer.Bounds.Right - 1);
  end;
  for Y := Top to Bottom - 1 do
  begin
    if not Unscaled then
      Vertical := AxisSample(Y, Height, GridHeight, Layer.Bounds.Top, Layer.Bounds.Bottom - 1);
    Dest := @Image[Y * Width + Left];
    Index := (Y - Top) * Layer.Bounds.Width;
    for X := Left to Right - 1 do
    begin
      if not KeepAlpha or (Dest.A <> 0) then
      begin
        if Unscaled then Src := Layer.Pixels[Index]
        else Src := SampleLayer(Layer, Horizontal[X - Left], Vertical);
        if Src.A <> 0 then
        begin
          Rest := 255 - Src.A;
          if KeepAlpha or (Dest.A = 255) then
          begin
            Dest.R := Src.R + MulByte(Dest.R, Rest);
            Dest.G := Src.G + MulByte(Dest.G, Rest);
            Dest.B := Src.B + MulByte(Dest.B, Rest);
          end
          else
          begin
            BaseAlpha := MulByte(Dest.A, Rest);
            OutAlpha := Src.A + BaseAlpha;
            Dest.R := (Src.R * 255 + Dest.R * BaseAlpha + OutAlpha div 2) div OutAlpha;
            Dest.G := (Src.G * 255 + Dest.G * BaseAlpha + OutAlpha div 2) div OutAlpha;
            Dest.B := (Src.B * 255 + Dest.B * BaseAlpha + OutAlpha div 2) div OutAlpha;
            Dest.A := OutAlpha;
          end;
        end;
      end;
      Inc(Index);
      Inc(Dest);
    end;
  end;
end;

end.
