//! Human-readable numbers, in the tmux status bar's style: "23%", "1.4/7.6 GB", "↑12 kB/s".

use crate::model::Clock;

const WEEKDAYS: [&str; 7] = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
const MONTHS: [&str; 12] = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];

pub fn date(c: &Clock) -> String {
    let wd = WEEKDAYS.get(c.weekday as usize).copied().unwrap_or("?");
    let mon = MONTHS.get(c.month.wrapping_sub(1) as usize).copied().unwrap_or("?");
    format!("{wd} {} {mon} {}", c.day, c.year)
}

pub fn hm(c: &Clock) -> String {
    format!("{:02}:{:02}", c.hour, c.minute)
}

/// Bytes as GB with one decimal below 10 GB: "1.4", "57".
pub fn gb(bytes: u64) -> String {
    let g = bytes as f64 / (1u64 << 30) as f64;
    if g < 10.0 {
        format!("{g:.1}")
    } else {
        format!("{g:.0}")
    }
}

/// "1.4/7.6 GB"
pub fn usage(used: u64, total: u64) -> String {
    format!("{}/{} GB", gb(used), gb(total))
}

pub fn pct(used: u64, total: u64) -> f32 {
    if total == 0 {
        0.0
    } else {
        (used as f64 * 100.0 / total as f64) as f32
    }
}

/// Transfer rate: "0 B/s", "980 B/s", "12 kB/s", "3.4 MB/s".
pub fn rate(bps: f64) -> String {
    let bps = bps.max(0.0);
    if bps < 1_000.0 {
        format!("{bps:.0} B/s")
    } else if bps < 1_000_000.0 {
        format!("{:.0} kB/s", bps / 1_000.0)
    } else {
        format!("{:.1} MB/s", bps / 1_000_000.0)
    }
}

/// A span of time, two units at most: "now", "45s", "12m", "2h 05m", "3d 4h".
pub fn span(secs: u64) -> String {
    match secs {
        0..=9 => "now".into(),
        10..=59 => format!("{secs}s"),
        60..=3_599 => format!("{}m", secs / 60),
        3_600..=86_399 => format!("{}h {:02}m", secs / 3_600, secs % 3_600 / 60),
        _ => format!("{}d {}h", secs / 86_400, secs % 86_400 / 3_600),
    }
}

/// "2.4 GHz" / "5 GHz" / "6 GHz" from a channel frequency.
pub fn band(freq_mhz: u32) -> &'static str {
    match freq_mhz {
        0..=2_999 => "2.4 GHz",
        3_000..=5_924 => "5 GHz",
        _ => "6 GHz",
    }
}

/// Local "HH:MM" of a unix time (the dashboard's own time zone).
pub fn local_hm(unix: u64) -> String {
    hm(&crate::collect::local_clock(unix))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn spans_keep_two_units_at_most() {
        assert_eq!(span(0), "now");
        assert_eq!(span(45), "45s");
        assert_eq!(span(12 * 60 + 30), "12m");
        assert_eq!(span(2 * 3_600 + 5 * 60), "2h 05m");
        assert_eq!(span(3 * 86_400 + 4 * 3_600 + 59), "3d 4h");
    }

    #[test]
    fn rates_and_sizes() {
        assert_eq!(rate(-1.0), "0 B/s");
        assert_eq!(rate(980.0), "980 B/s");
        assert_eq!(rate(12_400.0), "12 kB/s");
        assert_eq!(rate(3_400_000.0), "3.4 MB/s");
        assert_eq!(usage(1_480 << 20, 7_812 << 20), "1.4/7.6 GB");
        assert_eq!(gb(57_300 << 20), "56");
        assert_eq!(pct(1, 4), 25.0);
        assert_eq!(pct(1, 0), 0.0);
    }

    #[test]
    fn dates_and_bands() {
        let c = Clock { hour: 9, minute: 5, second: 0, weekday: 0, day: 29, month: 11, year: 2026 };
        assert_eq!(date(&c), "Sun 29 Nov 2026");
        assert_eq!(hm(&c), "09:05");
        assert_eq!(band(2_437), "2.4 GHz");
        assert_eq!(band(5_180), "5 GHz");
        assert_eq!(band(5_955), "6 GHz");
    }
}
