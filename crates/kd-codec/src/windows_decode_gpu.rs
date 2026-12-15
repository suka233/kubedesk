use super::{error, mf};
use crate::{
    DecodedFrame, DecodedSurface, DecoderOutput, Error, NativeDecodedFrame, PixelFormat, Plane,
    RawFrame, Result,
    windows_gpu_completion::{GpuCompletion, WAIT_OPERATION},
    windows_output_textures::{OutputTexture, OutputTextures},
};
use std::{
    ffi::c_void,
    mem::ManuallyDrop,
    slice,
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    thread,
    time::{Duration, Instant},
};
use windows::{
    Win32::{
        Foundation::{E_OUTOFMEMORY, HMODULE, LUID, RECT},
        Graphics::{
            Direct3D::D3D_DRIVER_TYPE_UNKNOWN,
            Direct3D11::*,
            Dxgi::{
                Common::*, CreateDXGIFactory1, DXGI_ADAPTER_FLAG_SOFTWARE, DXGI_ERROR_NOT_FOUND,
                IDXGIAdapter1, IDXGIFactory1, IDXGIFactory4, IDXGIResource,
            },
        },
        Media::MediaFoundation::*,
    },
    core::{BOOL, HRESULT, Interface},
};

const GPU_COMPLETION_TIMEOUT: Duration = Duration::from_millis(250);

/// Get the LUID of the first hardware adapter in the default DXGI enumeration order.
pub fn default_d3d11_adapter() -> Result<u64> {
    // SAFETY: DXGI returns owned, typed factory and adapter interfaces.
    unsafe {
        let factory: IDXGIFactory1 = mf("create DXGI factory", CreateDXGIFactory1())?;
        for index in 0.. {
            let adapter = match factory.EnumAdapters1(index) {
                Ok(adapter) => adapter,
                Err(reason) if reason.code() == DXGI_ERROR_NOT_FOUND => break,
                Err(reason) => return Err(error("enumerate DXGI adapters", reason)),
            };
            let desc = mf("read DXGI adapter", adapter.GetDesc1())?;
            if desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 == 0 {
                let luid = desc.AdapterLuid;
                return Ok((u64::from(luid.HighPart as u32) << 32) | u64::from(luid.LowPart));
            }
        }
    }
    Err(error("select D3D11 adapter", "no hardware DXGI adapter"))
}

pub(super) struct DecodeDevice {
    manager: IMFDXGIDeviceManager,
    graphics: Arc<Graphics>,
    completion: GpuCompletion<(ID3D11Query, IMFSample, Arc<OutputTexture<BgraTexture>>)>,
    textures: OutputTextures<BgraTexture>,
    texture_count: D3dOutputTextureCount,
}

impl Clone for DecodeDevice {
    fn clone(&self) -> Self {
        // Decoder candidates share the device but own separate output pools.
        Self {
            manager: self.manager.clone(),
            graphics: self.graphics.clone(),
            completion: self.completion.clone(),
            textures: OutputTextures::default(),
            texture_count: D3dOutputTextureCount::default(),
        }
    }
}

struct Graphics {
    adapter: u64,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    converter: Mutex<Option<Converter>>,
    cpu_requested: AtomicBool,
}

impl DecodeDevice {
    pub(super) fn new(adapter: u64) -> Result<Self> {
        let luid = LUID {
            LowPart: adapter as u32,
            HighPart: (adapter >> 32) as i32,
        };
        // SAFETY: the factory and device calls use live typed interfaces and
        // local output slots. The device uses D3D11 runtime synchronization.
        unsafe {
            let factory: IDXGIFactory4 = mf("create DXGI factory", CreateDXGIFactory1())?;
            let dxgi: IDXGIAdapter1 = mf("find decoder adapter", factory.EnumAdapterByLuid(luid))?;
            if mf("read adapter", dxgi.GetDesc1())?.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 != 0
            {
                return Err(error(
                    "create decoder D3D11 device",
                    "software DXGI adapter",
                ));
            }
            let mut device = None;
            let mut context = None;
            mf(
                "create decoder D3D11 device",
                D3D11CreateDevice(
                    &dxgi,
                    D3D_DRIVER_TYPE_UNKNOWN,
                    HMODULE::default(),
                    D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
                    None,
                    D3D11_SDK_VERSION,
                    Some(&mut device),
                    None,
                    Some(&mut context),
                ),
            )?;
            let device = output(device, "decoder D3D11 device")?;
            let context = output(context, "decoder D3D11 context")?;
            let multithread: ID3D11Multithread =
                mf("D3D11 multithread protection", context.cast())?;
            let _ = multithread.SetMultithreadProtected(true);
            let mut token = 0;
            let mut manager = None;
            mf(
                "create decoder DXGI manager",
                MFCreateDXGIDeviceManager(&mut token, &mut manager),
            )?;
            let manager = output(manager, "decoder DXGI manager")?;
            mf(
                "set decoder DXGI device",
                manager.ResetDevice(&device, token),
            )?;
            Ok(Self {
                manager,
                graphics: Arc::new(Graphics {
                    adapter,
                    device,
                    context,
                    converter: Mutex::new(None),
                    cpu_requested: AtomicBool::new(false),
                }),
                completion: GpuCompletion::new(),
                textures: OutputTextures::default(),
                texture_count: D3dOutputTextureCount::default(),
            })
        }
    }

