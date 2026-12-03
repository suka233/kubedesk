use std::ptr::null;

use objc2::{
    AnyThread, DefinedClass, MainThreadMarker, MainThreadOnly, define_class, msg_send,
    rc::Retained, sel,
};
use objc2_app_kit::{
    NSAccessibility, NSAppearanceCustomization, NSAppearanceNameAqua, NSAppearanceNameDarkAqua,
    NSButton, NSColor, NSControl, NSEvent, NSFont, NSFontAttributeName,
    NSForegroundColorAttributeName, NSGraphicsContext, NSResponder, NSView,
};
use objc2_core_graphics::{CGContext, CGPath};
use objc2_foundation::{
    NSArray, NSAttributedString, NSDictionary, NSLocale, NSObject, NSPoint, NSRect, NSSize,
    NSString,
};

use super::Action;

pub(super) const WIDTH: f64 = 420.0;
pub(super) const HEIGHT: f64 = 148.0;
const PADDING: f64 = 22.0;

#[derive(Clone, Copy)]
pub(super) struct PanelText {
    pub(super) title: &'static str,
    subtitle: &'static str,
    button: &'static str,
}

impl PanelText {
    fn new(chinese: bool, shortcut: bool) -> Self {
        if chinese {
            Self {
                title: "这台电脑正在被远程画面匹配占用",
                subtitle: if shortcut {
                    "按 ⌃⌥⌘R 或点按钮恢复"
                } else {
                    "点按钮恢复"
                },
                button: "立即恢复",
            }
        } else {
            Self {
                title: "This Mac is in use by a remote window match",
                subtitle: if shortcut {
                    "Press ⌃⌥⌘R or click the button to restore."
                } else {
                    "Click the button to restore."
                },
                button: "Restore Now",
            }
        }
    }

    pub(super) fn system(shortcut: bool) -> Self {
        let chinese = NSLocale::preferredLanguages()
            .firstObject()
            .is_some_and(|language| language.to_string().starts_with("zh"));
        Self::new(chinese, shortcut)
    }
}

struct Palette {
    surface: u32,
    outline: u32,
    primary: u32,
    secondary: u32,
    accent: u32,
    pressed: u32,
    on_accent: u32,
}

impl Palette {
    fn new(dark: bool) -> Self {
        // Keep these roles aligned with the matching light and dark Flutter tokens.
        if dark {
            Self {
                surface: 0x1e222a,
                outline: 0x3a404c,
                primary: 0xeceff4,
                secondary: 0xa3acba,
                accent: 0x8e9cff,
                pressed: 0xa6b1ff,
                on_accent: 0x0e1330,
            }
        } else {
            Self {
                surface: 0xffffff,
                outline: 0xc9ced8,
                primary: 0x14171c,
                secondary: 0x545d6b,
                accent: 0x3b4fe0,
                pressed: 0x2f40c4,
                on_accent: 0xffffff,
            }
        }
    }

    fn for_view(view: &NSView) -> Self {
        // SAFETY: These are AppKit's static appearance names.
        let (light, dark) = unsafe { (NSAppearanceNameAqua, NSAppearanceNameDarkAqua) };
        let names = NSArray::from_slice(&[light, dark]);
        Self::new(
            view.effectiveAppearance()
                .bestMatchFromAppearancesWithNames(&names)
                .is_some_and(|name| &*name == dark),
        )
    }
}

fn rgb(color: u32) -> [f64; 3] {
    [16, 8, 0].map(|shift| f64::from((color >> shift) & 0xff) / 255.0)
}

fn rounded(context: &CGContext, frame: NSRect, radius: f64, color: u32) {
    let [r, g, b] = rgb(color);
    CGContext::set_rgb_fill_color(Some(context), r, g, b, 1.0);
    // SAFETY: The rectangle is already in the drawing context's coordinates.
    let path = unsafe { CGPath::with_rounded_rect(frame, radius, radius, null()) };
    CGContext::add_path(Some(context), Some(&path));
    CGContext::fill_path(Some(context));
}

unsafe extern "C" {
    static NSFontWeightRegular: f64;
    static NSFontWeightSemibold: f64;
}

struct Line {
    string: Retained<NSAttributedString>,
    size: NSSize,
}

impl Line {
    fn new(value: &str, size: f64, weight: f64, color: u32) -> Self {
        let [r, g, b] = rgb(color);
        // SAFETY: These public AppKit selectors use CGFloat (f64 on macOS). The
        // attributed string retains the expected NSFont and NSColor attributes.
        unsafe {
            let font: Retained<NSFont> =
                msg_send![objc2::class!(NSFont), systemFontOfSize: size, weight: weight];
            let color: Retained<NSColor> = msg_send![objc2::class!(NSColor), colorWithSRGBRed: r, green: g, blue: b, alpha: 1.0f64];
            let attributes = NSDictionary::from_slices(
                &[NSFontAttributeName, NSForegroundColorAttributeName],
                &[font.as_ref(), color.as_ref()],
            );
            let string = NSAttributedString::initWithString_attributes(
                NSAttributedString::alloc(),
                &NSString::from_str(value),
                Some(&attributes),
            );
            let size = msg_send![&*string, size];
            Self { string, size }
        }
    }

    fn draw(&self, x: f64, center_y: f64) {
        // SAFETY: The current AppKit drawing context is active and drawAtPoint: takes NSPoint.
        let _: () = unsafe {
            msg_send![&*self.string, drawAtPoint: NSPoint::new(x, center_y - self.size.height / 2.0)]
        };
    }
}

