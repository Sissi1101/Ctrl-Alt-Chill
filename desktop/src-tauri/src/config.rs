use chrono::{Datelike, Duration, Local, NaiveDateTime, NaiveTime, Timelike};
use serde::{Deserialize, Serialize};
use std::{fs, io, path::Path};

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(default, rename_all = "PascalCase")]
pub struct Config {
    pub work_start: String,
    pub work_end: String,
    pub interval_minutes: u32,
    pub lunch_enabled: bool,
    pub lunch_start: String,
    pub lunch_end: String,
    pub work_days: Vec<u32>,
    pub break_minutes: f64,
    pub warn_seconds: u32,
    pub idle_skip_minutes: u32,
    pub hide_when_sharing: bool,
    pub use_windows_wallpapers: bool,
    pub video_muted: bool,
    pub use_online_quotes: bool,
    pub use_online_tips: bool,
    pub verify_standing: bool,
    pub stand_mode: String,
    pub quotes: Vec<String>,
    pub tips: Vec<String>,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            work_start: "09:00".into(),
            work_end: "18:00".into(),
            interval_minutes: 60,
            lunch_enabled: true,
            lunch_start: "11:30".into(),
            lunch_end: "13:00".into(),
            work_days: vec![1, 2, 3, 4, 5],
            break_minutes: 5.0,
            warn_seconds: 60,
            idle_skip_minutes: 5,
            hide_when_sharing: true,
            use_windows_wallpapers: true,
            video_muted: true,
            use_online_quotes: true,
            use_online_tips: true,
            verify_standing: true,
            stand_mode: "Desk".into(),
            quotes: default_quotes(),
            tips: default_tips(),
        }
    }
}

fn default_quotes() -> Vec<String> {
    [
        "肩膀先下班五分钟。",
        "这几分钟归你，去接杯水吧。",
        "把鼠标交给桌面，把目光借给窗外。",
        "趁茶还温，喝一口再回来。",
        "给自己留一趟从工位到饮水机的散步。",
        "消息先放一放，轮到自己歇一会儿了。",
        "站起来晃晃，顺手给杯子续点水。",
        "让屏幕亮着，你去看看窗外的光。",
        "今天已经忙了挺久，歇一会儿吧。",
        "下一个待办，给自己倒杯水。",
        "抬头看看远处，给眼睛换个风景。",
        "走廊这一小段路，可以慢慢走。",
        "杯子该续水了，人也该透透气。",
        "放开鼠标，松一松握了一上午的手。",
        "先站起来伸个懒腰，等会儿接着做。",
        "刚好有空，给自己泡杯茶。",
        "茶水间见。今天这杯水慢慢喝。",
        "椅子替你守着工位，你去转一圈。",
    ]
    .into_iter()
    .map(String::from)
    .collect()
}

fn default_tips() -> Vec<String> {
    [
        "站起来，双脚与肩同宽，慢慢做几次深呼吸。",
        "肩膀向后、向下缓慢绕圈 10 次，放松肩颈。",
        "头缓慢向左侧倾，停 10 秒；再换右侧。动作要轻柔。",
        "双手叉腰，身体缓慢向左、向右转动，放松腰背。",
        "双手向上伸直，整个人向上拉伸，保持 10 秒。",
        "双手在背后交握，放松肩颈。",
        "踮起脚尖，再慢慢放下。",
        "看向窗外远处 20 秒，让眼睛也休息一下。",
        "去接杯水，走动一下。",
    ]
    .into_iter()
    .map(String::from)
    .collect()
}

fn minute(value: &str) -> Option<u32> {
    let time = NaiveTime::parse_from_str(value, "%H:%M").ok()?;
    Some(time.hour() * 60 + time.minute())
}

impl Config {
    pub fn load(home: &Path) -> io::Result<Self> {
        match fs::read_to_string(home.join("config.json")) {
            Ok(text) => {
                let mut config: Self = serde_json::from_str(text.trim_start_matches('\u{feff}'))?;
                config.normalize();
                config.validate().map_err(io::Error::other)?;
                Ok(config)
            }
            Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(Self::default()),
            Err(error) => Err(error),
        }
    }

    pub fn normalize(&mut self) {
        self.work_days.sort_unstable();
        self.work_days.dedup();
        for list in [&mut self.quotes, &mut self.tips] {
            list.retain(|entry| !entry.trim().is_empty());
        }
        if self.quotes.is_empty() {
            self.quotes = default_quotes();
        }
        if self.tips.is_empty() {
            self.tips = default_tips();
        }
        if self.stand_mode != "FullBody" {
            self.stand_mode = "Desk".into();
        }
    }

