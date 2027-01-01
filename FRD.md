# Functional Requirements Document (FRD): Phone Link macOS (LinkMyMac Feature Parity)

## 1. Purpose and Scope

This document defines the architecture, feature specifications, file boundaries, and verification gates required to extend `unknown-geek/phone-link` into a full LinkMyMac-class macOS application powered by the repository's existing Microsoft Link to Windows (LTW) Rust protocol engine.

### Hard Constraints for Coding Agents
1. **Do not rewrite the Rust protocol engine.** The `engine/` workspace already implements Microsoft's DCG, SignalR, `PBValueSet`, and `nano` (ICE/STUN/SRTP) stacks across 24 crates, exports Swift bindings via UniFFI, and links into a native SwiftUI macOS app under `gui/mac/`.
2. **Do not introduce Electron, Tauri, or a custom Android companion app.** All macOS features stay in native Swift 6 (`SwiftUI` / `AppKit`) and Rust (`engine/`), talking to stock Link to Windows on Android (plus an optional, opt-in ADB fast-path in Phase 3).
3. **Keep Microsoft DCG/SignalR as the LTW control plane.** Stock Link to Windows connects only to Microsoft endpoints (`https://dcg.microsoft.com/` and `relayhub/`). Use direct connections (USB-C, local Wi-Fi, phone hotspot, or direct Tailscale WireGuard peer-to-peer with Tailscale's built-in DERP fallback) only for FR-07 `adb-bridge` and bulk-transfer traffic, plus peer-path visibility in FR-06.
4. **Do not break existing CI gates.** Every change must pass `just check` (`engine-lint`, `engine-test`, `gui-test`, and `gui-strings-check`) without relaxing clippy warnings, layering checks (`engine/scripts/layers.py`), or constant-log checks (`engine/scripts/log_calls.py`).

---

## 2. Repository Baseline (What Already Exists)

Agents must audit and reuse these existing subsystems rather than duplicating them:

* **Rust Protocol Engine (`engine/`):** Contains 24 workspace crates (`app`, `audio`, `bluetooth`, `calling`, `clipboard`, `connected-camera`, `contacts`, `core`, `device-status`, `features`, `file-transfer`, `hotspot`, `messaging`, `nano`, `notifications`, `phone-apps`, `phone-files`, `photos`, `proto`, `remote-control`, `remote-snipping`, `screen-mirroring`, `transport`, `wallpaper`) and the UniFFI surface under `engine/src/api/`.
* **Network & Relay Core (`engine/crates/core`, `transport`, `nano`):** `core/src/constants/mod.rs` defines DCG endpoints; `transport/src/relay/` handles SignalR negotiation; `nano/src/netif/mod.rs` gathers up interfaces via `getifaddrs`; `nano/src/ice/candidate/mod.rs` classifies IPv4/IPv6 addresses (`100.64.0.0/10` falls through to `AddressType::Unicast`; `fd7a::/48` matches `AddressType::Private`); `nano/src/srtp/mod.rs` encrypts media with AEAD-AES-128-GCM SRTP; `nano/src/cloud_relay/mod.rs` requests Microsoft STUN/TURN servers.
* **Native macOS App (`gui/mac/PhoneLink/` & `gui/mac/PhoneLinkKit/`):** SwiftUI app (macOS 14+, Apple Silicon and Intel) with `AppDelegate.swift`, `MainWindow.swift`, `PhoneMenu.swift`, `PhoneArea.swift`, `PhoneControlTiles.swift`, `SendFilesView.swift`, `MirrorWindowView.swift`, `CameraControlView.swift`, and offline unit tests in `PhoneLinkKitTests/`.
* **Existing macOS OS Edges (`gui/mac/PhoneLinkKit/Edges/`):** `KeychainStore.swift`, `PasteboardAdapter.swift`, `UserNotifier.swift`, `PhoneBluetoothAdapter.swift`, `HotspotWifiAdapter.swift`, `NetworkPathMonitor.swift`, `SessionLockMonitor.swift`, `MirrorVideoLayer.swift`, `MirrorAudioPlayer.swift`, `H264Decoder.swift`, `PhoneCameraAdapter.swift`, and `CameraExtensionActivator.swift`.
* **Existing macOS System Extensions:**
  * `gui/mac/PhoneCameraExtension/`: CoreMediaIO virtual webcam extension (`CMIOExtension`) wired via `PhoneCameraShared.swift`.
  * `gui/mac/PhoneFilesProvider/`: Sandboxed `NSFileProviderReplicatedExtension` that mounts Android storage in the Finder sidebar via App Group XPC (`PhoneFilesXPC.swift`).
* **Build Pipeline (`justfile` & `gui/mac/scripts/build-engine.sh`):** Builds `libphonelink_engine.a` in `engine/target/app/` and runs `uniffi-bindgen` in `engine/target/bindgen/` (kept separate from `engine/target/debug/` to prevent staticlib feature collisions).

---

## 3. Feature Parity Matrix and Gap Analysis

| LinkMyMac Feature | Status in Repo | Existing Code to Reuse | Delta to Build |
| :--- | :--- | :--- | :--- |
| **Universal Clipboard Sync** | Built | `engine/crates/clipboard`, `PasteboardAdapter.swift` | Add SQLite history storage, source app metadata, favorites, and floating Clipboard Shelf UI (FR-01) |
| **Link Ring (Floating HUD)** | Missing | `FileTransferModel`, `NotificationsModel`, `ConnectedCameraModel`, `ScreenMirroringModel` | Build radial `NSPanel` HUD, instant drop send, and temporary collection tray (FR-02) |
| **Finder File Integration** | Built | `PhoneFilesProvider`, `FileTransferModel`, `PhoneArea.swift`, `SendFilesView.swift` | Add macOS Finder Share Extension and inbound desktop drop toast (FR-03) |
| **Quick Controls & Earbuds** | Partial | `PhoneControlTiles.swift`, `PhoneMenu.swift`, `DeviceStatusModel` | Add Webcam tile, Bluetooth Earbud Pull/Release switcher, and Follow-Phone-DND alert rule (FR-04) |
| **Messages, OTP & Web Tabs** | Partial | `engine/crates/messaging` (incl. `notify/codes`), `MessagesModel.swift` | Add compact/split layout toggle, one-click OTP copy banner, and optional isolated `WKWebView` tabs for Google Messages and WhatsApp (FR-05) |
| **Connection Health & Repair** | Partial | `EngineController.swift`, `NetworkPathMonitor.swift`, `SettingsLogSection.swift`, `nano/src/ice` | Add live transport diagnostics popover (`Local Wi-Fi` vs. `Tailscale` vs. `CloudRelay`, FileProvider, Camera Extension) and one-click Repair Session action (FR-06) |
| **Screen Mirroring, Bulk Files & Tailscale Path** | Built (LTW `nano`) | `engine/crates/nano`, `screen-mirroring`, `phone-apps`, `MirrorVideoLayer.swift` | Add optional opt-in `adb-bridge` crate supporting USB-C, mDNS Wireless Debugging, and direct Tailscale IP / MagicDNS targeting (direct WireGuard P2P first, built-in Tailscale DERP fallback) (FR-07) |
| **Virtual Webcam** | Built | `connected-camera`, `PhoneCameraExtension`, `CameraControlView.swift` | Expose direct toggle in Quick Controls and Link Ring (FR-02, FR-04) |
| **Phone Calls** | Built (Control Only) | `calling`, `bluetooth`, `CallControlModel.swift`, `IncomingCallView.swift` | Keep as-is on macOS (macOS does not grant third-party apps Bluetooth HFP SCO voice links, as documented in `README.md`) |
| **Media Remote** | Built | `audio`, `MediaControlsModel.swift`, `MediaControlItems.swift` | Keep existing `MPNowPlayingInfoCenter` and menu-bar controls; surface playback shortcut in Link Ring (FR-02) |
| **Duo Mode (1 Phone, 2 Macs)** | Partial | `app`, `PhonePickerView.swift`, `SettingsAccountPcsSection.swift` | Add clear active-mirroring lock UI and one-click session takeover prompt (FR-08) |
| **Photo Edge (Android Glow Overlay)** | Out of Scope | None | **Explicitly Excluded.** Requires an Android app with `SYSTEM_ALERT_WINDOW` and `ACTION_DROP` listeners. Use `PhoneFilesProvider` in Finder, mirrored Gallery drag-out, or Android Share Sheet instead |
| **LinkMyDrop (Non-Linked Nearby Devices)** | Deferred | None | **Explicitly Deferred to Phase 4.** Do not implement in Phases 1 to 3 |

---

## 4. Functional Requirements

### FR-01: Persistent Clipboard History and Floating Clipboard Shelf

**Context:** `engine/crates/clipboard/src/store/mod.rs` currently stores only boolean settings (`setting` and `phone_setting`), and `PasteboardAdapter.swift` only reads and writes the active clipboard.

#### FR-01.1: Rust Engine Extensions (`engine/crates/clipboard`, `engine/src/api/clipboard.rs`)
1. **Database Migration:** Add a new migration in `engine/crates/clipboard/src/store/mod.rs` creating a `clip_history` table in the global clipboard SQLite database:
   * `id INTEGER PRIMARY KEY AUTOINCREMENT`
   * `created_at_ms INTEGER NOT NULL`
   * `origin TEXT NOT NULL` (`'local'` or `'phone'`)
   * `phone_id TEXT` (nullable for local copies)
   * `kind TEXT NOT NULL` (`'text'`, `'link'`, `'html'`, `'image'`, `'file'`)
   * `content_hash TEXT NOT NULL` (SHA-256 hex for deduplication)
   * `text_content TEXT` (UTF-8 body for text, link URL, or file paths JSON)
   * `html_content TEXT` (optional raw HTML)
   * `blob_path TEXT` (relative path to PNG/JPEG thumbnail or full image file stored inside the app's clipboard cache directory; do not store multi-MB raw PNG blobs in SQLite rows)
   * `source_app_bundle_id TEXT` (macOS bundle ID when `origin = 'local'`)
   * `source_app_name TEXT` (macOS app display name when `origin = 'local'`)
   * `is_pinned INTEGER NOT NULL DEFAULT 0`
2. **Deduplication and Pruning:**
   * If a newly captured item matches the most recent item's `content_hash`, update `created_at_ms` instead of inserting a duplicate.
   * Keep the latest `N` unpinned items (default `100`, configurable between `20` and `500`). Do not auto-prune items where `is_pinned = 1`. Delete orphaned image files from disk whenever rows are pruned or deleted.
3. **Privacy and Filtering Rules:**
   * Maintain existing concealed and transient pasteboard drops in `engine/crates/clipboard/src/pasteboard/mod.rs` (`org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, `org.nspasteboard.AutoGeneratedType`) so password manager entries do not enter `clip_history` or sync to Android.
   * Add a boolean setting `exclude_otp_codes` (default `true`): skip persisting standalone 4 to 8 digit numeric strings that match common OTP patterns.
   * Add a boolean setting `history_enabled` (default `true`): when `false`, live two-way clipboard sync continues working, and zero entries are written to `clip_history`.
4. **Source App Capture:**
   * Extend `ClipboardPasteboard` in `engine/crates/clipboard/src/pasteboard/mod.rs` with a method returning `Option<PasteboardSourceApp>` (`bundle_id: String`, `display_name: String`).
   * Implement it in `gui/mac/PhoneLinkKit/Edges/PasteboardAdapter.swift` by reading `NSWorkspace.shared.frontmostApplication` on a safe path when local pasteboard changes are read.
5. **UniFFI API Surface (`engine/src/api/clipboard.rs`):**
   * Export `ClipboardHistoryItem`, `ClipboardHistoryFilter` (`All`, `Pinned`, `Text`, `Links`, `Images`, `Files`), and `ClipboardHistorySettings` records.
   * Export methods: `list_history(filter, query, limit, offset)`, `toggle_pin(id)`, `delete_history_item(id)`, `clear_unpinned_history()`, `restore_history_item(id)` (writes back to pasteboard and optionally syncs), `history_settings()`, and `set_history_settings(...)`.
   * Add `ClipboardChange::HistoryUpdated` event variant.

#### FR-01.2: macOS Clipboard Shelf UI
* **New Files:**
  * `gui/mac/PhoneLinkKit/Models/Clipboard/ClipboardShelfModel.swift`
  * `gui/mac/PhoneLink/Views/ClipboardShelf/ClipboardShelfPanel.swift`
  * `gui/mac/PhoneLink/Views/ClipboardShelf/ClipboardShelfView.swift`
  * `gui/mac/PhoneLink/Views/ClipboardShelf/ClipboardCardView.swift`
* **Window Behavior:** Non-activating floating `NSPanel` (`styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView]`, `level: .floating`, `collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary]`). Opens via a user-configurable global shortcut (default `Option+Shift+V`) or from `PhoneMenu` / `LinkRing`.
* **Card Layouts:**
  * **Text:** Up to 4 lines of preview text, character count, relative timestamp, source app icon (resolved via `NSWorkspace.shared.icon(forFile:)` from bundle ID) or phone glyph.
  * **Link:** Extracted hostname badge, full URL preview, "Open in Browser" button.
  * **Image:** Aspect-fit thumbnail, pixel dimensions, "Save to Disk..." button, and drag-out support (`NSItemProvider`).
  * **File:** Filename, file icon, and drag-out support.
* **Keyboard Navigation:** Search field receives focus on open. `Up`/`Down` moves selection, `Return` copies the selected item to `NSPasteboard` and dismisses the panel, `Cmd+P` toggles pin, `Cmd+Backspace` deletes the item, `Escape` closes the panel.
* **Acceptance Criteria:** Copying text on Android appears in the Shelf within ~1 second; copying a password from Apple Passwords or Bitwarden does not appear in the Shelf; pinning an item keeps it across app restarts and "Clear Unpinned".

---

### FR-02: Link Ring (Floating Quick-Action HUD and Temporary File Tray)

**Context:** Pure macOS presentation and orchestration layer. Zero changes to Rust protocol crates are required.

* **New Files:**
  * `gui/mac/PhoneLinkKit/Models/LinkRing/LinkRingModel.swift`
  * `gui/mac/PhoneLink/Views/LinkRing/LinkRingPanel.swift`
  * `gui/mac/PhoneLink/Views/LinkRing/LinkRingView.swift`
  * `gui/mac/PhoneLink/Views/LinkRing/CollectionTrayPopover.swift`
  * `gui/mac/PhoneLink/App/GlobalHotKeyManager.swift` (using Carbon `RegisterEventHotKey` so it works without Accessibility permissions)
* **Summon and Dismissal:**
  * Triggered via configurable global hotkey (default `Option+Space` or `Control+Option+L`, customizable in Settings -> General) or `PhoneMenu`.
  * Appears centered at `NSEvent.mouseLocation` (clamped inside `NSScreen.main.visibleFrame`), or optionally anchored to a user-chosen screen edge.
  * Dismisses on `Escape`, hotkey press, or click outside the panel, unless a file drag is hovering over a drop zone or a sub-popover is open.
* **Ring Segments (5 Fixed Actions):**
  1. **Send Now (Drop Zone):** Accepts dropped Finder files (`UTType.fileURL`) and dragged web images (`UTType.image`). Dropping immediately invokes `FileTransferModel` send and animates a circular progress ring around the wedge.
  2. **Collect Tray (Temporary Staging Zone):** Dropping files appends unique URLs to `LinkRingModel.stagedFiles: [URL]` without sending yet. Displays an item count badge. Clicking opens `CollectionTrayPopover` showing file thumbnails, individual remove buttons, "Send All" (dispatches batch to `FileTransferModel`), and "Clear". `AppDelegate.applicationWillTerminate` must clear `stagedFiles` (do not persist across quits).
  3. **Clipboard Favorites:** Clicking opens a compact list of pinned items from `ClipboardShelfModel`. Clicking an item copies it to `NSPasteboard` and dismisses the Ring.
  4. **Notifications:** Shows unread badge count from `NotificationsModel`. Clicking opens active phone notifications with one-click Dismiss and inline Reply.
  5. **Quick Actions:** One-click toggles for Phone Screen Mirror (`ScreenMirroringModel`), Virtual Webcam (`ConnectedCameraModel`), Earbud Switch (`EarbudSwitcherModel`), and Media Play/Pause (`MediaControlsModel`).
* **Acceptance Criteria:** Dragging 3 files one by one from different Finder folders into Collect Tray stages all 3, clicking "Send All" transfers them to Android via `FileTransferModel`, and quitting the app resets the tray to 0 items.

---

### FR-03: Finder Share Extension and Inbound Desktop Drop Banner

**Context:** `gui/mac/PhoneLink.xcodeproj` already builds `PhoneFilesProvider` using an App Group (`$(TeamIdentifierPrefix)$(PHONELINK_BUNDLE_ID)`) and XPC (`PhoneFilesXPC.swift`).

* **New Xcode Target (`gui/mac/PhoneShareExtension/`):**
  * Standard macOS Share Extension (`com.apple.share-services`) configured with `NSExtensionActivationSupportsFileWithMaxCount = 20`, `NSExtensionActivationSupportsImageWithMaxCount = 20`, and `NSExtensionActivationSupportsText = true`.
  * Sandboxed, joined to the same App Group as `PhoneLink` and `PhoneFilesProvider`.
  * **Strict Rule:** The Share Extension must not initialize or link `libphonelink_engine.a`. It collects shared file URLs (copying security-scoped temp files into the shared App Group container if needed), notifies the main `PhoneLink` app over Mach XPC or distributed notification + shared queue file, and deletes staged queue copies after handoff. If `PhoneLink` is not running, the extension launches it via `NSWorkspace.shared.openApplication` with a launch argument to drain the pending share queue.
* **Inbound File Toast (`gui/mac/PhoneLink/Views/FileTransfer/InboundFileBanner.swift`):**
  * When `FileTransferModel` finishes receiving a file from Android (saved to `Downloads/Mobile Devices`), display an optional compact floating notification card near the top-right screen edge (auto-dismiss after 6 seconds, paused on hover) with image preview (if image), filename, "Copy", "Reveal in Finder", and "Open" actions.
* **Acceptance Criteria:** Right-clicking a file in Finder -> Share -> Send to Phone transfers the file to Android whether the main window is open or running in menu-bar-only mode.

---

### FR-04: Quick Controls Upgrade, Earbud Switcher, and Phone-DND Follow Mode

**Context:** `gui/mac/PhoneLinkKit/Models/DeviceStatus/PhoneControlTiles.swift` defines `PhoneControlTile.Kind` (`.doNotDisturb`, `.ringer`, `.findPhone`, `.hotspot`, `.sendFiles`, `.phoneScreen`, `.clipboard`).

* **FR-04.1: Webcam Tile**
  * Add `.camera` to `PhoneControlTile.Kind`.
  * Wire it to `ConnectedCameraModel`: shows active state when streaming, toggles stream or opens `CameraControlView`.
* **FR-04.2: Bluetooth Earbud Switcher (Pure macOS `IOBluetooth`)**
  * **New Files:**
    * `gui/mac/PhoneLinkKit/Edges/BluetoothEarbudSwitcher.swift`
    * `gui/mac/PhoneLinkKit/Models/Bluetooth/EarbudSwitcherModel.swift`
  * Enumerates paired Bluetooth audio devices via `IOBluetoothDevice.pairedDevices()` filtered by audio service class (A2DP/HandsFree).
  * User designates one primary earbud/headset device in Settings -> General (persisted by Bluetooth MAC address string in `UserDefaults` via `PreferenceKeys.swift`).
  * **Pull to Mac:** Calls `device.openConnection()`. Upon connection callback, optionally sets the device as macOS default output device via CoreAudio (`AudioObjectSetPropertyData` with `kAudioHardwarePropertyDefaultOutputDevice`).
  * **Release to Phone:** Calls `device.closeConnection()` so the headset disconnects from macOS and reconnects to Android via multipoint or Android auto-reconnect.
  * Add `.earbuds` tile to `PhoneControlTile.Kind`, `PhoneMenu.swift`, and `LinkRingView.swift`.
* **FR-04.3: Follow Phone Do Not Disturb**
  * Add boolean preference `silenceNotificationsDuringPhoneDnd` (default `false`) in Settings -> Notifications (`SettingsNotificationsPane.swift`).
  * When enabled and `DeviceStatusModel` reports Android DND is active, `NotificationsModel` still updates the in-app notification list and unread count, and skips calling `UserNotifier.swift` so no macOS system banner or sound fires.
* **Acceptance Criteria:** Toggling Earbuds connects and disconnects the chosen paired Bluetooth headset without crashing when Bluetooth is powered off; turning on Android DND suppresses Mac banners when the setting is enabled.

---

### FR-05: Messaging Workspace Layouts, OTP Copy Banner, and Optional Web Tabs

**Context:** `engine/crates/messaging` and `gui/mac/PhoneLink/Views/Messages/` already handle direct SMS/MMS/RCS and verification code extraction (`messaging/src/notify/codes`).

* **FR-05.1: Compact vs. Split Layout Toggle**
  * In `MainWindow.swift` (`.messages` section), add a toolbar toggle switching between:
    * **Wide Split View** (existing 3-column `NavigationSplitView`).
    * **Compact Mode** (hides app sidebar and uses a single-column push/pop stack between `ConversationListColumn` and `ConversationDetailColumn` for narrow side-by-side windows).
* **FR-05.2: Verification Code (OTP) Quick Copy**
  * Surface verification codes detected by `engine/crates/messaging/src/notify/codes` directly in the macOS notification action ("Copy Code 123456") and as a floating pill inside `ConversationDetailColumn.swift`.
  * Add an opt-in setting in `SettingsMessagesPane.swift` ("Automatically copy incoming verification codes to Mac clipboard").
* **FR-05.3: Optional Sandboxed Web Messaging Tabs**
  * **New Files:**
    * `gui/mac/PhoneLink/Views/Messages/WebMessagingTabView.swift`
    * `gui/mac/PhoneLinkKit/Models/Messages/WebMessagingSettings.swift`
  * Disabled by default. User enables Google Messages for Web and WhatsApp Web individually in `SettingsMessagesPane.swift`.
  * When enabled, show a segmented picker at the top of the Messages section (`SMS / RCS` | `Google Messages` | `WhatsApp`).
  * **Strict Isolation Rule:** Create a dedicated `WKWebsiteDataStore(forIdentifier:)` using deterministic fixed UUIDs per provider (one for Google Messages, one for WhatsApp). Do not use `.default()` and do not share storage with `WebSignInWebView.swift` (Microsoft MSA sign-in).
  * Set a modern Safari macOS User-Agent string so WhatsApp Web and Google Messages do not reject the embedded WebView. Support file upload dialogs (`runOpenPanelWith`) and downloading attachments (`WKDownloadDelegate`).
* **Acceptance Criteria:** Signing into WhatsApp Web persists across app restarts, does not alter Microsoft sign-in cookies, and disabling the toggle hides the tab and optionally clears that provider's `WKWebsiteDataStore`.

---

### FR-06: Connection Health Inspector and One-Click Session Repair

**Context:** `EngineController.swift` manages engine phase and `engine/crates/nano/src/metrics` tracks transport metrics. `nano/src/ice/candidate/mod.rs` classifies `100.64.0.0/10` (Tailscale IPv4 CGNAT range) as `AddressType::Unicast` and `fd7a::/48` (Tailscale IPv6 ULA range) as `AddressType::Private`.

* **Rust Exposure (`engine/src/api/engine.rs`):**
  * Export a read-only `NanoPathKind` enum: `Idle`, `DirectLan`, `DirectTailscale`, `CloudRelay`, `OtherDirect`.
  * Classify the selected remote ICE candidate IP in `nano` metrics:
    * `100.64.0.0/10` or `fd7a::/48` -> `DirectTailscale`
    * RFC 1918 (`10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`) or link-local (`169.254.0.0/16`, `fe80::/10`) -> `DirectLan`
    * Relayed candidate (`CandidateType::Relayed`) -> `CloudRelay`
    * Any other non-relayed candidate -> `OtherDirect`
  * Export a read-only `ConnectionHealthSnapshot` UniFFI record containing: DCG/SignalR state (`Connected` / `Reconnecting` / `Disconnected`), `nano_path: NanoPathKind`, `selected_peer_ip: Option<String>` (redacted in exported logs), last SignalR ping latency in ms, Bluetooth pairing/link status, and active reconnect attempt count.
  * Export `Engine::repair_session()` async method that refreshes expired tokens if possible, tears down stale SignalR/ICE sockets, and re-runs connection negotiation without deleting credentials or unpairing the phone.
* **macOS UI (`gui/mac/PhoneLink/Views/Sidebar/ConnectionHealthPopover.swift`):**
  * Clicking the phone status indicator in `PhoneArea.swift` or a new "Connection Health..." item in `PhoneMenu.swift` opens a popover showing:
    * Link to Windows Relay (Connected / Reconnecting / Latency)
    * Streaming Path (`Direct Wi-Fi` / `Tailscale` / `Cloud Relay` / `Idle`)
    * Bluetooth Link (Connected / Disconnected)
    * Finder Integration (`PhoneFilesProvider` domain registered vs. error)
    * Virtual Webcam (`PhoneCameraExtension` activated vs. approval needed)
    * Optional ADB Bridge (`USB-C` / `Wireless LAN` / `Tailscale` / `Disabled`)
  * Include two action buttons: **"Repair Connection"** (calls `repair_session()` and re-checks FileProvider) and **"Export Redacted Logs..."** (reuses `LogArchive.swift` and `engine/crates/core/src/logging/redact.rs`).
* **Acceptance Criteria:** Unit tests verify `100.64.x.x` and `fd7a::` remote candidates map to `DirectTailscale`, `192.168.x.x` maps to `DirectLan`, and relayed candidates map to `CloudRelay`. `Repair Connection` reconnects a dropped mock session without wiping credentials.

---

### FR-07: Optional Hybrid ADB Fast-Path with Tailscale Support (Phase 3 Opt-In)

**Context:** Stock LTW has two hard protocol limits: `file-transfer` does not support nested folders or files above ~512 MB smoothly over relay, and `nano` screen mirroring requires OEM support and cannot turn the physical phone screen off while mirroring. Direct LAN and phone hotspot work locally; outside the local network, direct Tailscale WireGuard peer-to-peer carries ADB and bulk file traffic with end-to-end encryption and off Microsoft servers without touching stock Link to Windows. If a carrier or firewall blocks direct UDP hole-punching, Tailscale automatically falls back to its built-in DERP relays.

* **New Crate (`engine/crates/adb-bridge/`):**
  * **Must remain completely disabled until the user enables "Advanced USB / Wireless / Tailscale ADB Bridge" in `SettingsAdvancedPane.swift`.**
  * Implement pure-Rust ADB transport supporting:
    1. USB-C (`nusb`).
    2. Android 11+ Wireless Debugging over LAN (`_adb-tls-connect._tcp` mDNS discovery + RSA/TLS pairing).
    3. Direct remote target by user-supplied **Tailscale IPv4/IPv6 (`100.64.0.0/10` or `fd7a::/48`) or MagicDNS hostname** plus Wireless Debugging port (bypassing mDNS, which does not traverse Layer-3 Tailscale tunnels).
  * Respect `engine/scripts/layers.py` and keep all ADB code strictly isolated inside `engine/crates/adb-bridge/` with an adapter exposed in `engine/src/api/`.
  * **Target Validation:** Treat any user-configured non-LAN target outside Tailscale ranges carefully (warn in UI if connecting plaintext/TLS ADB over a public routable IP rather than USB, LAN, or Tailscale).
* **Capability 1: Automatic Large-File and Folder Routing**
  * In `FileTransferModel.swift`: when ADB is enabled and connected (priority order: USB-C > LAN Wireless Debugging > Tailscale Wireless Debugging), route any folder transfer or any file larger than a user-configurable threshold (default `100 MB`) through `adb-bridge` (`adb sync` into `/sdcard/Download/PhoneLink/`). Keep small single files on stock LTW `file-transfer` so transfers still work when unplugged and offline from Tailscale.
* **Capability 2: Fallback Screen Mirroring and Screen-Off Mode**
  * Allow `ScreenMirroringModel.swift` to choose between **Native Link to Windows (`nano`)** (default) and **ADB High-Performance Mode** (launches a bundled `scrcpy`-compatible server JAR over ADB).
  * **Strict Reuse Rule:** ADB mirroring must output raw H.264/H.265 frames into the **existing** `MirrorVideoLayer.swift` (`VideoToolbox`) and accept input from the **existing** `MirrorInputView.swift`. Do not build a second mirroring window or second video decoder.
  * Support `--turn-screen-off` and `--stay-awake` options only when ADB mode is active.
* **Acceptance Criteria:** With ADB disabled, behavior matches stock LTW. With ADB enabled in mocked tests, connection priority selects USB > LAN > Tailscale, MagicDNS targets skip mDNS lookup, folders and files above threshold route to `adb sync`, and small single files remain on LTW `file-transfer`.

---

### FR-08: Duo Mode (Multi-Mac Session Coordination)

**Context:** Microsoft LTW already permits pairing one Android phone with multiple PCs/Macs, each using its own Keychain identity. Friction occurs when Mac B tries to open Screen Mirroring or Connected Camera while Mac A still holds the active `nano` stream.

* Update `ScreenMirroringModel.swift` and `ConnectedCameraModel.swift` to inspect engine session-busy errors returned from `screen-mirroring` and `connected-camera`.
* Replace generic failure alerts with a clear banner: `"Your phone screen is currently in use on another computer"` with a **"Try Taking Over"** button (which sends a clean session-start request after stopping stale local state).

### FR-09: Native Link to Windows Mirroring Smoothness

**Context:** Improve frame delivery in the built-in Link to Windows (`nano`) mirroring path without replacing it with ADB mirroring or adding a second decoder.

* In `gui/mac/PhoneLinkKit/Edges/Camera/H264Decoder.swift`, scan Annex-B NAL start codes directly from `Data.withUnsafeBytes`; do not copy each complete frame into a `[UInt8]` array. Request hardware decoding where available and enable asynchronous VideoToolbox decompression. Deliver decoded `CVPixelBuffer`s to `MirrorVideoLayer.present` without waiting synchronously for asynchronous frames or holding the per-stream decode lock while waiting.
* In `engine/crates/screen-mirroring/src/runtime/setup.rs`, request up to 60 fps for `PhoneScreenOnly` when supported by the phone. Do not impose a 30 fps cap solely because `wire::flag::MAX_FPS_60` is false; retain a 30 fps fallback when the phone cannot provide 60 fps.
* In `engine/crates/nano/src/channel/video/mod.rs`, constrain selected formats to at most 1920×1080, with 1280×720 available for slower Wi-Fi. Ensure the selected codec is H.264 for the existing macOS decoder, which parses H.264 NAL units. Log the selected `VideoFormat` in `windows.rs` so the negotiated resolution and codec can be verified.
* **Acceptance Criteria:** Decoder tests cover Annex-B scanning without a full-frame byte-array conversion and asynchronous frame delivery. Engine tests cover resolution selection and H.264 selection, including 720p fallback. After reconnecting to a phone, confirm the outgoing configuration requests the supported frame rate and logs the selected format; verify frame delivery does not synchronously wait for decode completion. Run `just check` and `just gui-build`.

---

## 5. Non-Functional Requirements and Architecture Invariants

| Requirement | Specification |
| :--- | :--- |
| **Idle Memory Footprint** | Under 80 MB combined RSS when running in menu-bar-only mode with mirroring and camera idle |
| **Idle CPU Usage** | Under 1% average CPU on Apple Silicon; zero tight polling loops |
| **Cache & Disk Hygiene** | Prune clipboard image caches whenever rows expire or are deleted; delete Share Extension staging files after handoff; cap logs via existing redaction/rotation |
| **Transport Privacy** | Core LTW control plane remains TLS over Microsoft DCG; `nano` remains AEAD-AES-128-GCM SRTP; optional remote FR-07 ADB/bulk-file traffic runs over direct Tailscale WireGuard peer-to-peer (with built-in Tailscale DERP fallback when direct UDP fails) |
| **Crate Layering (`layers.py`)** | Every new Rust module conforms to the intra-crate layer order verified by `python3 -I engine/scripts/layers.py` |
| **Structured Logging (`log_calls.py`)** | All `tracing` / log call messages in Rust are string literals (no formatted strings in the message slot), passing `python3 -I engine/scripts/log_calls.py` |
| **Localization (`check-strings.sh`)** | Every new user-facing SwiftUI string is localized for every language in `knownRegions` and verified by `just gui-strings-check` |
| **Static Library Isolation** | Do not build UniFFI staticlibs into `engine/target/debug/`; always use `engine/target/app/` and `engine/target/bindgen/` as defined in `justfile` and `gui/mac/scripts/build-engine.sh` |
| **Offline-First Testing** | All Rust tests run offline using in-process fakes on `127.0.0.1`; all Swift model tests in `PhoneLinkKitTests` run headless using protocol mocks and `ManualTimers` |
| **Privacy and Secrets** | Zero plaintext secrets on disk; all auth/device keys stay in `KeychainStore.swift`; password manager pasteboard entries drop before storage or sync |

---

## 6. Prohibited Actions (Common Agent Pitfalls)

Agents working on this repository must **not** perform any of the following:
1. **Do not rewrite or replace existing crates** in `engine/crates/`. Extend them cleanly through their existing store, wire, and API layers.
2. **Do not redirect `dcg.microsoft.com` or `relayhub/` to self-hosted servers**, and **do not inject custom `coturn` URLs into `engine/crates/nano/src/cloud_relay/mod.rs`**. Stock Link to Windows on Android rejects non-Microsoft control servers and negotiates Microsoft-issued candidates during `/nanohandshake`.
3. **Do not recommend or force Link to Windows into Android Tailscale split-tunneling defaults.** Keep FR-07 ADB traffic on Tailscale independently of stock Link to Windows connectivity.
4. **Do not add self-hosted relay servers, custom `derper` configs, or extra cloud relay infrastructure to this project.** Remote FR-07 traffic uses direct Tailscale WireGuard peer-to-peer and Tailscale's built-in DERP fallback.
5. **Do not attempt Bluetooth HFP SCO call audio routing on macOS.** macOS restricts third-party apps from opening SCO voice audio channels as a Hands-Free Unit; `README.md` documents that calls remain audio-on-phone on macOS.
6. **Do not embed `libphonelink_engine.a` into App Extensions** (`PhoneFilesProvider`, `PhoneCameraExtension`, or `PhoneShareExtension`). Extensions communicate only with the host app over XPC / IOSurface / App Group.
7. **Do not share `WKWebsiteDataStore.default()` between Microsoft MSA Sign-In (`WebSignInWebView.swift`) and optional Google Messages / WhatsApp tabs.**
8. **Do not store raw multi-megabyte clipboard images directly inside SQLite BLOB columns.** Write image payloads to the app's cache folder and store file paths plus SHA-256 hashes in SQLite.
9. **Do not add third-party SwiftPM dependencies for hotkeys or UI without explicit approval.** Use Apple frameworks (`AppKit`, `SwiftUI`, `IOBluetooth`, `CoreAudio`, `WebKit`, `Carbon.HIToolbox.RegisterEventHotKey`).

---

## 7. Phased Work Packages (Execution Order for Agents)

Execute these work packages sequentially or in parallel along non-overlapping file boundaries. Every work package ends with a passing `just check`.

* ~~**WP-1 (Rust + FFI): Clipboard History Store and UniFFI API (FR-01.1)**~~ ✅
  * *Touches:* `engine/crates/clipboard/`, `engine/src/api/clipboard.rs`, `gui/mac/PhoneLinkKit/Edges/PasteboardAdapter.swift`, `engine/tests/`.
  * *Exit Gate:* `just engine-lint`, `just engine-test`, `just engine-bindings`, and `PasteboardAdapterTests` pass.
* ~~**WP-2 (macOS UI): Clipboard Shelf Panel and Global Hotkey Manager (FR-01.2)**~~ ✅
  * *Touches:* `gui/mac/PhoneLink/App/GlobalHotKeyManager.swift`, `gui/mac/PhoneLinkKit/Models/Clipboard/`, `gui/mac/PhoneLink/Views/ClipboardShelf/`, `gui/mac/PhoneLink/App/AppDelegate.swift`.
  * *Exit Gate:* `just check` passes; Shelf unit tests pass.
* ~~**WP-3 (macOS UI): Link Ring HUD and Temporary Collection Tray (FR-02)**~~ ✅
  * *Depends on:* WP-2 (`GlobalHotKeyManager`, `ClipboardShelfModel`).
  * *Touches:* `gui/mac/PhoneLinkKit/Models/LinkRing/`, `gui/mac/PhoneLink/Views/LinkRing/`, `PhoneMenu.swift`, `AppDelegate.swift`.
  * *Exit Gate:* `just check` passes; staging tray clear-on-quit and batch-send tests pass.
* ~~**WP-4 (macOS Controls): Earbud Switcher, Webcam Tile, and Follow-Phone-DND (FR-04)**~~ ✅
  * *Touches:* `PhoneControlTiles.swift`, `BluetoothEarbudSwitcher.swift`, `EarbudSwitcherModel.swift`, `NotificationsModel.swift`, `SettingsGeneralPane.swift`, `SettingsNotificationsPane.swift`.
  * *Exit Gate:* `just check` passes; mocked `IOBluetooth` and DND suppression tests pass.
* ~~**WP-5 (macOS Extensions): Finder Share Extension and Inbound Drop Toast (FR-03)**~~ ✅
  * *Touches:* `gui/mac/PhoneShareExtension/`, `gui/mac/PhoneLink.xcodeproj`, `PhoneFilesXPC.swift` (or new `PhoneShareXPC.swift`), `InboundFileBanner.swift`, `FileTransferModel.swift`.
  * *Exit Gate:* `just check` passes; Xcode archive build succeeds with valid App Group entitlements and staging cleanup verified.
* ~~**WP-6 (macOS Messages): Compact Mode, OTP Quick Copy, and Isolated Web Tabs (FR-05)**~~ ✅
  * *Touches:* `MainWindow.swift`, `ConversationDetailColumn.swift`, `WebMessagingTabView.swift`, `SettingsMessagesPane.swift`.
  * *Exit Gate:* `just check` passes; WebView data-store isolation verified.
* ~~**WP-7 (Rust + macOS): Connection Health Inspector, Tailscale Path Labels, Repair Session, and Duo Mode Polish (FR-06, FR-08)**~~ ✅
  * *Touches:* `engine/crates/nano/src/metrics/`, `engine/src/api/engine.rs`, `EngineController.swift`, `ConnectionHealthPopover.swift`, `ScreenMirroringModel.swift`, `ConnectedCameraModel.swift`.
  * *Exit Gate:* `just check` passes; tests verify `DirectLan`, `DirectTailscale` (`100.64.0.0/10`, `fd7a::/48`), and `CloudRelay` classification plus simulated disconnect/repair.
* ~~**WP-8 (Optional Phase 3): Hybrid `adb-bridge` Crate with Tailscale/MagicDNS Support (FR-07)**~~ ✅ *(Wireless-only foundation implemented — no USB/`nusb`, zero new external crates; live SPAKE2+ pairing/TLS `STLS` handshake and live `scrcpy` stream runner remain follow-up once pairing crates are approved)*
  * *Touches:* `engine/crates/adb-bridge/`, `engine/Cargo.toml`, `engine/src/api/`, `FileTransferModel.swift`, `ScreenMirroringModel.swift`, `SettingsAdvancedPane.swift`.
  * *Exit Gate:* `just check` passes with ADB disabled by default, mocked USB > LAN > Tailscale routing priority tests passing, MagicDNS bypassing mDNS, and non-Tailscale public IP warning verified.
* ~~**WP-9 (macOS + Rust): Native Link to Windows Mirroring Smoothness (FR-09)**~~ ✅
  * *Touches:* `gui/mac/PhoneLinkKit/Edges/Camera/H264Decoder.swift`, `engine/crates/screen-mirroring/src/runtime/setup.rs`, `engine/crates/nano/src/channel/video/mod.rs`, and the relevant `windows.rs` format logging site.
  * *Exit Gate:* `just check` and `just gui-build` pass; tests cover Annex-B scanning, asynchronous decode delivery, H.264 format selection, and the 1080p/720p resolution bounds. On a supported phone, verify the negotiated config requests up to 60 fps and logs the chosen format; verify decode delivery does not wait synchronously per frame.
