//! PC → phone announcements (outbound tag 9).
//!
//! It covers change detection, debounce and echo suppression (poll the change count, ignore the
//! count of the app's own last write, 200 ms trailing debounce), announcing (gates, classification,
//! the SHA-256 content hash, the dedupe) and the announcement message.
//!
//! The steps of announcing, which comments here cite by number:
//! 1. Gates: the account is enrolled, the global switch is on, and some phone supports the clipboard.
//! 2. Classification: the pasteboard's highest recognized kind; nothing is announced without one.
//! 3. Hash: the SHA-256 content hash of what is announced.
//! 4. Dedupe: content whose hash was the last one announced is not announced again.
//! 5. Publish: one announcement to every connected phone.

use std::sync::Arc;

use base64::Engine as _;
use sha2::{Digest, Sha256};
use tokio::time::{Instant, MissedTickBehavior};
use tracing::{debug, info, warn};

use super::image::announcement_png;
use super::pasteboard::{
    ClipKind, ClipboardPasteboard, PasteboardSourceApp, ReadError, classify, file_path_from_url, has_files,
    has_private_marker, read_html, read_image, read_plain_text, uti,
};
use super::store::history::{HistoryCapture, file_paths_json};
use super::{Clipboard, ClipboardEvent, blocking, wire};
use phonelink_core::sync::MutexExt;
use phonelink_core::types::new_guid_lower;
use phonelink_transport::platform::PublishOutcome;

/// What the change-count poll compares against.
#[derive(Debug, Default)]
pub(super) struct WatchState {
    /// The last change count seen; `None` until the first successful read, which is the baseline
    /// (content present when watching starts is not a change).
    pub last_seen: Option<i64>,
    /// The change count the pasteboard had once the app's latest write was complete.
    pub own_write: Option<i64>,
    /// The last read failed (logged when a streak starts and when it ends).
    pub failing: bool,
}

/// The content hash: base64 (standard, padded) of SHA-256.
pub fn content_hash(bytes: &[u8]) -> String {
    base64::prelude::BASE64_STANDARD.encode(Sha256::digest(bytes))
}

impl Clipboard {
    /// One poll: a change count that differs from the last one seen is a change, unless it equals the
    /// count recorded for the app's own latest write. Reads no content. Blocking.
    fn poll_change(&self) -> bool {
        let mut watch = self.watch.lock_or_panic();
        let Some(count) = read_change_count(&*self.pasteboard, &mut watch.failing) else {
            return false;
        };

        match watch.last_seen.replace(count) {
            None => false,
            Some(last) if last == count => false,
            Some(_) if watch.own_write == Some(count) => {
                debug!(change_count = count, "pasteboard change is the engine's own write; ignored");
                false
            }
            Some(_) => true,
        }
    }

    /// Announces the pasteboard, when the debounce fires; also captures local history.
    async fn announce(self: Arc<Self>) {
        self.announce_with(true).await;
    }

    /// Announces a restored history item when the gates are open, without recording it as a new local
    /// clip.
    pub(crate) async fn announce_restored(self: Arc<Self>) {
        self.announce_with(false).await;
    }

    async fn announce_with(self: Arc<Self>, capture_history: bool) {
        let guard = self.announcing.lock().await;
        if self.is_stopped() {
            return;
        }
        let gates_open = self.announcement_gates_open();
        let history_enabled = capture_history && self.history_enabled();
        if !gates_open && !history_enabled {
            return;
        }

        // 2–3. Classify and hash (and capture local history when enabled).
        let me = self.clone();
        let Some(announcement) =
            blocking("pasteboard read", move || me.read_and_capture(gates_open, history_enabled)).await
        else {
            return;
        };

        let Some((kind, hash)) = announcement else {
            return;
        };
        if self.is_stopped() {
            debug!(?kind, "feature stopped while the pasteboard was read; no announcement");
            return;
        }
        if !self.record_new_hash(kind, hash) {
            return;
        }

        drop(guard);
        self.publish_announcement(kind).await;
    }

