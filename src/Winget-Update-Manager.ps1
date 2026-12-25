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

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Winget-Update-Manager.ps1
    Opens the GUI. Normally it's started from the "Winget Update Manager" shortcut, which
    "Winget Update Manager.cmd" makes in the release folder and the Start menu.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\Winget-Update-Manager.ps1 -UpgradeAll -Silent
    Upgrades everything with no window and logs to %ProgramData%.

.NOTES
    Version:   1.11 (keep in step with CHANGELOG.md)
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
    [switch]$KeepDesktopIcons
)

# The app's display name, used for the window, dialogs and the settings/log folders.
$script:AppName    = 'Winget Update Manager'
# Must match the newest version in CHANGELOG.md (Build.cmd checks they agree).
$script:AppVersion = '1.11'
# Taskbar ID, the same one the shortcut carries, so the taskbar button shows this app's icon
# and a pinned button starts the app (see New-WingetUpdateManagerShortcut.ps1).
$script:AppId      = 'jason4bury.Winget-Update-Manager'

$script:cliMode = [bool]$UpgradeAll
$script:showConsole = $script:cliMode -and -not $Silent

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
if (-not $currentPrincipal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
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
} catch { }

# Where the script lives, and its assets\ folder: beside the script in a release folder,
# one folder up from src\ in the repo.
$script:ProgramDir = Split-Path -Parent $PSCommandPath
$script:AssetsDir  = @((Join-Path $script:ProgramDir 'assets'), (Join-Path (Split-Path -Parent $script:ProgramDir) 'assets')) |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1

# ---------------------------------------------------------------------------
# Find winget. Normally it's on PATH via its App Execution Alias, but not when
# running as SYSTEM (Intune scripts, scheduled tasks), so fall back to the
# App Installer package folder in that case.
# ---------------------------------------------------------------------------
function Resolve-WingetPath {
    $cmd = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }

    $appsFolder = Join-Path $env:ProgramFiles 'WindowsApps'
    $candidates = Get-ChildItem -Path $appsFolder -Filter 'Microsoft.DesktopAppInstaller_*_8wekyb3d8bbwe' -Directory -ErrorAction SilentlyContinue |
        Sort-Object -Descending -Property @{ Expression = { try { [version](($_.Name -split '_')[1]) } catch { [version]'0.0' } } }
    foreach ($dir in $candidates) {
        $path = Join-Path $dir.FullName 'winget.exe'
        if (Test-Path -LiteralPath $path) { return $path }
    }
    return $null
}
$script:WingetExe = Resolve-WingetPath

# ---------------------------------------------------------------------------
# Logging. In the GUI, log text goes to the log pane; in -UpgradeAll mode it
# goes to the log file (and the console, unless -Silent).
# ---------------------------------------------------------------------------
$script:cliLogPath = $null
$txtLog = $null

function Write-AppLog {
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return }
    if ($script:cliMode) {
        try { Add-Content -LiteralPath $script:cliLogPath -Value $Text -NoNewline -Encoding UTF8 } catch { }
        # [Console]::Out rather than Write-Host, so -Silent runs stay quiet in any host.
        if ($script:showConsole) { [Console]::Out.Write($Text) }
        return
    }
    $txtLog.AppendText($Text)
    $txtLog.ScrollToEnd()
}

function Read-OutputFile {
    # winget writes UTF-8 when its output is redirected. Windows PowerShell 5.1's
    # Get-Content assumes the system ANSI code page unless told otherwise, which
    # mangles winget's truncation character and any non-ASCII package names (and
    # can then throw the column slicing off), so always read as UTF-8.
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    return Get-Content -LiteralPath $Path -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
}

function Get-WingetTableColumn {
    <#
      Figures out which of winget's known column headers are actually present in a
      given header line, and where each one starts. Different winget commands print
      different columns ("upgrade" has Name/Id/Version/Available/Source; "search"
      has Name/Id/Version/Source, sometimes with an extra "Match" column in the
      middle; "pin list" ends with "Pin type"), so this is detected per-table rather
      than assumed fixed.
    #>
    param([string]$HeaderLine)

    $candidates = @('Name', 'Id', 'Version', 'Match', 'Available', 'Source', 'Pin type')
    $found = @()
    foreach ($name in $candidates) {
        $m = [regex]::Match($HeaderLine, "\b$name\b")
        if ($m.Success) {
            $found += [PSCustomObject]@{ Name = $name; Start = $m.Index }
        }
    }

    return @($found | Sort-Object Start)
}

function ConvertFrom-WingetUpgradeTable {
    <#
      winget's tables ("upgrade", "search", "list", "pin list") are column-aligned,
      not delimited, so we find the header row, work out which columns are actually
      present and where each one starts, then slice every following line at those
      offsets.
    #>
    param([string[]]$Lines)

    $results = @()

    $headerIndex = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i] -match '^Name\s+Id\s+Version') {
            $headerIndex = $i
            break
        }
    }

    if ($headerIndex -lt 0) { return $results }

    $header  = $Lines[$headerIndex]
    $columns = Get-WingetTableColumn -HeaderLine $header

    if ($columns.Count -lt 3) { return $results }

    # Row after the header is the "----" separator; data starts after that.
    for ($i = $headerIndex + 2; $i -lt $Lines.Count; $i++) {
        $line = $Lines[$i]

        if ([string]::IsNullOrWhiteSpace($line)) { break }
        if ($line -match '^\d+\s+upgrades? available' -or
            $line -match '^No installed package found' -or
            $line -match '^No package found matching input criteria') { break }

        $pad = $line
        if ($pad.Length -lt $header.Length) { $pad = $pad.PadRight($header.Length) }

        $values = @{}
        for ($c = 0; $c -lt $columns.Count; $c++) {
            $start = $columns[$c].Start
            $end   = if ($c -lt $columns.Count - 1) { $columns[$c + 1].Start } else { $pad.Length }
            if ($end -lt $start) { $end = $start }
            $values[$columns[$c].Name] = $pad.Substring($start, $end - $start).Trim()
        }

        $name = $values['Name']
        $id   = $values['Id']

        if ($name -and $id) {
            $results += [PSCustomObject]@{
                Name      = $name
                Id        = $id
                Version   = $values['Version']
                Available = if ($values.ContainsKey('Available')) { $values['Available'] } else { '' }
                Source    = if ($values.ContainsKey('Source')) { $values['Source'] } else { '' }
            }
        }
    }

    return $results
}

function Test-WingetListFailed {
    <#
      True when winget printed no table, exited with an error code and didn't simply say
      that nothing matched. Used so a failed check (for example a broken source) isn't
      shown as "You're all up to date".
    #>
    param([string[]]$Lines, $ExitCode)
    if ($null -eq $ExitCode -or $ExitCode -eq 0) { return $false }
    if (@($Lines | Where-Object { $_ -match '^Name\s+Id\s+Version' }).Count -gt 0) { return $false }
    $nothingFound = 'No (installed )?package found|No applicable (update|upgrade)|No available upgrade|no pins'
    if (@($Lines | Where-Object { $_ -match $nothingFound }).Count -gt 0) { return $false }
    return $true
}

function Get-DesktopShortcutSnapshot {
    # Covers both the current user's Desktop and the shared "Public" Desktop, since
    # installers can drop a shortcut in either depending on install scope.
    $paths = @()
    foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'))) {
        if ($folder -and (Test-Path $folder)) {
            $paths += Get-ChildItem -Path $folder -File -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -in '.lnk', '.url' } |
                Select-Object -ExpandProperty FullName
        }
    }
    return @($paths)
}

# Words too common in package names to say anything about a shortcut ("Adobe Acrobat
# Reader (64-bit)" must not match a new "Bitwarden" icon just because of "bit").
$script:shortcutStopWords = @('the', 'and', 'for', 'inc', 'ltd', 'llc', 'bit', 'x64', 'x86', 'arm64', 'app', 'apps',
    'version', 'edition', 'setup', 'installer', 'microsoft', 'corporation', 'software', 'tools', 'update')

function Test-ShortcutRelatesToPackage {
    <#
      Only treat a newly-appeared shortcut as "created by this install/upgrade" if its
      filename plausibly matches one of the package names involved, rather than removing
      *any* shortcut that happens to be new. Without this, an icon you (or something else)
      added to the Desktop in the few seconds around an install/upgrade - including one
      already pinned there - could get swept up and deleted along with the real one.
    #>
    param(
        [string]$ShortcutPath,
        [string[]]$RelatedNames
    )

    if (-not $RelatedNames -or $RelatedNames.Count -eq 0) { return $true }

    $shortcutName = [System.IO.Path]::GetFileNameWithoutExtension($ShortcutPath)
    if (-not $shortcutName) { return $true }

    foreach ($name in $RelatedNames) {
        if ([string]::IsNullOrWhiteSpace($name)) { continue }

        # Direct containment either way (handles e.g. "Adobe Acrobat" vs. "Adobe Acrobat DC").
        if ($shortcutName -like "*$name*" -or $name -like "*$shortcutName*") { return $true }

        # Word-level overlap, so a longer package name like "Adobe Acrobat Reader DC (64-bit)"
        # still matches a shortcut named just "Acrobat Reader.lnk".
        $words = $name -split '[^a-zA-Z0-9]+' | Where-Object { $_.Length -ge 3 -and $_ -notin $script:shortcutStopWords }
        foreach ($w in $words) {
            if ($shortcutName -match [regex]::Escape($w)) { return $true }
        }
    }

    return $false
}

# Shortcuts already reported as "left alone", so the 20-second re-check doesn't
# log the same message every two seconds.
$script:reportedSkips = New-Object System.Collections.Generic.HashSet[string]

function Remove-NewDesktopShortcut {
    param([string[]]$Before, [string[]]$RelatedNames)

    if (-not $Before) { return }

    $after = Get-DesktopShortcutSnapshot
    $new   = @($after | Where-Object { $Before -notcontains $_ })

    $toRemove = @($new | Where-Object { Test-ShortcutRelatesToPackage -ShortcutPath $_ -RelatedNames $RelatedNames })
    $toSkip   = @($new | Where-Object { $_ -notin $toRemove })

    foreach ($p in $toSkip) {
        if ($script:reportedSkips.Add($p)) {
            Write-AppLog "`r`nLeaving new desktop icon alone (doesn't look related to what was just installed/upgraded): $p`r`n"
        }
    }

    if ($toRemove.Count -gt 0) {
        Write-AppLog "`r`nRemoving $($toRemove.Count) new desktop icon(s) created by this install/upgrade:`r`n"
        foreach ($p in $toRemove) {
            # The app always runs elevated (see the relaunch logic at the top), so a failure here is a genuine problem such as the
            # file being locked, not a missing-rights issue that a second elevation would fix.
            try {
                Remove-Item -LiteralPath $p -Force -ErrorAction Stop
                Write-AppLog "  Removed: $p`r`n"
            } catch {
                Write-AppLog "  Could not remove ${p}: $($_.Exception.Message)`r`n"
            }
        }
    }
}

function Start-HiddenProcess {
    <#
      Starts a console program with no window and its output sent to files.
      Start-Process -NoNewWindow only avoids a new window when there's a visible
      console to share; started from the shortcut there isn't one, so Windows could
      pop up a command prompt window for every winget run. CreateNoWindow stops
      that, and cmd.exe does the redirection to the files the log pane reads from.
    #>
    param([string]$FilePath, [string]$Arguments, [string]$OutFile, [string]$ErrFile, [string]$WorkingDirectory)

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName        = Join-Path $env:SystemRoot 'System32\cmd.exe'
    # /s + the outer quotes keep cmd from mangling the quoted parts inside.
    $psi.Arguments       = '/d /s /c ""{0}" {1} 1>"{2}" 2>"{3}""' -f $FilePath, $Arguments, $OutFile, $ErrFile
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow  = $true
    $psi.WindowStyle     = [System.Diagnostics.ProcessWindowStyle]::Hidden
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }
    return [System.Diagnostics.Process]::Start($psi)
}

function Invoke-HiddenCapture {
    # Runs a console program hidden, waits for it and returns its text output.
    param([string]$FilePath, [string]$Arguments, [int]$TimeoutMs = 20000)
    $out = [System.IO.Path]::GetTempFileName()
    $err = [System.IO.Path]::GetTempFileName()
    try {
        $p = Start-HiddenProcess -FilePath $FilePath -Arguments $Arguments -OutFile $out -ErrFile $err
        [void]$p.WaitForExit($TimeoutMs)
        return [string](Read-OutputFile -Path $out)
    } catch {
        return ''
    } finally {
        Remove-Item -LiteralPath $out, $err -ErrorAction SilentlyContinue
    }
}

function Get-WingetVersion {
    # Asked once per session: the About window used to pause for a second or two every time.
    if ($script:WingetVersionText) { return $script:WingetVersionText }
    $v = ([string](Invoke-HiddenCapture -FilePath $script:WingetExe -Arguments '--version' -TimeoutMs 10000)).Trim()
    if (-not $v) { return 'unknown' }
    $script:WingetVersionText = ($v -split "`r?`n")[0]
    return $script:WingetVersionText
}

function Stop-ProcessTree {
    # winget starts the actual installer as a child process, so kill the whole tree
    # rather than just winget itself, or the installer carries on in the background.
    param([System.Diagnostics.Process]$Process)
    if (-not $Process) { return }
    try {
        if (-not $Process.HasExited) {
            $kill = New-Object System.Diagnostics.ProcessStartInfo
            $kill.FileName        = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            $kill.Arguments       = "/PID $($Process.Id) /T /F"
            $kill.UseShellExecute = $false
            $kill.CreateNoWindow  = $true
            [void]([System.Diagnostics.Process]::Start($kill)).WaitForExit(10000)
        }
    } catch { }
}

# ---------------------------------------------------------------------------
# "Updates itself": apps winget lists an update for but can't install it. The usual
# reason is how the app was installed - e.g. Docker Desktop put in just for you (in your
# own user folder) while winget's package only has an installer for everyone. winget then
# says "no applicable upgrade" and Upgrade All skips it without a word, so the app keeps
# appearing in the list. Each update is checked once and the answer kept here.
# ---------------------------------------------------------------------------
$script:selfUpdateCachePath = Join-Path $env:APPDATA "$($script:AppName)\updates-itself.json"
$script:selfUpdateCache = @{}
# Answers kept before v1.09 only looked at how the app was installed (for you or for
# everyone), not the kind of installer, so they're checked again once.
$script:selfUpdateCheckVersion = 2

function New-SelfUpdateEntry {
    # Reason: 'scope' (installed for you / for everyone) or 'technology' (a different
    # kind of installer, like Microsoft Edge). Check: which version of the check gave it.
    param([string]$Available, [string]$Scope, [bool]$UpdatesItself, [string]$Reason = '',
          [string]$InstalledKind = '', [string]$OfferedKind = '', [int]$Check = $script:selfUpdateCheckVersion)
    if ($UpdatesItself -and -not $Reason) { $Reason = 'scope' }
    return [PSCustomObject]@{
        Available = $Available; Scope = $Scope; UpdatesItself = $UpdatesItself; Reason = $Reason
        InstalledKind = $InstalledKind; OfferedKind = $OfferedKind; Check = $Check
    }
}

function Import-SelfUpdateCache {
    $script:selfUpdateCache = @{}
    try {
        if (-not (Test-Path -LiteralPath $script:selfUpdateCachePath)) { return }
        $data = Get-Content -LiteralPath $script:selfUpdateCachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $data.PSObject.Properties) {
            $v = $p.Value
            $script:selfUpdateCache[$p.Name] = New-SelfUpdateEntry -Available ([string]$v.Available) -Scope ([string]$v.Scope) `
                -UpdatesItself ([bool]$v.UpdatesItself) -Reason ([string]$v.Reason) -InstalledKind ([string]$v.InstalledKind) `
                -OfferedKind ([string]$v.OfferedKind) -Check $(if ($v.Check) { [int]$v.Check } else { 1 })
        }
    } catch { $script:selfUpdateCache = @{} }
}

function Export-SelfUpdateCache {
    try {
        $folder = Split-Path -Parent $script:selfUpdateCachePath
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $out = [ordered]@{}
        foreach ($k in ($script:selfUpdateCache.Keys | Sort-Object)) { $out[$k] = $script:selfUpdateCache[$k] }
        ([PSCustomObject]$out | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $script:selfUpdateCachePath -Encoding UTF8
    } catch { }
}

function Get-SelfUpdateEntry {
    # The kept answer for this row, if it was checked for the version on offer now.
    param($Row)
    $e = $script:selfUpdateCache[[string]$Row.Id]
    if (-not $e -or $e.Available -ne [string]$Row.Available) { return $null }
    # An old "winget can update it" answer is checked again with the newer check; an
    # "updates itself" answer stays true whichever check gave it.
    if (-not $e.UpdatesItself -and $e.Check -lt $script:selfUpdateCheckVersion) { return $null }
    return $e
}

function Get-SelfUpdateNote {
    param($Row, [string]$Scope, $Entry = $null)
    if ($Entry -and $Entry.Reason -eq 'technology') {
        $kinds = if ($Entry.InstalledKind -and $Entry.OfferedKind) { " (an $($Entry.InstalledKind) install, and winget only has an $($Entry.OfferedKind))" } else { '' }
        return ("Note: {0} was put on this PC with a different kind of installer from the one winget has for it{1}, so winget can't install this update ({2} offered). " +
            "Upgrade All skips it and Upgrade Selected leaves it alone. Apps like this keep themselves up to date - Microsoft Edge, which comes with Windows, is the usual one. " +
            "Close it and open it again, or use its own About or ""check for updates"" page. It's marked ""Updates itself"" in the list.") -f $Row.Name, $kinds, $Row.Available
    }
    $how = if ($Scope -eq 'Machine') {
        'is installed for everyone on this PC, but winget only has an installer that puts it in just for you'
    } else {
        'is installed just for you (in your own user folder), but winget only has an installer that puts it in for everyone'
    }
    return ("Note: {0} {1}, so winget can't install this update ({2} offered). Upgrade All skips it and Upgrade Selected leaves it alone. " +
        "Update it from inside the app itself (its own update or ""check for updates"" option). It's marked ""Updates itself"" in the list.") -f $Row.Name, $how, $Row.Available
}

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
    try { New-Item -ItemType Directory -Path (Split-Path -Parent $LogPath) -Force -ErrorAction Stop | Out-Null } catch { }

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

# ---------------------------------------------------------------------------
#  Home Tools folder picker (shared helper, v1.00)
#
#  Windows' own Explorer-style "Select Folder" box (IFileOpenDialog with
#  FOS_PICKFOLDERS) in place of the old "Browse For Folder" tree.
#
#  HomeTools.FolderDialog has the same members as
#  System.Windows.Forms.FolderBrowserDialog, so a tool swaps
#      New-Object System.Windows.Forms.FolderBrowserDialog
#  for
#      New-Object HomeTools.FolderDialog
#  and keeps the rest of its code (Description, SelectedPath, ShowDialog,
#  Dispose, the "-eq 'OK'" checks).
#
#  - Description becomes the box's title; SelectedPath is where it opens
#    (or the nearest folder above it that still exists).
#  - ShowDialog() / ShowDialog($owner): $owner can be a WinForms form, a WPF
#    window, a window handle or nothing (then the active window owns it).
#  - Returns [System.Windows.Forms.DialogResult] OK / Cancel when WinForms is
#    loaded, or the text 'OK' / 'Cancel' when it isn't (compares the same).
#  - No generic collections, so it compiles in Windows PowerShell 5.1 and
#    PowerShell 7 alike.
#
#  Canonical copy: E:\Created\_shared\Folder-Picker\Folder-Picker.ps1.
#  Tools are single-file builds, so each tool carries its own copy of this block.
# ---------------------------------------------------------------------------
if (-not ('HomeTools.FolderDialog' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
namespace HomeTools {
    [ComImport, Guid("DC1C5A9C-E88A-4dde-A5A1-60F82A20AEF7")] internal class FileOpenDialogCom { }
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IShellItem {
        void BindToHandler(IntPtr pbc, ref Guid bhid, ref Guid riid, out IntPtr ppv);
        void GetParent(out IShellItem ppsi);
        void GetDisplayName(uint sigdnName, [MarshalAs(UnmanagedType.LPWStr)] out string ppszName);
        void GetAttributes(uint sfgaoMask, out uint psfgaoAttribs);
        void Compare(IShellItem psi, uint hint, out int piOrder);
    }
    [ComImport, Guid("42f85136-db7e-439c-85f1-e4075d135fc8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IFileOpenDialog {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint cFileTypes, IntPtr rgFilterSpec);
        void SetFileTypeIndex(uint iFileType);
        void GetFileTypeIndex(out uint piFileType);
        void Advise(IntPtr pfde, out uint pdwCookie);
        void Unadvise(uint dwCookie);
        void SetOptions(uint fos);
        void GetOptions(out uint pfos);
        void SetDefaultFolder(IShellItem psi);
        void SetFolder(IShellItem psi);
        void GetFolder(out IShellItem ppsi);
        void GetCurrentSelection(out IShellItem ppsi);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string pszName);
        void GetFileName([MarshalAs(UnmanagedType.LPWStr)] out string pszName);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string pszTitle);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string pszText);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string pszLabel);
        void GetResult(out IShellItem ppsi);
    }
    public class FolderDialog : IDisposable {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
        private static extern void SHCreateItemFromParsingName(string pszPath, IntPtr pbc, ref Guid riid, out IShellItem ppv);
        [DllImport("user32.dll")] private static extern IntPtr GetActiveWindow();

        public string Description = "";
        public string SelectedPath = "";
        public string InitialDirectory = "";
        public string OkButtonLabel = "";
        public bool ShowNewFolderButton = true;      // kept for FolderBrowserDialog code; the new box always has New folder
        public bool UseDescriptionForTitle = true;
        public bool AutoUpgradeEnabled = true;      // kept for FolderBrowserDialog code; always the new box
        public object RootFolder;                    // kept for FolderBrowserDialog code; not used
        public object Tag;

        public object ShowDialog() { return ShowDialog(null); }

        public object ShowDialog(object owner) {
            IFileOpenDialog dlg = (IFileOpenDialog)new FileOpenDialogCom();
            try {
                uint options;
                dlg.GetOptions(out options);
                dlg.SetOptions(options | 0x20 | 0x40 | 0x800);   // pick folders, file system only, must exist
                if (!string.IsNullOrEmpty(Description)) { dlg.SetTitle(Description.Replace("\r", " ").Replace("\n", " ")); }
                if (!string.IsNullOrEmpty(OkButtonLabel)) { dlg.SetOkButtonLabel(OkButtonLabel); }
                string start = NearestFolder(string.IsNullOrEmpty(SelectedPath) ? InitialDirectory : SelectedPath);
                if (start != null) {
                    try { Guid g = typeof(IShellItem).GUID; IShellItem item; SHCreateItemFromParsingName(start, IntPtr.Zero, ref g, out item); dlg.SetFolder(item); }
                    catch (Exception) { }
                }
                if (dlg.Show(OwnerHandle(owner)) != 0) { return Result("Cancel"); }
                IShellItem result;
                dlg.GetResult(out result);
                string path;
                result.GetDisplayName(0x80058000, out path);   // SIGDN_FILESYSPATH
                SelectedPath = path;
                return Result("OK");
            } finally { Marshal.ReleaseComObject(dlg); }
        }

        public void Reset() { Description = ""; SelectedPath = ""; InitialDirectory = ""; OkButtonLabel = ""; }
        public void Dispose() { }

        private static string NearestFolder(string path) {
            try {
                string p = string.IsNullOrEmpty(path) ? null : path.Trim().Trim('"');
                while (!string.IsNullOrEmpty(p)) {
                    if (Directory.Exists(p)) { return p; }
                    p = Path.GetDirectoryName(p);
                }
            } catch (Exception) { }
            return null;
        }

        private static IntPtr OwnerHandle(object owner) {
            try {
                if (owner is IntPtr) { return (IntPtr)owner; }
                if (owner != null) {
                    PropertyInfo h = owner.GetType().GetProperty("Handle");
                    if (h != null && h.PropertyType == typeof(IntPtr)) { return (IntPtr)h.GetValue(owner, null); }
                    Type helper = FindType("System.Windows.Interop.WindowInteropHelper");   // WPF window
                    if (helper != null) {
                        object w = Activator.CreateInstance(helper, new object[] { owner });
                        return (IntPtr)helper.GetProperty("Handle").GetValue(w, null);
                    }
                }
            } catch (Exception) { }
            return GetActiveWindow();
        }

        private static object Result(string name) {
            Type t = FindType("System.Windows.Forms.DialogResult");
            if (t != null) { return Enum.Parse(t, name); }
            return name;
        }

        private static Type FindType(string fullName) {
            foreach (Assembly a in AppDomain.CurrentDomain.GetAssemblies()) {
                Type t = a.GetType(fullName, false);
                if (t != null) { return t; }
            }
            return null;
        }
    }
}
'@
}


# ---------------------------------------------------------------------------
# Make sure winget is actually available before we build any UI.
# ---------------------------------------------------------------------------
if (-not $script:WingetExe) {
    [System.Windows.MessageBox]::Show(
        "winget was not found on this PC. Install 'App Installer' from the Microsoft Store, then try again.",
        $script:AppName, 'OK', 'Error') | Out-Null
    exit
}

# ---------------------------------------------------------------------------
# Look: the light look (cream, white cards) or a dark version of it. The Theme
# setting picks one when the window opens: Light, Dark or System (follow
# Windows). Every window's XAML and every colour made in code passes through
# Convert-ThemeColour, which swaps each light colour for its dark partner.
# The blue header, the mascot and the bright message badges stay the same.
# ---------------------------------------------------------------------------
$script:DarkColours = @{
    '#FFF7EA' = '#1B1824'; '#FFFFFF' = '#26222F'; '#FBF7F0' = '#221E2B'; '#F3ECDD' = '#2C2838'; '#EADFCB' = '#3B3549'
    '#2B2340' = '#ECE6F7'; '#5E5672' = '#BDB4D0'; '#8A80A0' = '#A69CBE'; '#9D93C0' = '#ACA2CB'; '#EEE8FF' = '#3A3354'
    '#EDE8FF' = '#3A3354'; '#CDEFFF' = '#24465C'; '#CFE0FF' = '#33406B'; '#7BE0A0' = '#2E7D4F'; '#FFE066' = '#7A6414'
    '#FFB4C2' = '#7E3B4A'; '#7FD8FF' = '#2C6A86'
    '#C9CDD8' = '#3E4350'; '#8A90A2' = '#8E95A6'; '#5A6072' = '#A3A9B8'
}
$script:ThemeMode = 'Light'
try {
    if (Test-Path -LiteralPath (Join-Path $env:APPDATA "$($script:AppName)\settings.json")) {
        $t = (Get-Content -LiteralPath (Join-Path $env:APPDATA "$($script:AppName)\settings.json") -Raw -Encoding UTF8 | ConvertFrom-Json).Theme
        if ($t -in 'Light', 'Dark', 'System') { $script:ThemeMode = [string]$t }
    }
} catch { }
function Test-DarkLook([string]$Mode) {
    if ($Mode -eq 'Dark') { return $true }
    if ($Mode -eq 'System') {
        try { return ([int](Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) } catch { return $false }
    }
    return $false
}
$script:IsDark = Test-DarkLook $script:ThemeMode
function Convert-ThemeColour([string]$Text) {
    if (-not $script:IsDark -or -not $Text) { return $Text }
    return [regex]::Replace($Text, '#([0-9A-Fa-f]{2})?([0-9A-Fa-f]{6})\b', {
        param($m)
        $key = '#' + $m.Groups[2].Value.ToUpperInvariant()
        if ($script:DarkColours.ContainsKey($key)) { '#' + $m.Groups[1].Value + $script:DarkColours[$key].Substring(1) } else { $m.Value }
    })
}
function ConvertTo-ThemedXml([xml]$Doc) { return [xml](Convert-ThemeColour $Doc.OuterXml) }
function Set-DarkTitleBar($Win) {
    if (-not $script:IsDark) { return }
    try {
        if (-not ('WingetUpdateManager.Dwm' -as [type])) {
            Add-Type -Namespace 'WingetUpdateManager' -Name 'Dwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);'
        }
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($Win)).Handle
        $v = 1
        if ($hwnd -ne [IntPtr]::Zero) { [void][WingetUpdateManager.Dwm]::DwmSetWindowAttribute($hwnd, 20, [ref]$v, 4) }
    } catch { }
}

