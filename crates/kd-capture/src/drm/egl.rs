//! Imports modifier-bearing scanout buffers and renders them into an RGBA8 target.

use std::{
    ffi::c_void,
    fs::File,
    os::fd::AsRawFd,
    ptr::{self, NonNull},
};

use glow::HasContext as _;
use khronos_egl as egl;
use libloading::Library;

use crate::Result;

use super::{
    kms::{Buffer, Card},
    pixels::{Area, has_alpha},
    platform,
};

const PLATFORM_GBM: egl::Enum = 0x31d7;
const LINUX_DMA_BUF: egl::Enum = 0x3270;
const LINUX_DRM_FOURCC: egl::Attrib = 0x3271;
// FD, OFFSET, PITCH, MODIFIER_LO, MODIFIER_HI (EGL_EXT_image_dma_buf_import[_modifiers]).
const PLANE_ATTRIBUTES: [[egl::Attrib; 5]; 4] = [
    [0x3272, 0x3273, 0x3274, 0x3443, 0x3444],
    [0x3275, 0x3276, 0x3277, 0x3445, 0x3446],
    [0x3278, 0x3279, 0x327a, 0x3447, 0x3448],
    [0x3440, 0x3441, 0x3442, 0x3449, 0x344a],
];

type BindImage = unsafe extern "system" fn(u32, *mut c_void);

struct Gbm {
    device: NonNull<c_void>,
    destroy: unsafe extern "C" fn(*mut c_void),
    _library: Library,
    _file: File,
}

impl Gbm {
    fn new(card: &Card) -> Result<Self> {
        let file = card
            .render_file()
            .map_err(|error| platform(format_args!("open GBM device: {error}")))?;
        // SAFETY: the root helper loads the system GBM ABI from a clean environment.
        let library = unsafe { Library::new("libgbm.so.1") }.map_err(|error| {
            platform(format_args!("DRM EGL readback needs libgbm.so.1: {error}"))
        })?;
        // SAFETY: the symbols have the published libgbm signatures. The library
        // and descriptor remain owned by Gbm until the device is destroyed.
        unsafe {
            let create = library
                .get::<unsafe extern "C" fn(i32) -> *mut c_void>(b"gbm_create_device\0")
                .map_err(|error| platform(format_args!("load gbm_create_device: {error}")))?;
            let destroy = *library
                .get::<unsafe extern "C" fn(*mut c_void)>(b"gbm_device_destroy\0")
                .map_err(|error| platform(format_args!("load gbm_device_destroy: {error}")))?;
            let device = NonNull::new(create(file.as_raw_fd()))
                .ok_or_else(|| platform("gbm_create_device failed for the scanout card"))?;
            Ok(Self {
                device,
                destroy,
                _library: library,
                _file: file,
            })
        }
    }
}

impl Drop for Gbm {
    fn drop(&mut self) {
        // SAFETY: this is the owned gbm_device and GBM is still loaded.
        unsafe { (self.destroy)(self.device.as_ptr()) };
    }
}

struct Session {
    api: egl::DynamicInstance<egl::EGL1_5>,
    display: egl::Display,
    context: Option<egl::Context>,
    _gbm: Gbm,
}

