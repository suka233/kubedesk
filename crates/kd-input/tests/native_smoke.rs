#![cfg(all(feature = "native", any(target_os = "macos", target_os = "windows")))]

use kd_input::{
    HidUsage, InputInjector, NativeInjector, PermissionStatus, display_geometries,
    permission_status,
};

#[test]
#[ignore = "posts input to the active desktop; run manually with Accessibility access"]
fn native_input_and_disconnect_cleanup() -> kd_input::Result<()> {
    assert_eq!(permission_status(), PermissionStatus::Granted);
    let mut injector = NativeInjector::new(display_geometries()?)?;
    injector.key(HidUsage::keyboard(0xe1), true)?;
    injector.key(HidUsage::keyboard(0x2b), true)?;
    injector.release_all()?;
    injector.text("Hello 你好 😀")?;
    injector.release_all()
}
