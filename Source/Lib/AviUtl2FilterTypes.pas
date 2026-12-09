unit AviUtl2FilterTypes;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// 自作のDelphi用SDK。AviUtl2フィルタープラグイン登録に必要な最小ABI定義。

{$ALIGN 8}

interface

type
  LPCWSTR = PWideChar;
  OBJECT_HANDLE = Pointer;

  PEDIT_SECTION = ^TEDIT_SECTION;
  TFilterItemButtonCallback = procedure(Edit: PEDIT_SECTION); cdecl;
  TFilterItemButtonCallback2 = procedure(Edit: PEDIT_SECTION;
    Obj: OBJECT_HANDLE; Effect, Item: LPCWSTR); cdecl;
  TCountObjectEffectFunc = function(Obj: OBJECT_HANDLE;
    Effect: LPCWSTR): Integer; cdecl;
  TOBJECT_LAYER_FRAME = record
    Layer: Integer;
    StartFrame: Integer;
    EndFrame: Integer;
  end;
  TGetObjectLayerFrameFunc = function(
    Obj: OBJECT_HANDLE): TOBJECT_LAYER_FRAME; cdecl;
  TSetObjectItemValueFunc = function(Obj: OBJECT_HANDLE; Effect: LPCWSTR;
    Item: LPCWSTR; Value: PAnsiChar): Boolean; cdecl;
  TGetObjectItemValueFunc = function(Obj: OBJECT_HANDLE; Effect: LPCWSTR;
    Item: LPCWSTR): PAnsiChar; cdecl;
  TGetFocusObjectFunc = function: OBJECT_HANDLE; cdecl;
  TFindObjectFunc = function(Layer,Frame: Integer): OBJECT_HANDLE; cdecl;
  TSetObjectNameFunc = procedure(Obj: OBJECT_HANDLE; Name: LPCWSTR); cdecl;

  // ボタンコールバックで、選択中オブジェクトのGUI項目と表示名を変更する編集API。
  TEDIT_SECTION = record
    Info: Pointer;
    CreateObjectFromAlias: Pointer;
    FindObject: TFindObjectFunc;
    CountObjectEffect: TCountObjectEffectFunc;
    GetObjectLayerFrame: TGetObjectLayerFrameFunc;
    GetObjectAlias: Pointer;
    GetObjectItemValue: TGetObjectItemValueFunc;
    SetObjectItemValue: TSetObjectItemValueFunc;
    MoveObject: Pointer;
    DeleteObject: Pointer;
    GetFocusObject: TGetFocusObjectFunc;
    SetFocusObject: Pointer;
    GetProjectFile: Pointer;
    GetSelectedObject: Pointer;
    GetSelectedObjectNum: Pointer;
    GetMouseLayerFrame: Pointer;
    PosToLayerFrame: Pointer;
    IsSupportMediaFile: Pointer;
    GetMediaInfo: Pointer;
    CreateObjectFromMediaFile: Pointer;
    CreateObject: Pointer;
    SetCursorLayerFrame: Pointer;
    SetDisplayLayerFrame: Pointer;
    SetSelectRange: Pointer;
    SetGridBpm: Pointer;
    GetObjectName: Pointer;
    SetObjectName: TSetObjectNameFunc;
    // SDK 2026/9/19: 編集対象と func_create の effect_id を対応付ける。
    Reserved27To49: array[27..49] of Pointer;
    FindEffect: function(Obj: OBJECT_HANDLE; Effect: LPCWSTR): Pointer; cdecl;
    Reserved51To81: array[51..81] of Pointer;
    GetEffectID: function(Effect: Pointer): Int64; cdecl;
  end;

  PSCENE_INFO = ^TSCENE_INFO;
  TSCENE_INFO = record
    Width, Height: Integer;
    Rate, Scale: Integer;
    SampleRate: Integer;
    ID, OriginID, Flag: Integer; // SDK 2026/10/17: 参照フレームの識別。
    RenderingID: Int64;
  end;

  POBJECT_INFO = ^TOBJECT_INFO;
  TOBJECT_INFO = record
    ID: Int64;
    Frame: Integer;
    FrameTotal: Integer;
    Time: Double;
    TimeTotal: Double;
    Width, Height: Integer;
    SampleIndex: Int64;
    SampleTotal: Int64;
    SampleNum: Integer;
    ChannelNum: Integer;
    EffectID: Int64;
    Flag: Integer;
    Layer: Integer;
    Index: Integer;
    Num: Integer;
    FrameS: Integer;
    FrameE: Integer;
    // Added 2026/8/2 (2.1.3). Read only after the InitializePlugin version gate.
    EffectLayer: Integer;
  end;

  PEDIT_INFO = ^TEDIT_INFO;
  TEDIT_INFO = record
    Width,Height,Rate,Scale,SampleRate,Frame,Layer,FrameMax,LayerMax,
      DisplayFrameStart,DisplayLayerStart,DisplayFrameNum,DisplayLayerNum,
      SelectRangeStart,SelectRangeEnd: Integer;
    GridBpmTempo: Single;
    GridBpmBeat: Integer;
    GridBpmOffset: Single;
    SceneID: Integer;
  end;

  TPIXEL_RGBA = packed record
    R, G, B, A: Byte;
  end;
  PPIXEL_RGBA = ^TPIXEL_RGBA;

  TFILTER_PROC_VIDEO_GET_TEX2D = function: Pointer; cdecl;
  POBJECT_IMAGE_PARAM = ^TOBJECT_IMAGE_PARAM;
  TOBJECT_IMAGE_PARAM = record
    X, Y, Z, RX, RY, RZ, SX, SY, SZ, CX, CY, CZ, Alpha: Single;
  end;
  PFILTER_PROC_VIDEO = ^TFILTER_PROC_VIDEO;
  TFILTER_PROC_VIDEO = record
    Scene: PSCENE_INFO;
    Object_: POBJECT_INFO;
    GetImageData: procedure(Buffer: PPIXEL_RGBA); cdecl;
    SetImageData: procedure(Buffer: PPIXEL_RGBA; Width, Height: Integer); cdecl;
    GetImageTexture2D: TFILTER_PROC_VIDEO_GET_TEX2D;
    GetFramebufferTexture2D: TFILTER_PROC_VIDEO_GET_TEX2D;
    // SDK 2026/10/10: userdataまでの全ポインタを同じ順序で保持する。
    Edit: PEDIT_SECTION;
    Param: POBJECT_IMAGE_PARAM;
    GetOutputImageParam, GetImageObject, DrawImage, DrawPoly,
      SetDefaultAnchor, SetBlendMode, SetMaterialShine, SetSamplerMode,
      SetCullingState, SetBillboardMode, CreateImageResource,
      GetImageResourceTexture2D, CopyImageResource, ClearImageResource,
      DrawImageToResource, DrawPolyToResource, ExecPixelshaderFile,
      ExecComputeshaderFile, GetBlendState, GetSamplerState,
      ExecPixelshaderData, ExecComputeshaderData, GetImageResourceSize,
      GetImageResourceData, SetImageResourceData, DeprecatedGetFont,
      SetFilterItemDataSize: Pointer;
    UserData: Pointer;
    ReleaseImageResource, ExecEffect, SetBlendModeForce,
      GetGroupControlObject, GetGroupMatrix: Pointer;
  end;

  TFuncProcVideo = function(Video: PFILTER_PROC_VIDEO): Byte; cdecl;
  TFuncProcAudio = function(Audio: Pointer): Byte; cdecl;
  TFuncCreate = function(EffectID: Int64): Pointer; cdecl;
  TFuncDestroy = procedure(EffectID: Int64; UserData: Pointer); cdecl;

  // AviUtl2が1行のUnicode文字列を保持する文字列項目。
  PFILTER_ITEM_STRING = ^TFILTER_ITEM_STRING;
  TFILTER_ITEM_STRING = record
    ItemType: LPCWSTR; // SDK項目種別の固定値 `string`。
    Name    : LPCWSTR; // GUI表示名兼、設定取得時の項目識別名。
    Value   : LPCWSTR; // AviUtl2が管理する現在の文字列。
  end;

  // AviUtl2が現在値と範囲を管理する数値トラック項目。
  PFILTER_ITEM_TRACK = ^TFILTER_ITEM_TRACK;
  TFILTER_ITEM_TRACK = record
    ItemType : LPCWSTR; // SDK項目種別の固定値 `track`。
    Name     : LPCWSTR; // GUI表示名兼、設定取得時の項目識別名。
    Value    : Double;  // 初期値。配置後はAviUtl2が現在値を保持する。
    S        : Double;  // 最小値。
    E        : Double;  // 最大値。
    Step     : Double;  // GUI上の変更単位。
  end;

  // オン／オフを保持するチェックボックス項目。
  PFILTER_ITEM_CHECK = ^TFILTER_ITEM_CHECK;
  TFILTER_ITEM_CHECK = record
    ItemType: LPCWSTR; // SDK項目種別の固定値 `check`。
    Name    : LPCWSTR; // GUI表示名兼、設定取得時の項目識別名。
    Value   : Byte;    // 0=False、1=True。
  end;

  // 後続の設定項目を折りたたむグループ見出し。
  PFILTER_ITEM_GROUP = ^TFILTER_ITEM_GROUP;
  TFILTER_ITEM_GROUP = record
    ItemType: LPCWSTR;       // SDK項目種別の固定値 `group`。
    Name: LPCWSTR;
    DefaultVisible: Byte;
  end;

  // 列挙値から1つを選ぶ選択項目。ListはName=nilの要素で終端する。
  PFILTER_ITEM_SELECT = ^TFILTER_ITEM_SELECT;
  TFILTER_ITEM_SELECT_ITEM = record
    Name : LPCWSTR; // GUIに表示する選択肢名。
    Value: Integer; // プラグイン内部の識別値。編集APIへ設定するときはNameをUTF-8で渡す。
  end;
  TFILTER_ITEM_SELECT = record
    ItemType: LPCWSTR;                   // SDK項目種別の固定値 `select`。
    Name    : LPCWSTR;                   // GUI表示名兼、設定取得時の項目識別名。
    Value   : Integer;                   // 現在選択されている識別値。
    List    : ^TFILTER_ITEM_SELECT_ITEM; // nil終端された選択肢配列。
  end;

  // AviUtl2 v2.1.16で条件名nilを指定すると、対象項目を常に隠す。
  TFILTER_ITEM_HIDE_RULE = record
    ItemType: LPCWSTR;
    Name: LPCWSTR;
    ConditionName: LPCWSTR;
    ConditionOperator: Integer;
    ConditionValue: Integer;
  end;

  // 選択中オブジェクトへ設定を反映する編集コールバック付きボタン。
  PFILTER_ITEM_BUTTON = ^TFILTER_ITEM_BUTTON;
  TFILTER_ITEM_BUTTON = record
    ItemType: LPCWSTR;
    Name: LPCWSTR;
    Callback: TFilterItemButtonCallback;
    Callback2: TFilterItemButtonCallback2; // 対象オブジェクトとエフェクトを指定できるSDK形式。
  end;

  // SDK配置はB,G,R,X。Xは予約領域であり、描画アルファには使用しない。
  PFILTER_ITEM_COLOR = ^TFILTER_ITEM_COLOR;
  TFILTER_ITEM_COLOR = record
    ItemType: LPCWSTR; // SDK項目種別の固定値 `color`。
    Name: LPCWSTR;     // GUI表示名兼、設定取得時の項目識別名。
    B, G, R, X: Byte;  // 青、緑、赤、予約領域。
  end;

  // AviUtl2が選択したファイルパスをValueへ保持するファイル選択項目。
  PFILTER_ITEM_FILE = ^TFILTER_ITEM_FILE;
  TFILTER_ITEM_FILE = record
    ItemType   : LPCWSTR; // SDK項目種別の固定値 `file`。
    Name       : LPCWSTR; // GUI表示名兼、設定取得時の項目識別名。
    Value      : LPCWSTR; // AviUtl2が管理する現在のファイルパス。
    FileFilter : LPCWSTR; // ファイル選択ダイアログ用の二重nil終端フィルター。
  end;

  PFILTER_PLUGIN_TABLE = ^TFILTER_PLUGIN_TABLE;
  TFILTER_PLUGIN_TABLE = record
    Flag: Integer;
    Name: LPCWSTR;
    Label_: LPCWSTR;
    Information: LPCWSTR;
    Items: ^Pointer;
    Func_Proc_Video: TFuncProcVideo;
    Func_Proc_Audio: TFuncProcAudio;
    Func_Create: TFuncCreate;
    Func_Destroy: TFuncDestroy;
  end;

const
  OBJECT_FLAG_FILTER_OBJECT = 1;
  FILTER_FLAG_VIDEO = 1;
  FILTER_FLAG_INPUT = 4; // 公式SDK: メディアオブジェクトの初期画像を生成する。
  FILTER_FLAG_FILTER = 8;
  FILTER_FLAG_USERDATA = 16;

implementation

end.
