use std::ptr::null;

use objc2::{
    AnyThread, DefinedClass, MainThreadMarker, MainThreadOnly, define_class, msg_send,
    rc::Retained, sel,
};
use objc2_app_kit::{
    NSAccessibility, NSAppearanceCustomization, NSAppearanceNameAqua, NSAppearanceNameDarkAqua,
    NSButton, NSColor, NSControl, NSEvent, NSFont, NSFontAttributeName,
    NSForegroundColorAttributeName, NSGraphicsContext, NSKernAttributeName, NSResponder, NSView,
};
use objc2_core_graphics::{CGContext, CGLineCap, CGLineJoin, CGPath};
use objc2_foundation::{
    NSArray, NSAttributedString, NSDictionary, NSLocale, NSNumber, NSObject, NSPoint, NSRect,
    NSSize, NSString,
};

use super::Action;

pub(super) const WIDTH: f64 = 420.0;
pub(super) const HEIGHT: f64 = 148.0;
/// The same inset on all four sides of the card.
const PADDING: f64 = 20.0;
const CARD_RADIUS: f64 = 20.0;
const CONTROL_RADIUS: f64 = 10.0;
const TILE: f64 = 40.0;
const TILE_GAP: f64 = 12.0;
const BUTTON_HEIGHT: f64 = 44.0;
const KEY_HEIGHT: f64 = 20.0;
const KEY_INSET: f64 = 7.0;
const KEY_GAP: f64 = 6.0;

/// The line under the title. The shortcut, when there is one, is drawn as a key cap.
#[derive(Clone, Copy)]
struct Hint {
    before: &'static str,
    key: Option<&'static str>,
    after: &'static str,
}

impl Hint {
    /// The whole sentence, for assistive technology.
    fn sentence(self) -> String {
        [self.before, self.key.unwrap_or(""), self.after]
            .into_iter()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join(" ")
    }
}

#[derive(Clone)]
pub(super) struct PanelText {
    pub(super) title: String,
    hint: Hint,
    button: &'static str,
}

impl PanelText {
    fn new(chinese: bool, shortcut: bool, app_name: Option<&str>) -> Self {
        let key = shortcut.then_some("⌃⌥⌘R");
        if chinese {
            Self {
                title: app_name.map_or_else(
                    || "这台电脑正在被远程画面匹配占用".into(),
                    |name| format!("「{name}」正在被远程使用"),
                ),
                hint: if shortcut {
                    Hint {
                        before: "按",
                        key,
                        after: "或点按钮恢复",
                    }
                } else {
                    Hint {
                        before: "",
                        key,
                        after: "点按钮恢复",
                    }
                },
                button: "立即恢复",
            }
        } else {
            Self {
                title: app_name.map_or_else(
                    || "A remote window match is using this Mac".into(),
                    |name| format!("{name} is being used remotely"),
                ),
                hint: if shortcut {
                    Hint {
                        before: "Press",
                        key,
                        after: "or click the button to restore.",
                    }
                } else {
                    Hint {
                        before: "",
                        key,
                        after: "Click the button to restore.",
                    }
                },
                button: "Restore Now",
            }
        }
    }

    pub(super) fn system(shortcut: bool, app_name: Option<&str>) -> Self {
        let chinese = NSLocale::preferredLanguages()
            .firstObject()
            .is_some_and(|language| language.to_string().starts_with("zh"));
        Self::new(chinese, shortcut, app_name)
    }
}

/// Colours by role, the same values as the light and dark design tokens of the app.
struct Palette {
    surface: u32,
    /// The strong outline: the edge of the card.
    border: u32,
    /// The soft outline: the edge of a key cap.
    outline: u32,
    sunken: u32,
    primary: u32,
    secondary: u32,
    accent: u32,
    accent_soft: u32,
    pressed: u32,
    on_accent: u32,
}