    pub(super) fn cpu_requested(&self) -> bool {
        self.graphics.cpu_requested.load(Ordering::Relaxed)
    }

    pub(super) fn set_manager(&self, transform: &IMFTransform) -> HRESULT {
        // SAFETY: both COM interfaces are live on the owner MTA. The manager
        // interface pointer has the required IUnknown base.
        unsafe {
            (transform.vtable().ProcessMessage)(
                transform.as_raw(),
                MFT_MESSAGE_SET_D3D_MANAGER,
                self.manager.as_raw() as usize,
            )
        }
    }

    pub(super) fn set_output_allocation(transform: &IMFTransform, stream: u32) -> bool {
        // SAFETY: the MFT and its output stream attributes are used on the owner MTA.
        unsafe {
            let attributes = transform.GetOutputStreamAttributes(stream);
            let Ok(attributes) = attributes else {
                tracing::trace!(
                    ?attributes,
                    "D3D11 decoder output stream attributes unavailable"
                );
                return false;
            };
            let flags = attributes.GetUINT32(&MF_SA_D3D11_BINDFLAGS).unwrap_or(0);
            let bind_flags =
                attributes.SetUINT32(&MF_SA_D3D11_BINDFLAGS, flags | D3D11_BIND_DECODER.0 as u32);
            let usage = attributes.SetUINT32(&MF_SA_D3D11_USAGE, D3D11_USAGE_DEFAULT.0 as u32);
            // The video processor reads the NV12 slice on this device. Only
            // the processor's separate BGRA output needs a shared handle.
            tracing::trace!(?bind_flags, ?usage, "D3D11 decoder output allocation hints");
            bind_flags.is_ok() && usage.is_ok()
        }
    }

    pub(super) fn release_completed_samples(&mut self) -> Result<()> {
        self.completion
            .release_completed(|(query, ..)| self.graphics.query_complete(query))
    }

    #[cfg(test)]
    pub(super) fn read_shared_bgra(&self, frame: &D3dDecodedSurface) -> Result<Vec<u8>> {
        use windows::Win32::Foundation::HANDLE;

        let shared = frame
            .shared_bgra()
            .map_err(|reason| error("share decoded texture", reason))?;
        let mut texture: Option<ID3D11Texture2D> = None;
        // SAFETY: the frame owns the legacy handle while this device imports it.
        unsafe {
            mf(
                "import shared decoder texture",
                self.graphics
                    .device
                    .OpenSharedResource(HANDLE(shared.handle() as *mut c_void), &mut texture),
            )?;
        }
        self.graphics.read_bgra(
            &output(texture, "import shared decoder texture")?,
            frame.width,
            frame.height,
        )
    }

