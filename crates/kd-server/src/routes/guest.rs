use std::sync::Arc;

use axum::{
    extract::{Path, State as AxumState, rejection::PathRejection},
    http::{HeaderMap, StatusCode, header},
    response::{Html, IntoResponse, Response},
};
use base64::{Engine, prelude::BASE64_STANDARD};

use crate::{
    State,
    api::{Result, integrations::guest_device},
};

const STYLE: &str = r#"
  :root {
    color-scheme: light dark;
    --bg: #f5f6f9; --surface: #ffffff; --surface-2: #f0f2f6;
    --line: #e2e5ec; --line-strong: #c9cfdb;
    --fg: #131722; --muted: #566074;
    --accent: #2f5bea; --accent-hover: #2349c8; --accent-fg: #ffffff; --accent-text: #2548c4;
    --warning: #94560a; --warning-soft: #fcefd6;
    --shadow: 0 12px 32px -12px rgb(16 24 40 / .18), 0 1px 3px rgb(16 24 40 / .06);
  }
  @media (prefers-color-scheme: dark) {
    :root {
      --bg: #0d1016; --surface: #151921; --surface-2: #1c212b;
      --line: #272d39; --line-strong: #3a4352;
      --fg: #e7eaf0; --muted: #a0a9b9;
      --accent: #4764e8; --accent-hover: #5b78f0; --accent-text: #8fa6ff;
      --warning: #e3a843; --warning-soft: #2c2210;
      --shadow: 0 16px 40px -12px rgb(0 0 0 / .6);
    }
  }
  * { box-sizing: border-box; }
  html { -webkit-text-size-adjust: 100%; }
  body {
    margin: 0; min-height: 100vh; min-height: 100dvh; padding: 1.5rem 1rem;
    display: grid; place-items: center;
    background: var(--bg); color: var(--fg);
    font: 15px/1.55 ui-sans-serif, system-ui, -apple-system, "Segoe UI", "PingFang SC",
      "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", "Helvetica Neue", Arial, sans-serif;
    -webkit-font-smoothing: antialiased;
  }
  main {
    width: 100%; max-width: 26rem; padding: 1.75rem 1.5rem 1.5rem;
    background: var(--surface); border: 1px solid var(--line); border-radius: 16px;
    box-shadow: var(--shadow);
  }
  .brand { display: flex; align-items: center; gap: .625rem; font-weight: 650; letter-spacing: .01em; }
  .brand svg { width: 32px; height: 32px; flex: none; }
  h1 { margin: 1.5rem 0 .5rem; font-size: 1.375rem; line-height: 1.3; font-weight: 650; }
  p { margin: 0; text-wrap: pretty; }
  .intro { color: var(--muted); }
  nav { display: flex; flex-direction: column; gap: .625rem; margin-top: 1.5rem; }
  .btn {
    display: flex; align-items: center; justify-content: center; gap: .5rem;
    min-height: 2.875rem; padding: 0 1rem; border: 1px solid var(--line-strong); border-radius: 10px;
    background: var(--surface); color: var(--fg); font-weight: 600; text-align: center; text-decoration: none;
    transition: background-color .12s, border-color .12s, transform .12s;
  }
  .btn svg { width: 18px; height: 18px; flex: none; }
  .btn:hover { border-color: var(--accent); background: var(--surface-2); }
  .btn:active { transform: scale(.985); }
  .btn.primary { background: var(--accent); border-color: var(--accent); color: var(--accent-fg); }
  .btn.primary:hover { background: var(--accent-hover); border-color: var(--accent-hover); }
  .btn.quiet { min-height: 2.5rem; border-color: transparent; background: transparent; color: var(--accent-text); font-weight: 550; }
  .btn.quiet:hover { background: var(--surface-2); border-color: transparent; }
  .btn:focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
  #install-hint {
    margin-top: 1rem; padding: .75rem .875rem; border-radius: 10px;
    background: var(--warning-soft); color: var(--warning); font-size: .875rem;
  }
  #install-hint[hidden] { display: none; }
  .note {
    display: flex; align-items: flex-start; gap: .5rem; margin-top: 1.5rem; padding-top: 1rem;
    border-top: 1px solid var(--line); color: var(--muted); font-size: .8125rem;
  }
  .note svg { width: 16px; height: 16px; flex: none; margin-top: 1px; }
  .state { display: flex; flex-direction: column; align-items: center; gap: .875rem; padding: 2rem 0 1.25rem; text-align: center; }
  .state .icon { display: grid; place-items: center; width: 52px; height: 52px; border-radius: 50%; background: var(--surface-2); color: var(--muted); }
  .state .icon svg { width: 26px; height: 26px; }
  .state p { max-width: 20rem; }
  @media (max-width: 22rem) { body { padding: 1rem .75rem; } main { padding: 1.5rem 1.125rem 1.25rem; } }
  @media (prefers-reduced-motion: reduce) { .btn { transition: none; } .btn:active { transform: none; } }
