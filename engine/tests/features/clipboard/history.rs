//! Clipboard history over the platform world: local copies (kind, source app, privacy markers,
//! OTP filter, files, images) and phone clips are captured; pin/delete/clear/restore and settings.

use crate::support::clipboard_world as clip;
use crate::support::platform_world as fakes;

use clip::*;
use fakes::{phone_id, settle};

use phonelink_engine::features::StoreLocation;
use phonelink_engine::features::clipboard::ClipboardPasteboardData;
use phonelink_engine::features::clipboard::history::HistoryError;
use phonelink_engine::features::clipboard::image::standins::{FakeCodec, FakeFormat};
use phonelink_engine::features::clipboard::pasteboard::PasteboardSourceApp;
use phonelink_engine::features::clipboard::pasteboard::uti;
use phonelink_engine::features::clipboard::store::history::{
    HistoryFilter, HistoryItem, HistoryKind, HistoryOrigin, sha256_hex,
};
use phonelink_engine::features::clipboard::{ClipKind, ClipboardEvent};
use phonelink_engine::proto::clipboard::v1 as cb;

fn list(w: &ClipWorld, filter: HistoryFilter) -> Vec<HistoryItem> {
    w.clipboard.history_list(filter, "", 500, 0).unwrap()
}

fn rep(uti: &str, data: &[u8]) -> ClipboardPasteboardData {
    ClipboardPasteboardData { uti: uti.into(), data: data.to_vec() }
}

#[tokio::test(start_paused = true)]
async fn local_copies_are_captured_by_kind_with_source_app_and_filters() {
    let mut w = ClipWorld::new().await;
    w.toggle_on().await;
    w.take_events();
    let app = PasteboardSourceApp { bundle_id: "com.apple.TextEdit".into(), display_name: "TextEdit".into() };
    w.pasteboard.set_source_app(Some(app.clone()));

    w.pasteboard.copy_text("hello");
    after_copy().await;
    let events = w.take_events();
    assert!(events.contains(&ClipboardEvent::HistoryUpdated));
    assert!(events.contains(&ClipboardEvent::Announced { kind: ClipKind::Text }));
    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 1);
    let item = &items[0];
    assert_eq!(item.origin, HistoryOrigin::Local);
    assert_eq!(item.phone_id, None);
    assert_eq!(item.kind, HistoryKind::Text);
    assert_eq!(item.text_content.as_deref(), Some("hello"));
    assert_eq!(item.html_content, None);
    assert_eq!(item.blob_path, None);
    assert_eq!(item.source_app_bundle_id.as_deref(), Some(app.bundle_id.as_str()));
    assert_eq!(item.source_app_name.as_deref(), Some(app.display_name.as_str()));
    assert!(!item.is_pinned);

    w.pasteboard.copy_text("https://example.com/page");
    after_copy().await;
    let items = list(&w, HistoryFilter::Links);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].kind, HistoryKind::Link);
    assert_eq!(items[0].text_content.as_deref(), Some("https://example.com/page"));

    w.pasteboard.copy(&[(uti::HTML, b"<b>Hi</b>"), (uti::PLAIN_TEXT, b"Hi")]);
    after_copy().await;
    let items = list(&w, HistoryFilter::Text);
    assert_eq!(items.len(), 2, "plain text and HTML");
    let html = items.iter().find(|i| i.kind == HistoryKind::Html).unwrap();
    assert_eq!(html.html_content.as_deref(), Some("<b>Hi</b>"));
    assert_eq!(html.text_content.as_deref(), Some("Hi"));
    assert_eq!(html.content_hash, sha256_hex(b"<b>Hi</b>"));

    let announcements = w.announcements().len();
    w.pasteboard.copy(&[(uti::FILE_URL, b"file:///tmp/My%20File.txt"), (uti::PLAIN_TEXT, b"My File.txt")]);
    after_copy().await;
    let files = list(&w, HistoryFilter::Files);
    assert_eq!(files.len(), 1);
    assert_eq!(files[0].kind, HistoryKind::File);
    assert_eq!(files[0].text_content.as_deref(), Some("[\"/tmp/My File.txt\"]"));
    assert_eq!(w.announcements().len(), announcements, "files are not announced");

    let png = FakeCodec::image(FakeFormat::Png, 2, 2);
    let encoded_png = FakeCodec::image_with_len(FakeFormat::Png, 2, 2, 20);
    w.pasteboard.copy(&[(uti::PNG, &png)]);
    after_copy().await;
    let images = list(&w, HistoryFilter::Images);
    assert_eq!(images.len(), 1);
    assert_eq!(images[0].kind, HistoryKind::Image);
    assert_eq!(images[0].content_hash, sha256_hex(&encoded_png));
    assert_eq!(images[0].blob_path, None, "memory store keeps no image file");
    assert_eq!(w.announcements().len(), announcements + 1);

    let before = list(&w, HistoryFilter::All).len();
    let announcements = w.announcements().len();
    for marker in [uti::CONCEALED, uti::TRANSIENT, uti::AUTO_GENERATED] {
        w.pasteboard.copy(&[(uti::PLAIN_TEXT, b"secret"), (marker, b"")]);
        after_copy().await;
        assert_eq!(list(&w, HistoryFilter::All).len(), before, "{marker} is not recorded");
        assert_eq!(w.announcements().len(), announcements, "{marker} is not announced");
    }

    w.pasteboard.copy_text("123456");
    after_copy().await;
    assert_eq!(list(&w, HistoryFilter::All).len(), before, "OTP code is not recorded");
    assert_eq!(w.announcements().len(), announcements + 1, "sync still announces the text");

    w.clipboard.history_set_settings(true, false, 100).unwrap();
    w.pasteboard.copy_text("123456");
    after_copy().await;
    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), before + 1, "OTP filter off records it");
    assert_eq!(items[0].text_content.as_deref(), Some("123456"));
}

