use crate::{refresh, App, Screen, View};
use std::thread;
use tauri::{AppHandle, LogicalSize, Manager, WebviewWindow, WebviewWindowBuilder};

pub fn id(label: &str) -> Option<u64> {
    label.strip_prefix("panel-")?.parse().ok()
}

fn label(id: u64) -> String {
    format!("panel-{id}")
}

pub fn get(app: &AppHandle, id: u64) -> Option<WebviewWindow> {
    app.get_webview_window(&label(id))
}

fn destroy(window: &WebviewWindow) {
    let _ = window.hide();
    let _ = window.destroy();
}

pub fn apply(app: &AppHandle, screen: &Screen) {
    for (name, window) in app.webview_windows() {
        if id(&name).is_some_and(|id| Some(id) != screen.panel_id) {
            destroy(&window);
        }
    }
    let Some(id) = screen.panel_id else { return };
    if screen.view == View::Break {
        // A preview keeps the open editor and its unsaved changes.
        if let Some(window) = get(app, id) {
            let _ = window.hide();
        }
    } else if let Some(window) = get(app, id) {
        show(&window, screen.view, screen.running, screen.config.hide_when_sharing);
    } else {
        open(app, id);
    }
}

fn active(app: &AppHandle, id: u64) -> bool {
    app.state::<App>().state.lock().unwrap().panel_id == Some(id)
}

fn open(app: &AppHandle, id: u64) {
    let app = app.clone();
    // Creating a Windows WebView2 window from a synchronous UI callback can deadlock.
    thread::spawn(move || {
        if !active(&app, id) {
            return;
        }
        let mut config = app.config().app.windows[0].clone();
        config.label = label(id);
        match WebviewWindowBuilder::from_config(&app, &config).and_then(|builder| builder.build()) {
            Ok(window) => {
                if !active(&app, id) {
                    destroy(&window);
                }
            }
            Err(_) => {
                let handle = app.clone();
                let _ = app.run_on_main_thread(move || window_failed(&handle, id));
            }
        }
    });
}

fn window_failed(app: &AppHandle, id: u64) {
    let shared = app.state::<App>();
    {
        let mut state = shared.state.lock().unwrap();
        if state.panel_id != Some(id) {
            return;
        }
        if state.due.is_none() {
            drop(state);
            app.exit(1);
            return;
        }
        if state.view == View::Warning {
            state.skip_or_complete(false);
        } else {
            state.view = View::Tray;
        }
        state.notice = "无法打开窗口，可从托盘重新打开设置。".into();
    }
    refresh(app);
}

#[tauri::command]
pub fn panel_ready(window: WebviewWindow) {
    let Some(id) = id(window.label()) else { return };
    let shared = window.state::<App>();
    let (current, view, running, protect) = {
        let state = shared.state.lock().unwrap();
        (state.panel_id, state.view, state.due.is_some(), state.config.hide_when_sharing)
    };
    if current != Some(id) {
        destroy(&window);
    } else if matches!(view, View::Settings | View::Warning) {
        show(&window, view, running, protect);
    }
}

fn show(window: &WebviewWindow, view: View, running: bool, protect: bool) {
    let warning = view == View::Warning;
    let _ = window.set_content_protected(warning && protect);
    let _ = window.set_skip_taskbar(warning || running);
    let _ = window.set_always_on_top(warning);
    let (width, height) = if warning { (560.0_f64, 390.0_f64) } else { (1040.0, 760.0) };
    let size = window.current_monitor().ok().flatten().map(|monitor| {
        let scale = monitor.scale_factor();
        (width.min(monitor.size().width as f64 / scale - 30.0), height.min(monitor.size().height as f64 / scale - 68.0))
    }).unwrap_or((width, height));
    let _ = window.set_size(LogicalSize::new(size.0.max(360.0), size.1.max(280.0)));
    let _ = window.center();
    let _ = window.show();
    let _ = window.set_focus();
}
