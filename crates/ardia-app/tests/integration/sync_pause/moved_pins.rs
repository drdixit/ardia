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