# ---------------------------------------------------------------------------
# UI definition
# ---------------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Winget Update Manager" Height="1120" Width="2200" MinWidth="940" MinHeight="660"
        WindowStartupLocation="CenterScreen" Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13"
        Foreground="#2B2340">
    <Window.Resources>
        <!-- Palette, matching the box mascot -->
        <SolidColorBrush x:Key="Ink" Color="#2B2340"/>
        <SolidColorBrush x:Key="SoftInk" Color="#5E5672"/>
        <SolidColorBrush x:Key="Card" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="CardEdge" Color="#EADFCB"/>
        <SolidColorBrush x:Key="Mint" Color="#7BE0A0"/>
        <SolidColorBrush x:Key="Sky" Color="#7FD8FF"/>
        <SolidColorBrush x:Key="Periwinkle" Color="#5B7CFA"/>
        <SolidColorBrush x:Key="Sun" Color="#FFE066"/>
        <SolidColorBrush x:Key="Blush" Color="#FFB4C2"/>
        <SolidColorBrush x:Key="Lilac" Color="#EEE8FF"/>

        <!-- Rounded "pill" buttons. Tag holds an optional Segoe MDL2 Assets icon glyph. -->
        <Style TargetType="Button">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="BorderBrush" Value="#2B2340"/>
            <Setter Property="BorderThickness" Value="1.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Height" Value="34"/>
            <Setter Property="Padding" Value="14,0"/>
            <Setter Property="Margin" Value="0,0,8,8"/>
            <Setter Property="MinWidth" Value="40"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border x:Name="Shadow" CornerRadius="17" Background="#2B2341" Margin="0,3,0,-3" Opacity="0.9"/>
                            <Border x:Name="Face" CornerRadius="17" Background="{TemplateBinding Background}"
                                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}">
                                <Grid>
                                    <Border x:Name="Glow" CornerRadius="16" Background="#FFFFFF" Opacity="0"/>
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"
                                                Margin="{TemplateBinding Padding}">
                                        <TextBlock x:Name="Glyph" Text="{TemplateBinding Tag}" FontFamily="Segoe MDL2 Assets"
                                                   FontSize="14" FontWeight="Normal" VerticalAlignment="Center" Margin="0,1,7,0"/>
                                        <ContentPresenter VerticalAlignment="Center"/>
                                    </StackPanel>
                                </Grid>
                            </Border>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="Tag" Value="{x:Null}">
                                <Setter TargetName="Glyph" Property="Visibility" Value="Collapsed"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Glow" Property="Opacity" Value="0.35"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Face" Property="RenderTransform">
                                    <Setter.Value><TranslateTransform Y="2"/></Setter.Value>
                                </Setter>
                                <Setter TargetName="Shadow" Property="Margin" Value="0,1,0,-1"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.4"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="MintButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#7BE0A0"/>
        </Style>
        <Style x:Key="SkyButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#CDEFFF"/>
        </Style>
        <Style x:Key="SunButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFE066"/>
        </Style>
        <Style x:Key="BlushButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFB4C2"/>
        </Style>
        <Style x:Key="LilacButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#EEE8FF"/>
        </Style>
        <Style x:Key="HeaderButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Margin" Value="8,0,0,0"/>
        </Style>

        <!-- Rounded text boxes for search and filter -->
        <Style x:Key="PillBox" TargetType="TextBox">
            <Setter Property="Height" Value="34"/>
            <Setter Property="Padding" Value="12,0"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="Box" CornerRadius="17" Background="#FFFFFF" BorderBrush="#2B2340" BorderThickness="1.5">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Box" Property="BorderBrush" Value="#5B7CFA"/>
                                <Setter TargetName="Box" Property="BorderThickness" Value="2"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- White rounded cards -->
        <Style x:Key="CardBox" TargetType="Border">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#EADFCB"/>
            <Setter Property="BorderThickness" Value="1.5"/>
            <Setter Property="CornerRadius" Value="16"/>
            <Setter Property="Padding" Value="12,12,4,4"/>
        </Style>
        <Style x:Key="CardTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="FontWeight" Value="Bold"/>
            <Setter Property="Foreground" Value="#8A80A0"/>
            <Setter Property="Margin" Value="2,0,0,6"/>
        </Style>

        <!-- Friendly data grid -->
        <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="#EEE8FF"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="10,8"/>
            <Setter Property="BorderThickness" Value="0"/>
        </Style>
        <Style TargetType="DataGridCell">
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="DataGridCell">
                        <Border Background="{TemplateBinding Background}" Padding="10,0">
                            <ContentPresenter VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="IsSelected" Value="True">
                    <Setter Property="Background" Value="#CFE0FF"/>
                    <Setter Property="Foreground" Value="#2B2340"/>
                </Trigger>
            </Style.Triggers>
        </Style>
        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>
        <!-- Slim rounded scrollbar, as in the Home Launcher: a thin handle with no arrow buttons on a
             clear track. It widens a little while the pointer is over the bar and darkens on hover and drag. -->
        <Style TargetType="ScrollBar">
            <Setter Property="Background" Value="Transparent"/>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Vertical">
                    <Setter Property="Width" Value="12"/>
                    <Setter Property="MinWidth" Value="12"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent">
                                    <Track x:Name="PART_Track" IsDirectionReversed="True">
                                        <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb>
                                                <Thumb.Template>
                                                    <ControlTemplate TargetType="Thumb">
                                                        <Border x:Name="ThumbBar" Width="6" Margin="0,3" CornerRadius="4" HorizontalAlignment="Center" Background="#C9CDD8"/>
                                                        <ControlTemplate.Triggers>
                                                            <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Width" Value="9"/></DataTrigger>
                                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#8A90A2"/></Trigger>
                                                            <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#5A6072"/></Trigger>
                                                        </ControlTemplate.Triggers>
                                                    </ControlTemplate>
                                                </Thumb.Template>
                                            </Thumb>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Height" Value="12"/>
                    <Setter Property="MinHeight" Value="12"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent">
                                    <Track x:Name="PART_Track">
                                        <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageLeftCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb>
                                                <Thumb.Template>
                                                    <ControlTemplate TargetType="Thumb">
                                                        <Border x:Name="ThumbBar" Height="6" Margin="3,0" CornerRadius="4" VerticalAlignment="Center" Background="#C9CDD8"/>
                                                        <ControlTemplate.Triggers>
                                                            <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Height" Value="9"/></DataTrigger>
                                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#8A90A2"/></Trigger>
                                                            <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#5A6072"/></Trigger>
                                                        </ControlTemplate.Triggers>
                                                    </ControlTemplate>
                                                </Thumb.Template>
                                            </Thumb>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageRightCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>
        <!-- The small square where the two scrollbars meet: clear, not light grey. -->
        <Style TargetType="ScrollViewer"><Style.Resources><SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="Transparent"/></Style.Resources></Style>
    </Window.Resources>

    <Grid Margin="16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="232"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <!-- Header -->
        <Border Grid.Row="0" Grid.ColumnSpan="2" CornerRadius="20" Padding="14,8" Margin="0,0,0,14" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Image x:Name="ImgLogo" Grid.Column="0" Width="58" Height="58" Margin="0,0,12,0" VerticalAlignment="Center"
                       RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock x:Name="TxtAppName" Text="Winget Update Manager" FontSize="23" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <TextBlock x:Name="TxtGreeting" Text="Keeping your apps fresh, no terminal needed." FontSize="13" Foreground="#FEFEFE" Margin="1,1,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button x:Name="BtnLook" Content="Look" Tag="&#xE790;" Style="{StaticResource HeaderButton}" ToolTip="Light, dark, or the same as Windows. Used the next time it starts."/>
                    <Button x:Name="BtnHelp" Content="Help" Tag="&#xE897;" Style="{StaticResource HeaderButton}" ToolTip="How Winget Update Manager works (F1)"/>
                    <Button x:Name="BtnAbout" Content="About" Tag="&#xE946;" Style="{StaticResource HeaderButton}"/>
                    <Button x:Name="BtnExit" Content="Exit" Tag="&#xE7E8;" Style="{StaticResource HeaderButton}"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Sidebar with all the actions -->
        <ScrollViewer Grid.Row="1" Grid.Column="0" VerticalScrollBarVisibility="Auto" Margin="0,0,14,0">
            <StackPanel>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="UPDATES" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnCheck" Content="Check for Updates" Tag="&#xE72C;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show packages with an update available"/>
                        <Button x:Name="BtnUpgradeSelected" Content="Upgrade Selected" Tag="&#xE74A;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Upgrade the selected package(s). Ctrl+click or Shift+click to select several."/>
                        <Button x:Name="BtnUpgradeAll" Content="Upgrade All" Tag="&#xE895;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Upgrade everything with an update available (excluded apps are skipped)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="FIND NEW APPS" Style="{StaticResource CardTitle}"/>
                        <Grid Margin="0,0,0,7">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBox x:Name="TxtSearchQuery" Style="{StaticResource PillBox}"
                                     ToolTip="Type a name (e.g. 'notepad++') then press Enter or click Search"/>
                            <Button x:Name="BtnClearSearch" Grid.Column="1" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                                    Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear search (Esc)"/>
                        </Grid>
                        <Button x:Name="BtnSearch" Content="Search" Tag="&#xE721;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"/>
                        <Button x:Name="BtnInstallSelected" Content="Install Selected" Tag="&#xE896;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Install the selected search result(s). Ctrl+click or Shift+click to select several."/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="INSTALLED APPS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnInstalled" Content="Installed Apps" Tag="&#xE71D;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show everything installed on this PC"/>
                        <Button x:Name="BtnUninstallSelected" Content="Uninstall Selected" Tag="&#xE74D;" Style="{StaticResource BlushButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Uninstall the selected app(s)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="PORTABLE APPS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnPortable" Content="Check Portable Apps" Tag="&#xE8B7;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Look through your folder of portable apps (ones that run from a folder, not installed) for newer versions in winget"/>
                        <Button x:Name="BtnPortableMatch" Content="Match Selected..." Tag="&#xE71B;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Pick which winget package the selected app is, or mark it as not in winget"/>
                        <Button x:Name="BtnPortableUpdate" Content="Update Selected" Tag="&#xE896;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Download the new version of the selected app(s) into their folders. Replaced files are kept in _Old versions."/>
                        <Button x:Name="BtnPortableFolder" Content="Choose Folder..." Tag="&#xE8DA;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Pick the folder your portable apps live in (one folder per app)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="LEAVE ALONE" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnExcluded" Content="Excluded Apps" Tag="&#xE8FD;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show apps excluded from Upgrade All (winget pins)"/>
                        <Button x:Name="BtnExcludeSelected" Content="Exclude Selected" Tag="&#xE72E;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Stop Upgrade All (and -UpgradeAll mode) from upgrading the selected app(s)"/>
                        <Button x:Name="BtnRemoveExclusion" Content="Remove Exclusion" Tag="&#xE785;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Let Upgrade All upgrade the selected app(s) again"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,0">
                    <StackPanel>
                        <TextBlock Text="TOOLS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnExport" Content="Export List..." Tag="&#xE74E;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Save a list of installed apps to a file (winget export)"/>
                        <Button x:Name="BtnImport" Content="Import List..." Tag="&#xE8E5;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Install every app in a list saved with Export List (winget import)"/>
                        <Button x:Name="BtnResetSources" Content="Reset Sources" Tag="&#xE777;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Reset winget's sources when searches keep failing"/>
                        <Button x:Name="BtnDiagnose" Content="Diagnose Network" Tag="&#xE9D9;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Check whether winget can reach its servers"/>
                    </StackPanel>
                </Border>
            </StackPanel>
        </ScrollViewer>

        <!-- Main area -->
        <Grid Grid.Row="1" Grid.Column="1">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*" MinHeight="160"/>
                <RowDefinition Height="8"/>
                <RowDefinition x:Name="LogRow" Height="380" MinHeight="120"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <!-- Current view, options, filter -->
            <Grid Grid.Row="0" Margin="0,0,0,10">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" CornerRadius="14" Background="#2B2341" Padding="14,6" Margin="0,0,16,0" VerticalAlignment="Center">
                    <TextBlock x:Name="TxtView" FontWeight="Bold" FontSize="14" Foreground="#FEFEFE" Text="Updates available"/>
                </Border>
                <WrapPanel Grid.Column="1" VerticalAlignment="Center">
                    <CheckBox x:Name="ChkIncludeUnknown" Content="Include unknown versions" Margin="0,3,16,3" IsChecked="True"/>
                    <CheckBox x:Name="ChkSkipStore" Content="Skip Microsoft Store source" Margin="0,3,16,3" IsChecked="True"
                              ToolTip="Only use the winget source, skipping the Microsoft Store (msstore) source"/>
                    <CheckBox x:Name="ChkRemoveDesktopIcons" Content="Tidy up new desktop icons" Margin="0,3,16,3" IsChecked="True"
                              ToolTip="Remove desktop icons that installs and upgrades create"/>
                </WrapPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="&#xE71C;" FontFamily="Segoe MDL2 Assets" FontSize="14" VerticalAlignment="Center" Margin="0,0,8,0" Foreground="#5E5672"/>
                    <TextBox x:Name="TxtFilter" Width="200" Style="{StaticResource PillBox}"
                             ToolTip="Show only rows whose name or Id contains this text. Doesn't affect Upgrade All."/>
                    <Button x:Name="BtnClearFilter" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                            Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear filter"/>
                </StackPanel>
            </Grid>

            <!-- Package list + details pane -->
            <Grid Grid.Row="1">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*" MinWidth="300"/>
                    <ColumnDefinition Width="10"/>
                    <ColumnDefinition Width="320" MinWidth="200"/>
                </Grid.ColumnDefinitions>

                <Border Grid.Column="0" Style="{StaticResource CardBox}" Padding="6">
                    <Grid>
                        <DataGrid x:Name="Grid1" AutoGenerateColumns="False" IsReadOnly="True"
                                  SelectionMode="Extended" SelectionUnit="FullRow"
                                  Background="#FFFFFF" RowBackground="#FFFFFF" AlternatingRowBackground="#FBF7F0"
                                  BorderThickness="0" RowHeight="32" Foreground="#2B2340"
                                  CanUserAddRows="False" CanUserDeleteRows="False" GridLinesVisibility="None"
                                  HeadersVisibility="Column"
                                  ToolTip="Ctrl+click or Shift+click to select several. Double-click for details.">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="2*"/>
                                <DataGridTextColumn Header="Id" Binding="{Binding Id}" Width="2*"/>
                                <DataGridTextColumn Header="Version" Binding="{Binding Version}" Width="1*"/>
                                <DataGridTextColumn Header="Available" Binding="{Binding Available}" Width="1*"/>
                                <DataGridTextColumn Header="Source" Binding="{Binding Source}" Width="1*"/>
                            </DataGrid.Columns>
                        </DataGrid>
                        <StackPanel x:Name="PnlEmpty" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"
                                    IsHitTestVisible="False">
                            <Image x:Name="ImgEmpty" Width="84" Height="84" RenderOptions.BitmapScalingMode="HighQuality"/>
                            <TextBlock x:Name="TxtEmpty" FontSize="15" FontWeight="SemiBold" Foreground="#5E5672"
                                       HorizontalAlignment="Center" TextAlignment="Center" Margin="0,8,0,0"/>
                        </StackPanel>
                    </Grid>
                </Border>

                <GridSplitter Grid.Column="1" Width="10" HorizontalAlignment="Stretch" Background="Transparent"/>

                <Border Grid.Column="2" Style="{StaticResource CardBox}" Padding="14,12,6,4">
                    <DockPanel>
                        <TextBlock DockPanel.Dock="Top" Text="DETAILS" Style="{StaticResource CardTitle}"/>
                        <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
                            <Button x:Name="BtnHomepage" Content="Homepage" Tag="&#xE8A7;" IsEnabled="False"/>
                            <Button x:Name="BtnReleaseNotes" Content="Release Notes" Tag="&#xE8A7;" IsEnabled="False"/>
                        </WrapPanel>
                        <ScrollViewer x:Name="ScrDetails" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,0">
                            <StackPanel x:Name="PnlDetails" Margin="0,0,10,0">
                                <TextBlock x:Name="TxtDetails" TextWrapping="Wrap" Foreground="#5E5672" LineHeight="20"
                                           Text="Pick an app in the list to see who makes it, what it does and where to find out more."/>
                            </StackPanel>
                        </ScrollViewer>
                    </DockPanel>
                </Border>

                <!-- Progress card, shown over the list while winget is working -->
                <Border x:Name="PnlBusy" Grid.ColumnSpan="3" Background="#D9FFF7EA" CornerRadius="16" Visibility="Collapsed">
                    <Border Style="{StaticResource CardBox}" Padding="22,18,22,14" BorderBrush="#2B2340"
                            HorizontalAlignment="Center" VerticalAlignment="Center" Width="460">
                        <StackPanel>
                            <StackPanel Orientation="Horizontal">
                                <!-- A Canvas never clips, and the mascot starts 8 px down so its 6 px hop stays inside the card. -->
                                <Canvas Width="52" Height="60" Margin="0,0,14,0" VerticalAlignment="Center" ClipToBounds="False">
                                    <Image x:Name="ImgBusy" Width="52" Height="52" Canvas.Top="8" RenderOptions.BitmapScalingMode="HighQuality">
                                        <Image.RenderTransform>
                                            <TranslateTransform/>
                                        </Image.RenderTransform>
                                        <Image.Triggers>
                                            <EventTrigger RoutedEvent="FrameworkElement.Loaded">
                                                <BeginStoryboard>
                                                    <Storyboard RepeatBehavior="Forever" AutoReverse="True">
                                                        <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(TranslateTransform.Y)"
                                                                         From="0" To="-6" Duration="0:0:0.6">
                                                            <DoubleAnimation.EasingFunction>
                                                                <SineEase EasingMode="EaseInOut"/>
                                                            </DoubleAnimation.EasingFunction>
                                                        </DoubleAnimation>
                                                    </Storyboard>
                                                </BeginStoryboard>
                                            </EventTrigger>
                                        </Image.Triggers>
                                    </Image>
                                </Canvas>
                                <StackPanel VerticalAlignment="Center" Width="350">
                                    <TextBlock x:Name="TxtBusyTitle" FontSize="16" FontWeight="Bold" TextWrapping="Wrap" Text="Working..."/>
                                    <TextBlock x:Name="TxtBusyDetail" Foreground="#5E5672" Margin="0,3,0,0" TextTrimming="CharacterEllipsis"/>
                                </StackPanel>
                            </StackPanel>
                            <ProgressBar x:Name="BusyBar" Height="14" Margin="0,16,0,10" IsIndeterminate="True"
                                         Foreground="#7BE0A0" Background="#F3ECDD" BorderBrush="#2B2340" BorderThickness="1"/>
                            <Grid>
                                <TextBlock x:Name="TxtBusyTime" Foreground="#8A80A0" VerticalAlignment="Center"/>
                                <Button x:Name="BtnBusyCancel" Content="Cancel" Tag="&#xE711;" Style="{StaticResource SunButton}"
                                        HorizontalAlignment="Right" Margin="0,0,0,4"/>
                            </Grid>
                        </StackPanel>
                    </Border>
                </Border>
            </Grid>

            <GridSplitter Grid.Row="2" Height="8" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                          ResizeDirection="Rows" ResizeBehavior="PreviousAndNext" Background="Transparent"/>

            <!-- Log -->
            <Border Grid.Row="3" CornerRadius="16" Background="#2B2341" Padding="12,8,4,4" BorderBrush="#2B2340" BorderThickness="1.5">
                <DockPanel>
                    <Grid DockPanel.Dock="Top" Margin="2,0,8,6">
                        <TextBlock Text="WHAT'S HAPPENING" FontSize="11" FontWeight="Bold" Foreground="#9D93C0" VerticalAlignment="Center"/>
                        <Button x:Name="BtnSaveLog" Content="Save Log..." Tag="&#xE74E;" Style="{StaticResource LilacButton}"
                                HorizontalAlignment="Right" Height="28" Margin="0" BorderBrush="#EEE8FF"
                                ToolTip="Save this log to a text file"/>
                    </Grid>
                    <TextBox x:Name="TxtLog" FontFamily="Consolas" FontSize="12"
                             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                             IsReadOnly="True" TextWrapping="Wrap" Background="#2B2341" Foreground="#EDE8FE" BorderThickness="0"/>
                </DockPanel>
            </Border>

            <!-- Status, progress and Cancel -->
            <Grid Grid.Row="4" Margin="2,12,0,0">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="TxtStatus" Grid.Column="0" Text="Hi! Getting ready..." FontWeight="SemiBold" Foreground="#5E5672"
                           VerticalAlignment="Center" Margin="0,0,16,0"/>
                <ProgressBar x:Name="Progress" Grid.Column="1" Height="8" IsIndeterminate="False" Visibility="Collapsed"
                             Foreground="#7BE0A0" Background="#EADFCB" BorderThickness="0" VerticalAlignment="Center" Margin="0,0,12,0"/>
                <Button x:Name="BtnCancel" Grid.Column="2" Content="Cancel" Tag="&#xE711;" Style="{StaticResource SunButton}" IsEnabled="False"
                        Margin="0" ToolTip="Stop the current operation and skip anything still queued"/>
            </Grid>
        </Grid>
    </Grid>
</Window>
'@

$xaml = ConvertTo-ThemedXml $xaml
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$window.Add_SourceInitialized({ Set-DarkTitleBar $this })
$window.Title = "$($script:AppName) v$($script:AppVersion)"
$window.FindName('TxtAppName').Text = $script:AppName

# ---------------------------------------------------------------------------
# Window / taskbar icon: assets\Winget-Update-Manager.ico (beside the script in
# a release, one folder up from src\ in the repo). If it can't be loaded the
# window just keeps the default icon - purely cosmetic, so never fatal.
# ---------------------------------------------------------------------------
try {
    if ($script:AssetsDir) {
        $icoPath = Join-Path $script:AssetsDir 'Winget-Update-Manager.ico'
        if (Test-Path -LiteralPath $icoPath) {
            $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icoPath)
        }
    }
} catch {
    # Cosmetic only - keep the default icon.
}

$btnCheck             = $window.FindName('BtnCheck')
$btnUpgradeSelected   = $window.FindName('BtnUpgradeSelected')
$btnUpgradeAll        = $window.FindName('BtnUpgradeAll')
$btnInstalled         = $window.FindName('BtnInstalled')
$btnUninstallSelected = $window.FindName('BtnUninstallSelected')
$btnExcluded          = $window.FindName('BtnExcluded')
$btnExcludeSelected   = $window.FindName('BtnExcludeSelected')
$btnRemoveExclusion   = $window.FindName('BtnRemoveExclusion')
$btnCancel            = $window.FindName('BtnCancel')
$btnAbout             = $window.FindName('BtnAbout')
$btnLook              = $window.FindName('BtnLook')
$btnHelp              = $window.FindName('BtnHelp')
$btnExit              = $window.FindName('BtnExit')
$txtSearchQuery       = $window.FindName('TxtSearchQuery')
$btnClearSearch       = $window.FindName('BtnClearSearch')
$btnSearch            = $window.FindName('BtnSearch')
$btnInstallSelected   = $window.FindName('BtnInstallSelected')
$btnExport            = $window.FindName('BtnExport')
$btnImport            = $window.FindName('BtnImport')
$btnSaveLog           = $window.FindName('BtnSaveLog')
$btnResetSources      = $window.FindName('BtnResetSources')
$btnDiagnose          = $window.FindName('BtnDiagnose')
$btnPortable          = $window.FindName('BtnPortable')
$btnPortableMatch     = $window.FindName('BtnPortableMatch')
$btnPortableUpdate    = $window.FindName('BtnPortableUpdate')
$btnPortableFolder    = $window.FindName('BtnPortableFolder')
$txtView              = $window.FindName('TxtView')
$chkIncludeUnknown    = $window.FindName('ChkIncludeUnknown')
$chkSkipStore         = $window.FindName('ChkSkipStore')
$chkRemoveDesktopIcons = $window.FindName('ChkRemoveDesktopIcons')
$txtFilter            = $window.FindName('TxtFilter')
$btnClearFilter       = $window.FindName('BtnClearFilter')
$dataGrid             = $window.FindName('Grid1')
$btnHomepage          = $window.FindName('BtnHomepage')
$btnReleaseNotes      = $window.FindName('BtnReleaseNotes')
$pnlDetails           = $window.FindName('PnlDetails')
$scrDetails           = $window.FindName('ScrDetails')
$txtLog               = $window.FindName('TxtLog')
$txtStatus            = $window.FindName('TxtStatus')
$progress             = $window.FindName('Progress')
$logRow               = $window.FindName('LogRow')
$imgLogo              = $window.FindName('ImgLogo')
$txtGreeting          = $window.FindName('TxtGreeting')
$pnlEmpty             = $window.FindName('PnlEmpty')
$imgEmpty             = $window.FindName('ImgEmpty')
$txtEmpty             = $window.FindName('TxtEmpty')
$pnlBusy              = $window.FindName('PnlBusy')
$imgBusy              = $window.FindName('ImgBusy')
$txtBusyTitle         = $window.FindName('TxtBusyTitle')
$txtBusyDetail        = $window.FindName('TxtBusyDetail')
$busyBar              = $window.FindName('BusyBar')
$txtBusyTime          = $window.FindName('TxtBusyTime')
$btnBusyCancel        = $window.FindName('BtnBusyCancel')
$script:busyStart     = $null
$script:listSource    = ''
$script:HomepageUrl   = $null
$script:ReleaseNotesUrl = $null
$script:JustUpgraded  = @()
$script:diagTemp      = $null

# ---------------------------------------------------------------------------
# The box mascot, embedded so the header and empty-list picture work even
# without any image files next to the script.
# ---------------------------------------------------------------------------
$script:MascotPng = @'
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
'@

try {
    $bytes  = [Convert]::FromBase64String(($script:MascotPng -replace '\s', ''))
    $stream = New-Object System.IO.MemoryStream(,$bytes)
    $mascot = New-Object System.Windows.Media.Imaging.BitmapImage
    $mascot.BeginInit()
    $mascot.CacheOption  = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $mascot.StreamSource = $stream
    $mascot.EndInit()
    $mascot.Freeze()
    $imgLogo.Source  = $mascot
    $imgEmpty.Source = $mascot
    $imgBusy.Source  = $mascot
} catch {
    # Cosmetic only.
    $imgLogo.Visibility = 'Collapsed'
}

# A little hello that depends on the time of day.
$hour = (Get-Date).Hour
$txtGreeting.Text = if ($hour -lt 12) { 'Good morning! Let''s keep your apps fresh - no terminal needed.' }
                    elseif ($hour -lt 18) { 'Good afternoon! Let''s keep your apps fresh - no terminal needed.' }
                    else { 'Good evening! Let''s keep your apps fresh - no terminal needed.' }

# ---------------------------------------------------------------------------
# State shared between the UI thread and the poll timer
# ---------------------------------------------------------------------------
$script:proc            = $null
$script:tempOut         = $null
$script:tempErr         = $null
$script:lastOutLength   = 0
$script:lastErrLength   = 0
$script:mode            = $null
$script:busy            = $false
$script:streamToLog     = $true
$script:cancelRequested = $false
$script:preShortcuts    = $null
$script:relatedNames    = $null
$script:desktopWatchBefore       = $null
$script:desktopWatchRelatedNames = $null
$script:desktopWatchTicksLeft    = 0
$script:lastUpdateRows  = @()
$script:filterText      = ''
$script:detailsItem     = $null

# What the grid is currently showing:
#   'updates'   installed packages with an upgrade available
#   'search'    search results (may not be installed)
#   'installed' everything installed
#   'pins'      packages excluded from Upgrade All (winget pins)
# The action buttons are enabled to match.
$script:gridMode = 'updates'
$script:gridRows = @()