impl Session {
    fn new(card: &Card) -> Result<Self> {
        let gbm = Gbm::new(card)?;
        // SAFETY: load the system EGL 1.5 ABI and pass a live gbm_device to
        // the GBM platform. Session keeps both dependencies alive.
        let api = unsafe {
            egl::DynamicInstance::<egl::EGL1_5>::load_required_from_filename("libEGL.so.1")
        }
        .map_err(|error| platform(format_args!("DRM EGL readback needs EGL 1.5: {error}")))?;
        let display = unsafe {
            api.get_platform_display(PLATFORM_GBM, gbm.device.as_ptr(), &[egl::ATTRIB_NONE])
        }
        .map_err(|error| platform(format_args!("get EGL GBM display: {error}")))?;
        api.initialize(display)
            .map_err(|error| platform(format_args!("initialize EGL GBM display: {error}")))?;
        let mut session = Self {
            api,
            display,
            context: None,
            _gbm: gbm,
        };
        let extensions = session
            .api
            .query_string(Some(display), egl::EXTENSIONS)
            .map_err(|error| platform(format_args!("query EGL extensions: {error}")))?;
        for name in [
            b"EGL_EXT_image_dma_buf_import".as_slice(),
            b"EGL_EXT_image_dma_buf_import_modifiers",
        ] {
            if !extensions
                .to_bytes()
                .split(|&byte| byte == b' ')
                .any(|word| word == name)
            {
                return Err(platform(format_args!(
                    "EGL GBM driver lacks {}",
                    String::from_utf8_lossy(name)
                )));
            }
        }
        session
            .api
            .bind_api(egl::OPENGL_ES_API)
            .map_err(|error| platform(format_args!("bind OpenGL ES: {error}")))?;
        let config = session
            .api
            .choose_first_config(
                display,
                &[
                    egl::SURFACE_TYPE,
                    0,
                    egl::RENDERABLE_TYPE,
                    egl::OPENGL_ES3_BIT,
                    egl::NONE,
                ],
            )
            .map_err(|error| platform(format_args!("choose EGL configuration: {error}")))?
            .ok_or_else(|| platform("EGL GBM driver has no OpenGL ES 3 configuration"))?;
        session.context = Some(
            session
                .api
                .create_context(
                    display,
                    config,
                    None,
                    &[egl::CONTEXT_CLIENT_VERSION, 3, egl::NONE],
                )
                .map_err(|error| platform(format_args!("create OpenGL ES context: {error}")))?,
        );
        session.make_current()?;
        Ok(session)
    }

    fn make_current(&self) -> Result<()> {
        self.api
            .make_current(self.display, None, None, self.context)
            .map_err(|error| platform(format_args!("make EGL GBM context current: {error}")))
    }

    fn image(&self, buffer: &Buffer, modifier: u64) -> Result<egl::Image> {
        let attributes = image_attributes(buffer, modifier);
        // SAFETY: EGL_LINUX_DMA_BUF_EXT requires EGL_NO_CONTEXT and a null
        // client buffer. The attributes reference live, owned dma-buf FDs.
        unsafe {
            self.api.create_image(
                self.display,
                egl::Context::from_ptr(egl::NO_CONTEXT),
                LINUX_DMA_BUF,
                egl::ClientBuffer::from_ptr(ptr::null_mut()),
                &attributes,
            )
        }
        .map_err(|error| {
            platform(format_args!(
                "EGL dma-buf import failed for {:?} with modifier {modifier:#018x}: {error}",
                buffer.format,
            ))
        })
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        if let Some(context) = self.context {
            let _ = self.api.make_current(self.display, None, None, None);
            let _ = self.api.destroy_context(self.display, context);
        }
        let _ = self.api.terminate(self.display);
        let _ = self.api.release_thread();
    }
}

fn image_attributes(buffer: &Buffer, modifier: u64) -> Vec<egl::Attrib> {
    let mut attributes = vec![
        egl::WIDTH as egl::Attrib,
        buffer.size.0 as egl::Attrib,
        egl::HEIGHT as egl::Attrib,
        buffer.size.1 as egl::Attrib,
        LINUX_DRM_FOURCC,
        buffer.format as egl::Attrib,
    ];
    for (plane, names) in buffer.planes.iter().zip(PLANE_ATTRIBUTES) {
        let values = [
            plane.fd.as_raw_fd() as egl::Attrib,
            plane.offset as egl::Attrib,
            plane.pitch as egl::Attrib,
            modifier as u32 as egl::Attrib,
            (modifier >> 32) as egl::Attrib,
        ];
        for (name, value) in names.into_iter().zip(values) {
            attributes.extend([name, value]);
        }
    }
    attributes.push(egl::ATTRIB_NONE);
    attributes
}

