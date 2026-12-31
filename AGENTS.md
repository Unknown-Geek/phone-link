# AGENTS.md — Phone Link macOS (LinkMyMac Feature Parity)

This file defines mandatory rules, build commands, architecture invariants, and boundaries for all coding agents working in `unknown-geek/phone-link`. Read this before modifying any file.

> **Small-context implementers (e.g. DeepSeek, 200k tokens): read `IMPLEMENTATION-BRIEF.md` first and follow its §0 Reading Protocol instead of touring the codebase.** It distils this file + `FRD.md` + a verified map of the tree (architecture, exact signatures, per-WP checklists). Work from the brief + the single FR section + the files named for your Work Package only. Do not scan/list/grep the whole repo to learn the project; one targeted grep per missing fact, then ask. This brief is the context-saving mechanism — using it is mandatory, not optional.

## 1. Core Operating Rules (Non-Negotiable)

* **FRD is Ground Truth:** Treat the Functional Requirements Document (FRD) as the single source of truth. Implement only what is specified in the FRD. Do not invent features, skip requirements, or silently change behavior. If something is ambiguous or missing, stop and ask instead of guessing.

* **Project Folder Boundary:** Only read, write, or execute commands on files inside this repository folder. Do not access, modify, or scan anything outside the project root (other than standard system compilers/SDKs invoked by the build tools).

* **No Pushing Without Explicit Approval:** You may inspect git status/diff and create local commits if asked, but **never** run `git push`, force-push, open PRs, or alter remote branches unless the user explicitly instructs you to do so.

* **Keep Git Clean & Atomic:** Do not revert, overwrite, or stash unrelated local changes. Keep edits minimal and strictly scoped to the assigned Work Package.

* **Modular Structure & Simple Code:** Prefer small, focused, single-responsibility modules and functions that follow the repository's existing patterns. Avoid over-engineering, premature abstractions, unnecessary wrappers, or speculative flexibility.

* **Avoid Unnecessary Comments:** Write self-documenting code with clear naming. Do not add comments that merely restate what the code does. Only add brief comments when explaining a non-obvious *why* (e.g., a protocol quirk, macOS API workaround, or safety invariant).

* **No Unapproved Dependencies:** Do not add new Rust crates or SwiftPM packages without explicit approval. Reuse existing workspace crates and native Apple frameworks.

* **Prevent Cache & Disk Bloat:** Never leave unbounded caches or orphaned temporary files behind. Any runtime cache (clipboard images, photo/file thumbnails, Share Extension staging queues, logs) must have size/count caps and automatic cleanup of orphaned or expired files. During development, clean up stray build artifacts or temp files you generate when they are no longer needed, and never commit caches or build outputs.

* **Verify Before Claiming Done:** Run the relevant checks and report exact results. Never claim a build or test passed unless you actually ran it.

## 2. Architecture Overview

This repository is a native macOS application backed by a reverse-engineered Microsoft Link to Windows (LTW) Rust protocol engine:

* **Rust Protocol Engine (`engine/`):** 24 workspace crates (`app`, `audio`, `bluetooth`, `calling`, `clipboard`, `connected-camera`, `contacts`, `core`, `device-status`, `features`, `file-transfer`, `hotspot`, `messaging`, `nano`, `notifications`, `phone-apps`, `phone-files`, `photos`, `proto`, `remote-control`, `remote-snipping`, `screen-mirroring`, `transport`, `wallpaper`) plus the UniFFI API surface in `engine/src/api/`.

* **Native macOS App (`gui/mac/`):**

  * `PhoneLink/`: SwiftUI/AppKit macOS host app (macOS 14+, Apple Silicon & Intel).

  * `PhoneLinkKit/`: Models, state, and OS edge adapters (`gui/mac/PhoneLinkKit/Edges/`).

  * `PhoneLinkKitTests/`: Headless offline Swift unit tests using protocol mocks and `ManualTimers`.

  * `PhoneCameraExtension/`: CoreMediaIO virtual webcam system extension (`CMIOExtension`).

  * `PhoneFilesProvider/`: Sandboxed `NSFileProviderReplicatedExtension` for wireless Finder integration via App Group XPC.

  * `PhoneShareExtension/` *(WP-5)*: Sandboxed Finder Share Extension.

