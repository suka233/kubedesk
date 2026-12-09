#[cfg(not(any(target_os = "macos", target_os = "linux")))]
mod cli;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
mod native_text;

#[cfg(target_os = "macos")]
fn main() -> anyhow::Result<()> {
    macos::main()
}

#[cfg(target_os = "linux")]
fn main() -> anyhow::Result<()> {
    kd_agent::linux::main()
}

#[cfg(not(any(target_os = "macos", target_os = "linux")))]
fn main() -> anyhow::Result<()> {
    cli::main()
}
