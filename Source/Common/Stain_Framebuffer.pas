unit Stain_Framebuffer;

// Copyright (c) 2026 VRAMの魔術師
// SPDX-License-Identifier: GPL-3.0-only
// ホストの D3D11 テクスチャへ、表面と道具のレイヤーを合成する。

interface

uses Winapi.Windows, Winapi.D3D11, Winapi.DXGIFormat, Stain_Style;

type
  TStainFramebuffer = class
  private
    FDevice: ID3D11Device;
    FContext: ID3D11DeviceContext;
    FVertex: ID3D11VertexShader;
    FPixel: ID3D11PixelShader;
    FRaster: ID3D11RasterizerState;
    FSampler: ID3D11SamplerState;
    FConstants: ID3D11Buffer;
    FBlends: array[Boolean] of ID3D11BlendState;
    FTexture: ID3D11Texture2D;
    FSource: ID3D11ShaderResourceView;
    FWork: ID3D11Texture2D;
    FWorkView: ID3D11RenderTargetView;
    FGridWidth, FGridHeight, FWorkWidth, FWorkHeight: Integer;
    FWorkFormat: DXGI_FORMAT;
    procedure Prepare(const Device: ID3D11Device; Width, Height: Integer);
    procedure PrepareWork(Format: DXGI_FORMAT; Width, Height: Integer);
    procedure DrawLayer(const Layer: TStainLayer; Width, Height: Integer; KeepAlpha: Boolean);
  public
    // Target は呼出元が所有する。描画コールバック終了後に保持しない。
    function Draw(const Target: ID3D11Texture2D; const Surface, Tool: TStainLayer;
      Width, Height, GridWidth, GridHeight: Integer): Boolean;
  end;

implementation

uses System.Math, System.Types, System.SysUtils, Winapi.D3DCommon, Winapi.D3DCompiler;

const
  BlendFactor: TFourSingleArray = (0, 0, 0, 0);
  SourceCode: AnsiString =
    'cbuffer Mapping : register(b0) { float4 factors; float4 bounds; };' +
    'Texture2D<float4> layer : register(t0); SamplerState linearClamp : register(s0);' +
    'float4 Vertex(uint id : SV_VertexID) : SV_Position {' +
    ' float2 uv = float2((id << 1) & 2, id & 2);' +
    ' return float4(uv * float2(2,-2) + float2(-1,1),0,1); }' +
    'float4 Pixel(float4 position : SV_Position) : SV_Target {' +
    ' float2 p = clamp(position.xy * factors.xy - bounds.xy, 0.5, bounds.zw - 0.5);' +
    ' return layer.SampleLevel(linearClamp, p * factors.zw, 0); }';

var
  VertexCode, PixelCode: ID3DBlob; // 呼出側は D3D11 処理を直列化する。

procedure Check(Status: HRESULT; const Operation: string);
begin
  if Status < 0 then
    raise EInvalidOp.CreateFmt('%s (D3D11: %.8x)', [Operation, Cardinal(Status)]);
end;

function Compile(Entry, Profile: PAnsiChar): ID3DBlob;
var
  Errors: ID3DBlob;
  Status: HRESULT;
begin
  Status := D3DCompile(PAnsiChar(SourceCode), Length(SourceCode), 'StainFramebuffer',
    nil, nil, Entry, Profile, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0, Result, Errors);
  if (Status < 0) and (Errors <> nil) then OutputDebugStringA(Errors.GetBufferPointer);
  Check(Status, 'CompileStainFramebuffer');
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

function TargetView(const Device: ID3D11Device; const Texture: ID3D11Texture2D;
  Format: DXGI_FORMAT; out View: ID3D11RenderTargetView): HRESULT;
var
  Desc: D3D11_RENDER_TARGET_VIEW_DESC;
begin
  Desc := Default(D3D11_RENDER_TARGET_VIEW_DESC);
  Desc.Format := ViewFormat(Format);
  Desc.ViewDimension := D3D11_RTV_DIMENSION_TEXTURE2D;
  Result := Device.CreateRenderTargetView(Texture, @Desc, View);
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

procedure TStainFramebuffer.Prepare(const Device: ID3D11Device; Width, Height: Integer);
var
  Desc: D3D11_TEXTURE2D_DESC;
  Blend: D3D11_BLEND_DESC;
  Raster: D3D11_RASTERIZER_DESC;
  Sampler: D3D11_SAMPLER_DESC;
  Buffer: D3D11_BUFFER_DESC;
  KeepAlpha: Boolean;
