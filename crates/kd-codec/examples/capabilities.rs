use kd_codec::{
    CodecInfo, CodecKind, EncoderConfig, available_decoders, available_encoders,
    create_encoder_with_info, preferred_codec,
};

fn main() {
    let encoders = available_encoders();
    let decoders = available_decoders();
    println!("encoders: {encoders:?}\ndecoders: {decoders:?}");
    println!(
        "preferred local format: {:?}",
        preferred_codec(&encoders, &decoders)
    );
    for kind in [CodecKind::Av1, CodecKind::H265, CodecKind::H264] {
        let info = CodecInfo {
            kind,
            hardware: true,
        };
        if !encoders.contains(&info) {
            match create_encoder_with_info(info, EncoderConfig::default()) {
                Err(error) => println!("SKIP {info:?}: {error}"),
                Ok(_) => println!("{info:?}: became available after probing"),
            }
        }
    }
}
