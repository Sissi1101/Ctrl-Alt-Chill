#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod break_windows;
mod config;
mod countdown;
mod runtime;

use chrono::{Duration as CalendarDuration, NaiveDateTime};
use config::{format_due, now, Config};
use countdown::{round_seconds_up, Countdown};
use rand::seq::SliceRandom;
use runtime::{read_reply, Phrase, Runtime};
use serde::{Deserialize, Serialize};
use std::{
    fs, io,
    path::{Path, PathBuf},
    process::Command,
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};
use tauri::{
    menu::{Menu, MenuItem, PredefinedMenuItem},
    tray::{TrayIconBuilder, TrayIconEvent},
    AppHandle, Emitter, LogicalSize, Manager, WindowEvent,
};
use windows_sys::Win32::{
    System::SystemInformation::GetTickCount,
    UI::Input::KeyboardAndMouse::{GetLastInputInfo, LASTINPUTINFO},
};

const APP: &str = "MY Reminder";
const TRAY: &str = "reminder-tray";
const MOTTO: &str = "工作是老板的，身体是自己的。";

#[derive(Clone, Copy, Debug, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
enum View {
    Settings,
    Tray,
    Warning,
    Break,
}

#[derive(Clone, Copy, PartialEq, Deserialize, Serialize)]
enum CameraState {
    Starting,
    FrameBody,
    SitStill,
    StandUp,
    HoldStanding,
    Rising,
    Confirmed,
    Seated,
    Unavailable,
    Blocked,
    TimedOut,
}

impl CameraState {
    fn stopped(self) -> bool {
        matches!(self, Self::Unavailable | Self::Blocked | Self::TimedOut)
    }
}

struct Break {
    id: u64,
    config: Config,
    preview: bool,
    quote: Phrase,
    tips: Vec<Phrase>,
    tip_index: usize,
    next_tip: Option<Instant>,
    wallpaper: Option<PathBuf>,
    video: Option<PathBuf>,
    muted: bool,
    camera: Option<CameraState>,
    confirmed: bool,
    skipped_camera: bool,
    countdown: Countdown,
    seconds: u64,
    displays: Vec<Option<break_windows::Bounds>>,
}

struct State {
    config: Config,
    view: View,
    layout: Option<View>,
    due: Option<NaiveDateTime>,
    snoozed: u32,
    warning_until: Option<Instant>,
    warning_id: u64,
    serial: u64,
    quote: Phrase,
    previous_quote: String,
    previous_tip: String,
    rest: Option<Break>,
    camera_supported: bool,
    autostart: bool,
    notice: String,
}

struct App {
    home: PathBuf,
    runtime: Runtime,
    state: Mutex<State>,
    due_label: MenuItem<tauri::Wry>,
}

#[derive(Serialize)]
struct Screen {
    view: View,
    config: Config,
    running: bool,
    due: String,
    notice: String,
    autostart: bool,
    camera_supported: bool,
    seconds: Option<u64>,
    total: u64,
    snoozed: u32,
    quote: Phrase,
    tip: Phrase,
    wallpaper: Option<String>,
    video: Option<String>,
    muted: bool,
    camera: Option<CameraState>,
    waiting: bool,
    paused: bool,
    confirmed: bool,
    skipped_camera: bool,
    preview: bool,
    desk: bool,
    break_id: Option<u64>,
}

impl State {
    fn new_id(&mut self) -> u64 {
        self.serial += 1;
        self.serial
    }

    fn fresh_quote(&mut self, config: &Config) -> Phrase {
        let pool: Vec<_> = config.quotes.iter().filter(|line| **line != self.previous_quote).collect();
        let text = pool.choose(&mut rand::thread_rng())
            .map_or_else(|| config.quotes.first().cloned().unwrap_or_else(|| MOTTO.into()), |line| (*line).clone());
        self.previous_quote = text.clone();
        Phrase::local(text)
    }

    fn skip_or_complete(&mut self, rest: bool) {
        self.snoozed = 0;
        let from = now() + CalendarDuration::minutes(if rest { 30 } else { 0 });
        self.due = self.due.map(|_| self.config.next_due(from));
        self.warning_until = None;
        self.view = View::Tray;
    }

