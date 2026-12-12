//! Minimal platform state needed to replace a console helper without reconnecting.

use crate::protocol::{Codec, Command, EncoderConfig, Geometry, Request};
use std::collections::BTreeMap;

#[derive(Default)]
struct Slot {
    describe: bool,
    capture: Option<(String, u32)>,
    displays: BTreeMap<u64, (String, u32)>,
    geometry: Option<Vec<Geometry>>,
    encoders: BTreeMap<u64, (Codec, EncoderConfig)>,
}

/// Only successful configuration is replayed. Input events are never replayed.
#[derive(Default)]
pub struct Replay(
    BTreeMap<u64, Slot>,
    BTreeMap<u64, bool>,
    std::collections::BTreeSet<u64>,
);

impl Replay {
    /// Records a successful operation, retaining only current configuration.
    pub fn record(&mut self, request: &Request) {
        match &request.command {
            Command::Privacy {
                enabled,
                block_input,
            } => {
                if *enabled {
                    self.1.insert(request.slot, *block_input);
                } else {
                    self.1.remove(&request.slot);
                }
            }
            Command::AudioStart => {
                self.2.insert(request.slot);
            }
            Command::AudioStop => {
                self.2.remove(&request.slot);
            }
            Command::Open | Command::OpenWithCapabilities => {
                self.0.insert(
                    request.slot,
                    Slot {
                        describe: matches!(request.command, Command::OpenWithCapabilities),
                        ..Slot::default()
                    },
                );
            }
            Command::Close => {
                self.0.remove(&request.slot);
            }
            command => {
                if let Some(slot) = self.0.get_mut(&request.slot) {
                    match command {
                        Command::Start { display, fps } => {
                            slot.capture = Some((display.clone(), *fps))
                        }
                        Command::Stop => slot.capture = None,
                        Command::StartDisplay { id, display, fps } => {
                            slot.displays.insert(*id, (display.clone(), *fps));
                        }
                        Command::StopDisplay { id } => {
                            slot.displays.remove(id);
                        }
                        Command::RebuildInput(geometry) => slot.geometry = Some(geometry.clone()),
                        Command::CreateEncoder { id, codec, config } => {
                            slot.encoders.insert(*id, (*codec, config.clone()));
                        }
                        Command::DropEncoder { id } => {
                            slot.encoders.remove(id);
                        }
                        Command::Bitrate { id, value } => {
                            if let Some((_, config)) = slot.encoders.get_mut(id) {
                                config.bitrate_kbps = *value;
                            }
                        }
                        Command::Framerate { id, value } => {
                            if let Some((_, config)) = slot.encoders.get_mut(id) {
                                config.framerate = *value;
                            }
                        }
                        _ => {}
                    }
                }
            }
        }
    }

    /// Rebuilds resources in dependency order; no user input is included.
    pub fn commands(&self) -> Vec<Request> {
        let mut commands = Vec::new();
        for (&id, slot) in &self.0 {
            let mut push = |command| commands.push(Request { slot: id, command });
            push(if slot.describe {
                Command::OpenWithCapabilities
            } else {
                Command::Open
            });
            if let Some(geometry) = &slot.geometry {
                push(Command::RebuildInput(geometry.clone()));
            }
            for (&id, (codec, config)) in &slot.encoders {
                push(Command::CreateEncoder {
                    id,
                    codec: *codec,
                    config: config.clone(),
                });
            }
            if let Some((display, fps)) = &slot.capture {
                push(Command::Start {
                    display: display.clone(),
                    fps: *fps,
                });
            }
            for (&id, (display, fps)) in &slot.displays {
                push(Command::StartDisplay {
                    id,
                    display: display.clone(),
                    fps: *fps,
                });
            }
        }
        for (&slot, &block_input) in &self.1 {
            commands.push(Request {
                slot,
                command: Command::Privacy {
                    enabled: true,
                    block_input,
                },
            });
        }
        for &slot in &self.2 {
            commands.push(Request {
                slot,
                command: Command::AudioStart,
            });
        }
        commands
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::protocol::Input;

    #[test]
    fn replacement_keeps_configuration_but_never_replays_keystrokes() {
        let mut replay = Replay::default();
        for command in [
            Command::Open,
            Command::CreateEncoder {
                id: 2,
                codec: Codec::Vp9,
                config: kd_core::internal::kd_codec::EncoderConfig::default().into(),
            },
            Command::Bitrate { id: 2, value: 777 },
            Command::Framerate { id: 2, value: 15 },
            Command::Start {
                display: "example".into(),
                fps: 15,
            },
            Command::Input(Input::Text("must not repeat".into())),
        ] {
            replay.record(&Request { slot: 1, command });
        }
        let commands = replay.commands();
        assert_eq!(commands.len(), 3);
        assert!(
            matches!(&commands[1].command, Command::CreateEncoder { config, .. } if config.bitrate_kbps == 777 && config.framerate == 15)
        );
        replay.record(&Request {
            slot: 1,
            command: Command::Stop,
        });
        replay.record(&Request {
            slot: 1,
            command: Command::DropEncoder { id: 2 },
        });
        assert_eq!(replay.commands().len(), 1);
        replay.record(&Request {
            slot: 1,
            command: Command::Close,
        });
        assert!(replay.commands().is_empty());
    }
}
