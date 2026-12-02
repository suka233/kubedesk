use anyhow::{Context, Result, ensure};
use image::ImageEncoder;
use kd_sdk::{InputEvent, MouseButtonKind, RemoteSession, VideoFrame};
use std::{fs::OpenOptions, path::Path, time::Duration};

pub(crate) fn snapshot(path: &Path, frame: &VideoFrame) -> Result<()> {
    bgra_snapshot(path, kd_sdk::frame_bgra(frame)?, frame.width, frame.height)
}

pub(crate) fn bgra_snapshot(
    path: &Path,
    mut pixels: Vec<u8>,
    width: u32,
    height: u32,
) -> Result<()> {
    for pixel in pixels.chunks_exact_mut(4) {
        pixel.swap(0, 2);
    }
    let file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .context("create frame snapshot")?;
    image::codecs::png::PngEncoder::new(file).write_image(
        &pixels,
        width,
        height,
        image::ExtendedColorType::Rgba8,
    )?;
    Ok(())
}

pub(crate) async fn input(
    session: &RemoteSession,
    frame: &VideoFrame,
    tap: &[i32],
    swipe: &[i32],
    text: Option<&str>,
) -> Result<()> {
    for pair in tap.chunks_exact(2).chain(swipe.chunks_exact(2)) {
        ensure!(
            pair[0] >= 0
                && pair[1] >= 0
                && (pair[0] as u32) < frame.width
                && (pair[1] as u32) < frame.height,
            "test pointer is outside the captured display"
        );
    }
    if !tap.is_empty() {
        session
            .send_input(InputEvent::MouseMove {
                display_id: frame.display_id,
                x: tap[0],
                y: tap[1],
            })
            .await?;
        button(session, true).await?;
        button(session, false).await?;
        tokio::time::sleep(Duration::from_millis(400)).await;
    }
    if !swipe.is_empty() {
        session
            .send_input(InputEvent::MouseMove {
                display_id: frame.display_id,
                x: swipe[0],
                y: swipe[1],
            })
            .await?;
        button(session, true).await?;
        session
            .send_input(InputEvent::MouseMove {
                display_id: frame.display_id,
                x: swipe[2],
                y: swipe[3],
            })
            .await?;
        tokio::time::sleep(Duration::from_millis(200)).await;
        button(session, false).await?;
        tokio::time::sleep(Duration::from_millis(400)).await;
    }
    if let Some(text) = text {
        session.send_input(InputEvent::Text(text.into())).await?;
    }
    Ok(())
}
async fn button(session: &RemoteSession, down: bool) -> Result<()> {
    session
        .send_input(InputEvent::MouseButton {
            button: MouseButtonKind::Left,
            down,
        })
        .await?;
    Ok(())
}
