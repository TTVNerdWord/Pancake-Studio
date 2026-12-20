# Pancake Studio

Pancake Studio unpacks an `.ipa` into a project folder, opens it in VS Code, repacks it on save, and sends it to an iPhone over Taildrop.

**Website:** <https://ttvnerdword.github.io/Pancake-Studio/>  
**Download:** [PancakeStudio-Setup.exe](https://github.com/TTVNerdWord/Pancake-Studio/releases/latest/download/PancakeStudio-Setup.exe)  
**Releases:** <https://github.com/TTVNerdWord/Pancake-Studio/releases>

![Pancake Studio](docs/app-screenshot.png)

## Install

1. Download and run `PancakeStudio-Setup.exe`. It installs per-user to
   `%LOCALAPPDATA%\Programs\Pancake Studio`, adds a Start Menu shortcut and offers a desktop shortcut.
   No admin rights are needed.
2. Install VS Code. The default per-user path works out of the box; otherwise set `vscodePath` in
   `pancake.config.json` to that install's `bin\code.cmd`.
3. Install Tailscale on the PC and the receiving device, sign both into the same tailnet, and enable Taildrop.
4. Launch Pancake Studio, choose an `.ipa`, pick the **Send to** device, then click **Unpack IPA**.

The installer is not code-signed, so Windows SmartScreen may show "Windows protected your PC";
choose **More info → Run anyway**. Reinstalling keeps your existing `pancake.config.json` and
project folders.

## Use

Double-click **Pancake Studio.cmd** (or the **Pancake Studio** desktop shortcut) to run it.
The UI resizes with its window and scales with display DPI.

| Control | What it does |
|---|---|
| **Choose .ipa...** | file picker |
| **Send to** | dropdown of online Tailscale devices; **Refresh** rescans. Your selection is kept when it is still online |
| **Unpack IPA** | extracts into a project folder; opens it in VS Code when **Open VS Code after unpack** is checked |
| **Open VS Code after unpack** | checkbox, on by default; untick it to unpack without launching VS Code |
| **Auto-repack on save** | every `Ctrl+S` rebuilds the `.ipa` |
| **Repack now** | rebuilds the `.ipa` immediately |
| **Send via Taildrop** | repacks, sends to the selected device, and reports the filename that was sent |

**Fresh unpack (discard edits)** re-extracts from the archive instead of reusing the work folder.
It validates a new copy first, then swaps it in. This works even while VS Code has the work folder
open. If Windows still cannot delete the previous copy, it is left next to the work folder as a
dot-prefixed `.old-...` directory and the log shows where it is.

## Configuration

`pancake.config.json` lives next to the scripts and is required. Every key is required — there
are no built-in defaults or fallback values.

| Key | What it controls |
|---|---|
| `appName` | window title and the heading in the app |
| `tagline` | the line under the heading |
| `icon` | icon file in this folder (window and title bar) |
| `projectFolder` | folder that holds one project per archive. Relative paths stay beside the app (default `IPAs`); absolute paths and `%ENVIRONMENT_VARIABLES%` are supported |
| `projectSuffix` | suffix for new project folders |
| `sendSuffix` | suffix for the file sent to the receiving device |
| `vscodePath` | preferred VS Code CLI launcher, e.g. `%LOCALAPPDATA%\\Programs\\Microsoft VS Code\\bin\\code.cmd` (environment variables are expanded; use `code.cmd`, not `Code.exe`) |

`pancake-config.ps1` loads and validates the file; a missing file, invalid JSON or missing key is
a startup error. There are still no built-in config defaults.

To keep projects somewhere easier to reach, set `projectFolder` to either a path relative to the
app or an absolute path. For example:

```json
{
  "projectFolder": "%USERPROFILE%\\Documents\\Pancake Studio Projects"
}
```

The folder is created when you unpack. Existing projects are found at their new location because
their manifests sit inside each project folder.

### Fallbacks

- **VS Code:** `vscodePath` is tried first. If it is missing, Pancake Studio tries the standard
  per-user and machine install locations, then `code.cmd` on `PATH`. It never launches `Code.exe`
  directly. If none are found, the unpack still succeeds and the log tells you where the project is.
- **Tailscale CLI:** `tailscale` on `PATH` is preferred; standard Tailscale install folders are
  checked next.
- **Device address:** an online device's IPv4 address is used first. If it has no IPv4 address,
  its MagicDNS name is used instead.

## Sending

The **Send to** dropdown lists online devices from `tailscale status --json`, with iOS devices
sorted first. Pick the device you want; the choice stays selected across a **Refresh** while that
device remains online. Offline devices are not listed. The file is sent with
`tailscale file cp` (Taildrop) as `<name><sendSuffix>.ipa`.

Requirements: Tailscale running and signed in on the PC, at least one online device on the same
tailnet, and Taildrop enabled on both devices. The file arrives in the Tailscale app's file area on
the receiving device.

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
  IPAs\                        <- default projectFolder; can be moved in the config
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
.\ipa-tool.ps1 unpack .\Downloads\MyApp.ipa          # -> <projectFolder>\MyApp-tweaked\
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
- Fresh unpack never empties the live work folder first: a failed extraction leaves the previous
  work tree and project archive as they were.

## Development

Run from a checkout by double-clicking `Pancake Studio.cmd`, or from PowerShell:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File ".\Pancake Studio.ps1"
```

The app uses Windows PowerShell and WinForms with no extra packages. To build the installer, install Inno Setup 6 and run `ISCC.exe installer\PancakeStudio.iss` from the repository root. The installer is written to `dist\`.

## Why?

I often edit IPAs in VS Code, as I dont have a MacBook to access Xcode. I grew tired of going through my file explorer, renaming, unzipping, all that, so in response I made this tool. I hope it can save someone atleast a few minutes like it did for me. :)

## License

MIT. See [LICENSE](LICENSE).
