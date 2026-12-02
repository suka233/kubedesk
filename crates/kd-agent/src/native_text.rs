pub(crate) const APPROVAL_DELAY_SECS: u64 = 5;

#[derive(Clone, Copy)]
pub(crate) struct Language(pub bool);
impl Language {
    pub fn current() -> Self {
        #[cfg(windows)]
        {
            #[link(name = "kernel32")]
            unsafe extern "system" {
                fn GetUserDefaultUILanguage() -> u16;
            }
            // SAFETY: Called in the console user's UI process; no pointer parameters.
            Self(unsafe { GetUserDefaultUILanguage() } & 0x03ff == 4)
        }
        #[cfg(target_os = "macos")]
        {
            use std::ffi::c_void;
            #[link(name = "CoreFoundation", kind = "framework")]
            unsafe extern "C" {
                fn CFLocaleCopyPreferredLanguages() -> *const c_void;
                fn CFArrayGetCount(array: *const c_void) -> isize;
                fn CFArrayGetValueAtIndex(array: *const c_void, index: isize) -> *const c_void;
                fn CFStringGetCString(
                    value: *const c_void,
                    buffer: *mut u8,
                    size: isize,
                    encoding: u32,
                ) -> u8;
                fn CFRelease(value: *const c_void);
            }
            // SAFETY: The owned language array retains its borrowed first string until release.
            unsafe {
                let array = CFLocaleCopyPreferredLanguages();
                if array.is_null() {
                    return Self(false);
                }
                let mut bytes = [0u8; 128];
                let chinese = CFArrayGetCount(array) > 0
                    && CFStringGetCString(
                        CFArrayGetValueAtIndex(array, 0),
                        bytes.as_mut_ptr(),
                        bytes.len() as isize,
                        0x08000100,
                    ) != 0
                    && bytes.starts_with(b"zh");
                CFRelease(array);
                Self(chinese)
            }
        }
        #[cfg(not(any(windows, target_os = "macos")))]
        Self(false)
    }
    pub fn text(self, en: &'static str, zh: &'static str) -> &'static str {
        if self.0 { zh } else { en }
    }
    pub fn disconnect(self) -> &'static str {
        self.text("Disconnect", "断开连接")
    }
    pub fn allow(self) -> &'static str {
        self.text("Allow", "允许")
    }
    pub fn deny(self) -> &'static str {
        self.text("Deny", "拒绝")
    }
    fn scam_warning(self) -> &'static str {
        self.text(
            "Scam warning: this device has never connected to your computer before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Deny.",
            "防诈骗提醒：这是一台从没连过你电脑的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点\"拒绝\"。",
        )
    }
    /// Returns whether first-contact approval is enabled and the current button label.
    pub fn approval_button(self, elapsed_secs: u64) -> (bool, String) {
        let seconds = APPROVAL_DELAY_SECS.saturating_sub(elapsed_secs);
        let allow = self.allow();
        match seconds {
            0 => (true, allow.to_owned()),
            _ if self.0 => (false, format!("{allow}（{seconds}）")),
            _ => (false, format!("{allow} ({seconds})")),
        }
    }
    pub fn permission(self, value: &str) -> &'static str {
        match value.trim_start_matches("PERMISSION_") {
            "VIEW" => self.text("View screen", "查看屏幕"),
            "INPUT" => self.text("Keyboard and mouse", "键盘和鼠标"),
            "CLIPBOARD_READ" | "CLIPBOARD READ" => self.text("Read clipboard", "读取剪贴板"),
            "CLIPBOARD_WRITE" | "CLIPBOARD WRITE" => self.text("Write clipboard", "写入剪贴板"),
            "FILE_READ" | "FILE READ" => self.text("Read files", "读取文件"),
            "FILE_WRITE" | "FILE WRITE" => self.text("Write files", "写入文件"),
            "TERMINAL" => self.text("Terminal", "终端"),
            "TUNNEL" => self.text("Port forwarding", "端口转发"),
            "CHAT" => self.text("Chat", "聊天"),
            "AUDIO" => self.text("System audio", "系统声音"),
            "RESTART" => self.text("Power and restart", "电源与重启"),
            "PRIVACY" => self.text("Privacy mode", "隐私模式"),
            "AGENT" => self.text("Automation", "自动化操作"),
            _ => self.text("Other access", "其他权限"),
        }
    }
    pub fn approval(
        self,
        (name, id): (&str, &str),
        fingerprint: &str,
        sas: &str,
        permissions: &[String],
        online: &[String],
        first_contact: bool,
    ) -> String {
        let permissions = permissions
            .iter()
            .map(|value| self.permission(value))
            .collect::<Vec<_>>()
            .join("\n");
        let mut text = if self.0 {
            format!(
                "是否允许远程控制？\n\n控制方：{name} ({id})\n身份指纹：{fingerprint}\n验证码：{sas}\n\n请求权限：\n{permissions}"
            )
        } else {
            format!(
                "Allow remote control?\n\nController: {name} ({id})\nIdentity: {fingerprint}\nVerification code: {sas}\n\nRequested permissions:\n{permissions}"
            )
        };
        if !online.is_empty() {
            let names = online.join(if self.0 { "、" } else { ", " });
            text.push_str(&if self.0 {
                format!("\n\n已有 {names} 在控制这台电脑。正在操作的人停手后，新连上的人才能接手。")
            } else {
                format!("\n\nAlready controlling this computer: {names}. A new controller can take over once the current operator pauses.")
            });
        }
        if first_contact {
            format!("{}\n\n{text}", self.scam_warning())
        } else {
            text
        }
    }
    pub fn active(
        self,
        active: usize,
        agents: usize,
        paused: usize,
        controllers: &[(String, String)],
    ) -> String {
        let mut lines = vec![if self.0 {
            format!("远程控制中（{active}）")
        } else {
            format!("Remote control active ({active})")
        }];
        if agents > 0 || paused > 0 {
            lines.push(if self.0 {
                format!("自动化会话（{agents}），已暂停（{paused}）")
            } else {
                format!("Agent sessions ({agents}); paused ({paused})")
            });
        }
        lines.extend(
            controllers
                .iter()
                .map(|(name, id)| format!("{name} ({id})")),
        );
        lines.join("\n")
    }
    pub fn agent(self, method: &str, params: &serde_json::Value) -> String {
        if self.0 {
            format!("是否仅允许此次自动化操作？\n\n操作：{method}\n参数：{params}")
        } else {
            format!("Allow this agent action once?\n\nMethod: {method}\nArguments: {params}")
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn native_copy_names_permissions_and_controller_in_both_languages() {
        for chinese in [true, false] {
            let language = Language(chinese);
            let text = language.approval(
                ("Controller", "example-id"),
                "fingerprint",
                "123456",
                &["VIEW".into(), "INPUT".into()],
                &[],
                false,
            );
            assert!(text.contains("Controller (example-id)"));
            assert!(!text.contains("Ada"));
            let shared = language.approval(
                ("Controller", "example-id"),
                "fingerprint",
                "123456",
                &["VIEW".into()],
                &["Ada".into(), "Lin".into()],
                false,
            );
            assert!(shared.contains(if chinese { "Ada、Lin" } else { "Ada, Lin" }));
            assert!(text.contains(language.permission("VIEW")));
            assert!(text.contains(language.permission("INPUT")));
            assert!(!text.contains("VIEW"));
            assert!(!text.contains("INPUT"));
            let active = language.active(1, 0, 0, &[("Controller".into(), "example-id".into())]);
            assert!(active.contains("Controller (example-id)"));
            assert_eq!(
                active.lines().count(),
                2,
                "no agent line without agent sessions"
            );
            assert_eq!(
                language
                    .active(1, 1, 0, &[("Controller".into(), "example-id".into())])
                    .lines()
                    .count(),
                3
            );
            assert!(
                !language
                    .agent("example", &serde_json::Value::Null)
                    .is_empty()
            );
            assert!(!language.disconnect().is_empty());
            assert!(!language.allow().is_empty());
            assert!(!language.deny().is_empty());
        }
        let _ = Language::current();
    }

    #[test]
    fn first_contact_prepends_the_localized_scam_warning() {
        for (language, warning) in [
            (
                Language(false),
                "Scam warning: this device has never connected to your computer before. If someone claiming to be support staff, police, a bank or a platform asked you to install remote access software and read out your ID and password, this is almost certainly a scam. If you do not know them, choose Deny.",
            ),
            (
                Language(true),
                "防诈骗提醒：这是一台从没连过你电脑的设备。如果有人自称客服、警察、银行或平台工作人员，让你安装远程软件并报出 ID 和密码，这几乎一定是诈骗。不认识对方，请点\"拒绝\"。",
            ),
        ] {
            let approval = |first_contact| {
                language.approval(
                    ("Controller", "example-id"),
                    "fingerprint",
                    "123456",
                    &["VIEW".into()],
                    &["Ada".into()],
                    first_contact,
                )
            };
            let regular = approval(false);
            assert!(!regular.contains(warning));
            assert_eq!(approval(true), format!("{warning}\n\n{regular}"));
        }
    }

    #[test]
    fn approval_button_enables_at_five_seconds() {
        for (language, labels) in [
            (
                Language(false),
                [
                    "Allow (5)",
                    "Allow (4)",
                    "Allow (3)",
                    "Allow (2)",
                    "Allow (1)",
                    "Allow",
                ],
            ),
            (
                Language(true),
                [
                    "允许（5）",
                    "允许（4）",
                    "允许（3）",
                    "允许（2）",
                    "允许（1）",
                    "允许",
                ],
            ),
        ] {
            for (elapsed, label) in labels.into_iter().enumerate() {
                assert_eq!(
                    language.approval_button(elapsed as u64),
                    (elapsed == 5, label.to_owned())
                );
            }
            assert_eq!(
                language.approval_button(u64::MAX),
                (true, labels[5].to_owned())
            );
        }
    }
}
