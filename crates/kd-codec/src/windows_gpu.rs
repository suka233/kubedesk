//! D3D11 input preparation for a hardware transform on the capture adapter.

use std::{
    mem::ManuallyDrop,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};

use windows::{
    Win32::{
        Foundation::{E_NOTIMPL, E_POINTER},
        Graphics::{
            Direct3D11::*,
            Dxgi::{Common::*, IDXGIDevice},
        },
        Media::MediaFoundation::*,
    },
    core::{IUnknown, Interface, Ref, implement},
};

use super::{error, mf};
use crate::{EncoderConfig, Result};

const SURFACES: usize = 4;
const INPUT_SPACE: DXGI_COLOR_SPACE_TYPE = DXGI_COLOR_SPACE_RGB_FULL_G22_NONE_P709;
const OUTPUT_SPACE: DXGI_COLOR_SPACE_TYPE = DXGI_COLOR_SPACE_YCBCR_STUDIO_G22_LEFT_P709;

pub(super) fn adapter_filter(device: &ID3D11Device) -> Result<IMFAttributes> {
    let dxgi: IDXGIDevice = mf("capture DXGI device", device.cast())?;
    // SAFETY: These interfaces return owning references and the adapter's LUID.
    let luid = unsafe {
        let adapter = mf("capture graphics adapter", dxgi.GetAdapter())?;
        mf("capture adapter description", adapter.GetDesc())?.AdapterLuid
    };
    let mut blob = [0; 8];
    blob[..4].copy_from_slice(&luid.LowPart.to_le_bytes());
    blob[4..].copy_from_slice(&luid.HighPart.to_le_bytes());
    let mut attributes = None;
    // SAFETY: The attributes store is writable and SetBlob copies the LUID.
    unsafe {
        mf(
            "allocate adapter filter",
            MFCreateAttributes(&mut attributes, 1),
        )?;
        let attributes = attributes.ok_or_else(|| error("allocate adapter filter", E_POINTER))?;
        mf(
            "set encoder adapter",
            attributes.SetBlob(&MFT_ENUM_ADAPTER_LUID, &blob),
        )?;
        Ok(attributes)
    }
}

pub(super) fn texture_device(texture: &ID3D11Texture2D) -> Result<ID3D11Device> {
    // SAFETY: The live texture returns a reference to its owning device.
    mf("capture texture device", unsafe { texture.GetDevice() })
}

pub(super) struct GpuInput {
    pub(super) device: ID3D11Device,
    _manager: IMFDXGIDeviceManager,
    video_device: ID3D11VideoDevice,
    context: ID3D11VideoContext1,
    enumerator: ID3D11VideoProcessorEnumerator1,
    processor: ID3D11VideoProcessor,
    pool: Vec<Surface>,
    next: usize,
}

