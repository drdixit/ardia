use std::collections::{BTreeMap, BTreeSet};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use ardia_app::sync_engine::SyncEngine;
use ardia_app::sync_engine::choices::DRIVE_CLEANUP_PENDING;
use ardia_app::sync_engine::keys::FileKeyStore;
use ardia_app::sync_engine::phrase_entropy;
use ardia_app::sync_engine::store::codec::LOCK;
use ardia_app::sync_engine::store::migrate::current_doc;
use ardia_app::sync_engine::store::{RealFs, store_root};
use ardia_app::sync_engine::ui_bridge;
use ardia_app::sync_engine::vault::PlainFolders;
use ardia_app::{AppCoordinator, CoordinatorConfig};
use ardia_engine::MockBrowserEngine;
use ardia_state::actions::{NewTab, ProfilePatch};
use ardia_state::ids::IdGen;
use ardia_state::model::TabPin;
use ardia_state::sync_api::google_drive_location;
use ardia_state::windows::WindowKind;
use ardia_state::{Action, BrowserState, BrowserStore, ProfileId, WindowId};
use ardia_ui::UiHost;
use ardia_ui::host::SyncCommand;
use ardia_ui::sync_api::{
    KEPT_WHILE_PAUSED, NOT_SYNCING, PAUSED_AFTER_CRASHES, PAUSED_UNTIL_ITS_TRY, PhraseText,
    SyncAction, SyncAnswer, SyncReply, SyncState,
};
use serde_json::json;

use crate::common::{fresh_state, poll_until, pump_until};

mod moved_pins;

const KEY: &str = "sync-key-dev";
const COUNT: &str = "launch-sync.json";

fn unstarted(dir: &Path) -> Arc<AppCoordinator> {
    unstarted_with(dir, "syncpause", fresh_state())
}

fn unstarted_with(dir: &Path, launch: &str, state: BrowserState) -> Arc<AppCoordinator> {
    AppCoordinator::new(
        Arc::new(BrowserStore::in_memory(state, IdGen::with_launch(launch))),
        Arc::new(MockBrowserEngine::started()),
        CoordinatorConfig {
            data_dir: Some(dir.to_path_buf()),
            scratch: true,
            ..CoordinatorConfig::default()
        },
    )
}

fn coordinator(dir: &Path) -> Arc<AppCoordinator> {
    started(unstarted(dir))
}

fn started(app: Arc<AppCoordinator>) -> Arc<AppCoordinator> {
    app.start();
    app.pump();
    app
}

fn sync_is_on(dir: &Path) {
    let doc = json!({"v": 1, "enabled": true, "folder": dir.join("not-mounted"), "deviceId": "dev",
        "profiles": {"default": {"syncId": "s1", "enabled": true}}});
    std::fs::write(dir.join("sync.json"), doc.to_string()).unwrap();
}

fn files_in(dir: &Path) -> Vec<PathBuf> {
    let mut files = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        match entry.file_type() {
            Ok(kind) if kind.is_dir() => files.extend(files_in(&entry.path())),
            Ok(kind) if kind.is_file() && entry.file_name() != LOCK => files.push(entry.path()),
            _ => {}
        }
    }
    files
}

fn copy_what_a_crash_leaves(from: &Path, to: &Path) {
    for file in files_in(from) {
        let target = to.join(file.strip_prefix(from).unwrap());
        std::fs::create_dir_all(target.parent().unwrap()).unwrap();
        match std::fs::copy(&file, &target) {
            Err(problem) if problem.kind() != std::io::ErrorKind::NotFound => {
                panic!("{}: {problem}", file.display())
            }
            _ => {}
        }
    }
}

fn sync_files(dir: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    let mut files = files_in(&store_root(dir));
    files.extend([dir.join("sync.json"), dir.join(COUNT)]);
    files
        .into_iter()
        .map(|file| (file.clone(), std::fs::read(file).unwrap()))
        .collect()
}

#[test]
fn a_start_after_two_that_crashed_with_sync_loaded_leaves_sync_alone() {
    let dirs = [(); 3].map(|()| tempfile::tempdir().unwrap());
    offline_sync(dirs[0].path());
    let mut crashed = Vec::new();
    for pair in dirs.windows(2) {
        let app = coordinator(pair[0].path());
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        copy_what_a_crash_leaves(pair[0].path(), pair[1].path());
        crashed.push(app);
    }
    let dir = dirs[2].path();
    let left = sync_files(dir);
    let app = coordinator(dir);
    pump_until(&app, |app| ui_bridge::shared_folders(app).is_some());
    assert!(
        ui_bridge::running(&app).is_none(),
        "the start after two crashed ones loaded sync"
    );
    app.begin_shutdown();
    assert_eq!(sync_files(dir), left);
}

fn after_two_crashes(dir: &Path) {
    std::fs::write(dir.join(COUNT), json!({"unfinishedLoads": 2}).to_string()).unwrap();
}

fn unfinished(dir: &Path) -> Option<u64> {
    let saved = std::fs::read(dir.join(COUNT)).ok()?;
    serde_json::from_slice::<serde_json::Value>(&saved).unwrap()["unfinishedLoads"].as_u64()
}

fn offline_sync(dir: &Path) {
    sync_is_on(dir);
    std::fs::write(dir.join(KEY), [7u8; 32]).unwrap();
}

fn paused_start(dir: &Path) -> Arc<AppCoordinator> {
    paused(coordinator(dir))
}

fn paused(app: Arc<AppCoordinator>) -> Arc<AppCoordinator> {
    pump_until(&app, |app| ui_bridge::shared_folders(app).is_some());
    assert!(ui_bridge::running(&app).is_none());
    assert_eq!(app.sync_status().engine.state, SyncState::Paused);
    app
}

fn answer(app: &AppCoordinator, action: SyncAction) -> SyncAnswer {
    answer_to(app, app.sync_action(action))
}

fn answer_to(app: &AppCoordinator, reply: SyncReply) -> SyncAnswer {
    let reply = std::cell::RefCell::new(reply);
    let got = std::cell::RefCell::new(None);
    pump_until(app, |_| {
        if let Some(answer) = reply.borrow_mut().try_recv().expect("an answer") {
            got.replace(Some(answer));
        }
        got.borrow().is_some()
    });
    got.into_inner().unwrap()
}

#[test]
fn only_a_start_that_ends_while_sync_settles_stays_counted() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    for damaged in ["{not json", ""] {
        std::fs::write(dir.path().join(COUNT), damaged).unwrap();
        let app = coordinator(dir.path());
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        assert_eq!(unfinished(dir.path()), Some(1));
        app.begin_shutdown();
        assert!(!dir.path().join(COUNT).exists(), "a clean quit counts");
    }
}

fn turn_on(app: &AppCoordinator, folder: &Path) {
    let folder = folder.join("Ardia Sync").to_string_lossy().into_owned();
    let answer = answer(app, SyncAction::TurnOn { folder });
    assert!(matches!(answer, SyncAnswer::Done), "{answer:?}");
}

