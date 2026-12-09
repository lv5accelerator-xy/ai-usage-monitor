# AI 用量 · macOS

Native macOS menu bar app (Swift, AppKit + SwiftUI) showing remaining Codex and Claude quota, with a floating panel on the system frosted-glass material.

- `Sources/CodexUsageMac/Readers.swift`: Codex via the local `codex app-server` JSON-RPC (`account/rateLimits/read`), the same path as the Windows client. Claude via the subscription usage API, using Claude Code's OAuth login from the Keychain (`Claude Code-credentials`) or `~/.claude/.credentials.json`. The token is read-only: it is never stored, logged or refreshed.
- `Sources/CodexUsageMac/Views.swift`: the SwiftUI panel (rings, labels, reset times).
- `Sources/CodexUsageMac/main.swift`: status item, floating `NSPanel` with `NSVisualEffectView`, menu, login item (`SMAppService`). "钉在桌面" puts the panel one level above the desktop icons (below every app window) so it behaves like a desktop widget.

Build: `zsh macos/build-app.sh` produces `macos/build/AI 用量.app` (universal, ad-hoc signed) and `macos/build/CodexUsage-mac.zip`. Set `ARCHS=arm64` for a faster local build. Self-check without UI: `"macos/build/AI 用量.app/Contents/MacOS/CodexUsage" --dump`.

CI (`.github/workflows/validate.yml`, job `macos`) builds on every push and PR; releases attach the zip.