impl GpuInput {
    pub(super) fn new(
        device: &ID3D11Device,
        transform: &IMFTransform,
        config: &EncoderConfig,
    ) -> Result<Self> {
        let video_device: ID3D11VideoDevice = mf("D3D11 video device", device.cast())?;
        // SAFETY: The immediate context belongs to the same device as the textures.
        let context = mf("D3D11 immediate context", unsafe {
            device.GetImmediateContext()
        })?;
        let multithread: ID3D11Multithread = mf("D3D11 context protection", context.cast())?;
        let context: ID3D11VideoContext1 = mf("D3D11 video context", context.cast())?;
        // SAFETY: The immediate context is shared with capture and the MFT.
        let _ = unsafe { multithread.SetMultithreadProtected(true) };
        let rate = DXGI_RATIONAL {
            Numerator: config.framerate,
            Denominator: 1,
        };
        let content = D3D11_VIDEO_PROCESSOR_CONTENT_DESC {
            InputFrameFormat: D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
            InputFrameRate: rate,
            InputWidth: config.width,
            InputHeight: config.height,
            OutputFrameRate: rate,
            OutputWidth: config.width,
            OutputHeight: config.height,
            Usage: D3D11_VIDEO_USAGE_OPTIMAL_SPEED,
        };
        // SAFETY: The descriptor is valid for progressive, same-size video on this device.
        let enumerator = mf("enumerate D3D11 video processor", unsafe {
            video_device.CreateVideoProcessorEnumerator(&content)
        })?;
        let enumerator: ID3D11VideoProcessorEnumerator1 =
            mf("D3D11 color conversion support", enumerator.cast())?;
        // SAFETY: These are the exact texture formats and color spaces of the conversion.
        let supported = mf("check D3D11 BGRA-to-NV12 support", unsafe {
            enumerator.CheckVideoProcessorFormatConversion(
                DXGI_FORMAT_B8G8R8A8_UNORM,
                INPUT_SPACE,
                DXGI_FORMAT_NV12,
                OUTPUT_SPACE,
            )
        })?;
        if !supported.as_bool() {
            return Err(error(
                "D3D11 video processor",
                "BGRA to limited-range BT.709 NV12 unavailable",
            ));
        }
        // SAFETY: Index zero is the first processing mode on this enumerator.
        let processor = mf("create D3D11 video processor", unsafe {
            video_device.CreateVideoProcessor(&enumerator, 0)
        })?;
        // SAFETY: The processor and context use the same device, with one progressive input.
        unsafe {
            context.VideoProcessorSetStreamFrameFormat(
                &processor,
                0,
                D3D11_VIDEO_FRAME_FORMAT_PROGRESSIVE,
            );
            context.VideoProcessorSetStreamAutoProcessingMode(&processor, 0, false);
            context.VideoProcessorSetStreamColorSpace1(&processor, 0, INPUT_SPACE);
            context.VideoProcessorSetOutputColorSpace1(&processor, OUTPUT_SPACE);
        }
        let mut pool = Vec::with_capacity(SURFACES);
        for _ in 0..SURFACES {
            pool.push(Surface::new(device, &video_device, &enumerator, config)?);
        }

        let mut manager = None;
        let mut token = 0;
        // SAFETY: The transform is live on its owner MTA. Retain the manager
        // for the lifetime of the transform after passing its IUnknown pointer.
        let manager = unsafe {
            mf(
                "create DXGI device manager",
                MFCreateDXGIDeviceManager(&mut token, &mut manager),
            )?;
            let manager = manager.ok_or_else(|| error("create DXGI device manager", E_POINTER))?;
            mf(
                "bind DXGI device manager",
                manager.ResetDevice(device, token),
            )?;
            mf(
                "set encoder DXGI device manager",
                transform.ProcessMessage(MFT_MESSAGE_SET_D3D_MANAGER, manager.as_raw() as usize),
            )?;
            manager
        };
        Ok(Self {
            device: device.clone(),
            _manager: manager,
            video_device,
            context,
            enumerator,
            processor,
            pool,
            next: 0,
        })
    }

    pub(super) fn convert(
        &mut self,
        texture: &ID3D11Texture2D,
        config: &EncoderConfig,
    ) -> Result<&Surface> {
        let mut desc = D3D11_TEXTURE2D_DESC::default();
        // SAFETY: The input's actual format and dimensions are checked before use.
        unsafe { texture.GetDesc(&mut desc) };
        if (desc.Width, desc.Height, desc.Format)
            != (config.width, config.height, DXGI_FORMAT_B8G8R8A8_UNORM)
            || (desc.ArraySize, desc.MipLevels, desc.SampleDesc.Count) != (1, 1, 1)
        {
            return Err(error(
                "D3D11 input texture",
                "expected a single matching BGRA surface",
            ));
        }
        let index = (0..SURFACES)
            .map(|offset| (self.next + offset) % SURFACES)
            .find(|&index| self.pool[index].available.load(Ordering::Acquire))
            .ok_or_else(|| {
                error(
                    "D3D11 input texture",
                    "encoder still holds all NV12 surfaces",
                )
            })?;
        let surface = &self.pool[index];
        let input_desc = D3D11_VIDEO_PROCESSOR_INPUT_VIEW_DESC {
            ViewDimension: D3D11_VPIV_DIMENSION_TEXTURE2D,
            ..Default::default()
        };
        let mut input = None;
        // SAFETY: View creation and conversion use textures on the processor's device.
        unsafe {
            mf(
                "create BGRA video input view",
                self.video_device.CreateVideoProcessorInputView(
                    texture,
                    &self.enumerator,
                    &input_desc,
                    Some(&mut input),
                ),
            )?;
            let mut stream = D3D11_VIDEO_PROCESSOR_STREAM {
                Enable: true.into(),
                pInputSurface: ManuallyDrop::new(input),
                ..Default::default()
            };
            let result = self.context.VideoProcessorBlt(
                &self.processor,
                &surface.view,
                0,
                std::slice::from_ref(&stream),
            );
            ManuallyDrop::drop(&mut stream.pInputSurface);
            mf("D3D11 BGRA-to-NV12 conversion", result)?;
        }
        self.next = (index + 1) % SURFACES;
        Ok(surface)
    }
}

