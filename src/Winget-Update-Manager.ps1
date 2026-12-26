<#
.SYNOPSIS
    Winget Update Manager - a friendly PowerShell/WPF front end for winget.

.DESCRIPTION
    On launch it runs "winget upgrade" to list what's outdated. From there you can
    upgrade everything or just the selected packages, search for and install new
    software, view and uninstall installed apps, exclude packages from upgrades,
    export/import a list of apps, and see package details - with live output in
    the log pane.

    Portable Apps checks a folder of programs that run from a folder instead of
    being installed (one folder per app) against winget, and can copy newer
    versions into their folders.

    Tip: Ctrl+click or Shift+click in the list to select several packages; the
    "Selected" buttons then work through them one after another.

    It can also run unattended with no window (see -UpgradeAll), e.g. from Task
    Scheduler or an Intune script.

.PARAMETER UpgradeAll
    Run "winget upgrade --all" with no window, write a log file and exit with
    winget's exit code. Packages excluded in the GUI (winget pins) are skipped.

.PARAMETER Silent
    With -UpgradeAll: write nothing to the console, only to the log file.

.PARAMETER LogPath
    With -UpgradeAll: where to write the log. Defaults to
    %ProgramData%\Winget Update Manager\Logs\upgrade-<date>-<time>.log

.PARAMETER SkipUnknown
    With -UpgradeAll: leave out packages whose installed version winget can't
    detect (by default they're included, like the GUI's default).

