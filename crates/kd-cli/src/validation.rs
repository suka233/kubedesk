use anyhow::{Context, Result, ensure};
use image::ImageEncoder;
use kd_sdk::{InputEvent, MouseButtonKind, RemoteSession, VideoFrame};
use std::{fs::OpenOptions, path::Path, time::Duration};

pub(crate) fn snapshot(path: &Path, frame: &VideoFrame) -> Result<()> {
    bgra_snapshot(path, kd_sdk::frame_bgra(frame)?, frame.width, frame.height)
}

pub(crate) fn overwrite_window_snapshot(path: &Path, frame: &VideoFrame) -> Result<()> {
    write_bgra_snapshot(
        path,
        kd_sdk::frame_bgra(frame)?,
        frame.width,
        frame.height,
        true,
    )
}

pub(crate) fn bgra_snapshot(path: &Path, pixels: Vec<u8>, width: u32, height: u32) -> Result<()> {
    write_bgra_snapshot(path, pixels, width, height, false)
}

fn write_bgra_snapshot(
    path: &Path,
    mut pixels: Vec<u8>,
    width: u32,
    height: u32,
    overwrite: bool,
) -> Result<()> {
    for pixel in pixels.chunks_exact_mut(4) {
        pixel.swap(0, 2);
    }
    let file = OpenOptions::new()
        .write(true)
        .create_new(!overwrite)
        .create(overwrite)
        .truncate(overwrite)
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn overwrites_an_existing_window_snapshot_with_the_new_frame() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("window-1-stream-2.png");
        write_bgra_snapshot(&path, vec![127; 128], 8, 4, true).unwrap();
        write_bgra_snapshot(&path, vec![4, 3, 2, 255], 1, 1, true).unwrap();

        let expected = directory.path().join("expected.png");
        bgra_snapshot(&expected, vec![4, 3, 2, 255], 1, 1).unwrap();
        assert_eq!(
            std::fs::read(path).unwrap(),
            std::fs::read(expected).unwrap()
        );
    }
}