    pub(super) fn frame(
        &mut self,
        sample: IMFSample,
        aperture: (u32, u32, u32, u32),
        pts: i64,
    ) -> Result<DecoderOutput> {
        let (x, y, width, height) = aperture;
        crate::frame::validate_dimensions(width, height)?;
        // SAFETY: sample index zero is checked by the API. Keep the sample on
        // the decoder MTA while the processor reads its allocator slot.
        unsafe {
            let buffer = mf("decoder DXGI buffer", sample.GetBufferByIndex(0))?;
            let buffer: IMFDXGIBuffer = mf("decoder DXGI buffer", buffer.cast())?;
            let mut texture: Option<ID3D11Texture2D> = None;
            mf(
                "decoder DXGI resource",
                buffer.GetResource(
                    &ID3D11Texture2D::IID,
                    (&mut texture as *mut Option<ID3D11Texture2D>).cast(),
                ),
            )?;
            let texture = output(texture, "decoder DXGI texture")?;
            let subresource = mf("decoder DXGI subresource", buffer.GetSubresourceIndex())?;
            let device = mf("decoder surface device", texture.GetDevice())?;
            if device != self.graphics.device {
                return Err(error(
                    "decoder DXGI texture",
                    "MFT returned a texture from another device",
                ));
            }
            let mut desc = D3D11_TEXTURE2D_DESC::default();
            texture.GetDesc(&mut desc);
            crate::frame::validate_dimensions(desc.Width, desc.Height)?;
            if desc.Format != DXGI_FORMAT_NV12
                || desc.MipLevels != 1
                || subresource >= desc.ArraySize
                || !x.is_multiple_of(2)
                || !y.is_multiple_of(2)
                || x.checked_add(width).is_none_or(|end| end > desc.Width)
                || y.checked_add(height).is_none_or(|end| end > desc.Height)
            {
                return Err(Error::InvalidFrame(
                    "unsupported decoder DXGI texture layout",
                ));
            }
            let graphics = &self.graphics;
            let Some(target) = self.textures.acquire((width, height), || {
                BgraTexture::new(graphics, width, height, &self.texture_count)
            })?
            else {
                tracing::trace!(pts, "decoder output textures are still leased");
                return Err(Error::DecodeOutputTimedOut { pts });
            };
            let mut converter = graphics.converter.lock().expect("video processor poisoned");
            let geometry = (desc.Width, desc.Height, aperture);
            if converter
                .as_ref()
                .is_none_or(|converter| converter.geometry != geometry)
            {
                *converter = Some(Converter::new(graphics, geometry)?);
            }
            let query = graphics.completion_query()?;
            converter
                .as_ref()
                .expect("configured video processor")
                .convert(&texture, subresource, &target.value.texture)?;
            let completed = graphics.wait_for_gpu(&query);
            self.completion
                .finish((query, sample, target.clone()), pts, completed)?;
            Ok(DecoderOutput::Native(NativeDecodedFrame {
                width,
                height,
                pts,
                surface: DecodedSurface::D3d11(D3dDecodedSurface {
                    target,
                    width,
                    height,
                    graphics: self.graphics.clone(),
                }),
            }))
        }
    }
}

/// An immutable BGRA texture independent of the decoder's sample pool.
#[derive(Clone)]
pub struct D3dDecodedSurface {
    target: Arc<OutputTexture<BgraTexture>>,
    width: u32,
    height: u32,
    graphics: Arc<Graphics>,
}

/// Observer for the BGRA textures allocated by one decoder instance.
#[derive(Clone, Default)]
pub struct D3dOutputTextureCount(Arc<AtomicUsize>);

impl D3dOutputTextureCount {
    /// Allocated output textures, including idle slots and outstanding leases.
    pub fn live(&self) -> usize {
        self.0.load(Ordering::Relaxed)
    }

    /// Whether two observers track the same decoder instance.
    pub fn same_decoder(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}

struct BgraTexture {
    texture: ID3D11Texture2D,
    shared: Result<SharedBgra>,
    count: D3dOutputTextureCount,
}

impl BgraTexture {
    fn new(
        graphics: &Graphics,
        width: u32,
        height: u32,
        count: &D3dOutputTextureCount,
    ) -> Result<Self> {
        let texture = graphics.texture(&D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_DEFAULT,
            BindFlags: (D3D11_BIND_RENDER_TARGET | D3D11_BIND_SHADER_RESOURCE).0 as u32,
            MiscFlags: D3D11_RESOURCE_MISC_SHARED.0 as u32,
            ..Default::default()
        })?;
        // Keep the texture available for readback even if sharing fails.
        let shared = SharedBgra::new(&texture, graphics.adapter);
        count.0.fetch_add(1, Ordering::Relaxed);
        Ok(Self {
            texture,
            shared,
            count: count.clone(),
        })
    }
}

impl Drop for BgraTexture {
    fn drop(&mut self) {
        self.count.0.fetch_sub(1, Ordering::Relaxed);
    }
}

