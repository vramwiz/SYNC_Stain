unit SYNC_BackgroundCapture;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// AviUtl2 の入力を GPU 上のプレビューへ複写し、設定画面で必要な時にだけ読み戻す。

interface

uses System.SysUtils, System.SyncObjs, Winapi.D3D11, Winapi.DXGIFormat,
  AviUtl2FilterTypes;

type
  TSyncBackgroundFrame = record
    Pixels: TBytes; // RGBA8、乗算済みアルファ、上から下、行パディングなし。
    Width, Height: Integer; // プレビュー画像の寸法。
    CanvasWidth, CanvasHeight: Integer; // AviUtl2 の論理入力寸法。編集座標はこちらを使う。
  end;

  TSyncBackgroundCapture = class
  private
    FLock: TCriticalSection;
    FMaxSide: Integer;
    FDevice: ID3D11Device;
    FDeferred: ID3D11DeviceContext;
    FVertexShader: ID3D11VertexShader;
    FPixelShader: ID3D11PixelShader;
    FSampler: ID3D11SamplerState;
    FRaster: ID3D11RasterizerState;
    FConstants: ID3D11Buffer;
    FCopy: ID3D11Texture2D;
    FCopyView: ID3D11ShaderResourceView;
    FCopyWidth, FCopyHeight: Integer;
    FCopyFormat: DXGI_FORMAT;
    FPreview: ID3D11Texture2D;
    FPreviewView: ID3D11RenderTargetView;
    FPreviewWidth, FPreviewHeight, FCanvasWidth, FCanvasHeight: Integer;
    FPreviewFormat: DXGI_FORMAT;
    FValid: Boolean;
    procedure SelectDevice(const Device: ID3D11Device);
    procedure PrepareSurface(const Desc: D3D11_TEXTURE2D_DESC);
    procedure PrepareCopy(const Desc: D3D11_TEXTURE2D_DESC);
    procedure PrepareShaders;
    procedure RecordCapture(const Image: ID3D11Texture2D; const Desc: D3D11_TEXTURE2D_DESC);
  public
    constructor Create(MaxPreviewSide: Integer = 1600);
    destructor Destroy; override;
    // func_proc_video の中で、固有の映像処理より先に呼ぶ。公開コールバック以外で Video を使わない。
    // 既定で参照フレームを無視する。解析用に参照を含めるときは専用のインスタンスを使う。
    function Capture(Video: PFILTER_PROC_VIDEO; IncludeReference: Boolean = False): Boolean;
    // 設定フォームを開く時に呼ぶ。Frame は呼出元所有で、読み戻し後の描画と独立する。
    function CopyFrame(out Frame: TSyncBackgroundFrame): Boolean;
  end;

implementation

uses System.Math, Winapi.Windows, Winapi.D3DCommon, Winapi.D3DCompiler;

const
  ShaderSource: AnsiString =
    'cbuffer InputSize : register(b0) { float4 extent; };' +
    'Texture2D<float4> image : register(t0); SamplerState linearClamp : register(s0);' +
    'struct Vertex { float4 position : SV_Position; float2 uv : TEXCOORD; };' +
    'Vertex PreviewVS(uint id : SV_VertexID) {' +
    ' Vertex v; v.uv = float2((id << 1) & 2, id & 2);' +
    ' v.position = float4(v.uv*float2(2,-2)+float2(-1,1),0,1); return v; }' +
    'float4 PreviewPS(Vertex v) : SV_Target {' +
    ' return saturate(image.SampleLevel(linearClamp,v.uv*extent.xy,0)); }';

var
  ShaderLock, SubmitLock: TCriticalSection;
  VertexCode, PixelCode: ID3DBlob;

procedure Check(Code: HRESULT; const Operation: string);
begin
  if Code < 0 then
    raise EInvalidOp.CreateFmt('%s (D3D11: 0x%.8x)', [Operation, Cardinal(Code)]);
end;

function CompileShader(Entry, Profile: PAnsiChar): ID3DBlob;
var Errors: ID3DBlob; Status: HRESULT;
begin
  Status := D3DCompile(PAnsiChar(ShaderSource), Length(ShaderSource), 'SYNCBackgroundCapture',
    nil, nil, Entry, Profile, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, Result, Errors);
  if (Status < 0) and (Errors <> nil) then OutputDebugStringA(Errors.GetBufferPointer);
  Check(Status, 'D3DCompile');
