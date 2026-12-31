//! The clipboard history store: captured clips, its settings, dedupe, pruning and image blobs.
//!
//! Rows live in the global `clipboard.sqlite3` database; image files live under
//! `<store root>/clipboard-history/<content_hash>.png` and only their relative path is stored.

use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::path::PathBuf;

use rusqlite::types::Value;
use rusqlite::{OptionalExtension, Transaction};
use sha2::{Digest, Sha256};
use tracing::warn;

use phonelink_features::shared::auth_code;
use phonelink_features::shared::db::{StoreError, StoreLocation};

use super::{ClipboardStore, read_flag, read_int, write_flag, write_int};

/// Whether history capture is on until the user changes it.
pub const HISTORY_ENABLED_DEFAULT: bool = true;
/// Whether standalone numeric OTP codes are excluded from history until the user changes it.
pub const EXCLUDE_OTP_CODES_DEFAULT: bool = true;
/// How many unpinned items history keeps until the user changes it.
pub const UNPINNED_LIMIT_DEFAULT: u32 = 100;
/// The lowest configurable unpinned limit.
pub const UNPINNED_LIMIT_MIN: u32 = 20;
/// The highest configurable unpinned limit.
pub const UNPINNED_LIMIT_MAX: u32 = 500;
/// The longest standalone numeric string treated as an OTP code.
pub const OTP_MAX_DIGITS: usize = 8;

/// The directory under the store root holding clipboard history image files.
pub const HISTORY_DIR: &str = "clipboard-history";

const HISTORY_ENABLED: &str = "history_enabled";
const EXCLUDE_OTP_CODES: &str = "exclude_otp_codes";
const UNPINNED_LIMIT: &str = "unpinned_limit";

/// Where a history item came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HistoryOrigin {
    Local,
    Phone,
}

impl HistoryOrigin {
    pub fn as_str(self) -> &'static str {
        match self {
            HistoryOrigin::Local => "local",
            HistoryOrigin::Phone => "phone",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        match value {
            "local" => Some(HistoryOrigin::Local),
            "phone" => Some(HistoryOrigin::Phone),
            _ => None,
        }
    }
}

/// What a history item holds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HistoryKind {
    Text,
    Link,
    Html,
    Image,
    File,
}

impl HistoryKind {
    pub fn as_str(self) -> &'static str {
        match self {
            HistoryKind::Text => "text",
            HistoryKind::Link => "link",
            HistoryKind::Html => "html",
            HistoryKind::Image => "image",
            HistoryKind::File => "file",
        }
    }

    fn parse(value: &str) -> Option<Self> {
        match value {
            "text" => Some(HistoryKind::Text),
            "link" => Some(HistoryKind::Link),
            "html" => Some(HistoryKind::Html),
            "image" => Some(HistoryKind::Image),
            "file" => Some(HistoryKind::File),
            _ => None,
        }
    }
}

/// Which history items to list.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HistoryFilter {
    All,
    Pinned,
    Text,
    Links,
    Images,
    Files,
}

/// The persisted clipboard history settings.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistorySettings {
    pub enabled: bool,
    pub exclude_otp_codes: bool,
    pub unpinned_limit: u32,
}

/// One stored clipboard history item.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryItem {
    pub id: i64,
    pub created_at_ms: i64,
    pub origin: HistoryOrigin,
    pub phone_id: Option<String>,
    pub kind: HistoryKind,
    pub content_hash: String,
    pub text_content: Option<String>,
    pub html_content: Option<String>,
    pub blob_path: Option<String>,
    pub source_app_bundle_id: Option<String>,
    pub source_app_name: Option<String>,
    pub is_pinned: bool,
}

/// The content of one captured clip, before it is stored.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryCapture {
    pub kind: HistoryKind,
    pub content_hash: String,
    pub text_content: Option<String>,
    pub html_content: Option<String>,
    pub image_png: Option<Vec<u8>>,
}

/// One item to record, with where it came from.
#[derive(Debug, Clone)]
pub struct HistoryEntry {
    pub origin: HistoryOrigin,
    pub phone_id: Option<String>,
    pub source_app_bundle_id: Option<String>,
    pub source_app_name: Option<String>,
    pub capture: HistoryCapture,
}