/// An immutable BGRA texture opened by Flutter using a legacy DXGI share handle.
pub struct SharedBgra {
    texture: ID3D11Texture2D,
    handle: usize,
    adapter: u64,
}

impl SharedBgra {
    fn new(texture: &ID3D11Texture2D, adapter: u64) -> Result<Self> {
        let resource: IDXGIResource = mf("query shared decoder texture", texture.cast())?;
        // SAFETY: the live BGRA texture was created with D3D11_RESOURCE_MISC_SHARED.
        let handle = mf("get decoder DXGI handle", unsafe {
            resource.GetSharedHandle()
        })?;
        Ok(Self {
            texture: texture.clone(),
            handle: handle.0 as usize,
            adapter,
        })
    }

    /// Borrow the D3D11 texture. Hold the decoded surface lease until GPU reads complete.
    pub fn texture_ptr(&self) -> *const c_void {
        self.texture.as_raw()
    }

    /// Legacy DXGI handle, owned by the texture for the duration of its lease.
    pub fn handle(&self) -> usize {
        self.handle
    }

    /// DXGI adapter LUID.
    pub fn adapter(&self) -> u64 {
        self.adapter
    }
}

impl D3dDecodedSurface {
    /// Observe allocated output textures without retaining the GPU resources.
    pub fn output_texture_count(&self) -> D3dOutputTextureCount {
        self.target.value.count.clone()
    }

    /// Retire this slot if an external GPU read could not be confirmed complete.
    pub fn retire(&self) {
        self.target.retire();
    }

    /// Asks the decoder that produced this surface to switch to CPU output.
    pub fn request_cpu_output(&self) {
        self.graphics.cpu_requested.store(true, Ordering::Relaxed);
    }

    /// Get the converted texture and its renderer share handle.
    pub fn shared_bgra(&self) -> std::result::Result<&SharedBgra, &Error> {
        self.target.value.shared.as_ref()
    }

    pub(crate) fn read_i420(&self, pts: i64) -> Result<DecodedFrame> {
        let pixels = self.read_bgra()?;
        crate::to_i420(&RawFrame {
            width: self.width,
            height: self.height,
            format: PixelFormat::Bgra,
            planes: [
                Plane {
                    data: &pixels,
                    stride: self.width as usize * 4,
                },
                Plane::default(),
                Plane::default(),
            ],
            pts,
        })
    }

    pub(crate) fn read_bgra(&self) -> Result<Vec<u8>> {
        self.graphics
            .read_bgra(&self.target.value.texture, self.width, self.height)
    }
}

impl Graphics {
    fn read_bgra(&self, texture: &ID3D11Texture2D, width: u32, height: u32) -> Result<Vec<u8>> {
        let staging = self.texture(&D3D11_TEXTURE2D_DESC {
            Width: width,
            Height: height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_STAGING,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            ..Default::default()
        })?;
        let query = self.completion_query()?;
        // SAFETY: both BGRA textures have the same size and format and are on
        // the same device. D3D11 synchronizes this immediate context.
        unsafe { self.context.CopyResource(&staging, texture) };
        if !self.wait_for_gpu(&query)? {
            return Err(Error::WorkerTimedOut {
                operation: WAIT_OPERATION,
            });
        }
        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        // SAFETY: the GPU has finished writing to this CPU-readable staging texture.
        unsafe {
            mf(
                "map decoder readback",
                self.context
                    .Map(&staging, 0, D3D11_MAP_READ, 0, Some(&mut mapped)),
            )?
        };
        struct Mapping<'a>(&'a ID3D11DeviceContext, &'a ID3D11Texture2D);
        impl Drop for Mapping<'_> {
            fn drop(&mut self) {
                // SAFETY: paired with a successful Map of subresource 0.
                unsafe { self.0.Unmap(self.1, 0) };
            }
        }
        let _mapped = Mapping(&self.context, &staging);
        let stride = mapped.RowPitch as usize;
        let row_bytes = width as usize * 4;
        let rows = height as usize;
        if mapped.pData.is_null() || stride < row_bytes {
            return Err(Error::InvalidFrame("invalid decoder staging stride"));
        }
        let mut pixels = Vec::with_capacity(row_bytes * rows);
        for row in 0..rows {
            // SAFETY: each row lies inside the live mapped BGRA texture.
            let bytes = unsafe {
                slice::from_raw_parts(mapped.pData.cast::<u8>().add(row * stride), row_bytes)
            };
            pixels.extend_from_slice(bytes);
        }
        Ok(pixels)
    }
}

