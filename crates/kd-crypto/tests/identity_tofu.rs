use kd_crypto::{
    DeviceIdentity, KnownPeers, MemoryKnownPeers, PublicIdentity, TofuResult, check_tofu,
};

#[test]
fn seed_public_key_and_montgomery_conversion_match_known_vectors() {
    let seed = [
        0x9d, 0x61, 0xb1, 0x9d, 0xef, 0xfd, 0x5a, 0x60, 0xba, 0x84, 0x4a, 0xf4, 0x92, 0xec, 0x2c,
        0xc4, 0x44, 0x49, 0xc5, 0x69, 0x7b, 0x32, 0x69, 0x19, 0x70, 0x3b, 0xac, 0x03, 0x1c, 0xae,
        0x7f, 0x60,
    ];
    let expected = [
        0xd7, 0x5a, 0x98, 0x01, 0x82, 0xb1, 0x0a, 0xb7, 0xd5, 0x4b, 0xfe, 0xd3, 0xc9, 0x64, 0x07,
        0x3a, 0x0e, 0xe1, 0x72, 0xf3, 0xda, 0xa6, 0x23, 0x25, 0xaf, 0x02, 0x1a, 0x68, 0xf7, 0x07,
        0x51, 0x1a,
    ];
    let identity = DeviceIdentity::from_seed(seed);
    assert_eq!(*identity.to_seed(), seed);
    assert_eq!(identity.public_identity().to_bytes(), expected);
    let public = PublicIdentity::from_bytes(expected).unwrap();
    assert_eq!(identity.public_identity(), public);
    // The corresponding X25519 public key is fixed independently of Noise.
    assert_eq!(
        public.to_montgomery(),
        [
            0xd8, 0x5e, 0x07, 0xec, 0x22, 0xb0, 0xad, 0x88, 0x15, 0x37, 0xc2, 0xf4, 0x4d, 0x66,
            0x2d, 0x1a, 0x14, 0x3c, 0xf8, 0x30, 0xc5, 0x7a, 0xca, 0x43, 0x05, 0xd8, 0x5c, 0x7a,
            0x90, 0xf6, 0xb6, 0x2e,
        ]
    );
    // Each group is a separately encoded two-byte SHA-256 prefix chunk.
    assert_eq!(public.fingerprint(), "EH7A-GHPQ-UFKA-UJQQ-MJVQ");
}

#[test]
fn invalid_public_points_are_rejected_and_generated_keys_round_trip() {
    for bytes in [[0; 32], [0xff; 32]] {
        assert!(PublicIdentity::from_bytes(bytes).is_err());
    }
    let mut identity_point = [0; 32];
    identity_point[0] = 1;
    assert!(PublicIdentity::from_bytes(identity_point).is_err());
    let a = DeviceIdentity::generate().unwrap();
    let b = DeviceIdentity::generate().unwrap();
    assert_ne!(a.public_identity(), b.public_identity());
    assert_eq!(
        PublicIdentity::from_bytes(a.public_identity().to_bytes()).unwrap(),
        a.public_identity()
    );
    let point = curve25519_dalek::edwards::CompressedEdwardsY(a.public_identity().to_bytes())
        .decompress()
        .unwrap();
    let mixed_order = point + curve25519_dalek::constants::EIGHT_TORSION[1];
    assert!(PublicIdentity::from_bytes(mixed_order.compress().to_bytes()).is_err());
}

#[test]
fn tofu_inserts_matches_and_preserves_a_changed_cached_key() {
    let a = DeviceIdentity::from_seed([11; 32]).public_identity();
    let b = DeviceIdentity::from_seed([12; 32]).public_identity();
    let mut store = MemoryKnownPeers::new();
    assert_eq!(store.get("device").unwrap(), None);
    assert_eq!(
        check_tofu(&mut store, "device", a).unwrap(),
        TofuResult::New
    );
    assert_eq!(
        check_tofu(&mut store, "device", a).unwrap(),
        TofuResult::Match
    );
    assert_eq!(
        check_tofu(&mut store, "device", b).unwrap(),
        TofuResult::Changed { cached: a }
    );
    assert_eq!(store.get("device").unwrap(), Some(a));
    store.put("device", b).unwrap();
    assert_eq!(
        check_tofu(&mut store, "device", b).unwrap(),
        TofuResult::Match
    );
}

#[cfg(feature = "std-fs")]
mod persistence {
    use super::*;
    use kd_crypto::JsonKnownPeers;
    use std::path::{Path, PathBuf};

    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            let mut random = [0; 8];
            getrandom::getrandom(&mut random).unwrap();
            let path = std::env::temp_dir()
                .join(format!("crypto-test-{:016x}", u64::from_le_bytes(random)));
            std::fs::create_dir(&path).unwrap();
            Self(path)
        }

        fn path(&self, name: &str) -> PathBuf {
            self.0.join(Path::new(name))
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn seed_file_round_trip_refuses_overwrite_and_invalid_lengths() {
        let dir = TempDir::new();
        let path = dir.path("identity");
        let identity = DeviceIdentity::generate().unwrap();
        identity.write_file(&path).unwrap();
        assert!(identity.write_file(&path).is_err());
        assert_eq!(
            DeviceIdentity::read_file(&path).unwrap().public_identity(),
            identity.public_identity()
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(
                std::fs::metadata(&path).unwrap().permissions().mode() & 0o777,
                0o600
            );
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o644)).unwrap();
            assert!(DeviceIdentity::read_file(&path).is_err());
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600)).unwrap();
        }
        for bytes in [vec![], vec![0; 31], vec![0; 33]] {
            std::fs::write(&path, bytes).unwrap();
            assert!(DeviceIdentity::read_file(&path).is_err());
        }
    }

    #[test]
    fn json_cache_round_trips_replacements_and_rejects_corruption() {
        let dir = TempDir::new();
        let path = dir.path("peers.json");
        let a = DeviceIdentity::from_seed([11; 32]).public_identity();
        let b = DeviceIdentity::from_seed([12; 32]).public_identity();
        let mut store = JsonKnownPeers::open(&path).unwrap();
        assert_eq!(
            check_tofu(&mut store, "device", a).unwrap(),
            TofuResult::New
        );
        assert_eq!(
            check_tofu(&mut store, "device", b).unwrap(),
            TofuResult::Changed { cached: a }
        );
        let mut loaded = JsonKnownPeers::open(&path).unwrap();
        assert_eq!(loaded.get("device").unwrap(), Some(a));
        loaded.put("device", b).unwrap();
        assert_eq!(
            JsonKnownPeers::open(&path).unwrap().get("device").unwrap(),
            Some(b)
        );
        for invalid in [
            "",
            "{",
            "{\"device\":[0]}",
            "{\"device\":[0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]}",
        ] {
            std::fs::write(&path, invalid).unwrap();
            assert!(JsonKnownPeers::open(&path).is_err());
        }
        assert_eq!(std::fs::read_dir(&dir.0).unwrap().count(), 1);
    }

    #[test]
    fn failed_cache_write_does_not_update_memory() {
        let dir = TempDir::new();
        let path = dir.path("peers.json");
        let identity = DeviceIdentity::from_seed([13; 32]).public_identity();
        let mut store = JsonKnownPeers::open(&path).unwrap();
        std::fs::create_dir(&path).unwrap();
        assert!(store.put("device", identity).is_err());
        assert_eq!(store.get("device").unwrap(), None);
        assert_eq!(std::fs::read_dir(&dir.0).unwrap().count(), 1);
    }
}