    pub fn validate(&self) -> Result<(), &'static str> {
        let start = minute(&self.work_start).ok_or("请输入正确的上班时间。")?;
        let end = minute(&self.work_end).ok_or("请输入正确的下班时间。")?;
        if start >= end {
            return Err("下班时间需要晚于上班时间。");
        }
        if self.lunch_enabled {
            let start = minute(&self.lunch_start).ok_or("请输入正确的午休时间。")?;
            let end = minute(&self.lunch_end).ok_or("请输入正确的午休时间。")?;
            if start >= end {
                return Err("午休结束时间需要晚于开始时间。");
            }
        }
        if self.work_days.is_empty() || self.work_days.iter().any(|&day| day > 6) {
            return Err("至少选择一天接收提醒。");
        }
        if !(5..=240).contains(&self.interval_minutes)
            || !(1.0..=30.0).contains(&self.break_minutes)
            || self.warn_seconds > 300
            || self.idle_skip_minutes > 120
        {
            return Err("提醒的时间超出了可用范围。");
        }
        if self.reminder_times().is_empty() {
            return Err("当前时段里没有提醒，请缩短间隔或调整工作、午休时间。");
        }
        Ok(())
    }

    pub fn save(&self, home: &Path) -> io::Result<()> {
        let target = home.join("config.json");
        let temporary = home.join(format!(".settings-{}.tmp", std::process::id()));
        fs::write(&temporary, serde_json::to_vec_pretty(self)?)?;
        if let Err(error) = fs::rename(&temporary, target) {
            let _ = fs::remove_file(temporary);
            return Err(error);
        }
        Ok(())
    }

    pub fn reminder_times(&self) -> Vec<NaiveTime> {
        let Some(start) = minute(&self.work_start) else { return vec![] };
        let Some(end) = minute(&self.work_end) else { return vec![] };
        if start >= end {
            return vec![];
        }
        let pause = self.lunch_pause();
        (start + self.interval_minutes.clamp(5, 240)..end)
            .step_by(self.interval_minutes.clamp(5, 240) as usize)
            .filter(|&time| !pause.is_some_and(|(start, end)| (start..=end).contains(&time)))
            .filter_map(|time| NaiveTime::from_hms_opt(time / 60, time % 60, 0))
            .collect()
    }

    fn lunch_pause(&self) -> Option<(u32, u32)> {
        if !self.lunch_enabled {
            return None;
        }
        Some((minute(&self.lunch_start)?, minute(&self.lunch_end)?))
    }

    pub fn working(&self, now: NaiveDateTime) -> bool {
        let current = now.hour() * 60 + now.minute();
        self.work_days.contains(&now.weekday().num_days_from_sunday())
            && minute(&self.work_start).zip(minute(&self.work_end)).is_some_and(|(start, end)| {
                (start..end).contains(&current)
            })
            && !self.lunch_pause().is_some_and(|(start, end)| (start..end).contains(&current))
    }

    pub fn next_due(&self, from: NaiveDateTime) -> NaiveDateTime {
        let times = self.reminder_times();
        for offset in 0..=7 {
            let date = from.date() + Duration::days(offset);
            if self.work_days.contains(&date.weekday().num_days_from_sunday()) {
                if let Some(next) = times.iter().map(|&time| date.and_time(time)).find(|&time| time > from) {
                    return next;
                }
            }
        }
        from + Duration::days(1)
    }
}

pub fn now() -> NaiveDateTime {
    Local::now().naive_local()
}

pub fn format_due(due: Option<NaiveDateTime>) -> String {
    due.map_or_else(
        || "尚未启动".into(),
        |due| {
            let pattern = if due.date() == now().date() { "%H:%M" } else { "%m-%d %H:%M" };
            due.format(pattern).to_string()
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::NaiveDate;

    #[test]
    fn legacy_settings_keep_their_choices() {
        let mut config: Config = serde_json::from_str(
            r#"{"IntervalMinutes":25,"WorkDays":[1,3,5],"VerifyStanding":false,"Quotes":["自己的提醒。"]}"#,
        )
        .unwrap();
        config.normalize();
        assert!(!config.verify_standing);
        assert_eq!(config.quotes, ["自己的提醒。"]);
        assert_eq!(config.interval_minutes, 25);
        assert!(config.validate().is_ok());
    }

    #[test]
    fn default_schedule_preserves_lunch_and_weekends() {
        let config = Config::default();
        let friday = NaiveDate::from_ymd_opt(2026, 11, 27).unwrap();
        let after = friday.and_hms_opt(17, 0, 0).unwrap();
        assert_eq!(config.reminder_times().len(), 6);
        assert_eq!(config.next_due(after), (friday + Duration::days(3)).and_hms_opt(10, 0, 0).unwrap());
        assert!(!config.working(friday.and_hms_opt(12, 0, 0).unwrap()));
    }
}
