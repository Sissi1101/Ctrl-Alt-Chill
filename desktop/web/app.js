const { invoke, convertFileSrc } = window.__TAURI__.core;
const { listen } = window.__TAURI__.event;
const windowLabel = window.__TAURI__.window.getCurrentWindow().label;
const breakWindow = windowLabel.startsWith("break-");
const primaryAudio = windowLabel.endsWith("-0");
const byId = (id) => document.getElementById(id);
const form = byId("form");
const input = (key) => form.elements.namedItem(key);
const video = byId("video");
const pageNames = {
  time: ["提醒时间", "安排工作时段，让休息自然地插进一天。"],
  habit: ["休息方式", "设置休息时长、起身确认和开机启动。"],
  text: ["语录与动作", "选择休息时看到的短句和放松动作。"],
  media: ["壁纸与视频", "添加喜欢的图片和跟练视频。"],
};
const days = ["日", "一", "二", "三", "四", "五", "六"];
const cleanLines = (text) => text.split(/\r?\n/).map((line) => line.trim()).filter(Boolean);
const stableDraft = (draft, autostart) => JSON.stringify({ ...draft, AutoStart: autostart });
const set = (id, value) => { if (byId(id).textContent !== String(value)) byId(id).textContent = value; };
const visible = (id, show) => { byId(id).hidden = !show; };
const showButton = (kind, show) => { document.querySelector(`#break [data-action="${kind}"]`).hidden = !show; };

let current = null;
let baseline = "";
let activePage = "time";
let saving = false;
let wallpaperPath;
let videoPath;
let previewDraft = null;

for (const index of [1, 2, 3, 4, 5, 6, 0]) {
  const button = document.createElement("button");
  button.type = "button";
  button.dataset.day = index;
  button.textContent = days[index];
  button.setAttribute("aria-label", `星期${days[index]}`);
  button.setAttribute("aria-pressed", "false");
  byId("weekdays").append(button);
}

function writeDraft(config, autostart) {
  for (const [key, value] of Object.entries(config)) {
    const element = input(key);
    if (key === "WorkDays") {
      for (const button of byId("weekdays").children) button.setAttribute("aria-pressed", value.includes(Number(button.dataset.day)));
    } else if (element?.type === "checkbox") {
      element.checked = value;
    } else if (element) {
      element.value = Array.isArray(value) ? value.join("\n") : value;
    }
  }
  input("AutoStart").checked = autostart;
  input("VerifyStanding").disabled = !current.camera_supported;
  input("StandMode").disabled = !current.camera_supported;
  set("camera-help", current.camera_supported ? "起身开始计时，坐下暂停。画面仅在本机处理。" : "当前电脑无法使用起身检测。");
  updateDraft();
}

function readDraft() {
  const config = {};
  for (const [key, old] of Object.entries(current.config)) {
    const element = input(key);
    if (key === "WorkDays") {
      config[key] = [...byId("weekdays").querySelectorAll('[aria-pressed="true"]')].map((button) => Number(button.dataset.day)).sort();
    } else if (Array.isArray(old)) {
      config[key] = cleanLines(element.value);
    } else if (element?.type === "checkbox") {
      config[key] = element.disabled && key === "VerifyStanding" ? old : element.checked;
    } else {
      config[key] = typeof old === "number" ? Number(element.value) : element.value;
    }
  }
  return config;
}

