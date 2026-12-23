use super::*;

fn tile(app: &AppCoordinator, key: &str) -> Option<bool> {
    let state = app.store().snapshot();
    let tab = state.tabs.values().find(|tab| tab.pin_key() == key)?;
    tab.pin.as_ref().map(TabPin::is_tile)
}

fn place(app: &AppCoordinator, key: &str, pin: TabPin) {
    std::thread::sleep(Duration::from_millis(5));
    let state = app.store().snapshot();
    let tab = state.tabs.values().find(|tab| tab.pin_key() == key);
    let tab = tab.expect("the pin is open").id.clone();
    let pin = Some(pin);
    app.store().dispatch(Action::SetPin { tab, pin }).unwrap();
}

struct SharedRow {
    shared: SharedTabs,
    session: BrowserState,
    key: String,
}

fn a_shared_row(marks_match: bool) -> SharedRow {
    const ARRIVES: &str = "https://arrives.example/";
    let shared = two_computers(false);
    let app = started(unstarted_with(shared.dir(), "pins", shared.session.clone()));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    pin(&app, PIN);
    let state = app.store().snapshot();
    let tab = state.tabs.values().find(|tab| tab.url == PIN).unwrap();
    let key = tab.pin_key().to_owned();
    sync_until(&[&app, &shared.other], "the pin arrives as a row", || {
        tile(&shared.other, &key) == Some(false)
    });
    rounds(&[&app, &shared.other], 2);
    let mut session = (*app.store().snapshot()).clone();
    if !marks_match {
        pin(&shared.other, ARRIVES);
        sync_until(&[&app, &shared.other], "another pin arrives", || {
            pins(&app).contains(ARRIVES)
        });
        rounds(&[&app], 1);
    }
    let last = shared.quit(&app);
    if marks_match {
        session = last;
    } else {
        assert_ne!(session.sync_mark(), last.sync_mark(), "sync saved again");
    }
    SharedRow {
        shared,
        session,
        key,
    }
}

impl SharedRow {
    fn moves_there(&self, places: &[TabPin]) {
        for pin in places {
            place(&self.shared.other, &self.key, pin.clone());
        }
        rounds(&[&self.shared.other], 2);
    }

    fn places_after_sync_now(&self, app: &AppCoordinator) -> [Option<bool>; 2] {
        sync_now(app);
        rounds(&[app, &self.shared.other], 3);
        let places = [app, &self.shared.other].map(|app| tile(app, &self.key));
        app.begin_shutdown();
        self.shared.other.begin_shutdown();
        places
    }
}

#[test]
fn the_later_move_counts_when_sync_compares_again() {
    for here_is_later in [true, false] {
        let row = a_shared_row(false);
        let app = row.shared.start_paused("paused", row.session.clone());
        let back_to_a_row = [TabPin::TILE, TabPin::Row];
        if here_is_later {
            row.moves_there(&back_to_a_row);
        }
        place(&app, &row.key, TabPin::TILE);
        if !here_is_later {
            row.moves_there(&back_to_a_row);
        }
        let places = row.places_after_sync_now(&app);
        let expected = [Some(here_is_later); 2];
        assert_eq!(places, expected, "a tile, here later: {here_is_later}");
    }
}

#[test]
fn the_last_of_two_moves_in_a_pause_counts_when_sync_compares_again() {
    let row = a_shared_row(false);
    let app = row.shared.start_paused("paused", row.session.clone());
    row.moves_there(&[TabPin::TILE]);
    place(&app, &row.key, TabPin::TILE);
    place(&app, &row.key, TabPin::Row);
    let places = row.places_after_sync_now(&app);
    assert_eq!(places, [Some(false); 2], "a row on both");
}

#[test]
fn an_ordinary_start_sends_a_pin_moved_before_sync_has_loaded() {
    let row = a_shared_row(true);
    let session = row.session.clone();
    let app = started(unstarted_with(row.shared.dir(), "ordinary", session));
    assert!(ui_bridge::running(&app).is_none(), "sync isn't there yet");
    place(&app, &row.key, TabPin::TILE);
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    let places = row.places_after_sync_now(&app);
    assert_eq!(places, [Some(true); 2], "a tile on both");
}