    fn advance_tip(&mut self) {
        if let Some(rest) = self.rest.as_mut() {
            if rest.video.is_none() && !rest.tips.is_empty() {
                rest.tip_index = (rest.tip_index + 1) % rest.tips.len();
                self.previous_tip = rest.tips[rest.tip_index].text.clone();
                rest.next_tip = Some(Instant::now() + Duration::from_secs(20));
            }
        }
    }
}

fn seconds_left(deadline: Instant) -> u64 {
    round_seconds_up(deadline.saturating_duration_since(Instant::now()))
}

fn display(state: &State) -> Screen {
    let rest = state.rest.as_ref();
    Screen {
        view: state.view,
        config: state.config.clone(),
        running: state.due.is_some(),
        due: format_due(state.due),
        notice: state.notice.clone(),
        autostart: state.autostart,
        camera_supported: state.camera_supported,
        seconds: if state.view == View::Warning {
            state.warning_until.map(seconds_left)
        } else {
            rest.and_then(|rest| rest.countdown.seconds_left(Instant::now()))
        },
        total: rest.map_or(state.config.warn_seconds as u64, |rest| rest.seconds),
        snoozed: state.snoozed,
        quote: rest.map_or_else(|| state.quote.clone(), |rest| rest.quote.clone()),
        tip: rest.and_then(|rest| rest.tips.get(rest.tip_index).cloned()).unwrap_or_default(),
        wallpaper: rest.and_then(|rest| rest.wallpaper.as_ref().map(path_text)),
        video: rest.and_then(|rest| rest.video.as_ref().map(path_text)),
        muted: rest.is_none_or(|rest| rest.muted),
        camera: rest.and_then(|rest| rest.camera),
        waiting: rest.is_some_and(|rest| matches!(rest.countdown, Countdown::Waiting)),
        paused: rest.is_some_and(|rest| matches!(rest.countdown, Countdown::Paused(_))),
        confirmed: rest.is_some_and(|rest| rest.confirmed),
        skipped_camera: rest.is_some_and(|rest| rest.skipped_camera),
        preview: rest.is_some_and(|rest| rest.preview),
        desk: rest.is_none_or(|rest| rest.config.stand_mode != "FullBody"),
        break_id: rest.map(|rest| rest.id),
    }
}

fn path_text(path: &PathBuf) -> String {
    path.to_string_lossy().into_owned()
}

#[tauri::command]
fn snapshot(app: tauri::State<App>) -> Screen {
    display(&app.state.lock().unwrap())
}

#[tauri::command]
fn defaults() -> Config {
    Config::default()
}

#[tauri::command]
fn save(app: AppHandle, mut draft: Config, autostart: bool, start: bool) -> Result<Screen, String> {
    draft.normalize();
    draft.validate()?;
    let shared = app.state::<App>();
    draft.save(&shared.home).map_err(|_| "保存失败。请把程序放在可写入的文件夹后重试。")?;
    let startup_ok = !autostart && !shared.runtime.probe().autostart || shared.runtime.autostart(autostart);
    let screen = {
        let mut state = shared.state.lock().unwrap();
        state.config = draft;
        if startup_ok {
            state.autostart = autostart;
            state.notice = "设置已保存。".into();
        } else {
            state.notice = "设置已保存。开机启动未设置成功。".into();
        }
        if state.due.is_some() || start {
            state.snoozed = 0;
            state.due = Some(state.config.next_due(now()));
        }
        if start && startup_ok {
            state.view = View::Tray;
        }
        display(&state)
    };
    refresh(&app);
    Ok(screen)
}

#[tauri::command]
fn close_settings(app: AppHandle) {
    let shared = app.state::<App>();
    let running = {
        let mut state = shared.state.lock().unwrap();
        if state.view != View::Settings {
            return;
        }
        state.view = View::Tray;
        state.due.is_some()
    };
    if running {
        refresh(&app);
    } else {
        app.exit(0);
    }
}

