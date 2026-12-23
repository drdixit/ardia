use std::sync::Arc;

use ardia_state::actions::Topics;
use ardia_state::{BrowserState, Interest, Subscription};
use ardia_sync::early_closes::EarlyClose;
use ardia_sync::pin_choices::{EarlyChoices, choice_marks, writing_from_sync};
use parking_lot::Mutex;

use super::super::SyncEngine;
use super::super::adapters::pinned::open_tabs::closed_open_tabs;
use super::paused::Load;
use crate::coordinator::AppCoordinator;

#[derive(Default)]
struct Noted {
    closes: Vec<EarlyClose>,
    moved: EarlyChoices,
}

pub struct EarlyWatch {
    noted: Arc<Mutex<Noted>>,
    _subscription: Subscription,
}

pub(crate) fn watch_closes_before_sync(coordinator: &AppCoordinator) {
    if !super::can_build(coordinator) || super::running(coordinator).is_some() {
        return;
    }
    let before = Mutex::new(coordinator.store.read(BrowserState::tab_diff_snapshot));
    let noted = Arc::new(Mutex::new(Noted::default()));
    let seen = noted.clone();
    let me = coordinator.weak();
    let topics = Topics::TABS
        | Topics::PROFILES
        | Topics::GROUPS
        | Topics::WINDOWS
        | Topics::PINS
        | Topics::FOCUS;
    let subscription = coordinator
        .store
        .subscribe(Interest::Topics(topics), move |update| {
            let next = update.state.tab_diff_snapshot();
            let prev = std::mem::replace(&mut *before.lock(), next);
            let quitting = me.upgrade().is_none_or(|app| app.is_shutting_down());
            let at = crate::live::now_ms();
            let closed = closed_open_tabs(&prev, &update.state, quitting).into_iter();
            let closed = closed.filter(|(profile, _)| !profile.is_incognito());
            let mut seen = seen.lock();
            seen.closes
                .extend(closed.map(|(profile, key)| (profile, key, at)));
            if !writing_from_sync() {
                let moved = choice_marks(&prev, &update.state).into_iter();
                seen.moved.extend(moved.map(|mark| (mark, at)));
            }
        });
    coordinator.bridge.lock().sync_init.early = Some(EarlyWatch {
        noted,
        _subscription: subscription,
    });
}

pub(super) fn hand_over(coordinator: &AppCoordinator, engine: &SyncEngine) {
    let (early, resumed) = {
        let mut bridge = coordinator.bridge.lock();
        let resumed = bridge.sync_init.load == Load::Resumed;
        (bridge.sync_init.early.take(), resumed)
    };
    let noted = early.map(|early| std::mem::take(&mut *early.noted.lock()));
    let Noted { closes, moved } = noted.unwrap_or_default();
    engine.note_early_pin_choices(moved);
    engine.hold_early_closes(closes, resumed);
}

#[cfg(test)]
mod tests {
    use ardia_state::actions::{Action, NewTab, ProfilePatch};
    use ardia_state::windows::WindowKind;
    use ardia_state::{IdGen, ProfileId};

    use super::*;

    #[test]
    fn a_private_tab_is_never_noted() {
        let _scope = crate::control_scope::ControlScope::isolated();
        let data = tempfile::tempdir().unwrap();
        let ids = IdGen::with_launch("early");
        let store = Arc::new(crate::test_fixtures::fresh_store(ids));
        let app = AppCoordinator::new(
            store.clone(),
            Arc::new(ardia_engine::MockBrowserEngine::started()),
            crate::CoordinatorConfig {
                data_dir: Some(data.path().to_owned()),
                scratch: true,
                ..Default::default()
            },
        );
        let profile = ProfileId::default_profile();
        let patch = ProfilePatch {
            sync_tabs: Some(true),
            ..ProfilePatch::default()
        };
        let update = Action::UpdateProfile { profile, patch };
        store.dispatch(update).unwrap();
        watch_closes_before_sync(&app);
        let mut closed = Vec::new();
        for kind in [WindowKind::Incognito, WindowKind::Main] {
            let open = Action::OpenWindow {
                kind,
                profile: None,
                url: Some("https://home.test/".into()),
                frame: None,
            };
            let window = store.dispatch(open).unwrap().window.unwrap();
            let tab = NewTab {
                url: Some("https://closed.test/".into()),
                background: true,
                ..NewTab::default()
            };
            let opened = store.dispatch(Action::NewTab { window, tab }).unwrap();
            let tab = opened.tab.unwrap();
            closed.push(tab.to_string());
            let close = Action::CloseTabs {
                tabs: vec![tab],
                last_closes_window: false,
            };
            store.dispatch(close).unwrap();
        }
        let bridge = app.bridge.lock();
        let noted = bridge.sync_init.early.as_ref().unwrap().noted.lock();
        let keys: Vec<&str> = noted
            .closes
            .iter()
            .map(|(_, key, _)| key.as_str())
            .collect();
        assert_eq!(keys, [closed[1].as_str()], "only the ordinary tab");
        assert!(
            noted
                .closes
                .iter()
                .all(|(profile, _, _)| !profile.is_incognito())
        );
    }
}