#[test]
fn a_start_with_sync_off_leaves_no_count_and_the_next_one_counts() {
    let dir = tempfile::tempdir().unwrap();
    let folder = tempfile::tempdir().unwrap();
    let start = || {
        let app = coordinator(dir.path());
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        app
    };
    for turns_on in [false, false, true] {
        let app = start();
        assert_eq!(
            unfinished(dir.path()),
            None,
            "sync is off, so no count is left"
        );
        if turns_on {
            turn_on(&app, folder.path());
        }
        app.begin_shutdown();
        assert!(!dir.path().join(COUNT).exists());
    }
    let app = start();
    assert_eq!(unfinished(dir.path()), Some(1));
    app.begin_shutdown();
}

#[test]
fn a_paused_start_says_why_and_only_settings_reads_the_document() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let app = paused_start(dir.path());
    app.sync_command(SyncCommand::FirstRefresh);
    for _ in 0..60 {
        app.pump();
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    let status = app.sync_status();
    assert!(status.loaded && status.enabled);
    assert_eq!(status.engine.state, SyncState::Paused);
    assert_eq!(status.engine.error.as_deref(), Some(PAUSED_UNTIL_ITS_TRY));
    assert_eq!(status.folder, None, "the sidebar never reads the document");

    app.sync_command(SyncCommand::Refresh);
    pump_until(&app, |app| app.sync_status().folder.is_some());
    let status = app.sync_status();
    assert_eq!(status.data_types.get("bookmarks"), Some(&true));
    assert_eq!(status.engine.state, SyncState::Paused);
    assert!(status.engine.folder_info.is_some());
    assert!(matches!(
        answer(&app, SyncAction::RecoveryWords),
        SyncAnswer::Failed(why) if why == NOT_SYNCING
    ));
    assert!(ui_bridge::running(&app).is_none());
    app.begin_shutdown();
    assert!(!store_root(dir.path()).exists());
    assert_eq!(unfinished(dir.path()), Some(2));
}

#[test]
fn sync_now_that_never_finishes_a_round_leaves_the_next_start_paused() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let app = paused_start(dir.path());
    assert!(matches!(
        answer(&app, SyncAction::SyncNow),
        SyncAnswer::Flag(true)
    ));
    assert!(ui_bridge::running(&app).is_some());
    pump_until(&app, |app| {
        app.sync_status().engine.state == SyncState::Offline
    });
    assert_eq!(unfinished(dir.path()), Some(2));
    app.begin_shutdown();
    assert_eq!(unfinished(dir.path()), Some(2));
    paused_start(dir.path()).begin_shutdown();
}

fn is_updated(app: &AppCoordinator) -> bool {
    app.sync_status().engine.state == SyncState::Updated
}

fn pin(app: &AppCoordinator, url: &str) {
    let store = app.store();
    let window = store
        .dispatch(Action::OpenWindow {
            kind: WindowKind::Main,
            profile: Some(ProfileId::new("default")),
            url: Some(url.to_owned()),
            frame: None,
        })
        .unwrap()
        .window
        .unwrap();
    let state = store.snapshot();
    let tab = state.windows[&window]
        .tab_ids
        .iter()
        .find(|tab| state.tabs[*tab].url == url)
        .cloned()
        .unwrap();
    store
        .dispatch(Action::SetPin {
            tab,
            pin: Some(TabPin::Row),
        })
        .unwrap();
}

fn pins(app: &AppCoordinator) -> BTreeSet<String> {
    let state = app.store().snapshot();
    let shown = state
        .tabs
        .values()
        .filter(|tab| tab.pin.is_some())
        .map(|tab| tab.pinned_url.clone().unwrap_or_else(|| tab.url.clone()));
    let parked = state
        .persisted
        .parked_pins
        .values()
        .flat_map(|parked| parked.tabs.iter().map(|tab| tab.snapshot.url.clone()));
    shown.chain(parked).collect()
}