#[tauri::command]
fn preview(app: AppHandle, mut draft: Config) -> Result<(), String> {
    draft.normalize();
    draft.validate()?;
    begin_break(&app, Some(draft));
    Ok(())
}

#[tauri::command]
fn media_count(app: tauri::State<App>) -> (usize, usize) {
    (media_files(&app.home.join("wallpapers"), IMAGE).len(), media_files(&app.home.join("videos"), VIDEO).len())
}

#[tauri::command]
fn open_media(app: tauri::State<App>, kind: String) -> Result<(), String> {
    let path = match kind.as_str() {
        "wallpapers" => app.home.join("wallpapers"),
        "videos" => app.home.join("videos"),
        _ => return Err("无法打开素材文件夹。".into()),
    };
    fs::create_dir_all(&path).and_then(|()| open_folder(&path))
        .map_err(|_| "无法打开素材文件夹。请确认程序目录可写。".into())
}

fn open_folder(path: &Path) -> io::Result<()> {
    Command::new("explorer.exe").arg(path).spawn().map(|_| ())
}

#[tauri::command]
fn action(app: AppHandle, kind: String, id: Option<u64>) {
    match kind.as_str() {
        "start-break" => begin_break(&app, None),
        "skip" | "snooze10" | "snooze30" => {
            let shared = app.state::<App>();
            {
                let mut state = shared.state.lock().unwrap();
                if state.view != View::Warning {
                    return;
                }
                if kind == "skip" {
                    state.skip_or_complete(false);
                } else {
                    let minutes = if kind == "snooze10" { 10 } else { 30 };
                    state.due = Some(now() + CalendarDuration::minutes(minutes));
                    state.snoozed += 1;
                    state.warning_until = None;
                    state.view = View::Tray;
                }
            }
            refresh(&app);
        }
        "end" => {
            if let Some(id) = id {
                finish_break(&app, id);
            }
        }
        "skip-camera" => {
            if let Some(id) = id {
                if start_countdown(&app, id, false, true) {
                    app.state::<App>().runtime.stop_camera(Some(id));
                }
            }
        }
        "next-tip" | "mute" | "video-error" => {
            let shared = app.state::<App>();
            {
                let mut state = shared.state.lock().unwrap();
                if state.view != View::Break || state.rest.as_ref().map(|rest| rest.id) != id {
                    return;
                }
                if kind == "next-tip" {
                    state.advance_tip();
                } else if let Some(rest) = state.rest.as_mut() {
                    if kind == "mute" {
                        rest.muted = !rest.muted;
                    } else if rest.video.take().is_some() {
                        rest.next_tip = Some(Instant::now() + Duration::from_secs(20));
                        if rest.config.use_online_tips {
                            fetch_tips(&app, rest.id);
                        }
                    }
                }
            }
            refresh(&app);
        }
        _ => {}
    }
}

const IMAGE: &[&str] = &["jpg", "jpeg", "png", "bmp"];
const VIDEO: &[&str] = &["mp4", "wmv", "avi"];

fn media_files(path: &Path, extensions: &[&str]) -> Vec<PathBuf> {
    let mut files = Vec::new();
    let mut folders = vec![path.to_owned()];
    while let Some(folder) = folders.pop() {
        if let Ok(entries) = fs::read_dir(folder) {
            for entry in entries.flatten() {
                let Ok(kind) = entry.file_type() else { continue };
                let path = entry.path();
                if kind.is_dir() {
                    folders.push(path);
                } else if kind.is_file() && path.extension().and_then(|ext| ext.to_str())
                    .is_some_and(|ext| extensions.iter().any(|allowed| ext.eq_ignore_ascii_case(allowed))) {
                    if let Ok(full) = fs::canonicalize(path) {
                        files.push(full);
                    }
                }
            }
        }
    }
    files
}

