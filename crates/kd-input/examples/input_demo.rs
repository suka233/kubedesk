use std::{thread, time::Duration};

use kd_input::{
    HidUsage, InputInjector, MouseButton, PermissionStatus, create_injector, display_geometries,
    permission_status, request_permission,
};

fn main() -> anyhow::Result<()> {
    println!("Checking input permission: {:?}", permission_status());
    if permission_status() == PermissionStatus::Denied {
        println!(
            "Requesting Accessibility permission: {:?}",
            request_permission()
        );
        if permission_status() != PermissionStatus::Granted {
            return Err(kd_input::InputError::PermissionDenied.into());
        }
    }
    let displays = display_geometries()?;
    let display = displays[0];
    let mut injector = create_injector(displays)?;
    println!("Waiting three seconds; focus a text editor.");
    thread::sleep(Duration::from_secs(3));
    let outcome = run_demo(injector.as_mut(), display);
    println!("Releasing all held input.");
    let cleanup = injector.release_all();
    outcome?;
    cleanup?;
    Ok(())
}

fn run_demo(
    injector: &mut dyn InputInjector,
    display: kd_input::DisplayGeometry,
) -> anyhow::Result<()> {
    let x = f64::from(display.pixel_width) / 2.0;
    let y = f64::from(display.pixel_height) / 2.0;
    println!("Drawing a small square at the primary display's center.");
    for (dx, dy) in [
        (-20.0, -20.0),
        (20.0, -20.0),
        (20.0, 20.0),
        (-20.0, 20.0),
        (-20.0, -20.0),
    ] {
        injector.mouse_move(display.id, x + dx, y + dy)?;
        thread::sleep(Duration::from_millis(180));
    }
    println!("Clicking the left mouse button.");
    injector.mouse_button(MouseButton::Left, true)?;
    injector.mouse_button(MouseButton::Left, false)?;
    println!("Typing translated Unicode text.");
    injector.text("Hello KubeDesk 你好")?;
    println!("Pressing Shift+Tab using physical HID keys.");
    injector.key(HidUsage::keyboard(0xe1), true)?;
    injector.key(HidUsage::keyboard(0x2b), true)?;
    injector.key(HidUsage::keyboard(0x2b), false)?;
    injector.key(HidUsage::keyboard(0xe1), false)?;
    Ok(())
}
