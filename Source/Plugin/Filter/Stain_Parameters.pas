unit Stain_Parameters;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// AviUtl2 の設定グループと、エフェクト別に保存する非表示の自由線項目を管理する。

interface

uses AviUtl2FilterTypes, Stain_Style;

const
  StrokeItemName = '自由線データ';

// DLL 所有の項目を登録し、ホストの編集コールバックへボタンを接続する。
procedure RegisterStainParameters(EditStrokes: TFilterItemButtonCallback2);
// 現在のエフェクトの値を複製し、割合・秒・列挙値を検証する。
function ReadStainSettings: TStainSettingsSet;
// 現在のエフェクトの保存文字列を DLL 側の文字列に複製する。
function ReadStrokeData: string;

implementation

uses System.Math, PluginFilterTable;

type
  TWipeFamily = (wfNone, wfPath, wfLine, wfCircle, wfDiagonal, wfLegacy);

const
  WipeFamilyName = '拭き方';
  LegacyWipeName = '拭き方の種類';
  HideNotEqual = 1; // SDK の FILTER_ITEM_HIDE_RULE::OPERATOR::NOT_EQUAL。
  WipeFamilyNames: array[TWipeFamily] of PWideChar =
    ('演出なし', '軌跡拭き', '直線拭き', '円形拭き', '斜め拭き', '旧設定を引き継ぐ');
  // 旧 AUP2 は値ではなく選択肢名を保存する。初期版の斜め拭き名も受け付ける。
  LegacyWipeNames: array[0..7] of PWideChar =
    ('演出なし', '軌跡追従', '軌跡往復', '上下拭き', '左右拭き', '円形拭き',
     '斜め拭き（左上）', '斜め拭き（右下）');
  LegacyWipeKinds: array[0..High(LegacyWipeNames)] of TWipeKind =
    (wkNone, wkFollow, wkReturn, wkVertical, wkHorizontal, wkCircular, wkDiagonal, wkDiagonal);

var
  StainSelect, WipeSelect, LegacyWipeSelect, FinishSelect: TFILTER_ITEM_SELECT;
  StainOptions: array[0..Ord(High(TStainKind))+1] of TFILTER_ITEM_SELECT_ITEM;
  WipeFamilyOptions: array[0..Ord(High(TWipeFamily))+1] of TFILTER_ITEM_SELECT_ITEM;
  LegacyWipeOptions: array[0..High(LegacyWipeNames)+1] of TFILTER_ITEM_SELECT_ITEM;
  FinishOptions: array[0..Ord(High(TFinishKind))+1] of TFILTER_ITEM_SELECT_ITEM;
  LocalStrength, GlobalStrength, Spread, Density, Seed: TFILTER_ITEM_TRACK;
  WipeSpeed, WipeWidth, ToolSize, Delay, Duration, FinishDuration,
    FinishStrength: TFILTER_ITEM_TRACK;
  PathVariant, LineVariant, CircleDirection, StartCorner: TFILTER_ITEM_TRACK;
  Groups, GroupEnds: array[0..3] of TFILTER_ITEM_GROUP;
  EditButton: TFILTER_ITEM_BUTTON;
  StrokeData: TFILTER_ITEM_STRING;
  HideStrokes, HideLegacy, HidePath, HideLine, HideCircle, HideCorner: TFILTER_ITEM_HIDE_RULE;

procedure SetOptions(var Options: array of TFILTER_ITEM_SELECT_ITEM;
  const Names: array of PWideChar);
var
  Index: Integer;
begin
  for Index := 0 to High(Names) do
  begin
    Options[Index].Name := Names[Index];
    Options[Index].Value := Index;
  end;
end;

