//! The clipboard feature for the UI ([`crate::features::clipboard`]): the global switch, the
//! selected phone's toggle and state, and the clipboard history.

use std::sync::Arc;

use crate::api::engine::Engine;
use crate::features::FeatureError;
use crate::features::clipboard::history::HistoryError;
use crate::features::clipboard::store::history::{
    HistoryFilter, HistoryItem, HistoryKind, HistoryOrigin, HistorySettings,
};
use crate::features::clipboard::{ClipKind, Clipboard, ClipboardEvent, ClipboardPhone};

use super::{FeatureApiError, core_of, features_of, selected_phone};

/// What the clipboard settings show for the selected phone.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ClipboardPhoneState {
    /// The per-phone toggle (default off).
    pub toggle: bool,
    /// The toggle applies: the phone supports clipboard sharing and the global switch is on.
    pub applicable: bool,
    /// The phone supports clipboard sharing.
    pub capable: bool,
    /// The phone is connected.
    pub available: bool,
    /// Clipboard sharing runs with this phone now.
    pub supported: bool,
}

impl From<&ClipboardPhone> for ClipboardPhoneState {
    fn from(p: &ClipboardPhone) -> Self {
        Self {
            toggle: p.toggle,
            applicable: p.applicable,
            capable: p.capable,
            available: p.available,
            supported: p.supported,
        }
    }
}

/// What a clip carried.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ClipContent {
    Image,
    Html,
    Text,
}

impl From<ClipKind> for ClipContent {
    fn from(k: ClipKind) -> Self {
        match k {
            ClipKind::Image => ClipContent::Image,
            ClipKind::Html => ClipContent::Html,
            ClipKind::Text => ClipContent::Text,
        }
    }
}

/// A change to clipboard sharing, or a clip that moved between this computer and the phone.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Enum)]
pub enum ClipboardChange {
    GlobalSwitchChanged {
        enabled: bool,
    },
    /// What `phone_state` reports may have changed.
    PhoneChanged,
    /// The phone's clip was written to the pasteboard.
    Received {
        content: ClipContent,
    },
    /// This computer's clipboard was announced to the phone.
    Announced {
        content: ClipContent,
    },
    /// The clipboard history or its settings changed.
    HistoryUpdated,
}

impl From<&ClipboardEvent> for ClipboardChange {
    fn from(e: &ClipboardEvent) -> Self {
        match e {
            ClipboardEvent::GlobalSwitchChanged { enabled } => {
                ClipboardChange::GlobalSwitchChanged { enabled: *enabled }
            }
            ClipboardEvent::PhoneChanged { .. } => ClipboardChange::PhoneChanged,
            ClipboardEvent::Received { kind, .. } => ClipboardChange::Received { content: (*kind).into() },
            ClipboardEvent::Announced { kind } => ClipboardChange::Announced { content: (*kind).into() },
            ClipboardEvent::HistoryUpdated => ClipboardChange::HistoryUpdated,
        }
    }
}

/// Where a clipboard history item came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ClipboardHistoryOrigin {
    Local,
    Phone,
}

impl From<HistoryOrigin> for ClipboardHistoryOrigin {
    fn from(origin: HistoryOrigin) -> Self {
        match origin {
            HistoryOrigin::Local => ClipboardHistoryOrigin::Local,
            HistoryOrigin::Phone => ClipboardHistoryOrigin::Phone,
        }
    }
}

/// What a clipboard history item holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ClipboardHistoryKind {
    Text,
    Link,
    Html,
    Image,
    File,
}

impl From<HistoryKind> for ClipboardHistoryKind {
    fn from(kind: HistoryKind) -> Self {
        match kind {
            HistoryKind::Text => ClipboardHistoryKind::Text,
            HistoryKind::Link => ClipboardHistoryKind::Link,
            HistoryKind::Html => ClipboardHistoryKind::Html,
            HistoryKind::Image => ClipboardHistoryKind::Image,
            HistoryKind::File => ClipboardHistoryKind::File,
        }
    }
}

