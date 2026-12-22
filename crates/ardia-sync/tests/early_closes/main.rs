mod two_computers;

use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};

use ardia_state::actions::Action;
use ardia_state::sync_engine::scope::start_rebase;
use ardia_state::sync_engine::{SyncRecord, canonical, format_hlc};
use ardia_state::{BrowserState, TabId, WindowId};
use ardia_sync::adapters::pinned::open_tabs::OPEN_TAB;
use ardia_sync::early_closes;

use crate::two_computers::*;

const MINUTE: i64 = 60_000;
const PAGE: &str = "https://page.example/";

struct Early {
    pair: Pair,
    tab: TabId,
    keys: Keys,
}

impl Early {
    fn with_clock_there(off: i64) -> Early {
        let now = Arc::new(AtomicI64::new(START));
        let there = Arc::new(AtomicI64::new(START + off));
        let mut pair = Pair {
            folder: Folder::default(),
            here: Device::new("here", &now),
            there: Device::new("there", &there),
        };
        let window = pair.here.window();
        let tab = pair.here.open(&window, PAGE);
        pair.settle();
        let keys = Keys::from([tab.to_string()]);
        pair.there.assert_open_once(&keys, "arrived");
        let mut early = Early { pair, tab, keys };
        early.pass(2 * HOUR);
        early.pair.here.relaunch();
        early
    }

    fn new() -> Early {
        Early::with_clock_there(0)
    }

    fn pass(&self, time: i64) {
        self.pair.here.now.fetch_add(time, Ordering::SeqCst);
        self.pair.there.now.fetch_add(time, Ordering::SeqCst);
    }

    fn close_here_before_sync(&mut self) {
        let here = &mut self.pair.here;
        let silent = Arc::default();
        here._watch = watch_closes(&here.store, &silent);
        here.act(Action::CloseTabs {
            tabs: vec![self.tab.clone()],
            last_closes_window: false,
        });
        let close = (profile(), self.tab.to_string(), here.now());
        early_closes::hold(&mut here.memory.lock(), vec![close]);
        here._watch = watch_closes(&here.store, &here.doc);
    }

    fn use_there(&self) {
        let state = self.pair.there.state();
        let used = state
            .tabs
            .values()
            .find(|t| t.pin_key() == self.tab.as_str());
        let tab = used.unwrap().id.clone();
        self.pair.there.act(Action::ActivateTab { tab });
    }

    fn assert_open_on_both(&self, when: &str) {
        self.pair.here.assert_open_once(&self.keys, when);
        self.pair.there.assert_open_once(&self.keys, when);
    }

    fn assert_page_open_once_on_both(&self, when: &str) {
        for device in [&self.pair.here, &self.pair.there] {
            let state = device.state();
            let pages = state.tabs.values().filter(|t| t.url == PAGE).count();
            assert_eq!(pages, 1, "{when}: on {}", device.name);
        }
    }

    fn assert_closed_on_both(&self, when: &str) {
        self.pair.here.assert_gone(&self.keys, when);
        self.pair.there.assert_gone(&self.keys, when);
    }
}

#[test]
fn a_tab_nobody_touched_since_is_closed_everywhere() {
    let mut early = Early::new();
    early.close_here_before_sync();
    early.pair.here.sync(&early.pair.folder);
    early
        .pair
        .here
        .assert_gone(&early.keys, "after the first round");
    assert!(early.pair.here.another_round, "the check asks for a round");
    early.pair.here.sync(&early.pair.folder);
    assert!(!early.pair.here.another_round, "and only for one");
    early.pair.settle();
    early.assert_closed_on_both("closed here");
}

#[test]
fn a_tab_used_elsewhere_after_the_close_stays_open_there_and_comes_back() {
    for clock_there in [0, -HOUR, HOUR] {
        let mut early = Early::with_clock_there(clock_there);
        early.close_here_before_sync();
        early.pass(5 * MINUTE);
        early.use_there();
        early.pair.there.sync(&early.pair.folder);
        early.pair.settle();
        early.assert_open_on_both(&format!("clock there {clock_there}"));
    }
}

#[test]
fn a_tab_used_elsewhere_before_the_close_comes_back_once() {
    let mut early = Early::new();
    early.use_there();
    early.pair.there.sync(&early.pair.folder);
    early.pass(5 * MINUTE);
    early.close_here_before_sync();
    early.pair.settle();
    early.assert_open_on_both("used after our last round");
    let state = early.pair.here.state();
    let again = state
        .tabs
        .values()
        .find(|t| t.pin_key() == early.tab.as_str());
    let tabs = vec![again.unwrap().id.clone()];
    early.pair.here.act(Action::CloseTabs {
        tabs,
        last_closes_window: false,
    });
    early.pair.settle();
    early.assert_closed_on_both("closed again");
}

