#![cfg(all(target_os = "macos", feature = "platform"))]

use std::{process::Command, sync::Barrier, thread};

use kd_codec::{
    CodecInfo, CodecKind, EncoderConfig, Error, available_decoders, available_encoders,
    create_decoder_with_info, create_encoder_with_info,
};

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

#[test]
fn virtual_machine_disables_video_toolbox() {
    let sysctl = Command::new("sysctl")
        .args(["-n", "kern.hv_vmm_present"])
        .output()
        .expect("could not run sysctl");
    if !sysctl.status.success() || sysctl.stdout.trim_ascii() != b"1" {
        eprintln!("SKIP: this test requires a macOS virtual machine");
        return;
    }

    assert!(available_encoders().iter().all(|info| !info.hardware));
    assert!(available_decoders().iter().all(|info| !info.hardware));
    let info = CodecInfo {
        kind: CodecKind::H264,
        hardware: true,
    };
    assert!(matches!(
        create_encoder_with_info(info, EncoderConfig::default()),
        Err(Error::UnsupportedCodec(CodecKind::H264))
    ));
    assert!(matches!(
        create_decoder_with_info(info),
        Err(Error::UnsupportedCodec(CodecKind::H264))
    ));
}
