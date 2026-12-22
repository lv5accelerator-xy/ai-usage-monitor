# Codex Quota: Floating Codex + Claude Usage Monitor (Codex 额度：Codex + Claude 用量悬浮监控)

[简体中文](README.md) | **English**

[![Validate](https://github.com/lv5accelerator-xy/ai-usage-monitor/actions/workflows/validate.yml/badge.svg?branch=main)](https://github.com/lv5accelerator-xy/ai-usage-monitor/actions/workflows/validate.yml)

A floating desktop window for Windows, plus a menu bar app for macOS. The Windows version shows, side by side, the 5-hour / weekly remaining quota, estimated run-out time and local usage stats for two ChatGPT/Codex accounts (personal + work) and one Claude account, with optional synced viewing on an iPhone web page. A native .NET Framework 4.8 client that needs no administrator rights.

**[▶ Download the latest CodexUsage.exe](https://github.com/lv5accelerator-xy/ai-usage-monitor/releases/latest/download/CodexUsage.exe)** · [iPhone quota page](https://lv5accelerator-xy.github.io/ai-usage-monitor/) · [Install and sharing guide](docs/FRIENDS.md)

## Features

- **Quota overlay**: the 5-hour and long-period remaining percentage for each account, in three forms (compact bar / expanded panel / edge ring), with snapping to screen edges and adjustable transparency.
- **Estimated run-out time**: estimates "runs out at 15:40" from the current rate of use, and can notify you before the quota runs out.
- **Local usage**: today's and seven-day tokens, request counts, main models and estimated cost at public prices for Codex and Claude Code, with a seven-day trend.
- **Alerts**: Windows notifications for low quota, quota recovery, read errors and reconnection, each of which can be turned off separately.
- **Cross-device**: two computers push Codex task-completion notifications to each other; quota snapshots are synced, encrypted, to the iPhone web page.
- **Auto-update**: checks Releases at startup and every 6 hours, and verifies size, SHA-256 and version before installing, rolling back automatically on failure; optional beta channel.

For a detailed description of each screen and setting, see the [user guide](docs/USER_GUIDE.md).

## Current version

**v2.7.1**
The macOS version fixes "Claude Code login not detected": it can now read the keychain login record of newer Claude Code versions. The Windows client is unchanged in this release.

Stable download links point to the [latest stable GitHub release](https://github.com/lv5accelerator-xy/ai-usage-monitor/releases/latest). For the macOS fix above, use the Mac package from the [v2.7.1 pre-release](https://github.com/lv5accelerator-xy/ai-usage-monitor/releases/tag/v2.7.1).

For the full change history see the [CHANGELOG](CHANGELOG.md); for each version's highlights see [Release highlights](docs/RELEASE_HIGHLIGHTS.md).

## Installation

1. Download [CodexUsage.exe](https://github.com/lv5accelerator-xy/ai-usage-monitor/releases/latest/download/CodexUsage.exe), double-click it and choose **Install and launch** (安装并启动). The program installs to `%LOCALAPPDATA%\CodexUsage` and creates desktop and Start menu shortcuts.
2. The first launch opens **Accounts and first use** (账号与首次使用): enable the Codex account slots you need and Claude, then follow the prompts to install Codex CLI / Claude Code and sign in.
3. To uninstall, go to Windows Settings → Apps → **Codex 额度**; settings and account folders are kept, to make reinstalling easy.

### macOS

1. Download [CodexUsage-mac.zip](https://github.com/lv5accelerator-xy/ai-usage-monitor/releases/latest/download/CodexUsage-mac.zip), unzip it and drag **AI 用量.app** into Applications.
2. The app is not notarized by Apple: the first time, right-click it in Finder → **Open**; if it is blocked, go to System Settings → Privacy & Security and click **Open Anyway**.
3. Codex quota needs a signed-in ChatGPT desktop app (which includes Codex) or Codex CLI; Claude quota needs a signed-in Claude Code. On the first read, macOS asks whether to allow keychain access; choose **Always Allow**.

Requires macOS 13 or later. To build from source: `zsh macos/build-app.sh` (needs Xcode or the Command Line Tools).

System requirements: Windows 10/11 (with its built-in .NET Framework 4.8); Codex accounts need Codex CLI and the Claude account needs Claude Code; Windows PowerShell 5.1 is used only for the optional sign-in helpers. The EXE is unsigned, so a SmartScreen prompt may appear on first run.

Running from source: run `first-run-setup.bat` to set up and sign in to two separate Codex folders (`%USERPROFILE%\.codex-personal`, `%USERPROFILE%\.codex-work`), then run `start.bat` to compile and launch `dist\CodexUsage.exe`.

## Privacy and security

- Sign-in credentials stay only in the local Codex / Claude folders; they are not packaged, uploaded or written to logs. The Claude token is used only to send one request to Anthropic's usage endpoint, and is neither cached nor refreshed.
- The phone receives only allowlisted quota snapshots, encrypted on this computer with AES-256-CBC + HMAC-SHA256 before being relayed; the pairing key never goes into a URL. See the [mobile security review](docs/MOBILE-SECURITY.md).
- The Claude usage endpoint is the one Claude Code itself uses, not a publicly documented API, and it may change; if it does, only the Claude card shows an error, and Codex keeps working as usual.

## Repository layout

| Path | Contents |
| --- | --- |
| `desktop/` | C# client: install and update (`Client.cs`), overlay and panels (`TrayApp*.cs`), quota rules (`AppModel.cs`), cross-device notifications (`RemoteWorker.cs`), Codex reading (`UsageReader.cs`), build scripts |
| `claude-reader.cs`, `ui-controls.cs` | Claude quota and local usage stats; native controls such as rings, segmented bars and trend charts |
| `macos/` | macOS menu bar app (Swift) and packaging scripts, [developer notes](macos/README.md) |
| `mobile/` | iPhone quota PWA, a zero-dependency static page, [developer notes](mobile/README.md) |
| `setup-*.ps1`, `login-*.bat`, `install-codex-cli.*`, `codex-tools.ps1` | Optional install and sign-in helpers |
| `profiles.json` | Account display names and local folders |
| `tests/` | Offline model, reader, helper and PWA tests |
| `docs/` | [User guide](docs/USER_GUIDE.md), [Release highlights](docs/RELEASE_HIGHLIGHTS.md), [Install and sharing](docs/FRIENDS.md), [Using on iPhone](docs/IPHONE.md), [Mobile security](docs/MOBILE-SECURITY.md) |
| `assets/` | Icon design and source files, [notes](assets/README.md) |
| `.github/` | Validation build, Pages deployment and beta-to-stable promotion workflows |

## Development and testing

Offline tests do not touch any account or go online, and run on Windows PowerShell 5.1 or PowerShell 7:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/model.tests.ps1          # quota rules, alerts, prediction, snapping, phone snapshots, encryption vectors, background threads
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/claude-reader.tests.ps1  # Claude quota and local usage logs
node tests/mobile.tests.js                                                              # iPhone PWA
```

Build the EXE and run a UI smoke test with test data:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File desktop/build.ps1
dist\CodexUsage.exe --ui-smoke artifacts\ui-smoke-data
dist\CodexUsage.exe --self-test artifacts\client-self-test
```

GitHub Actions runs all of the tests above on Windows; screenshots and logs are in the `windows-ui-preview` artifact.

## Releases

`VERSION` is the release number. When a push to `main` carries a new version in `VERSION`, Actions builds the EXE and first publishes it as a **beta** (prerelease), which only clients with "Receive beta versions" (接收测试版) turned on receive; after testing, run the **Promote release to stable** workflow to turn it into a stable release, and all clients then update. Published release assets cannot be changed, so every release must increment `VERSION`.

## License

The repository currently includes no open-source license. Being publicly visible does not mean the code may be freely copied, modified or republished; to use it, please first contact the repository owner for permission.
