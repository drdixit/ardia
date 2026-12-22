use std::collections::BTreeSet;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};

use ardia_state::actions::{Action, NewTab, Outcome, Topics};
use ardia_state::ids::IdGen;
use ardia_state::persistence::session::{LoadOptions, SessionData, session_from_doc};
use ardia_state::sync::{ProfileLink, SyncDoc};
use ardia_state::sync_engine::Clock;
use ardia_state::sync_engine::scope::{
    Listing, ScopeOptions, ScopeState, SyncScopeArgs, Transport, TransportError, sync_scope,
};
use ardia_state::windows::WindowKind;
use ardia_state::{BrowserState, BrowserStore, Interest, ProfileId, Subscription, TabId, WindowId};
use ardia_sync::adapters::pinned;
use ardia_sync::adapters::pinned::open_tabs::{OPEN_TAB, closed_open_tabs};
use ardia_sync::adapters::tabs::record_open_tab_closes;
use ardia_sync::adapters::{AdapterMemory, CycleContext, CycleView, DeviceDetails};
use ardia_sync::early_closes;
use ardia_sync::host::SyncHost;
use parking_lot::Mutex;
use serde_json::Value;

pub const START: i64 = 1_795_000_000_000;
pub const SYNC_EVERY: i64 = 15_000;
pub const HOUR: i64 = 60 * 60 * 1000;
pub const HOME: &str = "file:///home.html";

pub type Keys = BTreeSet<String>;

pub fn profile() -> ProfileId {
    ProfileId::default_profile()
}

fn restoring() -> LoadOptions {
    LoadOptions {
        restore_session: Some(true),
        ..LoadOptions::default()
    }
}

#[derive(Default)]
pub struct Folder {
    pub files: Mutex<Vec<(String, String)>>,
    pub arrived: Mutex<Option<usize>>,
    pub written: AtomicI64,
}

impl Transport for Folder {
    fn write(&self, _scope: &str, payload: &str) -> Result<String, TransportError> {
        let id = format!("F{:025}", self.written.fetch_add(1, Ordering::SeqCst));
        self.files.lock().push((id.clone(), payload.to_owned()));
        Ok(id)
    }

    fn read(&self, _scope: &str, known: &[String]) -> Result<Listing, TransportError> {
        let mut listing = Listing::default();
        let arrived = self.arrived.lock().unwrap_or(usize::MAX);
        for (at, (id, payload)) in self.files.lock().iter().enumerate() {
            listing.present.push(id.clone());
            if at >= arrived {
                listing.pending.push(id.clone());
                continue;
            }
            if !known.contains(id) {
                listing.files.push((id.clone(), payload.clone()));
            }
        }
        Ok(listing)
    }

    fn remove(&self, _scope: &str, ids: &[String]) -> Result<(), TransportError> {
        self.files.lock().retain(|(id, _)| !ids.contains(id));
        Ok(())
    }
}

pub struct Device {
    pub name: &'static str,
    pub store: Arc<BrowserStore>,
    pub doc: Arc<Mutex<SyncDoc>>,
    pub scope: ScopeState,
    pub clock: Clock,
    pub memory: Arc<Mutex<AdapterMemory>>,
    pub now: Arc<AtomicI64>,
    pub launches: usize,
    pub another_round: bool,
    pub _watch: Subscription,
}

pub fn watch_closes(store: &BrowserStore, doc: &Arc<Mutex<SyncDoc>>) -> Subscription {
    let before = Mutex::new(store.read(BrowserState::tab_diff_snapshot));
    let doc = Arc::clone(doc);
    let topics = Topics::TABS
        | Topics::PROFILES
        | Topics::GROUPS
        | Topics::WINDOWS
        | Topics::PINS
        | Topics::FOCUS;
    store.subscribe(Interest::Topics(topics), move |update| {
        let next = update.state.tab_diff_snapshot();
        let prev = std::mem::replace(&mut *before.lock(), next);
        let closes = closed_open_tabs(&prev, &update.state, false);
        record_open_tab_closes(&mut doc.lock(), &closes);
    })
}

fn launch(state: BrowserState, ids: &str, now: &Arc<AtomicI64>) -> Arc<BrowserStore> {
    let clock = Arc::clone(now);
    Arc::new(BrowserStore::in_memory_with_clock(
        state,
        IdGen::with_launch(ids),
        move || clock.load(Ordering::SeqCst),
    ))
}

impl Device {
    pub fn new(name: &'static str, now: &Arc<AtomicI64>) -> Device {
        let fresh = SessionData::fresh(LoadOptions::default());
        let mut state = BrowserState::from_session(fresh, now.load(Ordering::SeqCst));
        let profiles = Arc::make_mut(&mut state.profiles);
        Arc::make_mut(profiles.get_mut(&profile()).unwrap()).sync_tabs = true;
        let store = launch(state, name, now);
        let mut doc = SyncDoc {
            enabled: true,
            device_id: Some(name.into()),
            ..SyncDoc::default()
        };
        let link = ProfileLink {
            sync_id: "shared".into(),
            enabled: true,
            extra: Default::default(),
        };
        doc.profiles.insert(profile().to_string(), link);
        let doc = Arc::new(Mutex::new(doc));
        let wall = Arc::clone(now);
        let device = Device {
            name,
            _watch: watch_closes(&store, &doc),
            store,
            doc,
            scope: ScopeState::default(),
            clock: Clock::with_clock(name, None, Arc::new(move || wall.load(Ordering::SeqCst))),
            memory: Arc::default(),
            now: Arc::clone(now),
            launches: 1,
            another_round: false,
        };
        device.open_window();
        device
    }

