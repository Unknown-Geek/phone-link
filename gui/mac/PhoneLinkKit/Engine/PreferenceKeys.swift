/// `UserDefaults` keys of the app's own preferences (the engine keeps the features' settings).
public enum PreferenceKeys {
    /// Whether the menu bar extra is shown (HIG: the user decides; default on).
    public static let showMenuBarExtra = "showMenuBarExtra"
    /// Whether the main window opens when the app launches (default on).
    public static let showWindowAtLaunch = "showWindowAtLaunch"
    /// The Settings window's selected pane.
    public static let settingsPane = "settingsPane"
    /// Every app seen in the phone's notifications, package name → display name, so an app turned
    /// off (whose notifications the list no longer shows) keeps its row in Settings.
    public static let notificationSettingsApps = "notificationSettingsApps"
    /// Whether the phone's wallpaper is the sidebar's background (default on).
    public static let useWallpaperAsBackground = "useWallpaperAsBackground"
    /// Whether the phone's media shows in macOS's Now Playing and answers the media keys (default off).
    public static let useNowPlaying = "useNowPlaying"
    /// Whether the app checks for updates once a day (default on).
    public static let updatesCheckAutomatically = "updatesCheckAutomatically"
    /// The update channel, `stable` or `beta` (default `stable`).
    public static let updatesChannel = "updatesChannel"
    /// When the app last read its releases.
    public static let updatesLastChecked = "updatesLastChecked"
    /// The release version the user skipped.
    public static let updatesSkippedVersion = "updatesSkippedVersion"
    /// The user read, on this Mac, that calls placed and answered here stay on the phone (shown the
    /// first time call control is switched on).
    public static let callControlIntroShown = "callControlIntroShown"
    /// The global shortcut that opens the Clipboard Shelf (`GlobalShortcut` raw value, or `none`).
    public static let clipboardShelfShortcut = "clipboardShelfShortcut"
    /// The global shortcut that opens the Link Ring (`GlobalShortcut` raw value, or `none`).
    public static let linkRingShortcut = "linkRingShortcut"
    /// The Bluetooth MAC address of the earbuds or headset the Earbuds tile pulls to this Mac and
    /// releases back to the phone.
    public static let primaryEarbudAddress = "primaryEarbudAddress"
    /// Whether system banners and sounds are skipped while the phone's Do Not Disturb is on (default
    /// off). The in-app list and badge always update.
    public static let silenceNotificationsDuringPhoneDnd = "silenceNotificationsDuringPhoneDnd"
    /// Whether Messages hides the app sidebar and uses a single-column push/pop stack (default off).
    public static let messagesCompactLayout = "messagesCompactLayout"
    /// Whether incoming verification codes offered by notifications are copied transiently to the
    /// Mac clipboard automatically (default off).
    public static let autoCopyVerificationCodes = "autoCopyVerificationCodes"
    /// Whether the optional Google Messages for Web tab is enabled in Messages (default off).
    public static let webGoogleMessagesEnabled = "webGoogleMessagesEnabled"
    /// Whether the optional WhatsApp Web tab is enabled in Messages (default off).
    public static let webWhatsAppEnabled = "webWhatsAppEnabled"
    /// The active tab in Messages (`WebMessagingTab` raw value, default `sms`).
    public static let messagesActiveWebTab = "messagesActiveWebTab"
    /// Enables the optional wireless-only ADB bridge (default off).
    public static let adbBridgeEnabled = "adbBridgeEnabled"
    /// Skips Microsoft STUN/TURN servers so Nano uses direct LAN and Tailscale paths only (default off).
    public static let nanoDirectOnly = "nanoDirectOnly"
    /// Optional user-supplied remote wireless ADB target (`100.64.x.x:port`, `[fd7a::1]:port`, or MagicDNS).
    public static let adbRemoteTarget = "adbRemoteTarget"
    /// File size threshold (MB) above which transfers route over wireless ADB when connected (default 100).
    public static let adbLargeFileThresholdMB = "adbLargeFileThresholdMB"
    /// Mirroring mode: `native` (Link to Windows nano, default) or `adb` (wireless scrcpy H.264).
    public static let adbMirrorMode = "adbMirrorMode"
    /// User-supplied path to a `scrcpy`-compatible server JAR (no binary is bundled).
    public static let adbScrcpyJarPath = "adbScrcpyJarPath"
    /// Resolution cap in ADB mode: `1080p` (default) or `720p`.
    public static let adbMirrorResolution = "adbMirrorResolution"
    /// Target video bitrate in Mbps for ADB wireless mirroring (default 12).
    public static let adbMirrorBitrateMbps = "adbMirrorBitrateMbps"
    /// Whether ADB mirroring asks the phone to turn its physical screen off.
    public static let adbMirrorTurnScreenOff = "adbMirrorTurnScreenOff"
    /// Whether ADB mirroring asks the phone to stay awake.
    public static let adbMirrorStayAwake = "adbMirrorStayAwake"
}
