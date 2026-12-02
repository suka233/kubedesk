#![cfg(not(any(feature = "libvpx", feature = "platform", feature = "dav1d")))]

use kd_codec::{
    CodecKind, EncoderConfig, Error, available_decoders, available_encoders, create_decoder,
    create_encoder,
};

#[test]
fn no_codecs_are_advertised_without_native_feature() {
    assert!(available_encoders().is_empty());
    assert!(available_decoders().is_empty());
    for kind in [
        CodecKind::Vp8,
        CodecKind::Vp9,
        CodecKind::Av1,
        CodecKind::H264,
        CodecKind::H265,
    ] {
        assert!(
            matches!(create_encoder(kind, EncoderConfig::default()), Err(Error::UnsupportedCodec(found)) if found == kind)
        );
        assert!(
            matches!(create_decoder(kind), Err(Error::UnsupportedCodec(found)) if found == kind)
        );
    }
}
