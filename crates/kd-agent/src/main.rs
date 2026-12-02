#[cfg(not(target_os = "macos"))]
mod cli;
#[cfg(target_os = "macos")]
mod macos;
#[cfg(target_os = "macos")]
mod native_text;

#[cfg(target_os = "macos")]
fn main() -> anyhow::Result<()> {
    macos::main()
}

#[cfg(not(target_os = "macos"))]
fn main() -> anyhow::Result<()> {
    cli::main()
}