fn draw_card(context: &CGContext, frame: NSRect, copy: PanelText, palette: &Palette) {
    let width = frame.size.width;
    rounded(context, frame, 14.0, palette.outline);
    rounded(
        context,
        rect(1.0, 1.0, width - 2.0, HEIGHT - 2.0),
        13.0,
        palette.surface,
    );
    // SAFETY: AppKit provides these read-only system font weights.
    let (semibold, regular) = unsafe { (NSFontWeightSemibold, NSFontWeightRegular) };
    let title = Line::new(copy.title, 17.0, semibold, palette.primary);
    let title_width = title.size.width;
    let available = width - 2.0 * PADDING;
    let title = if title_width > available {
        Line::new(
            copy.title,
            17.0 * available / title_width,
            semibold,
            palette.primary,
        )
    } else {
        title
    };
    title.draw(PADDING, 114.0);
    Line::new(copy.subtitle, 13.0, regular, palette.secondary).draw(PADDING, 88.0);
}

fn draw_button(
    context: &CGContext,
    frame: NSRect,
    copy: PanelText,
    palette: &Palette,
    pressed: bool,
) {
    let accent = if pressed {
        palette.pressed
    } else {
        palette.accent
    };
    rounded(context, frame, 10.0, accent);
    // SAFETY: AppKit provides this read-only system font weight.
    let title = Line::new(
        copy.button,
        14.0,
        unsafe { NSFontWeightSemibold },
        palette.on_accent,
    );
    title.draw(
        frame.origin.x + (frame.size.width - title.size.width) / 2.0,
        frame.origin.y + frame.size.height / 2.0,
    );
}

pub(super) fn rect(x: f64, y: f64, width: f64, height: f64) -> NSRect {
    NSRect::new(NSPoint::new(x, y), NSSize::new(width, height))
}

pub(super) fn button_frame(width: f64) -> NSRect {
    rect(width - PADDING - 126.0, 17.0, 126.0, 44.0)
}

define_class!(
    #[unsafe(super(NSView, NSResponder, NSObject))]
    #[thread_kind = MainThreadOnly]
    #[ivars = PanelText]
    pub(super) struct Card;

    impl Card {
        #[unsafe(method(drawRect:))]
        fn draw(&self, _: NSRect) {
            if let Some(context) = NSGraphicsContext::currentContext() {
                draw_card(&context.CGContext(), self.bounds(), *self.ivars(), &Palette::for_view(self));
            }
        }

        #[unsafe(method(viewDidChangeEffectiveAppearance))]
        fn update_appearance(&self) {
            // SAFETY: Call the NSView implementation before invalidating this subclass.
            let _: () = unsafe { msg_send![super(self), viewDidChangeEffectiveAppearance] };
            self.setNeedsDisplay(true);
        }
    }
);

impl Card {
    pub(super) fn new(main: MainThreadMarker, frame: NSRect, copy: PanelText) -> Retained<Self> {
        // SAFETY: Initialize NSView on the main thread after setting the Rust ivars.
        unsafe { msg_send![super(Self::alloc(main).set_ivars(copy)), initWithFrame: frame] }
    }
}

pub(super) struct ButtonState(PanelText, Action);

define_class!(
    #[unsafe(super(NSButton, NSControl, NSView, NSResponder, NSObject))]
    #[thread_kind = MainThreadOnly]
    #[ivars = ButtonState]
    pub(super) struct RestoreButton;

    impl RestoreButton {
        #[unsafe(method(restoreDesktop:))]
        fn restore_desktop(&self, _: &NSObject) {
            let action = self.ivars().1.clone();
            action();
        }

        #[unsafe(method(acceptsFirstMouse:))]
        fn accepts_click(&self, _: Option<&NSEvent>) -> bool {
            true
        }

        #[unsafe(method(drawRect:))]
        fn draw(&self, _: NSRect) {
            if let Some(context) = NSGraphicsContext::currentContext() {
                let graphics = context.CGContext();
                CGContext::save_g_state(Some(&graphics));
                if self.isFlipped() {
                    CGContext::translate_ctm(Some(&graphics), 0.0, self.bounds().size.height);
                    CGContext::scale_ctm(Some(&graphics), 1.0, -1.0);
                }
                let upright = NSGraphicsContext::graphicsContextWithCGContext_flipped(&graphics, false);
                NSGraphicsContext::setCurrentContext(Some(&upright));
                draw_button(&graphics, self.bounds(), self.ivars().0, &Palette::for_view(self), self.isHighlighted());
                NSGraphicsContext::setCurrentContext(Some(&context));
                CGContext::restore_g_state(Some(&graphics));
            }
        }

        #[unsafe(method(viewDidChangeEffectiveAppearance))]
        fn update_appearance(&self) {
            // SAFETY: Call the NSButton implementation before invalidating this subclass.
            let _: () = unsafe { msg_send![super(self), viewDidChangeEffectiveAppearance] };
            NSView::setNeedsDisplay(self, true);
        }
    }
);

impl RestoreButton {
    pub(super) fn new(
        main: MainThreadMarker,
        frame: NSRect,
        copy: PanelText,
        action: Action,
    ) -> Retained<Self> {
        // SAFETY: Initialize NSButton on the main thread, then set an action on the button itself.
        let button: Retained<Self> = unsafe {
            msg_send![super(Self::alloc(main).set_ivars(ButtonState(copy, action))), initWithFrame: frame]
        };
        button.setTitle(&NSString::from_str(copy.button));
        button.setAccessibilityHelp(Some(&NSString::from_str(copy.subtitle)));
        button.setBordered(false);
        unsafe {
            button.setTarget(Some(button.as_ref()));
            button.setAction(Some(sel!(restoreDesktop:)));
        }
        button
    }
}

#[cfg(test)]
mod tests;