#[test]
fn known_limit_a_tab_only_selected_where_the_clock_is_hours_behind_is_closed_there() {
    let mut early = Early::with_clock_there(-3 * HOUR);
    early.close_here_before_sync();
    early.pass(5 * MINUTE);
    early.use_there();
    early.pair.there.sync(&early.pair.folder);
    early.pair.settle();
    early.assert_closed_on_both("the use left no trace");
    let there = early.pair.there.state();
    let entries = there.closed.tabs.iter().filter_map(|c| {
        let id = c.tab_id.as_ref().map(ToString::to_string);
        c.pin_key.clone().or(id)
    });
    assert!(entries.into_iter().any(|key| early.keys.contains(&key)));
    early.pair.there.act(Action::ReopenClosed { window: None });
    early.pair.settle();
    early.pair.settle();
    early.assert_page_open_once_on_both("brought back there");
}

#[test]
fn nothing_is_closed_until_every_file_has_arrived() {
    let mut early = Early::new();
    early.close_here_before_sync();
    early.pass(5 * MINUTE);
    let arrived = early.pair.folder.files.lock().len();
    early.use_there();
    early.pair.there.sync(&early.pair.folder);
    assert!(early.pair.folder.files.lock().len() > arrived);
    *early.pair.folder.arrived.lock() = Some(arrived);
    for _ in 0..4 {
        early.pair.here.sync(&early.pair.folder);
        assert!(early.pair.here.has_live_record(early.tab.as_str()));
        early.pair.here.assert_gone(&early.keys, "still waiting");
    }
    *early.pair.folder.arrived.lock() = None;
    early.pair.settle();
    early.assert_open_on_both("the file arrived");
}

#[test]
fn a_tab_closed_and_brought_back_elsewhere_stays_open() {
    let mut early = Early::new();
    early.close_here_before_sync();
    early.pass(5 * MINUTE);
    let there = &early.pair.there;
    let state = there.state();
    let tab = state
        .tabs
        .values()
        .find(|t| t.pin_key() == early.tab.as_str());
    let tabs = vec![tab.unwrap().id.clone()];
    there.act(Action::CloseTabs {
        tabs,
        last_closes_window: false,
    });
    early.pair.there.sync(&early.pair.folder);
    let id = early
        .pair
        .there
        .state()
        .closed
        .tabs
        .last()
        .unwrap()
        .id
        .clone();
    early
        .pair
        .there
        .act(Action::RestoreClosed { id, window: None });
    early.pair.there.sync(&early.pair.folder);
    early.pair.settle();
    early.assert_page_open_once_on_both("brought back");
}

#[test]
fn a_tab_reopened_here_before_sync_stays_open() {
    let mut early = Early::new();
    early.close_here_before_sync();
    let id = early
        .pair
        .here
        .state()
        .closed
        .tabs
        .last()
        .unwrap()
        .id
        .clone();
    early
        .pair
        .here
        .act(Action::RestoreClosed { id, window: None });
    early.pair.settle();
    early.assert_page_open_once_on_both("reopened");
}

#[test]
fn a_session_that_does_not_match_closes_nothing() {
    let mut early = Early::new();
    early.close_here_before_sync();
    start_rebase(&mut early.pair.here.scope, None);
    early.pair.settle();
    early.pair.there.assert_open_once(&early.keys, "in doubt");
}

fn read_before_a_crash_but_never_shown(change: impl FnOnce(&mut SyncRecord, i64)) {
    let mut early = Early::new();
    early.close_here_before_sync();
    let here = &mut early.pair.here;
    let closed_at = here.now();
    let key = format!("{OPEN_TAB}{}", early.tab);
    change(here.scope.records.get_mut(&key).unwrap(), closed_at);
    for _ in 0..4 {
        here.sync(&early.pair.folder);
    }
    assert!(here.has_live_record(early.tab.as_str()), "not deleted");
    here.assert_open_once(&early.keys, "it comes back");
}

#[test]
fn state_set_directly_a_change_read_before_a_crash_keeps_the_tab() {
    read_before_a_crash_but_never_shown(|record, closed_at| {
        record.v["t"] = "Another page".into();
        record.h = format_hlc(closed_at - HOUR, 0, "there");
    });
}

#[test]
fn state_set_directly_a_newer_stamp_read_before_a_crash_keeps_the_tab() {
    read_before_a_crash_but_never_shown(|record, closed_at| {
        record.h = format_hlc(closed_at + 1, 0, "there");
    });
}

impl Early {
    fn cleared_and_brought_back_there() -> Early {
        let mut early = Early::new();
        let window = early.pair.there.window();
        early.pair.there.act(Action::ClearUnpinned {
            window: window.clone(),
        });
        early.pair.settle();
        early.assert_closed_on_both("cleared there");
        early.pass(5 * MINUTE);
        early.pair.there.act(Action::UndoClear { window });
        early.pair.settle();
        early.assert_open_on_both("brought back there");
        early
    }

    fn tab_here(&self) -> TabId {
        let state = self.pair.here.state();
        let tab = state
            .tabs
            .values()
            .find(|t| self.keys.contains(t.pin_key()));
        tab.unwrap().id.clone()
    }