end;

procedure PrepareBytecode;
begin
  ShaderLock.Acquire;
  try
    if VertexCode = nil then VertexCode := CompileShader('PreviewVS', 'vs_5_0');
    if PixelCode = nil then PixelCode := CompileShader('PreviewPS', 'ps_5_0');
  finally
    ShaderLock.Release;
  end;
end;

function TryInputTexture(Video: PFILTER_PROC_VIDEO; out Texture: ID3D11Texture2D;
  out Desc: D3D11_TEXTURE2D_DESC; out Width, Height: Integer): Boolean;
var Raw: Pointer; FilterObject: Boolean;
begin
  Result := False;
  Raw := nil;
  FilterObject := (Video^.Object_^.Flag and OBJECT_FLAG_FILTER_OBJECT) <> 0;
  if Assigned(Video^.GetImageTexture2D) then Raw := Video^.GetImageTexture2D();
  if (Raw = nil) and FilterObject and Assigned(Video^.GetFramebufferTexture2D) then
    Raw := Video^.GetFramebufferTexture2D();
  if Raw = nil then Exit;
  // ホストが所有する参照を借りる。保持する COM 参照はこのコールバック内で解放される。
  Pointer(Texture) := Raw;
  Texture._AddRef;
  Texture.GetDesc(Desc);
  if (Desc.SampleDesc.Count <> 1) or (Desc.ArraySize <> 1) then Exit;
  Width := Video^.Object_^.Width;
  Height := Video^.Object_^.Height;
  if FilterObject and ((Width <= 0) or (Height <= 0)) and (Video^.Scene <> nil) then
  begin
    Width := Video^.Scene^.Width;
    Height := Video^.Scene^.Height;
  end;
  Result := (Width > 0) and (Height > 0) and
    (Cardinal(Width) <= Desc.Width) and (Cardinal(Height) <= Desc.Height);
end;

function ViewFormat(Format: DXGI_FORMAT): DXGI_FORMAT;
begin
  case Format of
    DXGI_FORMAT_R8G8B8A8_TYPELESS: Result := DXGI_FORMAT_R8G8B8A8_UNORM;
    DXGI_FORMAT_B8G8R8A8_TYPELESS: Result := DXGI_FORMAT_B8G8R8A8_UNORM;
    DXGI_FORMAT_B8G8R8X8_TYPELESS: Result := DXGI_FORMAT_B8G8R8X8_UNORM;
    DXGI_FORMAT_R16G16B16A16_TYPELESS: Result := DXGI_FORMAT_R16G16B16A16_FLOAT;
    DXGI_FORMAT_R32G32B32A32_TYPELESS: Result := DXGI_FORMAT_R32G32B32A32_FLOAT;
    DXGI_FORMAT_R10G10B10A2_TYPELESS: Result := DXGI_FORMAT_R10G10B10A2_UNORM;
  else
    Result := Format;
  end;
end;

function MakeSourceView(const Device: ID3D11Device; const Texture: ID3D11Texture2D;
  Format: DXGI_FORMAT; out View: ID3D11ShaderResourceView): HRESULT;
var Desc: D3D11_SHADER_RESOURCE_VIEW_DESC;
begin
  Desc := Default(D3D11_SHADER_RESOURCE_VIEW_DESC);
  Desc.Format := ViewFormat(Format);
  Desc.ViewDimension := D3D11_SRV_DIMENSION_TEXTURE2D;
  Desc.Texture2D.MipLevels := 1;
  Result := Device.CreateShaderResourceView(Texture, @Desc, View);
end;

function TextureDesc(Width, Height: Integer; Format: DXGI_FORMAT;
  Bind: Cardinal): D3D11_TEXTURE2D_DESC;
begin
  Result := Default(D3D11_TEXTURE2D_DESC);
  Result.Width := Width;
  Result.Height := Height;
  Result.MipLevels := 1;
  Result.ArraySize := 1;
  Result.Format := Format;
  Result.SampleDesc.Count := 1;
  Result.Usage := D3D11_USAGE_DEFAULT;
  Result.BindFlags := Bind;
