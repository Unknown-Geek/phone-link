use super::*;
use phonelink_features::shared::db::StoreLocation;

fn memory() -> ClipboardStore {
    ClipboardStore::open(&StoreLocation::Memory).unwrap()
}

fn entry(origin: HistoryOrigin, capture: HistoryCapture) -> HistoryEntry {
    HistoryEntry {
        origin,
        phone_id: (origin == HistoryOrigin::Phone).then(|| "phone-1".to_owned()),
        source_app_bundle_id: (origin == HistoryOrigin::Local).then(|| "com.apple.TextEdit".to_owned()),
        source_app_name: (origin == HistoryOrigin::Local).then(|| "TextEdit".to_owned()),
        capture,
    }
}

fn text_entry(origin: HistoryOrigin, text: &str) -> HistoryEntry {
    entry(origin, HistoryCapture::from_text(text.to_owned()))
}

fn texts(store: &ClipboardStore, filter: HistoryFilter, query: &str) -> Vec<String> {
    store.list_history(filter, query, 500, 0).unwrap().into_iter().filter_map(|item| item.text_content).collect()
}

#[test]
fn captures_classify_content_and_hash_canonical_bytes() {
    let text = HistoryCapture::from_text("hello".into());
    assert_eq!(text.kind, HistoryKind::Text);
    assert_eq!(text.content_hash, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824");
    assert_eq!(text.text_content.as_deref(), Some("hello"));
    assert_eq!(text.html_content, None);
    assert_eq!(text.image_png, None);

    let link = HistoryCapture::from_text("  https://example.com/a?b=1#c \n".into());
    assert_eq!(link.kind, HistoryKind::Link);
    assert_eq!(link.text_content.as_deref(), Some("https://example.com/a?b=1#c"));

    let html = HistoryCapture::from_html("<b>hi</b>".into(), Some("hi".into()));
    assert_eq!(html.kind, HistoryKind::Html);
    assert_eq!(html.content_hash, sha256_hex(b"<b>hi</b>"));
    assert_eq!(html.html_content.as_deref(), Some("<b>hi</b>"));
    assert_eq!(html.text_content.as_deref(), Some("hi"));

    let html_without_preview = HistoryCapture::from_html("<b>hi</b>".into(), Some(String::new()));
    assert_eq!(html_without_preview.text_content, None);

    let image = HistoryCapture::from_image(vec![1, 2, 3]);
    assert_eq!(image.kind, HistoryKind::Image);
    assert_eq!(image.content_hash, sha256_hex(&[1, 2, 3]));
    assert_eq!(image.image_png, Some(vec![1, 2, 3]));

    let files = HistoryCapture::from_files(file_paths_json(&["/tmp/a b.txt".into(), "/tmp/c\nd".into()]));
    assert_eq!(files.kind, HistoryKind::File);
    assert_eq!(files.text_content.as_deref(), Some("[\"/tmp/a b.txt\",\"/tmp/c\\nd\"]"));
    assert_eq!(files.content_hash, sha256_hex(files.text_content.as_deref().unwrap().as_bytes()));
}

#[test]
fn urls_need_an_http_scheme_and_a_host() {
    assert!(is_url("http://example.com"));
    assert!(is_url("HTTPS://example.com:8443/path"));
    assert!(is_url("https://user@host/path"));
    assert!(is_url("  https://example.com  "));
    assert!(!is_url("https://"));
    assert!(!is_url("https:///path"));
    assert!(!is_url("https://example.com has space"));
    assert!(!is_url("ftp://example.com"));
    assert!(!is_url("example.com"));
    assert!(!is_url("see https://example.com"));
    assert!(!is_url("https://?query"));
    assert!(!is_url("https://user@"));
}

#[test]
fn otp_detection_is_a_standalone_four_to_eight_digit_number() {
    assert!(is_otp_code("1234"));
    assert!(is_otp_code(" 123456 \n"));
    assert!(is_otp_code("12345678"));
    assert!(!is_otp_code("123"));
    assert!(!is_otp_code("123456789"));
    assert!(!is_otp_code("1234 5678"));
    assert!(!is_otp_code("code 1234"));
    assert!(!is_otp_code("1234abc"));
    assert!(!is_otp_code(""));
    assert!(!is_otp_code("12a34"));
    assert_eq!(sha256_hex(b""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855");
}

#[test]
fn settings_defaults_clamp_and_persist() {
    let dir = tempfile::tempdir().unwrap();
    let location = StoreLocation::Directory(dir.path().to_path_buf());
    {
        let store = ClipboardStore::open(&location).unwrap();
        let settings = store.history_settings().unwrap();
        assert_eq!(
            settings,
            HistorySettings { enabled: true, exclude_otp_codes: true, unpinned_limit: UNPINNED_LIMIT_DEFAULT }
        );

        let (clamped, pruned) = store.set_history_settings(false, false, 1).unwrap();
        assert_eq!(clamped.unpinned_limit, UNPINNED_LIMIT_MIN);
        assert!(!clamped.enabled);
        assert!(!clamped.exclude_otp_codes);
        assert_eq!(pruned, 0);

        let (clamped, _) = store.set_history_settings(true, true, 10_000).unwrap();
        assert_eq!(clamped.unpinned_limit, UNPINNED_LIMIT_MAX);
    }

    let store = ClipboardStore::open(&location).unwrap();
    let settings = store.history_settings().unwrap();
    assert!(settings.enabled);
    assert!(settings.exclude_otp_codes);
    assert_eq!(settings.unpinned_limit, UNPINNED_LIMIT_MAX);
}

#[test]
fn recording_keeps_origin_source_app_and_metadata() {
    let store = memory();
    let local_id = store.record_history(1_000, text_entry(HistoryOrigin::Local, "local")).unwrap().unwrap();
    let phone_id = store.record_history(2_000, text_entry(HistoryOrigin::Phone, "phone")).unwrap().unwrap();
    assert_ne!(local_id, phone_id);

    let items = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(items.len(), 2);
    let phone = &items[0];
    assert_eq!(phone.id, phone_id);
    assert_eq!(phone.origin, HistoryOrigin::Phone);
    assert_eq!(phone.phone_id.as_deref(), Some("phone-1"));
    assert_eq!(phone.kind, HistoryKind::Text);
    assert_eq!(phone.text_content.as_deref(), Some("phone"));
    assert_eq!(phone.source_app_bundle_id, None);
    assert_eq!(phone.source_app_name, None);
    assert!(!phone.is_pinned);

    let local = &items[1];
    assert_eq!(local.id, local_id);
    assert_eq!(local.origin, HistoryOrigin::Local);
    assert_eq!(local.phone_id, None);
    assert_eq!(local.source_app_bundle_id.as_deref(), Some("com.apple.TextEdit"));
    assert_eq!(local.source_app_name.as_deref(), Some("TextEdit"));
}

#[test]
fn history_disabled_records_nothing_and_sync_can_still_work() {
    let store = memory();
    store.set_history_settings(false, true, 100).unwrap();
    assert_eq!(store.record_history(1, text_entry(HistoryOrigin::Local, "x")).unwrap(), None);
    assert!(store.list_history(HistoryFilter::All, "", 10, 0).unwrap().is_empty());

    store.set_history_settings(true, true, 100).unwrap();
    assert!(store.record_history(2, text_entry(HistoryOrigin::Local, "x")).unwrap().is_some());
}

#[test]
fn otp_codes_are_skipped_only_when_the_filter_is_enabled() {
    let store = memory();
    assert_eq!(store.record_history(1, text_entry(HistoryOrigin::Local, "123456")).unwrap(), None);
    assert_eq!(store.record_history(1, text_entry(HistoryOrigin::Local, "1234")).unwrap(), None);
    assert_eq!(store.record_history(1, text_entry(HistoryOrigin::Local, "12345678")).unwrap(), None);
    assert!(store.record_history(1, text_entry(HistoryOrigin::Local, "123")).unwrap().is_some());
    assert!(store.record_history(1, text_entry(HistoryOrigin::Local, "123456789")).unwrap().is_some());
    assert_eq!(store.record_history(2, text_entry(HistoryOrigin::Phone, "654321")).unwrap(), None);

    store.set_history_settings(true, false, 100).unwrap();
    assert!(store.record_history(3, text_entry(HistoryOrigin::Local, "123456")).unwrap().is_some());
    assert_eq!(store.list_history(HistoryFilter::All, "", 100, 0).unwrap().len(), 3);
}

#[test]
fn dedupe_only_updates_the_most_recent_item() {
    let store = memory();
    let first = store.record_history(1_000, text_entry(HistoryOrigin::Local, "a")).unwrap().unwrap();
    let second = store.record_history(2_000, text_entry(HistoryOrigin::Local, "b")).unwrap().unwrap();
    assert_eq!(store.list_history(HistoryFilter::All, "", 100, 0).unwrap().len(), 2);

    let again = store.record_history(5_000, text_entry(HistoryOrigin::Local, "b")).unwrap().unwrap();
    assert_eq!(again, second, "no duplicate row");
    let items = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].id, second);
    assert_eq!(items[0].created_at_ms, 5_000);

    let old_again = store.record_history(6_000, text_entry(HistoryOrigin::Local, "a")).unwrap().unwrap();
    assert_ne!(old_again, first, "an older duplicate is not the most recent item");
    assert_eq!(store.list_history(HistoryFilter::All, "", 100, 0).unwrap().len(), 3);
}

#[test]
fn pruning_keeps_pinned_items_and_the_latest_unpinned() {
    let store = memory();
    store.set_history_settings(true, true, 20).unwrap();

    for i in 0..5 {
        store.record_history(i, text_entry(HistoryOrigin::Local, &format!("t{i}"))).unwrap();
    }
    let pinned_id = store.list_history(HistoryFilter::All, "", 100, 0).unwrap().last().unwrap().id;
    assert!(store.toggle_pin(pinned_id).unwrap().unwrap());

    for i in 5..25 {
        store.record_history(i, text_entry(HistoryOrigin::Phone, &format!("t{i}"))).unwrap();
    }

    let items = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(items.len(), 21, "20 unpinned plus the pinned one");
    assert_eq!(items[0].id, pinned_id);
    assert!(items[0].is_pinned);
    let unpinned: Vec<String> = items[1..].iter().filter_map(|i| i.text_content.clone()).collect();
    assert_eq!(unpinned, (5..25).rev().map(|i| format!("t{i}")).collect::<Vec<_>>());
}

#[test]
fn lowering_the_limit_prunes_immediately() {
    let store = memory();
    store.set_history_settings(true, true, 100).unwrap();
    for i in 0..25 {
        store.record_history(i, text_entry(HistoryOrigin::Local, &format!("t{i}"))).unwrap();
    }
    let (settings, pruned) = store.set_history_settings(true, true, 20).unwrap();
    assert_eq!(settings.unpinned_limit, 20);
    assert_eq!(pruned, 5);
    let items = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(items.len(), 20);
    assert_eq!(items.first().unwrap().text_content.as_deref(), Some("t24"));
    assert_eq!(items.last().unwrap().text_content.as_deref(), Some("t5"));
}

#[test]
fn list_filters_search_and_orders_items() {
    let store = memory();

    let plain = HistoryEntry {
        origin: HistoryOrigin::Local,
        phone_id: None,
        source_app_bundle_id: Some("com.example.My_App".into()),
        source_app_name: Some("My_App".into()),
        capture: HistoryCapture::from_text("100% done".into()),
    };
    store.record_history(10, plain).unwrap();
    store
        .record_history(
            20,
            HistoryEntry {
                origin: HistoryOrigin::Local,
                phone_id: None,
                source_app_bundle_id: None,
                source_app_name: Some("Code".into()),
                capture: HistoryCapture::from_html("<p>Hello</p>".into(), Some("Hello".into())),
            },
        )
        .unwrap();
    store.record_history(30, text_entry(HistoryOrigin::Local, "https://example.com")).unwrap();
    store
        .record_history(
            40,
            HistoryEntry {
                origin: HistoryOrigin::Local,
                phone_id: None,
                source_app_bundle_id: None,
                source_app_name: None,
                capture: HistoryCapture::from_image(vec![9, 8]),
            },
        )
        .unwrap();
    store
        .record_history(
            50,
            HistoryEntry {
                origin: HistoryOrigin::Local,
                phone_id: None,
                source_app_bundle_id: None,
                source_app_name: None,
                capture: HistoryCapture::from_files(file_paths_json(&["/tmp/file.txt".into()])),
            },
        )
        .unwrap();
    store.record_history(60, text_entry(HistoryOrigin::Phone, "hello phone")).unwrap();

    let all = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(all.len(), 6);
    assert_eq!(all[0].text_content.as_deref(), Some("hello phone"), "newest first");
    assert_eq!(all[1].kind, HistoryKind::File);
    assert_eq!(all[2].kind, HistoryKind::Image);
    assert_eq!(all[3].kind, HistoryKind::Link);
    assert_eq!(all[4].kind, HistoryKind::Html);
    assert_eq!(all[5].kind, HistoryKind::Text);

    let pinned_id = all[3].id;
    assert!(store.toggle_pin(pinned_id).unwrap().unwrap());
    let all = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(all[0].id, pinned_id, "pinned first");
    assert_eq!(all[1].text_content.as_deref(), Some("hello phone"));
    assert_eq!(store.list_history(HistoryFilter::Pinned, "", 100, 0).unwrap().len(), 1);

    let text = store.list_history(HistoryFilter::Text, "", 100, 0).unwrap();
    assert_eq!(text.len(), 3, "plain text, phone text and HTML");
    assert!(text.iter().all(|i| matches!(i.kind, HistoryKind::Text | HistoryKind::Html)));
    assert_eq!(store.list_history(HistoryFilter::Links, "", 100, 0).unwrap().len(), 1);
    assert_eq!(store.list_history(HistoryFilter::Images, "", 100, 0).unwrap().len(), 1);
    assert_eq!(store.list_history(HistoryFilter::Files, "", 100, 0).unwrap().len(), 1);

    let hello = store.list_history(HistoryFilter::All, "HELLO", 100, 0).unwrap();
    assert_eq!(hello.len(), 2, "matches text and HTML");

    let literal_percent = store.list_history(HistoryFilter::All, "100%", 100, 0).unwrap();
    assert_eq!(literal_percent.len(), 1);
    assert_eq!(texts(&store, HistoryFilter::All, "my_app"), vec!["100% done"]);
    assert_eq!(texts(&store, HistoryFilter::All, "100_"), Vec::<String>::new());
    assert_eq!(texts(&store, HistoryFilter::All, "%"), vec!["100% done"]);

    let page = store.list_history(HistoryFilter::All, "", 2, 1).unwrap();
    assert_eq!(page.len(), 2);
    assert_eq!(page[0].text_content.as_deref(), Some("hello phone"));
    assert!(store.list_history(HistoryFilter::All, "", 0, 0).unwrap().is_empty());
}

#[test]
fn toggle_delete_and_clear_are_bounded_to_existing_items() {
    let store = memory();
    let first = store.record_history(1, text_entry(HistoryOrigin::Local, "a")).unwrap().unwrap();
    let second = store.record_history(2, text_entry(HistoryOrigin::Local, "b")).unwrap().unwrap();
    let third = store.record_history(3, text_entry(HistoryOrigin::Local, "c")).unwrap().unwrap();

    assert_eq!(store.toggle_pin(999).unwrap(), None);
    assert_eq!(store.toggle_pin(second).unwrap(), Some(true));
    assert_eq!(store.toggle_pin(second).unwrap(), Some(false));
    assert_eq!(store.toggle_pin(second).unwrap(), Some(true));

    assert_eq!(store.get_history_item(first).unwrap().unwrap().text_content.as_deref(), Some("a"));
    assert_eq!(store.get_history_item(999).unwrap(), None);
    assert!(!store.delete_history_item(999).unwrap());
    assert!(store.delete_history_item(third).unwrap());
    assert_eq!(store.get_history_item(third).unwrap(), None);

    assert_eq!(store.clear_unpinned_history().unwrap(), 1, "only the unpinned first item");
    assert_eq!(store.get_history_item(first).unwrap(), None);
    assert!(store.get_history_item(second).unwrap().is_some());
    assert_eq!(store.clear_unpinned_history().unwrap(), 0);
}

#[cfg(unix)]
#[test]
fn image_files_are_stored_under_the_history_dir_and_cleaned_up() {
    let dir = tempfile::tempdir().unwrap();
    let store = ClipboardStore::open(&StoreLocation::Directory(dir.path().to_path_buf())).unwrap();
    let png_a = vec![0x89, b'P', b'N', b'G', 1];
    let png_b = vec![0x89, b'P', b'N', b'G', 2];

    let a = store
        .record_history(1, entry(HistoryOrigin::Local, HistoryCapture::from_image(png_a.clone())))
        .unwrap()
        .unwrap();
    let item = store.get_history_item(a).unwrap().unwrap();
    let blob = item.blob_path.clone().unwrap();
    assert_eq!(blob, format!("{HISTORY_DIR}/{}.png", item.content_hash));
    let path = dir.path().join(&blob);
    assert_eq!(std::fs::read(&path).unwrap(), png_a);
    assert_eq!(store.history_image_path(Some(&blob)), Some(path.to_string_lossy().into_owned()));
    assert_eq!(store.history_image_path(None), None);
    with_permissions(&path, |mode| assert_eq!(mode & 0o777, 0o600));

    let dir_permissions = dir.path().join(HISTORY_DIR);
    with_permissions(&dir_permissions, |mode| assert_eq!(mode & 0o777, 0o700));

    let b = store.record_history(2, entry(HistoryOrigin::Local, HistoryCapture::from_image(png_b))).unwrap().unwrap();
    let b_blob = store.get_history_item(b).unwrap().unwrap().blob_path.unwrap();
    let b_path = dir.path().join(&b_blob);
    assert!(b_path.exists());

    assert!(store.delete_history_item(a).unwrap());
    assert!(!path.exists(), "orphaned image deleted with its row");
    assert!(b_path.exists(), "other image untouched");

    assert_eq!(store.clear_unpinned_history().unwrap(), 1);
    assert!(!b_path.exists());
}

#[cfg(unix)]
fn with_permissions(path: &std::path::Path, check: impl FnOnce(u32)) {
    use std::os::unix::fs::PermissionsExt;
    check(std::fs::metadata(path).unwrap().permissions().mode());
}

#[test]
fn pinned_image_files_survive_pruning_and_clear() {
    let dir = tempfile::tempdir().unwrap();
    let store = ClipboardStore::open(&StoreLocation::Directory(dir.path().to_path_buf())).unwrap();
    store.set_history_settings(true, true, 20).unwrap();

    let pinned_id = store
        .record_history(0, entry(HistoryOrigin::Local, HistoryCapture::from_image(vec![7, 7, 7])))
        .unwrap()
        .unwrap();
    let pinned_blob = store.get_history_item(pinned_id).unwrap().unwrap().blob_path.unwrap();
    let pinned_path = dir.path().join(&pinned_blob);
    assert!(pinned_path.exists());
    assert!(store.toggle_pin(pinned_id).unwrap().unwrap());

    for i in 1..=25u8 {
        let was_pinned_row = store
            .record_history(i64::from(i), entry(HistoryOrigin::Local, HistoryCapture::from_image(vec![i, i + 100])))
            .unwrap()
            .unwrap();
        assert_ne!(was_pinned_row, pinned_id);
    }

    assert!(pinned_path.exists(), "a pinned item's image file is never pruned");
    let remaining = store.list_history(HistoryFilter::All, "", 100, 0).unwrap();
    assert_eq!(remaining.len(), 21);
    for item in remaining.iter().skip(1) {
        let blob = item.blob_path.as_ref().unwrap();
        assert!(dir.path().join(blob).exists());
    }
    // Only the pinned item and the 20 newest unpinned images keep files on disk.
    let files: Vec<_> = std::fs::read_dir(dir.path().join(HISTORY_DIR)).unwrap().collect();
    assert_eq!(files.len(), 21);

    let cleared = store.clear_unpinned_history().unwrap();
    assert_eq!(cleared, 20);
    assert!(pinned_path.exists());
    let files: Vec<_> = std::fs::read_dir(dir.path().join(HISTORY_DIR)).unwrap().collect();
    assert_eq!(files.len(), 1);
}

#[test]
fn a_shared_image_blob_is_deleted_only_with_its_last_row() {
    let dir = tempfile::tempdir().unwrap();
    let store = ClipboardStore::open(&StoreLocation::Directory(dir.path().to_path_buf())).unwrap();
    let png = vec![0x89, b'P', b'N', b'G', 5];

    let first =
        store.record_history(1, entry(HistoryOrigin::Local, HistoryCapture::from_image(png.clone()))).unwrap().unwrap();
    store.record_history(2, text_entry(HistoryOrigin::Local, "between")).unwrap();
    let second =
        store.record_history(3, entry(HistoryOrigin::Phone, HistoryCapture::from_image(png))).unwrap().unwrap();
    assert_ne!(first, second, "a non-adjacent duplicate is stored as a new row");
    let blob = store.get_history_item(first).unwrap().unwrap().blob_path.unwrap();
    assert_eq!(store.get_history_item(second).unwrap().unwrap().blob_path.as_deref(), Some(blob.as_str()));
    let path = dir.path().join(&blob);
    assert!(path.exists());

    assert!(store.delete_history_item(second).unwrap());
    assert!(path.exists(), "the older row still references the image");
    assert!(store.delete_history_item(first).unwrap());
    assert!(!path.exists());
}

#[test]
fn memory_stores_keep_images_without_files() {
    let store = memory();
    let id = store
        .record_history(1, entry(HistoryOrigin::Local, HistoryCapture::from_image(vec![1, 2, 3])))
        .unwrap()
        .unwrap();
    let item = store.get_history_item(id).unwrap().unwrap();
    assert_eq!(item.kind, HistoryKind::Image);
    assert_eq!(item.blob_path, None);
    assert_eq!(store.history_image_path(None), None);
    assert!(store.delete_history_item(id).unwrap());
}