/// Whether `text` is a URL with an `http` or `https` scheme and a host.
pub fn is_url(text: &str) -> bool {
    let trimmed = text.trim();
    let Some((scheme, rest)) = trimmed.split_once("://") else {
        return false;
    };
    if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
        return false;
    }
    let authority = rest.split(['/', '?', '#']).next().unwrap_or("");
    if authority.is_empty() || authority.chars().any(char::is_whitespace) {
        return false;
    }
    let host = authority.rsplit('@').next().unwrap_or("").split(':').next().unwrap_or("");
    !host.is_empty()
}

/// The lowercase hex SHA-256 of `bytes`.
pub fn sha256_hex(bytes: &[u8]) -> String {
    hex::encode(Sha256::digest(bytes))
}

/// `text` encoded as one JSON string.
fn json_string(value: &str) -> String {
    let mut out = String::with_capacity(value.len() + 2);
    out.push('"');
    for c in value.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// `paths` encoded as the JSON array stored in `text_content` of `file` items.
pub fn file_paths_json(paths: &[String]) -> String {
    let mut out = String::from("[");
    for (i, path) in paths.iter().enumerate() {
        if i > 0 {
            out.push(',');
        }
        out.push_str(&json_string(path));
    }
    out.push(']');
    out
}

/// A standalone 4 to 8 digit numeric string (`auth_code`'s digit runs and minimum length).
pub fn is_otp_code(text: &str) -> bool {
    let trimmed = text.trim();
    let mut runs = auth_code::digit_runs(trimmed);
    let Some(run) = runs.next() else {
        return false;
    };
    let max = OTP_MAX_DIGITS.min(auth_code::MAX_DIGITS);
    runs.next().is_none() && run.len() == trimmed.len() && (auth_code::MIN_DIGITS..=max).contains(&run.len())
}

impl HistoryCapture {
    /// A plain-text clip, classified as a link when the whole trimmed text is an `http(s)` URL.
    pub fn from_text(text: String) -> Self {
        if is_url(&text) {
            let content = text.trim().to_owned();
            let content_hash = sha256_hex(content.as_bytes());
            Self {
                kind: HistoryKind::Link,
                content_hash,
                text_content: Some(content),
                html_content: None,
                image_png: None,
            }
        } else {
            let content_hash = sha256_hex(text.as_bytes());
            Self {
                kind: HistoryKind::Text,
                content_hash,
                text_content: Some(text),
                html_content: None,
                image_png: None,
            }
        }
    }

    /// An HTML clip with its optional plain-text preview.
    pub fn from_html(markup: String, plain: Option<String>) -> Self {
        let content_hash = sha256_hex(markup.as_bytes());
        let text_content = plain.filter(|p| !p.is_empty());
        Self { kind: HistoryKind::Html, content_hash, text_content, html_content: Some(markup), image_png: None }
    }

    /// An image clip stored as PNG bytes.
    pub fn from_image(png: Vec<u8>) -> Self {
        let content_hash = sha256_hex(&png);
        Self { kind: HistoryKind::Image, content_hash, text_content: None, html_content: None, image_png: Some(png) }
    }

    /// A copied file clip; `paths_json` is the JSON array stored in `text_content`.
    pub fn from_files(paths_json: String) -> Self {
        let content_hash = sha256_hex(paths_json.as_bytes());
        Self {
            kind: HistoryKind::File,
            content_hash,
            text_content: Some(paths_json),
            html_content: None,
            image_png: None,
        }
    }
}

fn is_otp_capture(capture: &HistoryCapture) -> bool {
    match capture.kind {
        HistoryKind::Text | HistoryKind::Link | HistoryKind::Html => {
            capture.text_content.as_deref().is_some_and(is_otp_code)
        }
        HistoryKind::Image | HistoryKind::File => false,
    }
}

fn clamp_limit(limit: u32) -> u32 {
    limit.clamp(UNPINNED_LIMIT_MIN, UNPINNED_LIMIT_MAX)
}

fn read_unpinned_limit(store: &ClipboardStore) -> Result<u32, StoreError> {
    let raw = read_int(&store.global, UNPINNED_LIMIT, i64::from(UNPINNED_LIMIT_DEFAULT))?;
    Ok(clamp_limit(u32::try_from(raw).unwrap_or(UNPINNED_LIMIT_DEFAULT)))
}

/// The persisted clipboard history settings.
pub fn history_settings(store: &ClipboardStore) -> Result<HistorySettings, StoreError> {
    Ok(HistorySettings {
        enabled: read_flag(&store.global, "setting", HISTORY_ENABLED, HISTORY_ENABLED_DEFAULT)?,
        exclude_otp_codes: read_flag(&store.global, "setting", EXCLUDE_OTP_CODES, EXCLUDE_OTP_CODES_DEFAULT)?,
        unpinned_limit: read_unpinned_limit(store)?,
    })
}

/// Writes the history settings (the limit is clamped); returns the effective settings and how many
/// unpinned rows the new limit pruned.
pub fn set_history_settings(
    store: &ClipboardStore,
    enabled: bool,
    exclude_otp_codes: bool,
    unpinned_limit: u32,
) -> Result<(HistorySettings, usize), StoreError> {
    let limit = clamp_limit(unpinned_limit);
    write_flag(&store.global, "setting", HISTORY_ENABLED, HISTORY_ENABLED_DEFAULT, enabled)?;
    write_flag(&store.global, "setting", EXCLUDE_OTP_CODES, EXCLUDE_OTP_CODES_DEFAULT, exclude_otp_codes)?;
    write_int(&store.global, UNPINNED_LIMIT, i64::from(UNPINNED_LIMIT_DEFAULT), i64::from(limit))?;
    let (pruned, orphans) = prune_unpinned(store, limit)?;
    remove_blobs(store, &orphans);
    let settings = history_settings(store)?;
    Ok((settings, pruned))
}

fn ensure_history_dir(store: &ClipboardStore) -> Result<Option<PathBuf>, StoreError> {
    let StoreLocation::Directory(root) = &store.location else {
        return Ok(None);
    };
    let dir = root.join(HISTORY_DIR);
    if !dir.is_dir() {
        std::fs::DirBuilder::new().recursive(true).mode(0o700).create(&dir).map_err(|e| StoreError::Path {
            what: "clipboard history directory not created",
            message: e.to_string(),
        })?;
    }
    Ok(Some(dir))
}

/// Writes `png` as `<HISTORY_DIR>/<hash>.png`; returns its relative path and whether the file was
/// newly created. `None` for a memory store.
fn write_blob(store: &ClipboardStore, hash: &str, png: &[u8]) -> Result<Option<(String, bool)>, StoreError> {
    let Some(dir) = ensure_history_dir(store)? else {
        return Ok(None);
    };
    let name = format!("{hash}.png");
    let path = dir.join(&name);
    let created = !path.exists();
    let write = || -> std::io::Result<()> {
        use std::io::Write as _;
        let mut file = std::fs::OpenOptions::new().write(true).create(true).truncate(true).mode(0o600).open(&path)?;
        file.write_all(png)?;
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
    };
    write().map_err(|e| StoreError::Path { what: "clipboard history image not written", message: e.to_string() })?;
    Ok(Some((format!("{HISTORY_DIR}/{name}"), created)))
}

fn remove_blobs(store: &ClipboardStore, blobs: &[String]) {
    let StoreLocation::Directory(root) = &store.location else {
        return;
    };
    for blob in blobs {
        match std::fs::remove_file(root.join(blob)) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => warn!(error = %e, "clipboard history image not deleted"),
        }
    }
}