#[tokio::test(start_paused = true)]
async fn phone_text_html_and_image_clips_are_captured_with_phone_origin() {
    let text_answer = content(item(cb::ClipboardItemType::TextPlain, Some("from phone"), None));
    let mut w = ClipWorld::with(Setup { drm: PhoneDrm::Answer(Some(text_answer)), ..Setup::default() }).await;
    w.toggle_on().await;
    w.take_events();
    phone_announces(&w.w, "m-text", CID).await;

    let events = w.take_events();
    assert_eq!(events[0], ClipboardEvent::Received { phone: phone_id(), kind: ClipKind::Text });
    assert!(events.contains(&ClipboardEvent::HistoryUpdated));
    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].origin, HistoryOrigin::Phone);
    assert_eq!(items[0].phone_id.as_deref(), Some(phone_id().id.as_str()));
    assert_eq!(items[0].kind, HistoryKind::Text);
    assert_eq!(items[0].text_content.as_deref(), Some("from phone"));
    assert_eq!(items[0].source_app_bundle_id, None);
    assert_eq!(items[0].source_app_name, None);

    let markup = "<b>Hi &amp; bye</b>";
    let html_answer = content(item(cb::ClipboardItemType::TextHtml, Some(markup), None));
    let w = ClipWorld::with(Setup { drm: PhoneDrm::Answer(Some(html_answer)), ..Setup::default() }).await;
    w.toggle_on().await;
    phone_announces(&w.w, "m-html", CID).await;
    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].kind, HistoryKind::Html);
    assert_eq!(items[0].html_content.as_deref(), Some(markup));
    assert_eq!(items[0].text_content.as_deref(), Some("Hi & bye"));
    assert_eq!(items[0].content_hash, sha256_hex(markup.as_bytes()));

    let png = FakeCodec::image(FakeFormat::Png, 2, 2);
    let image_answer = content(item(cb::ClipboardItemType::Image, None, Some(&png)));
    let w = ClipWorld::with(Setup { drm: PhoneDrm::Answer(Some(image_answer)), ..Setup::default() }).await;
    w.toggle_on().await;
    phone_announces(&w.w, "m-image", CID).await;
    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 1);
    assert_eq!(items[0].kind, HistoryKind::Image);
    assert_eq!(items[0].origin, HistoryOrigin::Phone);
    assert_eq!(items[0].content_hash, sha256_hex(&png));
    assert_eq!(items[0].blob_path, None);
}

#[tokio::test(start_paused = true)]
async fn history_disabled_captures_nothing_but_sync_and_phone_writes_still_work() {
    let mut w = ClipWorld::new().await;
    w.toggle_on().await;
    w.take_events();
    let changed = w.clipboard.history_set_settings(false, true, 100).unwrap();
    assert!(!changed.enabled);
    assert!(w.take_events().contains(&ClipboardEvent::HistoryUpdated));

    w.pasteboard.copy_text("sync only");
    after_copy().await;
    assert!(list(&w, HistoryFilter::All).is_empty());
    assert_eq!(w.announcements().len(), 1);

    let answer = content(item(cb::ClipboardItemType::TextPlain, Some("phone hidden"), None));
    let w = ClipWorld::with(Setup { drm: PhoneDrm::Answer(Some(answer)), ..Setup::default() }).await;
    w.toggle_on().await;
    w.clipboard.history_set_settings(false, true, 100).unwrap();
    phone_announces(&w.w, "m-1", CID).await;
    assert!(list(&w, HistoryFilter::All).is_empty());
    assert_eq!(w.pasteboard.contents(), vec![rep(uti::PLAIN_TEXT, b"phone hidden")]);

    w.clipboard.history_set_settings(true, true, 100).unwrap();
    w.pasteboard.copy_text("captured again");
    after_copy().await;
    assert_eq!(list(&w, HistoryFilter::All).len(), 1);
}