begin
  if FDevice <> Device then
  begin
    FContext := nil;
    FVertex := nil;
    FPixel := nil;
    FRaster := nil;
    FSampler := nil;
    FConstants := nil;
    for KeepAlpha := False to True do FBlends[KeepAlpha] := nil;
    FSource := nil;
    FTexture := nil;
    FWorkView := nil;
    FWork := nil;
    FDevice := Device;
  end;
  if FContext = nil then Check(FDevice.CreateDeferredContext(0, FContext), 'CreateDeferredContext');
  if FVertex = nil then
  begin
    if VertexCode = nil then VertexCode := Compile('Vertex', 'vs_5_0');
    Check(FDevice.CreateVertexShader(VertexCode.GetBufferPointer, VertexCode.GetBufferSize,
      nil, @FVertex), 'CreateVertexShader');
  end;
  if FPixel = nil then
  begin
    if PixelCode = nil then PixelCode := Compile('Pixel', 'ps_5_0');
    Check(FDevice.CreatePixelShader(PixelCode.GetBufferPointer, PixelCode.GetBufferSize,
      nil, FPixel), 'CreatePixelShader');
  end;
  if FRaster = nil then
  begin
    Raster := Default(D3D11_RASTERIZER_DESC);
    Raster.FillMode := D3D11_FILL_SOLID;
    Raster.CullMode := D3D11_CULL_NONE;
    Raster.DepthClipEnable := True;
    Raster.ScissorEnable := True;
    Check(FDevice.CreateRasterizerState(Raster, FRaster), 'CreateRasterizerState');
  end;
  if FSampler = nil then
  begin
    Sampler := Default(D3D11_SAMPLER_DESC);
    Sampler.Filter := D3D11_FILTER_MIN_MAG_LINEAR_MIP_POINT;
    Sampler.AddressU := D3D11_TEXTURE_ADDRESS_CLAMP;
    Sampler.AddressV := D3D11_TEXTURE_ADDRESS_CLAMP;
    Sampler.AddressW := D3D11_TEXTURE_ADDRESS_CLAMP;
    Sampler.MaxAnisotropy := 1;
    Sampler.ComparisonFunc := D3D11_COMPARISON_NEVER;
    Check(FDevice.CreateSamplerState(Sampler, FSampler), 'CreateSamplerState');
  end;
  if FConstants = nil then
  begin
    Buffer := Default(D3D11_BUFFER_DESC);
    Buffer.ByteWidth := 2 * SizeOf(TFourSingleArray);
    Buffer.Usage := D3D11_USAGE_DYNAMIC;
    Buffer.BindFlags := D3D11_BIND_CONSTANT_BUFFER;
    Buffer.CPUAccessFlags := D3D11_CPU_ACCESS_WRITE;
    Check(FDevice.CreateBuffer(Buffer, nil, FConstants), 'CreateBuffer');
  end;
  for KeepAlpha := False to True do
    if FBlends[KeepAlpha] = nil then
    begin
      Blend := Default(D3D11_BLEND_DESC);
      with Blend.RenderTarget[0] do
      begin
        BlendEnable := True;
        SrcBlend := D3D11_BLEND_ONE;
        DestBlend := D3D11_BLEND_INV_SRC_ALPHA;
        BlendOp := D3D11_BLEND_OP_ADD;
        SrcBlendAlpha := D3D11_BLEND_ONE;
        DestBlendAlpha := D3D11_BLEND_INV_SRC_ALPHA;
        BlendOpAlpha := D3D11_BLEND_OP_ADD;
        RenderTargetWriteMask := Ord(D3D11_COLOR_WRITE_ENABLE_ALL);
        if KeepAlpha then
        begin
          SrcBlend := D3D11_BLEND_DEST_ALPHA;
          SrcBlendAlpha := D3D11_BLEND_ZERO;
          DestBlendAlpha := D3D11_BLEND_ONE;
        end;
      end;
      Check(FDevice.CreateBlendState(Blend, FBlends[KeepAlpha]), 'CreateBlendState');
    end;
  if (FSource <> nil) and (FGridWidth = Width) and (FGridHeight = Height) then Exit;
  FSource := nil;
  FTexture := nil;
  FGridWidth := Width;
  FGridHeight := Height;
  Desc := TextureDesc(Width, Height, DXGI_FORMAT_R8G8B8A8_UNORM, D3D11_BIND_SHADER_RESOURCE);
  Check(FDevice.CreateTexture2D(Desc, nil, FTexture), 'CreateLayerTexture');
  Check(FDevice.CreateShaderResourceView(FTexture, nil, FSource), 'CreateLayerView');
end;

procedure TStainFramebuffer.PrepareWork(Format: DXGI_FORMAT; Width, Height: Integer);
var
  Desc: D3D11_TEXTURE2D_DESC;
begin
  if (FWorkView <> nil) and (FWorkFormat = Format) and (FWorkWidth = Width) and
    (FWorkHeight = Height) then Exit;
  FWorkView := nil;
  FWork := nil;
  Desc := TextureDesc(Width, Height, Format, D3D11_BIND_RENDER_TARGET);
  Check(FDevice.CreateTexture2D(Desc, nil, FWork), 'CreateFramebufferCopy');
  Check(TargetView(FDevice, FWork, Format, FWorkView), 'CreateFramebufferCopyView');
  FWorkFormat := Format;
  FWorkWidth := Width;
  FWorkHeight := Height;
end;

