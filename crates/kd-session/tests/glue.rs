#![cfg(feature = "runtime")]

use kd_capture::{Capturer, LogicalPoint, PixelFormat, Point};
use kd_session::runtime::{DisplayMap, capture_frame};
use kd_testkit::pattern::PatternCapturer;

#[test]
fn all_capture_layouts_preserve_planes_and_microsecond_pts() {
    let pattern = PatternCapturer::new(65, 49).unwrap();
    for format in [PixelFormat::Bgra, PixelFormat::Nv12, PixelFormat::I420] {
        let frame = pattern.frame_at(3).converted(format).unwrap();
        let raw = capture_frame(&frame, 123_456).unwrap();
        raw.validate().unwrap();
        assert_eq!((raw.width, raw.height, raw.pts), (65, 49, 123_456));
        assert_eq!(raw.planes[0].stride, frame.stride);
        assert_eq!(raw.planes[0].data.as_ptr(), frame.data.as_ptr());
        if format == PixelFormat::Nv12 {
            assert_eq!(raw.planes[1].stride, frame.stride);
        }
        if format == PixelFormat::I420 {
            assert_eq!(raw.planes[2].stride, frame.stride.div_ceil(2));
        }
        assert_eq!(kd_codec::to_i420(&raw).unwrap().width, 65);
    }
    let mut invalid = pattern.frame_at(0);
    invalid.stride = 1;
    assert!(capture_frame(&invalid, 0).is_err());
}

#[test]
fn display_ids_are_stable_and_input_receives_the_entire_native_layout() {
    let mut first = PatternCapturer::new(320, 180)
        .unwrap()
        .displays()
        .unwrap()
        .remove(0);
    first.scale_factor = 2.0;
    first.position_pixels = Point { x: -800, y: -240 };
    first.position_points = LogicalPoint {
        x: -400.0,
        y: -120.0,
    };
    let mut second = first.clone();
    second.id = "secondary-display".into();
    second.position_pixels = Point { x: 0, y: 0 };
    second.position_points = LogicalPoint { x: 0.0, y: 0.0 };
    let mut map = DisplayMap::new(vec![first.clone(), second.clone()]).unwrap();
    let id = map.id(&first.id).unwrap();
    let geometries = map.input_geometries();
    assert_eq!(geometries.len(), 2);
    assert_eq!(
        (geometries[0].pixel_width, geometries[0].pixel_height),
        (320, 180)
    );
    if cfg!(target_os = "macos") {
        assert_eq!(
            (geometries[0].origin_x, geometries[0].origin_y),
            (-400.0, -120.0)
        );
    } else {
        assert_eq!(
            (geometries[0].origin_x, geometries[0].origin_y),
            (-800.0, -240.0)
        );
    }
    assert!(!map.update(vec![first.clone(), second.clone()]).unwrap());
    first.position_points.x -= 100.0;
    assert!(map.update(vec![second, first.clone()]).unwrap());
    assert_eq!(map.id(&first.id), Some(id));
    assert_eq!(map.display_list().displays[1].id, id);
}
