use crate::{finish_break, App, APP};
use std::thread;
use tauri::{
    AppHandle, Manager, Monitor, PhysicalPosition, PhysicalSize, WebviewUrl, WebviewWindow,
    WebviewWindowBuilder,
};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Bounds {
    position: PhysicalPosition<i32>,
    size: PhysicalSize<u32>,
}

impl From<&Monitor> for Bounds {
    fn from(monitor: &Monitor) -> Self {
        Self {
            position: *monitor.position(),
            size: *monitor.size(),
        }
    }
}

pub fn displays(main: &WebviewWindow) -> Vec<Option<Bounds>> {
    let primary = main.primary_monitor().ok().flatten().as_ref().map(Bounds::from);
    let mut displays: Vec<_> = primary.into_iter().map(Some).collect();
    for monitor in main.available_monitors().unwrap_or_default() {
        let bounds = Some(Bounds::from(&monitor));
        if !displays.contains(&bounds) {
            displays.push(bounds);
        }
    }
    if displays.is_empty() {
        displays.push(main.current_monitor().ok().flatten().as_ref().map(Bounds::from));
    }
    displays
}

fn label(id: u64, index: usize) -> String {
    format!("break-{id}-{index}")
}

pub fn slot(label: &str) -> Option<(u64, usize)> {
    let (id, index) = label.strip_prefix("break-")?.split_once('-')?;
    Some((id.parse().ok()?, index.parse().ok()?))
}

fn active(app: &AppHandle, id: u64) -> bool {
    let shared = app.state::<App>();
    let state = shared.state.lock().unwrap();
    state.rest.as_ref().is_some_and(|rest| rest.id == id)
}

pub fn open(app: &AppHandle, id: u64, count: usize) {
    let app = app.clone();
    // WebView2 window creation must not block a synchronous command on Windows.
    thread::spawn(move || {
        let mut created = false;
        for index in 0..count {
            if !active(&app, id) {
                return;
            }
            let Ok(window) = WebviewWindowBuilder::new(&app, label(id, index), WebviewUrl::App("index.html".into()))
                .title(format!("{APP} · 休息"))
                .visible(false)
                .decorations(false)
                .shadow(false)
                .resizable(false)
                .skip_taskbar(true)
                .focused(false)
                .always_on_top(true)
                .build()
            else {
                continue;
            };
            if !active(&app, id) {
                let _ = window.destroy();
                return;
            }
            created = true;
        }
        if !created {
            let handle = app.clone();
            let _ = app.run_on_main_thread(move || finish_break(&handle, id));
        }
    });
}

#[tauri::command]
pub fn break_ready(window: WebviewWindow, id: u64) {
    let Some((window_id, index)) = slot(window.label()) else { return };
    if window_id != id {
        return;
    }
    let shared = window.state::<App>();
    let display = {
        let state = shared.state.lock().unwrap();
        state.rest.as_ref().filter(|rest| rest.id == id).and_then(|rest| {
            rest.displays.get(index).map(|&bounds| (bounds, rest.config.hide_when_sharing))
        })
    };
    let Some((bounds, protect)) = display else {
        let _ = window.destroy();
        return;
    };
    if let Some(bounds) = bounds {
        // Monitor origins can be negative. Both values are in physical pixels.
        let _ = window.set_position(bounds.position);
        let _ = window.set_size(bounds.size);
    } else {
        let _ = window.set_fullscreen(true);
    }
    let _ = window.set_content_protected(protect);
    let _ = window.show();
    if index == 0 {
        let _ = window.set_focus();
    }
}

pub fn close(app: &AppHandle) {
    for (label, window) in app.webview_windows() {
        if slot(&label).is_some() {
            let _ = window.hide();
            let _ = window.destroy();
        }
    }
}