#[tokio::test(start_paused = true)]
async fn pin_delete_clear_restore_and_unknown_ids() {
    let mut w = ClipWorld::new().await;
    w.take_events();
    w.pasteboard.copy_text("one");
    after_copy().await;
    w.pasteboard.copy_text("two");
    after_copy().await;
    assert!(w.announcements().is_empty(), "local history works with sync gates closed");

    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 2);
    let two_id = items[0].id;
    let one_id = items[1].id;
    assert_eq!(items[0].text_content.as_deref(), Some("two"));
    assert_eq!(items[1].text_content.as_deref(), Some("one"));

    w.take_events();
    w.clipboard.history_restore(one_id).unwrap();
    assert_eq!(w.pasteboard.contents(), vec![rep(uti::PLAIN_TEXT, b"one")]);
    after_copy().await;
    assert!(w.announcements().is_empty(), "no sync while the gates are closed");
    assert_eq!(list(&w, HistoryFilter::All).len(), 2, "restore adds no history row");
    assert!(!w.take_events().iter().any(|e| matches!(e, ClipboardEvent::HistoryUpdated)));

    w.take_events();
    assert!(w.clipboard.history_toggle_pin(one_id).unwrap());
    assert!(w.take_events().contains(&ClipboardEvent::HistoryUpdated));
    let pinned = list(&w, HistoryFilter::Pinned);
    assert_eq!(pinned.len(), 1);
    assert_eq!(pinned[0].id, one_id);
    assert_eq!(list(&w, HistoryFilter::All)[0].id, one_id, "pinned first");

    w.take_events();
    assert_eq!(w.clipboard.history_clear_unpinned().unwrap(), 1);
    assert!(w.take_events().contains(&ClipboardEvent::HistoryUpdated));
    let remaining = list(&w, HistoryFilter::All);
    assert_eq!(remaining.len(), 1);
    assert_eq!(remaining[0].id, one_id);
    assert!(remaining[0].is_pinned);
    assert!(list(&w, HistoryFilter::All).iter().all(|i| i.id != two_id));

    assert!(matches!(w.clipboard.history_toggle_pin(999), Err(HistoryError::UnknownItem)));
    assert!(matches!(w.clipboard.history_delete(999), Err(HistoryError::UnknownItem)));
    assert!(matches!(w.clipboard.history_restore(999), Err(HistoryError::UnknownItem)));
    assert_eq!(w.clipboard.history_clear_unpinned().unwrap(), 0);

    w.take_events();
    w.clipboard.history_delete(one_id).unwrap();
    assert!(w.take_events().contains(&ClipboardEvent::HistoryUpdated));
    assert!(list(&w, HistoryFilter::All).is_empty());

    let settings = w.clipboard.history_set_settings(true, true, 500).unwrap();
    assert_eq!(settings.unpinned_limit, 500);
    let clamped = w.clipboard.history_set_settings(true, true, 5).unwrap();
    assert_eq!(clamped.unpinned_limit, 20);
}

#[tokio::test(start_paused = true)]
async fn restoring_syncs_when_gates_open_without_creating_history() {
    let mut w = ClipWorld::new().await;
    w.toggle_on().await;
    w.take_events();
    w.pasteboard.copy_text("one");
    after_copy().await;
    w.pasteboard.copy_text("two");
    after_copy().await;
    assert_eq!(w.announcements().len(), 2);
    let items = list(&w, HistoryFilter::All);
    let one_id = items.iter().find(|i| i.text_content.as_deref() == Some("one")).unwrap().id;

    w.take_events();
    w.clipboard.history_restore(one_id).unwrap();
    after_copy().await;
    settle().await;
    assert_eq!(w.pasteboard.contents(), vec![rep(uti::PLAIN_TEXT, b"one")]);
    assert_eq!(w.announcements().len(), 3, "restored content synced");
    let events = w.take_events();
    assert!(events.contains(&ClipboardEvent::Announced { kind: ClipKind::Text }));
    assert!(!events.contains(&ClipboardEvent::HistoryUpdated), "restore adds no history row");
    assert_eq!(list(&w, HistoryFilter::All).len(), 2);
}

#[tokio::test(start_paused = true)]
async fn image_capture_writes_a_blob_file_and_restore_reads_it() {
    let dir = tempfile::tempdir().unwrap();
    let w =
        ClipWorld::with(Setup { stores: StoreLocation::Directory(dir.path().to_path_buf()), ..Setup::default() }).await;
    let png = FakeCodec::image(FakeFormat::Png, 2, 2);
    let encoded_png = FakeCodec::image_with_len(FakeFormat::Png, 2, 2, 20);
    w.pasteboard.copy(&[(uti::PNG, &png)]);
    after_copy().await;

    let items = list(&w, HistoryFilter::All);
    assert_eq!(items.len(), 1);
    let item = &items[0];
    assert_eq!(item.kind, HistoryKind::Image);
    let blob_path = item.blob_path.as_deref().unwrap();
    assert_eq!(blob_path, format!("clipboard-history/{}.png", item.content_hash));
    let image_path = w.clipboard.history_image_path(item.blob_path.as_deref()).unwrap();
    assert!(std::path::Path::new(&image_path).starts_with(dir.path()));
    assert_eq!(std::fs::read(&image_path).unwrap(), encoded_png);

    w.clipboard.history_restore(item.id).unwrap();
    assert_eq!(w.pasteboard.contents(), vec![rep(uti::PNG, &encoded_png)]);

    std::fs::remove_file(&image_path).unwrap();
    assert!(matches!(w.clipboard.history_restore(item.id), Err(HistoryError::NotRestorable(_))));
}