pub(super) struct Surface {
    texture: ID3D11Texture2D,
    view: ID3D11VideoProcessorOutputView,
    available: Arc<AtomicBool>,
}

impl Surface {
    fn new(
        device: &ID3D11Device,
        video_device: &ID3D11VideoDevice,
        enumerator: &ID3D11VideoProcessorEnumerator1,
        config: &EncoderConfig,
    ) -> Result<Self> {
        let desc = D3D11_TEXTURE2D_DESC {
            Width: config.width,
            Height: config.height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_NV12,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_DEFAULT,
            BindFlags: D3D11_BIND_RENDER_TARGET.0 as u32,
            ..Default::default()
        };
        let view_desc = D3D11_VIDEO_PROCESSOR_OUTPUT_VIEW_DESC {
            ViewDimension: D3D11_VPOV_DIMENSION_TEXTURE2D,
            ..Default::default()
        };
        let mut texture = None;
        let mut view = None;
        // SAFETY: The output view is the only subresource of this NV12 render target.
        unsafe {
            mf(
                "allocate NV12 texture",
                device.CreateTexture2D(&desc, None, Some(&mut texture)),
            )?;
            let texture = texture.ok_or_else(|| error("allocate NV12 texture", E_POINTER))?;
            mf(
                "create NV12 video output view",
                video_device.CreateVideoProcessorOutputView(
                    &texture,
                    enumerator,
                    &view_desc,
                    Some(&mut view),
                ),
            )?;
            let view = view.ok_or_else(|| error("create NV12 video output view", E_POINTER))?;
            Ok(Self {
                texture,
                view,
                available: Arc::new(AtomicBool::new(true)),
            })
        }
    }

    pub(super) fn sample(&self, time: i64, duration: i64) -> Result<IMFSample> {
        // SAFETY: The MF buffer refers to the only subresource. The MFT retains
        // the tracked sample for as long as it needs the surface.
        unsafe {
            let buffer = mf(
                "wrap NV12 DXGI texture",
                MFCreateDXGISurfaceBuffer(&ID3D11Texture2D::IID, &self.texture, 0, false),
            )?;
            let layout: IMF2DBuffer = mf("DXGI buffer layout", buffer.cast())?;
            let length = mf("NV12 sample length", layout.GetContiguousLength())?;
            mf("set NV12 sample length", buffer.SetCurrentLength(length))?;
            let tracked = mf("allocate tracked DXGI sample", MFCreateTrackedSample())?;
            let sample: IMFSample = mf("tracked DXGI sample", tracked.cast())?;
            mf("attach DXGI sample buffer", sample.AddBuffer(&buffer))?;
            mf("set DXGI sample time", sample.SetSampleTime(time))?;
            mf(
                "set DXGI sample duration",
                sample.SetSampleDuration(duration),
            )?;
            let callback: IMFAsyncCallback = ReleaseSurface(self.available.clone()).into();
            mf(
                "track encoder surface use",
                tracked.SetAllocator(&callback, None::<&IUnknown>),
            )?;
            self.available.store(false, Ordering::Release);
            Ok(sample)
        }
    }
}

#[implement(IMFAsyncCallback)]
struct ReleaseSurface(Arc<AtomicBool>);

impl IMFAsyncCallback_Impl for ReleaseSurface_Impl {
    fn GetParameters(&self, _: *mut u32, _: *mut u32) -> windows::core::Result<()> {
        Err(E_NOTIMPL.into())
    }

