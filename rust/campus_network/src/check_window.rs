use serde::Deserialize;

#[derive(Deserialize)]
pub struct CheckWindow {
    weekdays: Vec<u8>,
    start: u16,
    end: u16,
}

pub fn allows_check(groups: &[CheckWindow], weekday: u8, minute: u16) -> Option<bool> {
    if weekday > 6
        || minute >= 1440
        || groups.len() > 14
        || groups.iter().any(|group| {
            group.weekdays.is_empty()
                || group.weekdays.iter().any(|day| *day > 6)
                || group.start >= group.end
                || group.end > 1440
        })
    {
        return None;
    }
    let allowed = groups.is_empty()
        || groups.iter()
            .find(|group| group.weekdays.contains(&weekday))
            .is_some_and(|group| (group.start..group.end).contains(&minute));
    crate::logging::emit(
        crate::logging::Level::Trace,
        "monitor_window",
        format_args!("weekday={weekday} minute={minute} allowed={allowed}"),
    );
    Some(allowed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn weekday_groups_apply_distinct_end_times() {
        let groups = serde_json::from_str::<Vec<CheckWindow>>(
            r#"[{"weekdays":[0,1,2,3,4],"start":470,"end":1380},
                 {"weekdays":[5,6],"start":470,"end":1410}]"#,
        )
        .unwrap();
        assert_eq!(allows_check(&groups, 4, 1380), Some(false));
        assert_eq!(allows_check(&groups, 6, 1380), Some(true));
        assert_eq!(allows_check(&groups, 6, 1410), Some(false));
    }

    #[test]
    fn uncovered_day_is_quiet_and_empty_config_uses_default() {
        let groups = serde_json::from_str::<Vec<CheckWindow>>(
            r#"[{"weekdays":[1],"start":0,"end":1440}]"#,
        )
        .unwrap();
        assert_eq!(allows_check(&groups, 3, 20), Some(false));
        assert_eq!(allows_check(&groups, 1, 1439), Some(true));
        assert_eq!(allows_check(&[], 3, 20), Some(true));
        assert_eq!(allows_check(&[], 3, 1440), None);
    }
}