    fn history_enabled(&self) -> bool {
        match self.store.history_settings() {
            Ok(settings) => settings.enabled,
            Err(e) => {
                warn!(error = %e, "history settings unreadable; no history captured");
                false
            }
        }
    }

    fn read_and_capture(&self, gates_open: bool, history_enabled: bool) -> Option<(ClipKind, String)> {
        let read = self.read_pasteboard(gates_open, history_enabled);
        if let Some(capture) = read.history {
            self.store_local_history(capture, read.source_app);
        }
        read.announcement
    }

    /// Step 1: account enrolled, global switch on, some phone supported (the platform layer is up:
    /// the feature is installed after it). Logs why an announcement is not made.
    fn announcement_gates_open(&self) -> bool {
        if !self.peers.is_enrolled() {
            debug!("account not enrolled; no announcement");
            return false;
        }
        self.global_switch_on() && self.some_phone_supported()
    }

    /// The global switch, `false` (logged) when it is off or unreadable.
    fn global_switch_on(&self) -> bool {
        match self.store.global_switch() {
            Ok(true) => true,
            Ok(false) => {
                debug!("global switch off; no announcement");
                false
            }
            Err(e) => {
                warn!(error = %e, "global switch unreadable; no announcement");
                false
            }
        }
    }

    /// Whether some phone supports the clipboard, `false` (logged) when not or unreadable.
    fn some_phone_supported(&self) -> bool {
        match self.any_phone_supported() {
            Ok(true) => true,
            Ok(false) => {
                debug!("no phone supports the clipboard; no announcement");
                false
            }
            Err(e) => {
                warn!(error = %e, "settings unreadable; no announcement");
                false
            }
        }
    }

    /// Step 4: dedupe; the hash is stored before sending, whatever the send's result. `false` when
    /// the content was already announced.
    fn record_new_hash(&self, kind: ClipKind, hash: String) -> bool {
        let mut last = self.last_hash.lock_or_panic();
        if last.as_deref() == Some(hash.as_str()) {
            debug!(?kind, "pasteboard content already announced; skipped");
            return false;
        }
        *last = Some(hash);
        true
    }

    /// Step 5: one announcement to every connected phone with a context source; the result is
    /// logged. A shutdown while the targets are being found abandons it before anything is sent.
    async fn publish_announcement(&self, kind: ClipKind) {
        let correlation_id = new_guid_lower();
        let handle = tokio::select! {
            biased;
            _ = self.shutdown.cancelled() => {
                debug!(?kind, "feature stopped before the announcement went out");
                return;
            }
            handle = self.msaep.publish(wire::TAG, wire::announcement(&correlation_id)) => handle,
        };

        info!(?kind, %correlation_id, message_id = %handle.message_id, target_count = handle.targets.len(), "PC clipboard announced");
        self.emit(ClipboardEvent::Announced { kind });

        tokio::spawn(async move {
            match handle.outcome().await {
                outcome @ (PublishOutcome::Success | PublishOutcome::NoResults) => {
                    debug!(%correlation_id, ?outcome, "announcement finished");
                }
                outcome @ (PublishOutcome::PartialSuccess | PublishOutcome::Failure) => {
                    warn!(%correlation_id, ?outcome, "announcement not delivered to every phone");
                }
            }
        });
    }