# Multi-package queue for the "Selected" buttons. Packages are processed one at a
# time (one winget process each) so every package gets its own clearly separated
# log section and its own result in the summary.
$script:queue            = New-Object System.Collections.Generic.List[object]
$script:queueAction      = $null    # install / upgrade / uninstall / pin / unpin
$script:queueOriginView  = $null    # which view to refresh afterwards
$script:queueTotal       = 0
$script:queueResults     = New-Object System.Collections.Generic.List[object]
$script:currentQueueItem = $null

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(400)

# Details pane: looked up automatically when an app is selected. A short pause after
# each selection change means arrowing down the list doesn't start a winget run for
# every row passed; lookups run in the background (separate from the main winget
# job, so the list stays usable) and results are kept for the rest of the session.
$script:detailsProc       = $null
$script:detailsOut        = $null
$script:detailsErr        = $null
$script:detailsKey        = $null
$script:detailsLookupItem = $null
$script:detailsStarted    = $null
$script:detailsCache      = @{}
$detailsDelayTimer = New-Object System.Windows.Threading.DispatcherTimer
$detailsDelayTimer.Interval = [TimeSpan]::FromMilliseconds(350)
$detailsPollTimer = New-Object System.Windows.Threading.DispatcherTimer
$detailsPollTimer.Interval = [TimeSpan]::FromMilliseconds(250)

# Some installers/updaters (Chrome, Edge, Zoom, Adobe products, etc.) create or
# refresh their desktop shortcut via a separate background process *after* winget's
# own process has already exited, so a single before/after check right when winget
# finishes can miss it. This timer keeps re-checking for a short grace period.
$desktopWatchTimer = New-Object System.Windows.Threading.DispatcherTimer
$desktopWatchTimer.Interval = [TimeSpan]::FromSeconds(2)

# ---------------------------------------------------------------------------
# Remembered settings (checkboxes, window size/position, log pane height)
# ---------------------------------------------------------------------------
$script:settingsPath = Join-Path $env:APPDATA "$($script:AppName)\settings.json"

# Earlier builds kept their settings in %APPDATA%\WingetUpdateManager. Carry them over
# once, so window size and checkbox choices survive the move to the house-style folder.
try {
    $oldSettings = Join-Path $env:APPDATA 'WingetUpdateManager\settings.json'
    if (-not (Test-Path -LiteralPath $script:settingsPath) -and (Test-Path -LiteralPath $oldSettings)) {
        New-Item -ItemType Directory -Path (Split-Path -Parent $script:settingsPath) -Force | Out-Null
        Copy-Item -LiteralPath $oldSettings -Destination $script:settingsPath -ErrorAction Stop
    }
} catch {
    # Not fatal - the app just starts with its defaults.
}

# Bump when the default layout changes, so sizes saved with an older layout are
# ignored once instead of squashing the new one (e.g. a short window saved before
# the log pane was made taller).
$script:layoutVersion = 5

function Import-AppSetting {
    try {
        if (-not (Test-Path -LiteralPath $script:settingsPath)) { return }
        $s = Get-Content -LiteralPath $script:settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { return }
    if (-not $s) { return }

    if ($null -ne $s.IncludeUnknown)     { $chkIncludeUnknown.IsChecked     = [bool]$s.IncludeUnknown }
    if ($null -ne $s.SkipStore)          { $chkSkipStore.IsChecked          = [bool]$s.SkipStore }
    if ($null -ne $s.RemoveDesktopIcons) { $chkRemoveDesktopIcons.IsChecked = [bool]$s.RemoveDesktopIcons }
    if ($s.PortableFolder) { $script:PortableFolder = [string]$s.PortableFolder; Update-PortableFolderTip }

    try {
        $sameLayout = ($s.LayoutVersion -eq $script:layoutVersion)
        if ($sameLayout -and $s.Width -ge $window.MinWidth -and $s.Height -ge $window.MinHeight) {
            $window.Width  = [double]$s.Width
            $window.Height = [double]$s.Height
        }
        if ($sameLayout -and $s.LogHeight -ge $logRow.MinHeight) {
            $logRow.Height = New-Object System.Windows.GridLength([double]$s.LogHeight)
        }
        # Only restore the position if it's still on a screen (e.g. not on a monitor
        # that has since been unplugged).
        $vsLeft = [System.Windows.SystemParameters]::VirtualScreenLeft
        $vsTop  = [System.Windows.SystemParameters]::VirtualScreenTop
        $vsW    = [System.Windows.SystemParameters]::VirtualScreenWidth
        $vsH    = [System.Windows.SystemParameters]::VirtualScreenHeight
        if ($null -ne $s.Left -and $null -ne $s.Top -and
            $s.Left -ge $vsLeft -and $s.Left -le ($vsLeft + $vsW - 200) -and
            $s.Top  -ge $vsTop  -and $s.Top  -le ($vsTop + $vsH - 100)) {
            $window.WindowStartupLocation = 'Manual'
            $window.Left = [double]$s.Left
            $window.Top  = [double]$s.Top
        }
        if ($s.Maximized) { $window.WindowState = 'Maximized' }
    } catch { }
}

function Limit-WindowToScreen {
    # The default height suits a 1080p screen; on a smaller screen (or with a large
    # taskbar or display scaling) shrink the window, and the log pane with it, so
    # nothing ends up off the bottom of the screen.
    try {
        $workArea = [System.Windows.SystemParameters]::WorkArea
        if ($window.Height -gt $workArea.Height) {
            $shrinkBy = $window.Height - $workArea.Height
            $window.Height = [math]::Max($window.MinHeight, $workArea.Height)
            if ($window.WindowStartupLocation -eq 'Manual') { $window.Top = $workArea.Top }
            if ($logRow.Height.IsAbsolute) {
                $newLog = [math]::Max($logRow.MinHeight, $logRow.Height.Value - ($shrinkBy / 2))
                $logRow.Height = New-Object System.Windows.GridLength($newLog)
            }
        }
        if ($window.Width -gt $workArea.Width) {
            $window.Width = [math]::Max($window.MinWidth, $workArea.Width)
            if ($window.WindowStartupLocation -eq 'Manual') { $window.Left = $workArea.Left }
        }
    } catch { }
}

function Export-AppSetting {
    try {
        $bounds = if ($window.WindowState -eq 'Normal') {
            New-Object System.Windows.Rect($window.Left, $window.Top, $window.Width, $window.Height)
        } else { $window.RestoreBounds }

        $s = [ordered]@{
            IncludeUnknown     = [bool]$chkIncludeUnknown.IsChecked
            SkipStore          = [bool]$chkSkipStore.IsChecked
            RemoveDesktopIcons = [bool]$chkRemoveDesktopIcons.IsChecked
            Maximized          = ($window.WindowState -eq 'Maximized')
            LayoutVersion      = $script:layoutVersion
            Theme              = $script:ThemeMode
            LogHeight          = [math]::Round($logRow.ActualHeight)
            PortableFolder     = [string]$script:PortableFolder
        }
        if (-not $bounds.IsEmpty) {
            $s.Left = [math]::Round($bounds.Left); $s.Top = [math]::Round($bounds.Top)
            $s.Width = [math]::Round($bounds.Width); $s.Height = [math]::Round($bounds.Height)
        }
        $folder = Split-Path -Parent $script:settingsPath
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        ($s | ConvertTo-Json) | Set-Content -LiteralPath $script:settingsPath -Encoding UTF8
    } catch { }
}

# ---------------------------------------------------------------------------
# UI helpers
# ---------------------------------------------------------------------------
function Get-ViewName {
    switch ($script:gridMode) {
        'updates'   { 'Updates available' }
        'search'    { 'Search results' }
        'installed' { 'Installed apps' }
        'pins'      { 'Excluded apps' }
        'portable'  { 'Portable apps' }
        default     { '' }
    }
}

function Get-GridView {
    if ($null -eq $dataGrid.ItemsSource) { return $null }
    # The unary comma matters: a collection view is itself enumerable, so without it
    # PowerShell "unrolls" it on return and the caller gets the rows instead of the
    # view (and then can't set .Filter on it).
    return ,([System.Windows.Data.CollectionViewSource]::GetDefaultView($dataGrid.ItemsSource))
}

function Update-ViewLabel {
    $total = $script:gridRows.Count
    $label = "$(Get-ViewName) ($total)"
    if ($script:filterText) {
        $view = Get-GridView
        $shown = 0
        if ($view) { foreach ($row in $view) { $shown++ } }
        $label = "$(Get-ViewName) ($shown of $total shown)"
    }
    $txtView.Text = $label
}

function Update-GridFilter {
    $view = Get-GridView
    if ($view) {
        if ([string]::IsNullOrWhiteSpace($script:filterText)) {
            $view.Filter = $null
        } else {
            $view.Filter = [Predicate[object]]{
                param($row)
                $t = $script:filterText
                return ([string]$row.Name).IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                       ([string]$row.Id).IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -ge 0
            }
        }
    }
    Update-ViewLabel
}

function Set-GridItem {
    param([object[]]$Rows, [string]$Mode, [switch]$Failed)
    $script:gridMode = $Mode
    # @() guards against PowerShell unwrapping a single-item result into a bare object -
    # DataGrid.ItemsSource requires an IEnumerable and throws if handed a lone PSCustomObject.
    $script:gridRows = @($Rows)
    Set-GridColumn -Mode $Mode
    $dataGrid.ItemsSource = $script:gridRows
    Update-GridFilter
    Update-ActionButton

    # A friendly message instead of an empty white box.
    if ($script:gridRows.Count -eq 0 -and $Failed) {
        $txtEmpty.Text = "winget couldn't fetch this list.`nSee the log below, or try Reset Sources or Diagnose Network."
        $pnlEmpty.Visibility = 'Visible'
    } elseif ($script:gridRows.Count -eq 0) {
        $txtEmpty.Text = switch ($Mode) {
            'updates'   { "You're all up to date. Nice!`nNothing needs updating right now." }
            'search'    { "Couldn't find anything with that name.`nTry a shorter or different search." }
            'installed' { "No installed apps were found." }
            'pins'      { "No apps are excluded.`nUpgrade All will update everything." }
            'portable'  { "No apps found in $($script:PortableFolder).`nEach portable app needs its own folder in there." }
            default     { 'Nothing to show.' }
        }
        $pnlEmpty.Visibility = 'Visible'
    } else {
        $pnlEmpty.Visibility = 'Collapsed'
    }
}

function Set-GridColumn {
    # The portable apps list shows "Your version", "Latest" and a Status column; every
    # other list shows winget's own Version, Available and Source.
    param([string]$Mode)
    $portable = $Mode -eq 'portable'
    $dataGrid.Columns[2].Header = if ($portable) { 'Your version' } else { 'Version' }
    $dataGrid.Columns[3].Header = if ($portable) { 'Latest' } else { 'Available' }
    $dataGrid.Columns[4].Header = if ($portable) { 'Status' } else { 'Source' }
    # The updates list shows "Updates itself" there for apps winget can't update.
    $bindTo = if ($portable) { 'Status' } elseif ($Mode -eq 'updates') { 'SourceLabel' } else { 'Source' }
    $dataGrid.Columns[4].Binding = New-Object System.Windows.Data.Binding($bindTo)
    $dataGrid.Columns[4].Width = New-Object System.Windows.Controls.DataGridLength($(if ($portable) { 1.6 } else { 1 }), 'Star')
}

function Update-ActionButton {
    # Shows how many packages are selected on the "Selected" buttons, and only enables
    # the ones that fit what the grid is showing right now.
    $count  = $dataGrid.SelectedItems.Count
    $suffix = if ($count -gt 1) { " ($count)" } else { '' }
    $idle   = -not $script:busy
    $mode   = $script:gridMode

    $btnUpgradeSelected.Content   = "Upgrade Selected$suffix"
    $btnInstallSelected.Content   = "Install Selected$suffix"
    $btnUninstallSelected.Content = "Uninstall Selected$suffix"
    $btnExcludeSelected.Content   = "Exclude Selected$suffix"
    $btnRemoveExclusion.Content   = "Remove Exclusion$suffix"
    $btnPortableUpdate.Content    = "Update Selected$suffix"

    $btnUpgradeSelected.IsEnabled   = $idle -and $mode -eq 'updates'
    $btnInstallSelected.IsEnabled   = $idle -and $mode -eq 'search'
    $btnUninstallSelected.IsEnabled = $idle -and $mode -eq 'installed'
    $btnExcludeSelected.IsEnabled   = $idle -and $mode -in @('updates', 'installed')
    $btnRemoveExclusion.IsEnabled   = $idle -and $mode -eq 'pins'
    $btnPortableMatch.IsEnabled     = $idle -and $mode -eq 'portable' -and $count -eq 1
    $btnPortableUpdate.IsEnabled    = $idle -and $mode -eq 'portable'
}

function Set-UiBusy {
    param([bool]$Busy, [string]$Status)
    $script:busy = $Busy
    foreach ($control in @($btnCheck, $btnUpgradeAll, $btnInstalled, $btnExcluded, $btnSearch, $txtSearchQuery, $btnClearSearch,
                           $btnExport, $btnImport, $btnResetSources, $btnDiagnose, $btnPortable, $btnPortableFolder, $dataGrid)) {
        $control.IsEnabled = -not $Busy
    }
    $btnCancel.IsEnabled      = $Busy
    $btnBusyCancel.IsEnabled  = $Busy
    $progress.Visibility      = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $progress.IsIndeterminate = $Busy

    # The progress card over the list.
    if ($Busy) {
        if ($pnlBusy.Visibility -ne 'Visible') {
            $script:busyStart = Get-Date
            $txtBusyTime.Text = ''
        }
        $pnlBusy.Visibility = 'Visible'
    } else {
        $pnlBusy.Visibility = 'Collapsed'
    }

    Update-ActionButton
    if ($Status) { $txtStatus.Text = $Status }
}

function Update-BusyCard {
    param([string]$Title, [string]$Detail, $Percent = $null)
    if ($Title) { $txtBusyTitle.Text = $Title }
    $txtBusyDetail.Text       = $Detail
    $txtBusyDetail.Visibility = if ($Detail) { 'Visible' } else { 'Collapsed' }
    if ($null -eq $Percent) {
        $busyBar.IsIndeterminate = $true
    } else {
        $busyBar.IsIndeterminate = $false
        $busyBar.Value = [math]::Max(0, [math]::Min(100, [double]$Percent))
    }
}

function Start-DesktopWatch {
    param([string[]]$Before, [string[]]$RelatedNames)

    if (-not $Before) { return }

    $script:reportedSkips.Clear()
    # Immediate check in case the shortcut was created synchronously, before we
    # start polling for the delayed/background case.
    Remove-NewDesktopShortcut -Before $Before -RelatedNames $RelatedNames

    $script:desktopWatchBefore       = $Before
    $script:desktopWatchRelatedNames = $RelatedNames
    $script:desktopWatchTicksLeft    = 10   # 10 x 2s = 20s grace period
    $desktopWatchTimer.Start()
}

function Start-WingetOperation {
    param(
        [string]$FilePath = $script:WingetExe,
        [string]$Arguments,
        [string]$Mode,
        [string]$StatusText,
        [string]$LogPrefix,
        # Follow-on operations (the list refresh after an upgrade, each package in a
        # multi-package queue, etc.) keep the existing log instead of wiping it, so the
        # output of what just ran - and any desktop icon cleanup - is still visible.
        [switch]$KeepLog,
        # For lookups whose output goes somewhere else (the Details pane), so the log
        # pane isn't cluttered with it.
        [switch]$NoLogStream,
        # Shown on the progress card: a line under the title (e.g. "Package 2 of 5")
        # and how full the bar is (0-100). No percentage = a moving "working" bar.
        [string]$ProgressDetail = '',
        $ProgressPercent = $null
    )

    $script:mode            = $Mode
    $script:streamToLog     = -not $NoLogStream
    $script:cancelRequested = $false
    $script:tempOut         = [System.IO.Path]::GetTempFileName()
    $script:tempErr         = [System.IO.Path]::GetTempFileName()
    $script:lastOutLength   = 0
    $script:lastErrLength   = 0

    if (-not $NoLogStream) {
        if (-not $KeepLog) { $txtLog.Clear() }
        if ($LogPrefix) { Write-AppLog "$LogPrefix`r`n`r`n" } else { Write-AppLog "> winget $Arguments`r`n`r`n" }
    }
    Set-UiBusy -Busy $true -Status $StatusText
    Update-BusyCard -Title $StatusText -Detail $ProgressDetail -Percent $ProgressPercent

    $workDir = if ($FilePath -eq $script:WingetExe) { Split-Path -Parent $script:WingetExe } else { $null }
    $script:proc = Start-HiddenProcess -FilePath $FilePath -Arguments $Arguments `
        -OutFile $script:tempOut -ErrFile $script:tempErr -WorkingDirectory $workDir

    $timer.Start()
}

function Get-SourceArg {
    # Scoping to the default "winget" source skips msstore entirely, which avoids
    # its recurring source-agreement / region-reporting prompt on machines where
    # it has never been interactively accepted.
    if ($chkSkipStore.IsChecked) { return '--source winget' } else { return '' }
}

function Get-ListSource {
    # When a list is fetched with "--source winget", winget leaves the Source column out
    # of its table (every row is from the same source), so the parsed rows come back with
    # an empty Source. Remember which source was asked for so it can be filled back in.
    if ($chkSkipStore.IsChecked) { return 'winget' } else { return '' }
}

function Set-MissingSource {
    param([object[]]$Rows, [string]$Source)
    if (-not $Source) { return }
    foreach ($r in $Rows) { if (-not $r.Source) { $r.Source = $Source } }
}

function Start-UpdateCheck {
    param([switch]$KeepLog)
    $extra = if ($chkIncludeUnknown.IsChecked) { '--include-unknown' } else { '' }
    $src   = Get-SourceArg
    $script:listSource = Get-ListSource
    # --disable-interactivity turns off winget's console-only behaviour (progress bars,
    # width detection, etc). Without it, winget run with redirected output (as we do here,
    # so the log pane can show it) can misbehave in ways that don't show up when you run
    # the same command directly in a normal terminal window.
    Start-WingetOperation -Arguments "upgrade $extra $src --accept-source-agreements --disable-interactivity" `
        -Mode 'check' -StatusText 'Looking for updates...' -KeepLog:$KeepLog
}

function Start-ListInstalled {
    param([switch]$KeepLog)
    # No --source here on purpose: that would hide everything winget can't match to a
    # source (most non-winget installs), and the point of this view is to see - and be
    # able to uninstall - everything.
    Start-WingetOperation -Arguments 'list --accept-source-agreements --disable-interactivity' `
        -Mode 'installed' -StatusText 'Listing installed apps...' -KeepLog:$KeepLog
}

function Start-PinList {
    param([switch]$KeepLog)
    Start-WingetOperation -Arguments 'pin list --accept-source-agreements --disable-interactivity' `
        -Mode 'pins' -StatusText 'Listing excluded apps...' -KeepLog:$KeepLog
}

function Start-SearchSoftware {
    param([string]$Query)

    if ([string]::IsNullOrWhiteSpace($Query)) {
        [void](Show-FriendlyDialog -Kind Info -Title 'What shall we look for?' -YesText 'Got it' `
            -Message "Type the name of an app in the search box first - for example notepad++, vlc or 7-zip.")
        return
    }

    $src      = Get-SourceArg
    $script:listSource = Get-ListSource
    # The query ends up inside quotes on a cmd.exe line, so drop the two characters that
    # could break out of them (") or expand an environment variable (%).
    $escaped  = ($Query -replace '["%]', '').Trim()
    if (-not $escaped) { return }
    Start-WingetOperation -Arguments "search `"$escaped`" $src --accept-source-agreements --disable-interactivity" `
        -Mode 'search' -StatusText "Searching for '$escaped'..."
}

function Start-SourceUpdate {
    param([switch]$KeepLog)
    # --verbose-logs makes winget write extra diagnostic detail to its log file
    # (%LOCALAPPDATA%\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir)
    # in case the console output here isn't enough to see why a source failed.
    Start-WingetOperation -Arguments 'source update --verbose-logs --disable-interactivity' `
        -Mode 'sourceUpdate' -StatusText 'Updating winget sources...' -KeepLog:$KeepLog
}

function Start-NetworkDiagnostic {
    # Checks the things that stop winget reaching its sources, without needing a
    # separate terminal: a proxy set up for browsers (WinINet) but not for winget
    # (WinHTTP); DNS, firewall and TLS problems; SSL inspection by a web filter
    # (spotted by a non-Microsoft certificate issuer); and whether winget's real
    # source file can be fetched. Each check prints OK / PROBLEM, then a summary.
    # Note: a 404 from a bare server address is normal and counts as "reached".
    $diagScript = @'
$problems = New-Object System.Collections.Generic.List[string]
function Write-Check([string]$Status, [string]$Text) { Write-Output ("  [{0}] {1}" -f $Status, $Text) }

Write-Output "=== winget ==="
try {
    $ver = (winget --version 2>$null | Select-Object -First 1)
    Write-Check 'OK' "winget version $ver"
} catch {
    Write-Check 'PROBLEM' "winget didn't run: $($_.Exception.Message)"
    $problems.Add('winget itself did not run')
}
Write-Output ""
Write-Output "Configured sources:"
try { winget source list --disable-interactivity 2>&1 | ForEach-Object { "  $_" } } catch { }

Write-Output ""
Write-Output "=== Proxy settings ==="
$winhttp = (netsh winhttp show proxy) -join ' '
$winhttpDirect = $winhttp -match 'Direct access'
$inet = $null
try { $inet = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop } catch { }
$inetProxy = ($inet -and $inet.ProxyEnable -eq 1 -and $inet.ProxyServer)
$inetPac   = ($inet -and $inet.AutoConfigURL)

if ($winhttpDirect) { Write-Check 'OK' 'WinHTTP (used by winget): direct access, no proxy' }
else { Write-Check 'INFO' "WinHTTP (used by winget): $(($winhttp -replace '\s+', ' ').Trim())" }
if ($inetProxy)    { Write-Check 'INFO' "Browser (WinINet) proxy: $($inet.ProxyServer)" }
elseif ($inetPac)  { Write-Check 'INFO' "Browser (WinINet) proxy script: $($inet.AutoConfigURL)" }
else               { Write-Check 'OK' 'Browser (WinINet): no proxy' }
if ($winhttpDirect -and ($inetProxy -or $inetPac)) {
    Write-Check 'PROBLEM' 'Browsers use a proxy but winget (WinHTTP) does not. Fix, from an elevated prompt: netsh winhttp import proxy source=ie'
    $problems.Add('proxy mismatch between browsers and winget')
}

# Real endpoints winget uses. Any HTTP answer (even 404 on a bare address) means the
# server was reached; only DNS/connection/TLS failures, timeouts and 407s are problems.
$checks = @(
    @{ Name = 'winget source (cdn.winget.microsoft.com)'; Host = 'cdn.winget.microsoft.com'; Url = 'https://cdn.winget.microsoft.com/cache/source.msix'; ExpectFile = $true },
    @{ Name = 'Microsoft Store source (storeedgefd.dsx.mp.microsoft.com)'; Host = 'storeedgefd.dsx.mp.microsoft.com'; Url = 'https://storeedgefd.dsx.mp.microsoft.com/v9.0'; ExpectFile = $false }
)

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }

foreach ($c in $checks) {
    Write-Output ""
    Write-Output "=== $($c.Name) ==="

    # DNS
    $ips = @()
    try { $ips = @([Net.Dns]::GetHostAddresses($c.Host) | ForEach-Object { $_.IPAddressToString }) } catch { }
    if ($ips.Count -eq 0) {
        Write-Check 'PROBLEM' "DNS: $($c.Host) could not be resolved"
        $problems.Add("$($c.Host) does not resolve (DNS)")
        continue
    }
    Write-Check 'OK' "DNS: $($ips[0])"

    # TCP
    $tcpOk = $false
    try {
        $client = New-Object Net.Sockets.TcpClient
        $tcpOk = $client.ConnectAsync($c.Host, 443).Wait(8000) -and $client.Connected
        $client.Close()
    } catch { }
    if (-not $tcpOk) {
        Write-Check 'PROBLEM' 'TCP 443: no connection (firewall block or no internet)'
        $problems.Add("$($c.Host) port 443 blocked")
        continue
    }
    Write-Check 'OK' 'TCP 443: connected'

    # TLS certificate - a non-Microsoft issuer means something (e.g. a web filter) is
    # decrypting and re-signing the traffic, which can corrupt winget's source download.
    try {
        $tcp = New-Object Net.Sockets.TcpClient($c.Host, 443)
        $ssl = New-Object Net.Security.SslStream($tcp.GetStream(), $false, ({ $true }))
        $ssl.AuthenticateAsClient($c.Host)
        $cert = New-Object Security.Cryptography.X509Certificates.X509Certificate2($ssl.RemoteCertificate)
        $issuer = $cert.Issuer
        $ssl.Dispose(); $tcp.Close()
        if ($issuer -match 'Microsoft|DigiCert') {
            Write-Check 'OK' "Certificate issued by: $issuer"
        } else {
            Write-Check 'PROBLEM' "Certificate issued by: $issuer - not Microsoft. Looks like SSL inspection by a web filter; ask for this domain to be excluded from inspection."
            $problems.Add("SSL inspection on $($c.Host)")
        }
    } catch {
        Write-Check 'PROBLEM' "TLS handshake failed: $($_.Exception.Message)"
        $problems.Add("TLS failure to $($c.Host)")
    }

    # HTTPS
    try {
        $resp = Invoke-WebRequest -Uri $c.Url -Method Head -UseBasicParsing -TimeoutSec 15
        $type = [string]$resp.Headers['Content-Type']
        if ($c.ExpectFile -and $type -match 'html') {
            Write-Check 'PROBLEM' "HTTPS: got a web page ($type) instead of the source file - probably a filter's block page"
            $problems.Add("block page instead of $($c.Url)")
        } else {
            $size = $resp.Headers['Content-Length']
            $extra = if ($c.ExpectFile -and $size) { " ($([math]::Round([double]$size / 1MB, 1)) MB source file)" } else { '' }
            Write-Check 'OK' "HTTPS: $($resp.StatusCode)$extra"
        }
    } catch {
        $code = $null
        try { $code = [int]$_.Exception.Response.StatusCode } catch { }
        if ($code -eq 407) {
            Write-Check 'PROBLEM' 'HTTPS: 407 - the proxy wants a login, which winget cannot provide'
            $problems.Add("proxy authentication required for $($c.Host)")
        } elseif ($code -and -not $c.ExpectFile) {
            # The server answered; there's just no page at this address. That's normal.
            Write-Check 'OK' "HTTPS: server reached (HTTP $code is normal for this address)"
        } elseif ($code) {
            Write-Check 'PROBLEM' "HTTPS: HTTP $code fetching $($c.Url)"
            $problems.Add("HTTP $code from $($c.Url)")
        } else {
            Write-Check 'PROBLEM' "HTTPS: $($_.Exception.Message)"
            $problems.Add("HTTPS failure to $($c.Host)")
        }
    }
}

Write-Output ""
Write-Output "=== Result ==="
if ($problems.Count -eq 0) {
    Write-Output "  No problems found. winget can reach its sources normally."
} else {
    Write-Output "  $($problems.Count) problem(s) found:"
    foreach ($p in $problems) { Write-Output "    - $p" }
    Write-Output ""
    Write-Output "  If searches still fail after fixing these, try Reset Sources."
}
'@

    # Written to a temp file rather than passed as -EncodedCommand, which would be too
    # long for the cmd.exe line used to start it hidden.
    $script:diagTemp = Join-Path ([System.IO.Path]::GetTempPath()) "winget-update-manager-diagnose-$PID.ps1"
    [System.IO.File]::WriteAllText($script:diagTemp, $diagScript, (New-Object System.Text.UTF8Encoding($true)))

    Start-WingetOperation -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -Arguments "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$($script:diagTemp)`"" `
        -Mode 'diagnose' -StatusText 'Running network diagnostics...' `
        -LogPrefix '> Running network diagnostics...'
}

# ---------------------------------------------------------------------------
# Details pane
# ---------------------------------------------------------------------------
function Set-DetailLink {
    param([string]$Homepage, [string]$ReleaseNotes)
    # Kept in variables, not the buttons' Tag - Tag holds each button's icon.
    $script:HomepageUrl        = $Homepage
    $script:ReleaseNotesUrl    = $ReleaseNotes
    $btnHomepage.IsEnabled     = [bool]$Homepage
    $btnReleaseNotes.IsEnabled = [bool]$ReleaseNotes
}

function Show-PackageDetail {
    # Fills the Details pane for whatever is selected in the list.
    $detailsDelayTimer.Stop()
    $selected = @($dataGrid.SelectedItems)

    if ($selected.Count -ne 1) {
        Stop-DetailLookup
        $script:detailsItem = $null
        Set-DetailLink
        if ($selected.Count -eq 0) {
            Show-DetailsMessage -Message 'Pick an app in the list to see who makes it, what it does and where to find out more.'
        } else {
            $names = ($selected | Select-Object -First 8 | ForEach-Object { ([string][char]0x2022) + '  ' + $_.Name }) -join "`r`n"
            if ($selected.Count -gt 8) { $names += "`r`n...and $($selected.Count - 8) more" }
            Show-DetailsMessage -Title "$($selected.Count) apps selected" `
                -Message "Select just one app to see its details.`r`n`r`n$names"
        }
        return
    }

    $item = $selected[0]
    if ($item -eq $script:detailsItem) { return }     # already showing (or loading) this one
    $script:detailsItem = $item
    Set-DetailLink

    if ($script:gridMode -eq 'portable' -and -not $item.Id) {
        Stop-DetailLookup
        Show-PortableDetail -Row $item
        return
    }

    if (-not $item.Source) {
        Stop-DetailLookup
        Show-DetailsMessage -Title $item.Name -Subtitle $item.Id -Message "This app wasn't installed from a winget source, so winget has no details for it."
        return
    }

    $key = "$($item.Source)|$($item.Id)"
    if ($script:detailsCache.ContainsKey($key)) {
        Stop-DetailLookup
        Complete-PackageDetail -Output $script:detailsCache[$key]
        return
    }

    Show-DetailsMessage -Title $item.Name -Subtitle $item.Id -Message 'Looking up the details...'
    Start-DetailLookup -Item $item -Key $key
}

function Start-DetailLookup {
    param($Item, [string]$Key)
    Stop-DetailLookup
    $script:detailsOut        = [System.IO.Path]::GetTempFileName()
    $script:detailsErr        = [System.IO.Path]::GetTempFileName()
    $script:detailsKey        = $Key
    $script:detailsLookupItem = $Item
    $script:detailsStarted    = Get-Date
    try {
        $script:detailsProc = Start-HiddenProcess -FilePath $script:WingetExe `
            -Arguments "show --id `"$($Item.Id)`" -e --source `"$($Item.Source)`" --accept-source-agreements --disable-interactivity" `
            -OutFile $script:detailsOut -ErrFile $script:detailsErr `
            -WorkingDirectory (Split-Path -Parent $script:WingetExe)
        $detailsPollTimer.Start()
    } catch {
        Stop-DetailLookup
        Show-DetailsMessage -Title $Item.Name -Subtitle $Item.Id -Message "Couldn't look up the details: $($_.Exception.Message)"
    }
}

function Stop-DetailLookup {
    # Drops any lookup still running (e.g. the selection moved on before it finished).
    $detailsPollTimer.Stop()
    if ($script:detailsProc) {
        try { if (-not $script:detailsProc.HasExited) { Stop-ProcessTree -Process $script:detailsProc } } catch { }
        try { $script:detailsProc.Dispose() } catch { }
    }
    if ($script:detailsOut -or $script:detailsErr) {
        Remove-Item -LiteralPath $script:detailsOut, $script:detailsErr -ErrorAction SilentlyContinue
    }
    $script:detailsProc = $null; $script:detailsOut = $null; $script:detailsErr = $null
    $script:detailsKey  = $null; $script:detailsLookupItem = $null
}

$detailsDelayTimer.Add_Tick({ Show-PackageDetail })

$detailsPollTimer.Add_Tick({
    $p = $script:detailsProc
    if (-not $p) { $detailsPollTimer.Stop(); return }
    if (-not $p.HasExited) {
        if (((Get-Date) - $script:detailsStarted).TotalSeconds -gt 60) {
            $item = $script:detailsLookupItem
            Stop-DetailLookup
            if ($item -and $item -eq $script:detailsItem) {
                Show-DetailsMessage -Title $item.Name -Subtitle $item.Id -Message "winget took too long to answer. Double-click the app to try again."
                $script:detailsItem = $null     # so a double-click starts a fresh lookup
            }
        }
        return
    }

    $detailsPollTimer.Stop()
    $output = [string](Read-OutputFile -Path $script:detailsOut)
    $code   = $null
    try { $code = $p.ExitCode } catch { }
    $key    = $script:detailsKey
    $item   = $script:detailsLookupItem
    Stop-DetailLookup

    # Only remember proper answers, so a network blip doesn't stick for the session.
    $ok = $code -eq 0 -and $output -match '(?m)^Found '
    if ($ok) { $script:detailsCache[$key] = $output }
    if ($item -and $item -eq $script:detailsItem) {
        Complete-PackageDetail -Output $output
        # After a failed lookup, let a double-click on the same app try again.
        if (-not $ok) { $script:detailsItem = $null }
    }
})

function New-DetailsText {
    # A wrapped TextBlock for the Details pane.
    param([string]$Text, [double]$Size = 13, [string]$Weight = 'Normal', [string]$Color = '#2B2340',
          [string]$Margin = '0,0,0,0')
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.Text         = $Text
    $tb.TextWrapping = 'Wrap'
    $tb.FontSize     = $Size
    $tb.FontWeight   = $Weight
    $tb.Foreground   = (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-ThemeColour $Color))
    $tb.Margin       = $Margin
    $tb.LineHeight   = [math]::Round($Size * 1.45)
    return $tb
}

function New-DetailsHeading {
    param([string]$Text)
    return New-DetailsText -Text $Text.ToUpper() -Size 11 -Weight 'Bold' -Color '#8A80A0' -Margin '0,14,0,6'
}

function Show-DetailsMessage {
    # Simple state for the Details pane: a title, an optional subtitle and a message.
    param([string]$Title, [string]$Subtitle, [string]$Message)
    $pnlDetails.Children.Clear()
    if ($Title)    { [void]$pnlDetails.Children.Add((New-DetailsText -Text $Title -Size 16 -Weight 'Bold')) }
    if ($Subtitle) { [void]$pnlDetails.Children.Add((New-DetailsText -Text $Subtitle -Color '#8A80A0' -Margin '0,2,0,0')) }
    if ($Message)  { [void]$pnlDetails.Children.Add((New-DetailsText -Text $Message -Color '#5E5672' -Margin '0,10,0,0')) }
    $scrDetails.ScrollToHome()
}

function ConvertFrom-WingetShow {
    <#
      Turns "winget show" output into an ordered set of fields. Top-level lines look like
      "Publisher: OpenAI"; multi-line values (Description, Release Notes, Tags, ...) follow
      their label on lines indented by two spaces, one paragraph or item per line.
    #>
    param([string[]]$Lines)
    $fields = [ordered]@{}
    $current = $null
    foreach ($line in $Lines) {
        if ($line -match '^Installer:') { break }          # installer technicalities - not shown
        if ($line -match '^Found (.+?) \[(.+?)\]\s*$') {
            $fields['_Name'] = $Matches[1]; $fields['_Id'] = $Matches[2]; continue
        }
        if ($line -match '^(\S[^:]*?):\s*(.*)$') {
            $current = $Matches[1].Trim()
            $fields[$current] = New-Object System.Collections.Generic.List[string]
            if ($Matches[2].Trim()) { $fields[$current].Add($Matches[2].Trim()) }
        } elseif ($current -and $line -match '^\s+(\S.*)$') {
            $fields[$current].Add($Matches[1].TrimEnd())
        }
    }
    return $fields
}

function Complete-PackageDetail {
    param([string]$Output)

    $lines = @()
    if ($Output) { $lines = $Output -split "`r?`n" }
    $f = ConvertFrom-WingetShow -Lines $lines

    if (-not $f.Contains('_Name')) {
        $msg = (($lines | Where-Object { $_ -match '\S' }) -join "`r`n").Trim()
        if (-not $msg) { $msg = 'winget returned no details.' }
        Show-DetailsMessage -Title $script:detailsItem.Name -Message $msg
        Set-DetailLink
        return
    }

    function Get-Field([string]$Name) {
        if ($f.Contains($Name) -and $f[$Name].Count -gt 0) { return ($f[$Name] -join ' ').Trim() } else { return '' }
    }

    $pnlDetails.Children.Clear()

    # Name, Id and version
    [void]$pnlDetails.Children.Add((New-DetailsText -Text $f['_Name'] -Size 17 -Weight 'Bold'))
    [void]$pnlDetails.Children.Add((New-DetailsText -Text $f['_Id'] -Color '#8A80A0' -Margin '0,1,0,0'))
    $version = Get-Field 'Version'
    if ($version) {
        $badge = New-Object System.Windows.Controls.Border
        $badge.CornerRadius = 9
        $badge.Background   = (New-Object System.Windows.Media.BrushConverter).ConvertFromString('#2B2341')
        $badge.Padding      = '9,2,9,3'
        $badge.Margin       = '0,8,0,0'
        $badge.HorizontalAlignment = 'Left'
        $badge.Child = New-DetailsText -Text "Version $version" -Size 12 -Weight 'SemiBold' -Color '#FEFEFE'
        [void]$pnlDetails.Children.Add($badge)
    }

    # Short facts as label / value rows
    $facts = @(
        @('Publisher', 'Publisher'), @('Author', 'Author'), @('License', 'Licence'),
        @('Copyright', 'Copyright'), @('Moniker', 'Short name')
    )
    $grid = New-Object System.Windows.Controls.Grid
    $grid.Margin = '0,12,0,0'
    $c1 = New-Object System.Windows.Controls.ColumnDefinition; $c1.Width = 'Auto'
    $c2 = New-Object System.Windows.Controls.ColumnDefinition; $c2.Width = '*'
    $grid.ColumnDefinitions.Add($c1); $grid.ColumnDefinitions.Add($c2)
    $row = 0
    foreach ($fact in $facts) {
        $value = Get-Field $fact[0]
        if (-not $value) { continue }
        $rd = New-Object System.Windows.Controls.RowDefinition; $rd.Height = 'Auto'
        $grid.RowDefinitions.Add($rd)
        $label = New-DetailsText -Text $fact[1] -Size 12 -Weight 'SemiBold' -Color '#8A80A0' -Margin '0,0,12,5'
        $val   = New-DetailsText -Text $value -Margin '0,0,0,5'
        [System.Windows.Controls.Grid]::SetRow($label, $row); [System.Windows.Controls.Grid]::SetColumn($label, 0)
        [System.Windows.Controls.Grid]::SetRow($val, $row);   [System.Windows.Controls.Grid]::SetColumn($val, 1)
        [void]$grid.Children.Add($label); [void]$grid.Children.Add($val)
        $row++
    }
    if ($row -gt 0) { [void]$pnlDetails.Children.Add($grid) }

    # Description: one paragraph per line, with space between them
    $desc = if ($f.Contains('Description')) { @($f['Description'] | Where-Object { $_ }) } else { @() }
    if ($desc.Count -eq 0 -and (Get-Field 'ShortDescription')) { $desc = @(Get-Field 'ShortDescription') }
    if ($desc.Count -gt 0) {
        [void]$pnlDetails.Children.Add((New-DetailsHeading 'About'))
        foreach ($para in $desc) { [void]$pnlDetails.Children.Add((New-DetailsText -Text $para -Margin '0,0,0,8')) }
    }

    # Release notes, kept to a sensible length
    $notesText = if ($f.Contains('Release Notes')) { @($f['Release Notes'] | Where-Object { $_ }) } else { @() }
    if ($notesText.Count -gt 0) {
        [void]$pnlDetails.Children.Add((New-DetailsHeading "What's new in this version"))
        $shown = 0
        foreach ($para in $notesText) {
            if ($shown -ge 12) {
                [void]$pnlDetails.Children.Add((New-DetailsText -Text '...more in the release notes.' -Color '#8A80A0'))
                break
            }
            [void]$pnlDetails.Children.Add((New-DetailsText -Text $para -Size 12 -Margin '0,0,0,4'))
            $shown++
        }
    }

    # Tags as little pills
    $tags = if ($f.Contains('Tags')) { @($f['Tags'] | Where-Object { $_ }) } else { @() }
    if ($tags.Count -gt 0) {
        [void]$pnlDetails.Children.Add((New-DetailsHeading 'Tags'))
        $wrap = New-Object System.Windows.Controls.WrapPanel
        foreach ($tag in ($tags | Select-Object -First 20)) {
            $pill = New-Object System.Windows.Controls.Border
            $pill.CornerRadius = 10
            $pill.Background   = (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-ThemeColour '#EEE8FF'))
            $pill.Padding      = '8,2,8,3'
            $pill.Margin       = '0,0,6,6'
            $pill.Child = New-DetailsText -Text $tag -Size 12
            [void]$wrap.Children.Add($pill)
        }
        [void]$pnlDetails.Children.Add($wrap)
    }

    $scrDetails.ScrollToHome()

    $homepage = Get-Field 'Homepage'
    if (-not $homepage) { $homepage = Get-Field 'Publisher Url' }
    $notesUrl = Get-Field 'Release Notes Url'
    if ($homepage -notmatch '^https?://') { $homepage = $null }
    if ($notesUrl -notmatch '^https?://') { $notesUrl = $null }
    Set-DetailLink -Homepage $homepage -ReleaseNotes $notesUrl
}

function Open-Url {
    param([string]$Url)
    if (-not $Url -or $Url -notmatch '^https?://') { return }
    # Launched via explorer.exe so the browser opens un-elevated as the normal user,
    # rather than inheriting this app's administrator rights.
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Url`"" } catch { }
}

# ---------------------------------------------------------------------------
# Friendly pop-ups (questions and notes in the app's own style)
# ---------------------------------------------------------------------------
function Show-FriendlyDialog {
    # The app's own pop-up, in place of the plain Windows message box: same cream
    # background, rounded cards and chunky buttons as the main window.
    # Returns $true for the Yes/OK button, $false for No or closing the window.
    param(
        [string]$Title,
        [string]$Message,
        [ValidateSet('Question', 'Warning', 'Error', 'Info')][string]$Kind = 'Info',
        [object[]]$Items,
        [string]$ItemsTitle = 'THESE APPS',
        [string]$YesText = 'OK',
        [string]$NoText,
        [switch]$Danger,
        [int]$MaxItems = 40
    )

    $look = switch ($Kind) {
        'Question' { @{ Fill = '#7FD8FF'; Glyph = [string][char]0xE897; Sound = $null } }
        'Warning'  { @{ Fill = '#FFE066'; Glyph = [string][char]0xE7BA; Sound = 'Exclamation' } }
        'Error'    { @{ Fill = '#FFB4C2'; Glyph = [string][char]0xE783; Sound = 'Hand' } }
        default    { @{ Fill = '#7BE0A0'; Glyph = [string][char]0xE946; Sound = $null } }
    }

    try {
        [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="500" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <StackPanel Margin="16">
        <Border CornerRadius="20" Padding="14,10" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Image x:Name="DlgLogo" Width="54" Height="54" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <TextBlock x:Name="DlgTitle" Grid.Column="1" FontSize="19" FontWeight="Bold" Foreground="#FEFEFE"
                           TextWrapping="Wrap" VerticalAlignment="Center"/>
            </Grid>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,14,0,0">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="DlgBadge" Width="40" Height="40" CornerRadius="20" BorderBrush="#2B2340" BorderThickness="1.5"
                        VerticalAlignment="Top" Margin="0,0,12,0">
                    <TextBlock x:Name="DlgGlyph" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="#2B2341"
                               HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <TextBlock x:Name="DlgMessage" Grid.Column="1" TextWrapping="Wrap" LineHeight="20" VerticalAlignment="Center"/>
            </Grid>
        </Border>

        <Border x:Name="DlgItemsCard" Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,12,0,0" Visibility="Collapsed">
            <StackPanel>
                <TextBlock x:Name="DlgItemsTitle" Style="{DynamicResource CardTitle}"/>
                <ScrollViewer MaxHeight="210" VerticalScrollBarVisibility="Auto">
                    <StackPanel x:Name="DlgItems"/>
                </ScrollViewer>
            </StackPanel>
        </Border>

        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
            <Button x:Name="DlgNo" Tag="&#xE711;" Style="{DynamicResource LilacButton}" Margin="0,0,10,4"/>
            <Button x:Name="DlgYes" Tag="&#xE73E;" Style="{DynamicResource MintButton}" Margin="0,0,0,4"/>
        </StackPanel>
    </StackPanel>
</Window>
'@
        $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $dlgXaml)))
        $dlg.Add_SourceInitialized({ Set-DarkTitleBar $this })
        $dlg.Resources.MergedDictionaries.Add($window.Resources)
        if ($window.IsLoaded) { $dlg.Owner = $window } else { $dlg.WindowStartupLocation = 'CenterScreen' }
        if ($window.Icon) { $dlg.Icon = $window.Icon }

        $dlg.Title = $Title
        $dlg.FindName('DlgLogo').Source  = $imgLogo.Source
        $dlg.FindName('DlgTitle').Text   = $Title
        $dlg.FindName('DlgMessage').Text = $Message
        $dlg.FindName('DlgGlyph').Text   = $look.Glyph
        $dlg.FindName('DlgBadge').Background = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($look.Fill)

        $list = @($Items | Where-Object { $_ })
        if ($list.Count -gt 0) {
            $dlg.FindName('DlgItemsCard').Visibility = 'Visible'
            $dlg.FindName('DlgItemsTitle').Text = $ItemsTitle
            $panel = $dlg.FindName('DlgItems')
            $soft  = (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-ThemeColour '#5E5672'))
            foreach ($item in ($list | Select-Object -First $MaxItems)) {
                $row = New-Object System.Windows.Controls.TextBlock
                $row.TextWrapping = 'Wrap'
                $row.Margin = New-Object System.Windows.Thickness(2, 0, 0, 5)
                $row.Inlines.Add((New-Object System.Windows.Documents.Run(([string][char]0x2022) + '  ')))
                if ($item -is [string]) {
                    $row.Inlines.Add((New-Object System.Windows.Documents.Run($item)))
                } else {
                    $name = New-Object System.Windows.Documents.Run([string]$item.Name)
                    $name.FontWeight = 'SemiBold'
                    $row.Inlines.Add($name)
                    if ($item.Id -and $item.Id -ne $item.Name) {
                        $id = New-Object System.Windows.Documents.Run("   $($item.Id)")
                        $id.Foreground = $soft
                        $id.FontSize = 12
                        $row.Inlines.Add($id)
                    }
                }
                [void]$panel.Children.Add($row)
            }
            if ($list.Count -gt $MaxItems) {
                $more = New-Object System.Windows.Controls.TextBlock
                $more.Text = "...and $($list.Count - $MaxItems) more"
                $more.Foreground = $soft
                $more.Margin = New-Object System.Windows.Thickness(2, 2, 0, 0)
                [void]$panel.Children.Add($more)
            }
        }

        $yes = $dlg.FindName('DlgYes')
        $no  = $dlg.FindName('DlgNo')
        $yes.Content = $YesText
        if ($Danger) { $yes.Style = $dlg.FindResource('BlushButton') }
        if ($NoText) {
            $no.Content = $NoText
            $no.IsCancel = $true
            # For risky actions, Enter means "no" - the safe choice has to be the easy one.
            if ($Danger) { $no.IsDefault = $true } else { $yes.IsDefault = $true }
        } else {
            $no.Visibility = 'Collapsed'
            $yes.IsDefault = $true
            $yes.IsCancel  = $true
        }
        $yes.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).DialogResult = $true })
        $no.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).DialogResult = $false })
        $dlg.Add_ContentRendered({ param($s, $e)
            $target = if ($s.FindName('DlgNo').IsDefault) { $s.FindName('DlgNo') } else { $s.FindName('DlgYes') }
            [void]$target.Focus()
        })

        if ($look.Sound) { try { [System.Media.SystemSounds]::($look.Sound).Play() } catch { } }
        return ($dlg.ShowDialog() -eq $true)
    } catch {
        # Never lose the question: fall back to the plain Windows box.
        $text = $Message
        if (@($Items).Count -gt 0) {
            $text += "`r`n`r`n" + ((@($Items) | Select-Object -First 15 | ForEach-Object {
                if ($_ -is [string]) { "  - $_" } else { "  - $($_.Name) ($($_.Id))" } }) -join "`r`n")
        }
        $icon = switch ($Kind) { 'Info' { 'Information' } default { $Kind } }
        if ($NoText) {
            return ([System.Windows.MessageBox]::Show($text, $Title, 'YesNo', $icon) -eq 'Yes')
        }
        [void][System.Windows.MessageBox]::Show($text, $Title, 'OK', $icon)
        return $true
    }
}