end;

constructor TSyncBackgroundCapture.Create(MaxPreviewSide: Integer);
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FMaxSide := EnsureRange(MaxPreviewSide, 1, 8192);
end;

destructor TSyncBackgroundCapture.Destroy;
begin
  FLock.Free;
  inherited;
end;

procedure TSyncBackgroundCapture.SelectDevice(const Device: ID3D11Device);
begin
  if FDevice <> Device then
  begin
    FDeferred := nil;
    FVertexShader := nil;
    FPixelShader := nil;
    FSampler := nil;
    FRaster := nil;
    FConstants := nil;
    FCopyView := nil;
    FCopy := nil;
    FPreviewView := nil;
    FPreview := nil;
    FDevice := Device;
  end;
  if FDeferred = nil then
    Check(FDevice.CreateDeferredContext(0, FDeferred), 'CreateDeferredContext');
end;

procedure TSyncBackgroundCapture.PrepareSurface(const Desc: D3D11_TEXTURE2D_DESC);
var
  Format: DXGI_FORMAT;
  Width, Height: Integer;
  Scale: Double;
  PreviewDesc: D3D11_TEXTURE2D_DESC;
begin
  Scale := Min(1.0, FMaxSide / Max(FCanvasWidth, FCanvasHeight));
  Width := Max(1, Round(FCanvasWidth*Scale));
  Height := Max(1, Round(FCanvasHeight*Scale));
  Format := DXGI_FORMAT_R8G8B8A8_UNORM;
  // sRGB の入力はシェーダー読み出しとレンダーターゲット書き込みで同じ転送関数を使う。
  if Desc.Format in [DXGI_FORMAT_R8G8B8A8_UNORM_SRGB,
    DXGI_FORMAT_B8G8R8A8_UNORM_SRGB, DXGI_FORMAT_B8G8R8X8_UNORM_SRGB] then
    Format := DXGI_FORMAT_R8G8B8A8_UNORM_SRGB;
  if (FPreviewView <> nil) and (Width = FPreviewWidth) and
    (Height = FPreviewHeight) and (Format = FPreviewFormat) then Exit;
  FPreviewView := nil;
  FPreview := nil;
  PreviewDesc := TextureDesc(Width, Height, Format, D3D11_BIND_RENDER_TARGET);
  Check(FDevice.CreateTexture2D(PreviewDesc, nil, FPreview), 'CreatePreviewTexture');
  Check(FDevice.CreateRenderTargetView(FPreview, nil, FPreviewView), 'CreatePreviewTarget');
  FPreviewWidth := Width;
  FPreviewHeight := Height;
  FPreviewFormat := Format;
end;

procedure TSyncBackgroundCapture.PrepareCopy(const Desc: D3D11_TEXTURE2D_DESC);
var CopyDesc: D3D11_TEXTURE2D_DESC;
begin
  if (FCopyView <> nil) and (FCopyWidth = FCanvasWidth) and
    (FCopyHeight = FCanvasHeight) and (FCopyFormat = Desc.Format) then Exit;
  FCopyView := nil;
  FCopy := nil;
  CopyDesc := TextureDesc(FCanvasWidth, FCanvasHeight, Desc.Format, D3D11_BIND_SHADER_RESOURCE);
  Check(FDevice.CreateTexture2D(CopyDesc, nil, FCopy), 'CreateInputCopy');
  Check(MakeSourceView(FDevice, FCopy, CopyDesc.Format, FCopyView), 'CreateInputView');
  FCopyWidth := FCanvasWidth;
  FCopyHeight := FCanvasHeight;
  FCopyFormat := Desc.Format;
end;

procedure TSyncBackgroundCapture.PrepareShaders;
var
  Sampler: D3D11_SAMPLER_DESC;
  Raster: D3D11_RASTERIZER_DESC;
  Buffer: D3D11_BUFFER_DESC;
