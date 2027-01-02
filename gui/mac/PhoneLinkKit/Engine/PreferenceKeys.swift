/// `UserDefaults` keys of the app's own preferences (the engine keeps the features' settings).
public enum PreferenceKeys {
    /// Whether the menu bar extra is shown (HIG: the user decides; default on).
    public static let showMenuBarExtra = "showMenuBarExtra"
    /// Whether the Dock icon shows the combined unread count badge (default on).
    public static let showDockBadge = "showDockBadge"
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
    /// Skips Microsoft STUN/TURN servers so Nano uses direct LAN and Tailscale paths only (default off).
    public static let nanoDirectOnly = "nanoDirectOnly"
    /// Whether Phone Link turns on the phone's Bluetooth once per connection when it is off (default off).
    public static let autoEnablePhoneBluetooth = "autoEnablePhoneBluetooth"
}