/// Which clipboard history items to list.
#[derive(Debug, Clone, Copy, PartialEq, Eq, uniffi::Enum)]
pub enum ClipboardHistoryFilter {
    All,
    Pinned,
    Text,
    Links,
    Images,
    Files,
}

impl From<ClipboardHistoryFilter> for HistoryFilter {
    fn from(filter: ClipboardHistoryFilter) -> Self {
        match filter {
            ClipboardHistoryFilter::All => HistoryFilter::All,
            ClipboardHistoryFilter::Pinned => HistoryFilter::Pinned,
            ClipboardHistoryFilter::Text => HistoryFilter::Text,
            ClipboardHistoryFilter::Links => HistoryFilter::Links,
            ClipboardHistoryFilter::Images => HistoryFilter::Images,
            ClipboardHistoryFilter::Files => HistoryFilter::Files,
        }
    }
}

/// One stored clipboard history item.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ClipboardHistoryItem {
    pub id: i64,
    pub created_at_ms: i64,
    pub origin: ClipboardHistoryOrigin,
    pub phone_id: Option<String>,
    pub kind: ClipboardHistoryKind,
    pub content_hash: String,
    pub text_content: Option<String>,
    pub html_content: Option<String>,
    /// Absolute path of the stored image, when the item is an image with a stored file.
    pub image_path: Option<String>,
    pub source_app_bundle_id: Option<String>,
    pub source_app_name: Option<String>,
    pub is_pinned: bool,
}

impl From<&HistoryItem> for ClipboardHistoryItem {
    fn from(item: &HistoryItem) -> Self {
        Self {
            id: item.id,
            created_at_ms: item.created_at_ms,
            origin: item.origin.into(),
            phone_id: item.phone_id.clone(),
            kind: item.kind.into(),
            content_hash: item.content_hash.clone(),
            text_content: item.text_content.clone(),
            html_content: item.html_content.clone(),
            image_path: None,
            source_app_bundle_id: item.source_app_bundle_id.clone(),
            source_app_name: item.source_app_name.clone(),
            is_pinned: item.is_pinned,
        }
    }
}

/// The persisted clipboard history settings.
#[derive(Debug, Clone, PartialEq, Eq, uniffi::Record)]
pub struct ClipboardHistorySettings {
    pub enabled: bool,
    pub exclude_otp_codes: bool,
    pub unpinned_limit: u32,
}

impl From<HistorySettings> for ClipboardHistorySettings {
    fn from(settings: HistorySettings) -> Self {
        Self {
            enabled: settings.enabled,
            exclude_otp_codes: settings.exclude_otp_codes,
            unpinned_limit: settings.unpinned_limit,
        }
    }
}

impl From<HistoryError> for FeatureApiError {
    fn from(e: HistoryError) -> Self {
        match e {
            HistoryError::Store(e) => FeatureApiError::from(e),
            HistoryError::UnknownItem => FeatureApiError::UnknownItem { what: "clipboard history item".into() },
            HistoryError::NotRestorable(reason) => FeatureApiError::NotAvailable { reason },
            HistoryError::Edge(e) => FeatureApiError::Internal { message: e.to_string() },
        }
    }
}

/// The clipboard feature.
#[derive(uniffi::Object)]
pub struct ClipboardApi {
    engine: Arc<Engine>,
}

impl ClipboardApi {
    pub(crate) fn new(engine: Arc<Engine>) -> Arc<Self> {
        Arc::new(Self { engine })
    }

    fn run<T>(
        &self,
        f: impl FnOnce(&Clipboard, &crate::types::DcgClient) -> Result<T, FeatureError>,
    ) -> Result<T, FeatureApiError> {
        let core = core_of(&self.engine)?;
        let _runtime = core.enter_runtime();
        let feature = features_of(&core)?.clipboard.clone();
        let phone = selected_phone(&core)?;
        Ok(f(&feature, &phone)?)
    }