begin
  if FConstants <> nil then Exit;
  PrepareBytecode;
  Check(FDevice.CreateVertexShader(VertexCode.GetBufferPointer, VertexCode.GetBufferSize,
    nil, @FVertexShader), 'CreateVertexShader');
  Check(FDevice.CreatePixelShader(PixelCode.GetBufferPointer, PixelCode.GetBufferSize,
    nil, FPixelShader), 'CreatePixelShader');
  Sampler := Default(D3D11_SAMPLER_DESC);
  Sampler.Filter := D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT;
  Sampler.AddressU := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.AddressV := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.AddressW := D3D11_TEXTURE_ADDRESS_CLAMP;
  Sampler.MaxAnisotropy := 1;
  Sampler.ComparisonFunc := D3D11_COMPARISON_NEVER;
  Check(FDevice.CreateSamplerState(Sampler, FSampler), 'CreateSamplerState');
  Raster := Default(D3D11_RASTERIZER_DESC);
  Raster.FillMode := D3D11_FILL_SOLID;
  Raster.CullMode := D3D11_CULL_NONE;
  Raster.DepthClipEnable := True;
  Check(FDevice.CreateRasterizerState(Raster, FRaster), 'CreateRasterizerState');
  Buffer := Default(D3D11_BUFFER_DESC);
  Buffer.ByteWidth := 16;
  Buffer.Usage := D3D11_USAGE_DYNAMIC;
  Buffer.BindFlags := D3D11_BIND_CONSTANT_BUFFER;
  Buffer.CPUAccessFlags := D3D11_CPU_ACCESS_WRITE;
  Check(FDevice.CreateBuffer(Buffer, nil, FConstants), 'CreateConstantBuffer');
end;

procedure TSyncBackgroundCapture.RecordCapture(const Image: ID3D11Texture2D;
  const Desc: D3D11_TEXTURE2D_DESC);
var
  Region: D3D11_BOX;
  Viewport: D3D11_VIEWPORT;
  Map: D3D11_MAPPED_SUBRESOURCE;
  View, EmptyView: ID3D11ShaderResourceView;
  Extent: TFourSingleArray;
begin
  Region := Default(D3D11_BOX);
  Region.Right := FCanvasWidth;
  Region.Bottom := FCanvasHeight;
  Region.Back := 1;

  if (FPreviewWidth = FCanvasWidth) and (FPreviewHeight = FCanvasHeight) and
    (FPreviewFormat = Desc.Format) then
  begin
    FDeferred.CopySubresourceRegion(FPreview, 0, 0, 0, 0, Image, 0, @Region);
    Exit;
  end;

  PrepareShaders;
  Extent := Default(TFourSingleArray);
  Extent[0] := FCanvasWidth / Desc.Width;
  Extent[1] := FCanvasHeight / Desc.Height;
  if (Desc.BindFlags and D3D11_BIND_SHADER_RESOURCE) <> 0 then
    MakeSourceView(FDevice, Image, Desc.Format, View);
  if View = nil then
  begin
    PrepareCopy(Desc);
    FDeferred.CopySubresourceRegion(FCopy, 0, 0, 0, 0, Image, 0, @Region);
    View := FCopyView;
    Extent[0] := 1;
    Extent[1] := 1;
  end;

  Check(FDeferred.Map(FConstants, 0, D3D11_MAP_WRITE_DISCARD, 0, Map), 'MapConstants');
  Move(Extent, Map.pData^, SizeOf(Extent));
  FDeferred.Unmap(FConstants, 0);
  Viewport := Default(D3D11_VIEWPORT);
  Viewport.Width := FPreviewWidth;
  Viewport.Height := FPreviewHeight;
  Viewport.MaxDepth := 1;
  FDeferred.RSSetState(FRaster);
  FDeferred.RSSetViewports(1, @Viewport);
  FDeferred.IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  FDeferred.VSSetShader(FVertexShader, nil, 0);
  FDeferred.PSSetShader(FPixelShader, nil, 0);
  FDeferred.PSSetConstantBuffers(0, 1, FConstants);
  FDeferred.PSSetShaderResources(0, 1, View);
  FDeferred.PSSetSamplers(0, 1, FSampler);
  FDeferred.OMSetRenderTargets(1, FPreviewView, nil);
  FDeferred.Draw(3, 0);
  EmptyView := nil;
  FDeferred.PSSetShaderResources(0, 1, EmptyView);
  FDeferred.OMSetRenderTargets(0, nil, nil);
