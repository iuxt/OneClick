
<a href="https://github.com/iuxt/Cat/releases"><img src="./images/branding/cat-app-icon.svg" alt="Cat" width="256"></a>

# Cat

[![Swift 6.2](https://img.shields.io/badge/Swift-6.2-ED523F.svg?style=flat)](https://swift.org/)
[![SwiftUI](https://img.shields.io/badge/SwiftUI-✓-orange)](https://developer.apple.com/xcode/swiftui/)
[![macOS 27+](https://img.shields.io/badge/macOS_27+-Compatible-green)](https://www.apple.com/macos/macos-golden-gate/)
[![Xcode 27+](https://img.shields.io/badge/Xcode-27%2B-blue)](https://developer.apple.com/xcode/)
[![License](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
[![GitHub release](https://img.shields.io/github/v/release/iuxt/Cat)](https://github.com/iuxt/Cat/releases)
[![GitHub downloads](https://img.shields.io/github/downloads/iuxt/Cat/total)](https://github.com/iuxt/Cat/releases)

An everyday Mac toolkit for Finder right-click actions, archive browsing and input method switching. Built with Swift 6.2 and SwiftUI for macOS 27+. Full dark mode support with adaptive icons.

## 🚀 Features

- [x] **Menu Bar** — Open or create archives, calculate file checksums, sign, encrypt or decrypt files, and toggle automatic input method switching. The file tools work even when the Finder extension is off. Enabled favorite folders appear in a submenu.
- [x] **Settings** — Resize or collapse the native sidebar. Press ⌘F to find a settings page, command or file format. Startup, menu bar and Finder extension preferences share one page.
- [x] **Automatic Input Method Switching** — Choose an input source per app, set a default or remember each app's choice. Based on [LockIME](https://github.com/oomol-lab/LockIME); see [input method switching](docs/input-methods.md).
- [x] **Archive Browser & Preview** — Search archives with ⌘F, toggle the preview with ⇧⌘P, or press Space in the file list for Quick Look. Select multiple files or folders and choose **Extract Selected…** or drag them into Finder. For legacy Windows ZIPs, switch **Filename Encoding** in the browser before previewing or extracting. Associate selected archive formats from the archive settings.

- [x] **Open with External App** — Open files or directories with any installed application, with support for custom arguments and environment variables. Ships with presets for popular editors, terminals and IDEs, per-app visibility for the toolbar and context menus, and none/simple/original icon styles.
- [x] **Copy Path** — Copy all selected paths, one per line. Hold Shift while choosing the action for filenames only, Option for shell-quoted arguments, or both for quoted filenames.
- [x] **Copy To / Move To** — Send selected files and folders to an enabled favorite folder or choose a different destination. Name collisions get a numbered suffix. Enable or reorder these actions in Settings → Right-click Tools → Common Actions.
- [x] **File Checksums** — Right-click selected files to calculate MD5, SHA1, and SHA256 with bounded multi-core parallelism, streaming reads, progress, cancellation, and copyable results. Available by default; toggle it in Settings → Right-click Tools → Common Actions.
- [x] **Compress / Extract** — Right-click files or folders to create ZIP, 7Z, TAR.GZ, AES-256 encrypted ZIP, or encrypted 7Z archives. ZIP and 7Z can be created as one combined archive or one archive per selected item, with verified “compress and delete originals” variants. Extract ZIP, 7Z, RAR (including password-protected archives), TAR and other common formats into separate folders alongside the originals. Includes password prompts and retry, batch extraction, cancellation, automatic naming on collisions, and Show in Finder. The archive submenu is collapsed by default. Shortcuts that delete originals are off by default and require confirmation when used. Configure them in Settings → Archive Tools → Archive Menu. No Keka or Homebrew installation is required. See [archive support](docs/archives.md) for format and password details.
- [x] **PGP Signing, Encryption and Decryption** — Cat includes its own OpenPGP engine. In Settings → OpenPGP → Key Management, import public or private OpenPGP key files, or generate a key pair. To bring keys over from GnuPG, export them as OpenPGP key files and import those files in Cat. Cat stores its keyring in `~/Library/Application Support/Cat/OpenPGP/`. Under Signing & Encryption, enable **Sign/Encrypt with PGP…** in Finder and choose the output format and file grouping. The dialog supports detached signatures and lets you combine signing, multiple recipients and password encryption in one output file. Under PGP File Associations, associate `.pgp` and `.gpg` to open the decryption window with a double-click. For ASCII-armored messages (`.asc`), choose **Signing & Encryption → Open Encrypted Files…**. Click **Decrypt** to save the decrypted files beside the originals.
- [x] **Detached signature verification** — In the menu bar or OpenPGP settings, choose **Verify PGP Signature…**, select a binary `.sig` or armored `.asc` signature, confirm the original file and click **Verify Signature**. Cat suggests a matching file in the same folder. Results show the signing key and status for each signature. If the key is missing, import the signer's public key in Key Management and retry.
- [x] **Delete Direct** — Delete files or folders directly, bypassing Trash. Cat asks for confirmation first; hold **Option** while choosing the action to skip it.
- [x] **Hide / Unhide** — Toggle file visibility in Finder.
- [x] **AirDrop** — Share files instantly via AirDrop.
- [x] **Create New Files** — Create files directly in Finder. Office (`.docx`, `.pptx`, `.xlsx`) and Apple iWork (`.pages`, `.key`, `.numbers`) formats include built-in blank documents and work without template configuration. Custom templates are optional. Also supports `.txt`, `.json` and `.md`.
  Choose an application per file type to open newly created files automatically;
  otherwise, Cat reveals them in Finder. This does not change system file associations.
- [x] **Quick Access Folders** — Pin frequently used directories to the right-click menu.
- [x] **Terminal-aware Opening** — Terminal presets hand the containing folder to the app by default, with an automatic/on/off override per app.
- [x] **Dark Mode** — Full light/dark appearance support with adaptive icons and SF Symbols.

## 🏗 Architecture

Cat uses a dual-process architecture:

| Component | Description |
|-----------|-------------|
| **Main App** (`Cat/`) | SwiftUI menu bar app — manages settings, state, and file operations |
| **FinderSync Extension** (`FinderSyncExt/`) | Sandboxed extension that renders custom context menu items in Finder |

The main app sends menu settings to the extension over an [authenticated Unix domain socket](docs/ipc-security.md).
It stores menu items in SwiftData. Local builds use `~/Library/Application Support/CatLocal/`
and provisioned builds use their App Group container.


## 📦 Installation

### Download

Get the latest release from the [Releases page](https://github.com/iuxt/Cat/releases).

Download the `.dmg`, open it, and drag **Cat** to your Applications folder.

> **Note:** On first launch, enable Cat under **System Settings → General → Login Items & Extensions → Extensions → Finder**. See [Finder menu troubleshooting](docs/cat-extension-records.md).

**Moving to Cat from an earlier app name** requires a manual install. Cat uses
the bundle ID `iuxt.cat` and a separate database. Export settings and templates
from the old app under **General → Settings Management** if available, then
use **Import Settings** in Cat. Disable the old Finder extension and enable Cat.
The earlier transition from v3.0.1 or earlier to v3.0.2 also used separate storage.

Settings backups exclude OpenPGP keys. Keep the old keyring until you have
imported your keys in **OpenPGP → Key Management** and verified that you can
decrypt your files. Cat stores its keyring in `~/Library/Application Support/Cat/OpenPGP/`.

### Build from Source

```bash
git clone https://github.com/iuxt/Cat.git
cd Cat
open Cat.xcodeproj
```

- Requires **Xcode 27+**, **macOS 27+**, and **Go 1.26+** to build the bundled OpenPGP engine
- Select the **Cat** scheme, then **Product → Build** (⌘B)
- The FinderSync extension will be automatically registered

To build, install to `/Applications/Cat.app`, and launch in one step:

```bash
./build.sh
```

The script builds Release by default, quits any running Cat and its Finder
extension after a successful build, replaces the app, then launches the new
version. The default `local` mode needs no Apple developer account. The main app and archive tools run without App Sandbox. The Finder Sync
extension retains the sandbox required by macOS, with access to
`~/Library/Application Support/CatLocal/` for the database, launch markers, and IPC.
Local preferences use the main app's standard defaults, and the extension
receives menu settings through IPC. Developer-signed builds store their settings
separately in the App Group.

For developer signing with App Group storage, use `BUILD_MODE=developer ./build.sh`.
Both targets then need a valid developer certificate and profiles authorizing
`group.iuxt.cat`. A different team must configure its own bundle and App
Group identifiers consistently in both targets and the shared code. This mode
verifies App Group authorization before replacing the installed app.

The script asks for administrator privileges only if the installation directory
requires them. Each run removes its temporary build and signing files on exit
and keeps the latest Xcode build log at `.build/build.log`.

To reclaim space from previous local builds, run `./build.sh clean --dry-run`
to list Xcode caches and test results under `.build/`. Run `./build.sh clean`
after any Xcode builds and tests finish to remove the listed files. Release
packages and standalone `.xcarchive` bundles are preserved.

Optional overrides: `CONFIGURATION=Debug ./build.sh`,
`BUILD_MODE=developer DEVELOPMENT_TEAM="YOUR_TEAM_ID" ./build.sh`, or
`INSTALL_DIR="$HOME/Applications" ./build.sh`.

Version commands run without building or installing:

```bash
./scripts/version.py
./scripts/version.py check
./scripts/version.py sync
./scripts/version.py bump-patch
./scripts/version.py bump-minor
./scripts/version.py bump-major
```

The root `VERSION` file is the source of truth. After editing it, run `sync`
to update the app and Finder extension's Debug and Release `MARKETING_VERSION`
settings. Running `./scripts/version.py` prints the version, as does `get`.
`check` verifies consistency without writing files. The existing
`./build.sh version` and `./build.sh bump-version` commands are aliases for
`get` and `bump-patch`.

### Requirements

| Requirement | Details |
|-------------|---------|
| **Folder Access** | The main app accesses files directly. File permissions and macOS privacy settings can restrict access when reading or writing. |
| **Finder Extension** | Must be enabled in System Settings |

## 🔧 Development

```bash
# Build
xcodebuild -project Cat.xcodeproj -scheme Cat -destination 'platform=macOS'

# Build for Release
xcodebuild -project Cat.xcodeproj -scheme Cat -configuration Release
```

### Key Technologies
- **Swift 6.2** with full concurrency checking
- **SwiftUI** for all UI components
- **AppKit** for system integration only (NSWorkspace, NSPasteboard)
- **SwiftData** for menu configuration
- **FinderSync** framework for Finder extension
- **Sparkle** for user-initiated updates from signed GitHub Release feeds
- **Unix domain sockets** for authenticated IPC

### Publishing a Release

Commit the updated `VERSION` and Xcode project together. When the version changes
on `main`, GitHub Actions builds an Apple Silicon app with ad-hoc signing,
creates the matching `vX.Y.Z` tag, and publishes the DMG, app ZIP, SHA-256
checksums, signed Sparkle appcast, and generated release notes. The release job
requires the `SPARKLE_PRIVATE_KEY` Actions secret. Tags that record a different
commit are preserved.

Run `bash scripts/build.py` to build the same packages locally in
`.build/release/packages/`.

Local packaging requires no Apple developer account or Sparkle key. These builds
are not notarized. First launch may need approval in macOS Privacy & Security.
See the [release guide](docs/releasing.md) for packaging, installation, and retries.

### 🌐 Localization

Cat supports five languages with the following priority:

| Language | Code | Notes |
|----------|------|-------|
| **English** | `en` | Default/base language |
| **Simplified Chinese** | `zh-Hans` | Primary localization target |
| **Japanese** | `ja` | Activated when system language is Japanese |
| **Spanish** | `es` | Activated when system language is Spanish |
| **French** | `fr` | Activated when system language is French |

**Principles:**
- Default language is English (also the fallback for unsupported system languages)
- All string keys are in English in the code, localized via `Localizable.xcstrings`
- System language is auto-detected — no manual language picker in the app
- To add a new language, add an entry to `Localizable.xcstrings` and register it in the Xcode project

## 👥 Contributors

Thanks to all the people who have contributed to Cat!

<a href="https://github.com/iuxt/Cat/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=iuxt/Cat" />
</a>

### Selected Upstream Contributions

- **[@SonneFish](https://github.com/SonneFish)** — built-in app presets, per-app visibility and icon styles (#168), Finder icon-cache and heartbeat performance (#167), permission status refresh (#169), and quiet offline relaunch and settings reopen (#170)
- **[@Consciencieux](https://github.com/Consciencieux)** — confirmation before Direct Delete (#163)
- **[@Juns-g](https://github.com/Juns-g)** — watching mounted volumes so external and network drives show the menu (#152)
- **[@Dam0rt](https://github.com/Dam0rt)** — French localization (#149)
- **[@stors789](https://github.com/stors789)** — App Groups provisioning in the release pipeline (#141)
- **[@EliasMatDev](https://github.com/EliasMatDev)** — Latin American Spanish localization (#138)
- **[@shoal-rat](https://github.com/shoal-rat)** — Finder observation fix, so the menu appears in every folder (#126)
- **[@P013onEr](https://github.com/P013onEr)** — string catalogs and trilingual localization (#120), draggable menu ordering (#121)
- **[@chunyang-wen](https://github.com/chunyang-wen)** — removed a needless `await` (#21)

## Similar Projects

- [SzContext](https://github.com/RoadToDream/SzContext)
- [MenuHelper](https://github.com/Kyle-Ye/MenuHelper)
- [SwiftyMenu](https://github.com/lexrus/SwiftyMenu)
- [OpenInTerminal](https://github.com/Ji4n1ng/OpenInTerminal)

## 🤝 Contributing

We welcome contributions! Here's how you can help:

- **[Report a Bug](https://github.com/iuxt/Cat/issues/new?template=bug_report.md)** — Found something broken? Let us know.
- **[Request a Feature](https://github.com/iuxt/Cat/issues/new?template=feature_request.md)** — Have an idea? We'd love to hear it.
- **[Submit a PR](CONTRIBUTING.md)** — Read our contribution guide to get started.
- **[Security Policy](SECURITY.md)** — How to responsibly report vulnerabilities.

Please read our [Code of Conduct](CODE_OF_CONDUCT.md) before participating.