fn media(app: &AppHandle, home: &Path, config: &Config) -> (Option<PathBuf>, Option<PathBuf>) {
    let mut wallpapers = media_files(&home.join("wallpapers"), IMAGE);
    if wallpapers.is_empty() && config.use_windows_wallpapers {
        if let Some(windows) = std::env::var_os("WINDIR") {
            wallpapers = media_files(&PathBuf::from(windows).join("Web").join("Wallpaper"), IMAGE);
        }
    }
    let scope = app.asset_protocol_scope();
    let mut rng = rand::thread_rng();
    let wallpaper = wallpapers.choose(&mut rng).cloned().filter(|file| scope.allow_file(file).is_ok());
    let video = media_files(&home.join("videos"), VIDEO).choose(&mut rng).cloned().filter(|file| scope.allow_file(file).is_ok());
    (wallpaper, video)
}

fn fetch_quote(app: &AppHandle, id: u64) {
    let handle = app.clone();
    thread::spawn(move || {
        let shared = handle.state::<App>();
        let result = shared.runtime.request("quote").and_then(|value| serde_json::from_value::<Phrase>(value).ok());
        if let Some(quote) = result.filter(|quote| !quote.text.is_empty()) {
            let app = handle.clone();
            let _ = handle.run_on_main_thread(move || {
                let shared = app.state::<App>();
                {
                    let mut state = shared.state.lock().unwrap();
                    if state.view == View::Warning && state.warning_id == id {
                        state.quote = quote;
                    } else if let Some(rest) = state.rest.as_mut().filter(|rest| rest.id == id) {
                        rest.quote = quote;
                    } else {
                        return;
                    }
                }
                refresh(&app);
            });
        }
    });
}

fn fetch_tips(app: &AppHandle, id: u64) {
    let handle = app.clone();
    thread::spawn(move || {
        let shared = handle.state::<App>();
        let result = shared.runtime.request("tips").and_then(|value| serde_json::from_value::<Vec<Phrase>>(value).ok());
        if let Some(mut tips) = result.filter(|tips| !tips.is_empty()) {
            tips.shuffle(&mut rand::thread_rng());
            let app = handle.clone();
            let _ = handle.run_on_main_thread(move || {
                let shared = app.state::<App>();
                {
                    let mut state = shared.state.lock().unwrap();
                    if tips.len() > 1 && tips[0].text == state.previous_tip {
                        tips.rotate_left(1);
                    }
                    let next = tips[0].text.clone();
                    let Some(rest) = state.rest.as_mut().filter(|rest| rest.id == id && rest.video.is_none()) else { return };
                    rest.tips = tips;
                    rest.tip_index = 0;
                    rest.next_tip = Some(Instant::now() + Duration::from_secs(20));
                    state.previous_tip = next;
                }
                refresh(&app);
            });
        }
    });
}

fn begin_break(app: &AppHandle, draft: Option<Config>) {
    let shared = app.state::<App>();
    let preview = draft.is_some();
    let (id, quote_request, use_camera, stand_mode, display_count) = {
        let mut state = shared.state.lock().unwrap();
        if state.view == View::Break || preview && state.view != View::Settings
            || !preview && state.view == View::Settings {
            return;
        }
        let config = draft.unwrap_or_else(|| state.config.clone());
        let continuing = state.view == View::Warning;
        let id = if continuing { state.warning_id } else { state.new_id() };
        let quote = if continuing { state.quote.clone() } else { state.fresh_quote(&config) };
        let seconds = if preview { 15 } else { (config.break_minutes * 60.).round() as u64 };
        let camera = !preview && config.verify_standing && state.camera_supported;
        let (wallpaper, video) = media(app, &shared.home, &config);
        let displays = app.get_webview_window("main")
            .map_or_else(|| vec![None], |window| break_windows::displays(&window));
        let display_count = displays.len();
        state.rest = Some(Break {
            id, config: config.clone(), preview, quote,
            tips: config.tips.iter().cloned().map(Phrase::local).collect(),
            tip_index: 0,
            next_tip: None,
            wallpaper, video,
            muted: config.video_muted,
            camera: camera.then_some(CameraState::Starting),
            confirmed: false,
            skipped_camera: false,
            countdown: Countdown::Waiting,
            seconds,
            displays,
        });
        state.warning_until = None;
        state.view = View::Break;
        (id, !continuing && config.use_online_quotes, camera, config.stand_mode, display_count)
    };
    if use_camera {
        refresh(app);
        watch_camera(app, id, stand_mode);
    } else {
        start_countdown(app, id, false, false);
    }
    break_windows::open(app, id, display_count);
    if quote_request {
        fetch_quote(app, id);
    }
}

