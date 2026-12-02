use super::*;

#[test]
fn cursor_alpha_and_root_pixel_layouts() {
    assert_eq!(
        straight_rgba(&[0x80402010, 0x00123456, 0xff123456]),
        [128, 64, 32, 128, 0, 0, 0, 0, 18, 52, 86, 255]
    );
    let rgb565 = Layout {
        bytes_per_pixel: 2,
        stride: 4,
        masks: [0xf800, 0x07e0, 0x001f],
        little: true,
    };
    assert_eq!(
        rgb565.decode(&[0, 0xf8, 99, 99], 1, 1).unwrap(),
        [0, 0, 255, 255]
    );
    let rgb24 = Layout {
        bytes_per_pixel: 3,
        stride: 4,
        masks: [0xff0000, 0xff00, 0xff],
        little: false,
    };
    assert_eq!(
        rgb24.decode(&[12, 34, 56, 99], 1, 1).unwrap(),
        [56, 34, 12, 255]
    );
    assert!(rgb24.decode(&[0; 3], 1, 1).is_err());
}

#[tokio::test]
#[ignore = "requires an isolated X11 server"]
async fn x11_capture_changes_with_window() {
    let (conn, screen) = connect().unwrap();
    let root = conn.setup().roots[screen].root;
    let window = conn.generate_id().unwrap();
    conn.create_window(
        x11rb::COPY_DEPTH_FROM_PARENT,
        window,
        root,
        80,
        90,
        180,
        120,
        0,
        WindowClass::INPUT_OUTPUT,
        0,
        &CreateWindowAux::new().background_pixel(0),
    )
    .unwrap()
    .check()
    .unwrap();
    conn.map_window(window).unwrap().check().unwrap();
    let mut capturer = default_capturer().unwrap();
    let displays = capturer.displays().unwrap();
    assert_eq!(displays.len(), 1);
    let display = &displays[0];
    assert_eq!((display.width, display.height), (1280, 800));
    assert_eq!(display.position_pixels, Point::default());
    let mut direct = Grabber::new(&display.id, false).unwrap();
    let advertised = conn
        .query_extension(b"MIT-SHM")
        .unwrap()
        .reply()
        .unwrap()
        .present;
    assert_eq!(
        direct.shared.is_some(),
        advertised,
        "local Xvfb SHM attachment"
    );
    println!(
        "capture: {}x{}, transport={}, damage={}",
        display.width,
        display.height,
        if direct.shared.is_some() {
            "MIT-SHM"
        } else {
            "GetImage"
        },
        direct.damage.is_some()
    );
    direct.frame(false).unwrap();
    let mut frames = capturer
        .start(&display.id, CaptureOptions::default())
        .unwrap();
    let first = tokio::time::timeout(Duration::from_secs(5), frames.recv())
        .await
        .unwrap()
        .unwrap();
    first.validate().unwrap();
    let pixel = 100 * first.stride + 100 * 4;
    assert_eq!(&first.data[pixel..pixel + 4], &[0, 0, 0, 255]);
    let gc = conn.generate_id().unwrap();
    conn.create_gc(gc, window, &CreateGCAux::new().foreground(0xff0000))
        .unwrap()
        .check()
        .unwrap();
    conn.poly_fill_rectangle(
        window,
        gc,
        &[Rectangle {
            x: 0,
            y: 0,
            width: 180,
            height: 120,
        }],
    )
    .unwrap()
    .check()
    .unwrap();
    let changed = direct.frame(false).unwrap();
    assert_eq!(&changed.data[pixel..pixel + 4], &[0, 0, 255, 255]);
    if let Some(rects) = changed.dirty_rects {
        assert!(
            rects.iter().any(|r| r.x <= 100
                && r.y <= 100
                && r.x + r.width as i32 > 100
                && r.y + r.height as i32 > 100),
            "damage must cover the changed pixel: {rects:?}"
        );
    }
    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let frame = frames.recv().await.unwrap();
            assert_eq!((frame.width, frame.height), (1280, 800));
            if frame.data[pixel..pixel + 4] == [0, 0, 255, 255] {
                break;
            }
        }
    })
    .await
    .unwrap();
    capturer.stop().unwrap();
    while frames.recv().await.is_some() {}
    capturer.stop().unwrap();
    let mut cursor = default_cursor_source().unwrap();
    let state = cursor.poll().unwrap();
    assert_eq!(
        state.shape.rgba.len(),
        state.shape.width as usize * state.shape.height as usize * 4
    );
    assert_eq!(state.shape.id, cursor.poll().unwrap().shape.id);
    for format in [PixelFormat::Nv12, PixelFormat::I420] {
        let mut frames = capturer
            .start(
                &display.id,
                CaptureOptions {
                    preferred_format: format,
                    show_cursor: true,
                    ..Default::default()
                },
            )
            .unwrap();
        let frame = tokio::time::timeout(Duration::from_secs(5), frames.recv())
            .await
            .unwrap()
            .unwrap();
        frame.validate().unwrap();
        assert_eq!(frame.format, format);
        capturer.stop().unwrap();
    }
    conn.destroy_window(window).unwrap().check().unwrap();
    conn.free_gc(gc).unwrap().check().unwrap();
    println!("capture: window pixels, dirty coverage, formats, cursor and stop passed");
}