type Geometry = (u32, u32, (u32, u32, u32, u32));

struct Converter {
    geometry: Geometry,
    device: ID3D11VideoDevice,
    context: ID3D11VideoContext1,
    enumerator: ID3D11VideoProcessorEnumerator,
    processor: ID3D11VideoProcessor,
}

impl Converter {
    fn new(graphics: &Graphics, geometry: Geometry) -> Result<Self> {
        let (input_width, input_height, (x, y, width, height)) = geometry;
        let source = RECT {
            left: x as i32,
            top: y as i32,
            right: (x + width) as i32,
            bottom: (y + height) as i32,
        };
        let dest = RECT {
            right: width as i32,
            bottom: height as i32,
            ..Default::default()
        };
        // SAFETY: typed view/processor interfaces all come from the graphics
        // device. The rectangles fit the source and output textures.
        unsafe {
            let device: ID3D11VideoDevice =
                mf("decoder video processor device", graphics.device.cast())?;
            let context: ID3D11VideoContext1 =
                mf("decoder video processor context", graphics.context.cast())?;
            // Equal nominal rates describe the one-to-one, progressive blit.
            let rate = DXGI_RATIONAL {
                Numerator: 60,
                Denominator: 1,
            };
            let enumerator = mf(
                "enumerate decoder video processor",
                device.CreateVideoProcessorEnumerator(&D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
                    InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
                    InputFrameRate: rate,
                    InputWidth: input_width,
                    InputHeight: input_height,
                    OutputFrameRate: rate,
                    OutputWidth: width,
                    OutputHeight: height,
                    Usage: D3D11_VIDEO_USAGE_OPTIMAL_SPEED,
                }),
            )?;
            let formats: ID3D11VideoProcessorEnumerator1 =
                mf("query decoder video processor formats", enumerator.cast())?;
            if !mf(
                "check decoder NV12 to BGRA conversion",
                formats.CheckVideoProcessorFormatConversion(
                    DXGI_FORMAT_NV12,
                    DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709,
                    DXGI_FORMAT_B8G8R8A8_UNORM,
                    DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709,
                ),
            )?
            .as_bool()
            {
                return Err(error(
                    "convert decoder texture",
                    "the GPU video processor does not support NV12 to BGRA",
                ));
            }
            let processor = mf(
                "create decoder video processor",
                device.CreateVideoProcessor(&enumerator, 0),
            )?;
            context.VideoProcessorSetStreamFrameFormat(
                &processor,
                0,
                D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
            );
            context.VideoProcessorSetStreamSourceRect(&processor, 0, true, Some(&source));
            context.VideoProcessorSetStreamDestRect(&processor, 0, true, Some(&dest));
            context.VideoProcessorSetOutputTargetRect(&processor, true, Some(&dest));
            context.VideoProcessorSetStreamAutoProcessingMode(&processor, 0, false);
            context.VideoProcessorSetStreamColorSpace1(
                &processor,
                0,
                DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709,
            );
            context.VideoProcessorSetOutputColorSpace1(
                &processor,
                DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709,
            );
            context.VideoProcessorSetOutputAlphaFillMode(
                &processor,
                D3D11_VIDEO_PROCESSOR_ALPHA_FILL_MODE_OPAQUE,
                0,
            );
            Ok(Self {
                geometry,
                device,
                context,
                enumerator,
                processor,
            })
        }
    }

    fn convert(
        &self,
        source: &ID3D11Texture2D,
        subresource: u32,
        target: &ID3D11Texture2D,
    ) -> Result<()> {
        let mut input_view = None;
        let mut output_view = None;
        // SAFETY: both textures are on the processor's device. Input selects
        // the exact decoded array slice, and the BGRA output is independent.
        unsafe {
            mf(
                "create decoder processor input",
                self.device.CreateVideoProcessorInputView(
                    source,
                    &self.enumerator,
                    &D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC {
                        FourCC: 0,
                        ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D,
                        Anonymous: D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC_0 {
                            Texture2D: D3D11_TEX2D_VPIV {
                                MipSlice: 0,
                                ArraySlice: subresource,
                            },
                        },
                    },
                    Some(&mut input_view),
                ),
            )?;
            mf(
                "create decoder processor output",
                self.device.CreateVideoProcessorOutputView(
                    target,
                    &self.enumerator,
                    &D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC {
                        ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D,
                        Anonymous: D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC_0 {
                            Texture2D: D3D11_TEX2D_VPOV { MipSlice: 0 },
                        },
                    },
                    Some(&mut output_view),
                ),
            )?;
            let output_view = output(output_view, "decoder processor output")?;
            let mut stream = D3D11_VIDEO_PROCESSOR_STREAM {
                Enable: true.into(),
                pInputSurface: ManuallyDrop::new(Some(output(
                    input_view,
                    "decoder processor input",
                )?)),
                ..Default::default()
            };
            let result = self.context.VideoProcessorBlt(
                &self.processor,
                &output_view,
                0,
                slice::from_ref(&stream),
            );
            ManuallyDrop::drop(&mut stream.pInputSurface);
            mf("convert decoder texture to BGRA", result)
        }
    }
}

