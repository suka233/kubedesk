fn main() -> Result<(), Box<dyn std::error::Error>> {
    let sources = [
        "proto/kubedesk/v1/common.proto",
        "proto/kubedesk/v1/rendezvous.proto",
        "proto/kubedesk/v1/session.proto",
    ];
    for source in sources {
        println!("cargo:rerun-if-changed={source}");
    }
    let descriptors = protox::compile(sources, ["proto"])?;
    prost_build::Config::new()
        .boxed(".kubedesk.v1.IncomingConnection.agent_authorization")
        .boxed(".kubedesk.v1.AppViewResult.notice")
        .boxed(".kubedesk.v1.AppViewResult.window")
        .boxed(".kubedesk.v1.Hello.second_screen_setup")
        .boxed(".kubedesk.v1.Hello.near")
        .type_attribute(".kubedesk.v1.AppViewWindowCatalog", "#[derive(Eq)]")
        .compile_fds(descriptors)?;
    Ok(())
}
