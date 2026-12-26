# Winget Update Manager, part 11 of 16: closing and reopening apps that are open while they update.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
    if (-not $Items -or $script:Demo) { return $found }   # demo: never closes a real app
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
    } catch {
        Write-AppLog "Couldn't check which apps are open: $($_.Exception.Message)`r`n"
        return $found
    }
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
            } catch { }  # it may have closed already; the next step makes sure
        }
        $deadline = (Get-Date).AddSeconds(5)
        while ((Get-Date) -lt $deadline -and @($ids | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0) {
            Start-Sleep -Milliseconds 250
        }
        foreach ($id in $ids) { try { Stop-Process -Id $id -Force -ErrorAction Stop } catch { } }  # best effort: it may have closed already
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

