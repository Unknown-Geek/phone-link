//! Clipboard history capture and restore for the [`Clipboard`] feature.
//!
//! Local copies are captured by the pasteboard watcher (with the frontmost application from the
//! pasteboard edge); phone clips are captured when they are written to the pasteboard. Restoring an
//! item writes its representations back to the pasteboard as the feature's own write and asks the
//! announcement path to sync it when the gates are open.

use std::sync::Arc;

use tracing::warn;

use phonelink_core::edge::EdgeError;
use phonelink_core::sync::MutexExt;
use phonelink_core::types::DcgClient;
use phonelink_features::shared::db::StoreError;

use crate::pasteboard::{ClipboardPasteboardData, PasteboardSourceApp, representation, uti};
use crate::store::history::{
    HistoryCapture, HistoryEntry, HistoryFilter, HistoryItem, HistoryKind, HistoryOrigin, HistorySettings,
};
use crate::{Clipboard, ClipboardEvent};

/// Why a clipboard history operation failed.
#[derive(Debug, thiserror::Error)]
pub enum HistoryError {
    #[error(transparent)]
    Store(#[from] StoreError),
    #[error("unknown clipboard history item")]
    UnknownItem,
    #[error("the clipboard history item cannot be restored: {0}")]
    NotRestorable(String),
    #[error("pasteboard: {0}")]
    Edge(#[from] EdgeError),
}

fn parse_json_string_array(text: &str) -> Option<Vec<String>> {
    let mut chars = text.trim().chars().peekable();
    if chars.next()? != '[' {
        return None;
    }
    let mut values = Vec::new();
    loop {
        match chars.next()? {
            ']' => return Some(values),
            ',' => continue,
            c if c.is_whitespace() => continue,
            '"' => {
                let mut value = String::new();
                loop {
                    match chars.next()? {
                        '"' => break,
                        '\\' => match chars.next()? {
                            '"' => value.push('"'),
                            '\\' => value.push('\\'),
                            '/' => value.push('/'),
                            'n' => value.push('\n'),
                            'r' => value.push('\r'),
                            't' => value.push('\t'),
                            'u' => {
                                let mut hex = String::new();
                                for _ in 0..4 {
                                    hex.push(chars.next()?);
                                }
                                value.push(char::from_u32(u32::from_str_radix(&hex, 16).ok()?)?);
                            }
                            _ => return None,
                        },
                        c => value.push(c),
                    }
                }
                values.push(value);
            }
            _ => return None,
        }
    }
}

fn file_url_from_path(path: &str) -> String {
    let mut out = String::from("file://");
    for &byte in path.as_bytes() {
        let c = byte as char;
        if byte.is_ascii_alphanumeric() || matches!(c, '/' | '-' | '.' | '_' | '~') {
            out.push(c);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

impl Clipboard {
    pub(crate) fn now_ms(&self) -> i64 {
        phonelink_core::time::unix_ms(self.clock.now())
    }

    pub(crate) fn store_local_history(&self, capture: HistoryCapture, source_app: Option<PasteboardSourceApp>) -> bool {
        if self.is_stopped() {
            return false;
        }
        let entry = HistoryEntry {
            origin: HistoryOrigin::Local,
            phone_id: None,
            source_app_bundle_id: source_app.as_ref().map(|app| app.bundle_id.clone()),
            source_app_name: source_app.as_ref().map(|app| app.display_name.clone()),
            capture,
        };
        self.record_history_entry(entry)
    }

    pub(crate) fn record_phone_history(&self, phone: &DcgClient, capture: HistoryCapture) -> bool {
        if self.is_stopped() {
            return false;
        }
        let entry = HistoryEntry {
            origin: HistoryOrigin::Phone,
            phone_id: Some(phone.id.clone()),
            source_app_bundle_id: None,
            source_app_name: None,
            capture,
        };
        self.record_history_entry(entry)
    }

    fn record_history_entry(&self, entry: HistoryEntry) -> bool {
        match self.store.record_history(self.now_ms(), entry) {
            Ok(Some(_)) => {
                self.emit(ClipboardEvent::HistoryUpdated);
                true
            }
            Ok(None) => false,
            Err(e) => {
                warn!(error = %e, "clipboard history not recorded");
                false
            }
        }
    }

    pub(crate) fn spawn_restored_sync(self: &Arc<Self>) {
        let me = self.clone();
        tokio::spawn(async move { me.announce_restored().await });
    }

    pub fn history_list(
        &self,
        filter: HistoryFilter,
        query: &str,
        limit: u32,
        offset: u32,
    ) -> Result<Vec<HistoryItem>, HistoryError> {
        Ok(self.store.list_history(filter, query, limit, offset)?)
    }

    pub fn history_image_path(&self, blob_path: Option<&str>) -> Option<String> {
        self.store.history_image_path(blob_path)
    }

    pub fn history_settings(&self) -> Result<HistorySettings, HistoryError> {
        Ok(self.store.history_settings()?)
    }

    pub fn history_set_settings(
        &self,
        enabled: bool,
        exclude_otp_codes: bool,
        unpinned_limit: u32,
    ) -> Result<HistorySettings, HistoryError> {
        let before = self.store.history_settings()?;
        let (after, pruned) = self.store.set_history_settings(enabled, exclude_otp_codes, unpinned_limit)?;
        if before != after || pruned > 0 {
            self.emit(ClipboardEvent::HistoryUpdated);
        }
        Ok(after)
    }

    pub fn history_toggle_pin(&self, id: i64) -> Result<bool, HistoryError> {
        let Some(pinned) = self.store.toggle_pin(id)? else {
            return Err(HistoryError::UnknownItem);
        };
        self.emit(ClipboardEvent::HistoryUpdated);
        Ok(pinned)
    }

    pub fn history_delete(&self, id: i64) -> Result<(), HistoryError> {
        if !self.store.delete_history_item(id)? {
            return Err(HistoryError::UnknownItem);
        }
        self.emit(ClipboardEvent::HistoryUpdated);
        Ok(())
    }

    pub fn history_clear_unpinned(&self) -> Result<u32, HistoryError> {
        let cleared = self.store.clear_unpinned_history()?;
        if cleared > 0 {
            self.emit(ClipboardEvent::HistoryUpdated);
        }
        Ok(u32::try_from(cleared).unwrap_or(u32::MAX))
    }

    fn restore_representations(&self, item: &HistoryItem) -> Result<Vec<ClipboardPasteboardData>, HistoryError> {
        match item.kind {
            HistoryKind::Text | HistoryKind::Link => {
                let text =
                    item.text_content.clone().ok_or_else(|| HistoryError::NotRestorable("no text is stored".into()))?;
                Ok(vec![representation(uti::PLAIN_TEXT, text.into_bytes())])
            }
            HistoryKind::Html => {
                let html =
                    item.html_content.clone().ok_or_else(|| HistoryError::NotRestorable("no HTML is stored".into()))?;
                let mut representations = vec![representation(uti::HTML, html.into_bytes())];
                if let Some(text) = item.text_content.as_ref().filter(|text| !text.is_empty()) {
                    representations.push(representation(uti::PLAIN_TEXT, text.clone().into_bytes()));
                }
                Ok(representations)
            }
            HistoryKind::Image => {
                let path = self
                    .store
                    .history_image_path(item.blob_path.as_deref())
                    .ok_or_else(|| HistoryError::NotRestorable("no image file is stored".into()))?;
                let png = std::fs::read(&path)
                    .map_err(|e| HistoryError::NotRestorable(format!("image file unreadable: {e}")))?;
                Ok(vec![representation(uti::PNG, png)])
            }
            HistoryKind::File => {
                let json = item
                    .text_content
                    .as_deref()
                    .ok_or_else(|| HistoryError::NotRestorable("no file path is stored".into()))?;
                let paths = parse_json_string_array(json)
                    .ok_or_else(|| HistoryError::NotRestorable("file paths are unreadable".into()))?;
                let first =
                    paths.first().ok_or_else(|| HistoryError::NotRestorable("no file path is stored".into()))?;
                let url = file_url_from_path(first);
                Ok(vec![representation(uti::FILE_URL, url.into_bytes())])
            }
        }
    }

    /// Writes the item back to the pasteboard as the feature's own write, then asks the announcement
    /// path to sync it when the clipboard gates are open.
    pub fn history_restore(&self, id: i64) -> Result<(), HistoryError> {
        let item = self.store.get_history_item(id)?.ok_or(HistoryError::UnknownItem)?;
        let representations = self.restore_representations(&item)?;
        if self.is_stopped() {
            return Ok(());
        }

        {
            let mut watch = self.watch.lock_or_panic();
            let written = self.pasteboard.write(representations).map_err(HistoryError::Edge)?;
            watch.own_write = Some(written.change_count);
            if let Some(failure) = written.failure {
                return Err(HistoryError::NotRestorable(failure));
            }
        }

        if let Some(me) = self.me.upgrade() {
            me.spawn_restored_sync();
        }
        Ok(())
    }
}
