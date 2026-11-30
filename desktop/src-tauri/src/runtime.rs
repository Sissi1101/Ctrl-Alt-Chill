use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::{
    io::{self, BufRead, BufReader, Write},
    os::windows::process::CommandExt,
    path::{Path, PathBuf},
    process::{Child, ChildStdin, ChildStdout, Command, Stdio},
    sync::Mutex,
    thread,
    time::{Duration, Instant},
};

const CREATE_NO_WINDOW: u32 = 0x0800_0000;

#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(default, rename_all = "PascalCase")]
pub struct Phrase {
    pub text: String,
    pub source: String,
    pub source_url: String,
}

impl Phrase {
    pub fn local(text: String) -> Self {
        Self { text, ..Self::default() }
    }
}

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Capabilities {
    pub camera: bool,
    pub autostart: bool,
}

struct Channel {
    process: Child,
    input: ChildStdin,
    output: BufReader<ChildStdout>,
}

impl Drop for Channel {
    fn drop(&mut self) {
        let _ = self.process.kill();
        let _ = self.process.wait();
    }
}

pub struct Runtime {
    executable: PathBuf,
    channel: Mutex<Option<Channel>>,
    camera: Mutex<Option<(u64, Child)>>,
}

impl Runtime {
    pub fn new(home: &Path) -> Self {
        Self {
            executable: home.join("runtime").join("MY Reminder Runtime.exe"),
            channel: Mutex::new(None),
            camera: Mutex::new(None),
        }
    }

    fn command(&self, args: &[&str]) -> Command {
        let mut command = Command::new(&self.executable);
        command.args(args).creation_flags(CREATE_NO_WINDOW).stderr(Stdio::null());
        command
    }

    pub fn probe(&self) -> Capabilities {
        self.command(&["probe"])
            .output()
            .ok()
            .and_then(|output| {
                String::from_utf8_lossy(&output.stdout)
                    .lines()
                    .find_map(|line| line.strip_prefix("MYR:").and_then(|body| serde_json::from_str(body).ok()))
            })
            .unwrap_or_default()
    }

    pub fn autostart(&self, enabled: bool) -> bool {
        self.command(&["autostart", if enabled { "on" } else { "off" }])
            .status()
            .is_ok_and(|exit| exit.success())
    }

    fn open_channel(&self) -> io::Result<Channel> {
        let mut process = self
            .command(&["serve"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()?;
        let input = process.stdin.take().ok_or_else(|| io::Error::other("runtime stdin unavailable"))?;
        let output = process.stdout.take().ok_or_else(|| io::Error::other("runtime stdout unavailable"))?;
        Ok(Channel { process, input, output: BufReader::new(output) })
    }

    pub fn request(&self, operation: &str) -> Option<Value> {
        let mut handle = self.channel.lock().ok()?;
        if handle.is_none() {
            *handle = Some(self.open_channel().ok()?);
        }
        let client = handle.as_mut()?;
        let result = writeln!(client.input, "{operation}")
            .and_then(|()| client.input.flush())
            .ok()
            .and_then(|()| read_reply(&mut client.output));
        if result.is_none() {
            handle.take();
        }
        result
    }

    pub fn open_camera(&self, id: u64, mode: &str) -> io::Result<BufReader<ChildStdout>> {
        self.stop_camera(None);
        let mut child = self.command(&["camera", mode]).stdin(Stdio::piped()).stdout(Stdio::piped()).spawn()?;
        let output = child.stdout.take().ok_or_else(|| io::Error::other("camera stdout unavailable"))?;
        *self.camera.lock().map_err(|_| io::Error::other("camera state unavailable"))? = Some((id, child));
        Ok(BufReader::new(output))
    }

    pub fn stop_camera(&self, id: Option<u64>) {
        let retired = self.camera.lock().ok().and_then(|mut camera| {
            if id.is_none() || camera.as_ref().is_some_and(|(active, _)| Some(*active) == id) {
                camera.take()
            } else {
                None
            }
        });
        if let Some((_, mut process)) = retired {
            drop(process.stdin.take());
            thread::spawn(move || {
                let deadline = Instant::now() + Duration::from_secs(3);
                while Instant::now() < deadline {
                    if process.try_wait().is_ok_and(|status| status.is_some()) {
                        return;
                    }
                    thread::sleep(Duration::from_millis(40));
                }
                let _ = process.kill();
                let _ = process.wait();
            });
        }
    }
}

pub fn read_reply(reader: &mut impl BufRead) -> Option<Value> {
    let mut line = String::new();
    while reader.read_line(&mut line).ok()? != 0 {
        if let Some(body) = line.strip_prefix("MYR:") {
            return serde_json::from_str(body).ok();
        }
        line.clear();
    }
    None
}
