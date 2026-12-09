use std::{collections::BTreeMap, sync::Arc};

use kd_capture::{AnnotationWindow, reserve_display_overlay};
use objc2::{MainThreadMarker, MainThreadOnly, rc::Retained};
use objc2_app_kit::{
    NSAutoresizingMaskOptions, NSBackingStoreType, NSColor, NSFont, NSScreen, NSTextAlignment,
    NSTextField, NSView, NSWindow, NSWindowCollectionBehavior, NSWindowSharingType,
    NSWindowStyleMask,
};
use objc2_core_graphics::kCGScreenSaverWindowLevel;
use objc2_foundation::{NSLocale, NSNumber, NSPoint, NSRect, NSSize, NSString};

use crate::{Error, Result};

pub(super) fn screens(main: MainThreadMarker) -> BTreeMap<u32, NSRect> {
    let key = NSString::from_str("NSScreenNumber");
    NSScreen::screens(main)
        .iter()
        .filter_map(|screen| {
            let id = screen
                .deviceDescription()
                .objectForKey(&key)?
                .downcast::<NSNumber>()
                .ok()?;
            Some((id.unsignedIntValue(), screen.frame()))
        })
        .collect()
}

pub(super) struct Cover {
    window: Retained<NSWindow>,
    view: Retained<NSView>,
    pub(super) exclusion: Arc<AnnotationWindow>,
}

impl Cover {
    pub(super) fn new(main: MainThreadMarker, display: u32, frame: NSRect) -> Result<Self> {
        // SAFETY: AppKit construction is confined to the main thread. ARC owns the window.
        let window = unsafe {
            let window = NSWindow::initWithContentRect_styleMask_backing_defer(
                NSWindow::alloc(main),
                frame,
                NSWindowStyleMask::Borderless,
                NSBackingStoreType::Buffered,
                false,
            );
            window.setReleasedWhenClosed(false);
            window
        };
        window.setFrame_display(frame, false);
        window.setCanHide(false);
        window.setHasShadow(false);
        window.setIgnoresMouseEvents(true);
        window.setLevel(kCGScreenSaverWindowLevel as isize);
        window.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::FullScreenAuxiliary
                | NSWindowCollectionBehavior::IgnoresCycle,
        );
        window.setOpaque(false);
        window.setBackgroundColor(Some(&NSColor::clearColor()));
        // Publish a transparent surface to the SCK inventory before hiding its contents.
        window.setSharingType(NSWindowSharingType::ReadOnly);
        let id = u32::try_from(window.windowNumber())
            .ok()
            .filter(|id| *id != 0)
            .ok_or_else(|| Error::Platform("privacy cover has no window number".into()))?;
        let exclusion = Arc::new(reserve_display_overlay(id, display));
        window.orderFrontRegardless();

        let view =
            NSView::initWithFrame(NSView::alloc(main), NSRect::new(NSPoint::ZERO, frame.size));
        let language = NSLocale::preferredLanguages().firstObject();
        let text = if language.is_some_and(|language| language.hasPrefix(&NSString::from_str("zh")))
        {
            "正在远程使用"
        } else {
            "In use remotely"
        };
        let label = NSTextField::labelWithString(&NSString::from_str(text), main);
        label.setFont(Some(&NSFont::systemFontOfSize(11.0)));
        label.setTextColor(Some(&NSColor::grayColor()));
        label.setAlignment(NSTextAlignment::Center);
        label.setFrame(NSRect::new(
            NSPoint::new(0.0, (frame.size.height - 18.0) / 2.0),
            NSSize::new(frame.size.width, 18.0),
        ));
        label.setAutoresizingMask(
            NSAutoresizingMaskOptions::ViewWidthSizable
                | NSAutoresizingMaskOptions::ViewMinYMargin
                | NSAutoresizingMaskOptions::ViewMaxYMargin,
        );
        view.addSubview(&label);
        Ok(Self {
            window,
            view,
            exclusion,
        })
    }

    pub(super) fn resize(&self, frame: NSRect) {
        if self.window.frame() != frame {
            self.window.setFrame_display(frame, true);
        }
    }

    pub(super) fn reveal(&self) {
        self.window.setSharingType(NSWindowSharingType::None);
        self.window.setContentView(Some(&self.view));
        self.window.setBackgroundColor(Some(&NSColor::blackColor()));
        self.window.setOpaque(true);
        self.window.orderFrontRegardless();
    }
}

impl Drop for Cover {
    fn drop(&mut self) {
        self.window.orderOut(None);
    }
}
