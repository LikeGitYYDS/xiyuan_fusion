use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct WifiRule {
    enabled: bool,
    allow: Vec<String>,
    block: Vec<String>,
    start: u32,
    end: u32,
    weak_rssi: Option<i32>,
    night_only: bool,
}

fn night(minute: u64, weekday: u64, restore: u64) -> bool {
    let restore = if (1..1380).contains(&restore) {
        restore
    } else {
        450
    };
    minute < restore
        || match weekday {
            0..=4 => minute >= 1380,
            _ => minute >= 1410,
        }
}

fn wifi_decision(
    rule: &WifiRule,
    minute: u32,
    ssid: Option<&str>,
    rssi: Option<i64>,
) -> &'static str {
    if !rule.enabled || rule.start >= 1440 || rule.end >= 1440 {
        return "";
    }
    let active = match rule.start.cmp(&rule.end) {
        std::cmp::Ordering::Less => (rule.start..rule.end).contains(&minute),
        std::cmp::Ordering::Equal => true,
        std::cmp::Ordering::Greater => minute >= rule.start || minute < rule.end,
    };
    if !active {
        return "";
    }
    let Some(name) = ssid.filter(|name| !name.is_empty() && *name != "<unknown ssid>") else {
        return "ssid_unavailable";
    };
    if rule.block.iter().any(|item| item == name || item == "*")
        || !rule.allow.is_empty() && !rule.allow.iter().any(|item| item == name)
    {
        return "ssid";
    }
    if let (Some(threshold), Some(signal)) = (rule.weak_rssi, rssi) {
        if (-95..=-40).contains(&threshold)
            && (-126..0).contains(&signal)
            && signal < i64::from(threshold)
        {
            return "weak";
        }
    }
    ""
}

pub fn evaluate(input: &Value) -> Result<Value, String> {
    let day = input["weekday"]
        .as_u64()
        .filter(|n| *n <= 6)
        .ok_or("星期无效")?;
    let minute = input["minute"]
        .as_u64()
        .filter(|n| *n < 1440)
        .ok_or("分钟无效")?;
    let restore = input["restoreMinute"].as_u64().unwrap_or(450);
    let wifi = serde_json::from_value::<Option<WifiRule>>(input["wifi"].clone())
        .map_err(|_| "Wi-Fi 规则无效")?;
    let is_night = night(minute, day, restore);
    let wifi_reason = wifi
        .as_ref()
        .filter(|rule| !rule.night_only || is_night)
        .map(|rule| {
            wifi_decision(
                rule,
                minute as u32,
                input["ssid"].as_str(),
                input["rssi"].as_i64(),
            )
        })
        .unwrap_or_default();
    Ok(json!({"night": is_night, "wifiReason": wifi_reason}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn carrier_windows_cover_midnight_and_weekend() {
        assert!(!night(1379, 4, 450));
        assert!(night(1380, 4, 450));
        assert!(!night(1409, 5, 450));
        assert!(night(1410, 5, 450));
        assert!(night(0, 6, 450));
        assert!(night(449, 6, 450));
        assert!(!night(450, 6, 450));
        assert!(night(450, 6, 465));
    }

    #[test]
    fn ssid_lists_and_weak_signal_apply_only_within_window() {
        let rule = WifiRule {
            enabled: true,
            start: 1380,
            end: 480,
            allow: vec!["Campus".into()],
            block: vec!["guest".into()],
            weak_rssi: Some(-75),
            night_only: false,
        };
        assert_eq!(
            wifi_decision(&rule, 1380, Some("Campus"), Some(-80)),
            "weak"
        );
        assert_eq!(wifi_decision(&rule, 0, Some("guest"), None), "ssid");
        assert_eq!(wifi_decision(&rule, 0, Some("Campus"), Some(-127)), "");
        assert_eq!(wifi_decision(&rule, 480, Some("guest"), None), "");
        assert_eq!(wifi_decision(&rule, 0, None, None), "ssid_unavailable");
    }
}