fn blob_referenced(tx: &Transaction<'_>, blob: &str) -> Result<bool, StoreError> {
    let count: i64 = tx.query_row("SELECT COUNT(*) FROM clip_history WHERE blob_path = ?1", [blob], |r| r.get(0))?;
    Ok(count > 0)
}

/// Deletes the unpinned rows beyond the latest `limit`; returns the count and the blob paths left
/// unreferenced.
fn prune_tx(tx: &Transaction<'_>, limit: u32) -> Result<(usize, Vec<String>), StoreError> {
    let rows: Vec<(i64, Option<String>)> = {
        let mut stmt = tx.prepare(
            "SELECT id, blob_path FROM clip_history
             WHERE is_pinned = 0 AND id NOT IN (
                 SELECT id FROM clip_history WHERE is_pinned = 0 ORDER BY created_at_ms DESC, id DESC LIMIT ?1
             )",
        )?;
        let rows = stmt.query_map([i64::from(limit)], |r| Ok((r.get(0)?, r.get(1)?)))?;
        rows.collect::<Result<_, _>>()?
    };

    let mut orphans = Vec::new();
    for (id, blob) in rows.iter() {
        tx.execute("DELETE FROM clip_history WHERE id = ?1", [id])?;
        if let Some(blob) = blob {
            if !blob_referenced(tx, blob)? {
                orphans.push(blob.clone());
            }
        }
    }
    Ok((rows.len(), orphans))
}

