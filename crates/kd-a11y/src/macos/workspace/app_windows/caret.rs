use core_graphics::geometry::CGRect;

use super::*;

#[repr(C)]
struct TextRange {
    location: isize,
    length: isize,
}

const AX_RECT: u32 = 3;
const AX_RANGE: u32 = 4;

#[link(name = "ApplicationServices", kind = "framework")]
unsafe extern "C" {
    fn AXUIElementCopyParameterizedAttributeValue(
        element: CFTypeRef,
        attribute: CFStringRef,
        parameter: CFTypeRef,
        value: *mut CFTypeRef,
    ) -> i32;
}

/// The insertion point of the focused element in global Quartz points.
pub struct AppCaret {
    /// Native window number.
    pub window_id: u64,
    /// Selection edge or the text element's bounds when no range geometry exists.
    pub bounds: LogicalRect,
}

fn child(element: &Element, attribute: &str) -> Option<Element> {
    Element::from_value(element.attribute(attribute).ok()??)
}

pub(super) fn focused(app: &Element) -> Option<Element> {
    child(app, "AXFocusedUIElement")
}

/// Queries only the selected application's focused text element.
pub fn app_caret(owner: Process) -> Option<AppCaret> {
    objc2::rc::autoreleasepool(|_| {
        if process(owner.pid).ok()? != owner {
            return None;
        }
        let app = Element::application(owner.pid).ok()?;
        app.set_messaging_timeout(OBSERVER_AX_TIMEOUT).ok()?;
        let field = focused(&app)?;
        if field.pid()? as u32 != owner.pid {
            return None;
        }
        field.set_messaging_timeout(OBSERVER_AX_TIMEOUT).ok()?;
        let selection = field.attribute("AXSelectedTextRange").ok().flatten();
        if selection.is_none()
            && !matches!(
                field.text("AXRole").as_deref(),
                Some("AXTextField" | "AXTextArea" | "AXComboBox" | "AXSearchField")
            )
        {
            return None;
        }
        let window = child(&field, "AXWindow").or_else(|| child(&app, "AXFocusedWindow"))?;
        let window_id = id(&window).or_else(|| id(&child(&app, "AXFocusedWindow")?))?;
        let bounds = selection
            .and_then(|range| range_bounds(&field, range))
            .or_else(|| field.logical_bounds())?;
        Some(AppCaret { window_id, bounds })
    })
}

fn range_bounds(field: &Element, selection: CFType) -> Option<LogicalRect> {
    let mut range = TextRange {
        location: 0,
        length: 0,
    };
    // SAFETY: These AX value types match their initialized destination structs.
    unsafe {
        if selection.type_of() != AXValueGetTypeID()
            || !AXValueGetValue(
                selection.as_CFTypeRef(),
                AX_RANGE,
                ptr::from_mut(&mut range).cast(),
            )
            || range.location < 0
            || range.length < 0
        {
            return None;
        }
        range.location = range.location.checked_add(range.length)?;
        range.length = 0;
        let edge = AXValueCreate(AX_RANGE, ptr::from_ref(&range).cast());
        if edge.is_null() {
            return None;
        }
        let edge = CFType::wrap_under_create_rule(edge);
        let attribute = CFString::new("AXBoundsForRange");
        let mut bounds = ptr::null();
        if AXUIElementCopyParameterizedAttributeValue(
            field.raw(),
            attribute.as_concrete_TypeRef(),
            edge.as_CFTypeRef(),
            &mut bounds,
        ) != 0
            || bounds.is_null()
        {
            return None;
        }
        let bounds = CFType::wrap_under_create_rule(bounds);
        let mut rect = CGRect::new(&CGPoint::new(0.0, 0.0), &CGSize::new(0.0, 0.0));
        if bounds.type_of() != AXValueGetTypeID()
            || !AXValueGetValue(
                bounds.as_CFTypeRef(),
                AX_RECT,
                ptr::from_mut(&mut rect).cast(),
            )
            || rect.size.height <= 0.0
        {
            return None;
        }
        Some(LogicalRect {
            x: rect.origin.x,
            y: rect.origin.y,
            width: rect.size.width,
            height: rect.size.height,
        })
    }
}