    fn Invoke(&self, _: Ref<IMFAsyncResult>) -> windows::core::Result<()> {
        self.0.store(true, Ordering::Release);
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::super::Encoder;
    use super::*;
    use crate::{
        CodecInfo, CodecKind, Error, NativeFrame, NativeSurface, PixelFormat, Plane, RawFrame,
        VideoEncoder,
    };
    use windows::Win32::{
        Foundation::HMODULE,
        Graphics::{Direct3D::D3D_DRIVER_TYPE_HARDWARE, Dxgi::IDXGIAdapter},
    };

    #[test]
    #[ignore = "requires a Windows GPU with a D3D11-aware HEVC encoder"]
    fn hardware_hevc_d3d11_encodes_and_falls_back_to_cpu() {
        let config = EncoderConfig {
            framerate: 60,
            ..Default::default()
        };
        let (width, height) = (config.width, config.height);
        let stride = width as usize * 4;
        let pixels = [32, 64, 128, 255].repeat(width as usize * height as usize);
        let mut device = None;
        // SAFETY: This test creates a standalone hardware device and captures no desktop.
        unsafe {
            D3D11CreateDevice(
                None::<&IDXGIAdapter>,
                D3D_DRIVER_TYPE_HARDWARE,
                HMODULE::default(),
                D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
                None,
                D3D11_SDK_VERSION,
                Some(&mut device),
                None,
                None,
            )
            .unwrap();
        }
        let device = device.unwrap();
        let make_texture = |format| {
            let mut texture = None;
            let desc = D3D11_TEXTURE2D_DESC {
                Width: width,
                Height: height,
                MipLevels: 1,
                ArraySize: 1,
                Format: format,
                SampleDesc: DXGI_SAMPLE_DESC {
                    Count: 1,
                    Quality: 0,
                },
                Usage: D3D11_USAGE_DEFAULT,
                ..Default::default()
            };
            let data = D3D11_SUBRESOURCE_DATA {
                pSysMem: pixels.as_ptr().cast(),
                SysMemPitch: stride as u32,
                SysMemSlicePitch: 0,
            };
            // SAFETY: The input data covers a complete four-byte-per-pixel texture.
            unsafe {
                device
                    .CreateTexture2D(&desc, Some(&data), Some(&mut texture))
                    .unwrap()
            };
            texture.unwrap()
        };
        let bgra = make_texture(DXGI_FORMAT_B8G8R8A8_UNORM);
        let rgba = make_texture(DXGI_FORMAT_R8G8B8A8_UNORM);
        let mut encoder = Encoder::new(
            CodecInfo {
                kind: CodecKind::H265,
                hardware: true,
            },
            config,
        )
        .unwrap();
        assert!(encoder.supports_native_frames());
        let native = |texture, pts| NativeFrame {
            surface: NativeSurface::D3d11(texture),
            width,
            height,
            format: PixelFormat::Bgra,
            pts,
        };
        let first_pts = 1_000_000;
        for index in 0..SURFACES as i64 * 3 {
            let pts = first_pts + index * 16_667;
            let (packets, timing) = encoder.encode_native(&native(&bgra, pts), false).unwrap();
            assert!(timing.is_some());
            assert_eq!(packets.len(), 1);
            assert_eq!(packets[0].pts, pts);
            if index == 0 {
                assert!(packets[0].keyframe);
            }
        }
        let pts = first_pts + SURFACES as i64 * 3 * 16_667;
        assert!(matches!(
            encoder.encode_native(&native(&rgba, pts), false),
            Err(Error::UnsupportedNativeFrame)
        ));
        assert!(!encoder.supports_native_frames());
        let cpu = RawFrame {
            width,
            height,
            format: PixelFormat::Bgra,
            pts,
            planes: [
                Plane {
                    data: &pixels,
                    stride,
                },
                Plane::default(),
                Plane::default(),
            ],
        };
        // The rejected native call didn't consume this timestamp.
        let packets = encoder.encode(&cpu, false).unwrap();
        assert_eq!(packets.len(), 1);
        assert_eq!(packets[0].pts, pts);
        assert!(packets[0].keyframe);
    }
}