    fn run_global<T>(&self, f: impl FnOnce(&Clipboard) -> Result<T, HistoryError>) -> Result<T, FeatureApiError> {
        let core = core_of(&self.engine)?;
        let _runtime = core.enter_runtime();
        let feature = features_of(&core)?.clipboard.clone();
        Ok(f(&feature)?)
    }

    fn history_item(feature: &Clipboard, item: &HistoryItem) -> ClipboardHistoryItem {
        let mut view = ClipboardHistoryItem::from(item);
        view.image_path = feature.history_image_path(item.blob_path.as_deref());
        view
    }
}

#[uniffi::export]
impl ClipboardApi {
    /// The global switch (default on); it decides whether this computer offers clipboard sharing at all.
    pub fn global_switch(&self) -> Result<bool, FeatureApiError> {
        self.run(|f, _| f.global_switch())
    }

    /// Turns clipboard sharing for this computer on or off; a change is saved and told to every phone.
    pub fn set_global_switch(&self, enabled: bool) -> Result<(), FeatureApiError> {
        self.run(|f, _| f.set_global_switch(enabled))
    }

    /// The selected phone's clipboard state; `None` while the phone is not in the account's list.
    pub fn phone_state(&self) -> Result<Option<ClipboardPhoneState>, FeatureApiError> {
        self.run(|f, phone| f.phone(phone)).map(|p| p.as_ref().map(Into::into))
    }

    /// The selected phone's toggle.
    pub fn set_phone_toggle(&self, enabled: bool) -> Result<(), FeatureApiError> {
        self.run(|f, phone| f.set_phone_toggle(phone, enabled))
    }

    /// Lists clipboard history items, pinned first then newest first; `query` matches text, HTML
    /// and source app names case-insensitively.
    pub fn list_history(
        &self,
        filter: ClipboardHistoryFilter,
        query: String,
        limit: u32,
        offset: u32,
    ) -> Result<Vec<ClipboardHistoryItem>, FeatureApiError> {
        self.run_global(|feature| {
            let items = feature.history_list(filter.into(), &query, limit, offset)?;
            Ok(items.iter().map(|item| Self::history_item(feature, item)).collect())
        })
    }

    /// Toggles the pin of a history item; returns the new pinned state.
    pub fn toggle_pin(&self, id: i64) -> Result<bool, FeatureApiError> {
        self.run_global(|feature| feature.history_toggle_pin(id))
    }

    /// Deletes one history item and its stored image, if any.
    pub fn delete_history_item(&self, id: i64) -> Result<(), FeatureApiError> {
        self.run_global(|feature| feature.history_delete(id))
    }

    /// Deletes every unpinned history item; returns how many were deleted.
    pub fn clear_unpinned_history(&self) -> Result<u32, FeatureApiError> {
        self.run_global(|feature| feature.history_clear_unpinned())
    }

    /// Writes a history item back to the pasteboard and syncs it to phones when clipboard sharing
    /// allows it.
    pub fn restore_history_item(&self, id: i64) -> Result<(), FeatureApiError> {
        self.run_global(|feature| feature.history_restore(id))
    }

    /// The persisted clipboard history settings.
    pub fn history_settings(&self) -> Result<ClipboardHistorySettings, FeatureApiError> {
        self.run_global(|feature| Ok(feature.history_settings()?.into()))
    }

    /// Updates the clipboard history settings; `unpinned_limit` is clamped between 20 and 500 and
    /// lowering it prunes unpinned items immediately.
    pub fn set_history_settings(
        &self,
        enabled: bool,
        exclude_otp_codes: bool,
        unpinned_limit: u32,
    ) -> Result<ClipboardHistorySettings, FeatureApiError> {
        self.run_global(|feature| Ok(feature.history_set_settings(enabled, exclude_otp_codes, unpinned_limit)?.into()))
    }
}