"#;

// The app icon as inline SVG, so the page needs no image request. It is the web favicon
// written by the icon generator, so a new icon means pasting that file here again
// (the test below fails when the two differ).
const MARK: &str = r##"<svg aria-hidden="true" focusable="false" viewBox="0 0 16 16" shape-rendering="crispEdges"><defs><linearGradient id="plate" x1="0%" y1="0%" x2="0%" y2="100%"><stop offset="0%" stop-color="#0a1f3d"/><stop offset="100%" stop-color="#145073"/></linearGradient></defs><rect width="16" height="16" rx="3.6" fill="url(#plate)"/><g fill="#35e8c4"><rect x="2" y="2" width="1" height="1"/><rect x="2" y="3" width="1" height="1"/><rect x="2" y="4" width="1" height="1"/><rect x="2" y="5" width="1" height="1"/><rect x="2" y="6" width="1" height="1"/><rect x="2" y="7" width="1" height="1"/><rect x="2" y="8" width="1" height="1"/><rect x="2" y="9" width="1" height="1"/></g><g fill="#3ed4de"><rect x="3" y="2" width="1" height="1"/><rect x="3" y="3" width="1" height="1"/><rect x="3" y="4" width="1" height="1"/><rect x="3" y="5" width="1" height="1"/><rect x="3" y="6" width="1" height="1"/><rect x="3" y="7" width="1" height="1"/><rect x="3" y="8" width="1" height="1"/><rect x="3" y="9" width="1" height="1"/></g><g fill="#48bff4"><rect x="5" y="3" width="1" height="1"/><rect x="4" y="4" width="2" height="1"/><rect x="4" y="5" width="2" height="1"/><rect x="4" y="6" width="2" height="1"/><rect x="5" y="7" width="1" height="1"/></g><g fill="#65aaff"><rect x="6" y="2" width="1" height="1"/><rect x="6" y="3" width="1" height="1"/><rect x="6" y="4" width="1" height="1"/><rect x="6" y="6" width="1" height="1"/><rect x="6" y="7" width="1" height="1"/><rect x="6" y="8" width="1" height="1"/></g><g fill="#8494ff"><rect x="7" y="2" width="1" height="1"/><rect x="7" y="3" width="1" height="1"/><rect x="7" y="7" width="1" height="1"/><rect x="7" y="8" width="1" height="1"/></g><g fill="#9a7dff"><rect x="8" y="2" width="1" height="1"/></g><g fill="#0a1f3d"><rect x="8" y="8" width="1" height="1"/><rect x="8" y="9" width="2" height="1"/><rect x="8" y="10" width="1" height="1"/><rect x="10" y="10" width="1" height="1"/><rect x="8" y="11" width="1" height="1"/><rect x="11" y="11" width="1" height="1"/><rect x="8" y="12" width="1" height="1"/><rect x="12" y="12" width="1" height="1"/><rect x="8" y="13" width="1" height="1"/><rect x="10" y="13" width="2" height="1"/></g><g fill="#ffffff"><rect x="9" y="10" width="1" height="1"/><rect x="9" y="11" width="2" height="1"/><rect x="9" y="12" width="3" height="1"/><rect x="9" y="13" width="1" height="1"/></g></svg>"##;
const ICON_APP: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><rect x="3" y="4" width="18" height="12" rx="2"/><path d="M8 20h8M12 16v4"/></svg>"#;
const ICON_WEB: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><circle cx="12" cy="12" r="9"/><path d="M3 12h18M12 3c2.5 2.7 3.8 5.7 3.8 9s-1.3 6.3-3.8 9c-2.5-2.7-3.8-5.7-3.8-9S9.5 5.7 12 3z"/></svg>"#;
const ICON_DOWNLOAD: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M12 4v11m0 0 4-4m-4 4-4-4M5 20h14"/></svg>"#;
const ICON_SHIELD: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M12 3 5 6v5c0 4.5 2.9 8.3 7 10 4.1-1.7 7-5.5 7-10V6l-7-3z"/><path d="m9 12 2 2 4-4"/></svg>"#;
const ICON_LINK_OFF: &str = r#"<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true" focusable="false"><path d="M9.5 14.5 14.5 9.500M10.5 6.500l1-1a4 4 0 0 1 5.7 5.700l-1 1M13.5 17.500l-1 1a4 4 0 0 1-5.7-5.700l1-1M4 4l16 16"/></svg>"#;