impl Graphics {
    fn texture(&self, desc: &D3D11_TEXTURE2D_DESC) -> Result<ID3D11Texture2D> {
        let mut texture = None;
        // SAFETY: descriptor is initialized and the texture has no CPU initial data.
        let allocation = unsafe { self.device.CreateTexture2D(desc, None, Some(&mut texture)) };
        decoder_texture_allocation(allocation)?;
        output(texture, "allocate decoder texture")
    }

    fn completion_query(&self) -> Result<ID3D11Query> {
        let mut query = None;
        // SAFETY: the descriptor and owning output slot are live.
        unsafe {
            mf(
                "create decoder GPU completion query",
                self.device.CreateQuery(
                    &D3D11_QUERY_DESC {
                        Query: D3D11_QUERY_EVENT,
                        MiscFlags: 0,
                    },
                    Some(&mut query),
                ),
            )?;
        }
        output(query, "decoder GPU completion query")
    }

    fn query_complete(&self, query: &ID3D11Query) -> Result<bool> {
        let mut ready = BOOL(0);
        // SAFETY: the query belongs to this immediate context and writes a BOOL.
        mf("poll decoder GPU completion", unsafe {
            self.context.GetData(
                query,
                Some((&mut ready as *mut BOOL).cast()),
                size_of::<BOOL>() as u32,
                D3D11_ASYNC_GETDATA_DONOTFLUSH.0 as u32,
            )
        })?;
        Ok(ready.as_bool())
    }

    fn wait_for_gpu(&self, query: &ID3D11Query) -> Result<bool> {
        // SAFETY: End places the live event query after the GPU work on this context.
        unsafe {
            self.context.End(query);
            self.context.Flush();
        }
        let deadline = Instant::now() + GPU_COMPLETION_TIMEOUT;
        let complete = loop {
            if self.query_complete(query)? {
                break true;
            }
            if Instant::now() >= deadline {
                break false;
            }
            thread::sleep(Duration::from_micros(150));
        };
        // Check even after a deadline so device loss cannot appear as a frame drop.
        // SAFETY: the graphics device is live for the duration of the call.
        mf("check decoder D3D11 device", unsafe {
            self.device.GetDeviceRemovedReason()
        })?;
        Ok(complete)
    }
}

fn decoder_texture_allocation(result: windows::core::Result<()>) -> Result<()> {
    result.map_err(|reason| {
        let exhausted = reason.code() == E_OUTOFMEMORY;
        let failure = error("allocate decoder texture", reason);
        if exhausted {
            Error::NativeDecode(Box::new(failure))
        } else {
            failure
        }
    })
}

#[cfg(test)]
#[test]
fn video_memory_exhaustion_signals_native_decoder_fallback() {
    let exhausted = decoder_texture_allocation(Err(E_OUTOFMEMORY.into()));
    assert!(matches!(exhausted, Err(Error::NativeDecode(_))));
    let invalid = decoder_texture_allocation(Err(windows::Win32::Foundation::E_INVALIDARG.into()));
    assert!(matches!(invalid, Err(Error::Codec { .. })));
}

fn output<T>(value: Option<T>, operation: &'static str) -> Result<T> {
    value.ok_or_else(|| error(operation, "missing COM object"))
}
