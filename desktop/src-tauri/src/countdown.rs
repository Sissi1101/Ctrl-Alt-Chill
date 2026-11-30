use std::time::{Duration, Instant};

#[derive(Clone, Copy)]
pub enum Countdown {
    Waiting,
    Running(Instant),
    Paused(Duration),
}

impl Countdown {
    pub fn start_or_resume(&mut self, now: Instant, initial: Duration) -> bool {
        let remaining = match *self {
            Self::Waiting => initial,
            Self::Paused(remaining) => remaining,
            Self::Running(_) => return false,
        };
        *self = Self::Running(now + remaining);
        true
    }

    pub fn pause(&mut self, now: Instant) -> bool {
        if let Self::Running(deadline) = *self {
            if deadline > now {
                *self = Self::Paused(deadline - now);
                return true;
            }
        }
        false
    }

    pub fn seconds_left(self, now: Instant) -> Option<u64> {
        let remaining = match self {
            Self::Waiting => return None,
            Self::Running(deadline) => deadline.saturating_duration_since(now),
            Self::Paused(remaining) => remaining,
        };
        Some(round_seconds_up(remaining))
    }
}

pub fn round_seconds_up(duration: Duration) -> u64 {
    duration.as_secs() + u64::from(duration.subsec_nanos() != 0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pausing_preserves_even_partial_seconds_across_repeated_cycles() {
        let start = Instant::now();
        let duration = Duration::from_secs(5);
        let mut timer = Countdown::Waiting;
        assert!(!timer.pause(start));
        assert!(timer.start_or_resume(start, duration));
        assert!(!timer.start_or_resume(start + Duration::from_secs(1), duration));
        assert!(timer.pause(start + Duration::from_millis(2_350)));
        assert_eq!(timer.seconds_left(start + Duration::from_secs(60)), Some(3));
        let resumed = start + Duration::from_secs(61);
        assert!(timer.start_or_resume(resumed, duration));
        assert!(timer.pause(resumed + Duration::from_millis(1_400)));
        assert_eq!(timer.seconds_left(resumed + Duration::from_secs(30)), Some(2));
        let resumed = resumed + Duration::from_secs(31);
        assert!(timer.start_or_resume(resumed, duration));
        assert_eq!(timer.seconds_left(resumed + Duration::from_millis(1_249)), Some(1));
        assert_eq!(timer.seconds_left(resumed + Duration::from_millis(1_250)), Some(0));
        assert!(!timer.pause(resumed + Duration::from_millis(1_250)));
    }
}