## 3. Mandatory Commands & Verification Gates

Never consider a task complete until all relevant checks pass.

```
# Full verification suite (must pass before finishing any Work Package)
just check

# Individual checks
just engine-lint          # Rust clippy, layers.py, log_calls.py
just engine-test          # Offline Rust unit & integration tests
just engine-bindings      # Regenerate UniFFI Swift bindings
just gui-test             # Headless Swift tests (PhoneLinkKitTests)
just gui-strings-check    # Verify all user-facing SwiftUI strings are localized

```

### Build Target Isolation (Critical)

* `libphonelink_engine.a` is built in `engine/target/app/`.

* `uniffi-bindgen` runs in `engine/target/bindgen/`.

* **Never** build UniFFI staticlibs into `engine/target/debug/` (this causes staticlib feature collisions). Always use the `justfile` recipes or `gui/mac/scripts/build-engine.sh`.

## 4. Hard Rules & Prohibited Actions

1. **Do NOT rewrite existing Rust protocol crates.** Extend `engine/crates/` cleanly through their existing `store`, `wire`, `edge`, and `engine/src/api/` layers.

2. **Do NOT introduce Electron, Tauri, or a custom Android companion app.** All features must use native Swift 6 (`SwiftUI`/`AppKit`) and Rust (`engine/`), talking to stock **Link to Windows** on Android (plus optional opt-in ADB in WP-8).

3. **Do NOT attempt Bluetooth HFP SCO call audio routing on macOS.** macOS restricts third-party apps from opening SCO voice links as a Hands-Free Unit. Keep call controls as audio-on-phone on macOS.

4. **Do NOT link or initialize `libphonelink_engine.a` inside App Extensions** (`PhoneFilesProvider`, `PhoneCameraExtension`, or `PhoneShareExtension`). Extensions must communicate exclusively with the host app over XPC, IOSurface, or App Group containers.

5. **Do NOT share `WKWebsiteDataStore.default()` between Microsoft MSA Sign-In (`WebSignInWebView.swift`) and optional web messaging tabs** (Google Messages / WhatsApp). Use dedicated `WKWebsiteDataStore(forIdentifier:)` instances with fixed deterministic UUIDs per provider.

6. **Do NOT store raw multi-MB clipboard images as SQLite BLOBs.** Write image payloads to the app's clipboard cache directory and store relative paths + SHA-256 hashes in SQLite.

7. **Do NOT add third-party SwiftPM dependencies** (e.g., for global hotkeys or UI) without explicit approval. Use Apple frameworks (`AppKit`, `SwiftUI`, `IOBluetooth`, `CoreAudio`, `WebKit`, `Carbon.HIToolbox.RegisterEventHotKey`).

8. **Do NOT implement Photo Edge** (Android Gallery edge-glow overlay) or **LinkMyDrop** (nearby non-linked P2P drop). Both are out of scope for Phases 1–3.

## 5. Code & Testing Invariants

* **Intra-Crate Layering:** All new Rust modules must obey the crate layer order enforced by `python3 -I engine/scripts/layers.py`.

* **Structured Logging:** Every `tracing` / log call in Rust must use a string literal for its message slot (no formatted strings in the message argument), verified by `python3 -I engine/scripts/log_calls.py`.

* **Localization:** Every new user-facing SwiftUI string must be localized and pass `just gui-strings-check`.

* **Privacy & Secrets:**

  * Never write auth tokens or device keys to plaintext files; use `KeychainStore.swift`.

  * Drop pasteboard entries carrying `org.nspasteboard.ConcealedType`, `org.nspasteboard.TransientType`, or `org.nspasteboard.AutoGeneratedType` before persistence or sync.

* **Cache & Temp File Hygiene:**

  * Delete orphaned clipboard image files immediately on row prune or delete.

  * Remove staged temp copies in the `PhoneShareExtension` App Group queue once transferred or failed.

  * Keep logs rotated and bounded; clear `LinkRingModel.stagedFiles` on quit.

* **Offline-First Testing:**

  * Rust tests must run 100% offline using in-process fakes on `127.0.0.1`.

  * Swift tests in `PhoneLinkKitTests` must run headless with protocol mocks and `ManualTimers` (no live network, Bluetooth, or real `NSPasteboard` dependencies).