    /// Reads the pasteboard once for the announcement and (when enabled) local history. Blocking.
    fn read_pasteboard(&self, gates_open: bool, history_enabled: bool) -> PasteboardRead {
        let types = match self.pasteboard.types() {
            Ok(types) => types,
            Err(e) => {
                warn!(error = %e, "pasteboard types unreadable; no announcement");
                return PasteboardRead::empty();
            }
        };

        let kind = classify(&types);
        if gates_open && kind.is_none() {
            debug!(raw_types = ?types, "nothing recognized on the pasteboard; no announcement");
        }

        let (announcement, history) = if has_private_marker(&types) {
            (None, None)
        } else if has_files(&types) {
            let history = if history_enabled { self.capture_files() } else { None };
            (None, history)
        } else {
            match kind {
                Some(ClipKind::Text) => self.read_text_clip(gates_open, history_enabled),
                Some(ClipKind::Html) => self.read_html_clip(gates_open, history_enabled),
                Some(ClipKind::Image) => self.read_image_clip(gates_open, history_enabled),
                None => (None, None),
            }
        };

        let source_app = if history.is_some() { self.pasteboard.source_app() } else { None };
        PasteboardRead { announcement, history, source_app }
    }

    fn read_text_clip(
        &self,
        gates_open: bool,
        history_enabled: bool,
    ) -> (Option<(ClipKind, String)>, Option<HistoryCapture>) {
        match read_plain_text(&*self.pasteboard, self.config.text_read_limit) {
            Ok(text) => {
                let announcement =
                    if gates_open { Some((ClipKind::Text, content_hash(text.as_bytes()))) } else { None };
                let history = if history_enabled { Some(HistoryCapture::from_text(text)) } else { None };
                (announcement, history)
            }
            Err(e) => {
                self.log_text_read_error(ClipKind::Text, &e, gates_open, history_enabled);
                (None, None)
            }
        }
    }

    fn log_text_read_error(&self, kind: ClipKind, e: &ReadError, gates_open: bool, history_enabled: bool) {
        if gates_open {
            match e {
                ReadError::TooLong { .. } => {
                    info!(?kind, error = %e, "copied text over the read limit; no announcement");
                }
                _ => {
                    warn!(?kind, error = %e, "copied text not read; no announcement");
                }
            }
        } else if history_enabled {
            match e {
                ReadError::TooLong { .. } => {
                    info!(?kind, error = %e, "copied text over the read limit; not recorded in history");
                }
                _ => {
                    warn!(?kind, error = %e, "copied text not read; not recorded in history");
                }
            }
        }
    }

    fn read_html_clip(
        &self,
        gates_open: bool,
        history_enabled: bool,
    ) -> (Option<(ClipKind, String)>, Option<HistoryCapture>) {
        let mut announcement = None;
        let mut plain = None;
        if gates_open {
            // HTML is announced by the hash of its plain-text representation.
            match read_plain_text(&*self.pasteboard, self.config.text_read_limit) {
                Ok(text) => {
                    announcement = Some((ClipKind::Html, content_hash(text.as_bytes())));
                    plain = Some(text);
                }
                Err(e) => self.log_text_read_error(ClipKind::Html, &e, true, false),
            }
        }

        let history = if history_enabled {
            match read_html(&*self.pasteboard, self.config.text_read_limit) {
                Ok(markup) => {
                    let preview = if gates_open {
                        plain
                    } else {
                        read_plain_text(&*self.pasteboard, self.config.text_read_limit).ok().filter(|p| !p.is_empty())
                    };
                    Some(HistoryCapture::from_html(markup, preview))
                }
                Err(e) => {
                    warn!(error = %e, "copied HTML not read; not recorded in history");
                    None
                }
            }
        } else {
            None
        };
        (announcement, history)
    }

    fn read_image_clip(
        &self,
        gates_open: bool,
        history_enabled: bool,
    ) -> (Option<(ClipKind, String)>, Option<HistoryCapture>) {
        let image = match read_image(&*self.pasteboard) {
            Ok(image) => image,
            Err(e) => {
                if gates_open {
                    warn!(error = %e, "copied image not read; no announcement");
                } else if history_enabled {
                    warn!(error = %e, "copied image not read; not recorded in history");
                }
                return (None, None);
            }
        };

        match announcement_png(&*self.codec, &image) {
            Ok(png) => {
                let announcement = if gates_open { Some((ClipKind::Image, content_hash(&png))) } else { None };
                let history =
                    if history_enabled && !png.is_empty() { Some(HistoryCapture::from_image(png)) } else { None };
                (announcement, history)
            }
            Err(e) => {
                if gates_open {
                    warn!(error = %e, "copied image does not decode; no announcement");
                } else if history_enabled {
                    warn!(error = %e, "copied image does not decode; not recorded in history");
                }
                (None, None)
            }
        }
    }

