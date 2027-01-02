//! Agent Rules Manager desktop: a thin Tauri v2 client of the Agent Rules Manager engine.

mod devcentr;
mod engine;
mod themes;
mod widget;

use std::path::Path;
use std::time::Duration;

use serde_json::{json, Value};
use tauri::Manager;
use tauri_plugin_opener::OpenerExt;

pub(crate) const CLIENT: &str = "agent-rules-desktop";

pub(crate) fn port() -> u16 {
    std::env::var("AGENT_RULES_HTTP_PORT")
        .or_else(|_| std::env::var("RULESD_PORT"))
        .ok()
        .and_then(|v| v.parse().ok())
        .filter(|p| *p != 0)
        .unwrap_or(17355)
}

pub(crate) fn base() -> String {
    format!("http://127.0.0.1:{}", port())
}

pub(crate) fn agent(read_timeout: Duration) -> ureq::Agent {
    ureq::AgentBuilder::new()
        .timeout_connect(Duration::from_millis(1500))
        .timeout_read(read_timeout)
        .build()
}

fn api_blocking(method: &str, path: &str, body: Option<Value>) -> Result<Value, String> {
    if !path.starts_with("/v1/") {
        return Err("API paths start with /v1/".into());
    }
    let url = format!("{}{}", base(), path);
    let req = agent(Duration::from_secs(60))
        .request(method, &url)
        .set("X-Agent-Rules-Client", CLIENT);
    let res = match method {
        "POST" => req
            .set("Content-Type", "application/json")
            .send_string(&body.unwrap_or_else(|| json!({})).to_string()),
        "GET" => req.call(),
        _ => return Err(format!("unsupported method {method}")),
    };
    match res {
        Ok(r) => r.into_json::<Value>().map_err(|e| format!("bad engine response: {e}")),
        Err(ureq::Error::Status(code, r)) => {
            let v: Value = r.into_json().unwrap_or(Value::Null);
            Err(v
                .pointer("/error/message")
                .and_then(|m| m.as_str())
                .map(String::from)
                .unwrap_or_else(|| format!("engine answered HTTP {code}")))
        }
        Err(e) => Err(format!("The Agent Rules Manager engine is not reachable ({e}).")),
    }
}

#[tauri::command]
async fn api(method: String, path: String, body: Option<Value>) -> Result<Value, String> {
    tauri::async_runtime::spawn_blocking(move || api_blocking(&method, &path, body))
        .await
        .map_err(|e| e.to_string())?
}

fn is_web_url(u: &str) -> bool {
    let l = u.to_ascii_lowercase();
    l.starts_with("http://") || l.starts_with("https://")
}

#[tauri::command]
fn open_url(app: tauri::AppHandle, url: String) -> Result<(), String> {
    if !is_web_url(&url) {
        return Err(format!("not a web address: {url}"));
    }
    app.opener().open_url(url, None::<&str>).map_err(|e| e.to_string())
}

#[tauri::command]
fn open_path(app: tauri::AppHandle, path: String) -> Result<(), String> {
    if path.is_empty() || !Path::new(&path).exists() {
        return Err(format!("{path} does not exist (yet)"));
    }
    app.opener().open_path(path, None::<&str>).map_err(|e| e.to_string())
}

#[tauri::command]
fn reveal_path(app: tauri::AppHandle, path: String) -> Result<(), String> {
    if path.is_empty() || !Path::new(&path).exists() {
        return Err(format!("{path} does not exist (yet)"));
    }
    app.opener().reveal_item_in_dir(path).map_err(|e| e.to_string())
}

#[tauri::command]
fn read_text_preview(path: String) -> Result<String, String> {
    if path.is_empty() {
        return Err("empty path".into());
    }
    let p = Path::new(&path);
    if !p.is_file() {
        return Err(format!("{path} is not a file"));
    }
    let bytes = std::fs::read(p).map_err(|e| e.to_string())?;
    let limit = 256 * 1024;
    if bytes.len() > limit {
        let mut s = String::from_utf8_lossy(&bytes[..limit]).into_owned();
        s.push_str("\n\n... (truncated at 256 KB)");
        Ok(s)
    } else {
        Ok(String::from_utf8_lossy(&bytes).into_owned())
    }
}