# ---------------------------------------------------------------------------
# Multi-package queue (Install / Upgrade / Uninstall / Exclude / Remove Exclusion)
# ---------------------------------------------------------------------------
function Start-PackageQueue {
    param(
        [object[]]$Items,
        [ValidateSet('install', 'upgrade', 'uninstall', 'pin', 'unpin')][string]$Action
    )

    $script:queue.Clear()
    foreach ($i in $Items) { $script:queue.Add($i) }
    $script:queueAction     = $Action
    $script:queueOriginView = $script:gridMode
    $script:queueTotal      = $Items.Count
    $script:queueResults.Clear()

    if ($Action -in @('install', 'upgrade') -and $chkRemoveDesktopIcons.IsChecked) {
        # One snapshot for the whole batch, so icons from any package in it get caught,
        # matched against every selected package's name.
        $script:preShortcuts = Get-DesktopShortcutSnapshot
        $script:relatedNames = @($Items | ForEach-Object { $_.Name })
    } else {
        $script:preShortcuts = $null
        $script:relatedNames = $null
    }

    # Apps that are open: ask once for the batch, then close them before winget starts.
    $running = @()
    $closeFirst = $false
    if ($Action -eq 'upgrade') {
        $toCheck = @($Items | Where-Object { $s = Get-SelfUpdateEntry -Row $_; -not ($s -and $s.UpdatesItself) })
        $running = @(Get-RunningPackageApp -Items $toCheck)
        if ($running.Count -gt 0) { $closeFirst = Confirm-CloseRunningApp -Running $running }
    }

    $txtLog.Clear()
    if ($closeFirst) {
        $txtStatus.Text = 'Closing apps that are open...'
        Close-RunningPackageApp -Running $running
        Write-AppLog "`r`n"
    }
    Start-NextQueuedPackage
}

function Add-QueueResult {
    param($Item, [string]$Status, $ExitCode = $null, [string]$Note = '')
    $script:queueResults.Add([PSCustomObject]@{
        Name = $Item.Name; Id = $Item.Id; Status = $Status; ExitCode = $ExitCode; Note = $Note
    })
}

