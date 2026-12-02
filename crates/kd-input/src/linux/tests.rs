use super::*;
use std::{
    process::{Command, Stdio},
    thread,
    time::Instant,
};
use x11rb::protocol::Event;

#[test]
fn unicode_keysyms_and_unrepresentable_geometry() {
    assert_eq!(keysym('a').unwrap(), 0x61);
    assert_eq!(keysym('你').unwrap(), 0x01004f60);
    assert_eq!(keysym('🦀').unwrap(), 0x0101f980);
    assert_eq!(keysym('\n').unwrap(), 0xff0d);
    assert!(keysym('\0').is_err());
    assert!(matches!(
        X11Injector::new(vec![]),
        Err(InputError::InvalidGeometry(_))
    ));
    assert!(
        X11Injector::new(vec![DisplayGeometry {
            id: 1,
            pixel_width: 100,
            pixel_height: 100,
            origin_x: 32760.0,
            origin_y: 0.0,
            scale_factor: 1.0
        }])
        .is_err()
    );
}

struct Terminal {
    child: std::process::Child,
    directory: std::path::PathBuf,
}
impl Drop for Terminal {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
        let _ = std::fs::remove_dir_all(&self.directory);
    }
}

#[test]
#[ignore = "requires isolated X11, xdotool and xterm"]
fn x11_mouse_keyboard_text_and_cleanup() {
    let (conn, _) = connection().unwrap();
    let map_before = conn
        .get_keyboard_mapping(
            conn.setup().min_keycode,
            conn.setup().max_keycode - conn.setup().min_keycode + 1,
        )
        .unwrap()
        .reply()
        .unwrap()
        .keysyms;
    let displays = display_geometries().unwrap();
    let id = displays[0].id;
    let mut injector = crate::create_injector(displays).unwrap();
    injector.mouse_move(id, 321.0, 234.0).unwrap();
    let output = Command::new("xdotool")
        .args(["getmouselocation", "--shell"])
        .output()
        .unwrap();
    assert!(output.status.success());
    let location = String::from_utf8(output.stdout).unwrap();
    assert!(location.lines().any(|line| line == "X=321"), "{location}");
    assert!(location.lines().any(|line| line == "Y=234"), "{location}");
    let directory = std::env::temp_dir().join(format!("kd-input-test-{}", std::process::id()));
    std::fs::create_dir(&directory).unwrap();
    let received = directory.join("received.txt");
    let child = Command::new("xterm")
        .args([
            "-u8",
            "-title",
            "kd-input-test",
            "-e",
            "sh",
            "-c",
            "IFS= read -r line; printf '%s' \"$line\" > \"$1\"",
            "input-test",
        ])
        .arg(&received)
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .unwrap();
    let mut terminal = Terminal { child, directory };
    let deadline = Instant::now() + Duration::from_secs(10);
    let window = loop {
        assert!(Instant::now() < deadline, "xterm did not map a window");
        let output = Command::new("xdotool")
            .args(["search", "--onlyvisible", "--name", "^kd-input-test$"])
            .output()
            .unwrap();
        if output.status.success() {
            let id = String::from_utf8(output.stdout).unwrap();
            break id.lines().next().unwrap().parse::<u32>().unwrap();
        }
        std::thread::sleep(Duration::from_millis(30));
    };
    conn.set_input_focus(InputFocus::PARENT, window, x11rb::CURRENT_TIME)
        .unwrap()
        .check()
        .unwrap();
    std::thread::sleep(Duration::from_millis(100));
    injector.mouse_button(MouseButton::Back, true).unwrap();
    injector.mouse_button(MouseButton::Back, false).unwrap();
    injector.key(HidUsage::keyboard(0xe1), true).unwrap();
    injector.key(HidUsage::keyboard(4), true).unwrap();
    injector.key(HidUsage::keyboard(4), false).unwrap();
    injector.release_all().unwrap();
    injector.text("Hi 你好 🦀\n").unwrap();
    let deadline = Instant::now() + Duration::from_secs(5);
    while terminal.child.try_wait().unwrap().is_none() {
        assert!(
            Instant::now() < deadline,
            "xterm did not receive committed input"
        );
        std::thread::sleep(Duration::from_millis(20));
    }
    assert_eq!(std::fs::read_to_string(&received).unwrap(), "AHi 你好 🦀");
    injector.key_char('界', true).unwrap();
    assert!(matches!(
        injector.text("界"),
        Err(InputError::CharacterHeld)
    ));
    injector.key(HidUsage::keyboard(0xe0), true).unwrap();
    injector.mouse_button(MouseButton::Left, true).unwrap();
    injector.release_all().unwrap();
    injector.release_all().unwrap();
    assert_eq!(conn.query_keymap().unwrap().reply().unwrap().keys, [0; 32]);
    assert!(
        !conn
            .query_pointer(conn.setup().roots[0].root)
            .unwrap()
            .reply()
            .unwrap()
            .mask
            .contains(KeyButMask::BUTTON1)
    );
    let map_after = conn
        .get_keyboard_mapping(
            conn.setup().min_keycode,
            conn.setup().max_keycode - conn.setup().min_keycode + 1,
        )
        .unwrap()
        .reply()
        .unwrap()
        .keysyms;
    assert_eq!(
        map_before, map_after,
        "all temporary key mappings must be restored"
    );
    println!(
        "input: xdotool position=(321,234), xterm UTF-8=AHi 你好 🦀, keymap and held-state cleanup passed"
    );
}