.PARAMETER IncludeStore
    With -UpgradeAll: include the Microsoft Store (msstore) source (by default
    only the "winget" source is used, like the GUI's default).

.PARAMETER KeepDesktopIcons
    With -UpgradeAll: don't remove desktop icons created by the upgrades.

.PARAMETER Demo
    Demo mode, for tests and README pictures (also WUM_DEMO=1 or WUM_TEST=1): no admin
    relaunch, made-up update rows, and winget (or any other program) is never run, so
    nothing is installed, upgraded or removed. Settings go to a demo folder in TEMP.
    WUM_TEST_HOOK=<script> is dot-sourced just before the window opens (tests).

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Winget-Update-Manager.ps1
    Opens the GUI. Normally it's started from the "Winget Update Manager" shortcut, which
    "Winget Update Manager.cmd" makes in the release folder and the Start menu.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Winget-Update-Manager.ps1 -UpgradeAll -Silent
    Upgrades everything with no window and logs to %ProgramData%.

.NOTES
    Version:   1.13 (keep in step with CHANGELOG.md)
    Author:    Jason Rhodes
    Licence:   MIT - see LICENSE
    Settings:  %APPDATA%\Winget Update Manager\settings.json
               (portable app matches in portable-apps.json beside it)
    Layout:    a release folder (Builds\Winget Update Manager v<version>\) holds this script
               with assets\ beside it; in the repo it's src\ with assets\ one folder up.
               There is no exe any more (antivirus kept flagging the PS2EXE build).
#>
param(
    [switch]$UpgradeAll,
    [switch]$Silent,
    [string]$LogPath,
    [switch]$SkipUnknown,
    [switch]$IncludeStore,
    [switch]$KeepDesktopIcons,
    [switch]$Demo
)

# The app's display name, used for the window, dialogs and the settings/log folders.
$script:AppName    = 'Winget Update Manager'
# Must match the newest version in CHANGELOG.md (Build.cmd checks they agree).
$script:AppVersion = '1.13'
# Taskbar ID, the same one the shortcut carries, so the taskbar button shows this app's icon
# and a pinned button starts the app (see New-WingetUpdateManagerShortcut.ps1).
$script:AppId      = 'jason4bury.Winget-Update-Manager'

$script:cliMode = [bool]$UpgradeAll
$script:showConsole = $script:cliMode -and -not $Silent

# Demo mode (tests and README pictures): made-up updates, no admin, and no program is ever run
# (Start-HiddenProcess hands back made-up winget output instead). Its settings live in TEMP, so
# your own settings, portable apps list and "Updates itself" list are never touched.
$script:Demo = $Demo.IsPresent -or ($env:WUM_DEMO -eq '1') -or ($env:WUM_TEST -eq '1')
if ($script:Demo) {
    if ($script:cliMode) { Write-Output 'Demo mode: -UpgradeAll does nothing in demo mode.'; exit 0 }
    $env:APPDATA = Join-Path ([System.IO.Path]::GetTempPath()) 'Winget Update Manager demo'
}

# ---------------------------------------------------------------------------
# Hide the PowerShell console window this script is running in, if any, so
# only the GUI shows. The shortcut already starts it without a visible console
# (conhost --headless on Windows 11, a hidden window before that); this covers
# running the .ps1 any other way (Start ...cmd, a terminal), where a console
# window would otherwise sit behind/alongside the GUI. Done as early as
# possible to minimise any visible flash before it takes effect.
# Left visible in -UpgradeAll mode (unless -Silent) so progress can be seen.
# ---------------------------------------------------------------------------
if (-not $script:showConsole) {
    try {
        Add-Type -Name Window -Namespace Win32Console -MemberDefinition @'
            [System.Runtime.InteropServices.DllImport("kernel32.dll")]
            public static extern System.IntPtr GetConsoleWindow();
            [System.Runtime.InteropServices.DllImport("user32.dll")]
            public static extern bool ShowWindow(System.IntPtr hWnd, int nCmdShow);
'@ -ErrorAction Stop

        $consoleHandle = [Win32Console.Window]::GetConsoleWindow()
        if ($consoleHandle -ne [IntPtr]::Zero) {
            [Win32Console.Window]::ShowWindow($consoleHandle, 0) | Out-Null   # 0 = SW_HIDE
        }
    } catch {
        # Not fatal if this fails for any reason - worst case the console stays visible.
    }
}

function Get-RelaunchArgument {
    # Rebuilds the command line for a relaunch, passing along whatever parameters
    # this run was started with (e.g. -UpgradeAll -Silent) so they aren't lost.
    $relaunchArgs = @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
    foreach ($key in $script:boundParams.Keys) {
        $value = $script:boundParams[$key]
        if ($value -is [System.Management.Automation.SwitchParameter]) {
            if ($value.IsPresent) { $relaunchArgs += "-$key" }
        } else {
            $relaunchArgs += "-$key"
            $relaunchArgs += "`"$value`""
        }
    }
    return $relaunchArgs
}
$script:boundParams = $PSBoundParameters

# ---------------------------------------------------------------------------
# Installing/upgrading software and managing shortcuts on the shared Public
# Desktop both normally need administrator rights, so relaunch elevated
# automatically if we're not already running as admin, rather than hitting
# "Access is denied" errors partway through. (The old exe asked for admin in
# its manifest; the script does it here, so the shortcut needs no special flag.)
# ---------------------------------------------------------------------------
$currentIdentity  = [System.Security.Principal.WindowsIdentity]::GetCurrent()
$currentPrincipal = New-Object System.Security.Principal.WindowsPrincipal($currentIdentity)
if (-not $script:Demo -and -not $currentPrincipal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $exe = (Get-Process -Id $PID).Path
    $windowStyle = if ($script:showConsole) { 'Normal' } else { 'Hidden' }
    try {
        # -STA is included here too so an elevated relaunch satisfies both requirements
        # (admin rights and a WPF-compatible thread) in a single relaunch.
        $elevated = Start-Process -FilePath $exe -ArgumentList (Get-RelaunchArgument) -Verb RunAs -WindowStyle $windowStyle -PassThru
    } catch {
        # Most likely the UAC prompt was cancelled, or this account can't elevate at all.
        if (-not $script:cliMode) {
            Add-Type -AssemblyName System.Windows.Forms
            [System.Windows.Forms.MessageBox]::Show(
                "$($script:AppName) needs to run as Administrator (installing/upgrading software " +
                "and managing the shared Public Desktop both require it), but elevation was cancelled " +
                "or failed.`r`n`r`n$($_.Exception.Message)",
                $script:AppName, 'OK', 'Error') | Out-Null
        }
        exit 1
    }
    if ($script:cliMode -and $elevated) {
        # Unattended mode: wait for the elevated run and pass on winget's exit code, so a
        # scheduled task sees the real result rather than this launcher's 0.
        $null = $elevated.Handle   # keeps the exit code readable once it ends (PowerShell 5.1)
        $elevated.WaitForExit()
        exit $elevated.ExitCode
    }
    exit
}

# WPF needs an STA thread. Windows PowerShell defaults to STA, but PowerShell 7 (pwsh)
# defaults to MTA, so relaunch ourselves with -STA if needed. (Normally already satisfied
# by the elevation relaunch above, but this covers running the script from an already-
# elevated pwsh session directly.) Not needed for -UpgradeAll, which has no window.
if (-not $script:cliMode -and [System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    $exe = (Get-Process -Id $PID).Path
    Start-Process -FilePath $exe -ArgumentList (Get-RelaunchArgument) -WindowStyle Hidden
    exit
}

# One taskbar button with this app's own icon (not PowerShell's), and pinning it pins the
# app. Set in the elevated process, before any window exists. Cosmetic, so never fatal.
try {
    Add-Type -Namespace 'HomeTool' -Name 'Shell' -MemberDefinition '[DllImport("shell32.dll", CharSet = CharSet.Unicode)] public static extern int SetCurrentProcessExplicitAppUserModelID(string appId);' -ErrorAction Stop
    [void][HomeTool.Shell]::SetCurrentProcessExplicitAppUserModelID($script:AppId)
} catch { }  # cosmetic: the taskbar button just shows PowerShell's icon instead

# Where the script lives, and its assets\ folder: beside the script in a release folder,
# one folder up from src\ in the repo.
$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

# ---------- The rest of the app ----------
# The app is split into parts in parts\ (src\parts in the repo), loaded here in this order into
# this script's own scope, so they work exactly as one script. Each part says at its top what it holds.
$script:PartsDir = Join-Path $script:ProgramDir 'parts'
. (Join-Path $script:PartsDir '01-Winget-and-logging.ps1')
. (Join-Path $script:PartsDir '02-Updates-itself.ps1')
# Demo: a stand-in name only. Start-HiddenProcess never runs it (or anything else) in demo mode.
if ($script:Demo) { $script:WingetExe = 'winget.exe' }
# ===========================================================================
# Unattended mode: -UpgradeAll. No window; log to file; exit with winget's code.
# ===========================================================================
function Invoke-WingetCli {
    param([string]$Arguments)

    $out = [System.IO.Path]::GetTempFileName()
    $err = [System.IO.Path]::GetTempFileName()
    Write-AppLog "> winget $Arguments`r`n"
    try {
        $p = Start-HiddenProcess -FilePath $script:WingetExe -Arguments $Arguments -OutFile $out -ErrFile $err `
            -WorkingDirectory (Split-Path -Parent $script:WingetExe)
        $p.WaitForExit()
        $text = Read-OutputFile -Path $out
        $errText = Read-OutputFile -Path $err
        if ($text) { Write-AppLog $text }
        if ($errText) { Write-AppLog $errText }
        return [PSCustomObject]@{ ExitCode = $p.ExitCode; Output = [string]$text }
    } finally {
        Remove-Item -LiteralPath $out, $err -ErrorAction SilentlyContinue
    }
}

if ($script:cliMode) {
    if (-not $LogPath) {
        $logFolder = Join-Path $env:ProgramData "$($script:AppName)\Logs"
        $LogPath = Join-Path $logFolder ("upgrade-{0}.log" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    }
    $script:cliLogPath = $LogPath
    try { New-Item -ItemType Directory -Path (Split-Path -Parent $LogPath) -Force -ErrorAction Stop | Out-Null } catch { Write-AppLog "Couldn't make the log folder: $($_.Exception.Message)`r`n" }

    Write-AppLog ("{0} v{1} - unattended Upgrade All`r`n" -f $script:AppName, $script:AppVersion)
    Write-AppLog ("Started {0} as {1}\{2} on {3}`r`n`r`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $env:USERDOMAIN, $env:USERNAME, $env:COMPUTERNAME)

    if (-not $script:WingetExe) {
        Write-AppLog "winget was not found on this PC. Install 'App Installer' and try again.`r`n"
        exit 1
    }

    $srcArg     = if ($IncludeStore) { '' } else { '--source winget' }
    $unknownArg = if ($SkipUnknown) { '' } else { '--include-unknown' }

    $check = Invoke-WingetCli "upgrade $unknownArg $srcArg --accept-source-agreements --disable-interactivity"
    $pending = @(ConvertFrom-WingetUpgradeTable -Lines ($check.Output -split "`r?`n"))
    Write-AppLog "`r`n$($pending.Count) package(s) to upgrade.`r`n`r`n"

    if ($pending.Count -eq 0) {
        Write-AppLog "Nothing to do.`r`n"
        exit 0
    }

    $before = if ($KeepDesktopIcons) { $null } else { Get-DesktopShortcutSnapshot }

    $result = Invoke-WingetCli "upgrade --all $unknownArg $srcArg --accept-package-agreements --accept-source-agreements --disable-interactivity"

    if ($before) {
        # Same 20-second grace period as the GUI, for installers that create their
        # shortcut from a background process after winget has already exited.
        $names = @($pending | ForEach-Object { $_.Name })
        for ($i = 0; $i -lt 10; $i++) {
            Remove-NewDesktopShortcut -Before $before -RelatedNames $names
            Start-Sleep -Seconds 2
        }
    }

    # Apps the window has already found winget can't update (see "Updates itself").
    Import-SelfUpdateCache
    foreach ($r in $pending) {
        $e = Get-SelfUpdateEntry -Row $r
        if ($e -and $e.UpdatesItself) { Write-AppLog ("`r`n{0}`r`n" -f (Get-SelfUpdateNote -Row $r -Scope $e.Scope -Entry $e)) }
    }

    $hex = '0x{0:X8}' -f [int]$result.ExitCode
    Write-AppLog ("`r`nFinished {0}. winget exit code: {1} ({2})`r`nLog: {3}`r`n" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $result.ExitCode, $hex, $LogPath)
    exit $result.ExitCode
}

# ===========================================================================
# GUI mode
# ===========================================================================
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

. (Join-Path $script:PartsDir '03-Folder-picker.ps1')
# ---------------------------------------------------------------------------
# Make sure winget is actually available before we build any UI.
# ---------------------------------------------------------------------------
if (-not $script:WingetExe) {
    [System.Windows.MessageBox]::Show(
        "winget was not found on this PC. Install 'App Installer' from the Microsoft Store, then try again.",
        $script:AppName, 'OK', 'Error') | Out-Null
    exit
}

. (Join-Path $script:PartsDir '04-Look-and-window-layout.ps1')
. (Join-Path $script:PartsDir '05-Icon-and-mascot.ps1')
. (Join-Path $script:PartsDir '06-State-and-settings.ps1')
. (Join-Path $script:PartsDir '07-UI-helpers.ps1')
. (Join-Path $script:PartsDir '08-Details-pane.ps1')
. (Join-Path $script:PartsDir '09-Friendly-pop-ups.ps1')
. (Join-Path $script:PartsDir '10-Package-queue.ps1')
. (Join-Path $script:PartsDir '11-Open-apps.ps1')
. (Join-Path $script:PartsDir '12-Portable-apps.ps1')
. (Join-Path $script:PartsDir '13-Cancel-and-timers.ps1')
. (Join-Path $script:PartsDir '14-Event-handlers.ps1')
. (Join-Path $script:PartsDir '15-About-window.ps1')
. (Join-Path $script:PartsDir '16-Help-look-and-closing.ps1')
Import-AppSetting
Import-SelfUpdateCache
Limit-WindowToScreen
Update-ActionButton

# Kick off an initial check as soon as the window is shown.
$window.Add_ContentRendered({ Invoke-Safely { Start-UpdateCheck } })
if ($script:Demo) { $window.Title = "$($window.Title) (demo)" }
if ($env:WUM_TEST_HOOK) { . $env:WUM_TEST_HOOK }

$window.ShowDialog() | Out-Null
