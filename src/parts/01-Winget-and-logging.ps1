# Winget Update Manager, part 1 of 16: finding winget, logging, and reading winget's tables.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
        try { Add-Content -LiteralPath $script:cliLogPath -Value $Text -NoNewline -Encoding UTF8 } catch { }  # this is the log: nowhere else to report it (the console still gets the text)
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

    if (-not $Before -or $script:Demo) { return }   # demo: nothing was installed, so no icon is ever removed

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

    if ($script:Demo) {
        # Demo mode: the program asked for is never run. Made-up winget output goes into the
        # output file, and a cmd.exe that only exits stands in for the process, so the
        # app's timers see a job start and finish as usual.
        $script:DemoRuns = @($script:DemoRuns) + "$(Split-Path -Leaf $FilePath) $Arguments"
        [System.IO.File]::WriteAllText($OutFile, (Get-DemoWingetOutput -Arguments $Arguments), (New-Object System.Text.UTF8Encoding($false)))
        $stand = New-Object System.Diagnostics.ProcessStartInfo
        $stand.FileName        = Join-Path $env:SystemRoot 'System32\cmd.exe'
        $stand.Arguments       = '/d /c exit 0'
        $stand.UseShellExecute = $false
        $stand.CreateNoWindow  = $true
        $standIn = [System.Diagnostics.Process]::Start($stand)
        $script:DemoStandIns = @($script:DemoStandIns) + $standIn.Id
        return $standIn
    }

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
        Write-AppLog "Couldn't run $(Split-Path -Leaf $FilePath) $($Arguments): $($_.Exception.Message)`r`n"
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
    } catch { }  # best effort: the process may already have ended
}

# ---------------------------------------------------------------------------
# Demo mode: made-up winget answers (see -Demo in ..\Winget-Update-Manager.ps1).
# Made-up packages from made-up publishers (Contoso, Fabrikam, Northwind are
# Microsoft's own example company names); links go to example.com.
# ---------------------------------------------------------------------------
$script:DemoRuns = @()
$script:DemoStandIns = @()   # process ids of the cmd.exe stand-ins (tools\Test-Demo.ps1 checks them)
$script:DemoPackages = @(
    [PSCustomObject]@{ Name = 'Contoso Browser';      Id = 'Contoso.Browser';       Version = '118.0.2';  Available = '119.0.1'; Publisher = 'Contoso Ltd';    Licence = 'Freeware'; About = 'A made-up web browser for the demo. Fast, tidy and entirely imaginary.' }
    [PSCustomObject]@{ Name = 'Demo Photo Editor';    Id = 'DemoSoft.PhotoEditor';  Version = '4.2.0';    Available = '4.3.1';   Publisher = 'DemoSoft';       Licence = 'MIT';      About = 'A made-up photo editor: crop, straighten and brighten pictures. It only exists in this demo.' }
    [PSCustomObject]@{ Name = 'Example Music Player'; Id = 'Example.MusicPlayer';   Version = '2.7.14';   Available = '3.0.5';   Publisher = 'Example Audio';  Licence = 'GPL-3.0';  About = 'A made-up music player with playlists and a sleep timer.' }
    [PSCustomObject]@{ Name = 'Fabrikam Notes';       Id = 'Fabrikam.Notes';        Version = '1.143.1';  Available = '1.145.2'; Publisher = 'Fabrikam Inc';   Licence = 'Freeware'; About = 'A made-up notes app that keeps your lists in one place.' }
    [PSCustomObject]@{ Name = 'Northwind Backup';     Id = 'Northwind.Backup';      Version = '7.6.10';   Available = '7.7.0';   Publisher = 'Northwind Software'; Licence = 'Proprietary'; About = 'A made-up backup tool that copies your folders to another drive every night. Nothing in this demo is real, so nothing is backed up either.' }
    [PSCustomObject]@{ Name = 'Sample Zip Tool';      Id = 'Sample.ZipTool';        Version = '23.01';    Available = '24.08';   Publisher = 'Sample Labs';    Licence = 'LGPL-2.1'; About = 'A made-up tool for packing and unpacking zip files.' }
    [PSCustomObject]@{ Name = 'Demo Text Editor';     Id = 'DemoSoft.TextEditor';   Version = '8.6.9';    Available = '';        Publisher = 'DemoSoft';       Licence = 'GPL-2.0';  About = 'A made-up text editor, already up to date.' }
    [PSCustomObject]@{ Name = 'Example Video Player'; Id = 'Example.VideoPlayer';   Version = '3.0.21';   Available = '';        Publisher = 'Example Video';  Licence = 'GPL-2.0';  About = 'A made-up video player, already up to date.' }
)

