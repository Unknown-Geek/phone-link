use super::*;
use phonelink_core::types::Environment;

fn phone() -> DcgClient {
    DcgClient::new("0F8FAD5B-d9cb-469f-a165-70867728950e", Environment::Prod)
}

#[test]
fn defaults() {
    let store = ClipboardStore::open(&StoreLocation::Memory).unwrap();
    assert!(store.global_switch().unwrap());
    assert!(!store.toggle(&phone()).unwrap());
    assert!(store.up_to_date(&phone()).unwrap());
    assert!(global_switch_persisted(&StoreLocation::Memory).unwrap());
}

#[test]
fn writes_report_changes_and_survive_a_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let location = StoreLocation::Directory(dir.path().to_path_buf());

    {
        let store = ClipboardStore::open(&location).unwrap();
        assert!(!store.set_global_switch(true).unwrap(), "the default: no change");
        assert!(store.set_global_switch(false).unwrap());
        assert!(store.set_toggle(&phone(), true).unwrap());
        assert!(!store.set_toggle(&phone(), true).unwrap());
        assert!(store.set_up_to_date(&phone(), false).unwrap());
    }

    assert!(!global_switch_persisted(&location).unwrap(), "readable before the feature is installed");
    let store = ClipboardStore::open(&location).unwrap();
    assert!(!store.global_switch().unwrap());

    let lower = DcgClient::new(phone().id.to_ascii_lowercase(), Environment::Prod);
    assert!(store.toggle(&lower).unwrap(), "persisted; ids compare case-insensitively");
    assert!(!store.up_to_date(&lower).unwrap());

    let other_env = DcgClient::new(phone().id, Environment::Beta);
    assert!(!store.toggle(&other_env).unwrap(), "another environment is another phone");
}

#[test]
fn capability_list() {
    let base = vec!["DEVICE_STATUS".to_owned(), "UNLINKABLE_V1".to_owned()];
    assert_eq!(with_clipboard_capability(&base, true), vec!["CLIPBOARD", "DEVICE_STATUS", "UNLINKABLE_V1"]);
    assert_eq!(with_clipboard_capability(&base, false), base);

    let with = with_clipboard_capability(&base, true);
    assert_eq!(with_clipboard_capability(&with, false), base);
    assert_eq!(with_clipboard_capability(&with, true), with, "never twice");
}

#[test]
fn upgrades_v2_database_with_clip_history() {
    let dir = tempfile::tempdir().unwrap();
    let db_path = dir.path().join("clipboard.sqlite3");
    {
        let conn = rusqlite::Connection::open(&db_path).unwrap();
        conn.execute_batch(
            "CREATE TABLE setting (name TEXT NOT NULL PRIMARY KEY, value INTEGER NOT NULL);
             INSERT INTO setting (name, value) VALUES ('global_switch', 0), ('history_enabled', 1), ('history_limit', 100), ('exclude_otp_codes', 1);
             CREATE TABLE clip_history (id INTEGER PRIMARY KEY AUTOINCREMENT, text_content TEXT);
             PRAGMA user_version = 2;",
        )
        .unwrap();
    }

    let location = StoreLocation::Directory(dir.path().to_path_buf());
    let store = ClipboardStore::open(&location).unwrap();
    assert!(!store.global_switch().unwrap(), "existing global_switch must survive cleanup");

    let conn = rusqlite::Connection::open(&db_path).unwrap();
    let version: u32 = conn.pragma_query_value(None, "user_version", |r| r.get(0)).unwrap();
    assert_eq!(version, 3);
    let clip_history_exists: i64 = conn
        .query_row("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'clip_history'", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(clip_history_exists, 0);
    let remaining_settings: Vec<String> = conn
        .prepare("SELECT name FROM setting ORDER BY name")
        .unwrap()
        .query_map([], |r| r.get(0))
        .unwrap()
        .collect::<Result<_, _>>()
        .unwrap();
    assert_eq!(remaining_settings, vec!["global_switch"]);
}
