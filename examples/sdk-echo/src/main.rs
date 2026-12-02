use kd_sdk::{ConnectOptions, KubeDesk, Permission};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args().skip(1);
    let server = args
        .next()
        .ok_or("usage: sdk-echo <server> <id> [password]")?;
    let id = args.next().ok_or("a target device ID is required")?;
    let password = args.next();
    kd_sdk::run(async move {
        let desk = KubeDesk::builder().server(server).build()?;
        let mut session = desk
            .connect(
                &id,
                ConnectOptions {
                    password,
                    permissions: vec![Permission::Chat],
                    ..Default::default()
                },
            )
            .await?;
        let text = "Hello from the SDK";
        session.send_chat(text).await?;
        if session.recv_chat().await? != text {
            return Err(kd_sdk::Error::Connection("echo did not match".into()));
        }
        println!(
            "echo verified; path={} SAS={}",
            session.path().as_str(),
            session.peer().sas
        );
        session.close().await
    })??;
    Ok(())
}
