unit Stain_Style;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 汚れと掃除の設定、表示名、描画ユニット間で共有する画素形式を定義する。

interface

uses System.Types, AviUtl2FilterTypes;

type
  TStainKind = (skMud, skSpot, skMold, skRust, skDust, skScale, skSoot, skFinger);
  TWipeKind = (wkNone, wkFollow, wkReturn, wkVertical, wkHorizontal, wkCircular, wkDiagonal);
  TWipeStartCorner = (wcTopLeft, wcTopRight, wcBottomRight, wcBottomLeft);
  TCircleWipeDirection = (cdClockwise, cdCounterClockwise);
  TFinishKind = (fkNone, fkGloss, fkSparkles, fkGlow);
  TToolKind = (tkRag, tkCloth, tkSponge);

  TStainSettings = record
    Kind: TStainKind;
    LocalStrength, GlobalStrength, Spread, Density: Single; // 1 = 100%
    Seed: Cardinal;
  end;

  TWipeSettings = record
    Kind: TWipeKind;
    StartCorner: TWipeStartCorner;
    CircleDirection: TCircleWipeDirection;
    Speed, Width, ToolSize: Single; // 1 = 100%
  end;

  TStainSettingsSet = record
    Stain: TStainSettings;
    Wipe: TWipeSettings;
    Delay, Duration, FinishDuration: Double; // オブジェクト内の秒。
    Finish: TFinishKind;
    FinishStrength: Single;
  end;

  TStainPixels = TArray<TPIXEL_RGBA>;
  TStainLayer = record
    Bounds: TRect; // 左上を含み、右下を含まない描画格子上の範囲。
    Pixels: TStainPixels; // RGBA8、乗算済みアルファ。先頭から Bounds.Width * Bounds.Height 画素。
  end;

const
  StainNames: array[TStainKind] of PWideChar =
    ('泥', 'シミ', 'カビ', 'サビ', 'ほこり', '水垢', 'すす', '手垢');
  FinishNames: array[TFinishKind] of PWideChar =
    ('演出なし', '斜めの光沢', 'キラキラ', '柔らかな発光');
  StainTool: array[TStainKind] of TToolKind =
    (tkRag, tkCloth, tkSponge, tkCloth, tkCloth, tkSponge, tkRag, tkCloth);

// 範囲と各項目の変化を比較する。浮動小数の丸めは項目読取時に統一する。
function SameStain(const A, B: TStainSettings): Boolean;
function SameWipe(const A, B: TWipeSettings): Boolean;
// 固定座標とシードから [0,1) の疑似乱数を求める。
function CellValue(X, Y: Integer; Seed: Cardinal): Single;
// 色を乗算済み RGBA に量子化する。色は 0..255、不透明度は 0..1。
function LayerPixel(R, G, B, Alpha: Single): TPIXEL_RGBA; inline;
function Clamp01(Value: Single): Single; inline;
function Ease(Value: Single): Single; inline;
function MulByte(A, B: Integer): Integer; inline;

implementation

function SameStain(const A, B: TStainSettings): Boolean;
begin
  Result := (A.Kind = B.Kind) and (A.LocalStrength = B.LocalStrength) and
    (A.GlobalStrength = B.GlobalStrength) and (A.Spread = B.Spread) and
    (A.Density = B.Density) and (A.Seed = B.Seed);
end;

function SameWipe(const A, B: TWipeSettings): Boolean;
begin
  Result := (A.Kind = B.Kind) and (A.StartCorner = B.StartCorner) and
    (A.CircleDirection = B.CircleDirection) and (A.Speed = B.Speed) and
    (A.Width = B.Width) and (A.ToolSize = B.ToolSize);
end;

function CellValue(X, Y: Integer; Seed: Cardinal): Single;
var
  Hash: Cardinal;
begin
  Hash := Cardinal((UInt64(Cardinal(X)) * 73856093 xor
    UInt64(Cardinal(Y)) * 19349663 xor UInt64(Seed) * 83492791) and $FFFFFFFF);
  Hash := Cardinal((UInt64(Hash xor (Hash shr 16)) * $7FEB352D) and $FFFFFFFF);
  Hash := Cardinal((UInt64(Hash xor (Hash shr 15)) * $846CA68B) and $FFFFFFFF);
  Result := ((Hash xor (Hash shr 16)) shr 8) * (1 / 16777216);
end;

function Clamp01(Value: Single): Single;
begin
  if Value <= 0 then Exit(0);
  if Value >= 1 then Exit(1);
  Result := Value;
end;

function Ease(Value: Single): Single;
begin
  Value := Clamp01(Value);
  Result := Value * Value * (3 - 2 * Value);
end;

function MulByte(A, B: Integer): Integer;
var
  Product: Integer;
begin
  Product := A * B + 128;
  Result := (Product + (Product shr 8)) shr 8;
end;

function LayerPixel(R, G, B, Alpha: Single): TPIXEL_RGBA;
begin
  Result.A := Round(255 * Clamp01(Alpha));
  Result.R := Round(R * (Result.A / 255));
  Result.G := Round(G * (Result.A / 255));
  Result.B := Round(B * (Result.A / 255));
end;

end.
