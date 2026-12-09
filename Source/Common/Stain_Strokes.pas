unit Stain_Strokes;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// プロジェクトに保存する自由線データ。画像の左上を (0,0) とする正規化座標を使う。

interface

uses System.Types;

type
  TStainStroke = TArray<TPointF>;
  TStainStrokes = TArray<TStainStroke>;

const
  MaxStrokeCount = 1024;
  MaxStrokePoints = 65536;

// 空文字列は自由線なし。未知の形式と不正な値は False を返し、部分的に読み込まない。
function ReadStrokes(const Data: string; out Strokes: TStainStrokes): Boolean;
// 自由線がなければ空文字列を返す。上限を超えた場合は例外を送出する。
function WriteStrokes(const Strokes: TStainStrokes): string;

implementation

uses System.Generics.Collections, System.JSON, System.SysUtils;

const
  CoordinateMax = 65535;
  MaxDataLength = 12 * MaxStrokePoints + 2 * MaxStrokeCount + 32;

function ReadCoordinate(Value: TJSONValue; out Coordinate: Single): Boolean;
var
  N: Integer;
begin
  Result := (Value is TJSONNumber) and TryStrToInt(Value.Value, N) and
    (N >= 0) and (N <= CoordinateMax);
  if Result then Coordinate := N / CoordinateMax;
end;

function ReadStrokes(const Data: string; out Strokes: TStainStrokes): Boolean;
var
  Root, Version, Entries: TJSONValue;
  Paths, Points: TJSONArray;
  Parsed: TStainStrokes;
  I, J, Count, Total: Integer;
begin
  Strokes := nil;
  if Data = '' then Exit(True);
  Result := False;
  if Length(Data) > MaxDataLength then Exit;
  Root := TJSONObject.ParseJSONValue(Data);
  try
    if not (Root is TJSONObject) then Exit;
    Version := TJSONObject(Root).GetValue('v');
    if not (Version is TJSONNumber) or (Version.Value <> '1') then Exit;
    Entries := TJSONObject(Root).GetValue('strokes');
    if not (Entries is TJSONArray) then Exit;
    Paths := TJSONArray(Entries);
    if Paths.Count > MaxStrokeCount then Exit;
    SetLength(Parsed, Paths.Count);
    Total := 0;
    for I := 0 to Paths.Count - 1 do
    begin
      if not (Paths.Items[I] is TJSONArray) then Exit;
      Points := TJSONArray(Paths.Items[I]);
      if (Points.Count < 2) or Odd(Points.Count) then Exit;
      Count := Points.Count div 2;
      Inc(Total, Count);
      if Total > MaxStrokePoints then Exit;
      SetLength(Parsed[I], Count);
      for J := 0 to Count - 1 do
        if not ReadCoordinate(Points.Items[J * 2], Parsed[I][J].X) or
          not ReadCoordinate(Points.Items[J * 2 + 1], Parsed[I][J].Y) then Exit;
    end;
    Strokes := Parsed;
    Result := True;
  finally
    Root.Free;
  end;
end;

function WriteStrokes(const Strokes: TStainStrokes): string;
var
  Builder: TStringBuilder;
  I, J, Total: Integer;
begin
  if Length(Strokes) = 0 then Exit('');
  if Length(Strokes) > MaxStrokeCount then
    raise ERangeError.Create('登録できる自由線の本数を超えています。');
  Builder := TStringBuilder.Create;
  try
    Builder.Append('{"v":1,"strokes":[');
    Total := 0;
    for I := 0 to High(Strokes) do
    begin
      Inc(Total, Length(Strokes[I]));
      if (Total > MaxStrokePoints) or (Length(Strokes[I]) = 0) then
        raise ERangeError.Create('保存できる自由線の座標数を超えています。');
      if I > 0 then Builder.Append(',');
      Builder.Append('[');
      for J := 0 to High(Strokes[I]) do
      begin
        if J > 0 then Builder.Append(',');
        Builder.Append(Round(Strokes[I][J].X * CoordinateMax)).Append(',').
          Append(Round(Strokes[I][J].Y * CoordinateMax));
      end;
      Builder.Append(']');
    end;
    Result := Builder.Append(']}').ToString;
  finally
    Builder.Free;
  end;
end;

end.