/// Prunes unpinned rows beyond `limit` (one transaction), then deletes their orphaned image files.
fn prune_unpinned(store: &ClipboardStore, limit: u32) -> Result<(usize, Vec<String>), StoreError> {
    let (pruned, orphans) = store.global.transaction(|tx| prune_tx(tx, limit))?;
    Ok((pruned, orphans))
}

struct RawItem {
    id: i64,
    created_at_ms: i64,
    origin: String,
    phone_id: Option<String>,
    kind: String,
    content_hash: String,
    text_content: Option<String>,
    html_content: Option<String>,
    blob_path: Option<String>,
    source_app_bundle_id: Option<String>,
    source_app_name: Option<String>,
    is_pinned: bool,
}

impl RawItem {
    const COLUMNS: &'static str = "id, created_at_ms, origin, phone_id, kind, content_hash, text_content, \
        html_content, blob_path, source_app_bundle_id, source_app_name, is_pinned";

    fn from_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            id: row.get(0)?,
            created_at_ms: row.get(1)?,
            origin: row.get(2)?,
            phone_id: row.get(3)?,
            kind: row.get(4)?,
            content_hash: row.get(5)?,
            text_content: row.get(6)?,
            html_content: row.get(7)?,
            blob_path: row.get(8)?,
            source_app_bundle_id: row.get(9)?,
            source_app_name: row.get(10)?,
            is_pinned: row.get(11)?,
        })
    }

    fn into_item(self) -> Result<HistoryItem, StoreError> {
        let origin = HistoryOrigin::parse(&self.origin)
            .ok_or_else(|| StoreError::Corrupt(format!("unknown clipboard history origin {}", self.origin)))?;
        let kind = HistoryKind::parse(&self.kind)
            .ok_or_else(|| StoreError::Corrupt(format!("unknown clipboard history kind {}", self.kind)))?;
        Ok(HistoryItem {
            id: self.id,
            created_at_ms: self.created_at_ms,
            origin,
            phone_id: self.phone_id,
            kind,
            content_hash: self.content_hash,
            text_content: self.text_content,
            html_content: self.html_content,
            blob_path: self.blob_path,
            source_app_bundle_id: self.source_app_bundle_id,
            source_app_name: self.source_app_name,
            is_pinned: self.is_pinned,
        })
    }
}