procedure RegisterStainParameters(EditStrokes: TFilterItemButtonCallback2);
begin
  SetOptions(StainOptions, StainNames);
  SetOptions(WipeFamilyOptions, WipeFamilyNames);
  SetOptions(LegacyWipeOptions, LegacyWipeNames);
  SetOptions(FinishOptions, FinishNames);

  AddGroup(Groups[0], '汚れ設定', 1);
  AddSelect(StainSelect, '汚れの種類', Ord(skMud), @StainOptions[0]);
  AddTrack(LocalStrength, '局所汚れの強度', 85, 0, 200, 1);
  AddTrack(GlobalStrength, '全体汚れの強度', 42, 0, 200, 1);
  AddTrack(Spread, '汚れの広がり', 100, 10, 300, 1);
  AddTrack(Density, '汚れの密度', 100, 0, 200, 1);
  AddTrack(Seed, 'ランダムシード', 1, 0, 999999, 1);
  AddButton(EditButton, '局所汚れ設定', EditStrokes);
  AddGroup(GroupEnds[0], '', 0);

  AddGroup(Groups[1], '拭き掃除設定', 1);
  AddSelect(WipeSelect, WipeFamilyName, Ord(wfLegacy), @WipeFamilyOptions[0]);
  AddTrack(PathVariant, '軌跡（0追従・1往復）', 0, 0, 1, 1);
  AddTrack(LineVariant, '直線（0上下・1左右）', 0, 0, 1, 1);
  AddTrack(CircleDirection, '回転方向（0時計回り・1反時計回り）', 0, 0,
    Ord(High(TCircleWipeDirection)), 1);
  AddTrack(StartCorner, '拭き始めの位置', 0, 0, Ord(High(TWipeStartCorner)), 1);
  AddTrack(WipeSpeed, '拭き速度', 100, 10, 300, 1);
  AddTrack(WipeWidth, '拭き幅', 100, 20, 250, 1);
  AddTrack(ToolSize, '掃除道具のサイズ', 100, 25, 250, 1);
  AddGroup(GroupEnds[1], '', 0);

  AddGroup(Groups[2], '時間設定', 0);
  AddTrack(Delay, '開始待ち時間', 0.50, 0, 120, 0.01);
  AddTrack(Duration, '拭き掃除時間', 3.00, 0, 120, 0.01);
  AddTrack(FinishDuration, '完了演出時間', 0.65, 0, 30, 0.01);
  AddGroup(GroupEnds[2], '', 0);

  AddGroup(Groups[3], '完了演出設定', 0);
  AddSelect(FinishSelect, '完了演出の種類', Ord(fkGloss), @FinishOptions[0]);
  AddTrack(FinishStrength, '完了演出の強度', 100, 0, 200, 1);
  AddGroup(GroupEnds[3], '', 0);
  AddString(StrokeData, StrokeItemName, '');
  AddSelect(LegacyWipeSelect, LegacyWipeName, 0, @LegacyWipeOptions[0]);
  AddAlwaysHideRule(HideStrokes, StrokeItemName);
  AddAlwaysHideRule(HideLegacy, LegacyWipeName);
  AddHideRule(HidePath, PathVariant.Name, WipeFamilyName, HideNotEqual, Ord(wfPath));
  AddHideRule(HideLine, LineVariant.Name, WipeFamilyName, HideNotEqual, Ord(wfLine));
  AddHideRule(HideCircle, CircleDirection.Name, WipeFamilyName, HideNotEqual, Ord(wfCircle));
  AddHideRule(HideCorner, StartCorner.Name, WipeFamilyName, HideNotEqual, Ord(wfDiagonal));
end;

function ReadTrack(const Item: TFILTER_ITEM_TRACK): Double; inline;
begin
  if IsNan(Item.Value) then Exit(Item.S);
  Result := EnsureRange(Item.Value, Item.S, Item.E);
end;

function ReadWipe: TWipeSettings;
begin
  Result.StartCorner := wcTopLeft;
  Result.CircleDirection := cdClockwise;
  case WipeSelect.Value of
    Ord(wfPath):
      if Round(ReadTrack(PathVariant)) = 0 then Result.Kind := wkFollow else Result.Kind := wkReturn;
    Ord(wfLine):
      if Round(ReadTrack(LineVariant)) = 0 then Result.Kind := wkVertical else Result.Kind := wkHorizontal;
    Ord(wfCircle):
      begin
        Result.Kind := wkCircular;
        Result.CircleDirection := TCircleWipeDirection(Round(ReadTrack(CircleDirection)));
      end;
    Ord(wfDiagonal):
      begin
        Result.Kind := wkDiagonal;
        Result.StartCorner := TWipeStartCorner(Round(ReadTrack(StartCorner)));
      end;
    Ord(wfLegacy):
      Result.Kind := LegacyWipeKinds[EnsureRange(LegacyWipeSelect.Value, 0, High(LegacyWipeKinds))];
  else
    Result.Kind := wkNone;
  end;
  Result.Speed := ReadTrack(WipeSpeed) * 0.01;
  Result.Width := ReadTrack(WipeWidth) * 0.01;
  Result.ToolSize := ReadTrack(ToolSize) * 0.01;
end;

function ReadStainSettings: TStainSettingsSet;
begin
  Result.Stain.Kind := TStainKind(EnsureRange(StainSelect.Value, 0, Ord(High(TStainKind))));
  Result.Stain.LocalStrength := ReadTrack(LocalStrength) * 0.01;
  Result.Stain.GlobalStrength := ReadTrack(GlobalStrength) * 0.01;
  Result.Stain.Spread := ReadTrack(Spread) * 0.01;
  Result.Stain.Density := ReadTrack(Density) * 0.01;
  Result.Stain.Seed := Round(ReadTrack(Seed));
  Result.Wipe := ReadWipe;
  Result.Delay := ReadTrack(Delay);
  Result.Duration := ReadTrack(Duration);
  Result.FinishDuration := ReadTrack(FinishDuration);
  Result.Finish := TFinishKind(EnsureRange(FinishSelect.Value, 0, Ord(High(TFinishKind))));
  Result.FinishStrength := ReadTrack(FinishStrength) * 0.01;
end;

function ReadStrokeData: string;
begin
  Result := StrokeData.Value;
end;

end.