#[test]
fn a_pin_moved_and_then_removed_in_a_pause_stays_gone() {
    for closes in [false, true] {
        let row = a_shared_row(true);
        let app = row.shared.start_paused("paused", row.session.clone());
        place(&app, &row.key, TabPin::TILE);
        let state = app.store().snapshot();
        let mut tabs = state.tabs.values();
        let tab = tabs.find(|tab| tab.pin_key() == row.key).unwrap();
        let tab = tab.id.clone();
        let unpin = Action::SetPin { tab, pin: None };
        app.store().dispatch(unpin).unwrap();
        if closes {
            close_page(&app, PIN);
        }
        let places = row.places_after_sync_now(&app);
        assert_eq!(places, [None; 2], "pinned again, closes: {closes}");
        assert!(!holds_pin(&row.shared.other, &row.key), "parked there");
    }
}

const THIRD: &str = "https://third.example/";

fn pinned_group(app: &AppCoordinator) -> Option<(String, BTreeSet<String>)> {
    let state = app.store().snapshot();
    let group = state.groups.values().find(|group| group.pinned)?;
    let urls = group.tab_ids.iter().map(|id| state.tabs[id].url.clone());
    Some((group.name.clone(), urls.collect()))
}

fn group_of(name: &str, pages: &[&str]) -> Option<(String, BTreeSet<String>)> {
    let pages = pages.iter().map(|page| (*page).to_owned()).collect();
    Some((name.to_owned(), pages))
}

fn tab_at(app: &AppCoordinator, url: &str) -> ardia_state::TabId {
    let state = app.store().snapshot();
    let tab = state.tabs.values().find(|tab| tab.url == url);
    tab.expect("the page is open").id.clone()
}

#[test]
fn a_parked_group_that_a_window_brings_back_in_a_pause_is_no_move() {
    let shared = two_computers(false);
    let app = started(unstarted_with(
        shared.dir(),
        "group",
        shared.session.clone(),
    ));
    pump_until(&app, |app| ui_bridge::running(app).is_some());
    open_page(&app, THIRD);
    let pin_together = Action::GroupTabs {
        tabs: [KEPT, CLOSED, THIRD].map(|url| tab_at(&app, url)).to_vec(),
        name: "Old name".into(),
        pinned: true,
    };
    app.store().dispatch(pin_together).unwrap();
    let old = group_of("Old name", &[KEPT, CLOSED, THIRD]);
    sync_until(&[&app, &shared.other], "the group arrives", || {
        pinned_group(&shared.other) == old
    });
    rounds(&[&app, &shared.other], 2);
    close_windows_with_the_pages_last(&app);
    let session = (*app.store().snapshot()).clone();
    let parked = &session.persisted.parked_pins[&ProfileId::new("default")];
    assert_eq!((parked.groups.len(), parked.tabs.len()), (1, 3), "parked");
    assert!(main_windows(&app).is_empty(), "no window is left");
    pin(&shared.other, PIN);
    sync_until(&[&app, &shared.other], "sync saves again", || {
        app.store().snapshot().sync_mark() != session.sync_mark()
    });
    rounds(&[&app], 1);
    shared.quit(&app);

    let state = shared.other.store().snapshot();
    let group = state.groups.values().find(|group| group.pinned).unwrap();
    let rename = Action::UpdateGroup {
        group: group.id.clone(),
        patch: ardia_state::actions::GroupPatch {
            name: Some("New name".into()),
            ..Default::default()
        },
    };
    shared.other.store().dispatch(rename).unwrap();
    let take_out = Action::SetPin {
        tab: tab_at(&shared.other, THIRD),
        pin: Some(TabPin::Row),
    };
    shared.other.store().dispatch(take_out).unwrap();
    let new = group_of("New name", &[KEPT, CLOSED]);
    assert_eq!(pinned_group(&shared.other), new, "changed there");
    rounds(&[&shared.other], 2);

    let app = shared.start_paused("paused", session);
    assert_eq!(pinned_group(&app), old, "the new window has the old group");
    sync_now(&app);
    rounds(&[&app, &shared.other], 3);
    let groups = [&app, &shared.other].map(|app| pinned_group(app));
    assert_eq!(groups, [new.clone(), new], "the changes made there");
    app.begin_shutdown();
    shared.other.begin_shutdown();
}