const OPEN_APP: &str = r#"
  const desktop = document.getElementById('desktop');
  const hint = document.getElementById('install-hint');
  let timer;
  desktop.addEventListener('click', () => {
    hint.hidden = true;
    clearTimeout(timer);
    timer = setTimeout(() => { if (!document.hidden) hint.hidden = false; }, 2400);
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) clearTimeout(timer);
  });
"#;

struct Copy {
    language: &'static str,
    title: &'static str,
    heading: &'static str,
    intro: &'static str,
    desktop: &'static str,
    web: &'static str,
    download: &'static str,
    hint: &'static str,
    note: &'static str,
    invalid: &'static str,
}

const EN: Copy = Copy {
    language: "en",
    title: "KubeDesk guest connection",
    heading: "Guest connection",
    intro: "Choose how to connect. The remote device must approve your request.",
    desktop: "Open in KubeDesk",
    web: "Connect in your browser",
    download: "Download KubeDesk",
    hint: "If KubeDesk didn’t open, install it and try again.",
    note: "This link works once and expires soon.",
    invalid: "This link is no longer valid. Ask the sender to create a new one.",
};

const ZH: Copy = Copy {
    language: "zh",
    title: "KubeDesk 访客连接",
    heading: "访客连接",
    intro: "请选择连接方式。连接需要被控端确认。",
    desktop: "用 KubeDesk 打开",
    web: "在浏览器里连接",
    download: "下载 KubeDesk",
    hint: "如果 KubeDesk 没有打开，请先安装再试。",
    note: "此链接只能使用一次，并且很快失效。",
    invalid: "链接已失效，请让对方重新生成",
};

fn copy(headers: &HeaderMap) -> &'static Copy {
    let mut best = (0.0, &EN);
    for value in headers.get_all(header::ACCEPT_LANGUAGE) {
        let Ok(value) = value.to_str() else { continue };
        for entry in value.split(',') {
            let (range, parameters) = entry.split_once(';').unwrap_or((entry, ""));
            let tag = range.trim().split('-').next().unwrap_or_default();
            let message = if tag.eq_ignore_ascii_case("zh") {
                &ZH
            } else if tag.eq_ignore_ascii_case("en") {
                &EN
            } else {
                continue;
            };
            let quality = if parameters.is_empty() {
                1.0
            } else {
                parameters
                    .trim()
                    .strip_prefix("q=")
                    .and_then(|q| q.parse::<f32>().ok())
                    .unwrap_or(0.0)
            };
            if quality > best.0 && quality <= 1.0 {
                best = (quality, message);
            }
        }
    }
    best.1
}

