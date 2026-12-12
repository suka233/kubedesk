use std::{
    thread,
    time::{Duration, Instant},
};

use ::windows::{
    Win32::{
        Foundation::{E_FAIL, HMODULE},
        Graphics::{
            Direct3D::{D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_UNKNOWN},
            Direct3D11::*,
            Dxgi::{
                Common::{DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_SAMPLE_DESC},
                IDXGIAdapter,
            },
        },
    },
    core::{Error, Interface, Result as WinResult},
};

use super::platform;
use crate::{CaptureError, CpuFrame, NativeFrame, PixelFormat, Result};

pub(super) fn device(
    adapter: Option<&IDXGIAdapter>,
    flags: D3D11_CREATE_DEVICE_FLAG,
) -> WinResult<(ID3D11Device, ID3D11DeviceContext)> {
    let mut device = None;
    let mut context = None;
    let driver = if adapter.is_some() {
        D3D_DRIVER_TYPE_UNKNOWN
    } else {
        D3D_DRIVER_TYPE_HARDWARE
    };
    // SAFETY: Outputs are writable and UNKNOWN is used with explicit adapters only.
    unsafe {
        D3D11CreateDevice(
            adapter,
            driver,
            HMODULE::default(),
            flags,
            None,
            D3D11_SDK_VERSION,
            Some(&mut device),
            None,
            Some(&mut context),
        )?;
    }
    device
        .zip(context)
        .ok_or_else(|| Error::from_hresult(E_FAIL))
}

pub(super) fn video_device(
    adapter: Option<&IDXGIAdapter>,
) -> WinResult<(ID3D11Device, ID3D11DeviceContext)> {
    let (device, context) = device(
        adapter,
        D3D11_CREATE_DEVICE_BGRA_SUPPORT | D3D11_CREATE_DEVICE_VIDEO_SUPPORT,
    )?;
    let multithread: ID3D11Multithread = context.cast()?;
    // SAFETY: Protection is enabled before any consumer can use the immediate context.
    let _ = unsafe { multithread.SetMultithreadProtected(true) };
    Ok((device, context))
}

pub(super) fn description(texture: &ID3D11Texture2D) -> D3D11_TEXTURE2D_DESC {
    let mut desc = D3D11_TEXTURE2D_DESC::default();
    // SAFETY: The descriptor is the writable output for this live texture.
    unsafe { texture.GetDesc(&mut desc) };
    desc
}

pub(super) fn copy_for_consumer(
    device: &ID3D11Device,
    context: &ID3D11DeviceContext,
    source: &ID3D11Texture2D,
    desc: D3D11_TEXTURE2D_DESC,
) -> WinResult<ID3D11Texture2D> {
    let owned = create_texture(
        device,
        D3D11_TEXTURE2D_DESC {
            Usage: D3D11_USAGE_DEFAULT,
            BindFlags: 0,
            CPUAccessFlags: 0,
            MiscFlags: 0,
            ..desc
        },
        None,
    )?;
    // SAFETY: The acquired surface is still valid. The immediate context orders
    // this copy before encoder commands reading the independently owned texture.
    unsafe {
        context.CopyResource(&owned, source);
        device.GetDeviceRemovedReason()?;
    }
    Ok(owned)
}

fn create_texture(
    device: &ID3D11Device,
    desc: D3D11_TEXTURE2D_DESC,
    initial: Option<&D3D11_SUBRESOURCE_DATA>,
) -> WinResult<ID3D11Texture2D> {
    let mut texture = None;
    // SAFETY: Any supplied initial data covers the descriptor's sole subresource.
    unsafe { device.CreateTexture2D(&desc, initial.map(std::ptr::from_ref), Some(&mut texture))? };
    texture.ok_or_else(|| Error::from_hresult(E_FAIL))
}

/// Uploads synthetic BGRA frames into independent textures on one D3D11 device.
pub struct BgraTextureUploader {
    device: ID3D11Device,
    context: ID3D11DeviceContext,
}

impl BgraTextureUploader {
    /// Creates a video-capable device on the default hardware adapter.
    pub fn new() -> Result<Self> {
        let (device, context) = video_device(None).map_err(platform)?;
        Ok(Self { device, context })
    }

    /// Uploads a CPU BGRA frame and waits for the upload before returning its texture.
    pub fn upload(&self, frame: &CpuFrame) -> Result<NativeFrame> {
        frame.validate()?;
        if frame.format != PixelFormat::Bgra {
            return Err(CaptureError::InvalidInput(
                "D3D11 upload requires BGRA".into(),
            ));
        }
        let pitch = u32::try_from(frame.stride)
            .map_err(|_| CaptureError::InvalidInput("D3D11 upload stride is too large".into()))?;
        let desc = D3D11_TEXTURE2D_DESC {
            Width: frame.width,
            Height: frame.height,
            MipLevels: 1,
            ArraySize: 1,
            Format: DXGI_FORMAT_B8G8R8A8_UNORM,
            SampleDesc: DXGI_SAMPLE_DESC {
                Count: 1,
                Quality: 0,
            },
            Usage: D3D11_USAGE_DEFAULT,
            ..Default::default()
        };
        let data = D3D11_SUBRESOURCE_DATA {
            pSysMem: frame.data.as_ptr().cast(),
            SysMemPitch: pitch,
            SysMemSlicePitch: 0,
        };
        let texture = create_texture(&self.device, desc, Some(&data)).map_err(platform)?;
        let mut query = None;
        let query_desc = D3D11_QUERY_DESC {
            Query: D3D11_QUERY_EVENT,
            MiscFlags: 0,
        };
        // SAFETY: This event follows the upload on the protected immediate context.
        let query = unsafe {
            self.device
                .CreateQuery(&query_desc, Some(&mut query))
                .map_err(platform)?;
            let query = query.ok_or_else(|| platform(Error::from_hresult(E_FAIL)))?;
            self.context.End(&query);
            self.context.Flush();
            query
        };
        let deadline = Instant::now() + Duration::from_millis(100);
        loop {
            let mut complete = ::windows::core::BOOL::default();
            // SAFETY: An event query writes one BOOL. When pending, the result remains false.
            unsafe {
                self.context
                    .GetData(
                        &query,
                        Some(std::ptr::from_mut(&mut complete).cast()),
                        size_of::<::windows::core::BOOL>() as u32,
                        D3D11_ASYNC_GETDATA_DONOTFLUSH.0 as u32,
                    )
                    .map_err(platform)?;
            }
            if complete.as_bool() {
                return Ok(NativeFrame::D3d11(texture));
            }
            if Instant::now() >= deadline {
                return Err(CaptureError::Timeout("uploading synthetic D3D11 frame"));
            }
            thread::sleep(Duration::from_micros(100));
        }
    }
}