function updateDraft() {
  if (!current) return;
  const draft = readDraft();
  set("quote-count", `${draft.Quotes.length} 句 · 每行一句`);
  set("tip-count", `${draft.Tips.length} 个动作 · 每行一个`);
  input("LunchStart").disabled = input("LunchEnd").disabled = !draft.LunchEnabled;
  set("camera-mode-help", draft.StandMode === "Desk" ? "按平时的位置坐好，起身后可离开镜头。" : "侧对镜头，肩、髋、膝和脚踝都要看得见。");
  const minute = (text) => text ? Number(text.slice(0, 2)) * 60 + Number(text.slice(3)) : NaN;
  const start = minute(draft.WorkStart);
  const end = minute(draft.WorkEnd);
  const lunchStart = minute(draft.LunchStart);
  const lunchEnd = minute(draft.LunchEnd);
  const step = Math.max(5, draft.IntervalMinutes || 5);
  const schedule = [];
  for (let when = start + step; when < end; when += step) {
    if (!draft.LunchEnabled || when < lunchStart || when > lunchEnd) {
      schedule.push(`${String(Math.floor(when / 60)).padStart(2, "0")}:${String(when % 60).padStart(2, "0")}`);
    }
  }
  const status = Number.isNaN(start) || Number.isNaN(end) || start >= end
    ? "下班时间需要晚于上班时间。"
    : draft.LunchEnabled && (!(lunchStart < lunchEnd))
      ? "午休结束时间需要晚于开始时间。"
      : !draft.WorkDays.length ? "至少选择一天接收提醒。"
        : !schedule.length ? "当前时段里没有提醒，请调整间隔或工作时间。" : "";
  set("time-count", `每天 ${schedule.length} 次`);
  set("time-summary", status || `每周${draft.WorkDays.map((day) => days[day]).join("、")} · 每次休息 ${draft.BreakMinutes} 分钟`);
  const chips = byId("time-chips");
  if (chips.dataset.schedule !== schedule.join(",")) {
    chips.replaceChildren(...schedule.map((time) => Object.assign(document.createElement("span"), { textContent: time })));
    chips.dataset.schedule = schedule.join(",");
  }
  set("start", !current.running ? "启动提醒" : isDirty() ? "保存并收起" : "收起到托盘");
}

function isDirty() {
  return current?.view === "settings" && stableDraft(readDraft(), input("AutoStart").checked) !== baseline;
}

function selectPage(page) {
  activePage = page;
  const [name, description] = pageNames[page];
  set("page-title", name);
  set("page-description", description);
  for (const element of document.querySelectorAll(".nav-item")) {
    if (element.dataset.page === page) element.setAttribute("aria-current", "page");
    else element.removeAttribute("aria-current");
  }
  for (const name of Object.keys(pageNames)) visible(`page-${name}`, name === page);
  if (page === "media") refreshMedia();
}

async function refreshMedia() {
  const [walls, videos] = await invoke("media_count");
  set("wall-count", `${walls} 张壁纸`);
  set("video-count", `${videos} 个视频`);
}

function phrase(text, source, value) {
  set(text, value?.Text ?? "");
  visible(source, Boolean(value?.Source));
  set(source, value?.Source ?? "");
  byId(source).title = value?.SourceUrl ?? "";
}

function renderWarning(state) {
  phrase("warning-quote", "warning-source", state.quote);
  set("break-duration", `休息 ${state.config.BreakMinutes} 分钟`);
  set("warning-clock", state.seconds == null ? "手动开始" : `${state.seconds} 秒后开始休息`);
  set("warning-message", state.seconds == null
    ? "起来休息一会儿吧。忙的时候可以推迟或跳过本次。"
    : "倒计时结束后自动进入休息。忙的时候可以推迟或跳过本次。");
  visible("warning-progress", state.seconds != null);
  byId("warning-progress").max = Math.max(1, state.total);
  byId("warning-progress").value = state.seconds ?? 0;
  set("warning-hint", state.snoozed ? `本次已推迟 ${state.snoozed} 次 · 按 Esc 跳过` : "忙的时候可以推迟 · 按 Esc 跳过本次");
}

function renderCamera(status, desk) {
  const framing = desk ? "按平时的位置坐好，看到提示后自然起身。" : "侧对镜头，让肩、髋、膝和脚踝都看得见。";
  const messages = {
    Starting: ["摄像头准备中", "先坐稳，再起身", framing],
    FrameBody: ["摄像头正在使用 · 仅本机", desk ? "请先坐回镜头前" : "请让身体完整入镜", framing],
    SitStill: ["摄像头正在使用 · 仅本机", "请先坐稳片刻", "保持平时的坐姿，记录好位置后会提示你起身。"],
    StandUp: ["摄像头正在使用 · 仅本机", "坐姿参照已记录，请起身", desk ? "自然站起来，接着就可以去接水或走走。" : "保持侧身和双脚入镜，站直后稍停片刻。"],
    Rising: ["摄像头正在使用 · 仅本机", "正在识别起身", "按平常的速度起身，接着可以直接走动。"],
    HoldStanding: ["摄像头正在使用 · 仅本机", "请站稳片刻", "检测完成后开始休息计时。"],
    Blocked: ["摄像头不可用", "本次未确认起身", "Windows 未允许摄像头访问。可跳过检测，开始休息。"],
    TimedOut: ["摄像头已关闭", "本次未确认起身", "等待时间已到，可跳过检测，开始休息。"],
    Unavailable: ["摄像头不可用", "本次未确认起身", "未找到可用摄像头。可以跳过检测，开始休息。"],
  };
  const [label, heading, detail] = messages[status] ?? messages.Unavailable;
  set("camera-label", label);
  set("camera-heading", heading);
  set("camera-detail", detail);
}