procedure TStainFramebuffer.DrawLayer(const Layer: TStainLayer; Width, Height: Integer;
  KeepAlpha: Boolean);
var
  Region: D3D11_BOX;
  Scissor: TRect;
  Mapped: D3D11_MAPPED_SUBRESOURCE;
  Constants: array[0..7] of Single;
  EmptyView: ID3D11ShaderResourceView;
begin
  if Layer.Bounds.IsEmpty then Exit;
  Region := Default(D3D11_BOX);
  // 転送領域を常に先頭へ置き、遅延コンテキストが部分転送をエミュレートする機種にも対応する。
  Region.Right := Layer.Bounds.Width;
  Region.Bottom := Layer.Bounds.Height;
  Region.Back := 1;
  Scissor := Rect(Ceil(Layer.Bounds.Left * (Width / FGridWidth) - 0.5),
    Ceil(Layer.Bounds.Top * (Height / FGridHeight) - 0.5),
    Ceil(Layer.Bounds.Right * (Width / FGridWidth) - 0.5),
    Ceil(Layer.Bounds.Bottom * (Height / FGridHeight) - 0.5));
  Constants[0] := FGridWidth / Width;
  Constants[1] := FGridHeight / Height;
  Constants[2] := 1 / FGridWidth;
  Constants[3] := 1 / FGridHeight;
  Constants[4] := Layer.Bounds.Left;
  Constants[5] := Layer.Bounds.Top;
  Constants[6] := Region.Right;
  Constants[7] := Region.Bottom;
  Check(FContext.Map(FConstants, 0, D3D11_MAP_WRITE_DISCARD, 0, Mapped), 'MapLayerConstants');
  Move(Constants, Mapped.pData^, SizeOf(Constants));
  FContext.Unmap(FConstants, 0);
  FContext.UpdateSubresource(FTexture, 0, @Region, @Layer.Pixels[0], Layer.Bounds.Width * 4, 0);
  FContext.RSSetScissorRects(1, @Scissor);
  FContext.PSSetShaderResources(0, 1, FSource);
  FContext.OMSetBlendState(FBlends[KeepAlpha], BlendFactor, $FFFFFFFF);
  FContext.Draw(3, 0);
  EmptyView := nil;
  FContext.PSSetShaderResources(0, 1, EmptyView);
end;

function TStainFramebuffer.Draw(const Target: ID3D11Texture2D; const Surface, Tool: TStainLayer;
  Width, Height, GridWidth, GridHeight: Integer): Boolean;
var
  Device: ID3D11Device;
  Desc: D3D11_TEXTURE2D_DESC;
  View: ID3D11RenderTargetView;
  Immediate: ID3D11DeviceContext;
  Commands: ID3D11CommandList;
  Viewport: D3D11_VIEWPORT;
  Region: D3D11_BOX;
  CopyTarget: Boolean;
begin
  Target.GetDesc(Desc);
  if (Desc.SampleDesc.Count <> 1) or (Desc.ArraySize <> 1) or
    (Cardinal(Width) > Desc.Width) or (Cardinal(Height) > Desc.Height) then Exit(False);
  Target.GetDevice(Device);
  Prepare(Device, GridWidth, GridHeight);
  if Desc.BindFlags and D3D11_BIND_RENDER_TARGET <> 0 then
    TargetView(Device, Target, Desc.Format, View);
  CopyTarget := View = nil;
  if CopyTarget then
  begin
    PrepareWork(Desc.Format, Width, Height);
    View := FWorkView;
  end;
  Region := Default(D3D11_BOX);
  Region.Right := Width;
  Region.Bottom := Height;
  Region.Back := 1;
  Viewport := Default(D3D11_VIEWPORT);
  Viewport.Width := Width;
  Viewport.Height := Height;
  Viewport.MaxDepth := 1;
  try
    if CopyTarget then FContext.CopySubresourceRegion(FWork, 0, 0, 0, 0, Target, 0, @Region);
    FContext.RSSetState(FRaster);
    FContext.RSSetViewports(1, @Viewport);
    FContext.IASetPrimitiveTopology(D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
    FContext.VSSetShader(FVertex, nil, 0);
    FContext.PSSetShader(FPixel, nil, 0);
    FContext.PSSetConstantBuffers(0, 1, FConstants);
    FContext.PSSetSamplers(0, 1, FSampler);
    FContext.OMSetRenderTargets(1, View, nil);
    DrawLayer(Surface, Width, Height, True);
    DrawLayer(Tool, Width, Height, False);
    FContext.OMSetRenderTargets(0, nil, nil);
    if CopyTarget then FContext.CopySubresourceRegion(Target, 0, 0, 0, 0, FWork, 0, @Region);
    Check(FContext.FinishCommandList(False, Commands), 'FinishFramebuffer');
  except
    FContext := nil;
    raise;
  end;
  Device.GetImmediateContext(Immediate);
  Immediate.ExecuteCommandList(Commands, True);
  Check(Device.GetDeviceRemovedReason, 'DrawStainFramebuffer');
  Result := True;
end;

end.
