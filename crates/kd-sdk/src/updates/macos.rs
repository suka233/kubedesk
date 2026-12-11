use std::{
    fs,
    os::unix::ffi::OsStringExt,
    path::{Path, PathBuf},
    process::{Command, Stdio},
};

use super::{DownloadedUpdate, RestartMode};

pub(super) fn handoff(
    download: &DownloadedUpdate,
    executable: &Path,
    mode: RestartMode,
) -> crate::Result<()> {
    let app = executable
        .ancestors()
        .find(|path| path.extension().is_some_and(|ext| ext == "app"))
        .ok_or_else(|| {
            crate::Error::Connection("run the updater from an installed app bundle".into())
        })?;
    let data_dir = crate::default_data_dir(false)?;
    let artifact = download.path();
    let script = artifact.with_extension("sh");
    fs::write(
        &script,
        include_bytes!("../../../../tools/macos/apply-update.sh"),
    )?;
    let script_command = || {
        let mut command = Command::new("/bin/sh");
        command.arg(&script);
        command
    };
    let output = script_command()
        .arg("prepare")
        .arg(artifact)
        .arg(app)
        .arg(crate::build_config().application_id)
        .arg(&download.update().channel().version)
        .output()?;
    if !output.status.success() {
        return Err(crate::Error::Connection(
            String::from_utf8_lossy(&output.stderr).trim().to_owned(),
        ));
    }
    let work = PathBuf::from(std::ffi::OsString::from_vec(
        output
            .stdout
            .strip_suffix(b"\n")
            .unwrap_or(&output.stdout)
            .to_vec(),
    ));
    let spawn = (|| {
        let log = fs::File::create(artifact.with_extension("log"))?;
        script_command()
            .arg("apply")
            .arg(artifact)
            .arg(app)
            .arg(&work)
            .arg(std::process::id().to_string())
            .arg(mode.argument())
            .arg(&data_dir)
            .arg(&download.update().channel().version)
            .stdin(Stdio::null())
            .stdout(log.try_clone()?)
            .stderr(log)
            .spawn()
    })();
    if let Err(error) = spawn {
        let _ = fs::remove_dir_all(work);
        return Err(error.into());
    }
    Ok(())
}