function renderBreak(state, wasPaused) {
  const checking = state.waiting;
  const hasVideo = !checking && Boolean(state.video);
  phrase("break-quote", "break-source", state.quote);
  let title = state.preview ? "休息预览" : "休息中";
  let hint = "结束后自动返回 · 按 Esc 可提前结束";
  if (checking) {
    title = "起身确认";
    hint = "画面仅在本机处理 · 按 Esc 可结束";
    renderCamera(state.camera, state.desk);
  } else if (state.paused) {
    title = "休息已暂停";
    hint = state.camera ? "摄像头已停止，可跳过检测继续计时。" : "检测到你已坐下，重新起身后会从剩余时间继续。";
  } else if (state.confirmed) {
    title = "休息中";
    hint = state.camera ? "摄像头已停止，倒计时继续。" : "坐下会暂停 · 起身后可离开镜头 · 按 Esc 可提前结束";
  } else if (state.skipped_camera) {
    title = "休息中 · 已跳过起身检测";
  }
  set("break-title", title);
  set("break-hint", hint);
  set("end-break", state.preview ? "结束预览" : "提前结束休息");
  visible("camera-panel", checking);
  visible("rest-timer", !checking);
  showButton("skip-camera", checking || (state.paused && Boolean(state.camera)));
  document.querySelector('[data-action="skip-camera"]').textContent =
    checking ? "跳过检测，开始休息" : "跳过检测，继续计时";
  showButton("next-tip", !checking && !hasVideo);
  showButton("mute", hasVideo);
  if (wallpaperPath !== state.wallpaper) {
    wallpaperPath = state.wallpaper;
    byId("wallpaper").style.backgroundImage = wallpaperPath ? `url("${convertFileSrc(wallpaperPath)}")` : "";
  }
  const seconds = state.seconds ?? state.total;
  set("countdown", `${String(Math.floor(seconds / 60)).padStart(2, "0")}:${String(seconds % 60).padStart(2, "0")}`);
  byId("break-progress").max = Math.max(1, state.total);
  byId("break-progress").value = seconds;
  phrase("break-tip", "tip-source", hasVideo ? null : state.tip);
  visible("video", hasVideo);
  video.muted = !primaryAudio || state.muted;
  const nextVideo = hasVideo ? state.video : null;
  const changedVideo = videoPath !== nextVideo;
  if (changedVideo) {
    videoPath = nextVideo;
    if (videoPath) {
      video.src = convertFileSrc(videoPath);
    } else {
      video.pause();
      video.removeAttribute("src");
      video.load();
    }
  }
  if (videoPath && state.paused) {
    video.pause();
  } else if (videoPath && (changedVideo || wasPaused)) {
    video.play().catch((error) => {
      if (error.name === "NotSupportedError") sendAction("video-error");
    });
  }
  document.querySelector('[data-action="mute"]').textContent = state.muted ? "打开声音" : "关闭声音";
}

function windowView(state) {
  if (breakWindow) {
    return state.view === "break" && windowLabel.startsWith(`break-${state.break_id}-`) ? "break" : null;
  }
  return windowLabel === `panel-${state.panel_id}` && ["settings", "warning"].includes(state.view)
    ? state.view : null;
}

