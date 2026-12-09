unit SYNC_Stain_FilterPlugin;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// ホストへの登録、エフェクトごとの描画とプレビュー、自由線の保存を接続する。

interface

uses AviUtl2FilterTypes;

const
  STAIN_REQUIRED_VERSION = 2011600;

// DLL 所有の登録テーブルを返す。ホストは解放しない。
function GetStainFilterTable: PFILTER_PLUGIN_TABLE;

implementation

uses System.Generics.Collections, System.SyncObjs, System.SysUtils,
  Winapi.Windows, Winapi.D3D11, PluginFilterTable, SYNC_BackgroundCapture,
  Stain_Editor, Stain_Framebuffer, Stain_Parameters, Stain_Style,
  Stain_Renderer, Stain_Strokes;

type
  TStainSession = class
  private
    FLock: TCriticalSection; // 同じエフェクトの設定キャッシュと画素バッファを保護する。
    FRenderer: TStainRenderer;
    FPreview: TSyncBackgroundCapture;
    FFramebuffer: TStainFramebuffer;
    FSerialized: string;
    FInput: TStainPixels;
  public
    constructor Create;
    destructor Destroy; override;
    // コールバック中だけ Video を借用し、対象の入力解像度で画像を更新する。
    procedure Render(Video: PFILTER_PROC_VIDEO);
    // プレビューを呼出側所有の画素配列へ複製する。セッション破棄を防いだ状態で呼び出す。
    procedure CopyPreview(out Frame: TSyncBackgroundFrame);
  end;

const
  EffectName = '汚れ演出';
  EffectVersion = 'v0.1.0';
  EffectInformation = '汚れ演出 / SYNC_Stain ' + EffectVersion + #13#10 +
    'Copyright (c) 2026 VRAMの魔術師 / GPL-3.0-only';

var
  TableInitialized: Boolean;
  // セッションは func_create から func_destroy まで辞書が所有する。
  Sessions: TObjectDictionary<Int64,TStainSession>;
  SessionsLock, TextureLock: TCriticalSection; // D3D11 描画とプレビュー読み戻しを直列化する。

constructor TStainSession.Create;
begin
  inherited;
  FLock := TCriticalSection.Create;
  FRenderer := TStainRenderer.Create;
  FPreview := TSyncBackgroundCapture.Create;
end;

destructor TStainSession.Destroy;
begin
  FFramebuffer.Free;
  FPreview.Free;
  FRenderer.Free;
  FLock.Free;
  inherited;
end;

procedure TStainSession.CopyPreview(out Frame: TSyncBackgroundFrame);
begin
  TextureLock.Acquire;
  try
    FPreview.CopyFrame(Frame);
  finally
    TextureLock.Release;
  end;
end;

procedure TStainSession.Render(Video: PFILTER_PROC_VIDEO);
var
  Width, Height: Integer;
  Settings: TStainSettingsSet;
  Serialized: string;
  Strokes: TStainStrokes;
  Surface, Tool: TStainLayer;
  Raw: Pointer;
  Target: ID3D11Texture2D;
  UseFramebuffer: Boolean;
begin
  Settings := ReadStainSettings;
  Serialized := ReadStrokeData;
  FLock.Acquire;
  try
    TextureLock.Acquire;
    try
      FPreview.Capture(Video);
    finally
      TextureLock.Release;
    end;

    if FSerialized <> Serialized then
    begin
      if not ReadStrokes(Serialized, Strokes) then Strokes := nil;
      FRenderer.SetStrokes(Strokes);
      FSerialized := Serialized;
    end;

    Width := Video^.Object_^.Width;
    Height := Video^.Object_^.Height;
    Raw := nil;
    if Assigned(Video^.GetImageTexture2D) then Raw := Video^.GetImageTexture2D();
    UseFramebuffer := (Raw = nil) and ((Video^.Object_^.Flag and OBJECT_FLAG_FILTER_OBJECT) <> 0);
    if UseFramebuffer and ((Width <= 0) or (Height <= 0)) and (Video^.Scene <> nil) then
    begin
      Width := Video^.Scene^.Width;
      Height := Video^.Scene^.Height;
    end;
    if (Width <= 0) or (Height <= 0) or (Width > 16384) or (Height > 16384) then Exit;
    if UseFramebuffer then
    begin
      if not Assigned(Video^.GetFramebufferTexture2D) then Exit;
      Raw := Video^.GetFramebufferTexture2D();
      if Raw = nil then Exit;
    end
    else if Assigned(Video^.GetImageTexture2D) and (Raw = nil) then Exit;
    if not FRenderer.Render(Width, Height, Video^.Object_^.Time, Settings, Surface, Tool) then Exit;
    if Raw <> nil then
    begin
      Pointer(Target) := Raw;
      Target._AddRef;
      TextureLock.Acquire;
      try
        try
          if FFramebuffer = nil then FFramebuffer := TStainFramebuffer.Create;
          if FFramebuffer.Draw(Target, Surface, Tool, Width, Height, FRenderer.GridWidth,
            FRenderer.GridHeight) then Exit;
        except
          on E: Exception do OutputDebugString(PWideChar('SYNC_Stain D3D11: ' + E.Message));
        end;
      finally
        TextureLock.Release;
      end;
      if UseFramebuffer then Exit;
    end;

    // RGBA の入出力しか使えない場合は、ホストの寸法を保って CPU で合成する。
    if not Assigned(Video^.GetImageData) or not Assigned(Video^.SetImageData) or
      (Int64(Width) * Height > 40 * 1024 * 1024) then Exit;
    SetLength(FInput, Width * Height);
    Video^.GetImageData(@FInput[0]);
    CompositeLayer(FInput, Width, Height, FRenderer.GridWidth, FRenderer.GridHeight, Surface, True);
    CompositeLayer(FInput, Width, Height, FRenderer.GridWidth, FRenderer.GridHeight, Tool, False);
    Video^.SetImageData(@FInput[0], Width, Height);
  finally
    FLock.Release;
  end;
