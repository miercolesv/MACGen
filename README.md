# MACGen 1.0

![MACGen app](Screenshots/app2.png)

Fast MAC address generator and vendor lookup for macOS 14+ (Apple Silicon and Intel),
built from the full IEEE registry.

## Requirements

- macOS 14.0 or later (Apple Silicon and Intel)
- Swift package sources require Swift 6 (built with 6.4.2) if building from source

## Artifacts

| File | Contents |
| --- | --- |
| `MACGen-1.0.dmg` | Styled drag-to-Applications installer with `MACGen.app` |
| `macgen-1.0-macos14-arm64.tar.gz` | `macgen` CLI, `MACGen_MACGenCore.bundle`, `README.md` |
| `SHA256SUMS.txt` | SHA-256 of both artifacts |

Both binaries were built with `swift build -c release` (`-O`, whole-module
optimization). The registry is embedded as a compact binary resource
(`registry.macgen`, 1,474,737 bytes) generated at build time from the CSVs:
40,514 MA-L, 6,689 MA-M, 7,284 MA-S assignments and 30,905 vendor names.

## Install the app

Open `MACGen-1.0.dmg` and drag **MACGen** onto the **Applications** shortcut.
Eject the disk image, then launch MACGen from Applications.

**Signing caveat:** the app is ad-hoc signed, and the DMG is not signed or
notarized — no Developer ID codesigning identity is available on the build
machine. Gatekeeper will block a downloaded copy. Right-click the app and
choose **Open**, or clear the quarantine attribute:

```sh
xattr -dr com.apple.quarantine /Applications/MACGen.app
```

The app runs normally on the Mac where it was built. Distributing it properly
to other Macs requires a Developer ID signature and notarization.

<img src="Screenshots/app1.png" width="400" alt="MACGen app">

## Install the CLI

The binary and its resource bundle must stay next to each other, or lookups
fail.

```sh
tar -xzf macgen-1.0-macos14-arm64.tar.gz
sudo cp -R macgen MACGen_MACGenCore.bundle /usr/local/bin/
macgen -n 10 --show-vendor
```

Verify downloads before installing:

```sh
shasum -a 256 -c SHA256SUMS.txt
```

## What's in 1.0

- `MACGenCore` library, `macgen` CLI and `MACGenApp` SwiftUI app.
- Generation: per-prefix (default) and per-address weighting, seeded
  `xoshiro256++` or `--secure`, local/unicast, prefix, vendor, registry,
  category and brand filters.
- Lookup: longest-prefix match over MA-S (/36), MA-M (/28) and MA-L (/24),
  single and bulk (stdin) modes.
- Formats: colon, dash, dot/Cisco, plain; optional lower case and vendor column.
- App: filters sidebar, lookup-as-you-type, 10M-address batches off the main
  actor, Copy All and Export.

<img src="Screenshots/app3.png" width="400" alt="MACGen results table">

## Verification

`swift test` — 31 tests in 4 suites, all passing (91 parametrized cases):
registry integrity, generation filters, formatting/SWAR, brand matching.
Smoke-tested the packaged CLI from an unrelated working directory, verified the
app's code signature inside the DMG, and checked the DMG window layout.

## Known limitations

- macOS 14 minimum.
- App and DMG are ad-hoc / unsigned and will be blocked by Gatekeeper on other
  Macs (above).
- IEEE registry is a build-time snapshot, not live-updated at runtime.