impl Palette {
    fn new(dark: bool) -> Self {
        // Keep these roles aligned with the matching light and dark Flutter tokens.
        if dark {
            Self {
                surface: 0x1e222a,
                border: 0x3a404c,
                outline: 0x282d37,
                sunken: 0x12151a,
                primary: 0xeceff4,
                secondary: 0xa3acba,
                accent: 0x8e9cff,
                accent_soft: 0x232a55,
                pressed: 0xa6b1ff,
                on_accent: 0x0e1330,
            }
        } else {
            Self {
                surface: 0xffffff,
                border: 0xc9ced8,
                outline: 0xe1e4ea,
                sunken: 0xedeff3,
                primary: 0x14171c,
                secondary: 0x545d6b,
                accent: 0x3b4fe0,
                accent_soft: 0xe8ebfd,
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

/// A rounded rectangle with an edge of one point inside [frame].
fn bordered(context: &CGContext, frame: NSRect, radius: f64, border: u32, fill: u32) {
    rounded(context, frame, radius, border);
    let inner = rect(
        frame.origin.x + 1.0,
        frame.origin.y + 1.0,
        frame.size.width - 2.0,
        frame.size.height - 2.0,
    );
    rounded(context, inner, radius - 1.0, fill);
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
        Self::spaced(value, size, weight, color, 0.0)
    }

    /// With [tracking] points added after each character.
    fn spaced(value: &str, size: f64, weight: f64, color: u32, tracking: f64) -> Self {
        let [r, g, b] = rgb(color);
        // SAFETY: These public AppKit selectors use CGFloat (f64 on macOS). The
        // attributed string retains the expected NSFont, NSColor and NSNumber attributes.
        unsafe {
            let font: Retained<NSFont> =
                msg_send![objc2::class!(NSFont), systemFontOfSize: size, weight: weight];
            let color: Retained<NSColor> = msg_send![objc2::class!(NSColor), colorWithSRGBRed: r, green: g, blue: b, alpha: 1.0f64];
            let tracking = NSNumber::new_f64(tracking);
            let attributes = NSDictionary::from_slices(
                &[
                    NSFontAttributeName,
                    NSForegroundColorAttributeName,
                    NSKernAttributeName,
                ],
                &[font.as_ref(), color.as_ref(), tracking.as_ref()],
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

/// Shrinks [size] until [measure] says the text fits [available]. Letter spacing changes with
/// the size of the text, so one proportional step can still leave it a little wide.
fn fit(size: f64, available: f64, measure: impl Fn(f64) -> f64) -> f64 {
    let mut size = size;
    for _ in 0..4 {
        let width = measure(size);
        if width <= available {
            break;
        }
        size *= 0.995 * available / width;
    }
    size
}

/// The title, shrunk when a language or a narrow screen leaves it too little room.
fn title_line(value: &str, palette: &Palette, available: f64) -> Line {
    // SAFETY: AppKit provides this read-only system font weight.
    let semibold = unsafe { NSFontWeightSemibold };
    let line = |size| Line::new(value, size, semibold, palette.primary);
    line(fit(17.0, available, |size| line(size).size.width))
}

/// The icon of window matching in the app's menu: a frame with two corners inside.
fn draw_icon(context: &CGContext, tile: NSRect, palette: &Palette) {
    rounded(context, tile, CONTROL_RADIUS, palette.accent_soft);
    // The glyph is laid out on a 24 point grid with y pointing down.
    let k = 22.0 / 24.0;
    let origin = NSPoint::new(
        tile.origin.x + (tile.size.width - 22.0) / 2.0,
        tile.origin.y + (tile.size.height - 22.0) / 2.0,
    );
    let at = |x: f64, y: f64| (origin.x + x * k, origin.y + (24.0 - y) * k);
    let [r, g, b] = rgb(palette.accent);
    CGContext::save_g_state(Some(context));
    CGContext::set_rgb_stroke_color(Some(context), r, g, b, 1.0);
    CGContext::set_line_width(Some(context), 2.0 * k);
    CGContext::set_line_cap(Some(context), CGLineCap::Round);
    CGContext::set_line_join(Some(context), CGLineJoin::Round);
    let (left, top) = at(2.0, 4.0);
    let (right, bottom) = at(22.0, 20.0);
    // SAFETY: The rectangle is already in the drawing context's coordinates.
    let frame = unsafe {
        CGPath::with_rounded_rect(
            rect(left, bottom, right - left, top - bottom),
            2.0 * k,
            2.0 * k,
            null(),
        )
    };
    CGContext::add_path(Some(context), Some(&frame));
    CGContext::stroke_path(Some(context));
    for [from, corner, to] in [
        [at(6.0, 12.0), at(6.0, 8.0), at(10.0, 8.0)],
        [at(18.0, 12.0), at(18.0, 16.0), at(14.0, 16.0)],
    ] {
        CGContext::begin_path(Some(context));
        CGContext::move_to_point(Some(context), from.0, from.1);
        CGContext::add_line_to_point(Some(context), corner.0, corner.1);
        CGContext::add_line_to_point(Some(context), to.0, to.1);
        CGContext::stroke_path(Some(context));
    }
    CGContext::restore_g_state(Some(context));
}

/// The line under the title: words around the shortcut drawn as a key cap, shrunk as a whole
/// when it does not fit.
fn draw_hint(
    context: &CGContext,
    hint: Hint,
    x: f64,
    center_y: f64,
    available: f64,
    palette: &Palette,
) {
    // SAFETY: AppKit provides these read-only system font weights.
    let (semibold, regular) = unsafe { (NSFontWeightSemibold, NSFontWeightRegular) };
    let parts = |scale: f64| {
        let word = |value: &str| Line::new(value, 13.0 * scale, regular, palette.secondary);
        let before = (!hint.before.is_empty()).then(|| word(hint.before));
        let key = hint
            .key
            .map(|key| Line::spaced(key, 12.0 * scale, semibold, palette.primary, scale));
        let after = word(hint.after);
        let key_width = key
            .as_ref()
            .map_or(0.0, |key| key.size.width + 2.0 * KEY_INSET * scale);
        let gaps =
            KEY_GAP * scale * f64::from(u8::from(before.is_some()) + u8::from(key.is_some()));
        let total = before.as_ref().map_or(0.0, |line| line.size.width)
            + key_width
            + after.size.width
            + gaps;
        (before, key, after, total)
    };
    let scale = fit(1.0, available, |scale| parts(scale).3);
    let laid = parts(scale);
    let (before, key, after, _) = laid;
    let mut x = x;
    if let Some(before) = before {
        before.draw(x, center_y);
        x += before.size.width + KEY_GAP * scale;
    }
    if let Some(key) = key {
        let frame = rect(
            x,
            center_y - KEY_HEIGHT * scale / 2.0,
            key.size.width + 2.0 * KEY_INSET * scale,
            KEY_HEIGHT * scale,
        );
        bordered(context, frame, 5.0 * scale, palette.outline, palette.sunken);
        key.draw(x + KEY_INSET * scale, center_y);
        x += frame.size.width + KEY_GAP * scale;
    }
    after.draw(x, center_y);
}

fn draw_card(context: &CGContext, frame: NSRect, copy: &PanelText, palette: &Palette) {
    bordered(
        context,
        rect(0.0, 0.0, frame.size.width, HEIGHT),
        CARD_RADIUS,
        palette.border,
        palette.surface,
    );
    let top = HEIGHT - PADDING;
    let text_x = PADDING + TILE + TILE_GAP;
    let available = frame.size.width - PADDING - text_x;
    let title = title_line(&copy.title, palette, available);
    let title_center = top - title.size.height / 2.0;
    let hint_center = top - title.size.height - 4.0 - KEY_HEIGHT / 2.0;
    title.draw(text_x, title_center);
    draw_hint(context, copy.hint, text_x, hint_center, available, palette);
    // The icon stands beside the two lines, centred on them.
    let block_center = (top + hint_center - KEY_HEIGHT / 2.0) / 2.0;
    draw_icon(
        context,
        rect(PADDING, block_center - TILE / 2.0, TILE, TILE),
        palette,
    );
}

fn draw_button(
    context: &CGContext,
    frame: NSRect,
    copy: &PanelText,
    palette: &Palette,
    pressed: bool,
) {
    let accent = if pressed {
        palette.pressed
    } else {
        palette.accent
    };
    rounded(context, frame, CONTROL_RADIUS, accent);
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

/// The button takes the width of the card: the one thing to do here is easy to hit.
pub(super) fn button_frame(width: f64) -> NSRect {
    rect(PADDING, PADDING, width - 2.0 * PADDING, BUTTON_HEIGHT)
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
                draw_card(&context.CGContext(), self.bounds(), self.ivars(), &Palette::for_view(self));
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
                draw_button(&graphics, self.bounds(), &self.ivars().0, &Palette::for_view(self), self.isHighlighted());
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
        button.setTitle(&NSString::from_str(button.ivars().0.button));
        button.setAccessibilityHelp(Some(&NSString::from_str(&button.ivars().0.hint.sentence())));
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