    fn end_a_pause_with_an_old_time(&mut self) -> Keys {
        let here = &mut self.pair.here;
        here.relaunch();
        let read = early_closes::closed_since(&here.state(), Some(START));
        let keys = read.iter().map(|(_, key, _)| key.clone()).collect();
        early_closes::hold(&mut here.memory.lock(), read);
        self.pair.settle();
        keys
    }
}

#[test]
fn an_old_close_read_again_after_a_pause_spares_a_tab_only_cleaned_here() {
    let mut early = Early::cleared_and_brought_back_there();
    let tab = early.tab_here();
    let cleaned = early.pair.here.clean(vec![tab]);
    assert_eq!(cleaned, early.keys, "cleaned here only");
    early.pair.settle();
    let key = format!("{OPEN_TAB}{}", early.tab);
    let scope = &early.pair.here.scope;
    let same = scope.base.get(&key) == Some(&canonical(&scope.records[&key].v));
    assert!(same, "the last state survives the clean-up");
    let read = early.end_a_pause_with_an_old_time();
    assert_eq!(read, early.keys, "the old entry is read again");
    let there = &early.pair.there;
    there.assert_open_once(&early.keys, "wanted there");
    early.pair.here.assert_gone(&early.keys, "cleaned here");
}

#[test]
fn an_old_close_read_again_after_a_pause_spares_a_tab_whose_window_closed_here() {
    let mut early = Early::cleared_and_brought_back_there();
    let window = early.pair.here.window();
    early.pair.here.act(Action::CloseWindow { window });
    early.pair.settle();
    early.end_a_pause_with_an_old_time();
    let there = &early.pair.there;
    there.assert_open_once(&early.keys, "wanted there");
}

#[test]
fn a_tab_already_closed_elsewhere_leads_to_nothing() {
    let mut early = Early::new();
    early.close_here_before_sync();
    let state = early.pair.there.state();
    let mut tabs = state.tabs.values();
    let tab = tabs.find(|t| early.keys.contains(t.pin_key())).unwrap();
    let tabs = vec![tab.id.clone()];
    early.pair.there.act(Action::CloseTabs {
        tabs,
        last_closes_window: false,
    });
    early.pair.there.sync(&early.pair.folder);
    let key = format!("{OPEN_TAB}{}", early.tab);
    let deleted = early.pair.there.scope.records[&key].h.clone();
    early.pair.settle();
    early.assert_closed_on_both("closed on both");
    let after = &early.pair.there.scope.records[&key].h;
    assert_eq!(*after, deleted, "no second deletion was sent");
    let closes = early.pair.here.doc.lock().extra.get("tabCloses").cloned();
    assert_eq!(closes, None, "no close waits to be sent");
}

#[test]
fn the_later_of_two_closes_counts() {
    let mut early = Early::new();
    early.close_here_before_sync();
    let earlier = (profile(), early.tab.to_string(), START - HOUR);
    early_closes::hold(&mut early.pair.here.memory.lock(), vec![earlier]);
    early.pair.settle();
    early.assert_closed_on_both("the earlier time doesn't replace it");
}

#[test]
fn holding_the_same_close_twice_does_no_harm() {
    let mut early = Early::new();
    early.close_here_before_sync();
    let close = (profile(), early.tab.to_string(), early.pair.here.now());
    early.pair.settle();
    early.assert_closed_on_both("closed");
    early_closes::hold(&mut early.pair.here.memory.lock(), vec![close]);
    early.pair.settle();
    early.assert_closed_on_both("held again");
}

#[test]
fn only_clear_closes_since_the_last_round_are_read_from_recently_closed() {
    let mut early = Early::new();
    let before = early.pair.here.now();
    early.pass(MINUTE);
    early.close_here_before_sync();
    let state = early.pair.here.state();
    let read = |s: &BrowserState, since| -> Keys {
        let closes = early_closes::closed_since(s, since).into_iter();
        closes.map(|(_, key, _)| key).collect()
    };
    assert_eq!(read(&state, Some(before)), early.keys);
    assert_eq!(read(&state, Some(early.pair.here.now())), Keys::new());
    assert_eq!(read(&state, None), Keys::new());
    type Edit = fn(&mut BrowserState);
    let unclear: [(&str, Edit); 4] = [
        ("an unloaded pin", |s| {
            Arc::make_mut(&mut s.closed).tabs[0].pinned_tile = true;
        }),
        ("a small window", |s| {
            Arc::make_mut(&mut s.closed).tabs[0].small = true;
        }),
        ("a window that is gone", |s| {
            Arc::make_mut(&mut s.closed).tabs[0].window_id = WindowId::new("gone");
        }),
        ("open tabs aren't synced", |s| {
            let profiles = Arc::make_mut(&mut s.profiles);
            Arc::make_mut(profiles.get_mut(&profile()).unwrap()).sync_tabs = false;
        }),
    ];
    for (what, edit) in unclear {
        let mut s = (*state).clone();
        edit(&mut s);
        assert_eq!(read(&s, Some(before)), Keys::new(), "{what}");
    }
}
