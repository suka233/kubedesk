#![cfg(all(target_os = "macos", feature = "platform"))]

use std::{sync::Barrier, thread};

use kd_codec::{available_decoders, available_encoders};

#[test]
fn concurrent_first_video_toolbox_probes() {
    let start = Barrier::new(3);
    let (encoders, other_encoders) = thread::scope(|scope| {
        let first = scope.spawn(|| {
            start.wait();
            eprintln!("first encoder probe started");
            let encoders = available_encoders();
            eprintln!("first encoder probe finished {encoders:?}");
            encoders
        });
        let second = scope.spawn(|| {
            start.wait();
            eprintln!("decoder probe started");
            let decoders = available_decoders();
            eprintln!("decoder probe finished {decoders:?}");
        });
        start.wait();
        eprintln!("second encoder probe started");
        let encoders = available_encoders();
        eprintln!("second encoder probe finished {encoders:?}");
        second.join().unwrap();
        (encoders, first.join().unwrap())
    });
    assert_eq!(encoders, other_encoders);
}