end;

function TSyncBackgroundCapture.Capture(Video: PFILTER_PROC_VIDEO;
  IncludeReference: Boolean): Boolean;
var
  Image: ID3D11Texture2D;
  Desc: D3D11_TEXTURE2D_DESC;
  Device: ID3D11Device;
  Immediate: ID3D11DeviceContext;
  Commands: ID3D11CommandList;
  Width, Height: Integer;
begin
  Result := False;
  if (Video = nil) or (Video^.Object_ = nil) then Exit;
  // SCENE_INFO::FLAG_REFERENCE_FRAME は SDK 2026/10/17 以降。
  if not IncludeReference and (Video^.Scene <> nil) and ((Video^.Scene^.Flag and 1) <> 0) then Exit;
  FLock.Acquire;
  try
    FValid := False;
    FCanvasWidth := 0;
    FCanvasHeight := 0;
    try
      if not TryInputTexture(Video, Image, Desc, Width, Height) then Exit;
      FCanvasWidth := Width;
      FCanvasHeight := Height;
      Image.GetDevice(Device);
      SelectDevice(Device);
      PrepareSurface(Desc);
      RecordCapture(Image, Desc);
      Check(FDeferred.FinishCommandList(False, Commands), 'FinishCommandList');
      FDevice.GetImmediateContext(Immediate);
      SubmitLock.Acquire;
      try
        Immediate.ExecuteCommandList(Commands, True);
      finally
        SubmitLock.Release;
      end;
      Check(FDevice.GetDeviceRemovedReason, 'ExecuteCapture');
      FValid := True;
      Result := True;
    except
      on E: Exception do
      begin
        // 失敗したキャプチャに残るホスト画像や一時状態を次回へ持ち越さない。
        FDeferred := nil;
        OutputDebugString(PWideChar('SYNC_BackgroundCapture: ' + E.Message));
      end;
    end;
  finally
    FLock.Release;
  end;
end;

function TSyncBackgroundCapture.CopyFrame(out Frame: TSyncBackgroundFrame): Boolean;
var
  Desc: D3D11_TEXTURE2D_DESC;
  Staging: ID3D11Texture2D;
  Context: ID3D11DeviceContext;
  Map: D3D11_MAPPED_SUBRESOURCE;
  RowBytes, Y: Integer;
begin
  Frame := Default(TSyncBackgroundFrame);
  Result := False;
  FLock.Acquire;
  try
    Frame.CanvasWidth := FCanvasWidth;
    Frame.CanvasHeight := FCanvasHeight;
    if not FValid then Exit;
    FPreview.GetDesc(Desc);
    Desc.Usage := D3D11_USAGE_STAGING;
    Desc.BindFlags := 0;
    Desc.CPUAccessFlags := D3D11_CPU_ACCESS_READ;
    if FDevice.CreateTexture2D(Desc, nil, Staging) < 0 then Exit;
    FDevice.GetImmediateContext(Context);
    SubmitLock.Acquire;
    try
      Context.CopyResource(Staging, FPreview);
      if Context.Map(Staging, 0, D3D11_MAP_READ, 0, Map) < 0 then Exit;
      try
        RowBytes := FPreviewWidth * 4;
        SetLength(Frame.Pixels, RowBytes * FPreviewHeight);
        for Y := 0 to FPreviewHeight - 1 do
          Move((PByte(Map.pData) + NativeInt(Y)*Map.RowPitch)^, Frame.Pixels[Y*RowBytes], RowBytes);
        Frame.Width := FPreviewWidth;
        Frame.Height := FPreviewHeight;
        Result := True;
      finally
        Context.Unmap(Staging, 0);
      end;
    finally
      SubmitLock.Release;
    end;
  finally
    FLock.Release;
  end;
end;

initialization
  ShaderLock := TCriticalSection.Create;
  SubmitLock := TCriticalSection.Create;
finalization
  VertexCode := nil;
  PixelCode := nil;
  SubmitLock.Free;
  ShaderLock.Free;
end.
