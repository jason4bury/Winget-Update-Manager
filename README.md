<p align="center">
  <img src="assets/logo.png" alt="Winget Update Manager logo" width="160">
</p>

# Winget Update Manager

A friendly window for winget: check for updates, upgrade, install and remove apps without the command line.

![Version](https://img.shields.io/badge/version-v1.16-5B7CFA)
![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6?logo=windows)
![PowerShell](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE?logo=powershell&logoColor=white)
![Licence](https://img.shields.io/badge/licence-MIT-green)
![Last commit](https://img.shields.io/github/last-commit/jason4bury/Winget-Update-Manager)

## ✨ Features

- **Check for updates** on launch, with outdated apps in a sortable list (Name, Id, Version, Available, Source).
- **Upgrade All**, or **Upgrade Selected** for one or several apps (Ctrl+click or Shift+click to pick more than one).
- **Search** winget's sources and **Install Selected** from the results.
- **Installed Apps** lists everything on the PC, including apps that didn't come from winget, with **Uninstall Selected**.
- **Portable apps**: point it at a folder of programs that run from a folder instead of being installed (one folder per app), and it reads each app's version from its .exe and looks for a newer one in winget, on GitHub or on PortableApps.com, or uses the app's own updater. Matches are suggested by name and confirmed once. **Update Selected** downloads the new version and copies it into the app's folder, keeping every replaced file in `_Old versions` first.
- **Exclude Selected** keeps chosen apps out of Upgrade All. Exclusions are winget pins, so they also apply to `winget upgrade --all` and to unattended mode.
- **Export List** and **Import List** copy a set of apps from one PC to another (`winget export` / `winget import`).
- **Details pane** that fills in by itself when you select an app: the publisher, licence, description, release notes and tags, plus Homepage and Release Notes buttons.
- **Live log** with a progress card, a Cancel button that also stops the installer winget started, and **Save Log**.
- **Tidy up new desktop icons** that installs and upgrades leave behind, only removing icons whose names match the apps involved.
- **Reset Sources** and **Diagnose Network** for the "Failed when searching source" errors, including proxy and SSL inspection checks.
- **Unattended mode** (`-UpgradeAll`) for Task Scheduler or Intune, with a log file and winget's exit code.
- **Light or dark**: the **Look** button picks Light, Dark or the same as Windows. **Help** (or F1) explains every button.
- Friendly pop-ups that say what each button does. For risky ones, Enter picks the safe answer.

## 🖼️ Screenshots

![Main window](docs/screenshots/main-window.png)

## 📋 Requirements

- Windows 10 or 11 with [App Installer](https://apps.microsoft.com/detail/9nblggh4nns1), which provides winget. winget 1.5 or later is needed for excluding apps (`winget pin`).
- Windows PowerShell 5.1 (built into Windows). PowerShell 7 also works when running the script yourself.
- Administrator rights. The app asks for them (UAC) when it starts. (Not in demo mode: start the script with `-Demo`, or set `WUM_DEMO=1`, to see made-up updates without admin rights. winget is never run then, so nothing is installed or upgraded. `tools\Test-Demo.ps1` checks it.)

## 📦 Installation

1. Download `Winget-Update-Manager-v1.16.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Winget Update Manager.cmd** in the unzipped folder. It makes a **Winget Update Manager** shortcut there and in the Start menu, and starts the app. From then on, use the shortcut, the Start menu or a pinned taskbar button.

The app asks for administrator rights (UAC) each time it starts. Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Winget Update Manager.cmd**, or run:

```powershell
powershell -ExecutionPolicy Bypass -File .\src\Winget-Update-Manager.ps1
```

The script relaunches itself elevated, and in STA mode under PowerShell 7, so it can be started from any prompt.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs. Up to v1.01 this app was `Winget Update Manager v1.01.exe`; from v1.02 it's the script release above.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry, runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Winget Update Manager v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Winget Update Manager.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

Start Winget Update Manager (the shortcut, the Start menu, or **Winget Update Manager.cmd**) and accept the UAC prompt. It checks for updates straight away. Use the sidebar to switch between updates, search results, installed apps and excluded apps, then select apps in the list and use the matching **Selected** button. Type in the filter box to narrow the list; it only changes what's shown.

### Portable apps

For programs you keep in a folder and run from there, such as `E:\Programs\Rufus\rufus.exe`, that Windows doesn't know are installed.

1. Click **Choose Folder...** under Portable Apps and pick the folder that holds them. Each app needs its own folder inside it; folders starting with `_` are skipped.
2. Click **Check Portable Apps**. For each app it picks the main .exe (the one named most like its folder, leaving out uninstallers, updaters and bundled tools such as ffmpeg), reads its version and looks for a newer one. The **Updates from** column says where:
   - **winget**, when it has the app as a zip or a single .exe;
   - **GitHub**, when winget only has an installer (or doesn't have the app) and the app's GitHub project has a Windows zip in its latest release. Many are found by themselves, from the link in the winget package or a short built-in list; for others, paste the GitHub page into **Match Selected...**;
   - **PortableApps.com**, for packages from there (they have `App\AppInfo\appinfo.ini`): the version on the app's portableapps.com page;
   - **Its own updater**, for apps that come with one, such as `updater.bat` or `AutoUpdater2.exe`.
3. A match found by name shows **check the match** until you confirm it. Select the app and click **Match Selected...** to confirm it, search for a different package, give it a GitHub project instead, choose a different .exe, or mark it **Not in winget** so it isn't checked again.
4. Select apps that say **Update available** (or **Has its own updater**) and click **Update Selected**. Close them first. For winget and GitHub, the new version is downloaded (winget checks its hash), and:
   - a single .exe replaces the app's .exe (a version in its name, like `rufus-4.6.exe`, becomes the new version);
   - a zip is unpacked over the app's folder, so files the new version doesn't have, like settings, stay as they are.

   Every file that gets replaced is copied to `<your folder>\_Old versions\<App> <old version>\` first. Nothing is deleted.
   - PortableApps.com packages: their installer is downloaded and opened with the folder filled in (those installers can't run silently). Check the folder and click **Install**; the app's `Data` folder, with your settings, is kept.
   - Apps with their own updater: it's run in its own window. Click **Check Portable Apps** afterwards to see the new version.
   - Apps that are only available as an installer say **installer only**; their download page is opened for you.

Some apps don't put a version in their .exe (they show **No version in the exe**), and some write a different number there from winget's, so check the release notes if a result looks odd.

### Unattended mode (Task Scheduler or Intune)

Point the task at the script in the release folder (or `src\` in the repo) and tick **Run with highest privileges**:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "C:\Tools\Winget Update Manager v1.16\Winget-Update-Manager.ps1" -UpgradeAll -Silent
```

Started without admin rights, it asks for them (UAC), waits for the elevated run and returns winget's exit code.

| Switch | What it does |
| --- | --- |
| `-UpgradeAll` | Runs `winget upgrade --all` with no window. Excluded apps are skipped. |
| `-Silent` | Writes only to the log file, nothing to the console. Use this for scheduled tasks. |
| `-LogPath <file>` | Where to write the log (see Configuration for the default). |
| `-SkipUnknown` | Leaves out apps whose installed version winget can't detect. |
| `-IncludeStore` | Also uses the Microsoft Store (`msstore`) source. |
| `-KeepDesktopIcons` | Doesn't remove desktop icons created by the upgrades. |

It works as SYSTEM too: winget isn't on SYSTEM's PATH, so the app finds it in the App Installer folder. Apps installed for one user only aren't visible to SYSTEM and won't be upgraded that way.

### Troubleshooting

**"The msstore source requires that you view the following agreements"**
The Microsoft Store source needs an agreement accepted interactively. Leave "Skip Microsoft Store source" ticked (the default) to avoid it.

**"Failed when searching source; results will not be included: winget"**
Try **Reset Sources** first. If that doesn't help, run **Diagnose Network**: winget uses WinHTTP, which has its own proxy setting separate from the browser's, and web filters doing SSL inspection can corrupt winget's source download. `cdn.winget.microsoft.com` may need adding to the filter's inspection bypass list.

**`0x8a15000f` / "Data required by the source is missing"**
The local copy of the source index is damaged. From an elevated prompt:

```powershell
winget source remove -n winget
winget source add -n winget -a https://cdn.winget.microsoft.com/cache -t "Microsoft.PreIndexed.Package"
```

**An app is still listed after upgrading it**
Some packages list a different version in winget from the one the app reports to Windows (for example Internet Download Manager 6.43.18.1 in winget, 6.43.18 in Windows), so winget keeps offering the same update. The log explains this when it happens. It's harmless; **Exclude Selected** hides it until a newer version comes out.

**An app that's open fails to update**
Some installers can't close their own app while it's running, such as TapMap in the system tray, so a quiet update gives up and puts everything back. When you update an app that's open from its install folder, Winget Update Manager asks whether to close it first, then opens it again when the updates finish.

**An app says "Updates itself" and never updates**
winget lists an update but has no installer that fits how the app is installed. The usual case is an app installed just for you (in your own user folder) when winget's package only installs for everyone, as with Docker Desktop. winget answers "no applicable upgrade" and Upgrade All skips it without saying so. Winget Update Manager checks each new update once, marks these apps **Updates itself** and explains in the log. Update them from inside the app (Docker Desktop: Settings, then Software updates). The other case is an app put on with a different kind of installer from the one winget has: Microsoft Edge comes with Windows, but winget only has an MSI for it, so winget says "the install technology is different". Edge keeps itself up to date: close it and open it again, or open Settings, then About Microsoft Edge. The answers are kept in `updates-itself.json` beside `settings.json`.

## ⚙️ Configuration

| What | Where |
| --- | --- |
| Settings (checkboxes, window size and position, log height) | `%APPDATA%\Winget Update Manager\settings.json` |
| Unattended mode logs | `%ProgramData%\Winget Update Manager\Logs\upgrade-<date>-<time>.log` |
| Excluded apps | Stored by winget itself as pins (`winget pin list`) |
| Portable apps folder | `PortableFolder` in `settings.json` (set with **Choose Folder...**) |
| Which updates winget can't install ("Updates itself") | `%APPDATA%\Winget Update Manager\updates-itself.json` (delete it to check them all again) |
| Portable app matches (winget package, GitHub project, chosen .exe, not in winget) | `%APPDATA%\Winget Update Manager\portable-apps.json`, keyed by each app's folder name |
| Files replaced by portable updates | `<your portable apps folder>\_Old versions\` |

Settings from versions before v1.00 (`%APPDATA%\WingetUpdateManager`) are copied across on first run. There is no other configuration and no config file to edit.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

MIT. See [LICENSE](LICENSE).