fn sync_until(apps: &[&AppCoordinator], what: &str, done: impl Fn() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(40);
    while !done() {
        assert!(Instant::now() < deadline, "timed out: {what}");
        for app in apps {
            drop(app.sync_action(SyncAction::SyncNow));
        }
        for _ in 0..10 {
            apps.iter().for_each(|app| {
                app.pump();
            });
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

#[test]
fn sync_now_ends_the_pause_and_both_computers_get_each_others_changes() {
    const HERE: &str = "https://pinned-here.example/";
    const THERE: &str = "https://pinned-there.example/";
    let [here, there, folder] = [(); 3].map(|()| tempfile::tempdir().unwrap());
    let app = coordinator(here.path());
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    turn_on(&app, folder.path());
    pump_until(&app, is_updated);
    let words = ui_bridge::running(&app).unwrap().recovery_words().unwrap();

    let other = started(unstarted_with(there.path(), "other", fresh_state()));
    pump_until(&other, |app| ui_bridge::running(app).is_some());
    let shared = folder.path().join("Ardia Sync");
    let joined = answer(
        &other,
        SyncAction::EnterPhrase {
            folder: shared.to_string_lossy().into_owned(),
            phrase: PhraseText(words.join(" ")),
        },
    );
    assert!(matches!(joined, SyncAnswer::Phrase(Ok(()))), "{joined:?}");
    sync_until(&[&app, &other], "both computers sync", || {
        is_updated(&app) && is_updated(&other)
    });
    let session = (*app.store().snapshot()).clone();
    app.begin_shutdown();
    after_two_crashes(here.path());

    let app = paused(started(unstarted_with(here.path(), "paused", session)));
    pin(&app, HERE);
    pin(&other, THERE);
    let synced = other.sync_status().last_synced_at;
    sync_until(&[&other], "the other computer syncs", || {
        other.sync_status().last_synced_at > synced
    });
    app.pump();
    assert!(!pins(&app).contains(THERE), "nothing arrives while paused");
    assert_eq!(unfinished(here.path()), Some(2));

    assert!(matches!(
        answer(&app, SyncAction::SyncNow),
        SyncAnswer::Flag(true)
    ));
    let both = BTreeSet::from([HERE.to_owned(), THERE.to_owned()]);
    sync_until(&[&app, &other], "each change reaches the other", || {
        pins(&app) == both && pins(&other) == both
    });
    pump_until(&app, |_| !here.path().join(COUNT).exists());
    let session = (*app.store().snapshot()).clone();
    app.begin_shutdown();

    let app = started(unstarted_with(here.path(), "after", session));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    assert_eq!(unfinished(here.path()), Some(1), "an ordinary start");
    pump_until(&app, is_updated);
    assert_eq!(pins(&app), both);
    app.begin_shutdown();
    other.begin_shutdown();
    assert!(!here.path().join(COUNT).exists());
}

fn contents(dir: &Path) -> BTreeMap<PathBuf, Vec<u8>> {
    files_in(dir)
        .into_iter()
        .map(|file| (file.clone(), std::fs::read(file).unwrap()))
        .collect()
}

fn set_up(dir: &Path, folder: &Path) -> String {
    let app = coordinator(dir);
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    turn_on(&app, folder);
    pump_until(&app, is_updated);
    let words = ui_bridge::running(&app).unwrap().recovery_words().unwrap();
    app.begin_shutdown();
    words.join(" ")
}

fn setups_in(folder: &Path) -> BTreeSet<PathBuf> {
    std::fs::read_dir(folder.join("Ardia Sync"))
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
        .map(|entry| entry.path())
        .collect()
}

fn keys_in(dir: &Path) -> Vec<PathBuf> {
    let mut files = files_in(dir);
    files.retain(|file| {
        file.file_name()
            .is_some_and(|name| name.to_string_lossy().starts_with("sync-key-"))
    });
    files
}

fn write_old_document(from: &Path, to: &Path, words: &str) {
    let doc = current_doc(&RealFs, from).unwrap().unwrap();
    let key = to.join(format!("sync-key-{}", doc.device_id.as_deref().unwrap()));
    let entropy = phrase_entropy(words).unwrap();
    std::fs::write(key, &entropy[..]).unwrap();
    std::fs::write(to.join("sync.json"), doc.to_value().to_string()).unwrap();
}

#[test]
fn neither_the_pause_nor_stopping_deletes_anything_shared() {
    let dir = tempfile::tempdir().unwrap();
    let folder = tempfile::tempdir().unwrap();
    set_up(dir.path(), folder.path());
    let shared = contents(folder.path());
    assert!(!shared.is_empty());
    after_two_crashes(dir.path());
    let app = paused_start(dir.path());
    let stopped = answer(&app, SyncAction::Stop { delete_data: false });
    assert!(matches!(stopped, SyncAnswer::Done), "{stopped:?}");
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    app.begin_shutdown();
    assert_eq!(contents(folder.path()), shared);
}

#[test]
fn deleting_the_data_while_paused_never_loads_sync_and_takes_only_this_setup() {
    const PIN: &str = "https://stays.example/";
    for old_document in [false, true] {
        let [first, older, other, folder] = [(); 4].map(|()| tempfile::tempdir().unwrap());
        let words = set_up(first.path(), folder.path());
        let mine = setups_in(folder.path());
        set_up(other.path(), folder.path());
        let theirs = &setups_in(folder.path()) - &mine;
        assert_eq!((mine.len(), theirs.len()), (1, 1));
        let kept = contents(theirs.first().unwrap());
        let dir = if old_document {
            write_old_document(first.path(), older.path(), &words);
            older.path()
        } else {
            first.path()
        };
        after_two_crashes(dir);

        let app = paused_start(dir);
        pin(&app, PIN);
        let reply = app.sync_action(SyncAction::Stop { delete_data: true });
        let deleted = poll_until(|| setups_in(folder.path()) == theirs);
        assert!(deleted, "the shared data is still there");
        assert!(ui_bridge::running(&app).is_none(), "sync was loaded for it");
        let done = answer_to(&app, reply);
        assert!(matches!(done, SyncAnswer::Done), "{done:?}");
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        assert!(!app.sync_status().enabled);
        assert_eq!(contents(theirs.first().unwrap()), kept);
        assert_eq!(keys_in(dir), Vec::<PathBuf>::new());
        assert_eq!(pins(&app), BTreeSet::from([PIN.to_owned()]));
        assert_eq!(unfinished(dir), None);
        app.begin_shutdown();
    }
}

#[test]
fn deleting_without_the_key_changes_nothing_until_sync_now_and_the_phrase() {
    let dir = tempfile::tempdir().unwrap();
    let folder = tempfile::tempdir().unwrap();
    let words = set_up(dir.path(), folder.path());
    for key in keys_in(dir.path()) {
        std::fs::remove_file(key).unwrap();
    }
    after_two_crashes(dir.path());
    let app = paused_start(dir.path());
    let before = [folder.path(), &store_root(dir.path())].map(contents);
    let refused = answer(&app, SyncAction::Stop { delete_data: true });
    assert!(
        matches!(&refused, SyncAnswer::Failed(why) if why == KEPT_WHILE_PAUSED),
        "{refused:?}"
    );
    assert_eq!(app.sync_status().engine.state, SyncState::Paused);
    let after = [folder.path(), &store_root(dir.path())].map(contents);
    assert_eq!(after, before);
    assert_eq!(unfinished(dir.path()), Some(2));

    answer(&app, SyncAction::SyncNow);
    pump_until(&app, |app| {
        app.sync_status().engine.state == SyncState::Locked
    });
    let shared = folder.path().join("Ardia Sync");
    let entered = answer(
        &app,
        SyncAction::EnterPhrase {
            folder: shared.to_string_lossy().into_owned(),
            phrase: PhraseText(words),
        },
    );
    assert!(matches!(entered, SyncAnswer::Phrase(Ok(()))), "{entered:?}");
    assert_eq!(setups_in(folder.path()).len(), 1);
    let deleted = answer(&app, SyncAction::Stop { delete_data: true });
    assert!(matches!(deleted, SyncAnswer::Done), "{deleted:?}");
    assert_eq!(setups_in(folder.path()), BTreeSet::new());
    pump_until(&app, |app| !app.sync_status().enabled);
    app.begin_shutdown();
    assert_eq!(
        unfinished(dir.path()),
        None,
        "sync is off, so nothing pauses"
    );
}

#[test]
fn deleting_from_a_drive_that_cannot_be_reached_waits_and_says_so() {
    let dir = tempfile::tempdir().unwrap();
    let doc = json!({"v": 1, "enabled": true, "folder": google_drive_location("someone"), "deviceId": "dev"});
    std::fs::write(dir.path().join("sync.json"), doc.to_string()).unwrap();
    std::fs::write(dir.path().join(KEY), [7u8; 32]).unwrap();
    let app = coordinator(dir.path());
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    app.begin_shutdown();
    after_two_crashes(dir.path());

    let app = paused_start(dir.path());
    let waits = answer(&app, SyncAction::Stop { delete_data: true });
    assert!(
        matches!(&waits, SyncAnswer::Failed(why) if why == DRIVE_CLEANUP_PENDING),
        "{waits:?}"
    );
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    assert!(!app.sync_status().enabled);
    app.begin_shutdown();
    assert!(!keys_in(dir.path()).is_empty(), "the key waits too");
    let off = current_doc(&RealFs, dir.path()).unwrap().unwrap();
    assert_eq!((off.enabled, off.folder), (false, None));
    assert_eq!(unfinished(dir.path()), None);
}

#[test]
fn deleting_the_data_waits_for_a_folder_that_is_away_even_over_a_crash() {
    for crashed in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        let folder = tempfile::tempdir().unwrap();
        set_up(dir.path(), folder.path());
        let mine = setups_in(folder.path());
        let [here, away] = ["Ardia Sync", "away"].map(|name| folder.path().join(name));
        std::fs::rename(&here, &away).unwrap();
        after_two_crashes(dir.path());
        let app = paused_start(dir.path());
        let waits = answer(&app, SyncAction::Stop { delete_data: true });
        assert!(matches!(waits, SyncAnswer::Done), "{waits:?}");
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        assert!(!app.sync_status().enabled);
        app.begin_shutdown();
        assert!(!keys_in(dir.path()).is_empty(), "the key waits too");
        std::fs::rename(&away, &here).unwrap();

        let app = if crashed {
            after_two_crashes(dir.path());
            let app = paused_start(dir.path());
            assert_eq!(setups_in(folder.path()), mine, "nothing loads by itself");
            app.sync_command(SyncCommand::Refresh);
            pump_until(&app, |app| !app.sync_status().enabled);
            answer(&app, SyncAction::FolderInfo(None));
            app
        } else {
            coordinator(dir.path())
        };
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        assert_eq!(setups_in(folder.path()), BTreeSet::new());
        assert_eq!(keys_in(dir.path()), Vec::<PathBuf>::new());
        app.begin_shutdown();
    }
}

#[test]
fn a_pause_never_keeps_sync_that_is_off_from_being_turned_on() {
    let dir = tempfile::tempdir().unwrap();
    let off = json!({"v": 1, "enabled": false});
    std::fs::write(dir.path().join("sync.json"), off.to_string()).unwrap();
    after_two_crashes(dir.path());
    let app = paused_start(dir.path());
    app.sync_command(SyncCommand::Refresh);
    pump_until(&app, |app| !app.sync_status().enabled);
    let folder = answer(&app, SyncAction::FolderInfo(None));
    assert!(matches!(folder, SyncAnswer::Folder(Some(_))), "{folder:?}");
    assert!(ui_bridge::running(&app).is_some());
    assert_eq!(unfinished(dir.path()), None);
    app.begin_shutdown();
}

#[test]
fn stop_syncing_without_the_key_ends_the_pause_even_after_sync_now() {
    for resumed in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        sync_is_on(dir.path());
        after_two_crashes(dir.path());
        let app = paused_start(dir.path());
        if resumed {
            answer(&app, SyncAction::SyncNow);
            pump_until(&app, |app| {
                app.sync_status().engine.state == SyncState::Locked
            });
            assert_eq!(unfinished(dir.path()), Some(2));
        }
        let stopped = answer(&app, SyncAction::Stop { delete_data: false });
        assert!(matches!(stopped, SyncAnswer::Done), "{stopped:?}");
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        pump_until(&app, |app| !app.sync_status().enabled);
        let forgotten = poll_until(|| unfinished(dir.path()).is_none());
        assert!(forgotten, "sync is off, but the next start would be paused");
        app.begin_shutdown();
        assert_eq!(unfinished(dir.path()), None);
    }
}

struct HeldTime {
    start: Instant,
    passed: Duration,
}

impl HeldTime {
    fn paused(dir: &Path) -> (Arc<AppCoordinator>, Self) {
        let app = unstarted(dir);
        let time = Self::held(&app);
        (paused(started(app)), time)
    }

    fn held(app: &AppCoordinator) -> Self {
        let start = Instant::now();
        app.set_clock(move || start);
        Self {
            start,
            passed: Duration::ZERO,
        }
    }

    fn pass(&mut self, app: &AppCoordinator, seconds: u64) {
        self.passed += Duration::from_secs(seconds);
        let now = self.start + self.passed;
        app.set_clock(move || now);
        for _ in 0..40 {
            app.pump();
            app.poll_parked();
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

fn why(app: &AppCoordinator) -> Option<String> {
    app.sync_status().engine.error
}

fn saved_count(dir: &Path) -> serde_json::Value {
    serde_json::from_slice(&std::fs::read(dir.join(COUNT)).unwrap()).unwrap()
}

fn tried(dir: &Path) -> bool {
    saved_count(dir)["triedBy"].is_string()
}

#[test]
fn the_third_start_gets_sync_running_again_without_a_click() {
    let dir = tempfile::tempdir().unwrap();
    let folder = tempfile::tempdir().unwrap();
    set_up(dir.path(), folder.path());
    after_two_crashes(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    assert_eq!(why(&app).as_deref(), Some(PAUSED_UNTIL_ITS_TRY));
    time.pass(&app, 119);
    assert!(ui_bridge::running(&app).is_none(), "tried too early");
    assert!(!tried(dir.path()));
    time.pass(&app, 1);
    pump_until(&app, is_updated);
    time.pass(&app, 119);
    assert!(tried(dir.path()), "a round alone doesn't prove it is safe");
    time.pass(&app, 1);
    pump_until(&app, |_| !dir.path().join(COUNT).exists());
    app.begin_shutdown();

    let app = coordinator(dir.path());
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    assert_eq!(unfinished(dir.path()), Some(1), "an ordinary start");
    app.begin_shutdown();
}

#[test]
fn a_try_that_crashes_is_the_only_one_of_its_version() {
    let [tries, after] = [(); 2].map(|()| tempfile::tempdir().unwrap());
    offline_sync(tries.path());
    after_two_crashes(tries.path());
    let (crashed, mut time) = HeldTime::paused(tries.path());
    time.pass(&crashed, 120);
    pump_until(&crashed, |app| ui_bridge::running(app).is_some());
    copy_what_a_crash_leaves(tries.path(), after.path());

    for _ in 0..2 {
        let left = sync_files(after.path());
        let (app, mut time) = HeldTime::paused(after.path());
        assert_eq!(why(&app).as_deref(), Some(PAUSED_AFTER_CRASHES));
        for _ in 0..3 {
            time.pass(&app, 120);
        }
        assert!(ui_bridge::running(&app).is_none(), "tried a second time");
        app.begin_shutdown();
        assert_eq!(sync_files(after.path()), left);
    }

    let mut count = saved_count(after.path());
    count["triedBy"] = json!("0.0.1");
    std::fs::write(after.path().join(COUNT), count.to_string()).unwrap();
    let (app, mut time) = HeldTime::paused(after.path());
    assert_eq!(why(&app).as_deref(), Some(PAUSED_UNTIL_ITS_TRY));
    time.pass(&app, 119);
    assert!(ui_bridge::running(&app).is_none(), "not right at the start");
    time.pass(&app, 1);
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    app.begin_shutdown();
    crashed.begin_shutdown();
}

#[test]
fn a_clean_quit_during_the_try_takes_back_only_its_note() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let left = saved_count(dir.path());
    for _ in 0..2 {
        let (app, mut time) = HeldTime::paused(dir.path());
        time.pass(&app, 120);
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        assert!(tried(dir.path()));
        app.begin_shutdown();
        assert_eq!(saved_count(dir.path()), left);
    }
}

#[test]
fn a_clean_quit_after_a_round_of_the_try_ends_the_pause() {
    let dir = tempfile::tempdir().unwrap();
    let folder = tempfile::tempdir().unwrap();
    set_up(dir.path(), folder.path());
    after_two_crashes(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    time.pass(&app, 120);
    pump_until(&app, is_updated);
    app.begin_shutdown();
    assert!(!dir.path().join(COUNT).exists());
}

#[test]
fn sync_now_just_before_the_try_loads_sync_only_once() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    time.pass(&app, 119);
    let clicked = answer(&app, SyncAction::SyncNow);
    assert!(matches!(clicked, SyncAnswer::Flag(true)), "{clicked:?}");
    let loaded = ui_bridge::running(&app).unwrap();
    time.pass(&app, 1);
    assert!(Arc::ptr_eq(&loaded, &ui_bridge::running(&app).unwrap()));
    assert!(!tried(dir.path()), "Sync Now isn't the try");
    app.begin_shutdown();
}

#[test]
fn the_time_since_the_start_never_clears_the_note_of_the_try() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    time.pass(&app, 120);
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    for _ in 0..2 {
        time.pass(&app, 59);
        assert!(tried(dir.path()), "a crash now would be tried again");
    }
    time.pass(&app, 2);
    pump_until(&app, |_| !dir.path().join(COUNT).exists());
    app.begin_shutdown();
}

#[test]
fn a_quit_in_a_pause_changes_nothing() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let left = saved_count(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    time.pass(&app, 119);
    app.begin_shutdown();
    time.pass(&app, 120);
    assert!(ui_bridge::running(&app).is_none());
    assert_eq!(saved_count(dir.path()), left);
}

#[test]
fn a_try_that_cannot_be_noted_never_comes() {
    let dir = tempfile::tempdir().unwrap();
    offline_sync(dir.path());
    after_two_crashes(dir.path());
    let (app, mut time) = HeldTime::paused(dir.path());
    std::fs::remove_file(dir.path().join(COUNT)).unwrap();
    std::fs::create_dir(dir.path().join(COUNT)).unwrap();
    time.pass(&app, 120);
    pump_until(&app, |app| {
        why(app).as_deref() == Some(PAUSED_AFTER_CRASHES)
    });
    time.pass(&app, 240);
    assert!(ui_bridge::running(&app).is_none());
    app.begin_shutdown();
}

#[test]
fn the_try_comes_after_a_refused_deletion_but_never_after_a_stop() {
    for stops in [false, true] {
        let dir = tempfile::tempdir().unwrap();
        sync_is_on(dir.path());
        after_two_crashes(dir.path());
        let (app, mut time) = HeldTime::paused(dir.path());
        let answer = answer(
            &app,
            SyncAction::Stop {
                delete_data: !stops,
            },
        );
        assert_eq!(matches!(answer, SyncAnswer::Done), stops, "{answer:?}");
        time.pass(&app, 120);
        let state = if stops {
            SyncState::Off
        } else {
            SyncState::Locked
        };
        pump_until(&app, |app| {
            ui_bridge::running(app).is_some_and(|engine| engine.status().state == state)
        });
        assert_eq!(dir.path().join(COUNT).exists(), !stops);
        app.begin_shutdown();
    }
}

#[cfg(unix)]
mod held_while_loading {
    use std::fs::File;
    use std::os::unix::fs::OpenOptionsExt;

    use super::*;

    fn key_that_never_answers(dir: &Path) {
        let made = std::process::Command::new("mkfifo")
            .arg(dir.join(KEY))
            .status()
            .expect("mkfifo runs");
        assert!(made.success());
    }

    fn hold_the_load_at_its_key(dir: &Path) -> File {
        hold_the_load_while(dir, || {})
    }

    fn hold_the_load_while(dir: &Path, pump: impl Fn()) -> File {
        let mut held = None;
        let loading = poll_until(|| {
            pump();
            held = std::fs::OpenOptions::new()
                .write(true)
                .custom_flags(libc::O_NONBLOCK)
                .open(dir.join(KEY))
                .ok();
            held.is_some()
        });
        assert!(loading, "the start never began loading sync");
        held.unwrap()
    }

    #[test]
    fn a_start_after_two_that_crashed_while_loading_sync_leaves_sync_alone() {
        let first = tempfile::tempdir().unwrap();
        let second = tempfile::tempdir().unwrap();
        let third = tempfile::tempdir().unwrap();
        sync_is_on(first.path());
        let mut crashed = Vec::new();
        for (dir, next) in [(&first, &second), (&second, &third)] {
            key_that_never_answers(dir.path());
            let app = coordinator(dir.path());
            let held = hold_the_load_at_its_key(dir.path());
            assert!(!store_root(dir.path()).exists());
            copy_what_a_crash_leaves(dir.path(), next.path());
            crashed.push((app, held));
        }
        std::fs::write(third.path().join(KEY), [7u8; 32]).unwrap();
        let saved = std::fs::read(third.path().join("sync.json")).unwrap();

        let app = coordinator(third.path());
        pump_until(&app, |app| ui_bridge::shared_folders(app).is_some());

        assert!(
            !store_root(third.path()).exists(),
            "the start after two crashed ones opened the sync store"
        );
        assert!(ui_bridge::running(&app).is_none());
        app.begin_shutdown();
        assert!(!store_root(third.path()).exists());
        assert_eq!(
            std::fs::read(third.path().join("sync.json")).unwrap(),
            saved
        );
        assert!(third.path().join(KEY).exists());
    }

    #[test]
    fn a_load_that_waits_for_its_key_counts_as_alive_after_two_minutes() {
        let dir = tempfile::tempdir().unwrap();
        sync_is_on(dir.path());
        key_that_never_answers(dir.path());
        let app = unstarted(dir.path());
        let mut time = HeldTime::held(&app);
        let app = started(app);
        let held = hold_the_load_while(dir.path(), || {
            app.pump();
        });
        app.pump();
        time.pass(&app, 119);
        assert_eq!(unfinished(dir.path()), Some(1));
        time.pass(&app, 1);
        pump_until(&app, |_| !dir.path().join(COUNT).exists());
        assert!(ui_bridge::running(&app).is_none(), "sync is still loading");
        drop(held);
        app.begin_shutdown();
    }

    #[test]
    fn a_deletion_that_is_still_running_puts_the_try_off() {
        let dir = tempfile::tempdir().unwrap();
        sync_is_on(dir.path());
        key_that_never_answers(dir.path());
        after_two_crashes(dir.path());
        let (app, mut time) = HeldTime::paused(dir.path());
        let deletion = app.sync_action(SyncAction::Stop { delete_data: true });
        let looking_for_the_key = hold_the_load_at_its_key(dir.path());
        time.pass(&app, 240);
        assert!(!tried(dir.path()), "tried while sync was being deleted");
        drop(looking_for_the_key);
        let refused = answer_to(&app, deletion);
        assert!(matches!(refused, SyncAnswer::Failed(_)), "{refused:?}");
        for _ in 0..10 {
            if tried(dir.path()) {
                break;
            }
            time.pass(&app, 60);
        }
        let held = hold_the_load_while(dir.path(), || {
            app.pump();
        });
        app.pump();
        assert!(tried(dir.path()));
        time.pass(&app, 120);
        pump_until(&app, |_| !dir.path().join(COUNT).exists());
        drop(held);
        app.begin_shutdown();
    }

    #[test]
    fn the_try_is_noted_before_anything_of_sync_loads() {
        let dir = tempfile::tempdir().unwrap();
        sync_is_on(dir.path());
        key_that_never_answers(dir.path());
        after_two_crashes(dir.path());
        let (app, mut time) = HeldTime::paused(dir.path());
        assert!(!tried(dir.path()));
        time.pass(&app, 120);
        let held = hold_the_load_while(dir.path(), || {
            app.pump();
        });
        assert!(tried(dir.path()), "a crash now would be tried again");
        assert!(ui_bridge::running(&app).is_none(), "sync is still loading");
        drop(held);
        app.begin_shutdown();
    }

    #[test]
    fn the_sidebar_gets_its_first_status_while_sync_is_still_loading() {
        for asks_before_the_start in [true, false] {
            let dir = tempfile::tempdir().unwrap();
            sync_is_on(dir.path());
            key_that_never_answers(dir.path());
            let app = unstarted(dir.path());
            if asks_before_the_start {
                app.sync_command(SyncCommand::FirstRefresh);
                assert!(!app.sync_status().loaded);
            }
            app.start();
            app.pump();
            let held = hold_the_load_at_its_key(dir.path());
            if !asks_before_the_start {
                app.sync_command(SyncCommand::FirstRefresh);
            }
            pump_until(&app, |app| app.sync_status().loaded);
            assert!(app.sync_status().folder.is_some());
            assert!(ui_bridge::running(&app).is_none(), "sync is still loading");
            assert_eq!(unfinished(dir.path()), Some(1), "counted before it is read");
            drop(held);
            app.begin_shutdown();
        }
    }
}

const KEPT: &str = "https://kept.example/";
const CLOSED: &str = "https://closed.example/";

fn open_page(app: &AppCoordinator, url: &str) {
    let store = app.store();
    let profile = ProfileId::new("default");
    let window = store.snapshot().main_window_for(Some(&profile)).cloned();
    let tab = NewTab {
        url: Some(url.to_owned()),
        background: true,
        ..NewTab::default()
    };
    let window = window.expect("a window");
    store.dispatch(Action::NewTab { window, tab }).unwrap();
}

fn close_page(app: &AppCoordinator, url: &str) {
    let state = app.store().snapshot();
    let tab = state.tabs.values().find(|tab| tab.url == url).unwrap();
    let tabs = vec![tab.id.clone()];
    let close = Action::CloseTabs {
        tabs,
        last_closes_window: false,
    };
    app.store().dispatch(close).unwrap();
}

fn pages(app: &AppCoordinator) -> BTreeSet<String> {
    let state = app.store().snapshot();
    let urls = state.tabs.values().map(|tab| tab.url.clone());
    urls.filter(|url| url == KEPT || url == CLOSED).collect()
}

struct SharedTabs {
    here: tempfile::TempDir,
    _others: [tempfile::TempDir; 2],
    other: Arc<AppCoordinator>,
    session: BrowserState,
}

fn two_computers_share_their_tabs() -> SharedTabs {
    two_computers(true)
}

fn two_computers(open_tabs: bool) -> SharedTabs {
    let [here, there, folder] = [(); 3].map(|()| tempfile::tempdir().unwrap());
    let app = coordinator(here.path());
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    turn_on(&app, folder.path());
    pump_until(&app, is_updated);
    let profile = ProfileId::new("default");
    let patch = ProfilePatch {
        sync_tabs: Some(open_tabs),
        ..ProfilePatch::default()
    };
    let update = Action::UpdateProfile {
        profile: profile.clone(),
        patch,
    };
    app.store().dispatch(update).unwrap();
    let engine = ui_bridge::running(&app).unwrap();
    let switched = engine.set_open_tabs_synced(&profile, open_tabs);
    assert!(switched, "All Open Tabs: {open_tabs}");
    open_page(&app, KEPT);
    open_page(&app, CLOSED);
    let words = engine.recovery_words().unwrap();
    drop(engine);
    let other = started(unstarted_with(there.path(), "other", fresh_state()));
    pump_until(&other, |app| ui_bridge::running(app).is_some());
    let shared = folder.path().join("Ardia Sync");
    let join = SyncAction::EnterPhrase {
        folder: shared.to_string_lossy().into_owned(),
        phrase: PhraseText(words.join(" ")),
    };
    let joined = answer(&other, join);
    assert!(matches!(joined, SyncAnswer::Phrase(Ok(()))), "{joined:?}");
    sync_until(&[&app, &other], "the tabs reach the other computer", || {
        is_updated(&other) && (!open_tabs || pages(&other).len() == 2)
    });
    let session = (*app.store().snapshot()).clone();
    app.begin_shutdown();
    SharedTabs {
        here,
        _others: [there, folder],
        other,
        session,
    }
}

fn assert_closed_everywhere(app: &AppCoordinator, other: &AppCoordinator) {
    let kept = BTreeSet::from([KEPT.to_owned()]);
    sync_until(&[app, other], "the close reaches both computers", || {
        pages(app) == kept && pages(other) == kept
    });
}

#[test]
fn a_tab_closed_while_sync_was_paused_is_closed_everywhere_after_sync_now() {
    for quits_in_the_pause in [false, true] {
        let shared = two_computers_share_their_tabs();
        let dir = shared.here.path();
        after_two_crashes(dir);
        let before = contents(&store_root(dir));
        assert!(!before.is_empty(), "sync has saved something");
        let start = |name, session| paused(started(unstarted_with(dir, name, session)));
        let mut app = start("paused", shared.session.clone());
        close_page(&app, CLOSED);
        if quits_in_the_pause {
            let session = (*app.store().snapshot()).clone();
            app.begin_shutdown();
            app = start("paused-again", session);
        }
        let after = contents(&store_root(dir));
        assert_eq!(after, before, "a pause touches nothing of sync's");
        assert_eq!(
            pages(&shared.other),
            both_pages(),
            "nothing sent in a pause"
        );
        assert!(matches!(
            answer(&app, SyncAction::SyncNow),
            SyncAnswer::Flag(true)
        ));
        assert_closed_everywhere(&app, &shared.other);
        app.begin_shutdown();
        shared.other.begin_shutdown();
    }
}

#[test]
fn a_tab_closed_before_sync_has_loaded_is_closed_everywhere() {
    let shared = two_computers_share_their_tabs();
    let app = started(unstarted_with(
        shared.here.path(),
        "ordinary",
        shared.session.clone(),
    ));
    assert!(ui_bridge::running(&app).is_none(), "sync isn't there yet");
    close_page(&app, CLOSED);
    assert_closed_everywhere(&app, &shared.other);
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

fn rounds(apps: &[&AppCoordinator], count: usize) {
    for _ in 0..count {
        let synced = |app: &AppCoordinator| app.sync_status().last_synced_at;
        let before: Vec<_> = apps.iter().map(|app| synced(app)).collect();
        sync_until(apps, "a round on each computer", || {
            apps.iter()
                .zip(&before)
                .all(|(app, before)| synced(app) > *before)
        });
    }
}

fn both_pages() -> BTreeSet<String> {
    BTreeSet::from([KEPT.to_owned(), CLOSED.to_owned()])
}

fn sync_now(app: &AppCoordinator) {
    let reply = answer(app, SyncAction::SyncNow);
    assert!(matches!(reply, SyncAnswer::Flag(true)), "{reply:?}");
}

impl SharedTabs {
    fn dir(&self) -> &Path {
        self.here.path()
    }

    fn start_paused(&self, name: &str, session: BrowserState) -> Arc<AppCoordinator> {
        after_two_crashes(self.dir());
        paused(started(unstarted_with(self.dir(), name, session)))
    }

    fn start_paused_with_time_held(
        &self,
        name: &str,
        session: BrowserState,
    ) -> (Arc<AppCoordinator>, HeldTime) {
        after_two_crashes(self.dir());
        let app = unstarted_with(self.dir(), name, session);
        let time = HeldTime::held(&app);
        (paused(started(app)), time)
    }

    fn quit(&self, app: &AppCoordinator) -> BrowserState {
        let session = (*app.store().snapshot()).clone();
        app.begin_shutdown();
        session
    }
}

#[test]
fn the_last_tab_closing_its_window_in_a_pause_closes_nothing_elsewhere() {
    for quits_in_the_pause in [false, true] {
        let shared = two_computers_share_their_tabs();
        let mut app = shared.start_paused("paused", shared.session.clone());
        let state = app.store().snapshot();
        for window in state.windows.values() {
            let close = Action::CloseTabs {
                tabs: window.tab_ids.to_vec(),
                last_closes_window: true,
            };
            app.store().dispatch(close).unwrap();
        }
        let state = app.store().snapshot();
        assert!(pages(&app).is_empty(), "every tab is closed here");
        let left = state.windows.values().any(|w| w.kind == WindowKind::Main);
        assert!(!left, "the window closed with its last tab");
        if quits_in_the_pause {
            let session = shared.quit(&app);
            app = shared.start_paused("paused-again", session);
        }
        sync_now(&app);
        rounds(&[&app, &shared.other], 3);
        assert_eq!(pages(&shared.other), both_pages(), "tabs elsewhere");
        app.begin_shutdown();
        shared.other.begin_shutdown();
    }
}

#[test]
fn stopping_sync_in_a_pause_forgets_the_closes() {
    for delete_data in [false, true] {
        let shared = two_computers_share_their_tabs();
        let app = shared.start_paused("paused", shared.session.clone());
        close_page(&app, CLOSED);
        let stopped = answer(&app, SyncAction::Stop { delete_data });
        assert!(matches!(stopped, SyncAnswer::Done), "{stopped:?}");
        pump_until(&app, |app| {
            ui_bridge::running(app).is_some_and(|engine| !engine.enabled())
        });
        for _ in 0..20 {
            drop(shared.other.sync_action(SyncAction::SyncNow));
            app.pump();
            shared.other.pump();
            std::thread::sleep(Duration::from_millis(20));
        }
        assert_eq!(pages(&shared.other), both_pages(), "deletes: {delete_data}");
        app.begin_shutdown();
        shared.other.begin_shutdown();
    }
}

#[test]
fn a_deletion_that_was_refused_keeps_the_closes() {
    let shared = two_computers_share_their_tabs();
    let app = shared.start_paused("paused", shared.session.clone());
    close_page(&app, CLOSED);
    let keys: Vec<_> = keys_in(shared.dir())
        .into_iter()
        .map(|key| (key.clone(), std::fs::read(&key).unwrap()))
        .collect();
    assert!(!keys.is_empty(), "sync has a key here");
    for (key, _) in &keys {
        std::fs::remove_file(key).unwrap();
    }
    let refused = answer(&app, SyncAction::Stop { delete_data: true });
    assert!(matches!(refused, SyncAnswer::Failed(_)), "{refused:?}");
    for (key, saved) in &keys {
        std::fs::write(key, saved).unwrap();
    }
    sync_now(&app);
    assert_closed_everywhere(&app, &shared.other);
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

fn forget_the_last_round(dir: &Path, session: BrowserState) {
    let store = BrowserStore::in_memory(session, IdGen::with_launch("edits"));
    let engine = SyncEngine::with_parts(
        dir,
        true,
        Arc::new(store),
        None,
        Box::new(FileKeyStore::new(dir)),
        Arc::new(PlainFolders),
        "edits".into(),
        Default::default(),
    );
    engine.prepare();
    engine.edit_doc(|doc, _| {
        doc.last_synced_at = Some(1);
        doc.extra.insert("savedWithTheTime".into(), json!(true));
        true
    });
    assert!(engine.shutdown(), "the edit is saved");
}

fn closed_here_then_brought_back_there(shared: &SharedTabs) -> BrowserState {
    let app = started(unstarted_with(
        shared.dir(),
        "closes",
        shared.session.clone(),
    ));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    close_page(&app, CLOSED);
    assert_closed_everywhere(&app, &shared.other);
    rounds(&[&app], 1);
    let session = shared.quit(&app);
    forget_the_last_round(shared.dir(), session.clone());
    let saved = current_doc(&RealFs, shared.dir()).unwrap().unwrap();
    assert_eq!(saved.last_synced_at, Some(1), "as after skipped data");
    let listed = session.closed.tabs.iter().any(|c| c.tab.url == CLOSED);
    assert!(listed, "the close is in Recently Closed here");

    let state = shared.other.store().snapshot();
    let entry = state.closed.tabs.iter().find(|c| c.tab.url == CLOSED);
    let id = entry
        .expect("the tab is in Recently Closed there")
        .id
        .clone();
    let undo = Action::RestoreClosed { id, window: None };
    shared.other.store().dispatch(undo).unwrap();
    rounds(&[&shared.other], 2);
    session
}

#[test]
fn simulated_skipped_data_an_ordinary_start_never_reads_recently_closed() {
    let shared = two_computers_share_their_tabs();
    let session = closed_here_then_brought_back_there(&shared);
    let app = started(unstarted_with(shared.dir(), "ordinary", session));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    rounds(&[&app, &shared.other], 3);
    assert_eq!(pages(&shared.other), both_pages(), "tabs elsewhere");
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

#[test]
fn simulated_skipped_data_a_pause_closes_no_tab_that_was_brought_back_there() {
    let shared = two_computers_share_their_tabs();
    let session = closed_here_then_brought_back_there(&shared);
    let app = shared.start_paused("paused", session);
    sync_now(&app);
    rounds(&[&app, &shared.other], 3);
    assert_eq!(pages(&shared.other), both_pages(), "it stays open there");
    assert_eq!(pages(&app), both_pages(), "and opens here again");
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

const PIN: &str = "https://pinned-page.example/";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum PinStep {
    SyncsOpenTabs,
    Pauses,
    Unloads,
    ClosesWindows,
    Quits,
}
use PinStep::{ClosesWindows, Pauses, Quits, SyncsOpenTabs, Unloads};

fn holds_pin(app: &AppCoordinator, key: &str) -> bool {
    let state = app.store().snapshot();
    let shown = state.tabs.values().filter(|t| t.pin.is_some());
    let mut parked = state.persisted.parked_pins.values().flat_map(|p| &p.tabs);
    shown.into_iter().any(|t| t.pin_key() == key) || parked.any(|t| t.id == key)
}

fn main_windows(app: &AppCoordinator) -> Vec<(WindowId, bool)> {
    let state = app.store().snapshot();
    let main = state
        .windows
        .values()
        .filter(|w| w.kind == WindowKind::Main);
    let has_page = |id| state.tabs.get(id).is_some_and(|t| t.url == KEPT);
    main.map(|w| (w.id.clone(), w.tab_ids.iter().any(has_page)))
        .collect()
}

fn close_window(app: &AppCoordinator, window: WindowId) {
    app.store()
        .dispatch(Action::CloseWindow { window })
        .unwrap();
}

fn close_windows_with_the_pages_last(app: &AppCoordinator) {
    let mut windows = main_windows(app);
    windows.sort_by_key(|(_, has_pages)| *has_pages);
    for (window, _) in windows {
        close_window(app, window);
    }
}

fn keep_a_pin(case: &[PinStep]) {
    let has = |step| case.contains(&step);
    let shared = two_computers(has(SyncsOpenTabs));
    let start = |name, session| {
        if has(Pauses) {
            return shared.start_paused(name, session);
        }
        let app = started(unstarted_with(shared.dir(), name, session));
        pump_until(&app, |app| ui_bridge::running(app).is_some());
        app
    };
    let app = started(unstarted_with(shared.dir(), "pins", shared.session.clone()));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    pin(&app, PIN);
    let key = {
        let state = app.store().snapshot();
        let mut tabs = state.tabs.values();
        let tab = tabs.find(|t| t.pin.is_some() && t.url == PIN).unwrap();
        tab.pin_key().to_owned()
    };
    sync_until(&[&app, &shared.other], "the pin arrives", || {
        holds_pin(&shared.other, &key)
    });
    rounds(&[&app], 1);
    let mut app = start("again", shared.quit(&app));
    if has(Unloads) {
        close_page(&app, PIN);
    }
    if has(ClosesWindows) {
        close_windows_with_the_pages_last(&app);
    }
    if has(Quits) {
        app = start("once more", shared.quit(&app));
    }
    sync_now(&app);
    rounds(&[&app, &shared.other], 3);
    assert!(holds_pin(&app, &key), "{case:?}: gone here");
    assert!(holds_pin(&shared.other, &key), "{case:?}: gone there");
    if has(SyncsOpenTabs) {
        assert_eq!(pages(&shared.other), both_pages(), "tabs elsewhere");
    }
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

#[test]
fn a_pin_unloaded_and_parked_in_a_pause_stays_pinned_elsewhere() {
    keep_a_pin(&[SyncsOpenTabs, Pauses, Unloads, ClosesWindows]);
}

#[test]
fn a_pin_unloaded_and_parked_before_a_quit_in_a_pause_stays_pinned_elsewhere() {
    keep_a_pin(&[SyncsOpenTabs, Pauses, Unloads, ClosesWindows, Quits]);
}

#[test]
fn a_pin_unloaded_and_parked_without_a_pause_stays_pinned_elsewhere() {
    keep_a_pin(&[SyncsOpenTabs, Unloads, ClosesWindows]);
}

#[test]
fn a_pin_only_unloaded_in_a_pause_stays_pinned_elsewhere() {
    keep_a_pin(&[SyncsOpenTabs, Pauses, Unloads]);
}

#[test]
fn a_pin_only_parked_in_a_pause_stays_pinned_elsewhere() {
    keep_a_pin(&[SyncsOpenTabs, Pauses, ClosesWindows]);
}

#[test]
fn a_pin_parked_in_a_pause_without_open_tabs_synced_stays_pinned_elsewhere() {
    keep_a_pin(&[Pauses, Unloads, ClosesWindows]);
}

#[test]
fn a_crash_after_sync_saved_and_before_the_session_did_closes_nothing_elsewhere() {
    const ARRIVES: &str = "https://arrives.example/";
    let shared = two_computers_share_their_tabs();
    let crashed = started(unstarted_with(
        shared.dir(),
        "crashes",
        shared.session.clone(),
    ));
    pump_until(&crashed, |app| ui_bridge::running(app).is_some());
    pin(&shared.other, ARRIVES);
    sync_until(&[&crashed, &shared.other], "a pin arrives", || {
        pins(&crashed).contains(ARRIVES)
    });
    rounds(&[&crashed], 1);
    let moved_on = crashed.store().snapshot().sync_mark().to_owned();
    assert_ne!(shared.session.sync_mark(), moved_on, "sync saved again");
    let left = tempfile::tempdir().unwrap();
    copy_what_a_crash_leaves(shared.dir(), left.path());
    crashed.begin_shutdown();

    after_two_crashes(left.path());
    let old_session = shared.session.clone();
    let app = paused(started(unstarted_with(left.path(), "after", old_session)));
    close_page(&app, CLOSED);
    sync_now(&app);
    rounds(&[&app, &shared.other], 3);
    assert_eq!(pages(&shared.other), both_pages(), "tabs elsewhere");
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

#[test]
fn closes_survive_a_sync_now_that_never_finished_a_round() {
    let shared = two_computers_share_their_tabs();
    let folder = shared._others[1].path().join("Ardia Sync");
    let away = shared._others[1].path().join("away");
    std::fs::rename(&folder, &away).unwrap();
    let app = shared.start_paused("paused", shared.session.clone());
    close_page(&app, CLOSED);
    sync_now(&app);
    pump_until(&app, |app| {
        !is_updated(app) && ui_bridge::running(app).is_some()
    });
    let session = shared.quit(&app);
    std::fs::rename(&away, &folder).unwrap();
    let app = shared.start_paused("paused-again", session);
    sync_now(&app);
    assert_closed_everywhere(&app, &shared.other);
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

#[test]
fn closing_one_of_two_windows_closes_its_tabs_elsewhere_with_or_without_a_pause() {
    for pauses in [false, true] {
        let shared = two_computers_share_their_tabs();
        let session = shared.session.clone();
        let app = if pauses {
            shared.start_paused("paused", session)
        } else {
            let app = started(unstarted_with(shared.dir(), "ordinary", session));
            pump_until(&app, |app| ui_bridge::running(app).is_some());
            app
        };
        let open = Action::OpenWindow {
            kind: WindowKind::Main,
            profile: Some(ProfileId::new("default")),
            url: Some("https://second.example/".into()),
            frame: None,
        };
        app.store().dispatch(open).unwrap();
        let windows = main_windows(&app);
        assert!(windows.len() > 1, "two windows, pauses: {pauses}");
        let (window, _) = windows.into_iter().find(|(_, pages)| *pages).unwrap();
        close_window(&app, window);
        assert!(pages(&app).is_empty(), "closed here, pauses: {pauses}");
        sync_now(&app);
        rounds(&[&app, &shared.other], 3);
        let left = pages(&shared.other);
        assert!(left.is_empty(), "still there: {left:?}, pauses: {pauses}");
        app.begin_shutdown();
        shared.other.begin_shutdown();
    }
}

fn assert_the_try_closes_it_everywhere(
    shared: &SharedTabs,
    app: &AppCoordinator,
    mut time: HeldTime,
) {
    time.pass(app, 119);
    assert!(ui_bridge::running(app).is_none(), "the try isn't due yet");
    assert_eq!(pages(&shared.other), both_pages(), "nothing sent before it");
    time.pass(app, 1);
    pump_until(app, |app| ui_bridge::running(app).is_some());
    let kept = BTreeSet::from([KEPT.to_owned()]);
    sync_until(
        &[&shared.other],
        "the close arrives without a click",
        || {
            app.pump();
            pages(app) == kept && pages(&shared.other) == kept
        },
    );
    app.begin_shutdown();
    shared.other.begin_shutdown();
}

#[test]
fn a_tab_closed_before_the_own_try_is_closed_everywhere_without_a_click() {
    let shared = two_computers_share_their_tabs();
    let session = shared.session.clone();
    let (app, time) = shared.start_paused_with_time_held("paused", session);
    close_page(&app, CLOSED);
    assert_the_try_closes_it_everywhere(&shared, &app, time);
}

#[test]
fn a_tab_closed_in_an_earlier_start_of_the_pause_is_closed_everywhere_by_the_own_try() {
    let shared = two_computers_share_their_tabs();
    let session = shared.session.clone();
    let (app, _) = shared.start_paused_with_time_held("paused", session);
    close_page(&app, CLOSED);
    let session = shared.quit(&app);
    let (app, time) = shared.start_paused_with_time_held("paused-again", session);
    assert_the_try_closes_it_everywhere(&shared, &app, time);
}