fn attribute(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

pub(super) async fn landing(
    AxumState(state): AxumState<Arc<State>>,
    path: std::result::Result<Path<String>, PathRejection>,
    headers: HeaderMap,
) -> Result<Response> {
    let messages = copy(&headers);
    let (status, content) = render(&state, path, messages).await?;
    let lang = messages.language;
    let title = messages.title;
    let html = Html(format!(
        r#"<!doctype html><html lang="{lang}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="color-scheme" content="light dark">
<title>{title}</title><style>{STYLE}</style></head><body><main>
<div class="brand">{MARK}<span>KubeDesk</span></div>
{content}</main></body></html>"#,
    ));
    let digest = ring::digest::digest(&ring::digest::SHA256, OPEN_APP.as_bytes());
    let hash = BASE64_STANDARD.encode(digest.as_ref());
    let policy = format!(
        "default-src 'none'; script-src 'sha256-{hash}'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'; form-action 'none'"
    );
    Ok((
        status,
        [
            (header::CONTENT_LANGUAGE, lang),
            (header::VARY, "Accept-Language"),
            (header::CONTENT_SECURITY_POLICY, policy.as_str()),
        ],
        html,
    )
        .into_response())
}

async fn render(
    state: &State,
    path: std::result::Result<Path<String>, PathRejection>,
    messages: &Copy,
) -> Result<(StatusCode, String)> {
    let invalid = || {
        (
            StatusCode::NOT_FOUND,
            format!(
                r#"<div class="state"><span class="icon">{ICON_LINK_OFF}</span><p>{}</p></div>"#,
                messages.invalid
            ),
        )
    };
    let Ok(Path(code)) = path else {
        return Ok(invalid());
    };
    let Some(device) = guest_device(state, &code).await? else {
        return Ok(invalid());
    };

    let origin = state.public_origin().await?;
    let mut desktop = reqwest::Url::parse("kubedesk://guest").expect("static URL");
    desktop
        .query_pairs_mut()
        .append_pair("server", &origin)
        .append_pair("id", &device)
        .append_pair("code", &code);
    let desktop = attribute(desktop.as_str());
    let download = state
        .config
        .guest_download_url
        .as_deref()
        .filter(|url| !url.is_empty())
        .map(|url| {
            format!(
                r#"<a class="btn quiet" href="{}">{ICON_DOWNLOAD}{}</a>"#,
                attribute(url),
                messages.download
            )
        })
        .unwrap_or_default();
    Ok((
        StatusCode::OK,
        format!(
            r#"<h1>{heading}</h1><p class="intro">{intro}</p><nav>
<a class="btn primary" id="desktop" href="{desktop}">{ICON_APP}{open}</a>
<a class="btn" href="/web/?guest={code}">{ICON_WEB}{web}</a>{download}</nav>
<p id="install-hint" role="status" hidden>{hint}</p>
<p class="note">{ICON_SHIELD}<span>{note}</span></p><script>{OPEN_APP}</script>"#,
            heading = messages.heading,
            intro = messages.intro,
            note = messages.note,
            open = messages.desktop,
            web = messages.web,
            hint = messages.hint,
        ),
    ))
}

#[cfg(test)]
mod tests {
    use super::MARK;

    #[test]
    fn mark_is_the_generated_web_icon() {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../apps/web-client/public/favicon.svg"
        );
        let icon = std::fs::read_to_string(path).expect("the generated favicon");
        let inline = icon
            .replacen(
                r#"<svg xmlns="http://www.w3.org/2000/svg""#,
                r#"<svg aria-hidden="true" focusable="false""#,
                1,
            )
            .replace('\n', "");
        assert_eq!(MARK, inline);
    }

    #[test]
    fn mark_is_a_decorative_pixel_icon_that_needs_no_requests() {
        assert!(
            MARK.starts_with(r#"<svg aria-hidden="true" focusable="false" viewBox="0 0 16 16""#)
        );
        assert!(MARK.contains(r#"shape-rendering="crispEdges""#));
        // The plate fades from the top colour to the bottom colour of the app icon.
        assert!(MARK.contains(r##"stop-color="#0a1f3d""##));
        assert!(MARK.contains(r##"stop-color="#145073""##));
        assert!(!MARK.contains("2f5bea"), "the old blue mark is gone");
        // The page's policy allows no images, fonts or scripts apart from its own.
        for external in [
            "href=", "src=", "<image", "<style", "<script", "@import", "url(http",
        ] {
            assert!(!MARK.contains(external), "{external}");
        }
        assert_eq!(MARK.matches("<svg").count(), 1);
        assert_eq!(MARK.matches("</svg>").count(), 1);
    }
}