function apply(state, forceDraft = false) {
  const previous = current;
  current = state;
  const view = windowView(state);
  if (view !== "break" && videoPath) {
    videoPath = null;
    video.pause();
    video.removeAttribute("src");
    video.load();
  }
  // Keep the last rendered contents until Windows has removed the native window.
  if (!view) return;
  document.body.className = `${view}-view`;
  for (const id of ["settings", "warning", "break"]) visible(id, view === id);
  if (view === "warning") renderWarning(state);
  if (view === "break") renderBreak(state, previous?.paused);
  if (view === "settings") {
    set("due-label", state.running ? "下次提醒" : "提醒状态");
    set("due", state.due);
    if (previous?.view !== state.view || forceDraft) {
      writeDraft(state.config, state.autostart);
      baseline = stableDraft(readDraft(), state.autostart);
      if (previewDraft) {
        writeDraft(previewDraft.config, previewDraft.autostart);
        previewDraft = null;
      }
      selectPage(activePage);
      visible("discard", false);
    }
    set("notice", state.notice || (state.running ? "提醒正在后台运行" : "启动后可在右下角托盘打开设置"));
    updateDraft();
  }
}

function sendAction(kind) {
  return invoke("action", { kind, id: current?.break_id ?? null });
}

function dismiss() {
  if (current?.view === "settings") {
    if (isDirty()) visible("discard", true);
    else invoke("close_settings");
  } else if (current?.view === "warning") {
    sendAction("skip");
  } else if (current?.view === "break") {
    sendAction("end");
  }
}

async function save(start) {
  if (saving || current?.view !== "settings") return;
  saving = true;
  byId("start").disabled = true;
  try {
    apply(await invoke("save", { draft: readDraft(), autostart: input("AutoStart").checked, start }), true);
  } catch (error) {
    set("notice", error);
  } finally {
    byId("start").disabled = false;
    saving = false;
  }
}

form.addEventListener("submit", (event) => event.preventDefault());
form.addEventListener("input", updateDraft);
document.addEventListener("click", async (event) => {
  const button = event.target.closest("button");
  if (!button) return;
  const { page, day, days: period, interval, change, reset, folder, action } = button.dataset;
  if (page) selectPage(page);
  if (day != null) button.setAttribute("aria-pressed", button.getAttribute("aria-pressed") !== "true");
  if (period) for (const day of byId("weekdays").children) day.setAttribute("aria-pressed", period === "all" || (Number(day.dataset.day) >= 1 && Number(day.dataset.day) <= 5));
  if (interval) input("IntervalMinutes").value = interval;
  if (change) {
    const { field, min, max, step } = button.parentNode.dataset;
    input(field).value = Math.min(Number(max), Math.max(Number(min), Number(input(field).value) + Number(step) * Number(change)));
  }
  if (reset) input(reset).value = (await invoke("defaults"))[reset].join("\n");
  if (folder) {
    try { await invoke("open_media", { kind: folder }); }
    catch (error) { set("notice", error); }
  }
  if (action) await sendAction(action);
  if (current.view === "settings") updateDraft();
});
byId("start").addEventListener("click", () => save(true));
byId("close-settings").addEventListener("click", dismiss);
byId("keep-editing").addEventListener("click", () => visible("discard", false));
byId("discard-editing").addEventListener("click", () => invoke("close_settings"));
byId("reset").addEventListener("click", async () => writeDraft(await invoke("defaults"), false));
byId("preview").addEventListener("click", async () => {
  previewDraft = { config: readDraft(), autostart: input("AutoStart").checked };
  try { await invoke("preview", { draft: previewDraft.config }); }
  catch (error) { previewDraft = null; set("notice", error); }
});
video.addEventListener("error", () => { if (videoPath && current?.view === "break") sendAction("video-error"); });
video.addEventListener("loadedmetadata", () => {
  if (videoPath && current?.view === "break" && Number.isFinite(video.duration) && video.duration > 0) {
    const elapsed = current.total - (current.seconds ?? current.total);
    if (elapsed > 0) video.currentTime = elapsed % video.duration;
  }
});
window.addEventListener("focus", () => { if (current?.view === "settings" && activePage === "media") refreshMedia(); });
window.addEventListener("keydown", (event) => {
  if (event.key === "Escape") dismiss();
  if (event.ctrlKey && event.key.toLowerCase() === "s" && current?.view === "settings") {
    event.preventDefault();
    save(false);
  }
});
await listen("reminder-state", (event) => apply(event.payload));
if (!breakWindow) await listen("reminder-close", dismiss);
apply(await invoke("snapshot"));
if (breakWindow && windowView(current) === "break") {
  await invoke("break_ready", { id: current.break_id });
} else if (!breakWindow && windowView(current)) {
  await invoke("panel_ready");
}