fn set_window_icon(window: &tauri::WebviewWindow, icon: tauri::image::Image<'_>) -> Result<(), String> {
    window.set_icon(icon).map_err(|e| e.to_string())
}

#[tauri::command]
fn set_zoom(window: tauri::WebviewWindow, scale: f64) -> Result<(), String> {
    if !scale.is_finite() {
        return Err("invalid zoom scale".into());
    }
    window.set_zoom(scale.clamp(0.5, 2.0)).map_err(|e| e.to_string())
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let background = std::env::args().any(|a| a == "--background");
    widget::set_started_in_background(background);
    let Some(wake_handle) = widget::acquire_single_instance(background) else {
        return;
    };

    tauri::Builder::default()
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_dialog::init())
        .setup(move |app| {
            engine::start_event_relay(app.handle().clone());
            widget::start_wake_listener(app.handle().clone(), wake_handle);
            if let Some(w) = app.get_webview_window("main") {
                let _ = w.set_title("Agent Rules Manager");
                if let Some(icon) = app.default_window_icon() {
                    let _ = set_window_icon(&w, icon.clone());
                }
                if background {
                    let _ = w.set_skip_taskbar(true);
                    let _ = w.hide();
                }
            }
            app_essentials::tauri_commands::setup_app_essentials(
                app.handle(),
                app_essentials::AppEssentialsConfig {
                    app_id: "agent-rules-manager".to_string(),
                    app_name: "Agent Rules Manager".to_string(),
                    version: env!("CARGO_PKG_VERSION").to_string(),
                    build_id: option_env!("ARM_BUILD_ID").map(str::to_string),
                    commit_sha: option_env!("ARM_COMMIT_SHA").map(str::to_string),
                    repo_slug: "dev-centr/agent-rules-manager".to_string(),
                    feed_url: None,
                    toolkit: "Tauri v2 / SolidJS 2".to_string(),
                    winget_id: Some("DevCentr.AgentRulesManager".to_string()),
                    ms_store_url: None,
                    homebrew_cask: Some("agent-rules-manager".to_string()),
                    logs_dir: None,
                    config_dir: None,
                    data_dir: None,
                    executable_path: None,
                    daemon_status_provider: Some(std::sync::Arc::new(|| {
                        let addr = std::net::SocketAddr::from(([127, 0, 0, 1], port()));
                        if std::net::TcpStream::connect_timeout(&addr, Duration::from_millis(150)).is_ok() {
                            format!("listening on 127.0.0.1:{}", port())
                        } else {
                            "stopped".to_string()
                        }
                    })),
                    extra_fields_provider: None,
                    on_before_apply_update: Some(std::sync::Arc::new(|| {
                        let _ = api_blocking("POST", "/v1/engine/shutdown", None);
                    })),
                    on_request_quit: None,
                    quiet_installer_args: vec![],
                    relaunch_after_install: true,
                    ..Default::default()
                },
            );
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            api,
            open_url,
            open_path,
            reveal_path,
            read_text_preview,
            set_zoom,
            engine::ensure_engine,
            devcentr::devcentr_status,
            devcentr::open_in_devcentr,
            devcentr::install_devcentr,
            widget::started_in_background,
            widget::autostart_status,
            widget::set_autostart,
            widget::quit_app,
            themes::save_theme_file,
            themes::open_theme_file,
            themes::publish_theme_discussion,
            app_essentials::tauri_commands::app_essentials_get_snapshot,
            app_essentials::tauri_commands::app_essentials_check_for_updates,
            app_essentials::tauri_commands::app_essentials_install_update,
            app_essentials::tauri_commands::app_essentials_set_auto_check,
            app_essentials::tauri_commands::app_essentials_set_verbose_logging,
            app_essentials::tauri_commands::app_essentials_copy_debug_info,
            app_essentials::tauri_commands::app_essentials_export_debug_dump,
            app_essentials::tauri_commands::app_essentials_open_log_file,
            app_essentials::tauri_commands::app_essentials_open_logs_folder,
            app_essentials::tauri_commands::app_essentials_read_log_tail,
            app_essentials::tauri_commands::app_essentials_log_client_event,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Agent Rules Manager");
}
