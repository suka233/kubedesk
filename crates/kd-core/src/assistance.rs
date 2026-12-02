#[cfg(feature = "assist")]
use crate::{Error, Node, Result};
#[cfg(feature = "assist")]
use std::{net::SocketAddr, time::Duration};

#[cfg(feature = "screen")]
pub use kd_capture::camera::{
    CameraBackend, CameraDevice, CameraError, CameraResolution, CameraStream, NativeCamera,
    SyntheticCamera,
};
#[cfg(feature = "screen")]
pub use kd_session::runtime::{CameraHandle, CameraPhase, CameraState};

/// Injectable audio resources for native services and tests.
#[cfg(feature = "audio")]
pub use kd_assist::audio::{AudioBackend, Capture as AudioCapture, NativeAudio, Playback};
/// LAN hints are not trusted identities; the resulting session still runs Noise and TOFU.
#[cfg(feature = "assist")]
pub use kd_assist::lan::{Advertisement, LanDevice};
#[cfg(feature = "audio")]
pub use kd_assist::voice::{
    FRAME_SAMPLES as VOICE_FRAME_SAMPLES, Frame as VoiceFrame, MicrophonePermission, NativeVoice,
    SAMPLE_RATE as VOICE_SAMPLE_RATE, VoiceBackend, VoiceIo, VoicePlayback,
};
/// Injectable system resources and explicit hardware address parsing.
#[cfg(feature = "assist")]
pub use kd_assist::{
    system::{NativeSystem, PowerAction, PrivacyGuard, SystemBackend},
    wake::parse_mac,
};
#[cfg(feature = "audio")]
pub use kd_session::runtime::{VoiceEnd, VoiceHandle, VoicePhase, VoiceState};

#[cfg(feature = "assist")]
impl Node {
    /// Lists unverified LAN device hints for a bounded interval.
    pub async fn discover_lan(&self, duration: Duration) -> Result<Vec<LanDevice>> {
        if self.proxy().is_some() {
            return Ok(Vec::new());
        }
        Ok(kd_assist::lan::discover(duration).await?)
    }
    /// Stores encrypted-session hardware metadata under an authenticated device ID.
    pub fn remember_macs(&self, id: &str, macs: Vec<[u8; 6]>) -> Result<()> {
        kd_proto::validate_device_id(id).map_err(|e| Error::Configuration(e.to_string()))?;
        if macs.len() > 16 {
            return Err(Error::Configuration("too many hardware addresses".into()));
        }
        for mac in &macs {
            kd_assist::wake::validate_mac(*mac)?;
        }
        let mut state = self.state.lock().expect("state poisoned");
        state
            .settings
            .wake_devices
            .insert(id.to_ascii_lowercase(), macs);
        state.save()
    }
    /// Wakes a previously recorded device from this machine's local network.
    pub async fn wake(&self, id: &str, destination: SocketAddr) -> Result<()> {
        self.direct_endpoint()?;
        let macs = self
            .state
            .lock()
            .expect("state poisoned")
            .settings
            .wake_devices
            .get(&id.to_ascii_lowercase())
            .cloned()
            .ok_or_else(|| {
                Error::Configuration("no hardware address recorded for this device".into())
            })?;
        if macs.is_empty() {
            return Err(Error::Configuration(
                "device did not report a hardware address".into(),
            ));
        }
        for mac in macs {
            kd_assist::wake::wake(mac, destination).await?;
        }
        Ok(())
    }
}