* **Error Handling:** Handle errors explicitly and gracefully (no silent swallowing or force-unwraps on external/IO data).

## 6. Work Package Boundaries

Stick strictly to the file scope of your assigned Work Package:

| WP | Feature | Primary Files / Directories | 
| ----- | ----- | ----- | 
| **WP-1** | Clipboard History Store & UniFFI API | `engine/crates/clipboard/`, `engine/src/api/clipboard.rs`, `gui/mac/PhoneLinkKit/Edges/PasteboardAdapter.swift`, `engine/tests/` | 
| **WP-2** | Clipboard Shelf Panel & Global Hotkeys | `gui/mac/PhoneLink/App/GlobalHotKeyManager.swift`, `gui/mac/PhoneLinkKit/Models/Clipboard/`, `gui/mac/PhoneLink/Views/ClipboardShelf/`, `AppDelegate.swift` | 
| **WP-3** | Link Ring HUD & Temp Collection Tray | `gui/mac/PhoneLinkKit/Models/LinkRing/`, `gui/mac/PhoneLink/Views/LinkRing/`, `PhoneMenu.swift`, `AppDelegate.swift` *(depends on WP-2)* | 
| **WP-4** | Earbud Switcher, Webcam Tile, Phone-DND | `PhoneControlTiles.swift`, `BluetoothEarbudSwitcher.swift`, `EarbudSwitcherModel.swift`, `NotificationsModel.swift`, `SettingsGeneralPane.swift`, `SettingsNotificationsPane.swift` | 
| **WP-5** | Finder Share Extension & Drop Toast | `gui/mac/PhoneShareExtension/`, `gui/mac/PhoneLink.xcodeproj`, `PhoneShareXPC.swift`, `InboundFileBanner.swift`, `FileTransferModel.swift` | 
| **WP-6** | Compact Messages, OTP Copy, Web Tabs | `MainWindow.swift`, `ConversationDetailColumn.swift`, `WebMessagingTabView.swift`, `SettingsMessagesPane.swift` | 
| **WP-7** | Connection Health, Repair, Duo Mode | `engine/src/api/engine.rs`, `EngineController.swift`, `ConnectionHealthPopover.swift`, `ScreenMirroringModel.swift`, `ConnectedCameraModel.swift` | 
| **WP-8** | Optional Hybrid `adb-bridge` (Phase 3) | `engine/crates/adb-bridge/`, `engine/Cargo.toml`, `engine/src/api/`, `FileTransferModel.swift`, `ScreenMirroringModel.swift`, `SettingsAdvancedPane.swift` | 

### Key Implementation Details by WP

* **WP-1:** Store clipboard history in `clip_history` SQLite table with SHA-256 deduplication, configurable unpinned limit (default 100), `exclude_otp_codes` toggle, and `history_enabled` toggle. Never prune `is_pinned = 1` rows; delete orphaned image files on prune/delete.

* **WP-2 & WP-3:** Use non-activating floating `NSPanel` (`level: .floating`, `collectionBehavior: [.canJoinAllSpaces, .fullScreenAuxiliary]`). `LinkRingModel.stagedFiles` must clear in `AppDelegate.applicationWillTerminate`.

* **WP-4:** `BluetoothEarbudSwitcher` uses `IOBluetoothDevice.openConnection()` / `closeConnection()` and CoreAudio default output switching. Guard gracefully when Bluetooth is powered off.

* **WP-5:** Delete temporary files copied into the shared App Group queue immediately after transfer completion or cancellation.

* **WP-8:** Must be disabled by default behind a toggle in `SettingsAdvancedPane.swift`. ADB mirroring must feed raw H.264/H.265 frames into the existing `MirrorVideoLayer.swift` and accept input from `MirrorInputView.swift`.

## 7. Definition of Done

Before reporting a Work Package as complete:

1. All new Rust and Swift logic has offline unit tests.

2. `just check` passes with zero warnings or skipped checks.

3. No prohibited actions from Section 4 were introduced.

4. Any UniFFI API changes have regenerated Swift bindings via `just engine-bindings`.

5. No unnecessary caches, orphaned temp files, or stray build artifacts were left behind.

6. No commits were pushed to any remote unless explicitly requested.