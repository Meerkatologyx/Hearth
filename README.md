# Hearth

One Liquid Glass home app (iOS 26, SwiftUI) for:

- **Kasa & Tapo** plugs, switches, dimmers, bulbs and power strips. Controlled directly over Wi-Fi: legacy Kasa on TCP 9999, Tapo and newer Kasa over KLAP.
- **SwitchBot** Bots, plugs, curtains, locks, meters, bulbs, IR remotes and scenes, through the SwitchBot Open API v1.1.
- **Fire TV**: a full remote over ADB on Wi-Fi with a D-pad or swipe pad, media and volume buttons, app launcher, live keyboard, screenshots, device info, restart and an ADB shell.

## Build

GitHub Actions builds an ad-hoc-signed `Hearth-unsigned.ipa` on every push to `main`. Download it from the run's artifacts and sign it with your sideloading tool.

The Xcode project is generated with XcodeGen from `project.yml`. The app icon comes from `tools/generate-icon.ps1`.

## First run

1. **Settings → TP-Link:** enter your Kasa/Tapo app login. Tapo and newer Kasa devices need it; older Kasa devices don't.
2. **Settings → SwitchBot:** enter your token and secret. Get them in the SwitchBot app under Profile → Preferences → About: tap App Version 10 times, then open Developer Options.
3. **Fire TV:** go to Settings → My Fire TV → About, click the device name 7 times, then turn on Developer Options → ADB Debugging.
4. **Home → + → Add Accessories:** scans your Wi-Fi and lists your SwitchBot devices. When iOS asks for Local Network access, allow it.
