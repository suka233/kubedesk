use super::{Activations, Transform, display_aperture, error, mf};
use crate::{
    CodecInfo, DecodedFrame, DecodedSurface, DecoderOutput, Error, NativeDecodedFrame, Result,
};
use std::{
    ffi::c_void,
    mem::ManuallyDrop,
    slice,
    sync::{Arc, Mutex, OnceLock},
    thread,
    time::{Duration, Instant},
};
use windows::{
    Win32::{
        Foundation::{HMODULE, LUID, RECT},
        Graphics::{
            Direct3D::D3D_DRIVER_TYPE_UNKNOWN,
            Direct3D11::*,
            Dxgi::{
                Common::*, CreateDXGIFactory1, DXGI_ADAPTER_FLAG_SOFTWARE, IDXGIAdapter1,
                IDXGIFactory4, IDXGIResource,
            },
        },
        Media::MediaFoundation::*,
    },
    core::{AgileReference, BOOL, Interface},
};

pub(super) struct DecodeDevice {
    manager: IMFDXGIDeviceManager,
    graphics: Arc<Graphics>,
}

struct Graphics {
    adapter: u64,
    device: ID3D11Device,
    context: ID3D11DeviceContext,
    converter: Mutex<Option<Converter>>,
}

impl DecodeDevice {
    pub(super) fn open(info: CodecInfo, adapter: u64) -> Result<Transform> {
        let mut last = Error::UnsupportedCodec(info.kind);
        let device = Self::new(adapter)?;
        for activation in Activations::new(info, false, None)?
            .values()
            .iter()
            .flatten()
        {
            let result =
                Transform::activate(activation, info, None, super::CBR).and_then(|mut instance| {
                    instance.decode_device = Some(Self {
                        manager: device.manager.clone(),
                        graphics: device.graphics.clone(),
                    });
                    instance.configure(None)?;
                    Ok(instance)
                });
            match result {
                Ok(instance) => return Ok(instance),
                Err(error) => last = error,
            }
        }
        Err(last)
    }

    fn new(adapter: u64) -> Result<Self> {
        let luid = LUID {
            LowPart: adapter as u32,
            HighPart: (adapter >> 32) as i32,
        };
        // SAFETY: the factory and device calls use live typed interfaces and
        // local output slots. The device uses D3D11 runtime synchronization.
        unsafe {
            let factory: IDXGIFactory4 = mf("create DXGI factory", CreateDXGIFactory1())?;
            let dxgi: IDXGIAdapter1 = mf("find Flutter adapter", factory.EnumAdapterByLuid(luid))?;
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
                }),
            })
        }
    }

    pub(super) fn attach(
        &self,
        transform: &IMFTransform,
        attributes: &IMFAttributes,
    ) -> Result<()> {
        // SAFETY: live manager and MFT interfaces on the owner MTA.
        unsafe {
            if attributes.GetUINT32(&MF_SA_D3D11_AWARE).unwrap_or(0) == 0 {
                return Err(error(
                    "configure decoder D3D11 manager",
                    "MFT is not D3D11-aware",
                ));
            }
            mf(
                "configure decoder D3D11 manager",
                transform
                    .ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, self.manager.as_raw() as usize),
            )
        }
    }

    pub(super) fn frame(
        &self,
        sample: IMFSample,
        media: &IMFMediaType,
        width: u32,
        height: u32,
        pts: i64,
    ) -> Result<DecoderOutput> {
        let aperture = display_aperture(media, width, height)?;
        let (x, y, width, height) = aperture;
        crate::frame::validate_dimensions(width, height)?;
        // SAFETY: sample index zero is checked by the API. The sample owns its
        // allocator slot, which remains leased even if the MFT decodes again.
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
            Ok(DecoderOutput::Native(NativeDecodedFrame {
                width,
                height,
                pts,
                surface: DecodedSurface::D3d11(D3dDecodedSurface {
                    _sample: mf(
                        "retain decoded sample across apartments",
                        AgileReference::new(&sample),
                    )?,
                    texture,
                    subresource,
                    desc,
                    aperture,
                    graphics: self.graphics.clone(),
                    converted: OnceLock::new(),
                }),
            }))
        }
    }
}

/// A decoded NV12 texture and its Media Foundation output-sample lease.
pub struct D3dDecodedSurface {
    _sample: AgileReference<IMFSample>,
    texture: ID3D11Texture2D,
    subresource: u32,
    desc: D3D11_TEXTURE2D_DESC,
    aperture: (u32, u32, u32, u32),
    graphics: Arc<Graphics>,
    converted: OnceLock<Result<SharedBgra>>,
}

/// An immutable BGRA texture opened by Flutter using a legacy DXGI share handle.
pub struct SharedBgra {
    texture: ID3D11Texture2D,
    handle: usize,
    adapter: u64,
}

impl SharedBgra {
    /// Borrow the D3D11 texture. The receiver must AddRef before saving it.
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
    /// Convert on the decoder's GPU when a renderer first needs this frame.
    pub fn shared_bgra(&self) -> std::result::Result<&SharedBgra, &Error> {
        self.converted
            .get_or_init(|| {
                let mut converter = self
                    .graphics
                    .converter
                    .lock()
                    .expect("video processor poisoned");
                let geometry = (self.desc.Width, self.desc.Height, self.aperture);
                if converter
                    .as_ref()
                    .is_none_or(|converter| converter.geometry != geometry)
                {
                    *converter = Some(Converter::new(&self.graphics, geometry)?);
                }
                converter
                    .as_ref()
                    .expect("configured video processor")
                    .convert(self)
            })
            .as_ref()
    }

