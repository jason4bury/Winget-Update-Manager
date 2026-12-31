# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions written as
v<major>.<minor> to match the release folder names. History from before the move to this
numbering (1.0.0 to 1.15.4, as "WinGet GUI") is kept in
[docs/HISTORY-before-1.00.md](docs/HISTORY-before-1.00.md).

## [Unreleased]

## [1.16] - 2026-12-31

### Added
- **Portable apps can be updated from more places**, not just winget. A new **Updates from** column (where the Id used to be) says which one each app uses:
  - **GitHub**: for apps winget only has as an installer, or doesn't have at all, the latest release on the app's GitHub project is checked. If it has a Windows zip (or a single .exe), Update Selected downloads it and copies it in the same way as a winget zip, keeping replaced files in `_Old versions`. The project is found from the GitHub link in the winget package or a short built-in list (Feishin, DB Browser for SQLite, DBeaver, Managarr, CrystalDiskInfo and others), or you can paste it in.
  - **PortableApps.com**: packages from there (GIMP Portable, CDex Portable and the like) are checked against the version on their portableapps.com page, counting the "Rev". Update Selected downloads the installer and opens it with the folder filled in; check it and click Install. If the download doesn't work, the app's page opens instead.
  - **Its own updater**: apps with an updater of their own (an `updater.bat`, `AutoUpdater2.exe` and the like, or `yt-dlp.exe -U`) say **Has its own updater**, and Update Selected runs it in its own window.
  - **Download page**: apps that are only available as an installer now have their download page opened by Update Selected, instead of only being told to go and find it.
- **Match Selected** has an **Or get it from GitHub** box, with a Clear button, to point an app at its GitHub project.
- The Details pane for a portable app says where its update comes from, the newest version found there, and what Update Selected will do.

### Changed
- The check's summary in the log also says how many apps have their own updater, and which apps can be updated from where.
- Help and the README describe the new update sources.

## [1.15] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Updates, Apps, Portable apps, Details and options and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.14] - 2026-12-26

### Changed
- **Demo mode** now has made-up portable apps as well. The Portable Apps button lists seven of them in a made-up folder, showing each kind of status (update available, installer only, up to date, a match to check, no match, not in winget, no program found), instead of saying portable apps aren't part of the demo. No folder is read and nothing is copied; updating a portable app still says it isn't part of the demo.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out clearly against the page. The dark look is unchanged.

## [1.13] - 2026-12-26

### Added
- **Demo mode** for tests and pictures: start it with `-Demo` (or set `WUM_DEMO=1`). It doesn't ask for administrator rights, shows made-up updates, and never runs winget, so nothing is installed, upgraded or removed. Your own settings are left alone. The README picture was taken this way.

### Removed
- The README's portable apps picture, which showed the names of real portable apps. Demo mode has no made-up portable apps to show yet.

## [1.12] - 2026-12-26

### Changed
- If something goes wrong when you click a button, type in a box or while the app is working in the background, it now says so in a message and writes what happened to the log, then keeps going, instead of closing.
- Problems that used to pass silently now get a line in the log: reading or saving your settings and the "Updates itself" list, opening a web link, checking which apps are open before an update, and running winget for a quick answer.
- Behind the scenes, the script is split into 16 smaller files in `src\parts` (the release has them in a `parts` folder beside the script). The app works just as before.

## [1.11] - 2026-12-25

### Added
- **Clear** button (x) beside the search box under Find New Apps (Esc does the same), and one beside the search box in the Match Selected window.

## [1.10] - 2026-12-25

### Added
- **About** shows where your settings and lists are kept (%APPDATA%\Winget Update Manager) and links to the app's GitHub page.

### Fixed
- The version in the script's header notes said 1.05; it now matches the app.

## [1.09] - 2026-12-18

### Added
- **"Updates itself" for a different kind of installer.** winget only updates an app with the same kind of installer it was put on with. Microsoft Edge comes with Windows, but winget only has Microsoft's MSI for it, so winget says "the install technology is different" and Upgrade All skips it quietly - it stayed in the list for good. The check after each update list now also compares the kind of install (`winget list --details`) with the installers winget has (`winget show`, then `--installer-type` for each matching kind). Apps winget can't swap over are marked **Updates itself**, and the log says why and to restart the app or use its own About page. If Upgrade Selected meets one first, it's remembered for next time. Answers kept by earlier versions that said "winget can update it" are checked once more.