fn start_countdown(app: &AppHandle, id: u64, confirmed: bool, skipped: bool) -> bool {
    let shared = app.state::<App>();
    let tips = {
        let mut state = shared.state.lock().unwrap();
        let Some(rest) = state.rest.as_mut().filter(|rest| rest.id == id && !rest.skipped_camera) else { return false };
        let starting = matches!(rest.countdown, Countdown::Waiting);
        if skipped && !starting && !rest.camera.is_some_and(CameraState::stopped) {
            return false;
        }
        let now = Instant::now();
        if !rest.countdown.start_or_resume(now, Duration::from_secs(rest.seconds)) {
            return false;
        }
        rest.next_tip = Some(now + Duration::from_secs(20));
        rest.camera = None;
        rest.confirmed = confirmed;
        rest.skipped_camera = skipped;
        starting && rest.video.is_none() && rest.config.use_online_tips
    };
    if tips {
        fetch_tips(app, id);
    }
    refresh(app);
    true
}

fn camera_update(app: &AppHandle, id: u64, status: CameraState) {
    if status == CameraState::Confirmed {
        start_countdown(app, id, true, false);
        return;
    }
    let shared = app.state::<App>();
    {
        let mut state = shared.state.lock().unwrap();
        let Some(rest) = state.rest.as_mut().filter(|rest| rest.id == id && !rest.skipped_camera) else { return };
        if rest.camera.is_some_and(CameraState::stopped) {
            return;
        }
        if status == CameraState::Seated {
            if !rest.confirmed || !rest.countdown.pause(Instant::now()) {
                return;
            }
        } else if matches!(rest.countdown, Countdown::Waiting) || status.stopped() {
            rest.camera = Some(status);
        } else {
            return;
        }
    }
    refresh(app);
}

fn watch_camera(app: &AppHandle, id: u64, mode: String) {
    let handle = app.clone();
    thread::spawn(move || {
        let shared = handle.state::<App>();
        let opened = {
            // Starting the process and changing views share this lock.
            let state = shared.state.lock().unwrap();
            if !state.rest.as_ref().is_some_and(|rest| rest.id == id && matches!(rest.countdown, Countdown::Waiting)) {
                return;
            }
            shared.runtime.open_camera(id, &mode)
        };
        if let Ok(mut reader) = opened {
            while let Some(reply) = read_reply(&mut reader) {
                let Ok(status) = serde_json::from_value::<CameraState>(reply) else { continue };
                let app = handle.clone();
                if handle.run_on_main_thread(move || camera_update(&app, id, status)).is_err() {
                    break;
                }
            }
        }
        shared.runtime.stop_camera(Some(id));
        let app = handle.clone();
        let _ = handle.run_on_main_thread(move || camera_update(&app, id, CameraState::Unavailable));
    });
}

fn finish_break(app: &AppHandle, id: u64) {
    let shared = app.state::<App>();
    {
        let mut state = shared.state.lock().unwrap();
        let Some(rest) = &state.rest else { return };
        if rest.id != id {
            return;
        }
        let preview = rest.preview;
        state.rest = None;
        if preview {
            state.view = View::Settings;
        } else {
            state.skip_or_complete(true);
        }
    }
    shared.runtime.stop_camera(Some(id));
    refresh(app);
}

fn show_settings(app: &AppHandle) {
    let Some(shared) = app.try_state::<App>() else { return };
    {
        let mut state = shared.state.lock().unwrap();
        if state.view == View::Tray {
            state.view = View::Settings;
        } else if state.view != View::Settings {
            return;
        }
    }
    refresh(app);
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.set_focus();
    }
}