end;

// ホストが渡したエフェクトだけを編集し、画面を閉じてから自由線を保存する。
procedure OpenEditor(Edit: PEDIT_SECTION; Obj: OBJECT_HANDLE; Effect, Item: LPCWSTR); cdecl;
var
  Owner: HWND;
  Frame: TSyncBackgroundFrame;
  Target: Pointer;
  Session: TStainSession;
  Current: PAnsiChar;
  Previous, Updated: UTF8String;
  Strokes: TStainStrokes;
  Info: PEDIT_INFO;
begin
  Owner := GetActiveWindow;
  try
    if (Edit = nil) or (Obj = nil) or (Effect = nil) or
      not Assigned(Edit^.GetObjectItemValue) or not Assigned(Edit^.SetObjectItemValue) then
      raise EInvalidOp.Create('編集中のエフェクトを取得できませんでした。');
    Previous := UTF8String(Edit^.GetObjectItemValue(Obj,Effect,StrokeItemName));
    if not ReadStrokes(string(Previous),Strokes) then
      raise EInvalidOp.Create('保存済みの自由線を読み込めませんでした。');

    Frame := Default(TSyncBackgroundFrame);
    if Assigned(Edit^.FindEffect) and Assigned(Edit^.GetEffectID) then
    begin
      Target := Edit^.FindEffect(Obj,Effect);
      if Target <> nil then
      begin
        SessionsLock.Acquire;
        try
          if Sessions.TryGetValue(Edit^.GetEffectID(Target),Session) then Session.CopyPreview(Frame);
        finally
          SessionsLock.Release;
        end;
      end;
    end;
    Info := PEDIT_INFO(Edit^.Info);
    if (Frame.CanvasWidth <= 0) and (Info <> nil) then
    begin
      Frame.CanvasWidth := Info^.Width;
      Frame.CanvasHeight := Info^.Height;
    end;
    EditStainStrokes(Owner,Frame,Strokes);
    Updated := UTF8String(WriteStrokes(Strokes));
    if Updated = Previous then Exit;
    if not Edit^.SetObjectItemValue(Obj,Effect,StrokeItemName,PAnsiChar(Updated)) then
      raise EInvalidOp.Create('自由線を AviUtl2 に保存できませんでした。');
    // 書き込みが途中で切れた場合に、同じエフェクトの元データを復元する。
    Current := Edit^.GetObjectItemValue(Obj,Effect,StrokeItemName);
    if UTF8String(Current) <> Updated then
    begin
      if not Edit^.SetObjectItemValue(Obj,Effect,StrokeItemName,PAnsiChar(Previous)) then
        raise EInvalidOp.Create('自由線の保存と元の設定への復元ができませんでした。');
      raise EInvalidOp.Create('自由線を保存できなかったため、元の設定に戻しました。');
    end;
  except
    on E: Exception do MessageBox(Owner,PWideChar(E.Message),EffectName,MB_OK or MB_ICONERROR);
  end;
end;

function ProcessVideo(Video: PFILTER_PROC_VIDEO): Byte; cdecl;
begin
  // 入力なし、無効化、例外の場合も後続フィルターの処理は続ける。
  Result := 1;
  if (Video = nil) or (Video^.Object_ = nil) or (Video^.UserData = nil) then Exit;
  try
    TStainSession(Video^.UserData).Render(Video);
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Stain: ' + E.Message));
  end;
end;

function CreateEffect(EffectID: Int64): Pointer; cdecl;
var
  Session: TStainSession;
begin
  Result := nil;
  try
    Session := TStainSession.Create;
    try
      SessionsLock.Acquire;
      try
        Sessions.Add(EffectID,Session);
      finally
        SessionsLock.Release;
      end;
      Result := Session;
    except
      Session.Free;
      raise;
    end;
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Stain: ' + E.Message));
  end;
end;

procedure DestroyEffect(EffectID: Int64; UserData: Pointer); cdecl;
begin
  if UserData = nil then Exit;
  try
    SessionsLock.Acquire;
    try
      Sessions.Remove(EffectID);
    finally
      SessionsLock.Release;
    end;
  except
    on E: Exception do OutputDebugString(PWideChar('SYNC_Stain: ' + E.Message));
  end;
end;

function GetStainFilterTable: PFILTER_PLUGIN_TABLE;
begin
  if not TableInitialized then
  begin
    SetupPluginTable(FILTER_FLAG_VIDEO or FILTER_FLAG_FILTER or FILTER_FLAG_USERDATA,
      EffectName, 'SYNC', EffectInformation, ProcessVideo, nil);
    RegisterStainParameters(OpenEditor);
    GetPluginTable^.Func_Create := CreateEffect;
    GetPluginTable^.Func_Destroy := DestroyEffect;
    TableInitialized := True;
  end;
  Result := GetPluginTable;
end;

initialization
  TextureLock := TCriticalSection.Create;
  SessionsLock := TCriticalSection.Create;
  Sessions := TObjectDictionary<Int64,TStainSession>.Create([doOwnsValues]);
finalization
  Sessions.Free;
  SessionsLock.Free;
  TextureLock.Free;
end.