#[test]
#[ignore = "requires an isolated X11 server"]
fn x11_buttons_scroll_and_drop() {
    let (conn, screen) = connection().unwrap();
    let root = conn.setup().roots[screen].root;
    let window = conn.generate_id().unwrap();
    conn.create_window(
        x11rb::COPY_DEPTH_FROM_PARENT,
        window,
        root,
        0,
        0,
        200,
        200,
        0,
        WindowClass::INPUT_OUTPUT,
        0,
        &CreateWindowAux::new().event_mask(EventMask::BUTTON_PRESS | EventMask::BUTTON_RELEASE),
    )
    .unwrap()
    .check()
    .unwrap();
    conn.map_window(window).unwrap().check().unwrap();
    let displays = display_geometries().unwrap();
    let id = displays[0].id;
    let mut injector = crate::create_injector(displays).unwrap();
    injector.mouse_move(id, 100.0, 100.0).unwrap();
    for (button, mask) in [
        (MouseButton::Left, KeyButMask::BUTTON1),
        (MouseButton::Middle, KeyButMask::BUTTON2),
        (MouseButton::Right, KeyButMask::BUTTON3),
    ] {
        injector.mouse_button(button, true).unwrap();
        assert!(
            conn.query_pointer(root)
                .unwrap()
                .reply()
                .unwrap()
                .mask
                .contains(mask)
        );
        injector.mouse_button(button, false).unwrap();
        assert!(
            !conn
                .query_pointer(root)
                .unwrap()
                .reply()
                .unwrap()
                .mask
                .contains(mask)
        );
    }
    while conn.poll_for_event().unwrap().is_some() {}
    for _ in 0..4 {
        injector.mouse_wheel(-0.25, 0.25, ScrollUnit::Line).unwrap();
    }
    injector
        .mouse_wheel(40.0, -40.0, ScrollUnit::Pixel)
        .unwrap();
    let mut presses = Vec::new();
    let deadline = Instant::now() + Duration::from_secs(3);
    while presses.len() < 4 {
        assert!(
            Instant::now() < deadline,
            "target window did not receive scroll input"
        );
        if let Some(Event::ButtonPress(event)) = conn.poll_for_event().unwrap() {
            presses.push(event.detail);
        }
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(presses, [6, 4, 7, 5]);
    injector.key(HidUsage::keyboard(0xe0), true).unwrap();
    injector.mouse_button(MouseButton::Left, true).unwrap();
    drop(injector);
    assert_eq!(conn.query_keymap().unwrap().reply().unwrap().keys, [0; 32]);
    assert!(
        !conn
            .query_pointer(root)
            .unwrap()
            .reply()
            .unwrap()
            .mask
            .contains(KeyButMask::BUTTON1)
    );
    conn.destroy_window(window).unwrap().check().unwrap();
    println!("input: native button states, fractional scroll direction and drop cleanup passed");
}
