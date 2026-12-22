use std::collections::{HashMap, HashSet};
use std::time::Duration;

use ardia_state::closed::ClosedTab;
use ardia_state::sync_engine::canonical;
use ardia_state::sync_engine::hlc_wall;
use ardia_state::sync_engine::scope::{ScopeState, pull_settled};
use ardia_state::{BrowserState, Millis, ProfileId};

use crate::SyncEngine;
use crate::adapters::pinned::open_tabs::OPEN_TAB;
use crate::adapters::tabs::record_open_tab_closes;
use crate::adapters::{AdapterMemory, CycleContext};

pub type EarlyClose = (ProfileId, String, Millis);

const SLOT: &str = "early-closes";

#[derive(Default)]
struct Waiting {
    closes: HashMap<String, Millis>,
    others_read: bool,
}

#[derive(Default)]
struct AllWaiting(HashMap<ProfileId, Waiting>);

fn with_waiting<T>(cx: &CycleContext, profile: &ProfileId, f: impl FnOnce(&mut Waiting) -> T) -> T {
    let mut memory = cx.memory.lock();
    let all = memory.slot::<AllWaiting>(SLOT);
    f(all.0.entry(profile.clone()).or_default())
}

fn untouched_since(state: &ScopeState, key: &str, closed_at: Millis) -> bool {
    let key = format!("{OPEN_TAB}{key}");
    let (Some(record), Some(base)) = (state.records.get(&key), state.base.get(&key)) else {
        return false;
    };
    *base == canonical(&record.v) && hlc_wall(&record.h) <= closed_at
}

fn forget(cx: &CycleContext, profile: &ProfileId) {
    cx.memory.lock().slot::<AllWaiting>(SLOT).0.remove(profile);
}

pub(crate) fn open_here<'a>(
    s: &'a BrowserState,
    profile: &'a ProfileId,
) -> impl Iterator<Item = &'a str> {
    let tabs = s.tabs.values().filter(move |t| t.profile_id == *profile);
    let parked = s.persisted.parked_pins.get(profile).into_iter();
    let parked = parked.flat_map(|parked| &parked.tabs);
    tabs.map(|t| t.pin_key())
        .chain(parked.map(|pin| pin.id.as_str()))
}

pub(crate) fn tab_key(c: &ClosedTab) -> Option<String> {
    c.pin_key
        .clone()
        .or_else(|| c.tab_id.as_ref().map(|id| id.as_str().to_owned()))
}

pub fn settle(
    cx: &CycleContext,
    profile: &ProfileId,
    state: &ScopeState,
    tabs_sync: bool,
) -> HashSet<String> {
    if !tabs_sync || state.rebase.is_some() {
        forget(cx, profile);
        return HashSet::new();
    }
    let s = cx.host.state();
    let open: HashSet<&str> = open_here(&s, profile).collect();
    let (closed, waiting) = with_waiting(cx, profile, |waiting| {
        waiting.closes.retain(|key, _| !open.contains(key.as_str()));
        if waiting.others_read && pull_settled(state) {
            let decided = std::mem::take(&mut waiting.closes).into_iter();
            let closed = decided
                .filter(|(key, at)| untouched_since(state, key, *at))
                .map(|(key, _)| (profile.clone(), key))
                .collect();
            return (closed, HashSet::new());
        }
        (Vec::new(), waiting.closes.keys().cloned().collect())
    });
    record_open_tab_closes(&mut cx.doc.lock(), &closed);
    waiting
}

pub fn waiting(cx: &CycleContext, profile: &ProfileId) -> HashSet<String> {
    with_waiting(cx, profile, |waiting| {
        waiting.closes.keys().cloned().collect()
    })
}

pub fn note_others_read(cx: &CycleContext, profile: &ProfileId, state: &ScopeState) -> bool {
    with_waiting(cx, profile, |waiting| {
        waiting.others_read = pull_settled(state);
        waiting.others_read && !waiting.closes.is_empty()
    })
}

pub fn closed_since(s: &BrowserState, last_synced_at: Option<Millis>) -> Vec<EarlyClose> {
    let Some(last_synced_at) = last_synced_at else {
        return Vec::new();
    };
    let counts = |c: &&ClosedTab| {
        c.closed_at > last_synced_at
            && !c.pinned_tile
            && !c.small
            && s.windows.contains_key(&c.window_id)
            && s.profiles
                .get(&c.tab.profile_id)
                .is_some_and(|p| p.sync_tabs)
    };
    let entries = s.closed.tabs.iter().filter(counts);
    entries
        .filter_map(|c| Some((c.tab.profile_id.clone(), tab_key(c)?, c.closed_at)))
        .collect()
}

pub fn hold(memory: &mut AdapterMemory, closes: Vec<EarlyClose>) {
    let all = memory.slot::<AllWaiting>(SLOT);
    for (profile, key, at) in closes {
        let waiting = all.0.entry(profile).or_default();
        waiting.others_read = false;
        let known = waiting.closes.entry(key).or_insert(at);
        *known = (*known).max(at);
    }
}

impl SyncEngine {
    pub fn hold_early_closes(&self, mut closes: Vec<EarlyClose>, after_a_pause: bool) {
        if !self.enabled() {
            return;
        }
        if after_a_pause {
            let last_synced_at = self.doc.lock().last_synced_at;
            closes.extend(closed_since(&self.host.state(), last_synced_at));
        }
        if closes.is_empty() {
            return;
        }
        hold(&mut self.memory.lock(), closes);
        self.schedule(Duration::ZERO);
    }
}