fn idle_seconds() -> u32 {
    let mut info = LASTINPUTINFO { cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32, dwTime: 0 };
    if unsafe { GetLastInputInfo(&mut info) } == 0 {
        return 0;
    }
    unsafe { GetTickCount() }.wrapping_sub(info.dwTime) / 1_000
}

fn tick(app: &AppHandle) {
    let shared = app.state::<App>();
    let mut begin = false;
    let mut end = None;
    let mut quote = None;
    let mut changed = false;
    {
        let mut state = shared.state.lock().unwrap();
        let wall = now();
        let clock = Instant::now();
        match state.view {
            View::Tray if state.due.is_some_and(|due| wall >= due) => {
                let late = state.due.is_some_and(|due| (wall - due).num_minutes() > 15);
                let idle = state.config.idle_skip_minutes > 0 && idle_seconds() >= state.config.idle_skip_minutes * 60;
                if late || !state.config.working(wall) || idle {
                    state.skip_or_complete(idle);
                } else {
                    let config = state.config.clone();
                    state.warning_id = state.new_id();
                    state.quote = state.fresh_quote(&config);
                    state.warning_until = (config.warn_seconds > 0)
                        .then(|| clock + Duration::from_secs(config.warn_seconds as u64));
                    state.view = View::Warning;
                    quote = config.use_online_quotes.then_some(state.warning_id);
                }
                changed = true;
            }
            View::Warning => {
                begin = state.warning_until.is_some_and(|until| clock >= until);
                changed = true;
            }
            View::Break => {
                if let Some(rest) = &state.rest {
                    if let Countdown::Running(deadline) = rest.countdown {
                        end = (clock >= deadline).then_some(rest.id);
                        if end.is_none() && rest.video.is_none() && rest.next_tip.is_some_and(|until| clock >= until) {
                            state.advance_tip();
                        }
                        changed = true;
                    }
                }
            }
            _ => {}
        }
    }
    if begin {
        begin_break(app, None);
    } else if let Some(id) = end {
        finish_break(app, id);
    } else if changed {
        refresh(app);
    }
    if let Some(id) = quote {
        fetch_quote(app, id);
    }
}

fn refresh(app: &AppHandle) {
    let shared = app.state::<App>();
    let (screen, layout_changed) = {
        let mut state = shared.state.lock().unwrap();
        let changed = state.layout != Some(state.view);
        state.layout = Some(state.view);
        (display(&state), changed)
    };
    let tray_label = if screen.running { format!("{APP} · 下次提醒 {}", screen.due) } else { APP.into() };
    let _ = shared.due_label.set_text(format!("下次提醒 {}", screen.due));
    if let Some(tray) = app.tray_by_id(TRAY) {
        let _ = tray.set_visible(screen.running);
        let _ = tray.set_tooltip(Some(tray_label));
    }
    if layout_changed {
        apply_layout(app, &screen);
    }
    let _ = app.emit("reminder-state", &screen);
}