    pub fn now(&self) -> i64 {
        self.now.load(Ordering::SeqCst)
    }

    pub fn state(&self) -> Arc<BrowserState> {
        self.store.snapshot()
    }

    pub fn act(&self, action: Action) -> Outcome {
        self.store.dispatch(action).unwrap()
    }

    pub fn open_window(&self) -> WindowId {
        let opened = self.act(Action::OpenWindow {
            kind: WindowKind::Main,
            profile: Some(profile()),
            url: Some(HOME.into()),
            frame: None,
        });
        opened.window.unwrap()
    }

    pub fn window(&self) -> WindowId {
        self.state().window_order[0].clone()
    }

    pub fn open(&self, window: &WindowId, url: &str) -> TabId {
        let opened = self.act(Action::NewTab {
            window: window.clone(),
            tab: NewTab {
                url: Some(url.into()),
                background: true,
                ..NewTab::default()
            },
        });
        opened.tab.unwrap()
    }

    pub fn keys(&self) -> Vec<String> {
        let state = self.state();
        let web = state
            .tabs
            .values()
            .filter(|t| t.url.starts_with("https://"));
        web.map(|t| t.pin_key().to_owned()).collect()
    }

    pub fn clean(&self, tabs: Vec<TabId>) -> Keys {
        let before: Keys = self.keys().into_iter().collect();
        self.act(Action::CleanUpTabs { tabs });
        let after: Keys = self.keys().into_iter().collect();
        before.difference(&after).cloned().collect()
    }

    pub fn open_again(&self, gone: &Keys) -> Keys {
        self.keys()
            .into_iter()
            .filter(|k| gone.contains(k))
            .collect()
    }

    pub fn assert_gone(&self, gone: &Keys, when: &str) {
        let back = self.open_again(gone);
        assert!(back.is_empty(), "{when}: {back:?} open on {}", self.name);
    }

    pub fn assert_open_once(&self, keys: &Keys, when: &str) {
        for key in keys {
            let copies = self.keys().iter().filter(|k| *k == key).count();
            assert_eq!(copies, 1, "{when}: {key} on {}", self.name);
        }
    }

    pub fn has_live_record(&self, key: &str) -> bool {
        let record = self.scope.records.get(&format!("{OPEN_TAB}{key}"));
        record.is_some_and(|r| !r.v.is_null())
    }

    pub fn relaunch(&mut self) {
        let saved: Value = serde_json::from_str(&self.state().session_json()).unwrap();
        let Value::Object(saved) = saved else {
            panic!("the saved session is an object");
        };
        let (data, _) = session_from_doc(saved, restoring());
        let state = BrowserState::from_session(data, self.now());
        self.launches += 1;
        let ids = format!("{}-{}", self.name, self.launches);
        self.store = launch(state, &ids, &self.now);
        self._watch = watch_closes(&self.store, &self.doc);
        self.memory = Arc::default();
    }

    pub fn sync(&mut self, folder: &Folder) {
        self.now.fetch_add(SYNC_EVERY, Ordering::SeqCst);
        let host = SyncHost::detached(Arc::clone(&self.store));
        let cx = CycleContext {
            view: CycleView::live(&host),
            host,
            doc: Arc::clone(&self.doc),
            device_id: self.name.into(),
            device_name: self.name.into(),
            app_records: Default::default(),
            memory: Arc::clone(&self.memory),
            details: DeviceDetails::default(),
            removed_profile_keys: Default::default(),
            removed_device_keys: Default::default(),
            keys: None,
        };
        pinned::prepare_scope(&cx, &profile(), &mut self.scope);
        let mut adapters = pinned::adapters(&cx, &profile(), true);
        let wall = Arc::clone(&self.now);
        let now = move || wall.load(Ordering::SeqCst);
        sync_scope(SyncScopeArgs {
            scope: "p:shared",
            state: &mut self.scope,
            transport: folder,
            adapters: &mut adapters,
            clock: &mut self.clock,
            device: self.name,
            now: &now,
            options: ScopeOptions::default(),
        })
        .unwrap();
        self.another_round = early_closes::note_others_read(&cx, &profile(), &self.scope);
    }
}

pub struct Pair {
    pub folder: Folder,
    pub here: Device,
    pub there: Device,
}

impl Pair {
    pub fn settle(&mut self) {
        for _ in 0..3 {
            self.here.sync(&self.folder);
            self.there.sync(&self.folder);
        }
    }
}