const VERTEX: &str = "#version 300 es
const vec2 points[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
void main() { gl_Position = vec4(points[gl_VertexID], 0.0, 1.0); }
";
const FRAGMENT: &str = "#version 300 es
precision highp float;
uniform highp sampler2D source;
uniform highp ivec2 offset;
out vec4 rgba;
void main() { rgba = texelFetch(source, ivec2(gl_FragCoord.xy) + offset, 0); }
";

pub(super) struct Readback {
    gl: glow::Context,
    session: Session,
    bind_image: BindImage,
    program: glow::Program,
    offset: glow::UniformLocation,
    source: glow::Texture,
    target: glow::Texture,
    framebuffer: glow::Framebuffer,
    target_size: (u32, u32),
}

impl Readback {
    pub fn new(card: &Card) -> Result<Self> {
        let session = Session::new(card)?;
        let bind = session
            .api
            .get_proc_address("glEGLImageTargetTexture2DOES")
            .ok_or_else(|| platform("OpenGL ES driver cannot bind EGL images to textures"))?;
        // SAFETY: the EGL context is current and kept alive by Readback. The
        // extension function has the Khronos glEGLImageTargetTexture2DOES signature.
        unsafe {
            let bind_image = std::mem::transmute::<extern "system" fn(), BindImage>(bind);
            let gl = glow::Context::from_loader_function(|name| {
                session
                    .api
                    .get_proc_address(name)
                    .map_or(ptr::null(), |symbol| symbol as *const c_void)
            });
            if !gl.supported_extensions().contains("GL_OES_EGL_image") {
                return Err(platform("OpenGL ES driver lacks GL_OES_EGL_image"));
            }
            let program = gl.create_program().map_err(platform)?;
            for (kind, source) in [
                (glow::VERTEX_SHADER, VERTEX),
                (glow::FRAGMENT_SHADER, FRAGMENT),
            ] {
                let shader = gl.create_shader(kind).map_err(platform)?;
                gl.shader_source(shader, source);
                gl.compile_shader(shader);
                if !gl.get_shader_compile_status(shader) {
                    return Err(platform(format_args!(
                        "compile EGL readback shader: {}",
                        gl.get_shader_info_log(shader)
                    )));
                }
                gl.attach_shader(program, shader);
                gl.delete_shader(shader); // Kept alive by the program through linking.
            }
            gl.link_program(program);
            if !gl.get_program_link_status(program) {
                return Err(platform(format_args!(
                    "link EGL readback program: {}",
                    gl.get_program_info_log(program)
                )));
            }
            gl.use_program(Some(program));
            let offset = gl
                .get_uniform_location(program, "offset")
                .ok_or_else(|| platform("EGL readback shader has no source offset"))?;
            let source = gl.create_texture().map_err(platform)?;
            let target = gl.create_texture().map_err(platform)?;
            let framebuffer = gl.create_framebuffer().map_err(platform)?;
            gl.active_texture(glow::TEXTURE0);
            for texture in [source, target] {
                gl.bind_texture(glow::TEXTURE_2D, Some(texture));
                gl.tex_parameter_i32(
                    glow::TEXTURE_2D,
                    glow::TEXTURE_MIN_FILTER,
                    glow::NEAREST as i32,
                );
                gl.tex_parameter_i32(
                    glow::TEXTURE_2D,
                    glow::TEXTURE_MAG_FILTER,
                    glow::NEAREST as i32,
                );
            }
            Ok(Self {
                gl,
                session,
                bind_image,
                program,
                offset,
                source,
                target,
                framebuffer,
                target_size: (0, 0),
            })
        }
    }

    pub fn read(&mut self, buffer: &Buffer, area: Area, modifier: u64) -> Result<Vec<u8>> {
        area.validate(buffer.size)?;
        let mut bytes = vec![0; area.byte_len()?];
        self.session.make_current()?;
        let image = self.session.image(buffer, modifier)?;
        let gl = &self.gl;
        let width = area.width as i32;
        let height = area.height as i32;
        // SAFETY: the owning context is current. Texture and framebuffer names
        // come from it, and bytes can hold width * height * 4 packed bytes.
        unsafe {
            gl.bind_texture(glow::TEXTURE_2D, Some(self.source));
            (self.bind_image)(glow::TEXTURE_2D, image.as_ptr());
            let error = gl.get_error();
            // The texture retains its EGLImage sibling after this handle is destroyed.
            self.session
                .api
                .destroy_image(self.session.display, image)
                .map_err(|error| platform(format_args!("destroy imported EGL image: {error}")))?;
            if error != glow::NO_ERROR {
                return Err(platform(format_args!(
                    "EGL modifier {modifier:#018x} cannot be sampled as a 2D texture (GL {error:#x})"
                )));
            }

            gl.bind_framebuffer(glow::FRAMEBUFFER, Some(self.framebuffer));
            if self.target_size != (area.width, area.height) {
                gl.bind_texture(glow::TEXTURE_2D, Some(self.target));
                gl.tex_image_2d(
                    glow::TEXTURE_2D,
                    0,
                    glow::RGBA8 as i32,
                    width,
                    height,
                    0,
                    glow::RGBA,
                    glow::UNSIGNED_BYTE,
                    glow::PixelUnpackData::Slice(None),
                );
                gl.framebuffer_texture_2d(
                    glow::FRAMEBUFFER,
                    glow::COLOR_ATTACHMENT0,
                    glow::TEXTURE_2D,
                    Some(self.target),
                    0,
                );
                if gl.check_framebuffer_status(glow::FRAMEBUFFER) != glow::FRAMEBUFFER_COMPLETE {
                    return Err(platform("EGL linear readback framebuffer is incomplete"));
                }
                self.target_size = (area.width, area.height);
                gl.bind_texture(glow::TEXTURE_2D, Some(self.source));
            }
            gl.use_program(Some(self.program));
            gl.uniform_2_i32(Some(&self.offset), area.x as i32, area.y as i32);
            gl.viewport(0, 0, width, height);
            // Map texture row zero to readback row zero. No additional GL
            // coordinate inversion is needed when indexing by gl_FragCoord.
            gl.draw_arrays(glow::TRIANGLES, 0, 3);
            gl.read_pixels(
                0,
                0,
                width,
                height,
                glow::RGBA,
                glow::UNSIGNED_BYTE,
                glow::PixelPackData::Slice(Some(&mut bytes)),
            );
            let error = gl.get_error();
            if error != glow::NO_ERROR {
                return Err(platform(format_args!(
                    "EGL render/readback failed (GL {error:#x})"
                )));
            }
        }
        for pixel in bytes.chunks_exact_mut(4) {
            pixel.swap(0, 2);
            if !has_alpha(buffer.format) {
                pixel[3] = 255;
            }
        }
        Ok(bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ::drm::buffer::DrmFourcc;

    #[test]
    fn attributes_include_auxiliary_planes_and_both_modifier_halves() {
        let buffer = Buffer {
            size: (32, 64),
            format: DrmFourcc::Xrgb8888,
            layout: super::super::pixels::Layout::Tiled(1),
            planes: (0..2)
                .map(|index| super::super::kms::BufferPlane {
                    fd: File::open("/dev/null").unwrap().into(),
                    pitch: 128,
                    offset: index * 4096,
                })
                .collect(),
        };
        let attributes = image_attributes(&buffer, 0x0102_0304_0506_0708);
        assert_eq!(
            &attributes[6..16],
            &[
                0x3272,
                buffer.planes[0].fd.as_raw_fd() as egl::Attrib,
                0x3273,
                0,
                0x3274,
                128,
                0x3443,
                0x0506_0708,
                0x3444,
                0x0102_0304
            ]
        );
        assert_eq!(
            &attributes[16..],
            &[
                0x3275,
                buffer.planes[1].fd.as_raw_fd() as egl::Attrib,
                0x3276,
                4096,
                0x3277,
                128,
                0x3445,
                0x0506_0708,
                0x3446,
                0x0102_0304,
                egl::ATTRIB_NONE
            ]
        );
    }
}
