use std::{fs::File, io::BufWriter, path::PathBuf, ptr::null_mut};

use objc2_core_graphics::{
    CGBitmapContextCreate, CGBitmapContextCreateImage, CGColorSpace, CGImageAlphaInfo,
    CGImageByteOrderInfo, kCGColorSpaceSRGB,
};

use super::*;

#[test]
fn application_recovery_uses_localized_name_and_restore_button() {
    let chinese = PanelText::new(true, true, Some("浏览器"));
    assert_eq!(chinese.title, "「浏览器」正在被远程使用");
    assert_eq!(chinese.button, "立即恢复");
    assert_eq!(chinese.hint.key, Some("⌃⌥⌘R"));
    let english = PanelText::new(false, false, Some("Browser"));
    assert_eq!(english.title, "Browser is being used remotely");
    assert_eq!(english.button, "Restore Now");
    assert!(english.hint.key.is_none());
}

#[test]
#[ignore = "writes offscreen PNGs to the directory selected by the caller"]
fn export_recovery_panel() {
    let output =
        PathBuf::from(std::env::var_os("KD_MATCH_RECOVERY_PNG_DIR").expect("output directory"));
    std::fs::create_dir_all(&output).unwrap();
    // The card as it is, with the button pressed, on a screen too narrow for it, and where the
    // shortcut could not be registered.
    let variants = [
        ("", WIDTH, false, true),
        ("-pressed", WIDTH, true, true),
        ("-narrow", 340.0, false, true),
        ("-no-shortcut", WIDTH, false, false),
    ];
    objc2::rc::autoreleasepool(|_| {
        for (chinese, language) in [(false, "en"), (true, "zh")] {
            for (dark, appearance) in [(false, "light"), (true, "dark")] {
                for (suffix, card_width, pressed, shortcut) in variants {
                    let copy = PanelText::new(chinese, shortcut, None);
                    let palette = Palette::new(dark);
                    let (width, height) = (2 * card_width as usize, 2 * HEIGHT as usize);
                    // SAFETY: sRGB is a Core Graphics constant. With null storage, Core
                    // Graphics manages the allocated bitmap through the context's lifetime.
                    let graphics = unsafe {
                        let space = CGColorSpace::with_name(Some(kCGColorSpaceSRGB)).unwrap();
                        CGBitmapContextCreate(
                            null_mut(),
                            width,
                            height,
                            8,
                            width * 4,
                            Some(&space),
                            CGImageAlphaInfo::PremultipliedLast.0
                                | CGImageByteOrderInfo::Order32Big.0,
                        )
                    }
                    .unwrap();
                    CGContext::scale_ctm(Some(&graphics), 2.0, 2.0);
                    let context =
                        NSGraphicsContext::graphicsContextWithCGContext_flipped(&graphics, false);
                    NSGraphicsContext::setCurrentContext(Some(&context));
                    draw_card(
                        &graphics,
                        rect(0.0, 0.0, card_width, HEIGHT),
                        &copy,
                        &palette,
                    );
                    draw_button(
                        &graphics,
                        button_frame(card_width),
                        &copy,
                        &palette,
                        pressed,
                    );
                    NSGraphicsContext::setCurrentContext(None);
                    let image = CGBitmapContextCreateImage(Some(&graphics)).unwrap();
                    let rgba = crate::macos::rgba_image(&image, width, height).unwrap();
                    let file =
                        File::create(output.join(format!("{language}-{appearance}{suffix}.png")))
                            .unwrap();
                    let mut encoder =
                        png::Encoder::new(BufWriter::new(file), width as u32, height as u32);
                    encoder.set_color(png::ColorType::Rgba);
                    encoder
                        .write_header()
                        .unwrap()
                        .write_image_data(&rgba)
                        .unwrap();
                }
            }
        }
    });
}
