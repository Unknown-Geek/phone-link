<p align="center">
  <img src="gui/mac/Design/AppIcon.png" width="128" height="128" alt="Phone Link app icon">
</p>

<h1 align="center">Phone Link for macOS</h1>

<p align="center">Your Android phone, on your Mac.</p>

<p align="center"><img src="docs/images/hero.png" alt="The Phone Link window with the notification list, and its Settings window"></p>

Connects through Microsoft's Link to Windows app on your phone. Runs natively on macOS 14+ (Apple silicon and Intel).

This is a macOS-focused fork of the original [**nnnlog/phone-link**](https://github.com/nnnlog/phone-link) project by Chansol Park (`nlog`). If you are looking for upstream development or Linux support, see the original repository at [https://github.com/nnnlog/phone-link](https://github.com/nnnlog/phone-link).

Phone Link for macOS is an independent project and is neither affiliated with, nor
authorized, sponsored, or approved by, Microsoft Corporation.

## Features

- See your phone's notifications on macOS and reply to them. You choose which apps can send them.
- Read and send SMS, MMS and RCS messages, with a toggle between Wide Split View and Compact Mode.
- See your phone's recent calls, and place, answer, decline and end calls from macOS over
  Bluetooth. The call itself stays on your phone: you talk on the phone or a headset connected to it.
  Turn it on in Settings › Calls.
- Browse your phone's contacts and write to them.
- Browse recent photos.
- Mirror your phone's screen, or one app, in a window (opens right-aligned at full height on your Desktop Space).
- Open your phone's storage in Finder.
- Send files both ways, including a Finder Share Extension and an inbound file banner. Files from your phone go to Downloads › Mobile Devices.
- Copy text or an image on one device and paste it on the other (live clipboard sync).
- Pause or skip what your phone is playing.
- See battery and signal, set Do Not Disturb or the ringer, ring your phone, switch Bluetooth earbuds between your Mac and phone, or join your phone's hotspot from the compact menu bar dropdown.
- Check live connection status and phone radio states from the Connection Health popover.
- Support for Tailscale ICE connections and an optional **Direct LAN / Tailscale Only (Disable Microsoft STUN/TURN)** toggle in Settings › Advanced.
- Let your phone lock, sleep, restart or shut down your Mac. To stop this, turn it off in Settings ›
  General.

<table>
  <tr>
    <td><img src="docs/images/notifications.png" alt="Notifications"></td>
    <td><img src="docs/images/messages.png" alt="Messages"></td>
  </tr>
  <tr>
    <td><img src="docs/images/calls.png" alt="Calls"></td>
    <td><img src="docs/images/contacts.png" alt="Contacts"></td>
  </tr>
  <tr>
    <td><img src="docs/images/incoming-call.png" alt="The incoming-call popup"></td>
    <td><img src="docs/images/call-window.png" alt="The call window"></td>
  </tr>
  <tr>
    <td><img src="docs/images/photos.png" alt="Photos"></td>
    <td><img src="docs/images/apps.png" alt="Apps"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><img src="docs/images/mirroring.png" alt="Phone screen and apps"></td>
  </tr>
</table>

The screenshots show the macOS app from upstream. More screenshots, including
Settings, are in [docs/screenshots.md](docs/screenshots.md).

## Differences from Windows

- You sign in to your Microsoft account in the app's own window.
- Your phone can't wake your Mac or start a connection to it.
- Calls you place or answer stay on your phone. You talk and listen on the phone, not
  through the Mac's microphone and speakers, because macOS gives the app no voice link to the phone
  over Bluetooth. So there is no mute, hold, keypad or moving a call to the Mac.
- Calls reach your Mac only while Phone Link is open.
- In a phone screen window your Mac's keys work as on the Mac: Command-C, -V, -X, -A and -Z, Command
  and Option with the arrow keys and Delete, and Tab. Switching your Mac's input source (Caps Lock,
  Control-Space or the Globe key) switches the phone's input language too.
- A link in a message or a notification opens only when it is a web or an e-mail address.

## Install

You need an Android phone with Link to Windows and macOS 14 or later, on a Mac with Apple silicon or an Intel processor.

Get a release from [Releases](https://github.com/Unknown-Geek/phone-link/releases/latest) (or build from source below), open `PhoneLink-<version>.dmg` if attached, and drag Phone Link into Applications.

For upstream releases and Linux packages, visit the original repository: [nnnlog/phone-link](https://github.com/nnnlog/phone-link/releases/latest).

### First start

Open the app, sign in with your Microsoft account and pick your phone, or scan the QR code to pair a new
one.

Signing out deletes the messages, photos, contacts and notifications kept on your Mac. For a bug
report, save the log from Settings › Advanced › Log. Personal details in the log are redacted.

## Build from source

You need Xcode 26 or later, Rust with its two macOS targets, [`just`](https://github.com/casey/just) and
`python3`.

```bash
rustup target add aarch64-apple-darwin x86_64-apple-darwin
git clone https://github.com/Unknown-Geek/phone-link.git
cd phone-link
just dmg
```

This builds `gui/mac/build/PhoneLink-<version>.dmg`, one app for Apple silicon and Intel Macs. Run `just`
to list the other recipes.

To sign with your own team, set it in `gui/mac/Signing.local.xcconfig` as
[`gui/mac/Signing.xcconfig`](gui/mac/Signing.xcconfig) describes. Without a team the app is signed ad-hoc, and
macOS asks for keychain access again after every build.

Builds for other Macs need a team with Developer ID certificates: `just distribute` signs one, and
`just distribute-notarized` also notarizes it.

## Development

`just check` runs the engine's lints and tests and the macOS app's tests and translation check, all of
which run offline.

| Directory | Contents |
|---|---|
| [`engine/`](engine/README.md) | The Rust core and the `phonelink` command-line tool |
| [`gui/mac/`](gui/mac/README.md) | The macOS app (SwiftUI) |

## Support

If you find this fork useful, you can support its development. Sponsorships are optional: the app
stays free and open source under the MIT License, and no features are gated behind payment.

<p>
  <a href="https://github.com/sponsors/Unknown-Geek"><img src="https://img.shields.io/badge/GitHub%20Sponsors-Sponsor-EA4AAA?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="GitHub Sponsors" height="41"></a>
  <a href="https://buymeacoffee.com/shravanpandala"><img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="41"></a>
</p>

## Credits

Based on the original [**phone-link**](https://github.com/nnnlog/phone-link) repository by Chansol Park (`nlog`).

## Disclaimer

This software is provided "as is", without warranty of any kind, and you use it at your own risk. The
authors are not liable for any damages arising from its use, including any action Microsoft takes on
your account or devices. See [LICENSE](LICENSE) for the full terms.

## License

Distributed under the MIT License. Copyright (c) 2026 Chansol Park (nlog). See [LICENSE](LICENSE) for more information.

Microsoft, Link to Windows and Windows are trademarks of the Microsoft group of companies.
All other trademarks are the property of their respective owners.