## [1.08] - 2026-12-16

### Added
- **Closes apps that are open before updating them.** Some installers can't close their own app, such as TapMap running in the system tray, and in a quiet install they give up and put everything back. Upgrade Selected and Upgrade All now look for any app being updated that's running from its own install folder, ask once whether to close it, close it, and open it again when the updates finish. Choosing "Update anyway" leaves it running, as before.

## [1.07] - 2026-12-13

### Changed
- Choosing a folder now opens Windows' own Explorer-style folder window (Quick access, search, New folder and a Select Folder button) instead of the old "Browse For Folder" tree. It still opens on the folder already set, or the nearest one above it that still exists.

## [1.06] - 2026-12-07
### Added
- **"Updates itself".** Some apps are listed with an update that winget can't install, because of how
  they were installed. The usual case is an app installed just for you (in your own user folder) when
  winget's package only installs for everyone, as with Docker Desktop. winget answers "no applicable
  upgrade" and Upgrade All skips it without a word, so the app stayed in the list for good. After each
  check, any update not seen before is checked once (`winget list --details` for how the app is installed,
  then `winget show --scope` for a matching installer). Apps winget can't update say **Updates itself** in
  the last column, and the log explains why and to use the app's own updater. Answers are kept in
  `updates-itself.json` beside `settings.json`.
- Unattended `-UpgradeAll` runs add the same note to their log for apps already known to update themselves.
- Help (Updates) and the README explain "Updates itself".

### Changed
- **Upgrade Selected** skips apps marked Updates itself, with the note, instead of running winget for nothing.
- The upgrade summary says **NOT DONE** with a plain reason when winget answers "no installer fits this
  install" (0x8A15002B), instead of only the exit code.
- **The log wraps long lines** to fit the pane, so there's no sideways scrolling to read them.

