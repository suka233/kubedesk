#![cfg(feature = "clipboard")]

use kd_sdk::{
    Clipboard, ClipboardContent, ClipboardError, ClipboardEvent, ClipboardEvents,
    ClipboardSnapshot, FileContentProvider, FileDescriptor,
};
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex, mpsc},
    time::Duration,
};
use tokio::sync::mpsc as async_mpsc;

#[derive(Default)]
struct TestClipboard {
    contents: Mutex<(u64, Vec<ClipboardContent>)>,
    watchers: Mutex<Vec<mpsc::Sender<ClipboardEvent>>>,
}
impl TestClipboard {
    fn external(&self, contents: Vec<ClipboardContent>) {
        let mut state = self.contents.lock().unwrap();
        state.0 += 1;
        state.1 = contents;
        let event = ClipboardEvent { sequence: state.0 };
        drop(state);
        self.watchers
            .lock()
            .unwrap()
            .retain(|watcher| watcher.send(event).is_ok());
    }
}
impl Clipboard for TestClipboard {
    fn read(&self) -> Result<ClipboardSnapshot, ClipboardError> {
        let state = self.contents.lock().unwrap();
        Ok(ClipboardSnapshot {
            sequence: state.0,
            contents: state.1.clone(),
            file_provider: None,
        })
    }
    fn write_text(&self, text: &str) -> Result<(), ClipboardError> {
        self.external(vec![ClipboardContent::Text(text.into())]);
        Ok(())
    }
    fn write_html(&self, html: &str, alt_text: &str) -> Result<(), ClipboardError> {
        self.external(vec![ClipboardContent::Html {
            html: html.into(),
            alt_text: alt_text.into(),
        }]);
        Ok(())
    }
    fn write_image(&self, png: &[u8]) -> Result<(), ClipboardError> {
        self.external(vec![ClipboardContent::Image(png.into())]);
        Ok(())
    }
    fn write_files_deferred(
        &self,
        files: Vec<FileDescriptor>,
        _: Arc<dyn FileContentProvider>,
    ) -> Result<(), ClipboardError> {
        self.external(vec![ClipboardContent::Files(files)]);
        Ok(())
    }
    fn watch(&self) -> Result<ClipboardEvents, ClipboardError> {
        let (send, recv) = mpsc::channel();
        self.watchers.lock().unwrap().push(send);
        Ok(recv)
    }
}
struct Rpc {
    send: async_mpsc::Sender<Value>,
    recv: async_mpsc::Receiver<Value>,
    pending: VecDeque<Value>,
    next: u64,
}
impl Rpc {
    async fn matching(&mut self, predicate: impl Fn(&Value) -> bool) -> Value {
        if let Some(index) = self.pending.iter().position(&predicate) {
            return self.pending.remove(index).unwrap();
        }
        loop {
            let value = tokio::time::timeout(Duration::from_secs(8), self.recv.recv())
                .await
                .unwrap()
                .unwrap();
            if predicate(&value) {
                return value;
            }
            self.pending.push_back(value);
        }
    }
    async fn call(&mut self, method: &str, params: Value) -> Value {
        let id = self.next;
        self.next += 1;
        self.send
            .send(json!({"jsonrpc":"2.0","id":id,"method":method,"params":params}))
            .await
            .unwrap();
        let response = self.matching(|value| value["id"] == id).await;
        assert!(response.get("error").is_none(), "{response}");
        response["result"].clone()
    }
}
#[cfg(feature = "clipboard")]
#[tokio::test]
async fn embedded_clipboard_switch_and_events_use_public_sdk_resources() {
    tokio::task::LocalSet::new().run_until(async {
        let root=tempfile::tempdir().unwrap();let server=kd_server::start(kd_server::Config {data_dir:root.path().join("server"),http_listen:"127.0.0.1:0".parse().unwrap(), quic_listen: Some("127.0.0.1:0".parse().unwrap()),public_url:"http://127.0.0.1:0".into(),..Default::default()}).await.unwrap();let address=format!("http://{}",server.http_addr);
        let host_clip=Arc::new(TestClipboard::default());let viewer_clip=Arc::new(TestClipboard::default());
        let host=kd_sdk::KubeDesk::builder().server(&address).data_dir(root.path().join("host")).build().unwrap();let mut host=host.host(kd_sdk::HostOptions {id:Some("device-clipboard".into()),approval:kd_sdk::Approval::Auto,pattern:true,clipboard:Some(host_clip.clone()),..Default::default()}).await.unwrap();
        let (send,requests)=async_mpsc::channel(32);let (events,recv)=async_mpsc::channel(128);
        let serving=tokio::task::spawn_local(kd_sdk::embedding::serve_with_options(requests,events,kd_sdk::embedding::Options {pattern:true,clipboard:Some(viewer_clip.clone())}));let mut rpc=Rpc {send,recv,pending:VecDeque::new(),next:1};
        rpc.call("initialize",json!({"server":address,"data_dir":root.path().join("viewer")})).await;
        let connected=rpc.call("connect",json!({"peer_id":"device-clipboard","permissions":["chat","clipboard_read","clipboard_write"]})).await;let id=connected["session_id"].clone();
        rpc.call("session.clipboard.set_enabled",json!({"session_id":id,"enabled":true})).await;
        tokio::time::timeout(Duration::from_secs(5),async {while host_clip.watchers.lock().unwrap().is_empty() || viewer_clip.watchers.lock().unwrap().is_empty() {tokio::time::sleep(Duration::from_millis(10)).await;}}).await.unwrap();
        viewer_clip.external(vec![ClipboardContent::Text("from embedded controller".into())]);
        tokio::time::timeout(Duration::from_secs(5),async {while host_clip.read().unwrap().contents!=vec![ClipboardContent::Text("from embedded controller".into())] {tokio::time::sleep(Duration::from_millis(10)).await;}}).await.unwrap();
        host_clip.external(vec![ClipboardContent::Text("from SDK host".into())]);
        let event=rpc.matching(|value|value["method"]=="session.clipboard"&&value["params"]["received"]==true).await;assert_eq!(event["params"]["session_id"],id);
        assert_eq!(viewer_clip.read().unwrap().contents,vec![ClipboardContent::Text("from SDK host".into())]);
        rpc.call("session.clipboard.set_enabled",json!({"session_id":id,"enabled":false})).await;
        rpc.call("session.clipboard.set_enabled",json!({"session_id":id,"enabled":true})).await;
        host_clip.external(vec![ClipboardContent::Text("clipboard reopened".into())]);
        rpc.matching(|value|value["method"]=="session.clipboard"&&value["params"]["received"]==true).await;
        assert_eq!(viewer_clip.read().unwrap().contents,vec![ClipboardContent::Text("clipboard reopened".into())]);
        rpc.call("shutdown",json!({})).await;serving.await.unwrap();host.stop().await.unwrap();server.shutdown().await.unwrap();
    }).await;
}