fn apply_layout(app: &AppHandle, screen: &Screen) {
    if screen.view != View::Break {
        break_windows::close(app);
    }
    let Some(main) = app.get_webview_window("main") else { return };
    let hide_main = matches!(screen.view, View::Tray | View::Break);
    if hide_main {
        let _ = main.hide();
    }
    let _ = main.set_content_protected(screen.config.hide_when_sharing && screen.view == View::Warning);
    let _ = main.set_skip_taskbar(screen.view != View::Settings || screen.running);
    let _ = main.set_always_on_top(screen.view == View::Warning);
    if hide_main {
        return;
    }
    let (width, height) = if screen.view == View::Settings { (1040.0_f64, 760.0_f64) } else { (560.0, 390.0) };
    let size = main.current_monitor().ok().flatten().map(|monitor| {
        let scale = monitor.scale_factor();
        (width.min(monitor.size().width as f64 / scale - 30.0), height.min(monitor.size().height as f64 / scale - 68.0))
    }).unwrap_or((width, height));
    let _ = main.set_size(LogicalSize::new(size.0.max(360.0), size.1.max(280.0)));
    let _ = main.center();
    let _ = main.show();
    let _ = main.set_focus();
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _, _| show_settings(app)))
        .invoke_handler(tauri::generate_handler![
            snapshot, defaults, save, close_settings, preview, media_count, open_media, action,
            break_windows::break_ready
        ])
        .setup(|app| {
            let home = std::env::current_exe()?.parent().ok_or_else(|| io::Error::other("Application folder unavailable"))?.to_owned();
            let (config, notice) = match Config::load(&home) {
                Ok(config) => (config, String::new()),
                Err(_) => (Config::default(), "读取旧设置失败。当前显示默认设置。".into()),
            };
            let runtime = Runtime::new(&home);
            let capabilities = runtime.probe();
            let background = std::env::args().any(|arg| arg == "-Background" || arg == "--background");
            let due = background.then(|| config.next_due(now()));
            let due_label = MenuItem::with_id(app, "due", "下次提醒", false, None::<&str>)?;
            let separator = PredefinedMenuItem::separator(app)?;
            let rest = MenuItem::with_id(app, "now", "现在就休息", true, None::<&str>)?;
            let pause = MenuItem::with_id(app, "pause", "暂停提醒 1 小时", true, None::<&str>)?;
            let settings = MenuItem::with_id(app, "settings", "设置…", true, None::<&str>)?;
            let folder = MenuItem::with_id(app, "folder", "打开程序文件夹", true, None::<&str>)?;
            let exit = MenuItem::with_id(app, "exit", "退出", true, None::<&str>)?;
            let menu = Menu::with_items(app, &[&due_label, &separator, &rest, &pause, &settings, &folder, &exit])?;
            app.manage(App {
                home, runtime, due_label,
                state: Mutex::new(State {
                    config, notice, due, view: if background { View::Tray } else { View::Settings },
                    layout: None, snoozed: 0, serial: 0, warning_id: 0, warning_until: None, quote: Phrase::default(),
                    rest: None, previous_quote: String::new(), previous_tip: String::new(),
                    camera_supported: capabilities.camera, autostart: capabilities.autostart,
                }),
            });
            let mut builder = TrayIconBuilder::with_id(TRAY).menu(&menu).show_menu_on_left_click(false);
            if let Some(icon) = app.default_window_icon() {
                builder = builder.icon(icon.clone());
            }
            builder.on_tray_icon_event(|tray, event| {
                if matches!(event, TrayIconEvent::DoubleClick { .. }) {
                    show_settings(tray.app_handle());
                }
            }).on_menu_event(|app, event| match event.id.as_ref() {
                "now" => begin_break(app, None),
                "pause" => {
                    let shared = app.state::<App>();
                    let mut state = shared.state.lock().unwrap();
                    if state.view == View::Tray || state.view == View::Settings {
                        state.due = Some(now() + CalendarDuration::hours(1));
                        state.snoozed = 0;
                    }
                    drop(state);
                    refresh(app);
                }
                "settings" => show_settings(app),
                "folder" => { let _ = open_folder(&app.state::<App>().home); }
                "exit" => app.exit(0),
                _ => {}
            }).build(app)?;
            refresh(app.handle());
            let handle = app.handle().clone();
            thread::spawn(move || loop {
                thread::sleep(Duration::from_millis(500));
                let copy = handle.clone();
                if handle.run_on_main_thread(move || tick(&copy)).is_err() { break; }
            });
            Ok(())
        })
        .on_window_event(|window, event| {
            if let WindowEvent::CloseRequested { api, .. } = event {
                if window.label() == "main" {
                    api.prevent_close();
                    let _ = window.emit_to("main", "reminder-close", ());
                } else if let Some((id, _)) = break_windows::slot(window.label()) {
                    api.prevent_close();
                    finish_break(window.app_handle(), id);
                }
            }
        })
        .build(tauri::generate_context!())
        .expect("could not start MY Reminder")
        .run(|app, event| {
            if let tauri::RunEvent::Exit = event {
                if let Some(state) = app.try_state::<App>() {
                    state.runtime.stop_camera(None);
                }
            }
        });
}