function Start-NextQueuedPackage {
    while ($script:queue.Count -gt 0) {
        $item = $script:queue[0]
        $script:queue.RemoveAt(0)
        $script:currentQueueItem = $item

        $position = $script:queueTotal - $script:queue.Count
        $counter  = if ($script:queueTotal -gt 1) { " ($position of $($script:queueTotal))" } else { '' }

        # winget sometimes truncates long Ids in its tables with "...". Such an Id can't be
        # matched exactly, so fall back to a (non-exact) Id match on the visible part.
        $ellipsis = [string][char]0x2026
        $id = $item.Id
        $exact = '-e'
        if ($id.EndsWith($ellipsis)) { $id = $id.TrimEnd($ellipsis[0]); $exact = '' }

        $itemSrc = if ($item.Source) { "--source `"$($item.Source)`"" } else { '' }
        $common  = '--accept-source-agreements --disable-interactivity'
        $skip    = $false

        # Note: "continue" inside a PowerShell switch only moves to the switch's next input,
        # not the while loop's next iteration, hence the $skip flag.
        switch ($script:queueAction) {
            'install' {
                $verb = 'Installing'
                $wingetArgs = "install --id `"$id`" $exact $(Get-SourceArg) --accept-package-agreements $common"
            }
            'upgrade' {
                $verb = 'Upgrading'
                $self = Get-SelfUpdateEntry -Row $item
                if ($self -and $self.UpdatesItself) {
                    # winget would only answer "no applicable upgrade" - say why instead.
                    Write-AppLog ("`r`n===== Skipping$counter : $($item.Name) - it updates itself =====`r`n{0}`r`n" -f (Get-SelfUpdateNote -Row $item -Scope $self.Scope -Entry $self))
                    Add-QueueResult -Item $item -Status 'Skipped' -Note 'updates itself - use its own updater'
                    $skip = $true
                } else {
                    $wingetArgs = "upgrade --id `"$id`" $exact $(Get-SourceArg) --accept-package-agreements $common"
                }
            }
            'uninstall' {
                $verb = 'Uninstalling'
                $wingetArgs = "uninstall --id `"$id`" $exact $common"
            }
            'pin' {
                $verb = 'Excluding'
                if (-not $item.Source) {
                    Write-AppLog "`r`n===== Skipping$counter : $($item.Name) - not from a winget source, so it can't be excluded =====`r`n"
                    Add-QueueResult -Item $item -Status 'Skipped' -Note 'not from a winget source'
                    $skip = $true
                } else {
                    $wingetArgs = "pin add --id `"$id`" $exact $itemSrc $common"
                }
            }
            'unpin' {
                $verb = 'Removing exclusion for'
                $wingetArgs = "pin remove --id `"$id`" $exact $itemSrc $common"
            }
        }
        if ($skip) { continue }

        $prefix = "===== $verb$counter : $($item.Name) =====`r`n> winget $wingetArgs"
        if ($position -gt 1) { $prefix = "`r`n$prefix" }

        $detail  = if ($script:queueTotal -gt 1) { "Package $position of $($script:queueTotal)" } else { $item.Id }
        $percent = if ($script:queueTotal -gt 1) { (($position - 1) / $script:queueTotal) * 100 } else { $null }
        Start-WingetOperation -Arguments $wingetArgs -Mode 'queue' -KeepLog `
            -StatusText "$verb $($item.Name)..." -LogPrefix $prefix `
            -ProgressDetail $detail -ProgressPercent $percent
        return
    }

    Complete-PackageQueue
}

function Complete-PackageQueue {
    $verb = switch ($script:queueAction) {
        'install'   { 'Install' }
        'upgrade'   { 'Upgrade' }
        'uninstall' { 'Uninstall' }
        'pin'       { 'Exclude' }
        'unpin'     { 'Remove exclusion' }
    }
    $okCount = @($script:queueResults | Where-Object { $_.Status -eq 'Done' -and $_.ExitCode -eq 0 }).Count
    # Remembered so the refreshed list can point out any that winget still offers (see 'check' below).
    $script:JustUpgraded = if ($script:queueAction -eq 'upgrade') {
        @($script:queueResults | Where-Object { $_.Status -eq 'Done' -and $_.ExitCode -eq 0 } | ForEach-Object { $_.Id })
    } else { @() }

    Write-AppLog "`r`n===== $verb summary: $okCount of $($script:queueResults.Count) succeeded =====`r`n"
    foreach ($r in $script:queueResults) {
        $label = "$($r.Name) ($($r.Id))"
        switch ($r.Status) {
            'Cancelled' { Write-AppLog "  CANCELLED  $label`r`n" }
            'Skipped'   { Write-AppLog "  SKIPPED    $label$(if ($r.Note) { " - $($r.Note)" })`r`n" }
            default {
                if ($r.Note) {
                    Write-AppLog "  NOT DONE   $label - $($r.Note); use the app's own updater`r`n"
                } elseif ($r.ExitCode -eq 0) {
                    Write-AppLog "  OK         $label`r`n"
                } elseif ([int]$r.ExitCode -eq -1978335189) {
                    # 0x8A15002B: winget has the update but no installer that fits this install
                    # (often installed just for you while winget's installer is for everyone).
                    Write-AppLog "  NOT DONE   $label - winget has no installer that fits how this app is installed; use the app's own updater`r`n"
                } elseif ($null -eq $r.ExitCode) {
                    Write-AppLog "  CHECK      $label - exit code unavailable, see the log above`r`n"
                } else {
                    $hex = '0x{0:X8}' -f [int]$r.ExitCode
                    Write-AppLog "  CHECK      $label - exit code $hex, see the log above`r`n"
                }
            }
        }
    }

    if ($script:queueAction -in @('install', 'upgrade') -and $chkRemoveDesktopIcons.IsChecked) {
        Start-DesktopWatch -Before $script:preShortcuts -RelatedNames $script:relatedNames
    }

    Invoke-ReopenClosedApp

    Write-AppLog "`r`nRefreshing list...`r`n"
    switch ($script:queueAction) {
        'uninstall' { Start-ListInstalled -KeepLog }
        'unpin'     { Start-PinList -KeepLog }
        'pin'       { if ($script:queueOriginView -eq 'installed') { Start-ListInstalled -KeepLog } else { Start-UpdateCheck -KeepLog } }
        default     { Start-UpdateCheck -KeepLog }
    }
}

# ---------------------------------------------------------------------------
# Apps that are open while they're updated. An installer can't replace files a
# running program is using. Most installers close the app themselves, but some
# can't (tray apps such as TapMap, started at login), and in a quiet install they
# give up and roll back. So before updating, any app running from its own install
# folder is listed, closed if you say so, and opened again when the updates finish.
# ---------------------------------------------------------------------------
$script:reopenAfterUpdate = @()

function Get-PackageInstallFolder {
    # The folder an app is installed in, from its entry in Apps & features (the
    # name winget lists is that entry's display name). Empty when it can't be told,
    # or when the folder is a shared one (Program Files itself, AppData, Windows).
    param([string]$Name)
    if (-not $Name) { return '' }
    $ellipsis = [char]0x2026
    $cut = $Name.EndsWith([string]$ellipsis)
    $want = $Name.TrimEnd($ellipsis).Trim()
    $keys = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    $entry = $null
    foreach ($k in $keys) {
        if (-not (Test-Path -LiteralPath $k)) { continue }
        foreach ($sub in Get-ChildItem -LiteralPath $k -ErrorAction SilentlyContinue) {
            $p = Get-ItemProperty -LiteralPath $sub.PSPath -ErrorAction SilentlyContinue
            $dn = [string]$p.DisplayName
            if (-not $dn) { continue }
            if (($cut -and $dn.StartsWith($want, [StringComparison]::OrdinalIgnoreCase)) -or
                $dn.Equals($want, [StringComparison]::OrdinalIgnoreCase)) { $entry = $p; break }
        }
        if ($entry) { break }
    }
    if (-not $entry) { return '' }

    $folder = [string]$entry.InstallLocation
    if (-not $folder) {
        foreach ($v in @([string]$entry.DisplayIcon, [string]$entry.UninstallString)) {
            if (-not $v) { continue }
            $exe = if ($v.StartsWith('"')) { $v.Substring(1).Split('"')[0] } else { ($v -split ',')[0] -replace '\s+/.*$', '' }
            if ($exe -match '\.exe$' -and (Test-Path -LiteralPath $exe)) { $folder = Split-Path -Parent $exe; break }
        }
    }
    $folder = $folder.Trim().Trim('"').TrimEnd('\')
    if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) { return '' }

    $shared = @($env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramW6432, $env:ProgramData,
        $env:LOCALAPPDATA, (Join-Path $env:LOCALAPPDATA 'Programs'), $env:APPDATA, $env:USERPROFILE,
        $env:windir, $env:SystemDrive + '\') | Where-Object { $_ } | ForEach-Object { $_.TrimEnd('\') }
    if ($shared -contains $folder) { return '' }
    if ($env:windir -and $folder.StartsWith($env:windir.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) { return '' }
    return $folder
}

function Get-RunningPackageApp {
    # For each item, the programs running from its install folder (never this app
    # itself). Returns one entry per app that's open: Item, Folder, Processes.
    param([object[]]$Items)
    $found = @()
    if (-not $Items) { return $found }
    # ExecutablePath is sometimes blank (a program started as administrator, for one),
    # so fall back to the program named at the start of its command line.
    try {
        $procs = @(Get-CimInstance Win32_Process -ErrorAction Stop | ForEach-Object {
            $exe = [string]$_.ExecutablePath
            $cmd = [string]$_.CommandLine
            if (-not $exe -and $cmd) {
                $exe = if ($cmd.StartsWith('"')) { $cmd.Substring(1).Split('"')[0] } else { ($cmd -split '\s+')[0] }
            }
            if ($exe -match '^[A-Za-z]:\\') {
                [PSCustomObject]@{ ProcessId = $_.ProcessId; ParentProcessId = $_.ParentProcessId; ExecutablePath = $exe; CommandLine = $cmd }
            }
        })
    } catch { return $found }
    foreach ($item in $Items) {
        $folder = Get-PackageInstallFolder -Name ([string]$item.Name)
        if (-not $folder) { continue }
        $prefix = $folder + '\'
        $mine = @($procs | Where-Object {
            $_.ProcessId -ne $PID -and $_.ExecutablePath.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
        if ($mine.Count -gt 0) {
            $found += [PSCustomObject]@{ Item = $item; Folder = $folder; Processes = $mine }
        }
    }
    return $found
}

function Get-ShortAppName([string]$Name) {
    # "TapMap version 1.15.0" -> "TapMap": the name without a version number on the end.
    $short = ($Name -replace '\s+(version\s+|v)?\d+(\.\d+)+\S*$', '').Trim()
    if ($short) { return $short } else { return $Name }
}

function Close-RunningPackageApp {
    # Closes the open apps found by Get-RunningPackageApp: politely first (as if you'd
    # closed its window), then for good. Remembers each one so it can be opened again.
    param([object[]]$Running)
    $reopen = @()
    foreach ($r in $Running) {
        $ids = @($r.Processes | ForEach-Object { [int]$_.ProcessId })
        # Only the programs that were started from outside the folder get opened again
        # (not the helpers the app starts itself).
        foreach ($p in $r.Processes | Where-Object { $ids -notcontains [int]$_.ParentProcessId }) {
            $exe = [string]$p.ExecutablePath
            $cmd = [string]$p.CommandLine
            $argText = ''
            if ($cmd) {
                $rest = if ($cmd.StartsWith('"')) { $cmd.Substring($cmd.IndexOf('"', 1) + 1) }
                        elseif ($cmd.StartsWith($exe, [StringComparison]::OrdinalIgnoreCase)) { $cmd.Substring($exe.Length) }
                        else { '' }
                $argText = $rest.Trim()
            }
            if (-not ($reopen | Where-Object { $_.Path -eq $exe -and $_.Arguments -eq $argText })) {
                $reopen += [PSCustomObject]@{ Name = (Get-ShortAppName $r.Item.Name); Path = $exe; Arguments = $argText }
            }
        }
        foreach ($id in $ids) {
            try {
                $gp = Get-Process -Id $id -ErrorAction Stop
                if ($gp.MainWindowHandle -ne [IntPtr]::Zero) { [void]$gp.CloseMainWindow() }
            } catch { }
        }
        $deadline = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $deadline -and @($ids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0) {
            Start-Sleep -Milliseconds 250
        }
        foreach ($id in $ids) { try { Stop-Process -Id $id -Force -ErrorAction Stop } catch { } }
        Start-Sleep -Milliseconds 300
        $left = @($ids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count
        if ($left -eq 0) { Write-AppLog "Closed $(Get-ShortAppName $r.Item.Name) so it can be updated. It'll be opened again afterwards.`r`n" }
        else { Write-AppLog "Couldn't close $(Get-ShortAppName $r.Item.Name) - the update may fail. Close it yourself and try again.`r`n" }
    }
    $script:reopenAfterUpdate = @($script:reopenAfterUpdate) + $reopen
}

function Confirm-CloseRunningApp {
    # Asks once for a batch. $true = close them; $false = go ahead without closing.
    param([object[]]$Running)
    $names = @($Running | ForEach-Object { $_.Item })
    $one = $names.Count -eq 1
    $msg = if ($one) {
        "$(Get-ShortAppName $names[0].Name) is open. Its installer can't replace files while it's running, so the update could fail. Close it now and open it again when the update's done?"
    } else {
        "These apps are open. Their installers can't replace files while they're running, so the updates could fail. Close them now and open them again when the updates are done?"
    }
    return (Show-FriendlyDialog -Kind Question -Title $(if ($one) { 'Close it first?' } else { 'Close these first?' }) `
        -Message $msg -Items $names -ItemsTitle $(if ($one) { 'OPEN NOW' } else { "OPEN NOW ($($names.Count))" }) `
        -YesText $(if ($one) { 'Close it and update' } else { 'Close them and update' }) -NoText 'Update anyway')
}

function Invoke-ReopenClosedApp {
    # Opens again whatever was closed for the update. This app runs as administrator,
    # so a plain program is started through Explorer to open as you, not as admin.
    $list = @($script:reopenAfterUpdate)
    $script:reopenAfterUpdate = @()
    foreach ($a in $list) {
        if (-not (Test-Path -LiteralPath $a.Path)) {
            Write-AppLog "`r`n$($a.Name) wasn't opened again: $($a.Path) isn't there any more.`r`n"
            continue
        }
        try {
            if ($a.Arguments) {
                Start-Process -FilePath $a.Path -ArgumentList $a.Arguments -WorkingDirectory (Split-Path -Parent $a.Path) -ErrorAction Stop
            } else {
                Start-Process -FilePath (Join-Path $env:windir 'explorer.exe') -ArgumentList "`"$($a.Path)`"" -ErrorAction Stop
            }
            Write-AppLog "`r`nOpened $($a.Name) again.`r`n"
        } catch {
            Write-AppLog "`r`nCouldn't open $($a.Name) again - open it from the Start menu.`r`n"
        }
    }
}

function Get-SelectedPackage {
    return @($dataGrid.SelectedItems | ForEach-Object { $_ })
}

function Confirm-Selection {
    # Shared "nothing selected" note + confirmation prompt for the Selected buttons.
    param(
        [object[]]$Items, [string]$Question, [string]$Title,
        [string]$YesText = 'Yes, go ahead', [string]$NoText = 'Not now', [switch]$Danger
    )
    if ($Items.Count -eq 0) {
        [void](Show-FriendlyDialog -Kind Info -Title 'Pick some apps first' -YesText 'Got it' `
            -Message "Click an app in the list to select it. Hold Ctrl to pick a few, or Shift to pick a whole run of them.")
        return $false
    }
    $kind  = if ($Danger) { 'Warning' } else { 'Question' }
    $label = if ($Items.Count -eq 1) { 'THIS APP' } else { "THESE $($Items.Count) APPS" }
    return (Show-FriendlyDialog -Kind $kind -Title $Title -Message $Question -Items $Items -ItemsTitle $label `
        -YesText $YesText -NoText $NoText -Danger:$Danger)
}

# ---------------------------------------------------------------------------
# Portable apps: programs that run from a folder (for example E:\Programs)
# instead of being installed, so winget can't see them. Each subfolder is one
# app. Its main .exe's version is compared with the matching winget package.
# A match is suggested by name and confirmed once (Match Selected, or when
# updating); matches live in portable-apps.json beside settings.json, keyed by
# the app's folder name so they survive the folder being moved.
# Updating downloads the new version with "winget download" and copies it
# into the app's folder. Every file it replaces is copied to
# <folder>\_Old versions\<App> <old version>\ first. Folders starting with "_"
# are never treated as apps.
# ---------------------------------------------------------------------------
$script:PortableFolder     = ''
$script:portableMapPath    = Join-Path $env:APPDATA "$($script:AppName)\portable-apps.json"
$script:portableMap        = @{}
$script:portableRows       = @()
$script:portableTemp       = $null
$script:portableJobFile    = $null

# Exes that are never an app's main program (uninstallers, updaters, helpers, bundled tools).
$script:portableHelperPattern = '^(unins\d*|uninstall.*|.*uninst|.*updater.*|.*autoupdate.*|update|elevate|elevator|.*helper|.*svc|.*service|.*-cli|.*crashreport.*|ffmpeg|ffprobe|ffplay|yt-dlp|youtube-dl|7z|7za|curl|wget|aria2c)$'

function Update-PortableFolderTip {
    $btnPortableFolder.ToolTip = if ($script:PortableFolder) {
        "Pick the folder your portable apps live in (one folder per app). Now: $($script:PortableFolder)"
    } else { 'Pick the folder your portable apps live in (one folder per app)' }
}

function Select-PortableFolder {
    # Returns $true when a folder was picked.
    $dialog = New-Object HomeTools.FolderDialog
    $dialog.Description = 'Pick the folder your portable apps are in. Each app should have its own folder inside it.'
    $dialog.ShowNewFolderButton = $false
    if ($script:PortableFolder -and (Test-Path -LiteralPath $script:PortableFolder)) { $dialog.SelectedPath = $script:PortableFolder }
    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return $false }
    $script:PortableFolder = $dialog.SelectedPath.TrimEnd('\')
    Update-PortableFolderTip
    Export-AppSetting
    return $true
}

function Import-PortableMap {
    $script:portableMap = @{}
    try {
        if (-not (Test-Path -LiteralPath $script:portableMapPath)) { return }
        $json = Get-Content -LiteralPath $script:portableMapPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in @($json.PSObject.Properties)) {
            $script:portableMap[$p.Name] = [PSCustomObject]@{
                Id = [string]$p.Value.Id; Exe = [string]$p.Value.Exe; NotInWinget = [bool]$p.Value.NotInWinget
            }
        }
    } catch {
        Write-AppLog "Couldn't read the saved portable app matches ($($script:portableMapPath)): $($_.Exception.Message)`r`n"
    }
}

function Export-PortableMap {
    try {
        $folder = Split-Path -Parent $script:portableMapPath
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $ordered = [ordered]@{}
        foreach ($k in ($script:portableMap.Keys | Sort-Object)) { $ordered[$k] = $script:portableMap[$k] }
        ([PSCustomObject]$ordered | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $script:portableMapPath -Encoding UTF8
    } catch {
        Write-AppLog "Couldn't save the portable app matches: $($_.Exception.Message)`r`n"
    }
}

function Get-PortableMapEntry {
    param([string]$Key)
    if (-not $script:portableMap.ContainsKey($Key)) {
        $script:portableMap[$Key] = [PSCustomObject]@{ Id = ''; Exe = ''; NotInWinget = $false }
    }
    return $script:portableMap[$Key]
}

function ConvertTo-MatchKey {
    # "CPU-Z", "cpu_z" and "CPU Z" all become "cpuz".
    param([string]$Text)
    if (-not $Text) { return '' }
    return ($Text.ToLowerInvariant() -replace '[^a-z0-9]', '')
}

function Get-VersionText {
    # The first version number in some text: "4.6.2208.0", "v1.2 beta" -> "1.2".
    # A plain number with no dot only counts when -AllowPlain is given, so a folder
    # called "HWiNFO64" doesn't get version 64.
    param([string]$Text, [switch]$AllowPlain)
    if (-not $Text) { return '' }
    $m = [regex]::Match($Text, '\d+(\.\d+)+')
    if ($m.Success) { return $m.Value }
    if ($AllowPlain) {
        $m = [regex]::Match($Text, '\d+')
        if ($m.Success) { return $m.Value }
    }
    return ''
}

function Get-PortableExeInfo {
    # Version, product name and maker from an exe's version resource, falling back to
    # a version in the exe's file name (rufus-4.6.exe) or its folder's name.
    param([System.IO.FileInfo]$Exe, [string]$FolderName)
    $vi = $null
    try { $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Exe.FullName) } catch { }
    $version = ''
    if ($vi) {
        $version = Get-VersionText $vi.ProductVersion -AllowPlain
        $fileVersion = Get-VersionText $vi.FileVersion -AllowPlain
        # The file version often has the build number the product version leaves off
        # (TreeSize 4.8.1 / 4.8.1.610), or is the only proper one (CPU-Z "2" / 2.13).
        if (-not $version) { $version = $fileVersion }
        elseif ($fileVersion -and $version -notmatch '\.' -and $fileVersion -match '\.') { $version = $fileVersion }
        elseif ($fileVersion -and $fileVersion.Length -gt $version.Length -and $fileVersion.StartsWith("$version.")) { $version = $fileVersion }
        if (-not $version -and ($vi.FileMajorPart -or $vi.FileMinorPart)) {
            $version = '{0}.{1}.{2}.{3}' -f $vi.FileMajorPart, $vi.FileMinorPart, $vi.FileBuildPart, $vi.FilePrivatePart
        }
    }
    if ($version -match '^0(\.0)*$') { $version = '' }
    if (-not $version) { $version = Get-VersionText $Exe.BaseName }
    if (-not $version) { $version = Get-VersionText $FolderName }
    $productName = if ($vi -and $vi.ProductName) { $vi.ProductName.Trim() } else { '' }

    # Some apps never change the version inside their exe (Ventoy2Disk.exe stays 1.1.0.3)
    # but keep the real one in a small "version" file next to it or one folder down.
    $dirs = @($Exe.DirectoryName) + @(Get-ChildItem -LiteralPath $Exe.DirectoryName -Directory -ErrorAction SilentlyContinue | ForEach-Object FullName)
    foreach ($d in $dirs) {
        foreach ($name in 'version', 'VERSION', 'version.txt') {
            $vf = Join-Path $d $name
            if (-not (Test-Path -LiteralPath $vf -PathType Leaf) -or (Get-Item -LiteralPath $vf).Length -gt 200) { continue }
            $fv = Get-VersionText ([string](Get-Content -LiteralPath $vf -Raw -ErrorAction SilentlyContinue))
            if ($fv -and (-not $version -or (Compare-PortableVersion -Local $version -Latest $fv) -eq -1)) { $version = $fv }
        }
    }

    # PortableApps.com packages (GIMPPortable.exe and so on): the exe is their launcher, with
    # the launcher's version. The app's own version and name are in App\AppInfo\appinfo.ini.
    $appInfo = Join-Path $Exe.DirectoryName 'App\AppInfo\appinfo.ini'
    if (Test-Path -LiteralPath $appInfo) {
        try {
            $ini = Get-Content -LiteralPath $appInfo -ErrorAction Stop
            $display = ($ini | Where-Object { $_ -match '^\s*DisplayVersion\s*=' } | Select-Object -First 1) -replace '^[^=]*=\s*', ''
            $package = ($ini | Where-Object { $_ -match '^\s*PackageVersion\s*=' } | Select-Object -First 1) -replace '^[^=]*=\s*', ''
            $appName = ($ini | Where-Object { $_ -match '^\s*Name\s*=' } | Select-Object -First 1) -replace '^[^=]*=\s*', ''
            $v = Get-VersionText $display -AllowPlain
            if (-not $v) { $v = Get-VersionText $package -AllowPlain }
            if ($v) { $version = $v }
            if ($appName) { $productName = ($appName -replace '(?i)\s*,?\s*Portable(\s+Edition)?', '').Trim() }
        } catch { }
    }
    return [PSCustomObject]@{
        Version     = $version
        ProductName = $productName
        Company     = if ($vi -and $vi.CompanyName) { $vi.CompanyName.Trim() } else { '' }
        Description = if ($vi -and $vi.FileDescription) { $vi.FileDescription.Trim() } else { '' }
    }
}

function Select-PortableMainExe {
    # The exe named most like its folder wins (CPU-Z\cpuz_x64.exe, MPV\mpv.exe);
    # otherwise the biggest. Uninstallers, updaters and bundled tools are skipped.
    param([object[]]$Exes, [string]$FolderName)
    $all = @($Exes | Where-Object { $_ })
    if ($all.Count -eq 0) { return $null }
    $candidates = @($all | Where-Object { $_.BaseName -notmatch $script:portableHelperPattern })
    if ($candidates.Count -eq 0) { $candidates = $all }
    $folderKey = ConvertTo-MatchKey (($FolderName -replace '\s*v?\d+(\.\d+)+', ''))
    $best = $null; $bestScore = -1; $bestSize = -1
    foreach ($e in $candidates) {
        $exeKey = ConvertTo-MatchKey $e.BaseName
        $score = 0
        if ($exeKey -and $exeKey -eq $folderKey) { $score = 3 }
        elseif ($exeKey.Length -ge 3 -and $folderKey.Length -ge 3 -and ($exeKey.Contains($folderKey) -or $folderKey.Contains($exeKey))) { $score = 2 }
        if ($score -gt $bestScore -or ($score -eq $bestScore -and $e.Length -gt $bestSize)) {
            $best = $e; $bestScore = $score; $bestSize = $e.Length
        }
    }
    return $best
}

function Get-PortableSearchName {
    # What to type into a winget search for this app: "GIMPPortable" -> "GIMP",
    # "YouTube Downloader HD 5.9.9.7" -> "YouTube Downloader HD", "Desktop_Info" -> "Desktop Info".
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = $Text -replace '(?i)portable', '' -replace '[_]+', ' ' -replace '\s*\(?(x64|x86|64-bit|32-bit|64bit|32bit)\)?', ' '
    $t = $t -replace '\s*v?\d+(\.\d+)+', '' -replace '["%]', '' -replace '\s+', ' '
    return $t.Trim(' ', '-', '.')
}

function Get-PortableExeList {
    param([string]$Folder)
    $exes = @(Get-ChildItem -LiteralPath $Folder -Filter '*.exe' -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.exe' })
    if ($exes.Count -eq 0) {
        # One level down, for apps unzipped as App\app-1.2\app.exe or App\bin\app.exe.
        $exes = @(Get-ChildItem -LiteralPath $Folder -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            Get-ChildItem -LiteralPath $_.FullName -Filter '*.exe' -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.exe' }
        })
    }
    return $exes
}

function Update-PortableRowFromDisk {
    # (Re)reads which exe is the app's main program and its version.
    param($Row)
    $entry = $script:portableMap[$Row.Key]
    $exe = $null
    if ($entry -and $entry.Exe) {
        $p = Join-Path $Row.FolderPath $entry.Exe
        if (Test-Path -LiteralPath $p -PathType Leaf) { $exe = Get-Item -LiteralPath $p }
    }
    if (-not $exe) { $exe = Select-PortableMainExe -Exes (Get-PortableExeList -Folder $Row.FolderPath) -FolderName $Row.Key }

    if ($exe) {
        $info = Get-PortableExeInfo -Exe $exe -FolderName $Row.Key
        $Row.ExePath     = $exe.FullName
        $Row.ExeName     = $exe.FullName.Substring($Row.FolderPath.Length).TrimStart('\')
        $Row.Version     = $info.Version
        $Row.ProductName = $info.ProductName
        $Row.Company     = $info.Company
        $Row.Description = $info.Description
    } else {
        $Row.ExePath = ''; $Row.ExeName = ''; $Row.Version = ''; $Row.ProductName = ''; $Row.Company = ''; $Row.Description = ''
    }
    $Row.Query    = Get-PortableSearchName $Row.Key
    $alt          = Get-PortableSearchName $Row.ProductName
    $Row.AltQuery = if ($alt -and (ConvertTo-MatchKey $alt) -ne (ConvertTo-MatchKey $Row.Query)) { $alt } else { '' }
}

function Get-PortableApp {
    param([string]$Root)
    $rows = @()
    $dirs = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '_*' -and $_.Name -notlike '.*' } | Sort-Object Name)
    foreach ($d in $dirs) {
        $row = [PSCustomObject]@{
            Name = $d.Name; Id = ''; Version = ''; Available = ''; Source = ''; Status = ''
            Index = $rows.Count; Key = $d.Name; FolderPath = $d.FullName; ExePath = ''; ExeName = ''
            ProductName = ''; Company = ''; Description = ''; Query = ''; AltQuery = ''
            Confirmed = $false; NotInWinget = $false; InstallerType = ''; Hits = @()
        }
        Update-PortableRowFromDisk -Row $row
        $entry = $script:portableMap[$d.Name]
        if ($entry -and $entry.NotInWinget) {
            $row.NotInWinget = $true
        } elseif ($entry -and $entry.Id) {
            $row.Id = $entry.Id; $row.Source = 'winget'; $row.Confirmed = $true
        }
        $row.Status = if (-not $row.ExePath) { 'No program found' } elseif ($row.NotInWinget) { 'Not in winget' } else { 'Checking...' }
        $rows += $row
    }
    return $rows
}

function Compare-PortableVersion {
    # -1 when Latest is newer, 0 when the same, 1 when Local is newer, $null when
    # either can't be read. Only the parts both have are compared, except that extra
    # non-zero parts on winget's side count: exes often carry an extra build number
    # (4.6.2208 for winget's 4.6), but winget's 4.6.1 really is newer than 4.6.
    param([string]$Local, [string]$Latest)
    $a = @(Get-VersionText $Local -AllowPlain); $b = @(Get-VersionText $Latest -AllowPlain)
    if (-not $a[0] -or -not $b[0]) { return $null }
    # UltraISO's exe says 9.7.6 where winget says 9.76: the same digits, written differently.
    if ($a[0].Replace('.', '') -eq $b[0].Replace('.', '')) { return 0 }
    $pa = @($a[0].Split('.') | ForEach-Object { [long]([math]::Min([double]$_, 9e15)) })
    $pb = @($b[0].Split('.') | ForEach-Object { [long]([math]::Min([double]$_, 9e15)) })
    $n = [math]::Min($pa.Count, $pb.Count)
    for ($i = 0; $i -lt $n; $i++) {
        if ($pa[$i] -lt $pb[$i]) { return -1 }
        if ($pa[$i] -gt $pb[$i]) { return 1 }
    }
    for ($i = $n; $i -lt $pb.Count; $i++) { if ($pb[$i] -gt 0) { return -1 } }
    return 0
}

function Update-PortableRowStatus {
    param($Row)
    if (-not $Row.ExePath)  { $Row.Status = 'No program found'; return }
    if ($Row.NotInWinget)   { $Row.Status = 'Not in winget'; $Row.Id = ''; $Row.Source = ''; $Row.Available = ''; return }
    if (-not $Row.Id)       { $Row.Status = 'No match - use Match Selected'; return }
    if (-not $Row.Available) {
        $Row.Status = if ($Row.Confirmed) { "winget didn't find it" } else { 'No match - use Match Selected' }
        return
    }
    $cmp = Compare-PortableVersion -Local $Row.Version -Latest $Row.Available
    $text = if (-not $Row.Version) { 'No version in the exe' }
            elseif ($null -eq $cmp) { "Can't compare versions" }
            elseif ($cmp -eq -1) { 'Update available' }
            else { 'Up to date' }
    if ($Row.InstallerType -and $cmp -eq -1 -and $Row.InstallerType -notin @('portable', 'zip', 'zip/portable')) {
        $text = 'Update available (installer only)'
    }
    if (-not $Row.Confirmed) { $text = "$text - check the match" }
    $Row.Status = $text
}

function Select-PortableCandidate {
    # Picks the search result that looks like this app: the name or the last part of the
    # Id is the same as the folder or product name, or starts with it. $null if nothing
    # is close enough to suggest.
    param($Row, [object[]]$Hits)
    $keys = @((ConvertTo-MatchKey $Row.Query), (ConvertTo-MatchKey $Row.AltQuery)) | Where-Object { $_ }
    $best = $null; $bestScore = 1; $bestSameMajor = $false
    foreach ($h in $Hits) {
        if ($h.Id -notmatch '^[A-Za-z0-9][\w\.\-\+]*$') { continue }   # truncated or garbled
        $nameKey = ConvertTo-MatchKey $h.Name
        $idKey   = ConvertTo-MatchKey (($h.Id -split '\.')[-1])
        $score = 0
        foreach ($k in $keys) {
            # The name itself beats the last part of the Id (MediaInfo [MediaArea.MediaInfo.GUI]
            # over MediaInfo-CLI [MediaArea.MediaInfo]).
            if ($nameKey -eq $k) { $score = [math]::Max($score, 4) }
            elseif ($idKey -eq $k) { $score = [math]::Max($score, 3) }
            elseif ($k.Length -ge 4 -and (($nameKey.Length -ge 4 -and ($nameKey.StartsWith($k) -or $k.StartsWith($nameKey))) -or
                                          ($idKey.Length -ge 4 -and ($idKey.StartsWith($k) -or $k.StartsWith($idKey))))) {
                $score = [math]::Max($score, 2)
            }
        }
        # Every word of a two-word-or-longer name: "Home Updater" in "Patch My PC Home Updater".
        $hitWords = @(([string]$h.Name).ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_ })
        foreach ($q in @($Row.Query, $Row.AltQuery)) {
            $words = @(([string]$q).ToLowerInvariant() -split '[^a-z0-9]+' | Where-Object { $_ })
            if ($words.Count -ge 2 -and @($words | Where-Object { $hitWords -notcontains $_ }).Count -eq 0) { $score = [math]::Max($score, 2) }
        }
        # Same score: prefer the package on the same major version as the app (GIMP 3 over
        # GIMP 2), then the plainest Id (GIMP.GIMP over GIMP.GIMP.3).
        $major = if ($Row.Version) { ([string]$Row.Version).Split('.')[0] } else { '' }
        $sameMajor = [bool]($major -and ([string]$h.Version).Split('.')[0] -eq $major)
        $better = $score -gt $bestScore -or ($best -and $score -eq $bestScore -and (
            ($sameMajor -and -not $bestSameMajor) -or
            ($sameMajor -eq $bestSameMajor -and ([string]$h.Id).Length -lt ([string]$best.Id).Length)))
        if ($better) { $best = $h; $bestScore = $score; $bestSameMajor = $sameMajor }
    }
    return $best
}

function Show-PortableDetail {
    param($Row)
    Set-DetailLink
    $lines = @()
    if ($Row.ExeName)     { $lines += "Program: $($Row.ExeName)" }
    if ($Row.Version)     { $lines += "Version: $($Row.Version)" }
    if ($Row.ProductName) { $lines += "Product: $($Row.ProductName)" }
    if ($Row.Company)     { $lines += "Made by: $($Row.Company)" }
    $lines += "Folder: $($Row.FolderPath)"
    $what = if (-not $Row.ExePath) {
        "No .exe was found in this folder, so there's nothing to check. Match Selected lets you point at the program by hand."
    } elseif ($Row.NotInWinget) {
        "You marked this one as not in winget, so it isn't checked. Match Selected can change that."
    } else {
        "winget didn't find a package that looks like this app. Use Match Selected to search for it, or to mark it as not in winget."
    }
    Show-DetailsMessage -Title $Row.Name -Subtitle $Row.Status -Message (($lines -join "`r`n") + "`r`n`r`n" + $what)
}

function Remove-PortableMarker {
    # Drops the "@@..." lines the background script writes for the app itself.
    param([string]$Text)
    if (-not $Text) { return '' }
    return [regex]::Replace($Text, '(?m)^@@[^\n]*\n?', '')
}

function Remove-PortableTemp {
    foreach ($f in @($script:portableTemp, $script:portableJobFile)) {
        if ($f) { Remove-Item -LiteralPath $f -ErrorAction SilentlyContinue }
    }
    $script:portableTemp = $null; $script:portableJobFile = $null
}

function Start-PortableScript {
    # Runs a background PowerShell script that works through a list of apps, so the
    # window stays usable and Cancel can stop it like any winget job.
    param([string]$Body, [object[]]$Jobs, [string]$Mode, [string]$StatusText, [string]$LogPrefix)
    $tempDir = [System.IO.Path]::GetTempPath()
    $script:portableJobFile = Join-Path $tempDir "winget-update-manager-portable-$PID.json"
    $script:portableTemp    = Join-Path $tempDir "winget-update-manager-portable-$PID.ps1"
    # The two table readers the app uses itself, so search results are read the same way.
    $helpers = (@('Get-WingetTableColumn', 'ConvertFrom-WingetUpgradeTable', 'ConvertTo-MatchKey', 'Select-PortableCandidate') | ForEach-Object {
        "function $_ {`r`n$((Get-Item "function:$_").ScriptBlock)`r`n}`r`n" }) -join ''
    $full = $Body.Replace('#HELPERS#', $helpers)
    [System.IO.File]::WriteAllText($script:portableJobFile, (ConvertTo-Json -InputObject @($Jobs) -Depth 4), (New-Object System.Text.UTF8Encoding($false)))
    [System.IO.File]::WriteAllText($script:portableTemp, $full, (New-Object System.Text.UTF8Encoding($true)))
    Start-WingetOperation -FilePath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') `
        -Arguments "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$($script:portableTemp)`" -JobFile `"$($script:portableJobFile)`" -Winget `"$($script:WingetExe)`"" `
        -Mode $Mode -StatusText $StatusText -LogPrefix $LogPrefix -KeepLog
}

# Background check: for a confirmed match, "winget show" gives the newest version and
# how it's packaged; otherwise a name search finds candidates for the app to pick from.
$script:PortableCheckScript = @'
param([string]$JobFile, [string]$Winget)
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
#HELPERS#
$jobs = @(Get-Content -LiteralPath $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })
$common = @('--source', 'winget', '--accept-source-agreements', '--disable-interactivity')
function Get-ShowLine($Job, [string]$Id) {
    # "winget show" gives the newest version and how it's packaged (zip, portable, inno, msi...).
    $lines = @(& $Winget show --id $Id --exact @common 2>&1 | ForEach-Object { [string]$_ })
    $ver = ''; $type = ''; $nested = ''
    foreach ($l in $lines) {
        if (-not $ver -and $l -match '^Version:\s*(.+?)\s*$') { $ver = $Matches[1] }
        elseif (-not $type -and $l -match '^\s*Installer Type:\s*(.+?)\s*$') { $type = $Matches[1] }
        elseif (-not $nested -and $l -match '^\s*Nested Installer Type:\s*(.+?)\s*$') { $nested = $Matches[1] }
    }
    # winget writes a zip as "portable (zip)" or "inno (zip)": what's inside, then "zip".
    if ($type -match '^(\S+)\s*\(zip\)$') { $type = "zip/$($Matches[1])" }
    elseif ($type -eq 'zip' -and $nested) { $type = "zip/$nested" }
    return ("@@SHOW`t{0}`t{1}`t{2}" -f $Job.Index, $ver, $type)
}
$n = 0
foreach ($j in $jobs) {
    $n++
    Write-Output ("@@STEP`t{0}`t{1}`t{2}" -f $n, $jobs.Count, $j.Name)
    if ($j.Id) {
        $line = Get-ShowLine -Job $j -Id $j.Id
        Write-Output $line
        $ver = $line.Split("`t")[2]
        if ($ver) { Write-Output ("{0}: winget has {1} ({2})" -f $j.Name, $ver, $j.Id) }
        else { Write-Output ("{0}: winget didn't find {1}" -f $j.Name, $j.Id) }
    } else {
        $found = 0
        foreach ($q in @(@($j.Query, $j.AltQuery) | Where-Object { $_ } | Select-Object -Unique)) {
            $lines = @(& $Winget search $q @common 2>&1 | ForEach-Object { [string]$_ })
            $rows = @(ConvertFrom-WingetUpgradeTable -Lines $lines)
            foreach ($r in ($rows | Select-Object -First 12)) {
                Write-Output ("@@HIT`t{0}`t{1}`t{2}`t{3}" -f $j.Index, $r.Name, $r.Id, $r.Version)
            }
            $found = $rows.Count
            if ($found -gt 0) {
                Write-Output ("{0}: searched winget for '{1}', {2} result(s)" -f $j.Name, $q, $found)
                # The likeliest one gets looked up properly, for its newest version and packaging.
                $pick = Select-PortableCandidate -Row $j -Hits $rows
                if ($pick) {
                    Write-Output ("@@PICK`t{0}`t{1}" -f $j.Index, $pick.Id)
                    Write-Output (Get-ShowLine -Job $j -Id $pick.Id)
                    Write-Output ("{0}: looks like {1}" -f $j.Name, $pick.Id)
                }
                break
            }
        }
        if ($found -eq 0) { Write-Output ("{0}: nothing in winget by that name" -f $j.Name) }
    }
}
'@

function Start-PortableCheck {
    if (-not $script:PortableFolder -or -not (Test-Path -LiteralPath $script:PortableFolder -PathType Container)) {
        if ($script:PortableFolder) {
            [void](Show-FriendlyDialog -Kind Warning -Title "Can't find your portable apps folder" -YesText 'Pick it' `
                -Message "$($script:PortableFolder) isn't there any more (a drive not plugged in?). Pick the folder your portable apps are in.")
        }
        if (-not (Select-PortableFolder)) { return }
    }
    Import-PortableMap
    $txtLog.Clear()
    Write-AppLog "> Looking through $($script:PortableFolder)`r`n"
    $rows = @(Get-PortableApp -Root $script:PortableFolder)
    $script:portableRows = $rows
    Set-GridItem -Rows $rows -Mode 'portable'

    $jobs = @($rows | Where-Object { $_.ExePath -and -not $_.NotInWinget } | ForEach-Object {
        [PSCustomObject]@{ Index = $_.Index; Name = $_.Name; Id = $_.Id; Query = $_.Query; AltQuery = $_.AltQuery; Version = $_.Version }
    })
    if ($jobs.Count -eq 0) {
        $msg = if ($rows.Count -eq 0) { 'No apps found in that folder.' } else { 'Nothing to check: no app here is matched to winget.' }
        Write-AppLog "$msg`r`n"
        $txtStatus.Text = $msg
        return
    }
    Start-PortableScript -Body $script:PortableCheckScript -Jobs $jobs -Mode 'portableCheck' `
        -StatusText 'Checking portable apps...' `
        -LogPrefix "> Checking $($jobs.Count) of $($rows.Count) app(s) against winget. This takes a few seconds per app."
}

function Complete-PortableCheck {
    param([string[]]$Lines)
    Remove-PortableTemp
    $hits = @{}
    foreach ($l in $Lines) {
        $p = $l.Split("`t")
        if ($p[0] -eq '@@SHOW' -and $p.Count -ge 4) {
            $row = $script:portableRows[[int]$p[1]]
            $row.Available = $p[2]; $row.InstallerType = $p[3].ToLowerInvariant()
        } elseif ($p[0] -eq '@@PICK' -and $p.Count -ge 3) {
            $row = $script:portableRows[[int]$p[1]]
            $row.Id = $p[2]; $row.Source = 'winget'
        } elseif ($p[0] -eq '@@HIT' -and $p.Count -ge 5) {
            $i = [int]$p[1]
            if (-not $hits.ContainsKey($i)) { $hits[$i] = @() }
            $hits[$i] += [PSCustomObject]@{ Name = $p[2]; Id = $p[3]; Version = $p[4] }
        }
    }
    foreach ($row in $script:portableRows) {
        if ($hits.ContainsKey($row.Index)) { $row.Hits = $hits[$row.Index] }
        Update-PortableRowStatus -Row $row
    }
    Set-GridItem -Rows $script:portableRows -Mode 'portable'

    $updates = @($script:portableRows | Where-Object { $_.Status -like 'Update available*' }).Count
    $current = @($script:portableRows | Where-Object { $_.Status -like 'Up to date*' }).Count
    $toCheck = @($script:portableRows | Where-Object { $_.Status -like '*check the match' }).Count
    $noMatch = @($script:portableRows | Where-Object { $_.Status -like 'No match*' -or $_.Status -like "winget didn't*" }).Count
    Write-AppLog ("`r`n{0} update(s) available, {1} up to date, {2} with a suggested match to check, {3} not matched.`r`n" -f $updates, $current, $toCheck, $noMatch)
    if ($toCheck -gt 0) {
        Write-AppLog "Suggested matches say "" - check the match"". Use Match Selected to confirm or change one; updating confirms it too.`r`n"
    }
    $status = if ($updates -eq 1) { '1 portable app has an update.' } elseif ($updates -gt 1) { "$updates portable apps have updates." } else { 'Your portable apps are up to date.' }
    Set-UiBusy -Busy $false -Status $status
}

# Background check for "Updates itself": how each app was installed ("winget list --details"
# gives Installed Scope: User or Machine), then whether winget has an installer for that
# scope ("winget show --scope" says "No applicable installer found" when it hasn't).
$script:SelfUpdateCheckScript = @'
param([string]$JobFile, [string]$Winget)
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$jobs = @(Get-Content -LiteralPath $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })
$common = @('--accept-source-agreements', '--disable-interactivity')
$n = 0
foreach ($j in $jobs) {
    $n++
    Write-Output ("@@STEP`t{0}`t{1}`t{2}" -f $n, $jobs.Count, $j.Name)
    $scope = ''
    $kind = ''
    $lines = @(& $Winget list --id $j.Id --exact --details @common 2>&1 | ForEach-Object { [string]$_ })
    foreach ($l in $lines) {
        if (-not $scope -and $l -match '^\s*Installed Scope:\s*(User|Machine)\b') { $scope = $Matches[1] }
        if (-not $kind -and $l -match '^\s*Installer Category:\s*(\w+)') { $kind = $Matches[1].ToLowerInvariant() }
    }
    $fits = 'yes'
    $reason = ''
    $offered = ''
    $src = if ($j.Source) { @('--source', $j.Source) } else { @() }
    $scopeArg = if ($scope) { @('--scope', $scope.ToLowerInvariant()) } else { @() }
    $show = @(& $Winget show --id $j.Id --exact @scopeArg @src @common 2>&1 | ForEach-Object { [string]$_ })
    if ($scope -and @($show | Where-Object { $_ -match 'No applicable installer found' }).Count -gt 0) {
        $fits = 'no'; $reason = 'scope'
    } else {
        # winget only updates an app with the same kind of installer it was put in with
        # (an exe-type installer for an exe install, an MSI for an MSI, and so on). Microsoft
        # Edge is the usual one: it comes with Windows, but winget only has Microsoft's MSI.
        $kinds = @{ exe = @('exe', 'inno', 'nullsoft', 'burn'); msi = @('msi', 'wix'); msix = @('msix', 'appx') }
        foreach ($l in $show) { if ($l -match '^\s*Installer Type:\s*(\w+)') { $offered = $Matches[1].ToLowerInvariant(); break } }
        $offeredKind = ''
        foreach ($k in $kinds.Keys) { if ($kinds[$k] -contains $offered) { $offeredKind = $k } }
        if ($kinds.ContainsKey($kind) -and $offeredKind -and $offeredKind -ne $kind) {
            # The installer shown first isn't the only one: look for one of the right kind.
            $found = $false
            foreach ($t in $kinds[$kind]) {
                $try = @(& $Winget show --id $j.Id --exact --installer-type $t @scopeArg @src @common 2>&1 | ForEach-Object { [string]$_ })
                if (@($try | Where-Object { $_ -match '^\s*Installer Type:' }).Count -gt 0) { $found = $true; break }
            }
            if (-not $found) { $fits = 'no'; $reason = 'technology' }
        }
    }
    Write-Output ("@@SELF`t{0}`t{1}`t{2}`t{3}`t{4}`t{5}" -f $j.Id, $scope, $fits, $reason, $kind, $offered)
    $how = switch ($scope) { 'User' { 'installed just for you' } 'Machine' { 'installed for everyone' } default { "install type not reported" } }
    if ($reason -eq 'technology') { Write-Output ("{0}: installed with an {1} installer, and winget only has an {2} one - it updates itself" -f $j.Name, $kind, $offered) }
    elseif ($fits -eq 'no') { Write-Output ("{0}: {1}, and winget has no installer for that - it updates itself" -f $j.Name, $how) }
    else { Write-Output ("{0}: {1}, winget can update it" -f $j.Name, $how) }
}
'@

function Set-SelfUpdateMark {
    # Fills in what the updates list shows in its last column: the source, or "Updates itself".
    param([object[]]$Rows)
    foreach ($r in $Rows) {
        $e = Get-SelfUpdateEntry -Row $r
        $self = [bool]($e -and $e.UpdatesItself)
        $label = if ($self) { 'Updates itself' } else { [string]$r.Source }
        $r | Add-Member -NotePropertyName UpdatesItself -NotePropertyValue $self -Force
        $r | Add-Member -NotePropertyName SourceLabel -NotePropertyValue $label -Force
    }
}

function Write-SelfUpdateNote {
    # A note in the log for each app that updates itself, and a status line that says so.
    param([object[]]$Rows)
    $self = @($Rows | Where-Object { $_.UpdatesItself })
    if ($self.Count -eq 0) { return }
    foreach ($r in $self) {
        $e = Get-SelfUpdateEntry -Row $r
        Write-AppLog ("`r`n{0}`r`n" -f (Get-SelfUpdateNote -Row $r -Scope $(if ($e) { $e.Scope } else { 'User' }) -Entry $e))
    }
    $others = $Rows.Count - $self.Count
    $what = if ($self.Count -eq 1) { "$($self[0].Name) updates itself" } else { "$($self.Count) apps update themselves" }
    $txtStatus.Text = if ($others -eq 0) {
        "$what - winget can't install that update. See the note in the log."
    } elseif ($others -eq 1) {
        "1 update ready to install. $what - see the note in the log."
    } else {
        "$others updates ready to install. $what - see the note in the log."
    }
}

function Start-SelfUpdateCheck {
    # Checks the updates winget offers that haven't been checked yet; the rest use the
    # kept answers, so this only takes time when a new update turns up.
    param([object[]]$Rows)
    $ellipsis = [string][char]0x2026
    $jobs = @($Rows | Where-Object {
        $_.Id -and -not ([string]$_.Id).EndsWith($ellipsis) -and $_.Available -and -not (Get-SelfUpdateEntry -Row $_)
    } | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Id = $_.Id; Source = $_.Source } })
    if ($jobs.Count -eq 0) {
        Write-SelfUpdateNote -Rows $Rows
        return
    }
    $script:selfCheckStatus = $txtStatus.Text
    Start-PortableScript -Body $script:SelfUpdateCheckScript -Jobs $jobs -Mode 'selfCheck' `
        -StatusText 'Checking winget can install these updates...' `
        -LogPrefix "`r`n> Checking winget can install $($jobs.Count) new update(s) (once per update)."
}

function Complete-SelfUpdateCheck {
    param([string[]]$Lines)
    Remove-PortableTemp
    foreach ($l in $Lines) {
        $p = $l.Split("`t")
        if ($p[0] -ne '@@SELF' -or $p.Count -lt 4) { continue }
        $row = @($script:lastUpdateRows | Where-Object { $_.Id -eq $p[1] }) | Select-Object -First 1
        if (-not $row) { continue }
        $script:selfUpdateCache[$p[1]] = New-SelfUpdateEntry -Available ([string]$row.Available) -Scope $p[2] `
            -UpdatesItself ($p[3] -eq 'no') -Reason $(if ($p.Count -gt 4) { $p[4] } else { '' }) `
            -InstalledKind $(if ($p.Count -gt 5) { $p[5] } else { '' }) -OfferedKind $(if ($p.Count -gt 6) { $p[6] } else { '' })
    }
    Export-SelfUpdateCache
    Set-SelfUpdateMark -Rows $script:lastUpdateRows
    $dataGrid.Items.Refresh()
    Set-UiBusy -Busy $false -Status $script:selfCheckStatus
    Write-SelfUpdateNote -Rows $script:lastUpdateRows
}

function Show-PortableMatchDialog {
    # Pick which winget package an app is (or that it isn't in winget), and which
    # exe in its folder is the program to read the version from.
    param($Row)
    if (-not $Row) { return }
    [xml]$matchXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" Height="640" MinWidth="520" MinHeight="480"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <DockPanel Margin="16">
        <Border DockPanel.Dock="Top" CornerRadius="20" Padding="14,10" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <StackPanel Orientation="Horizontal">
                <Image x:Name="MLogo" Width="54" Height="54" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel VerticalAlignment="Center">
                    <TextBlock x:Name="MTitle" FontSize="19" FontWeight="Bold" Foreground="#FEFEFE" TextWrapping="Wrap"/>
                    <TextBlock Text="Which winget package is this?" Foreground="#FEFEFE"/>
                </StackPanel>
            </StackPanel>
        </Border>
        <Border DockPanel.Dock="Top" Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,14,0,0">
            <StackPanel>
                <TextBlock Text="IN YOUR FOLDER" Style="{DynamicResource CardTitle}"/>
                <TextBlock x:Name="MInfo" TextWrapping="Wrap" LineHeight="20"/>
                <Button x:Name="MExe" Content="Choose the Program..." Tag="&#xE8E5;" Style="{DynamicResource LilacButton}"
                        HorizontalAlignment="Left" Margin="0,10,0,4"
                        ToolTip="Pick which .exe in this folder is the app, if the wrong one was picked"/>
            </StackPanel>
        </Border>
        <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
            <Button x:Name="MNone" Content="Not in winget" Tag="&#xE8D8;" Style="{DynamicResource BlushButton}" Margin="0,0,10,4"
                    ToolTip="Stop checking this app. Match Selected can change it back."/>
            <Button x:Name="MCancel" Content="Cancel" Tag="&#xE711;" Style="{DynamicResource LilacButton}" Margin="0,0,10,4" IsCancel="True"/>
            <Button x:Name="MUse" Content="Use This One" Tag="&#xE73E;" Style="{DynamicResource MintButton}" Margin="0,0,0,4" IsDefault="True"/>
        </StackPanel>
        <Border Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,12,0,0">
            <DockPanel>
                <TextBlock DockPanel.Dock="Top" Text="FIND IT IN WINGET" Style="{DynamicResource CardTitle}"/>
                <Grid DockPanel.Dock="Top" Margin="0,0,0,8">
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBox x:Name="MQuery" Style="{DynamicResource PillBox}"/>
                    <Button x:Name="MClearQuery" Grid.Column="1" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                            Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear search"/>
                    <Button x:Name="MSearch" Grid.Column="2" Content="Search" Tag="&#xE721;" Style="{DynamicResource SkyButton}" Margin="8,0,0,0"/>
                </Grid>
                <TextBlock x:Name="MHint" DockPanel.Dock="Bottom" Foreground="#8A80A0" TextWrapping="Wrap" Margin="0,8,0,0"/>
                <ListBox x:Name="MList" BorderThickness="0" Background="#FFFFFF" Foreground="#2B2340"
                         ScrollViewer.HorizontalScrollBarVisibility="Disabled"/>
            </DockPanel>
        </Border>
    </DockPanel>
</Window>
'@
    $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $matchXaml)))
    $dlg.Add_SourceInitialized({ Set-DarkTitleBar $this })
    $dlg.Resources.MergedDictionaries.Add($window.Resources)
    $dlg.Owner = $window
    if ($window.Icon) { $dlg.Icon = $window.Icon }
    $dlg.Title = "Match $($Row.Name)"
    $dlg.FindName('MLogo').Source = $imgLogo.Source
    $dlg.FindName('MTitle').Text = $Row.Name

    # Handlers change these fields rather than variables, which would only be set
    # inside the handler.
    $state = @{ Action = $null; Pick = $null; Exe = $Row.ExeName; ExePath = $Row.ExePath }
    $mInfo  = $dlg.FindName('MInfo')
    $mQuery = $dlg.FindName('MQuery')
    $mList  = $dlg.FindName('MList')
    $mHint  = $dlg.FindName('MHint')
    $soft   = (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-ThemeColour '#8A80A0'))

    $showInfo = {
        $lines = @()
        if ($state.ExePath) {
            $fi = Get-PortableExeInfo -Exe (Get-Item -LiteralPath $state.ExePath) -FolderName $Row.Key
            $lines += "Program: $($state.Exe)"
            $lines += "Version: $(if ($fi.Version) { $fi.Version } else { 'none in the exe' })"
            if ($fi.ProductName) { $lines += "Product: $($fi.ProductName)" }
            if ($fi.Company)     { $lines += "Made by: $($fi.Company)" }
        } else {
            $lines += 'No .exe found in this folder yet. Use Choose the Program to pick one.'
        }
        $lines += "Folder: $($Row.FolderPath)"
        $mInfo.Text = $lines -join "`r`n"
    }
    & $showInfo

    $fillList = {
        param([object[]]$Results)
        $mList.Items.Clear()
        foreach ($r in $Results) {
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'
            $tb.Margin = New-Object System.Windows.Thickness(2, 3, 2, 3)
            $nameRun = New-Object System.Windows.Documents.Run([string]$r.Name)
            $nameRun.FontWeight = 'SemiBold'
            $tb.Inlines.Add($nameRun)
            $rest = New-Object System.Windows.Documents.Run("   $($r.Id)   $($r.Version)")
            $rest.Foreground = $soft
            $tb.Inlines.Add($rest)
            $item = New-Object System.Windows.Controls.ListBoxItem
            $item.Content = $tb
            $item.Tag = $r
            [void]$mList.Items.Add($item)
            if ($Row.Id -and $r.Id -eq $Row.Id) { $mList.SelectedItem = $item }
        }
        if ($Results.Count -eq 0) {
            $mHint.Text = 'Nothing found. Try a shorter name, or the maker''s name. If it really isn''t in winget, click Not in winget.'
        } else {
            $mHint.Text = 'Pick the right one and click Use This One. The version shown is the newest winget has.'
        }
        if ($null -eq $mList.SelectedItem -and $mList.Items.Count -gt 0) { $mList.SelectedIndex = 0 }
    }

    $runSearch = {
        $q = ($mQuery.Text -replace '["%]', '').Trim()
        if (-not $q) { return }
        $mHint.Text = "Searching winget for '$q'..."
        $dlg.Cursor = [System.Windows.Input.Cursors]::Wait
        # Let "Searching..." show before winget ties up the window for a few seconds.
        $dlg.Dispatcher.Invoke([action]{ }, [System.Windows.Threading.DispatcherPriority]::Render)
        $out = Invoke-HiddenCapture -FilePath $script:WingetExe -TimeoutMs 60000 `
            -Arguments "search `"$q`" --source winget --accept-source-agreements --disable-interactivity"
        $dlg.Cursor = $null
        $found = @(ConvertFrom-WingetUpgradeTable -Lines ($out -split "`r?`n") |
            Where-Object { $_.Id -match '^[A-Za-z0-9][\w\.\-\+]*$' })
        & $fillList $found
    }

    $mQuery.Text = if ($Row.Id) { $Row.Id } elseif ($Row.Query) { $Row.Query } else { $Row.Name }
    if (@($Row.Hits).Count -gt 0) {
        & $fillList @(@($Row.Hits) | Where-Object { $_.Id -match '^[A-Za-z0-9][\w\.\-\+]*$' })
        if ($Row.Query) { $mQuery.Text = $Row.Query }
    }

    $dlg.FindName('MSearch').Add_Click({ & $runSearch })
    $dlg.FindName('MClearQuery').Add_Click({ $mQuery.Clear(); [void]$mQuery.Focus() })
    $mQuery.Add_KeyDown({ param($s, $e) if ($e.Key -eq 'Return') { & $runSearch; $e.Handled = $true } })
    $mList.Add_MouseDoubleClick({ if ($mList.SelectedItem) { $state.Action = 'use'; $state.Pick = $mList.SelectedItem.Tag; $dlg.DialogResult = $true } })
    $dlg.FindName('MUse').Add_Click({
        if (-not $mList.SelectedItem) { $mHint.Text = 'Search for the app, then pick it in the list first.'; return }
        $state.Action = 'use'; $state.Pick = $mList.SelectedItem.Tag; $dlg.DialogResult = $true
    })
    $dlg.FindName('MNone').Add_Click({ $state.Action = 'none'; $dlg.DialogResult = $true })
    $dlg.FindName('MExe').Add_Click({
        $pick = New-Object Microsoft.Win32.OpenFileDialog
        $pick.Title = "Which program is $($Row.Name)?"
        $pick.Filter = 'Programs (*.exe)|*.exe'
        $pick.InitialDirectory = $Row.FolderPath
        if ($pick.ShowDialog($dlg) -ne $true) { return }
        if (-not $pick.FileName.StartsWith($Row.FolderPath + '\', [StringComparison]::OrdinalIgnoreCase)) {
            $mHint.Text = "Pick a program inside $($Row.FolderPath)."
            return
        }
        $state.ExePath = $pick.FileName
        $state.Exe = $pick.FileName.Substring($Row.FolderPath.Length).TrimStart('\')
        & $showInfo
    })
    $dlg.Add_ContentRendered({ if ($mList.Items.Count -eq 0) { & $runSearch } })

    $null = $dlg.ShowDialog()
    $exeChanged = $state.Exe -and $state.Exe -ne $Row.ExeName
    if (-not $state.Action -and -not $exeChanged) { return }

    $entry = Get-PortableMapEntry -Key $Row.Key
    if ($exeChanged) { $entry.Exe = $state.Exe }
    switch ($state.Action) {
        'use' {
            $entry.Id = $state.Pick.Id; $entry.NotInWinget = $false
            $Row.Id = $state.Pick.Id; $Row.Source = 'winget'; $Row.Confirmed = $true; $Row.NotInWinget = $false
            $Row.Available = $state.Pick.Version; $Row.InstallerType = ''
            Write-AppLog "$($Row.Name) is now matched to $($state.Pick.Id).`r`n"
        }
        'none' {
            $entry.Id = ''; $entry.NotInWinget = $true
            $Row.Id = ''; $Row.Source = ''; $Row.Confirmed = $false; $Row.NotInWinget = $true; $Row.Available = ''
            Write-AppLog "$($Row.Name) is marked as not in winget, so it won't be checked.`r`n"
        }
    }
    Export-PortableMap
    Update-PortableRowFromDisk -Row $Row
    Update-PortableRowStatus -Row $Row
    $dataGrid.Items.Refresh()
    $script:detailsItem = $null
    Show-PackageDetail
}

# Background update: "winget download" fetches the new version (checking its hash),
# then a single-exe ("portable") download replaces the app's exe, and a zip is unpacked
# over the app's folder. Each file that gets replaced is copied to the backup folder
# first, and files the new version doesn't have (settings, for example) are left alone.
# Packages that only come as an installer are left for you to install.
$script:PortableUpdateScript = @'
param([string]$JobFile, [string]$Winget)
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }
$jobs = @(Get-Content -LiteralPath $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Get-YamlValue([string[]]$Lines, [string]$Name) {
    foreach ($l in $Lines) {
        if ($l -match "^\s*-?\s*$Name\s*:\s*(.+?)\s*$") { return $Matches[1].Trim().Trim('''', '"') }
    }
    return ''
}
function Save-OldCopy([string]$Path, [string]$Rel, [string]$BackupDir) {
    $target = Join-Path $BackupDir $Rel
    $dir = Split-Path -Parent $target
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null }
    Copy-Item -LiteralPath $Path -Destination $target -Force -ErrorAction Stop
}
function Get-NameRegex([string]$FileName) {
    # rufus-4.6.exe matches rufus-4.7.exe too.
    $parts = [regex]::Split($FileName, '\d+(?:\.\d+)+')
    return '^' + (($parts | ForEach-Object { [regex]::Escape($_) }) -join '\d+(?:\.\d+)+') + '$'
}

$n = 0
foreach ($j in $jobs) {
    $n++
    $backup = $null
    Write-Output ("@@STEP`t{0}`t{1}`t{2}" -f $n, $jobs.Count, $j.Name)
    Write-Output ''
    Write-Output ("===== Updating {0} ({1} of {2}): {3} -> {4} =====" -f $j.Name, $n, $jobs.Count, $j.OldVersion, $j.NewVersion)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('winget-update-manager-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    try {
        $dl = Join-Path $tmp 'download'
        New-Item -ItemType Directory -Path $dl -Force -ErrorAction Stop | Out-Null
        Write-Output "> winget download --id $($j.Id) --exact"
        & $Winget download --id $j.Id --exact --source winget --download-directory $dl --accept-package-agreements --accept-source-agreements --disable-interactivity 2>&1 |
            ForEach-Object { $t = [string]$_; if ($t.Trim()) { Write-Output "  $t" } }
        $files = @(Get-ChildItem -LiteralPath $dl -File -Recurse -ErrorAction SilentlyContinue)
        $yaml  = $files | Where-Object { $_.Extension -in '.yaml', '.yml' } | Select-Object -First 1
        $inst  = $files | Where-Object { $_.Extension -notin '.yaml', '.yml' } | Sort-Object Length -Descending | Select-Object -First 1
        if (-not $inst) { throw "winget didn't download anything (see above)." }
        $ylines = if ($yaml) { @(Get-Content -LiteralPath $yaml.FullName -Encoding UTF8) } else { @() }
        $type   = (Get-YamlValue $ylines 'InstallerType').ToLowerInvariant()
        $nested = (Get-YamlValue $ylines 'NestedInstallerType').ToLowerInvariant()
        if (-not $type) { $type = if ($inst.Extension -eq '.zip') { 'zip' } elseif ($inst.Extension -eq '.exe') { 'exe' } else { $inst.Extension.TrimStart('.') } }
        Write-Output "  Downloaded $($inst.Name) ($type$(if ($nested) { ", holding $nested" }))"

        $backup = Join-Path $j.BackupRoot ("{0} {1}" -f $j.Name, $(if ($j.OldVersion) { $j.OldVersion } else { 'old' }))
        $b = 2
        while (Test-Path -LiteralPath $backup) { $backup = Join-Path $j.BackupRoot ("{0} {1} ({2})" -f $j.Name, $j.OldVersion, $b); $b++ }
        $exeName = Split-Path -Leaf $j.Exe
        $exeRel  = $j.Exe.Substring($j.Folder.Length).TrimStart('\')

        if ($type -eq 'portable') {
            # One exe: it replaces the app's exe. A version in the old name (rufus-4.6.exe)
            # is swapped for the new one, otherwise the name stays the same.
            $newName = $exeName
            $verInName = [regex]::Match($exeName, '\d+(\.\d+)+')
            if ($verInName.Success -and $j.NewVersion) { $newName = $exeName.Replace($verInName.Value, $j.NewVersion) }
            $newPath = Join-Path (Split-Path -Parent $j.Exe) $newName
            Save-OldCopy -Path $j.Exe -Rel $exeRel -BackupDir $backup
            Copy-Item -LiteralPath $inst.FullName -Destination $newPath -Force -ErrorAction Stop
            if ($newPath -ne $j.Exe) { Remove-Item -LiteralPath $j.Exe -Force -ErrorAction Stop }
            Write-Output "  Replaced $exeRel$(if ($newName -ne $exeName) { " with $newName" }). The old one is in $backup"
            Write-Output ("@@DONE`t{0}`tok`t{1}" -f $j.Index, $newPath.Substring($j.Folder.Length).TrimStart('\'))
        } elseif ($type -eq 'zip' -and (-not $nested -or $nested -eq 'portable')) {
            $unz = Join-Path $tmp 'unzipped'
            [System.IO.Compression.ZipFile]::ExtractToDirectory($inst.FullName, $unz)
            # Find where the app's exe sits in the zip; that folder lines up with the app's folder.
            $exeDirRel = Split-Path -Parent $exeRel
            $pattern = Get-NameRegex $exeName
            $hit = @(Get-ChildItem -LiteralPath $unz -Recurse -File -Filter '*.exe' -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $pattern } | Sort-Object { $_.FullName.Length }) | Select-Object -First 1
            if (-not $hit) { throw "The download doesn't have $exeName in it, so it doesn't look like the same app layout. Nothing was changed." }
            $root = Split-Path -Parent $hit.FullName
            if ($exeDirRel) {
                foreach ($seg in @($exeDirRel.Split('\'))) { $root = Split-Path -Parent $root }
                if (-not $root -or -not $root.StartsWith($unz, [StringComparison]::OrdinalIgnoreCase)) {
                    $root = Split-Path -Parent $hit.FullName
                    $exeDirRel = ''
                }
            }
            $newFiles = @(Get-ChildItem -LiteralPath $root -Recurse -File -ErrorAction Stop)
            $replaced = 0; $added = 0
            foreach ($f in $newFiles) {
                $rel  = $f.FullName.Substring($root.Length).TrimStart('\')
                $dest = Join-Path $j.Folder $rel
                if (Test-Path -LiteralPath $dest) {
                    Save-OldCopy -Path $dest -Rel $rel -BackupDir $backup
                    $replaced++
                } else {
                    $added++
                }
                $destDir = Split-Path -Parent $dest
                if (-not (Test-Path -LiteralPath $destDir)) { New-Item -ItemType Directory -Path $destDir -Force -ErrorAction Stop | Out-Null }
                Copy-Item -LiteralPath $f.FullName -Destination $dest -Force -ErrorAction Stop
            }
            # The exe itself, when its name carries the version (app-1.2.exe -> app-1.3.exe).
            $newExe = if ($exeDirRel) { Join-Path (Join-Path $j.Folder $exeDirRel) $hit.Name } else { Join-Path $j.Folder $hit.Name }
            if ($hit.Name -ne $exeName -and (Test-Path -LiteralPath $j.Exe)) {
                Save-OldCopy -Path $j.Exe -Rel $exeRel -BackupDir $backup
                Remove-Item -LiteralPath $j.Exe -Force -ErrorAction Stop
            }
            Write-Output "  Unpacked into $($j.Folder): $replaced file(s) replaced, $added new. Replaced files are in $backup"
            Write-Output ("@@DONE`t{0}`tok`t{1}" -f $j.Index, $newExe.Substring($j.Folder.Length).TrimStart('\'))
        } else {
            $what = if ($nested) { "a zip holding a $nested installer" } else { "an installer ($type)" }
            Write-Output "  $($j.Name) only comes as $what, so it can't be copied into the folder. Nothing was changed."
            Write-Output "  Get it from the app's homepage (Details pane) or install it with Search."
            Write-Output ("@@DONE`t{0}`tinstaller`t{1}" -f $j.Index, $type)
        }
    } catch {
        Write-Output "  PROBLEM: $($_.Exception.Message)"
        if ($backup -and (Test-Path -LiteralPath $backup)) { Write-Output "  Anything already replaced has its old copy in $backup" }
        Write-Output ("@@DONE`t{0}`tfailed`t{1}" -f $j.Index, ($_.Exception.Message -replace '[\t\r\n]+', ' '))
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
'@

function Start-PortableUpdate {
    param([object[]]$Items)
    if (@($Items).Count -eq 0) {
        [void](Show-FriendlyDialog -Kind Info -Title 'Pick some apps first' -YesText 'Got it' `
            -Message "Click an app with ""Update available"" to select it. Hold Ctrl to pick a few, or Shift to pick a whole run of them.")
        return
    }
    $ready   = @($Items | Where-Object { $_.Status -like 'Update available*' -and $_.Status -notlike '*installer only*' })
    $skipped = @($Items | Where-Object { $_ -notin $ready })
    if ($ready.Count -eq 0) {
        $why = if (@($Items | Where-Object { $_.Status -like '*installer only*' }).Count -gt 0) {
            "winget only has an installer for that, which can't be copied into a folder. Get it from the app's homepage (Details pane) instead."
        } else { "None of the selected apps has an update waiting. Pick ones that say ""Update available""." }
        [void](Show-FriendlyDialog -Kind Info -Title 'Nothing to update' -YesText 'OK' -Message $why)
        return
    }

    # Suggested matches get confirmed here, so a wrong guess can't overwrite an app.
    $unconfirmed = @($ready | Where-Object { -not $_.Confirmed })
    if ($unconfirmed.Count -gt 0) {
        $ok = Show-FriendlyDialog -Kind Question -Title 'Are these the right apps?' `
            -Message "These were matched by name. If any is wrong, click Not now and fix it with Match Selected." `
            -Items @($unconfirmed | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Id = $_.Id } }) -ItemsTitle 'YOUR APP AND ITS WINGET PACKAGE' `
            -YesText 'Yes, they match' -NoText 'Not now'
        if (-not $ok) { return }
        foreach ($r in $unconfirmed) {
            $entry = Get-PortableMapEntry -Key $r.Key
            $entry.Id = $r.Id; $entry.NotInWinget = $false
            $r.Confirmed = $true
            Update-PortableRowStatus -Row $r
        }
        Export-PortableMap
        $dataGrid.Items.Refresh()
    }

    # Files in use can't be replaced.
    $running = @()
    try {
        foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
            $path = $null
            try { $path = $p.Path } catch { }
            if (-not $path) { continue }
            foreach ($r in $ready) {
                if ($path.StartsWith($r.FolderPath + '\', [StringComparison]::OrdinalIgnoreCase)) { $running += "$($r.Name) ($($p.ProcessName))" }
            }
        }
    } catch { }
    if ($running.Count -gt 0) {
        [void](Show-FriendlyDialog -Kind Warning -Title 'Close these first' -YesText 'OK' `
            -Message 'These are running, so their files can''t be replaced. Close them, then click Update Selected again.' `
            -Items @($running | Select-Object -Unique) -ItemsTitle 'STILL RUNNING')
        return
    }

    $backupRoot = Join-Path $script:PortableFolder '_Old versions'
    $note = "Winget downloads each new version and copies it into the app's folder. Every file it replaces is kept in $backupRoot first, and your settings files are left alone."
    if ($skipped.Count -gt 0) { $note += "`r`n`r`n$($skipped.Count) of the selected apps have no update to copy in, so they're skipped." }
    $confirm = Show-FriendlyDialog -Kind Question -Title 'Update these portable apps?' -Message $note `
        -Items @($ready | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Id = "$($_.Version) to $($_.Available)" } }) `
        -ItemsTitle $(if ($ready.Count -eq 1) { 'THIS APP' } else { "THESE $($ready.Count) APPS" }) -YesText 'Yes, update' -NoText 'Not now'
    if (-not $confirm) { return }

    $jobs = @($ready | ForEach-Object {
        [PSCustomObject]@{
            Index = $_.Index; Name = $_.Name; Id = $_.Id; Folder = $_.FolderPath; Exe = $_.ExePath
            OldVersion = $_.Version; NewVersion = $_.Available; BackupRoot = $backupRoot
        }
    })
    $txtLog.Clear()
    Start-PortableScript -Body $script:PortableUpdateScript -Jobs $jobs -Mode 'portableUpdate' `
        -StatusText 'Updating portable apps...' -LogPrefix "> Updating $($jobs.Count) portable app(s)"
}

function Complete-PortableUpdate {
    param([string[]]$Lines)
    Remove-PortableTemp
    $ok = 0; $installer = 0; $failed = 0
    foreach ($l in $Lines) {
        $p = $l.Split("`t")
        if ($p[0] -ne '@@DONE' -or $p.Count -lt 4) { continue }
        $row = $script:portableRows[[int]$p[1]]
        switch ($p[2]) {
            'ok' {
                $ok++
                # Keep a chosen exe pointing at the right file when its name changed.
                $entry = $script:portableMap[$row.Key]
                if ($entry -and $entry.Exe -and $entry.Exe -ne $p[3]) { $entry.Exe = $p[3]; Export-PortableMap }
                Update-PortableRowFromDisk -Row $row
            }
            'installer' { $installer++; $row.InstallerType = $p[3] }
            default     { $failed++ }
        }
        Update-PortableRowStatus -Row $row
    }
    $dataGrid.Items.Refresh()
    Update-ViewLabel
    $stillOld = @($script:portableRows | Where-Object { $_.Status -like 'Update available*' -and $_.Status -notlike '*installer only*' -and $_.Confirmed })
    Write-AppLog ("`r`n===== Portable update summary: {0} updated, {1} installer only, {2} with problems =====`r`n" -f $ok, $installer, $failed)
    foreach ($r in $stillOld) {
        Write-AppLog ("Note: {0} still reads as {1} after updating. Some apps don't put their real version in the exe; if it runs fine, it's the new one.`r`n" -f $r.Name, $r.Version)
    }
    $status = if ($failed -gt 0) { 'Some updates had problems - see the log.' } elseif ($ok -gt 0) { "Updated $ok portable app(s)." } else { 'Nothing was updated - see the log.' }
    Set-UiBusy -Busy $false -Status $status
}

# ---------------------------------------------------------------------------
# Cancel
# ---------------------------------------------------------------------------
function Request-Cancel {
    if (-not $script:proc -or $script:proc.HasExited) { return }
    $script:cancelRequested = $true
    $btnCancel.IsEnabled = $false
    $btnBusyCancel.IsEnabled = $false
    $txtStatus.Text = 'Cancelling...'
    Update-BusyCard -Title 'Stopping...' -Detail 'Ending winget and its installer'
    Stop-ProcessTree -Process $script:proc
}

function Complete-Cancel {
    $script:cancelRequested = $false
    switch ($script:mode) {
        'queue' {
            Write-AppLog "`r`n----- Cancelled -----`r`n"
            Add-QueueResult -Item $script:currentQueueItem -Status 'Cancelled'
            foreach ($remaining in $script:queue) { Add-QueueResult -Item $remaining -Status 'Skipped' -Note 'cancelled before it started' }
            $script:queue.Clear()
            Complete-PackageQueue
        }
        { $_ -in @('upgradeAll', 'import') } {
            Write-AppLog "`r`n----- Cancelled. Anything already finished stays installed/upgraded. -----`r`n"
            Invoke-ReopenClosedApp
            if ($chkRemoveDesktopIcons.IsChecked) { Start-DesktopWatch -Before $script:preShortcuts -RelatedNames $script:relatedNames }
            Start-UpdateCheck -KeepLog
        }
        'portableCheck' {
            Write-AppLog "`r`n----- Cancelled -----`r`n"
            Remove-PortableTemp
            foreach ($r in $script:portableRows) { if ($r.Status -eq 'Checking...') { $r.Status = 'Not checked' } }
            $dataGrid.Items.Refresh()
            Set-UiBusy -Busy $false -Status 'Stopped. No worries.'
        }
        'selfCheck' {
            # The list is already showing; the unchecked updates just aren't marked this time.
            Write-AppLog "`r`n----- Check stopped -----`r`n"
            Remove-PortableTemp
            Set-UiBusy -Busy $false -Status $script:selfCheckStatus
        }
        'portableUpdate' {
            Write-AppLog ("`r`n----- Cancelled. The app being updated may be only part-way done: its replaced files " +
                "are in $(Join-Path $script:PortableFolder '_Old versions'). -----`r`n")
            Remove-PortableTemp
            Set-UiBusy -Busy $false -Status 'Stopped. See the log about the app that was being updated.'
        }
        default {
            Write-AppLog "`r`n----- Cancelled -----`r`n"
            Set-UiBusy -Busy $false -Status 'Stopped. No worries.'
        }
    }
}

# ---------------------------------------------------------------------------
# Timers
# ---------------------------------------------------------------------------
$desktopWatchTimer.Add_Tick({
    if ($script:desktopWatchBefore) {
        Remove-NewDesktopShortcut -Before $script:desktopWatchBefore -RelatedNames $script:desktopWatchRelatedNames
    }
    $script:desktopWatchTicksLeft--
    if ($script:desktopWatchTicksLeft -le 0) {
        $desktopWatchTimer.Stop()
    }
})

$timer.Add_Tick({
    if ($pnlBusy.Visibility -eq 'Visible' -and $script:busyStart) {
        $elapsed = (Get-Date) - $script:busyStart
        $txtBusyTime.Text = if ($elapsed.TotalMinutes -ge 1) {
            'Working for {0}m {1:00}s' -f [math]::Floor($elapsed.TotalMinutes), $elapsed.Seconds
        } else { 'Working for {0}s' -f [math]::Floor($elapsed.TotalSeconds) }
    }

    # Upgrade All and Import print "(2/5) Found Google Chrome [Google.Chrome] ..." as they
    # go, which is enough to fill the bar step by step.
    # Read the output file once per tick and use it for both the progress card and the log.
    $soFar = Read-OutputFile -Path $script:tempOut
    if ($script:mode -in @('upgradeAll', 'import')) {
        if ($soFar) {
            $steps = [regex]::Matches($soFar, '\((\d+)/(\d+)\)\s+Found\s+(.+?)\s+\[')
            if ($steps.Count -gt 0) {
                $last  = $steps[$steps.Count - 1]
                $n     = [int]$last.Groups[1].Value
                $total = [int]$last.Groups[2].Value
                $verb  = if ($script:mode -eq 'import') { 'Installing' } else { 'Upgrading' }
                if ($total -gt 0) {
                    Update-BusyCard -Title "$verb $($last.Groups[3].Value)..." -Detail "Package $n of $total" -Percent ((($n - 1) / $total) * 100)
                }
            }
        }
    }

    # Portable app checks and updates report each app as "@@STEP<tab>n<tab>total<tab>name".
    if ($script:mode -in @('portableCheck', 'portableUpdate', 'selfCheck') -and $soFar) {
        $steps = [regex]::Matches($soFar, '(?m)^@@STEP\t(\d+)\t(\d+)\t([^\r\n]*)')
        if ($steps.Count -gt 0) {
            $last  = $steps[$steps.Count - 1]
            $n     = [int]$last.Groups[1].Value
            $total = [int]$last.Groups[2].Value
            $verb  = if ($script:mode -eq 'portableUpdate') { 'Updating' } else { 'Checking' }
            if ($total -gt 0) {
                Update-BusyCard -Title "$verb $($last.Groups[3].Value)..." -Detail "App $n of $total" -Percent ((($n - 1) / $total) * 100)
            }
        }
    }

    if ($script:streamToLog) {
        $content = $soFar
        if ($content -and $content.Length -gt $script:lastOutLength) {
            if ($script:mode -in @('portableCheck', 'portableUpdate', 'selfCheck')) {
                # Whole lines only, without the @@ lines meant for the app itself.
                $chunk = $content.Substring($script:lastOutLength)
                $cut   = $chunk.LastIndexOf("`n")
                $chunk = if ($cut -ge 0) { $chunk.Substring(0, $cut + 1) } else { '' }
                $script:lastOutLength += $chunk.Length
                Write-AppLog (Remove-PortableMarker $chunk)
            } else {
                Write-AppLog $content.Substring($script:lastOutLength)
                $script:lastOutLength = $content.Length
            }
        }
        $content = Read-OutputFile -Path $script:tempErr
        if ($content -and $content.Length -gt $script:lastErrLength) {
            Write-AppLog $content.Substring($script:lastErrLength)
            $script:lastErrLength = $content.Length
        }
    }

    if ($script:proc -and $script:proc.HasExited) {
        $timer.Stop()

        # One last read in case output landed between the final tick and exit.
        $finalContent = Read-OutputFile -Path $script:tempOut
        $errContent   = Read-OutputFile -Path $script:tempErr
        if ($script:streamToLog) {
            if ($finalContent -and $finalContent.Length -gt $script:lastOutLength) {
                Write-AppLog (Remove-PortableMarker $finalContent.Substring($script:lastOutLength))
            }
            if ($errContent -and $errContent.Length -gt $script:lastErrLength) {
                Write-AppLog $errContent.Substring($script:lastErrLength)
            }
        }

        Remove-Item -LiteralPath $script:tempOut, $script:tempErr -ErrorAction SilentlyContinue

        if ($script:cancelRequested) {
            Complete-Cancel
            return
        }

        $lines = @()
        if ($finalContent) { $lines = $finalContent -split "`r?`n" }
        $exitCode = $null
        try { $exitCode = $script:proc.ExitCode } catch { }
        $listFailed = $script:mode -in @('check', 'search', 'installed', 'pins') -and
                      (Test-WingetListFailed -Lines $lines -ExitCode $exitCode)
        $failedStatus = "winget couldn't get the list - see the log for why."
        if ($listFailed) {
            Write-AppLog ("`r`nwinget couldn't get the list (exit code 0x{0:X8}). Try Reset Sources or Diagnose Network.`r`n" -f [int]$exitCode)
        }

        switch ($script:mode) {
            'check' {
                $rows = @(ConvertFrom-WingetUpgradeTable -Lines $lines)
                Set-MissingSource -Rows $rows -Source $script:listSource
                $script:lastUpdateRows = $rows
                Set-SelfUpdateMark -Rows $rows
                Set-GridItem -Rows $rows -Mode 'updates' -Failed:$listFailed
                Set-UiBusy -Busy $false -Status $(if ($listFailed) { $failedStatus } elseif ($rows.Count -eq 0) { "All up to date - nothing to do!" } elseif ($rows.Count -eq 1) { '1 update ready to install.' } else { "$($rows.Count) updates ready to install." })
                if (-not $listFailed) { Write-AppLog "`r`n$($rows.Count) update(s) available.`r`n" }

                # Upgraded fine but still listed: the package's version in winget doesn't match the one
                # the app reports to Windows, so winget will keep offering it. Say so, rather than leaving
                # it looking like the upgrade failed.
                $stuck = @($rows | Where-Object { $script:JustUpgraded -contains $_.Id })
                foreach ($r in $stuck) {
                    Write-AppLog (("`r`nNote: {0} upgraded successfully but is still listed ({1} installed, {2} offered). " +
                        "The app reports a different version number to Windows than winget's listing uses, so winget " +
                        "will keep offering this update. It's safe to ignore - or select it and click Exclude Selected " +
                        "to stop it appearing, and Remove Exclusion later.`r`n") -f $r.Name, $r.Version, $r.Available)
                }
                if ($stuck.Count -gt 0) {
                    Set-UiBusy -Busy $false -Status "$($stuck[0].Name) is still listed after upgrading - see the note in the log."
                }
                $script:JustUpgraded = @()
                # Then say which apps winget can't update (checking any new ones first).
                if (-not $listFailed -and $rows.Count -gt 0) { Start-SelfUpdateCheck -Rows $rows }
            }
            'selfCheck' {
                Complete-SelfUpdateCheck -Lines $lines
            }
            'search' {
                $rows = @(ConvertFrom-WingetUpgradeTable -Lines $lines)
                Set-MissingSource -Rows $rows -Source $script:listSource
                Set-GridItem -Rows $rows -Mode 'search' -Failed:$listFailed
                Set-UiBusy -Busy $false -Status $(if ($listFailed) { $failedStatus } elseif ($rows.Count -eq 0) { "No luck finding '$($txtSearchQuery.Text.Trim())'." } else { "Found $($rows.Count) match(es) for '$($txtSearchQuery.Text.Trim())' - pick some and click Install Selected." })
                Write-AppLog "`r`n$($rows.Count) result(s) found. Select one or more (Ctrl+click / Shift+click) and click 'Install Selected' to install them.`r`n"
            }
            'installed' {
                $rows = @(ConvertFrom-WingetUpgradeTable -Lines $lines)
                Set-GridItem -Rows $rows -Mode 'installed' -Failed:$listFailed
                Set-UiBusy -Busy $false -Status $(if ($listFailed) { $failedStatus } else { "$($rows.Count) apps installed on this PC." })
                Write-AppLog "`r`n$($rows.Count) installed app(s) listed.`r`n"
            }
            'pins' {
                $rows = @(ConvertFrom-WingetUpgradeTable -Lines $lines)
                Set-GridItem -Rows $rows -Mode 'pins' -Failed:$listFailed
                Set-UiBusy -Busy $false -Status $(if ($listFailed) { $failedStatus } elseif ($rows.Count -eq 0) { 'No apps excluded - Upgrade All updates everything.' } else { "$($rows.Count) app(s) left alone by Upgrade All." })
                Write-AppLog "`r`n$($rows.Count) app(s) excluded from Upgrade All.`r`n"
            }
            'queue' {
                $techNote = ''
                if ($script:queueAction -eq 'upgrade' -and @($lines | Where-Object { $_ -match 'install technology is different|install technology mismatch' }).Count -gt 0) {
                    # winget won't swap the kind of installer an app was put in with (Microsoft
                    # Edge is the usual one). Remember it, so next time it's marked and skipped.
                    $qi = $script:currentQueueItem
                    $old = $script:selfUpdateCache[[string]$qi.Id]
                    $script:selfUpdateCache[[string]$qi.Id] = New-SelfUpdateEntry -Available ([string]$qi.Available) `
                        -Scope $(if ($old) { $old.Scope } else { '' }) -UpdatesItself $true -Reason 'technology' `
                        -InstalledKind $(if ($old) { $old.InstalledKind } else { '' }) -OfferedKind $(if ($old) { $old.OfferedKind } else { '' })
                    Export-SelfUpdateCache
                    $techNote = 'updates itself - winget has a different kind of installer for it'
                }
                Add-QueueResult -Item $script:currentQueueItem -Status 'Done' -ExitCode $exitCode -Note $techNote
                Start-NextQueuedPackage
            }
            { $_ -in @('upgradeAll', 'import') } {
                $what = if ($script:mode -eq 'import') { 'Import' } else { 'Upgrade All' }
                Write-AppLog "`r`n$what finished.`r`n"
                if (@($lines | Where-Object { $_ -match 'install technology mismatch' }).Count -gt 0) {
                    Write-AppLog ("`r`nNote: winget skipped an app because it only has a different kind of installer from the one the app " +
                        "was put on this PC with (Microsoft Edge is the usual one). Apps like this update themselves - they're marked " +
                        """Updates itself"" in the list.`r`n")
                }
                Invoke-ReopenClosedApp
                if ($chkRemoveDesktopIcons.IsChecked) { Start-DesktopWatch -Before $script:preShortcuts -RelatedNames $script:relatedNames }
                Write-AppLog "`r`nRefreshing list...`r`n"
                Start-UpdateCheck -KeepLog
            }
            'export' {
                $msg = if ($exitCode -eq 0) { 'Export finished.' } else { 'Export finished with errors - see the log.' }
                Write-AppLog "`r`n$msg`r`n"
                Set-UiBusy -Busy $false -Status $msg
            }
            'resetSources' {
                Write-AppLog "`r`nSources reset. Updating them now...`r`n"
                Start-SourceUpdate -KeepLog
            }
            'sourceUpdate' {
                Write-AppLog "`r`nSource update finished. Refreshing list...`r`n"
                Start-UpdateCheck -KeepLog
            }
            'portableCheck' {
                Complete-PortableCheck -Lines $lines
            }
            'portableUpdate' {
                Complete-PortableUpdate -Lines $lines
            }
            'diagnose' {
                if ($script:diagTemp) { Remove-Item -LiteralPath $script:diagTemp -ErrorAction SilentlyContinue }
                Set-UiBusy -Busy $false -Status 'Network check done - see the results below.'
            }
        }
    }
})

# ---------------------------------------------------------------------------
# Event handlers
# ---------------------------------------------------------------------------
$dataGrid.Add_SelectionChanged({
    Update-ActionButton
    # Restart the short pause; the details load once the selection settles.
    $detailsDelayTimer.Stop()
    $detailsDelayTimer.Start()
})

$dataGrid.Add_MouseDoubleClick({
    param($source, $e)
    # Only react to double-clicks on an actual row, not the column headers or scrollbar.
    try {
        $node = $e.OriginalSource
        while ($node -and -not ($node -is [System.Windows.Controls.DataGridRow])) {
            $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node)
        }
        if ($node) { Show-PackageDetail }
    } catch { }
})

$btnCheck.Add_Click({ Start-UpdateCheck })
$btnInstalled.Add_Click({ Start-ListInstalled })
$btnExcluded.Add_Click({ Start-PinList })
$btnCancel.Add_Click({ Request-Cancel })
$btnBusyCancel.Add_Click({ Request-Cancel })
$btnHomepage.Add_Click({ Open-Url -Url $script:HomepageUrl })
$btnReleaseNotes.Add_Click({ Open-Url -Url $script:ReleaseNotesUrl })

$txtFilter.Add_TextChanged({
    $script:filterText = $txtFilter.Text.Trim()
    Update-GridFilter
})
$btnClearFilter.Add_Click({ $txtFilter.Text = '' })

$btnUpgradeAll.Add_Click({
    $pending = @($script:lastUpdateRows)
    $intro = if ($pending.Count -eq 0) {
        "The last check didn't find anything to update, but winget can look again and update whatever it finds. Apps you've excluded are skipped."
    } else {
        "Winget will update every app it has an update for, one after another. Apps you've excluded are skipped."
    }
    $confirm = Show-FriendlyDialog -Kind Question -Title 'Update everything?' `
        -Message $intro `
        -Items $pending -ItemsTitle "FOUND IN THE LAST CHECK ($($pending.Count))" `
        -YesText 'Yes, update all' -NoText 'Not now'
    if ($confirm) {
        if ($chkRemoveDesktopIcons.IsChecked) {
            $script:preShortcuts = Get-DesktopShortcutSnapshot
            # Everything last listed as outdated is what's about to be upgraded, so only
            # shortcuts matching one of these names are candidates for removal afterwards.
            $script:relatedNames = @($script:lastUpdateRows | ForEach-Object { $_.Name })
        } else {
            $script:preShortcuts = $null
        }
        $src = Get-SourceArg
        # Match what the list shows: if it was built with --include-unknown, packages with
        # an "Unknown" installed version appear as outdated, and --all silently skips them
        # unless it's given the same flag.
        $extra = if ($chkIncludeUnknown.IsChecked) { '--include-unknown' } else { '' }
        # Apps that are open would make their own update fail: offer to close them first.
        $toCheck = @($pending | Where-Object { $s = Get-SelfUpdateEntry -Row $_; -not ($s -and $s.UpdatesItself) })
        $running = @(Get-RunningPackageApp -Items $toCheck)
        $txtLog.Clear()
        if ($running.Count -gt 0 -and (Confirm-CloseRunningApp -Running $running)) {
            $txtStatus.Text = 'Closing apps that are open...'
            Close-RunningPackageApp -Running $running
            Write-AppLog "`r`n"
        }
        Start-WingetOperation -Arguments "upgrade --all $extra $src --accept-package-agreements --accept-source-agreements --disable-interactivity" `
            -Mode 'upgradeAll' -StatusText 'Upgrading all packages...' -KeepLog
    }
})

$btnUpgradeSelected.Add_Click({
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Update these apps?' -YesText 'Yes, update' `
            -Question "Winget will update each one in turn. You can keep an eye on it in the log while it works.") {
        Start-PackageQueue -Items $items -Action 'upgrade'
    }
})

$btnInstallSelected.Add_Click({
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Install these apps?' -YesText 'Yes, install' `
            -Question "Winget will download and install each one in turn.") {
        Start-PackageQueue -Items $items -Action 'install'
    }
})

$btnUninstallSelected.Add_Click({
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Remove these apps?' -YesText 'Yes, remove' -NoText 'Keep them' -Danger `
            -Question "They'll be uninstalled from this PC. You can always install them again later from Search.") {
        Start-PackageQueue -Items $items -Action 'uninstall'
    }
})

$btnExcludeSelected.Add_Click({
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Leave these out of Upgrade All?' -YesText 'Yes, exclude' `
            -Question "Upgrade All will skip them from now on. You can still update them one at a time, and bring them back any time from Excluded Apps.") {
        Start-PackageQueue -Items $items -Action 'pin'
    }
})

$btnRemoveExclusion.Add_Click({
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Bring these back into Upgrade All?' -YesText 'Yes, include' `
            -Question "Upgrade All will update them along with everything else again.") {
        Start-PackageQueue -Items $items -Action 'unpin'
    }
})

$btnExport.Add_Click({
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title    = 'Export list of installed apps'
    $dialog.Filter   = 'winget app list (*.json)|*.json'
    $dialog.FileName = "winget-apps-$env:COMPUTERNAME-$(Get-Date -Format 'yyyyMMdd').json"
    if ($dialog.ShowDialog($window) -ne $true) { return }
    $path = $dialog.FileName
    Start-WingetOperation -Arguments "export -o `"$path`" $(Get-SourceArg) --accept-source-agreements --disable-interactivity" `
        -Mode 'export' -StatusText 'Exporting app list...'
})

$btnImport.Add_Click({
    $dialog = New-Object Microsoft.Win32.OpenFileDialog
    $dialog.Title  = 'Import a list of apps to install'
    $dialog.Filter = 'winget app list (*.json)|*.json|All files (*.*)|*.*'
    if ($dialog.ShowDialog($window) -ne $true) { return }
    $path = $dialog.FileName

    $ids = @()
    try {
        $json = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($source in @($json.Sources)) {
            foreach ($pkg in @($source.Packages)) { if ($pkg.PackageIdentifier) { $ids += $pkg.PackageIdentifier } }
        }
    } catch {
        [void](Show-FriendlyDialog -Kind Error -Title "That file didn't work" -YesText 'OK' `
            -Message "It couldn't be read as a winget app list. Pick a .json file made with Export List.`r`n`r`nDetails: $($_.Exception.Message)")
        return
    }
    if ($ids.Count -eq 0) {
        [void](Show-FriendlyDialog -Kind Info -Title 'That list is empty' -YesText 'OK' `
            -Message "There aren't any apps in that file, so there's nothing to install.")
        return
    }

    $confirm = Show-FriendlyDialog -Kind Question -Title 'Install the apps in this list?' `
        -Message "Winget will install everything in the list. Apps that are already on this PC are skipped." `
        -Items $ids -ItemsTitle "IN THE LIST ($($ids.Count))" -YesText 'Yes, install' -NoText 'Not now'
    if (-not $confirm) { return }

    if ($chkRemoveDesktopIcons.IsChecked) {
        $script:preShortcuts = Get-DesktopShortcutSnapshot
        # Package Ids like "Google.Chrome" still match shortcut names word by word.
        $script:relatedNames = $ids
    } else {
        $script:preShortcuts = $null
    }
    Start-WingetOperation -Arguments "import -i `"$path`" --ignore-unavailable --accept-package-agreements --accept-source-agreements --disable-interactivity" `
        -Mode 'import' -StatusText "Installing $($ids.Count) app(s) from list..."
})

$btnSaveLog.Add_Click({
    if ([string]::IsNullOrEmpty($txtLog.Text)) {
        [void](Show-FriendlyDialog -Kind Info -Title 'Nothing to save yet' -YesText 'Got it' `
            -Message "The log is empty. Run a check, search or install first, then save the log.")
        return
    }
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title    = 'Save log'
    $dialog.Filter   = 'Text file (*.txt)|*.txt|Log file (*.log)|*.log'
    $dialog.FileName = "winget-log-$env:COMPUTERNAME-$(Get-Date -Format 'yyyyMMdd-HHmmss').txt"
    if ($dialog.ShowDialog($window) -ne $true) { return }
    try {
        Set-Content -LiteralPath $dialog.FileName -Value $txtLog.Text -Encoding UTF8 -ErrorAction Stop
        $txtStatus.Text = "Log saved to $($dialog.FileName)"
    } catch {
        [void](Show-FriendlyDialog -Kind Error -Title "Couldn't save the log" -YesText 'OK' `
            -Message "Try a different folder.`r`n`r`nDetails: $($_.Exception.Message)")
    }
})

$btnResetSources.Add_Click({
    $confirm = Show-FriendlyDialog -Kind Warning -Title "Reset winget's sources?" `
        -Message ("This puts winget's app sources back to their defaults and refreshes them. It's the fix to try when searches fail with `"Failed when searching source`".`r`n`r`n" +
                  "If you've added any custom sources of your own, you'll need to add them again afterwards.") `
        -YesText 'Yes, reset' -NoText 'Cancel'
    if ($confirm) {
        Start-WingetOperation -Arguments 'source reset --force' `
            -Mode 'resetSources' -StatusText 'Resetting winget sources...'
    }
})

$btnDiagnose.Add_Click({ Start-NetworkDiagnostic })

$btnPortable.Add_Click({ Start-PortableCheck })
$btnPortableFolder.Add_Click({ if (Select-PortableFolder) { Start-PortableCheck } })
$btnPortableMatch.Add_Click({ Show-PortableMatchDialog -Row (@($dataGrid.SelectedItems) | Select-Object -First 1) })
$btnPortableUpdate.Add_Click({ Start-PortableUpdate -Items (Get-SelectedPackage) })

$btnSearch.Add_Click({ Start-SearchSoftware -Query $txtSearchQuery.Text })

$txtSearchQuery.Add_KeyDown({
    param($source, $e)
    if ($e.Key -eq 'Return') { Start-SearchSoftware -Query $txtSearchQuery.Text }
})
$txtSearchQuery.Add_PreviewKeyDown({
    param($source, $e)
    if ($e.Key -eq 'Escape' -and $txtSearchQuery.Text) { $e.Handled = $true; $txtSearchQuery.Clear() }
})
$btnClearSearch.Add_Click({ $txtSearchQuery.Clear(); [void]$txtSearchQuery.Focus() })

# ---------------------------------------------------------------------------
# About window - same look as the main window. It shares the main window's
# styles (merged in after loading, so they're referenced with DynamicResource),
# so the two can't drift apart.
# ---------------------------------------------------------------------------
$script:AboutWhatsNew = [ordered]@{
    $script:AppVersion = @(
        'A clear button (x) beside the search box under Find New Apps (Esc does the same), and one beside the search box in Match Selected'
    )
    '1.10' = @(
        'About shows where your settings are kept and links to the app''s GitHub page'
    )
    '1.09' = @(
        'Apps winget won''t update because it only has a different kind of installer for them (such as Microsoft Edge, which comes with Windows) are marked "Updates itself" too, with a note saying why and what to do'
    )
    '1.08' = @(
        'Apps that are open (such as TapMap in the system tray) are closed before they''re updated, if you say so, and opened again afterwards - their installers can''t replace files while they run'
    )
    '1.07' = @(
        'Choosing a folder opens Windows'' own Explorer-style folder window instead of the old Browse For Folder tree.'
    )
    '1.06' = @(
        'Apps winget can''t update (such as Docker Desktop installed just for you) are marked "Updates itself", with a note saying why and what to do',
        'Upgrade Selected leaves those apps alone instead of failing, and the summary explains a "no installer fits" result',
        'The log wraps long lines, so there''s no scrolling sideways to read them'
    )
    '1.05' = @(
        'Portable Apps: checks a folder of apps that run from a folder (not installed) for newer versions in winget',
        'Match Selected picks each app''s winget package once; Update Selected copies the new version in, keeping the old files in _Old versions'
    )
    '1.04' = @(
        'Slim rounded scrollbars, like the Home Launcher'
    )
    '1.03' = @(
        'A dark look: the Look button picks Light, Dark or the same as Windows',
        'Help: the Help button (or F1) explains every button, the options and what to do when winget has trouble'
    )
    '1.02' = @(
        'No exe any more: it runs as a script from a shortcut, so antivirus no longer flags it by mistake',
        'Pin it to the taskbar and the button keeps its own icon; it still asks for admin rights when it starts'
    )
    '1.01' = @(
        'The Details pane fills in by itself when you select an app - no Show Details button to click',
        'Details you have already looked at appear instantly, and the list stays usable while they load'
    )
    '1.00' = @(
        'First release in the new house style, with settings now in %APPDATA%\Winget Update Manager',
        'A failed check now says so, instead of showing "You''re all up to date"',
        'Desktop icon tidy-up is pickier, so it leaves unrelated new icons alone',
        'Search ignores characters that could upset the winget command line'
    )
}

function Show-AboutWindow {
    [xml]$aboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="About" Width="560" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <StackPanel Margin="16">
        <Border CornerRadius="20" Padding="16,12" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Image x:Name="AboutLogo" Width="76" Height="76" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock x:Name="AboutName" FontSize="22" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <Border CornerRadius="10" Background="#2B2341" Padding="10,3" Margin="0,6,0,0" HorizontalAlignment="Left">
                        <TextBlock x:Name="AboutVersion" Foreground="#FEFEFE" FontWeight="SemiBold"/>
                    </Border>
                </StackPanel>
            </Grid>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="16,14" Margin="0,14,0,0">
            <StackPanel>
                <TextBlock Text="WHAT IT DOES" Style="{DynamicResource CardTitle}"/>
                <TextBlock TextWrapping="Wrap" LineHeight="20">
                    A friendly front end for winget, the Windows Package Manager. Check for updates and
                    upgrade one app, several or everything at once; find and install new software; see and
                    uninstall what's installed; keep chosen apps out of bulk upgrades; and copy a set of apps
                    to another PC. It can also run unattended with -UpgradeAll for Task Scheduler or Intune.
                </TextBlock>
            </StackPanel>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="16,14" Margin="0,12,0,0">
            <StackPanel x:Name="AboutNew"/>
        </Border>

        <Grid Margin="2,14,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" VerticalAlignment="Center">
                <TextBlock x:Name="AboutFooter" Foreground="#5E5672" TextWrapping="Wrap"/>
                <TextBlock x:Name="AboutData" Foreground="#5E5672" TextWrapping="Wrap" Margin="0,2,0,0"/>
                <TextBlock Margin="0,2,0,0" TextWrapping="Wrap"><Hyperlink x:Name="AboutRepo" Foreground="#5B6CF0"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
                <TextBlock x:Name="AboutCopyright" Foreground="#8A80A0" FontSize="12" Margin="0,2,0,0" TextWrapping="Wrap"/>
            </StackPanel>
            <Button x:Name="AboutClose" Grid.Column="1" Content="Close" Tag="&#xE73E;" Style="{DynamicResource MintButton}"
                    Margin="12,0,0,0" IsDefault="True" IsCancel="True"/>
        </Grid>
    </StackPanel>
</Window>
'@

    $about = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $aboutXaml)))
    $about.Add_SourceInitialized({ Set-DarkTitleBar $this })
    # Share the main window's styles (buttons, cards, titles).
    $about.Resources.MergedDictionaries.Add($window.Resources)
    $about.Owner = $window
    if ($window.Icon) { $about.Icon = $window.Icon }

    $about.FindName('AboutLogo').Source   = $imgLogo.Source
    $about.Title = "About $($script:AppName)"
    $about.FindName('AboutName').Text     = $script:AppName
    $about.FindName('AboutVersion').Text  = "Version $script:AppVersion"
    $about.FindName('AboutCopyright').Text = "Copyright (c) 2026 Jason Rhodes - MIT licence"
    $about.FindName('AboutData').Text = "Your settings and lists are kept on this PC in $(Join-Path $env:APPDATA $script:AppName)"
    $repoUrl = 'https://github.com/jason4bury/Winget-Update-Manager'
    $about.FindName('AboutRepoText').Text = $repoUrl
    $about.FindName('AboutRepo').NavigateUri = [Uri]$repoUrl
    $about.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Open-Url -Url $e.Uri.AbsoluteUri; $e.Handled = $true })

    $wingetVersion = Get-WingetVersion
    $about.FindName('AboutFooter').Text = "winget $wingetVersion  -  running as Administrator"

    # "What's new" lists, newest first.
    $panel  = $about.FindName('AboutNew')
    $bullet = [string][char]0x2022
    $first  = $true
    foreach ($version in $script:AboutWhatsNew.Keys) {
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = if ($first) { "WHAT'S NEW IN V$version" } else { "ALSO NEW IN V$version" }
        $title.Style = $about.FindResource('CardTitle')
        if (-not $first) { $title.Margin = New-Object System.Windows.Thickness(2, 12, 0, 6) }
        [void]$panel.Children.Add($title)

        foreach ($line in $script:AboutWhatsNew[$version]) {
            $row = New-Object System.Windows.Controls.TextBlock
            $row.Text = "$bullet  $line"
            $row.TextWrapping = 'Wrap'
            $row.Margin = New-Object System.Windows.Thickness(4, 0, 0, 4)
            [void]$panel.Children.Add($row)
        }
        $first = $false
    }

    $about.FindName('AboutClose').Add_Click({ $about.Close() }.GetNewClosure())
    [void]$about.ShowDialog()
}

# ---------------------------------------------------------------------------
# Help window - the same look as About, sharing the main window's styles.
# ---------------------------------------------------------------------------
$script:HelpTopics = @(
    ,@('Updates', "Winget Update Manager checks for updates when it opens and lists the outdated apps. Upgrade All updates every one that isn't excluded; Upgrade Selected updates just the ones you pick (Ctrl+click or Shift+click to pick more than one). Check for Updates looks again.`n""Updates itself"" in the last column means winget lists an update but can't install it, for one of two reasons. The app was installed just for you while winget only has an installer for everyone (Docker Desktop is a common one), or winget only has a different kind of installer from the one the app was put on with (Microsoft Edge, which comes with Windows, is the usual one). Update those from inside the app itself; Upgrade All and Upgrade Selected leave them alone.`nIf an app you're updating is open (TapMap in the system tray, for example), you're asked whether to close it first. Its installer can't replace files while it runs. It's opened again when the updates finish.")
    ,@('Finding and installing apps', "Type in the search box and press Enter to search winget's sources, then Install Selected. Clear (the x beside it, or Esc) empties the search box. Installed Apps lists everything on the PC, including apps that didn't come from winget, and Uninstall Selected removes the ones you pick.")
    ,@('Keeping apps as they are', "Exclude Selected keeps the apps you pick out of Upgrade All. Exclusions are winget pins, so they also apply to winget upgrade --all and to unattended runs. Excluded Apps shows them, and lets you bring them back.")
    ,@('Moving to another PC', "Export List saves the apps on this PC to a file; Import List on the other PC installs them (winget export and winget import).")
    ,@('Portable apps', "For programs that run from a folder instead of being installed. Choose Folder picks the folder they're in (each app in its own folder inside it), then Check Portable Apps reads each app's version from its .exe and compares it with winget. Apps are matched to winget by name: a suggested match says ""check the match"" until you confirm it, either with Match Selected (which can also mark an app as not in winget, or pick a different .exe; the x beside its search box empties it) or when you update it.`nUpdate Selected downloads the new version with winget and copies it into the app's folder. Every file it replaces is kept in _Old versions inside your portable apps folder first, and settings files are left alone. Close the apps before updating. Apps that winget only has as an installer say ""installer only"" and are left for you to install.")
    ,@('Details and the log', "Select an app and the Details pane fills in by itself: publisher, licence, description, release notes and links. The log shows what winget is doing, with a progress card and a Cancel button that also stops the installer winget started. Save Log keeps a copy.")
    ,@('Options', "Include unknown versions: also list apps whose installed version winget can't read.`nSkip Microsoft Store source: leave Store apps out of checks and upgrades.`nTidy up new desktop icons: after installs and upgrades, remove new desktop icons whose names match the apps involved.")
    ,@('When winget has trouble', "Failed when searching source: try Reset Sources, then Diagnose Network, which also checks for a proxy or SSL inspection. Winget Update Manager needs administrator rights, so it asks when it starts.")
    ,@('Look and keys', "Look switches between Light, Dark and the same as Windows; the new look is used the next time it starts.`nF1  this help     Enter in the search box  search     Esc in the search box  empty it")
)
function Show-HelpWindow {
    [xml]$helpXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Help" Width="680" Height="640" MinWidth="480" MinHeight="400"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <DockPanel Margin="16">
        <Border DockPanel.Dock="Top" CornerRadius="20" Padding="16,12" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <StackPanel Orientation="Horizontal">
                <Image x:Name="HelpLogo" Width="54" Height="54" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="Help" FontSize="22" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <TextBlock Text="How Winget Update Manager works" Foreground="#FEFEFE"/>
                </StackPanel>
            </StackPanel>
        </Border>
        <Button x:Name="HelpClose" DockPanel.Dock="Bottom" HorizontalAlignment="Right" Content="Close" Tag="&#xE73E;" Style="{DynamicResource MintButton}"
                Margin="0,14,0,4" IsDefault="True" IsCancel="True"/>
        <ScrollViewer Margin="0,14,0,0" VerticalScrollBarVisibility="Auto">
            <StackPanel x:Name="HelpBody"/>
        </ScrollViewer>
    </DockPanel>
</Window>
'@
    $help = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $helpXaml)))
    $help.Add_SourceInitialized({ Set-DarkTitleBar $this })
    $help.Resources.MergedDictionaries.Add($window.Resources)
    $help.Owner = $window
    if ($window.Icon) { $help.Icon = $window.Icon }
    $help.Title = "Help - $($script:AppName) v$($script:AppVersion)"
    $help.FindName('HelpLogo').Source = $imgLogo.Source
    $body = $help.FindName('HelpBody')
    foreach ($t in $script:HelpTopics) {
        $card = New-Object System.Windows.Controls.Border
        $card.Style = $window.FindResource('CardBox')
        $card.Padding = New-Object System.Windows.Thickness 14, 12, 14, 12
        $card.Margin = New-Object System.Windows.Thickness 0, 0, 0, 10
        $stack = New-Object System.Windows.Controls.StackPanel
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = $t[0].ToUpper(); $title.Style = $window.FindResource('CardTitle')
        $text = New-Object System.Windows.Controls.TextBlock
        $text.Text = $t[1]; $text.TextWrapping = 'Wrap'; $text.LineHeight = 20
        [void]$stack.Children.Add($title); [void]$stack.Children.Add($text)
        $card.Child = $stack
        [void]$body.Children.Add($card)
    }
    $help.FindName('HelpClose').Add_Click({ $help.Close() })
    [void]$help.ShowDialog()
}

function Switch-Look {
    # Light -> Dark -> System -> Light. Saved straight away; used the next time it starts.
    $script:ThemeMode = switch ($script:ThemeMode) { 'Light' { 'Dark' } 'Dark' { 'System' } default { 'Light' } }
    Update-LookButton
    Export-AppSetting
    $word = switch ($script:ThemeMode) { 'Dark' { 'dark' } 'System' { 'the same as Windows' } default { 'light' } }
    Write-AppLog "Look set to $word. It's used the next time Winget Update Manager starts.`r`n"
}
function Update-LookButton {
    $btnLook.Content = switch ($script:ThemeMode) { 'Dark' { 'Dark' } 'System' { 'Auto' } default { 'Light' } }
}
Update-LookButton
$btnLook.Add_Click({ Switch-Look })
$btnHelp.Add_Click({ Show-HelpWindow })
$window.Add_PreviewKeyDown({ param($s, $e) if ($e.Key -eq 'F1') { Show-HelpWindow; $e.Handled = $true } })

$btnAbout.Add_Click({
    try {
        Show-AboutWindow
    } catch {
        # Never leave the About button doing nothing: fall back to a plain box.
        $wingetVersion = Get-WingetVersion
        [System.Windows.MessageBox]::Show(
            "$($script:AppName)`r`nVersion $script:AppVersion`r`n`r`n" +
            "A friendly front end for winget (Windows Package Manager).`r`n`r`n" +
            "winget $wingetVersion`r`n`r`n" +
            "(The styled About window couldn't open: $($_.Exception.Message))",
            "About $($script:AppName)", 'OK', 'Information') | Out-Null
    }
})

# Exit button and the window's own close (X) button go through the same check.
$btnExit.Add_Click({ $window.Close() })

$window.Add_Closing({
    param($source, $e)
    if ($script:proc -and -not $script:proc.HasExited) {
        $pending = $script:queue.Count
        $extra   = if ($pending -gt 0) { " The $pending app(s) still waiting in the queue won't be done either." } else { '' }
        $confirm = Show-FriendlyDialog -Kind Warning -Title 'Winget is still working' `
            -Message "If you close now, the current job is stopped part-way.$extra" `
            -YesText 'Close anyway' -NoText 'Keep going' -Danger
        if (-not $confirm) {
            $e.Cancel = $true
            return
        }
        Stop-ProcessTree -Process $script:proc
    }
    Export-AppSetting
    $script:queue.Clear()
    $timer.Stop()
    $desktopWatchTimer.Stop()
    $detailsDelayTimer.Stop()
    Stop-DetailLookup
    $leftovers = @($script:tempOut, $script:tempErr, $script:diagTemp, $script:portableTemp, $script:portableJobFile) | Where-Object { $_ }
    if ($leftovers) { Remove-Item -LiteralPath $leftovers -ErrorAction SilentlyContinue }
})

Import-AppSetting
Import-SelfUpdateCache
Limit-WindowToScreen
Update-ActionButton

# Kick off an initial check as soon as the window is shown.
$window.Add_ContentRendered({ Start-UpdateCheck })

$window.ShowDialog() | Out-Null
