# Pancake Studio

Pick an `.ipa`, edit it in VS Code, auto-repack on save, send it to your iPhone.

**Website:** <https://ttvnerdword.github.io/pancake-studio/>  
**Download:** [PancakeStudio-Setup.exe](https://github.com/TTVNerdWord/pancake-studio/releases/latest/download/PancakeStudio-Setup.exe)  
**Releases:** <https://github.com/TTVNerdWord/pancake-studio/releases>

![Pancake Studio](docs/app-screenshot.png)

## Install

1. Download and run `PancakeStudio-Setup.exe`. It installs per-user to
   `%LOCALAPPDATA%\Programs\Pancake Studio`, adds a Start Menu shortcut and offers a desktop shortcut.
   No admin rights are needed.
2. Install VS Code. The default per-user path works out of the box; otherwise set `vscodePath` in
   `pancake.config.json` to that install's `bin\code.cmd`.
3. Install Tailscale on the PC and iPhone, sign both into the same tailnet, and enable Taildrop.
4. Launch Pancake Studio, choose an `.ipa`, then click **Unpack + Open in VS Code**.

The installer is not code-signed, so Windows SmartScreen may show "Windows protected your PC";
choose **More info → Run anyway**. Reinstalling keeps your existing `pancake.config.json` and
project folders.

Double-click **Pancake Studio.cmd** (or the **Pancake Studio** desktop shortcut) to run it.
The UI resizes with its window and scales with display DPI.

| Button | What it does |
|---|---|
| **Choose .ipa...** | file picker |
| **Unpack + Open in VS Code** | extracts into a project folder and opens it in VS Code with workspace trust disabled |
| **Auto-repack on save** | every `Ctrl+S` rebuilds the `.ipa` |
| **Repack now** | rebuilds the `.ipa` immediately |
| **Send to iPhone** | repacks, sends over Taildrop, and reports the filename that landed on the phone |

**Fresh unpack (throws away edits)** re-extracts from the archive instead of reusing the work folder.

## Configuration

`pancake.config.json` lives next to the scripts and is required. Every key is required — there
are no built-in defaults or fallback values.

| Key | What it controls |
|---|---|
| `appName` | window title and the heading in the app |
| `tagline` | the line under the heading |
| `icon` | icon file in this folder (window and title bar) |
| `projectFolder` | folder that holds one project per archive |
| `projectSuffix` | suffix for new project folders |
| `sendSuffix` | suffix for the file sent to the phone |
| `vscodePath` | VS Code CLI launcher, e.g. `%LOCALAPPDATA%\\Programs\\Microsoft VS Code\\bin\\code.cmd` (environment variables are expanded; use `code.cmd`, not `Code.exe`) |

`pancake-config.ps1` loads and validates the file; a missing file, invalid JSON or missing key is
a startup error. **Unpack + Open in VS Code** uses `vscodePath` as the only way to open VS Code —
it no longer looks for `code` on `PATH`.

## Sending

**Send to iPhone** asks the local Tailscale client for its current tailnet with
`tailscale status --json` and picks the first online iOS peer. That is the only device selection:
there is no pinned hostname and no fallback to an offline peer or an IPv6 address. The file is
sent to that peer's IPv4 address with `tailscale file cp` (Taildrop) as
`<name><sendSuffix>.ipa`.

Requirements: `tailscale` on `PATH`, Tailscale running and signed in on the PC, an online iPhone
on the same tailnet, and Taildrop enabled on both devices. The file arrives on the phone in
**Files > On My iPhone > Tailscale**.

## Folder layout

```
Pancake Studio\
  Pancake Studio.ps1 / .cmd / .vbs
  pancake.config.json
  pancake-config.ps1
  pancake-studio.ico
  ipa-tool.ps1
  1 - UNPACK ipa.cmd
  2 - REPACK ipa.cmd
  3 - AUTO REPACK while editing.cmd
  IPAs\
    MyApp-tweaked\
      MyApp.ipa                <- project copy, edited and sent
      MyApp.json               <- source path + original file modes
      MyApp\                   <- unpacked app
        Payload\MyApp.app\...
```

Unpacking copies the chosen `.ipa` into its project folder and leaves the original alone.
Packing writes the project copy and keeps the previous one as `<name>.ipa.bak`.

## Command line

```powershell
.\ipa-tool.ps1 unpack .\Downloads\MyApp.ipa          # -> IPAs\MyApp-tweaked\
.\ipa-tool.ps1 pack   .\Downloads\MyApp.ipa          # rezips the project copy
.\ipa-tool.ps1 watch  .\Downloads\MyApp.ipa          # repack on every save
.\ipa-tool.ps1 path   .\Downloads\MyApp.ipa          # prints the work folder
.\ipa-tool.ps1 ipa    .\Downloads\MyApp.ipa          # prints the project .ipa
.\ipa-tool.ps1 unpack .\Downloads\MyApp.ipa -Force   # re-extract, discarding edits
```

`pack` and `watch` also accept a path inside the work folder or the project's `.json`.
Running `unpack` twice reuses the existing work folder and changes nothing.

## Packing guarantees

- `Payload/` stays at the archive root with one `.app` bundle inside.
- Original per-entry unix modes are restored from the manifest.
- New files default to `0644`; extension-less files and `.dylib`s get `0755`.
- Writes go to a `.tmp` file first, then replace the target; the previous file becomes `.bak`.
- Empty directories survive.

## Signing

Editing an IPA invalidates its code signature. Unsigned repacks work with TrollStore Lite /
LiveContainer; Sideloadly, AltStore and plain installs need re-signing. On-device signing:

```sh
ldid -S Payload/MyApp.app/MyApp
ldid -S entitlements.plist Payload/MyApp.app/MyApp
```

## Sharing without the installer

Zip the app files except `IPAs\` and `dist\`. The code is not tied to this PC's folder name,
Tailscale account, phone name or phone folder; set `vscodePath` in `pancake.config.json` for the
machine that will run it. `.gitignore` keeps `IPAs\`, `dist\`, `*.bak` and `*.tmp` out of a
repository.

## Releasing a new version

1. Update `MyAppVersion` / `VersionInfoVersion` in `installer/PancakeStudio.iss`, and the version
   text in `docs/index.html` and `README.md`.
2. Install [Inno Setup 6](https://jrsoftware.org/isinfo.php) (the compiler is `ISCC.exe`), then from
   the project folder run:

   ```powershell
   ISCC.exe installer\PancakeStudio.iss
   ```

   This writes `dist\PancakeStudio-Setup.exe`.
3. On GitHub, draft a new release with tag `vX.Y.Z`, attach `dist\PancakeStudio-Setup.exe`, and
   publish. The website's download button always points at the latest release asset with that
   name, so nothing on the page needs changing.