    fn capture_files(&self) -> Option<HistoryCapture> {
        let data = match self.pasteboard.data(uti::FILE_URL.to_owned()) {
            Ok(Some(data)) => data,
            Ok(None) => {
                debug!("copied file URL absent; not recorded in history");
                return None;
            }
            Err(e) => {
                warn!(error = %e, "copied file URL unreadable; not recorded in history");
                return None;
            }
        };
        let Some(path) = file_path_from_url(&data) else {
            debug!("copied file URL unreadable; not recorded in history");
            return None;
        };
        Some(HistoryCapture::from_files(file_paths_json(&[path])))
    }
}

/// What one pasteboard read produced for the announcement and the history.
struct PasteboardRead {
    announcement: Option<(ClipKind, String)>,
    history: Option<HistoryCapture>,
    source_app: Option<PasteboardSourceApp>,
}

impl PasteboardRead {
    fn empty() -> Self {
        Self { announcement: None, history: None, source_app: None }
    }
}

/// Starts the watcher: poll the change count every `poll_interval`; each detected change re-arms the
/// `debounce` timer; when it fires, announce.
pub(super) fn spawn_watcher(clipboard: &Arc<Clipboard>) {
    let weak = Arc::downgrade(clipboard);
    let shutdown = clipboard.shutdown.clone();
    let (poll_interval, debounce) = (clipboard.config.poll_interval, clipboard.config.debounce);

    tokio::spawn(async move {
        let mut ticker = tokio::time::interval(poll_interval);
        ticker.set_missed_tick_behavior(MissedTickBehavior::Delay);
        let mut deadline: Option<Instant> = None;

        // A poll that panicked, logged once per streak: the poll runs every `poll_interval`.
        let mut poll_panicked = false;

        loop {
            let fire_at = deadline.unwrap_or_else(Instant::now);
            tokio::select! {
                biased;
                _ = shutdown.cancelled() => break,
                _ = ticker.tick() => {
                    let Some(c) = weak.upgrade() else { break };
                    if poll(c, &mut poll_panicked).await {
                        deadline = Some(Instant::now() + debounce);
                    }
                }
                _ = tokio::time::sleep_until(fire_at), if deadline.is_some() => {
                    deadline = None;
                    let Some(c) = weak.upgrade() else { break };
                    tokio::spawn(c.announce());
                }
            }
        }

        debug!("pasteboard watcher stopped");
    });
}

/// The pasteboard's change count, `None` when it is unreadable; a streak of failed reads (`failing`)
/// is logged when it starts and when it ends.
fn read_change_count(pasteboard: &dyn ClipboardPasteboard, failing: &mut bool) -> Option<i64> {
    match pasteboard.change_count() {
        Ok(count) => {
            if std::mem::replace(failing, false) {
                info!("pasteboard change count readable again");
            }
            Some(count)
        }
        Err(e) => {
            if !std::mem::replace(failing, true) {
                warn!(error = %e, "pasteboard change count unreadable; no announcement until it reads again");
            }
            None
        }
    }
}

/// One change-count poll off the async runtime; `false` when it panicked, which is logged when a
/// streak of panics starts.
async fn poll(clipboard: Arc<Clipboard>, panicked: &mut bool) -> bool {
    match tokio::task::spawn_blocking(move || clipboard.poll_change()).await {
        Ok(changed) => {
            *panicked = false;
            changed
        }
        Err(e) => {
            if !std::mem::replace(panicked, true) {
                warn!(error = %e, "pasteboard change-count poll panicked; no announcement, repeats are not logged");
            }
            false
        }
    }
}

#[cfg(test)]
mod tests;