    pub(crate) fn read_i420(&self, pts: i64) -> Result<DecodedFrame> {
        let graphics = &self.graphics;
        let desc = D3D11_TEXTURE2D_DESC {
            ArraySize: 1,
            Usage: D3D11_USAGE_STAGING,
            BindFlags: 0,
            CPUAccessFlags: D3D11_CPU_ACCESS_READ.0 as u32,
            MiscFlags: 0,
            ..self.desc
        };
        let staging = graphics.texture(&desc)?;
        // SAFETY: the source lease is still live. The staging texture has the
        // same coded size and format, and has exactly one readable subresource.
        unsafe {
            graphics.context.CopySubresourceRegion(
                &staging,
                0,
                0,
                0,
                0,
                &self.texture,
                self.subresource,
                None,
            )
        };
        graphics.wait_for_gpu()?;
        let mut mapped = D3D11_MAPPED_SUBRESOURCE::default();
        // SAFETY: the GPU has finished writing to this CPU-readable staging texture.
        unsafe {
            mf(
                "map decoder readback",
                graphics
                    .context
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
        let _mapped = Mapping(&graphics.context, &staging);
        let stride = mapped.RowPitch as usize;
        if mapped.pData.is_null() || stride < desc.Width as usize {
            return Err(Error::InvalidFrame("invalid decoder staging stride"));
        }
        let length = stride * (desc.Height + desc.Height.div_ceil(2)) as usize;
        // SAFETY: D3D11 maps NV12 as luma followed by interleaved chroma with
        // the same row pitch. The slice is read only while Map is live.
        let bytes = unsafe { slice::from_raw_parts(mapped.pData.cast::<u8>(), length) };
        crate::native::visible_nv12(bytes, (desc.Width, desc.Height), stride, self.aperture, pts)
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
            let enumerator = mf(
                "enumerate decoder video processor",
                device.CreateVideoProcessorEnumerator(&D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
                    InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
                    InputWidth: input_width,
                    InputHeight: input_height,
                    OutputWidth: width,
                    OutputHeight: height,
                    Usage: D3D11_VIDEO_USAGE_OPTIMAL_SPEED,
                    ..Default::default()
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

    fn convert(&self, source: &D3dDecodedSurface) -> Result<SharedBgra> {
        let graphics = &source.graphics;
        let (_, _, (_, _, width, height)) = self.geometry;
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
        let mut input_view = None;
        let mut output_view = None;
        // SAFETY: both textures are on the processor's device. Input selects
        // the exact decoded array slice, and the BGRA output is independent.
        unsafe {
            mf(
                "create decoder processor input",
                self.device.CreateVideoProcessorInputView(
                    &source.texture,
                    &self.enumerator,
                    &D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC {
                        FourCC: 0,
                        ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D,
                        Anonymous: D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC_0 {
                            Texture2D: D3D11_TEX2D_VPIV {
                                MipSlice: 0,
                                ArraySlice: source.subresource,
                            },
                        },
                    },
                    Some(&mut input_view),
                ),
            )?;
            mf(
                "create decoder processor output",
                self.device.CreateVideoProcessorOutputView(
                    &texture,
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
            mf("convert decoder texture to BGRA", result)?;
            graphics.wait_for_gpu()?;
            let resource: IDXGIResource = mf("query shared decoder texture", texture.cast())?;
            let handle = mf("get decoder DXGI handle", resource.GetSharedHandle())?;
            Ok(SharedBgra {
                texture,
                handle: handle.0 as usize,
                adapter: graphics.adapter,
            })
        }
    }
}

impl Graphics {
    fn texture(&self, desc: &D3D11_TEXTURE2D_DESC) -> Result<ID3D11Texture2D> {
        let mut texture = None;
        // SAFETY: descriptor is initialized and the texture has no CPU initial data.
        unsafe {
            mf(
                "allocate decoder texture",
                self.device.CreateTexture2D(desc, None, Some(&mut texture)),
            )?
        };
        output(texture, "allocate decoder texture")
    }

    fn wait_for_gpu(&self) -> Result<()> {
        let mut query = None;
        // SAFETY: an event query observes all previously submitted commands on
        // this immediate context. The output type for an event query is BOOL.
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
            let query = output(query, "decoder GPU completion query")?;
            self.context.End(&query);
            self.context.Flush();
            let deadline = Instant::now() + Duration::from_millis(50);
            loop {
                let mut ready = BOOL(0);
                mf(
                    "poll decoder GPU completion",
                    self.context.GetData(
                        &query,
                        Some((&mut ready as *mut BOOL).cast()),
                        size_of::<BOOL>() as u32,
                        D3D11_ASYNC_GETDATA_DONOTFLUSH.0 as u32,
                    ),
                )?;
                if ready.as_bool() {
                    return mf(
                        "check decoder D3D11 device",
                        self.device.GetDeviceRemovedReason(),
                    );
                }
                if Instant::now() >= deadline {
                    return Err(Error::WorkerTimedOut {
                        operation: "wait for decoder GPU completion",
                    });
                }
                thread::sleep(Duration::from_micros(150));
            }
        }
    }
}

fn output<T>(value: Option<T>, operation: &'static str) -> Result<T> {
    value.ok_or_else(|| error(operation, "missing COM object"))
}