## [1.05] - 2026-11-30
### Added
- **Portable apps.** A new Portable Apps section checks a folder of programs that run from a folder
  instead of being installed (for example `E:\Programs`, one folder per app) for newer versions in winget.
  - **Choose Folder...** picks the folder; it's remembered in the settings.
  - **Check Portable Apps** picks each app's main .exe (the one named most like its folder, leaving out
    uninstallers, updaters and bundled tools), reads its version and compares it with winget's newest.
    The list shows Your version, Latest and a Status for each app. Folders starting with `_` are skipped.
  - Apps are matched to winget by name. A suggested match says "check the match" until it's confirmed.
  - **Match Selected...** confirms or changes an app's winget package, picks a different .exe, or marks
    the app as not in winget. Matches are saved in `portable-apps.json` beside `settings.json`.
  - **Update Selected** downloads the new version with `winget download` and copies it into the app's
    folder: a single .exe replaces the old one, a zip is unpacked over the folder. Every file it replaces is
    copied to `_Old versions\<App> <old version>\` in the portable apps folder first, files the new
    version doesn't have (settings, for example) are left alone, and running apps have to be closed first.
    Packages that only come as an installer are marked "installer only" and left alone.
- Help and About cover portable apps.

### Changed
- The window title shows the version: "Winget Update Manager v1.05".
- The window opens wider (2200 x 1120), so the Status column and the status line have room. A size saved by
  an older version is ignored once; after that your own size and position are remembered as before.

### Fixed
- The bouncing mascot on the progress card had the top of its head cut off at the top of each hop.

## [1.04] - 2026-11-30
### Changed
- Slim rounded scrollbars, as in the Home Launcher: a thin handle with no arrow buttons that widens a little
  under the pointer and darkens while dragged. It follows the light or dark look, and the corner where two
  scrollbars meet is clear.

## [1.03] - 2026-11-19
### Added
- **Dark look.** A new **Look** button in the header switches between **Light** (the look so far,
  and the default), **Dark** and **Auto** (the same as Windows). The cards, list, buttons, details,
  About, Help, the message boxes and the title bar all follow it; the blue header, the mascot and
  the bright message badges stay the same. The new look is used the next time it starts.
- **Help.** A **Help** button in the header (or F1) explains updates, finding and installing apps,
  exclusions, moving to another PC, the details pane and log, the options, and what to do when
  winget has trouble.
- About lists both under 1.03.

## [1.02] - 2026-11-16
### Changed
- **No exe any more.** Antivirus programs (ESET among them) kept flagging the PS2EXE exe as a
  generic trojan by mistake, so the release is now the script itself: download
  `Winget-Update-Manager-v1.02.zip`, unzip it and double-click **Winget Update Manager.cmd**.
  It makes a shortcut there and in the Start menu and starts the app. Settings, logs and
  exclusions are unchanged.
- The app asks for administrator rights itself (UAC) when it starts, as the exe did.
- The taskbar button shows the app's own icon, and pinning it pins the app.
- The icon is now `assets\Winget-Update-Manager.ico` (was `assets\icon.ico`).
- `Build.cmd` replaces the shared `Build-Tool.ps1` build: it makes the release folder, its zip
  and `Builds\Winget Update Manager.lnk` for the Home Launcher, and ESET-scans them.
- About window lists what's new in v1.02, and opens straight away after the first time
  (the winget version is looked up once per session).

### Fixed
- Unattended mode (`-UpgradeAll`) started without admin rights returned 0 straight away after
  asking for elevation. It now waits for the elevated run and returns winget's exit code.

## [1.01] - 2026-11-11
### Changed
- **Details show automatically.** Selecting an app fills the Details pane by itself, so the
  Show Details button has gone. There's a short pause after each change of selection, so
  arrowing down the list doesn't start a winget lookup for every row passed. Double-clicking
  an app still works.
- Lookups run in the background, separate from the main winget job, so the list stays usable
  while details load. Moving to another app drops a lookup that's still running.
- Details already looked at are kept for the session and appear instantly when you go back.
- Selecting several apps lists them in the Details pane and asks you to pick just one.
- A lookup that takes more than 60 seconds, or that fails, can be retried by double-clicking
  the app. A lookup over 60 seconds is stopped, with a note saying so.

## [1.00] - 2026-11-07
First release in the house style. It carries over everything from 1.15.4, plus the
fixes below from the pre-upload review.

### Changed
- One name everywhere: **Winget Update Manager**. The script is now
  `src/Winget-Update-Manager.ps1` and the built exe is `Winget Update Manager v1.00.exe`.
- Settings moved to `%APPDATA%\Winget Update Manager\settings.json`. Settings saved by
  earlier versions in `%APPDATA%\WingetUpdateManager` are copied across on first run.
- Unattended logs moved to `%ProgramData%\Winget Update Manager\Logs`.
- The window icon is read from `assets\icon.ico` when running the script from the repo.
- Desktop icon tidy-up ignores very common words such as "bit", "app" and "Microsoft"
  when matching shortcuts to packages, so a new "Bitwarden" icon isn't removed just
  because "Adobe Acrobat Reader (64-bit)" was updated at the same time.
- Upgrade All explains what will happen when the last check found nothing to update.
- About window shows the copyright and licence, and its "What's new" list now covers v1.00.
- Reset Sources and Excluded Apps have their own icons instead of sharing them with
  Upgrade All and Exclude Selected.
- The picture shown when a list is empty is a little smaller, so it stays sharp at 150%
  display scaling.
- Function names follow PowerShell's approved verbs and singular nouns (for example
  `Write-AppLog` instead of `Append-Log`), and every message box uses the app's name as its
  title.
- Builds use the shared `Build-Tool.ps1` with `build.json`, which replaces `Build-Exe.cmd`.

### Fixed
- A check, search or list that failed (for example because a source couldn't be reached)
  was shown as "You're all up to date" or an empty list. It now says that winget couldn't
  get the list and points to Reset Sources and Diagnose Network.
- A search containing `"` or `%` could break the winget command line. Those characters are
  now ignored.
- Closing the window while Diagnose Network was running left its temp script behind.
- The log was read from disk twice on each refresh during Upgrade All and Import List.