fn escape_like(query: &str) -> String {
    let mut out = String::with_capacity(query.len());
    for c in query.chars() {
        if matches!(c, '\\' | '%' | '_') {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// Records a captured clip, when history is enabled and the clip passes the OTP filter.
///
/// A clip whose hash matches the newest row bumps that row's `created_at_ms` instead of inserting a
/// duplicate; a new row prunes unpinned rows beyond the configured limit. Returns the row id, or
/// `None` when nothing was stored.
pub fn record_history(store: &ClipboardStore, now_ms: i64, entry: HistoryEntry) -> Result<Option<i64>, StoreError> {
    let settings = history_settings(store)?;
    if !settings.enabled {
        return Ok(None);
    }
    if settings.exclude_otp_codes && is_otp_capture(&entry.capture) {
        return Ok(None);
    }

    let (blob_path, created_blob) = match (&entry.capture.image_png, &store.location) {
        (Some(png), StoreLocation::Directory(_)) if !png.is_empty() => {
            match write_blob(store, &entry.capture.content_hash, png)? {
                Some((path, created)) => {
                    let db_path = path.clone();
                    (Some(db_path), Some((path, created)))
                }
                None => (None, None),
            }
        }
        _ => (None, None),
    };

    let outcome = store.global.transaction(|tx| -> Result<(i64, Vec<String>), StoreError> {
        let newest: Option<(i64, String)> = tx
            .query_row(
                "SELECT id, content_hash FROM clip_history ORDER BY created_at_ms DESC, id DESC LIMIT 1",
                [],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?;

        if let Some((id, _)) = newest.filter(|(_, hash)| hash == &entry.capture.content_hash) {
            tx.execute("UPDATE clip_history SET created_at_ms = ?1 WHERE id = ?2", rusqlite::params![now_ms, id])?;
            return Ok((id, Vec::new()));
        }

        tx.execute(
            "INSERT INTO clip_history (
                created_at_ms, origin, phone_id, kind, content_hash, text_content, html_content, blob_path,
                source_app_bundle_id, source_app_name, is_pinned
             ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, 0)",
            rusqlite::params![
                now_ms,
                entry.origin.as_str(),
                entry.phone_id,
                entry.capture.kind.as_str(),
                entry.capture.content_hash,
                entry.capture.text_content,
                entry.capture.html_content,
                blob_path,
                entry.source_app_bundle_id,
                entry.source_app_name,
            ],
        )?;
        let id = tx.last_insert_rowid();
        let (_, orphans) = prune_tx(tx, settings.unpinned_limit)?;
        Ok((id, orphans))
    });

    match outcome {
        Ok((id, orphans)) => {
            remove_blobs(store, &orphans);
            Ok(Some(id))
        }
        Err(e) => {
            if let Some((path, true)) = created_blob {
                remove_blobs(store, &[path]);
            }
            Err(e)
        }
    }
}

/// Lists history items matching `filter` and `query`, pinned first then newest first.
pub fn list_history(
    store: &ClipboardStore,
    filter: HistoryFilter,
    query: &str,
    limit: u32,
    offset: u32,
) -> Result<Vec<HistoryItem>, StoreError> {
    let mut sql = format!("SELECT {} FROM clip_history", RawItem::COLUMNS);
    let mut clauses: Vec<&str> = Vec::new();
    let mut params: Vec<Value> = Vec::new();

    match filter {
        HistoryFilter::All => {}
        HistoryFilter::Pinned => clauses.push("is_pinned = 1"),
        HistoryFilter::Text => clauses.push("kind IN ('text', 'html')"),
        HistoryFilter::Links => clauses.push("kind = 'link'"),
        HistoryFilter::Images => clauses.push("kind = 'image'"),
        HistoryFilter::Files => clauses.push("kind = 'file'"),
    }

    let query = query.trim();
    if !query.is_empty() {
        clauses.push(
            "(text_content LIKE ? ESCAPE '\\' OR html_content LIKE ? ESCAPE '\\' OR source_app_name LIKE ? ESCAPE '\\')",
        );
        let pattern = format!("%{}%", escape_like(query));
        for _ in 0..3 {
            params.push(Value::Text(pattern.clone()));
        }
    }

    if !clauses.is_empty() {
        sql.push_str(" WHERE ");
        sql.push_str(&clauses.join(" AND "));
    }
    sql.push_str(" ORDER BY is_pinned DESC, created_at_ms DESC, id DESC LIMIT ? OFFSET ?");
    params.push(Value::Integer(i64::from(limit.min(UNPINNED_LIMIT_MAX))));
    params.push(Value::Integer(i64::from(offset)));

    let raw: Vec<RawItem> = store.global.read(|conn| {
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(rusqlite::params_from_iter(params.iter()), RawItem::from_row)?;
        rows.collect()
    })?;
    raw.into_iter().map(RawItem::into_item).collect()
}

/// One history item by its id.
pub fn get_history_item(store: &ClipboardStore, id: i64) -> Result<Option<HistoryItem>, StoreError> {
    let raw: Option<RawItem> = store.global.read(|conn| {
        conn.query_row(&format!("SELECT {} FROM clip_history WHERE id = ?1", RawItem::COLUMNS), [id], RawItem::from_row)
            .optional()
    })?;
    raw.map(RawItem::into_item).transpose()
}

/// Toggles the pin of `id`; `None` when there is no such item.
pub fn toggle_pin(store: &ClipboardStore, id: i64) -> Result<Option<bool>, StoreError> {
    store.global.transaction(|tx| {
        let current: Option<bool> =
            tx.query_row("SELECT is_pinned FROM clip_history WHERE id = ?1", [id], |r| r.get(0)).optional()?;
        let Some(current) = current else {
            return Ok(None);
        };
        let next = !current;
        tx.execute("UPDATE clip_history SET is_pinned = ?1 WHERE id = ?2", rusqlite::params![next, id])?;
        Ok(Some(next))
    })
}

/// Deletes `id` and its image file when no other row references it; `false` when there is no such
/// item.
pub fn delete_history_item(store: &ClipboardStore, id: i64) -> Result<bool, StoreError> {
    let (deleted, orphans) = store.global.transaction(|tx| -> Result<(bool, Vec<String>), StoreError> {
        let blob: Option<Option<String>> =
            tx.query_row("SELECT blob_path FROM clip_history WHERE id = ?1", [id], |r| r.get(0)).optional()?;
        let Some(blob) = blob else {
            return Ok((false, Vec::new()));
        };
        tx.execute("DELETE FROM clip_history WHERE id = ?1", [id])?;
        let mut orphans = Vec::new();
        if let Some(blob) = blob {
            if !blob_referenced(tx, &blob)? {
                orphans.push(blob);
            }
        }
        Ok((true, orphans))
    })?;
    if deleted {
        remove_blobs(store, &orphans);
    }
    Ok(deleted)
}

/// Deletes every unpinned item and their unreferenced image files; returns the number deleted.
pub fn clear_unpinned_history(store: &ClipboardStore) -> Result<usize, StoreError> {
    let (cleared, orphans) = store.global.transaction(|tx| -> Result<(usize, Vec<String>), StoreError> {
        let blobs: Vec<String> = {
            let mut stmt = tx
                .prepare("SELECT DISTINCT blob_path FROM clip_history WHERE is_pinned = 0 AND blob_path IS NOT NULL")?;
            let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
            rows.collect::<Result<_, _>>()?
        };
        let cleared = tx.execute("DELETE FROM clip_history WHERE is_pinned = 0", [])?;
        let mut orphans = Vec::new();
        for blob in blobs {
            if !blob_referenced(tx, &blob)? {
                orphans.push(blob);
            }
        }
        Ok((cleared, orphans))
    })?;
    remove_blobs(store, &orphans);
    Ok(cleared)
}

impl ClipboardStore {
    /// The absolute path of `blob_path` under the store root; `None` for a relative-only memory
    /// store or no blob.
    pub fn history_image_path(&self, blob_path: Option<&str>) -> Option<String> {
        let blob = blob_path?;
        let StoreLocation::Directory(root) = &self.location else {
            return None;
        };
        Some(root.join(blob).to_string_lossy().into_owned())
    }

    pub fn history_settings(&self) -> Result<HistorySettings, StoreError> {
        history_settings(self)
    }

    pub fn set_history_settings(
        &self,
        enabled: bool,
        exclude_otp_codes: bool,
        unpinned_limit: u32,
    ) -> Result<(HistorySettings, usize), StoreError> {
        set_history_settings(self, enabled, exclude_otp_codes, unpinned_limit)
    }

    pub fn record_history(&self, now_ms: i64, entry: HistoryEntry) -> Result<Option<i64>, StoreError> {
        record_history(self, now_ms, entry)
    }

    pub fn list_history(
        &self,
        filter: HistoryFilter,
        query: &str,
        limit: u32,
        offset: u32,
    ) -> Result<Vec<HistoryItem>, StoreError> {
        list_history(self, filter, query, limit, offset)
    }

    pub fn get_history_item(&self, id: i64) -> Result<Option<HistoryItem>, StoreError> {
        get_history_item(self, id)
    }

    pub fn toggle_pin(&self, id: i64) -> Result<Option<bool>, StoreError> {
        toggle_pin(self, id)
    }

    pub fn delete_history_item(&self, id: i64) -> Result<bool, StoreError> {
        delete_history_item(self, id)
    }

    pub fn clear_unpinned_history(&self) -> Result<usize, StoreError> {
        clear_unpinned_history(self)
    }
}

#[cfg(test)]
mod tests;