# The winget packages of the demo's made-up portable apps (the Portable tab). They only answer
# "winget show" and "winget search", so they never turn up in the Updates or Installed lists.
$script:DemoPortablePackages = @(
    [PSCustomObject]@{ Name = 'Pixel Painter';        Id = 'DemoSoft.PixelPainter'; Version = '2.5.1';    Available = '';        Publisher = 'DemoSoft';       Licence = 'MIT';      InstallerType = 'portable (zip)'; About = 'A made-up paint program that runs from its own folder.' }
    [PSCustomObject]@{ Name = 'Sample Screen Ruler';  Id = 'Sample.ScreenRuler';    Version = '1.8.2';    Available = '';        Publisher = 'Sample Labs';    Licence = 'Freeware'; InstallerType = 'portable';       About = 'A made-up ruler for measuring things on the screen.' }
    [PSCustomObject]@{ Name = 'Contoso Disk Viewer';  Id = 'Contoso.DiskViewer';    Version = '6.0.0';    Available = '';        Publisher = 'Contoso Ltd';    Licence = 'Freeware'; InstallerType = 'inno';           About = 'A made-up tool that shows what fills your drives. Its newest version only comes as an installer.' }
    [PSCustomObject]@{ Name = 'Fabrikam Clipboard';   Id = 'Fabrikam.Clipboard';    Version = '3.2.0';    Available = '';        Publisher = 'Fabrikam Inc';   Licence = 'MIT';      InstallerType = 'portable';       About = 'A made-up clipboard history tool, already up to date.' }
)

function Format-DemoTable {
    # A column-aligned table laid out the way winget prints one.
    param([string[]]$Columns, [object[]]$Rows, [string]$Footer)
    $widths = foreach ($c in $Columns) { [Math]::Max($c.Length, (@($Rows | ForEach-Object { ([string]$_.$c).Length }) + 0 | Measure-Object -Maximum).Maximum) + 1 }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add(((0..($Columns.Count - 1) | ForEach-Object { $Columns[$_].PadRight($widths[$_]) }) -join '').TrimEnd())
    $lines.Add('-' * (($widths | Measure-Object -Sum).Sum))
    foreach ($r in $Rows) { $lines.Add(((0..($Columns.Count - 1) | ForEach-Object { ([string]$r.($Columns[$_])).PadRight($widths[$_]) }) -join '').TrimEnd()) }
    if ($Footer) { $lines.Add($Footer) }
    return ($lines -join "`r`n")
}

function Get-DemoWingetOutput {
    # What winget would print for these arguments, made up. Nothing is run.
    param([string]$Arguments)
    $note = "(Demo mode: made-up packages. winget was not run, and nothing was installed, upgraded or removed.)`r`n`r`n"
    $a = $Arguments.Trim()
    $withSource = { param($rows) @($rows | ForEach-Object { $_ | Select-Object Name, Id, Version, Available, @{ n = 'Source'; e = { 'winget' } } }) }
    switch -Regex ($a) {
        '^--version'   { return 'v1.12.000 (demo)' }
        '^show\b' {
            $id = if ($a -match '--id\s+"?([^"\s]+)') { $Matches[1] } else { '' }
            $p = @($script:DemoPackages) + @($script:DemoPortablePackages) | Where-Object { $_.Id -eq $id } | Select-Object -First 1
            if (-not $p) { return 'No package found matching input criteria.' }
            $ver = if ($p.Available) { $p.Available } else { $p.Version }
            $slug = $p.Id.ToLower().Replace('.', '-')
            return (@("Found $($p.Name) [$($p.Id)]", "Version: $ver", "Publisher: $($p.Publisher)", "Author: $($p.Publisher)",
                      "Homepage: https://example.com/$slug", "License: $($p.Licence)", "Copyright: Copyright (c) 2026 $($p.Publisher) (made up)",
                      'Description:', "  $($p.About)", "Release Notes Url: https://example.com/$slug/release-notes", 'Tags:', '  demo', '  example',
                      'Installer:', "  Installer Type: $(if ($p.PSObject.Properties['InstallerType']) { $p.InstallerType } else { 'exe' })") -join "`r`n")
        }
        '^upgrade\s+--id|^upgrade\s+--all|^install\b|^uninstall\b|^pin\s+(add|remove)|^import\b|^export\b|^source\b' {
            return $note + 'Demo: nothing to do.'
        }
        '^upgrade\b' {
            $rows = & $withSource @($script:DemoPackages | Where-Object Available)
            return $note + (Format-DemoTable -Columns 'Name', 'Id', 'Version', 'Available', 'Source' -Rows $rows -Footer "$($rows.Count) upgrades available.")
        }
        '^list\b' {
            $rows = & $withSource $script:DemoPackages
            return $note + (Format-DemoTable -Columns 'Name', 'Id', 'Version', 'Available', 'Source' -Rows $rows)
        }
        '^pin\s+list' { return $note + 'There are no pins configured.' }
        '^search\b' {
            $q = if ($a -match '^search\s+"([^"]*)"') { $Matches[1] } else { '' }
            $rows = @(& $withSource @(@($script:DemoPackages) + @($script:DemoPortablePackages) | Where-Object { $_.Name -like "*$q*" -or $_.Id -like "*$q*" }) | Select-Object Name, Id, @{ n = 'Version'; e = { if ($_.Available) { $_.Available } else { $_.Version } } }, Source)
            if (-not $rows.Count) { return $note + 'No package found matching input criteria.' }
            return $note + (Format-DemoTable -Columns 'Name', 'Id', 'Version', 'Source' -Rows $rows)
        }
        default { return $note + 'Demo: nothing was run.' }
    }
}

