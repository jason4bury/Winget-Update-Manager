# Winget Update Manager, part 12 of 16: Portable Apps.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
# Since v1.16 there are other places an update can come from, for apps winget
# only has as an installer (or doesn't have at all):
#   GitHub          the project's latest release, when it has a Windows zip (or
#                   a single exe); unpacked the same way as a winget zip.
#   PortableApps.com packages (App\AppInfo\appinfo.ini): the version on the
#                   app's portableapps.com page; its installer is opened with the
#                   folder filled in (those installers can't run silently).
#   Its own updater updater.bat, AutoUpdater2.exe and the like, run as they are.
#   Download page   anything else with a newer version: its homepage is opened.
# ---------------------------------------------------------------------------
$script:PortableFolder     = ''
$script:portableMapPath    = Join-Path $env:APPDATA "$($script:AppName)\portable-apps.json"
$script:portableMap        = @{}
$script:portableRows       = @()
$script:portableTemp       = $null
$script:portableJobFile    = $null

# Exes that are never an app's main program (uninstallers, updaters, helpers, bundled tools).
$script:portableHelperPattern = '^(unins\d*|uninstall.*|.*uninst|.*updater.*|.*autoupdate.*|update|elevate|elevator|.*helper|.*svc|.*service|.*-cli|.*crashreport.*|ffmpeg|ffprobe|ffplay|yt-dlp|youtube-dl|7z|7za|curl|wget|aria2c)$'

# An app's own updater, in the top of its folder: MPV's updater.bat, EMDB's AutoUpdater2.exe.
$script:portableUpdaterPattern = '^(updater|update|auto-?updater\d*|check ?for ?updates?)\.(bat|cmd|exe)$'

# Well-known apps that publish a Windows zip on GitHub, by folder or product name (as
# ConvertTo-MatchKey writes it). Others are found from the GitHub link in their winget
# package, or typed in under Match Selected.
$script:PortableKnownRepos = @{
    'feishin'            = 'jeffvli/feishin'
    'dbbrowserforsqlite' = 'sqlitebrowser/sqlitebrowser'
    'dbeaver'            = 'dbeaver/dbeaver'
    'managarr'           = 'Dark-Alex-17/managarr'
    'fastfetch'          = 'fastfetch-cli/fastfetch'
    'ventoy'             = 'ventoy/Ventoy'
    'crystaldiskinfo'    = 'hiyohiyo/CrystalDiskInfo'
    'crystaldiskmark'    = 'hiyohiyo/CrystalDiskMark'
    'keepassxc'          = 'keepassxreboot/keepassxc'
    'rufus'              = 'pbatard/rufus'
    'ytdlp'              = 'yt-dlp/yt-dlp'
    'notepadplusplus'    = 'notepad-plus-plus/notepad-plus-plus'
    'sharex'             = 'ShareX/ShareX'
}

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
                Repo = [string]$p.Value.Repo; Asset = [string]$p.Value.Asset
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
        $script:portableMap[$Key] = [PSCustomObject]@{ Id = ''; Exe = ''; NotInWinget = $false; Repo = ''; Asset = '' }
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
    try { $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($Exe.FullName) } catch { }  # no version info: the names are tried next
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
    # Packages made by PortableApps.com (their Homepage is on portableapps.com) can be checked
    # there; PackageVersion is the one to compare, as it counts the "Rev" too (3.2.6 Rev 3 = 3.2.6.3).
    $paId = ''; $paPage = ''; $paPackage = ''; $paDisplay = ''
    $appInfo = Join-Path $Exe.DirectoryName 'App\AppInfo\appinfo.ini'
    if (Test-Path -LiteralPath $appInfo) {
        try {
            $ini = Get-Content -LiteralPath $appInfo -ErrorAction Stop
            $iniValue = { param($Key) (($ini | Where-Object { $_ -match "^\s*$Key\s*=" } | Select-Object -First 1) -replace '^[^=]*=\s*', '').Trim() }
            $display = & $iniValue 'DisplayVersion'
            $package = & $iniValue 'PackageVersion'
            $appName = & $iniValue 'Name'
            $v = Get-VersionText $display -AllowPlain
            if (-not $v) { $v = Get-VersionText $package -AllowPlain }
            if ($v) { $version = $v }
            if ($appName) { $productName = ($appName -replace '(?i)\s*,?\s*Portable(\s+Edition)?', '').Trim() }
            $iniHome = & $iniValue 'Homepage'
            if ($iniHome -match '(?i)^(https?://)?(www\.)?portableapps\.com/') {
                $paId = & $iniValue 'AppID'
                $paPage = if ($iniHome -match '^https?://') { $iniHome } else { "https://$iniHome" }
                $paPackage = Get-VersionText $package
                $paDisplay = $display
                if (-not $paPackage) { $paPackage = $version }
            }
        } catch { }  # optional file: the exe's own version is used instead
    }
    return [PSCustomObject]@{
        PaId        = $paId
        PaPage      = $paPage
        PaPackage   = $paPackage
        PaDisplay   = $paDisplay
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
        $Row.PaId = $info.PaId; $Row.PaPage = $info.PaPage; $Row.PaPackage = $info.PaPackage
        # PortableApps.com packages show their version as the site writes it (2.24 Rev 2).
        if ($info.PaDisplay) { $Row.Version = $info.PaDisplay }
    } else {
        $Row.ExePath = ''; $Row.ExeName = ''; $Row.Version = ''; $Row.ProductName = ''; $Row.Company = ''; $Row.Description = ''
        $Row.PaId = ''; $Row.PaPage = ''; $Row.PaPackage = ''
    }
    $Row.SelfUpdater = Get-PortableSelfUpdater -Folder $Row.FolderPath
    $Row.Query    = Get-PortableSearchName $Row.Key
    $alt          = Get-PortableSearchName $Row.ProductName
    $Row.AltQuery = if ($alt -and (ConvertTo-MatchKey $alt) -ne (ConvertTo-MatchKey $Row.Query)) { $alt } else { '' }
}

function New-PortableRow {
    # One app in the list. Every field is here from the start: PowerShell can't add one later.
    param([string]$Name, [string]$FolderPath, [int]$Index)
    return [PSCustomObject]@{
        Name = $Name; Id = ''; Version = ''; Available = ''; Source = ''; Status = ''; SourceText = ''
        Index = $Index; Key = $Name; FolderPath = $FolderPath; ExePath = ''; ExeName = ''
        ProductName = ''; Company = ''; Description = ''; Query = ''; AltQuery = ''
        Confirmed = $false; NotInWinget = $false; InstallerType = ''; Hits = @(); Homepage = ''
        Kind = ''; Checked = $false
        Repo = ''; RepoConfirmed = $false; AssetPattern = ''; GhVersion = ''; GhAsset = ''; GhUrl = ''; GhPage = ''; GhError = ''
        PaId = ''; PaPage = ''; PaPackage = ''; PaVersion = ''; PaFile = ''; PaError = ''
        SelfUpdater = ''
    }
}

function Get-PortableSelfUpdater {
    # The app's own updater in the top of its folder (relative path), or "yt-dlp.exe -U" for
    # a folder that has yt-dlp and nothing else to update it. '' when there's none.
    param([string]$Folder)
    $files = @(Get-ChildItem -LiteralPath $Folder -File -ErrorAction SilentlyContinue)
    $hit = $files | Where-Object { $_.Name -match $script:portableUpdaterPattern } |
        Sort-Object { if ($_.Extension -eq '.bat' -or $_.Extension -eq '.cmd') { 0 } else { 1 } } | Select-Object -First 1
    if ($hit) { return $hit.Name }
    if ($files | Where-Object { $_.Name -eq 'yt-dlp.exe' }) { return 'yt-dlp.exe -U' }
    return ''
}

function Get-PortableKnownRepo {
    # A GitHub project from the built-in list, by folder name or product name.
    param($Row)
    foreach ($k in @((ConvertTo-MatchKey $Row.Query), (ConvertTo-MatchKey $Row.AltQuery), (ConvertTo-MatchKey $Row.Key))) {
        if ($k -and $script:PortableKnownRepos.ContainsKey($k)) { return $script:PortableKnownRepos[$k] }
    }
    return ''
}

function ConvertTo-GitHubRepo {
    # "https://github.com/jeffvli/feishin/releases" or "jeffvli/feishin" -> "jeffvli/feishin".
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = $Text.Trim()
    $m = [regex]::Match($t, '(?i)github\.com/([A-Za-z0-9][\w\-\.]*)/([\w\-\.]+)')
    if (-not $m.Success) { $m = [regex]::Match($t, '^([A-Za-z0-9][\w\-\.]*)/([\w\-\.]+)/?$') }
    if (-not $m.Success) { return '' }
    $repo = $m.Groups[2].Value -replace '\.git$', ''
    if ($m.Groups[1].Value -in @('orgs', 'sponsors', 'topics', 'apps', 'marketplace') -or -not $repo) { return '' }
    return "$($m.Groups[1].Value)/$repo"
}

function Get-PortableApp {
    param([string]$Root)
    $rows = @()
    $dirs = @(Get-ChildItem -LiteralPath $Root -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notlike '_*' -and $_.Name -notlike '.*' } | Sort-Object Name)
    foreach ($d in $dirs) {
        $row = New-PortableRow -Name $d.Name -FolderPath $d.FullName -Index $rows.Count
        Update-PortableRowFromDisk -Row $row
        $entry = $script:portableMap[$d.Name]
        if ($entry -and $entry.NotInWinget) {
            $row.NotInWinget = $true
        } elseif ($entry -and $entry.Id) {
            $row.Id = $entry.Id; $row.Source = 'winget'; $row.Confirmed = $true
        }
        if ($entry -and $entry.Repo) {
            $row.Repo = $entry.Repo; $row.RepoConfirmed = $true; $row.AssetPattern = [string]$entry.Asset
        } elseif (-not $row.NotInWinget -and -not $row.PaPage) {
            # "Not in winget" (with no GitHub project) means: don't check this app at all.
            $row.Repo = Get-PortableKnownRepo -Row $row
        }
        $row.Status = if (-not $row.ExePath) { 'No program found' }
                      elseif ($row.NotInWinget -and -not $row.Repo) { if ($row.SelfUpdater) { 'Has its own updater' } else { 'Not in winget' } }
                      else { 'Checking...' }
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

function ConvertFrom-PaVersion {
    # PortableApps.com writes "3.2.6 Rev 3" where the package says 3.2.6.3, and "2.24 Rev 2"
    # where it says 2.24.0.2: the Rev is the fourth part.
    param([string]$Text)
    $m = [regex]::Match([string]$Text, '(\d+(?:\.\d+)*)\s*Rev\s*(\d+)', 'IgnoreCase')
    if (-not $m.Success) { return (Get-VersionText $Text -AllowPlain) }
    $parts = @($m.Groups[1].Value.Split('.'))
    while ($parts.Count -lt 3) { $parts += '0' }
    return (($parts[0..2] -join '.') + '.' + $m.Groups[2].Value)
}

function Update-PortableRowStatus {
    # Works out where an app's update comes from (Kind) and what the list says about it.
    # Kind: winget, github (both copied in), portableapps (its installer is opened),
    # self (its own updater is run), page (its download page is opened), or '' (nothing to do).
    param($Row)
    $Row.Kind = ''; $Row.SourceText = ''
    if (-not $Row.ExePath) { $Row.Status = 'No program found'; return }
    $self = {
        $Row.Kind = 'self'; $Row.SourceText = 'Its own updater'
        $Row.Status = 'Has its own updater'
    }

    # PortableApps.com packages: their page has the version, their installer does the update.
    if ($Row.PaPage -and -not $Row.NotInWinget) {
        $Row.SourceText = 'PortableApps.com'; $Row.Homepage = $Row.PaPage
        if (-not $Row.PaVersion) {
            $Row.Status = if ($Row.PaError) { "Couldn't read PortableApps.com" } elseif ($Row.Checked) { 'Not on PortableApps.com' } else { 'Not checked' }
            $Row.Kind = 'page'
            return
        }
        $Row.Available = $Row.PaVersion
        $cmp = Compare-PortableVersion -Local $Row.PaPackage -Latest (ConvertFrom-PaVersion $Row.PaVersion)
        if ($null -eq $cmp) { $Row.Status = "Can't compare versions"; $Row.Kind = 'page' }
        elseif ($cmp -eq -1) { $Row.Status = 'Update available (opens its installer)'; $Row.Kind = 'portableapps' }
        else { $Row.Status = 'Up to date' }
        return
    }

    # What winget says, as before.
    $wText = ''; $wCmp = $null; $wCopyable = $false
    if (-not $Row.NotInWinget -and $Row.Id -and $Row.Available -and $Row.Source -eq 'winget') {
        $wCmp = Compare-PortableVersion -Local $Row.Version -Latest $Row.Available
        $wCopyable = -not $Row.InstallerType -or $Row.InstallerType -in @('portable', 'zip', 'zip/portable')
        $wText = if (-not $Row.Version) { 'No version in the exe' }
                 elseif ($null -eq $wCmp) { "Can't compare versions" }
                 elseif ($wCmp -eq -1) { if ($wCopyable) { 'Update available' } else { 'Update available (installer only)' } }
                 else { 'Up to date' }
    }
    if ($wText -eq 'Update available') {
        $Row.Kind = 'winget'; $Row.SourceText = "winget: $($Row.Id)"
        $Row.Status = if ($Row.Confirmed) { $wText } else { "$wText - check the match" }
        return
    }

    # GitHub, for apps winget can't copy in (or doesn't know).
    if ($Row.Repo -and $Row.GhVersion) {
        $Row.SourceText = "GitHub: $($Row.Repo)"
        $Row.Available = $Row.GhVersion
        $cmp = Compare-PortableVersion -Local $Row.Version -Latest $Row.GhVersion
        $text = if (-not $Row.Version) { 'No version in the exe' }
                elseif ($null -eq $cmp) { "Can't compare versions" }
                elseif ($cmp -eq -1) { if ($Row.GhUrl) { 'Update available' } else { 'Update available (no zip on GitHub)' } }
                else { 'Up to date' }
        if ($text -eq 'Update available') { $Row.Kind = 'github' }
        elseif ($text -like 'Update available*') { $Row.Kind = 'page'; $Row.Homepage = $Row.GhPage }
        elseif ($text -ne 'Up to date' -and $Row.SelfUpdater) { & $self; return }
        if (-not $Row.RepoConfirmed) { $text = "$text - check the match" }
        $Row.Status = $text
        return
    }

    if ($wText) {
        $Row.SourceText = "winget: $($Row.Id)"
        if ($wText -eq 'Up to date') { $Row.Status = if ($Row.Confirmed) { $wText } else { "$wText - check the match" }; return }
        if ($Row.SelfUpdater) { & $self; return }
        if ($wText -like 'Update available*') { $Row.Kind = 'page' }
        $Row.Status = if ($Row.Confirmed) { $wText } else { "$wText - check the match" }
        return
    }
    if ($Row.SelfUpdater) { & $self; return }
    if ($Row.NotInWinget) { $Row.Status = 'Not in winget'; $Row.Id = ''; $Row.Source = ''; $Row.Available = ''; return }
    if ($Row.Repo -and $Row.GhError) { $Row.SourceText = "GitHub: $($Row.Repo)"; $Row.Status = "Couldn't read GitHub"; return }
    if (-not $Row.Id) { $Row.Status = 'No match - use Match Selected'; return }
    $Row.SourceText = "winget: $($Row.Id)"
    $Row.Status = if ($Row.Confirmed) { "winget didn't find it" } else { 'No match - use Match Selected' }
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

function Get-PortableKindText {
    # What Update Selected will do for this app, in a few words.
    param($Row)
    switch ($Row.Kind) {
        'winget'       { 'Download it with winget and copy it into the folder' }
        'github'       { "Download $($Row.GhAsset) from GitHub and copy it into the folder" }
        'portableapps' { 'Download it from PortableApps.com and open its installer' }
        'self'         { "Run its own updater ($($Row.SelfUpdater))" }
        'page'         { if ($Row.Homepage) { 'Open its download page' } else { '' } }
        default        { '' }
    }
}

function Show-PortableDetail {
    param($Row)
    Set-DetailLink -Homepage $(if ($Row.Homepage) { $Row.Homepage } elseif ($Row.GhPage) { $Row.GhPage } else { '' })
    $lines = @()
    if ($Row.ExeName)     { $lines += "Program: $($Row.ExeName)" }
    if ($Row.Version)     { $lines += "Version: $($Row.Version)" }
    if ($Row.ProductName) { $lines += "Product: $($Row.ProductName)" }
    if ($Row.Company)     { $lines += "Made by: $($Row.Company)" }
    $lines += "Folder: $($Row.FolderPath)"
    if ($Row.SourceText)  { $lines += "Updates from: $($Row.SourceText)" }
    if ($Row.Repo -and $Row.GhVersion) { $lines += "Newest on GitHub: $($Row.GhVersion)$(if ($Row.GhAsset) { " ($($Row.GhAsset))" } else { ', with no Windows zip' })" }
    if ($Row.PaPage -and $Row.PaVersion) { $lines += "Newest on PortableApps.com: $($Row.PaVersion) (you have package $($Row.PaPackage))" }
    if ($Row.SelfUpdater) { $lines += "Its own updater: $($Row.SelfUpdater)" }
    $todo = Get-PortableKindText -Row $Row
    $what = if (-not $Row.ExePath) {
        "No .exe was found in this folder, so there's nothing to check. Match Selected lets you point at the program by hand."
    } elseif ($todo -and $Row.Status -like 'Update available*') {
        "Update Selected will: $todo."
    } elseif ($Row.Kind -eq 'self') {
        "Update Selected runs its own updater, which fetches the newest version itself."
    } elseif ($Row.Status -like 'Up to date*') {
        "This is the newest version."
    } elseif ($Row.NotInWinget) {
        "You marked this one as not in winget, so it isn't checked. Match Selected can change that, or point it at a GitHub project."
    } elseif ($Row.GhError -or $Row.PaError) {
        "The check couldn't reach the website: $(@($Row.GhError, $Row.PaError) | Where-Object { $_ } | Select-Object -First 1)"
    } else {
        "winget didn't find a package that looks like this app. Use Match Selected to search for it, give it a GitHub project, or mark it as not in winget."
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

function Select-GitHubAsset {
    # The release file to use: one matching the saved pattern (the same kind of file as
    # last time), otherwise the likeliest Windows 64-bit zip, or a single exe that isn't an
    # installer. $null when there's nothing that can just be copied in.
    param([object[]]$Assets, [string]$Pattern, [string]$ExeName)
    $list = @($Assets | Where-Object { $_ -and $_.name })
    if ($Pattern) {
        $hit = $list | Where-Object { $_.name -match $Pattern } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    # A single-exe app whose release has that same exe (rufus-4.6.exe -> rufus-4.7.exe).
    if ($ExeName) {
        $exePattern = '^' + (([regex]::Split($ExeName, '\d+(?:\.\d+)+') | ForEach-Object { [regex]::Escape($_) }) -join '\d+(?:\.\d+)+') + '$'
        $hit = $list | Where-Object { $_.name -match $exePattern } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    $best = $null; $bestScore = 0
    foreach ($a in $list) {
        $n = [string]$a.name
        if ($n -notmatch '(?i)\.(zip|exe)$') { continue }
        if ($n -match '(?i)(setup|install|\.msi|debug|symbols|pdb|source|src[-_.]|sha\d*|checksum|\.sig|\.asc)') { continue }
        if ($n -match '(?i)(^|[-_.])(arm|arm64|aarch64|armv7|linux|mac|macos|darwin|osx|apple|android|freebsd)([-_.]|$)') { continue }
        $has64 = $n -match '(?i)(x64|x86[-_]64|amd64|win64|64[-_]?bit)'
        if (-not $has64 -and $n -match '(?i)(x86|i686|i386|win32|32[-_]?bit)') { continue }
        $score = 1
        if ($n -match '(?i)(win|windows|msvc|mingw)') { $score += 3 }
        if ($has64) { $score += 2 }
        if ($n -match '(?i)portable') { $score += 1 }
        if ($n -match '(?i)\.zip$') { $score += 1 }
        if ($score -gt $bestScore) { $best = $a; $bestScore = $score }
    }
    # Without "win" in its name, a file is only used when it's the release's one and only zip.
    if ($best -and $bestScore -lt 4) {
        $zips = @($list | Where-Object { $_.name -match '(?i)\.zip$' })
        if (-not ($zips.Count -eq 1 -and $best.name -match '(?i)\.zip$')) { return $null }
    }
    return $best
}

function Get-AssetPattern {
    # app-1.2.3-win-x64.zip -> a pattern that also matches app-1.2.4-win-x64.zip, so the
    # next update picks the same kind of file.
    param([string]$Name)
    if (-not $Name) { return '' }
    $parts = [regex]::Split($Name, '\d+(?:\.\d+)*')
    return '^' + (($parts | ForEach-Object { [regex]::Escape($_) }) -join '\d+(?:\.\d+)*') + '$'
}

function Start-PortableScript {
    # Runs a background PowerShell script that works through a list of apps, so the
    # window stays usable and Cancel can stop it like any winget job.
    param([string]$Body, [object[]]$Jobs, [string]$Mode, [string]$StatusText, [string]$LogPrefix)
    $tempDir = [System.IO.Path]::GetTempPath()
    $script:portableJobFile = Join-Path $tempDir "winget-update-manager-portable-$PID.json"
    $script:portableTemp    = Join-Path $tempDir "winget-update-manager-portable-$PID.ps1"
    # The two table readers the app uses itself, so search results are read the same way.
    $helpers = (@('Get-WingetTableColumn', 'ConvertFrom-WingetUpgradeTable', 'ConvertTo-MatchKey', 'Select-PortableCandidate',
                  'Get-VersionText', 'ConvertTo-GitHubRepo', 'Select-GitHubAsset') | ForEach-Object {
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
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }  # best effort: runs hidden, with no console of its own
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }  # older .NET: the default is used
$ProgressPreference = 'SilentlyContinue'
#HELPERS#
$jobs = @(Get-Content -LiteralPath $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })
$common = @('--source', 'winget', '--accept-source-agreements', '--disable-interactivity')
$web = @{ 'User-Agent' = 'Winget-Update-Manager'; 'Accept' = 'application/vnd.github+json' }
function Get-ShowLine($Job, [string]$Id) {
    # "winget show" gives the newest version and how it's packaged (zip, portable, inno, msi...),
    # its homepage, and a GitHub project when one of its links points there.
    $lines = @(& $Winget show --id $Id --exact @common 2>&1 | ForEach-Object { [string]$_ })
    $ver = ''; $type = ''; $nested = ''; $homepage = ''; $repo = ''
    foreach ($l in $lines) {
        if (-not $ver -and $l -match '^Version:\s*(.+?)\s*$') { $ver = $Matches[1] }
        elseif (-not $type -and $l -match '^\s*Installer Type:\s*(.+?)\s*$') { $type = $Matches[1] }
        elseif (-not $nested -and $l -match '^\s*Nested Installer Type:\s*(.+?)\s*$') { $nested = $Matches[1] }
        elseif (-not $homepage -and $l -match '^Homepage:\s*(https?://\S+)') { $homepage = $Matches[1] }
        if (-not $repo -and $l -match '^\s*(Homepage|Publisher Url|Publisher Support Url|Release Notes Url|Installer Url|Package Url):\s*(https?://(www\.)?github\.com/\S+)') {
            $repo = ConvertTo-GitHubRepo $Matches[2]
        }
    }
    # winget writes a zip as "portable (zip)" or "inno (zip)": what's inside, then "zip".
    if ($type -match '^(\S+)\s*\(zip\)$') { $type = "zip/$($Matches[1])" }
    elseif ($type -eq 'zip' -and $nested) { $type = "zip/$nested" }
    $out = @(("@@SHOW`t{0}`t{1}`t{2}`t{3}" -f $Job.Index, $ver, $type, $homepage))
    if ($repo) { $out += ("@@GHREPO`t{0}`t{1}" -f $Job.Index, $repo) }
    return $out
}
function Test-Copyable([string]$Type) { return (-not $Type) -or $Type -in @('portable', 'zip', 'zip/portable') }
$n = 0
foreach ($j in $jobs) {
    $n++
    Write-Output ("@@STEP`t{0}`t{1}`t{2}" -f $n, $jobs.Count, $j.Name)
    $repo = [string]$j.Repo
    $wingetCopyable = $false
    if ($j.SkipWinget) {
        # PortableApps.com packages and apps marked "not in winget".
    } elseif ($j.Id) {
        $show = @(Get-ShowLine -Job $j -Id $j.Id)
        $show | ForEach-Object { Write-Output $_ }
        $f = $show[0].Split("`t")
        if (-not $repo -and $show.Count -gt 1) { $repo = $show[1].Split("`t")[2] }
        if ($f[2]) { Write-Output ("{0}: winget has {1} ({2})" -f $j.Name, $f[2], $j.Id); $wingetCopyable = Test-Copyable $f[3] }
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
                    $show = @(Get-ShowLine -Job $j -Id $pick.Id)
                    $show | ForEach-Object { Write-Output $_ }
                    if (-not $repo -and $show.Count -gt 1) { $repo = $show[1].Split("`t")[2] }
                    $wingetCopyable = Test-Copyable ($show[0].Split("`t")[3])
                    Write-Output ("{0}: looks like {1}" -f $j.Name, $pick.Id)
                }
                break
            }
        }
        if ($found -eq 0) { Write-Output ("{0}: nothing in winget by that name" -f $j.Name) }
    }

    # GitHub: the latest release, when winget can't copy the app in itself.
    if ($repo -and -not $wingetCopyable) {
        try {
            $rel = Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/latest" -Headers $web -UseBasicParsing -TimeoutSec 25 -ErrorAction Stop
            $ver = Get-VersionText ([string]$rel.tag_name)
            if (-not $ver) { $ver = Get-VersionText ([string]$rel.name) }
            if (-not $ver) { $ver = Get-VersionText ([string]$rel.tag_name) -AllowPlain }
            $asset = Select-GitHubAsset -Assets @($rel.assets) -Pattern ([string]$j.AssetPattern) -ExeName ([string]$j.ExeFile)
            $aName = if ($asset) { [string]$asset.name } else { '' }
            $aUrl  = if ($asset) { [string]$asset.browser_download_url } else { '' }
            Write-Output ("@@GH`t{0}`t{1}`t{2}`t{3}`t{4}`t{5}" -f $j.Index, $repo, $ver, $aName, $aUrl, [string]$rel.html_url)
            Write-Output ("{0}: GitHub ({1}) has {2}{3}" -f $j.Name, $repo, $ver, $(if ($aName) { ", file $aName" } else { ', with no Windows zip to copy in' }))
        } catch {
            $msg = $_.Exception.Message -replace '[\t\r\n]+', ' '
            if ($msg -match '404') { $msg = "no release found for $repo" }
            elseif ($msg -match '403|rate limit') { $msg = 'GitHub says to wait a while (it only allows 60 checks an hour)' }
            Write-Output ("@@GHFAIL`t{0}`t{1}`t{2}" -f $j.Index, $repo, $msg)
            Write-Output ("{0}: couldn't check GitHub ({1}): {2}" -f $j.Name, $repo, $msg)
        }
    }

    # PortableApps.com: the version on the app's page, and the installer's file name.
    if ($j.PaPage) {
        try {
            $html = [string](Invoke-WebRequest -Uri $j.PaPage -UseBasicParsing -TimeoutSec 25 -Headers @{ 'User-Agent' = 'Winget-Update-Manager' } -ErrorAction Stop).Content
            $vm = [regex]::Match($html, 'Version\s+(\d+(?:\.\d+)*(?:\s+Rev\s+\d+)?)', 'IgnoreCase')
            $files = @([regex]::Matches($html, '[A-Za-z0-9_\-\.%]+\.paf\.exe') | ForEach-Object { [uri]::UnescapeDataString($_.Value) } | Select-Object -Unique)
            $file = $files | Where-Object { $_ -like "$($j.PaId)_*" -and $_ -match '(?i)english' } | Select-Object -First 1
            if (-not $file) { $file = $files | Where-Object { $_ -like "$($j.PaId)_*" } | Select-Object -First 1 }
            if (-not $file) { $file = $files | Select-Object -First 1 }
            if ($vm.Success) {
                Write-Output ("@@PA`t{0}`t{1}`t{2}" -f $j.Index, $vm.Groups[1].Value, [string]$file)
                Write-Output ("{0}: PortableApps.com has {1}" -f $j.Name, $vm.Groups[1].Value)
            } else {
                Write-Output ("@@PAFAIL`t{0}`tno version on the page" -f $j.Index)
                Write-Output ("{0}: couldn't find a version on {1}" -f $j.Name, $j.PaPage)
            }
        } catch {
            $msg = $_.Exception.Message -replace '[\t\r\n]+', ' '
            Write-Output ("@@PAFAIL`t{0}`t{1}" -f $j.Index, $msg)
            Write-Output ("{0}: couldn't read {1}: {2}" -f $j.Name, $j.PaPage, $msg)
        }
    }
}
'@

# Demo mode: made-up portable apps in a made-up folder. No folder is read, and the check's
# results are made up too (the same lines the background check writes), so every status shows.
$script:DemoPortableFolder = 'X:\Portable Apps'
$script:DemoPortableApps = @(
    [PSCustomObject]@{ Folder = 'Contoso Disk Viewer'; Exe = 'DiskViewer.exe';   Version = '5.1.0';   Product = 'Contoso Disk Viewer'; Company = 'Contoso Ltd';  Id = 'Contoso.DiskViewer'; Confirmed = $true }
    [PSCustomObject]@{ Folder = 'Fabrikam Clipboard';  Exe = 'Clipboard.exe';    Version = '3.2.0.0'; Product = 'Fabrikam Clipboard';  Company = 'Fabrikam Inc'; Id = 'Fabrikam.Clipboard'; Confirmed = $true }
    [PSCustomObject]@{ Folder = 'Northwind Timer';     Exe = 'Timer.exe';        Version = '0.9.4';   Product = 'Northwind Timer';     Company = 'Northwind Software' }
    [PSCustomObject]@{ Folder = 'Old Example Tool';    Exe = 'OldTool.exe';      Version = '1.0';     Product = 'Old Example Tool';    Company = 'Example Labs'; NotInWinget = $true }
    [PSCustomObject]@{ Folder = 'Pixel Painter';       Exe = 'PixelPainter.exe'; Version = '2.4.0';   Product = 'Pixel Painter';       Company = 'DemoSoft';     Id = 'DemoSoft.PixelPainter'; Confirmed = $true }
    [PSCustomObject]@{ Folder = 'Sample Screen Ruler'; Exe = 'ScreenRuler.exe';  Version = '1.8.2';   Product = 'Screen Ruler';        Company = 'Sample Labs';  Id = 'Sample.ScreenRuler' }
    [PSCustomObject]@{ Folder = 'Spare Folder' }
)

function Start-DemoPortableCheck {
    $script:PortableFolder = $script:DemoPortableFolder
    Update-PortableFolderTip
    $txtLog.Clear()
    Write-AppLog "> Looking through $($script:PortableFolder) (demo: made-up apps, no folder is read)`r`n"
    $rows = @()
    foreach ($a in $script:DemoPortableApps) {
        $path = "$($script:PortableFolder)\$($a.Folder)"   # not Join-Path: the made-up drive isn't there
        $row = New-PortableRow -Name $a.Folder -FolderPath $path -Index $rows.Count
        $row.Version = [string]$a.Version
        $row.ExePath = if ($a.Exe) { "$path\$($a.Exe)" } else { '' }; $row.ExeName = [string]$a.Exe
        $row.ProductName = [string]$a.Product; $row.Company = [string]$a.Company
        $row.Query = Get-PortableSearchName $a.Folder; $row.NotInWinget = [bool]$a.NotInWinget
        $rows += $row
    }
    $script:portableRows = $rows
    $lines = @()
    foreach ($r in $rows) {
        $a = $script:DemoPortableApps[$r.Index]
        if ($a.Confirmed) { $r.Id = $a.Id; $r.Source = 'winget'; $r.Confirmed = $true }
        if (-not $r.ExePath -or $r.NotInWinget) { continue }
        if ($a.Id -and -not $a.Confirmed) { $lines += "@@PICK`t$($r.Index)`t$($a.Id)" }
        $p = $script:DemoPortablePackages | Where-Object { $_.Id -eq $a.Id } | Select-Object -First 1
        if (-not $p) { Write-AppLog "$($r.Name): nothing in winget by that name`r`n"; continue }
        if (-not $a.Confirmed) { $lines += "@@HIT`t$($r.Index)`t$($p.Name)`t$($p.Id)`t$($p.Version)" }
        $type = if ($p.InstallerType -match '^(\S+)\s*\(zip\)$') { "zip/$($Matches[1])" } else { $p.InstallerType }
        $lines += "@@SHOW`t$($r.Index)`t$($p.Version)`t$type"
        Write-AppLog "$($r.Name): winget has $($p.Version) ($($p.Id))`r`n"
    }
    Complete-PortableCheck -Lines $lines
}

function Get-PortableCheckJob {
    # What the background check needs to know about each app it looks up.
    param([object[]]$Rows)
    return @($Rows | Where-Object { $_.ExePath -and (-not $_.NotInWinget -or $_.Repo) } | ForEach-Object {
        $pa = [bool]$_.PaPage
        [PSCustomObject]@{
            Index = $_.Index; Name = $_.Name; Id = $_.Id; Query = $_.Query; AltQuery = $_.AltQuery; Version = $_.Version
            # PortableApps.com packages are checked there, not in winget (a search for "GIMP"
            # would find the installed edition).
            SkipWinget = $_.NotInWinget -or ($pa -and -not $_.Confirmed)
            Repo = $_.Repo; AssetPattern = $_.AssetPattern; ExeFile = (Split-Path -Leaf $_.ExePath)
            PaPage = $_.PaPage; PaId = $_.PaId
        }
    })
}

function Start-PortableCheck {
    if ($script:Demo) { Start-DemoPortableCheck; return }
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

    $jobs = @(Get-PortableCheckJob -Rows $rows)
    foreach ($r in $rows) { if ($r.Status -ne 'Checking...') { Update-PortableRowStatus -Row $r } }
    if ($jobs.Count -eq 0) {
        $msg = if ($rows.Count -eq 0) { 'No apps found in that folder.' } else { 'Nothing to check: no app here is matched to winget.' }
        Write-AppLog "$msg`r`n"
        $txtStatus.Text = $msg
        return
    }
    Start-PortableScript -Body $script:PortableCheckScript -Jobs $jobs -Mode 'portableCheck' `
        -StatusText 'Checking portable apps...' `
        -LogPrefix "> Checking $($jobs.Count) of $($rows.Count) app(s) against winget, GitHub and PortableApps.com. This takes a few seconds per app."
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
            if ($p.Count -ge 5 -and $p[4]) { $row.Homepage = $p[4] }
        } elseif ($p[0] -eq '@@GHREPO' -and $p.Count -ge 3) {
            # The GitHub project named in the winget package: as sure as the winget match.
            $row = $script:portableRows[[int]$p[1]]
            if (-not $row.Repo) { $row.Repo = $p[2]; $row.RepoConfirmed = $row.Confirmed }
        } elseif ($p[0] -eq '@@GH' -and $p.Count -ge 7) {
            $row = $script:portableRows[[int]$p[1]]
            $row.Repo = $p[2]; $row.GhVersion = $p[3]; $row.GhAsset = $p[4]; $row.GhUrl = $p[5]; $row.GhPage = $p[6]; $row.GhError = ''
        } elseif ($p[0] -eq '@@GHFAIL' -and $p.Count -ge 4) {
            $row = $script:portableRows[[int]$p[1]]
            $row.GhError = $p[3]
        } elseif ($p[0] -eq '@@PA' -and $p.Count -ge 3) {
            $row = $script:portableRows[[int]$p[1]]
            $row.PaVersion = $p[2]; $row.PaFile = if ($p.Count -ge 4) { $p[3] } else { '' }; $row.PaError = ''
        } elseif ($p[0] -eq '@@PAFAIL' -and $p.Count -ge 3) {
            $row = $script:portableRows[[int]$p[1]]
            $row.PaError = $p[2]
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
        $row.Checked = $true
        Update-PortableRowStatus -Row $row
    }
    Set-GridItem -Rows $script:portableRows -Mode 'portable'

    $updates = @($script:portableRows | Where-Object { $_.Status -like 'Update available*' }).Count
    $current = @($script:portableRows | Where-Object { $_.Status -like 'Up to date*' }).Count
    $toCheck = @($script:portableRows | Where-Object { $_.Status -like '*check the match' }).Count
    $noMatch = @($script:portableRows | Where-Object { $_.Status -like 'No match*' -or $_.Status -like "winget didn't*" }).Count
    $selfUpd = @($script:portableRows | Where-Object { $_.Kind -eq 'self' }).Count
    Write-AppLog ("`r`n{0} update(s) available, {1} up to date, {2} with a suggested match to check, {3} not matched, {4} with their own updater.`r`n" -f $updates, $current, $toCheck, $noMatch, $selfUpd)
    $byKind = @($script:portableRows | Where-Object { $_.Status -like 'Update available*' } | Group-Object Kind)
    foreach ($g in $byKind) {
        $how = switch ($g.Name) { 'winget' { 'copied in from winget' } 'github' { 'copied in from GitHub' } 'portableapps' { 'through the PortableApps.com installer' } 'page' { 'from the download page (opened for you)' } default { 'by hand' } }
        Write-AppLog ("  {0} to update {1}: {2}`r`n" -f $g.Count, $how, (($g.Group | ForEach-Object Name) -join ', '))
    }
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
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }  # best effort: runs hidden, with no console of its own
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
    if ($jobs.Count -eq 0 -or $script:Demo) {   # demo: no check script is run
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
        Width="640" Height="760" MinWidth="520" MinHeight="600"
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
        <Border DockPanel.Dock="Bottom" Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,12,0,0">
            <StackPanel>
                <TextBlock Text="OR GET IT FROM GITHUB" Style="{DynamicResource CardTitle}"/>
                <Grid>
                    <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                        <ColumnDefinition Width="Auto"/>
                    </Grid.ColumnDefinitions>
                    <TextBox x:Name="MRepo" Style="{DynamicResource PillBox}"
                             ToolTip="The app's GitHub page, such as https://github.com/owner/app, or just owner/app"/>
                    <Button x:Name="MClearRepo" Grid.Column="1" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                            Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear"/>
                    <Button x:Name="MUseRepo" Grid.Column="2" Content="Use GitHub" Tag="&#xE896;" Style="{DynamicResource SkyButton}" Margin="8,0,0,0"
                            ToolTip="Check this GitHub project's latest release for updates, instead of winget"/>
                </Grid>
                <TextBlock x:Name="MRepoHint" Foreground="#8A80A0" TextWrapping="Wrap" Margin="0,8,0,0"
                           Text="For apps winget only has as an installer. Paste the app's GitHub page; its newest release's Windows zip is used."/>
            </StackPanel>
        </Border>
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
    $state = @{ Action = $null; Pick = $null; Exe = $Row.ExeName; ExePath = $Row.ExePath; Repo = '' }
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

    $dlg.FindName('MSearch').Add_Click({ Invoke-Safely { & $runSearch } })
    $dlg.FindName('MClearQuery').Add_Click({ Invoke-Safely { $mQuery.Clear(); [void]$mQuery.Focus() } })
    $mQuery.Add_KeyDown({ param($s, $e) Invoke-Safely { if ($e.Key -eq 'Return') { & $runSearch; $e.Handled = $true } } })
    $mList.Add_MouseDoubleClick({ Invoke-Safely { if ($mList.SelectedItem) { $state.Action = 'use'; $state.Pick = $mList.SelectedItem.Tag; $dlg.DialogResult = $true } } })
    $dlg.FindName('MUse').Add_Click({ Invoke-Safely {
        if (-not $mList.SelectedItem) { $mHint.Text = 'Search for the app, then pick it in the list first.'; return }
        $state.Action = 'use'; $state.Pick = $mList.SelectedItem.Tag; $dlg.DialogResult = $true
    } })
    $dlg.FindName('MNone').Add_Click({ Invoke-Safely { $state.Action = 'none'; $dlg.DialogResult = $true } })
    $mRepo = $dlg.FindName('MRepo')
    $mRepo.Text = [string]$Row.Repo
    $dlg.FindName('MClearRepo').Add_Click({ Invoke-Safely { $mRepo.Clear(); [void]$mRepo.Focus() } })
    $dlg.FindName('MUseRepo').Add_Click({ Invoke-Safely {
        $repo = ConvertTo-GitHubRepo $mRepo.Text
        if (-not $repo) { $dlg.FindName('MRepoHint').Text = 'That doesn''t look like a GitHub page. It should be like https://github.com/owner/app or owner/app.'; return }
        $state.Action = 'github'; $state.Repo = $repo; $dlg.DialogResult = $true
    } })
    $dlg.FindName('MExe').Add_Click({ Invoke-Safely {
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
    } })
    $dlg.Add_ContentRendered({ Invoke-Safely { if ($mList.Items.Count -eq 0) { & $runSearch } } })

    $null = $dlg.ShowDialog()
    $exeChanged = $state.Exe -and $state.Exe -ne $Row.ExeName
    if (-not $state.Action -and -not $exeChanged) { return }

    $entry = Get-PortableMapEntry -Key $Row.Key
    if ($exeChanged) { $entry.Exe = $state.Exe }
    switch ($state.Action) {
        'github' {
            # GitHub instead of winget: winget isn't checked for this app any more.
            $entry.Id = ''; $entry.NotInWinget = $true
            if ($entry.Repo -ne $state.Repo) { $entry.Asset = '' }
            $entry.Repo = $state.Repo
            $Row.Id = ''; $Row.Source = ''; $Row.Confirmed = $false; $Row.NotInWinget = $true; $Row.Available = ''
            $Row.Repo = $state.Repo; $Row.RepoConfirmed = $true; $Row.AssetPattern = $entry.Asset
            $Row.GhVersion = ''; $Row.GhAsset = ''; $Row.GhUrl = ''; $Row.GhError = ''
            Write-AppLog "$($Row.Name) now gets its updates from GitHub ($($state.Repo)). Click Check Portable Apps to look for a new version.`r`n"
        }
        'use' {
            $entry.Id = $state.Pick.Id; $entry.NotInWinget = $false
            $Row.Id = $state.Pick.Id; $Row.Source = 'winget'; $Row.Confirmed = $true; $Row.NotInWinget = $false
            $Row.Available = $state.Pick.Version; $Row.InstallerType = ''
            Write-AppLog "$($Row.Name) is now matched to $($state.Pick.Id).`r`n"
        }
        'none' {
            $entry.Id = ''; $entry.NotInWinget = $true; $entry.Repo = ''; $entry.Asset = ''
            $Row.Id = ''; $Row.Source = ''; $Row.Confirmed = $false; $Row.NotInWinget = $true; $Row.Available = ''
            $Row.Repo = ''; $Row.RepoConfirmed = $false; $Row.GhVersion = ''; $Row.GhAsset = ''; $Row.GhUrl = ''
            Write-AppLog "$($Row.Name) is marked as not in winget, so it won't be checked.`r`n"
        }
    }
    Export-PortableMap
    if (-not $script:Demo) { Update-PortableRowFromDisk -Row $Row }   # demo: the made-up folder isn't on disk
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
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch { }  # best effort: runs hidden, with no console of its own
$jobs = @(Get-Content -LiteralPath $JobFile -Raw -Encoding UTF8 | ConvertFrom-Json | ForEach-Object { $_ })
Add-Type -AssemblyName System.IO.Compression.FileSystem
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }  # older .NET: the default is used
$ProgressPreference = 'SilentlyContinue'   # the progress bar slows Invoke-WebRequest down a lot
$web = @{ 'User-Agent' = 'Winget-Update-Manager' }
function Test-Program([string]$Path) {
    # A real program starts with "MZ"; a web page sent instead of the file doesn't.
    if (-not (Test-Path -LiteralPath $Path) -or (Get-Item -LiteralPath $Path).Length -lt 50000) { return $false }
    $fs = [System.IO.File]::OpenRead($Path)
    try { return ($fs.ReadByte() -eq 0x4D -and $fs.ReadByte() -eq 0x5A) } finally { $fs.Dispose() }
}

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

        if ($j.Kind -eq 'portableapps') {
            # PortableApps.com installers can't run silently: it's opened with the folder filled in,
            # and keeps the app's Data folder (your settings) as it is.
            if (-not $j.PaFile) { throw 'NOPAF' }
            $file = Join-Path $dl $j.PaFile
            # download2 is PortableApps.com's own server (tested 2026-12-31); the redirect to a
            # SourceForge mirror is the fallback.
            $urls = @(
                "https://download2.portableapps.com/portableapps/$($j.PaId)/$([uri]::EscapeDataString($j.PaFile))",
                "https://portableapps.com/redirect/?a=$($j.PaId)&s=s&d=sfpa&f=$([uri]::EscapeDataString($j.PaFile))")
            $got = $false
            foreach ($u in $urls) {
                Write-Output "> Downloading $($j.PaFile)"
                try {
                    Invoke-WebRequest -Uri $u -OutFile $file -UseBasicParsing -TimeoutSec 600 -Headers $web -ErrorAction Stop
                    if (Test-Program $file) { $got = $true; break }
                    Write-Output '  That link sent a web page, not the installer. Trying another.'
                } catch { Write-Output "  Didn't work: $($_.Exception.Message -replace '[\r\n]+', ' ')" }
            }
            if (-not $got) { throw 'NOPAF' }
            $parent = Split-Path -Parent $j.Folder
            $leaf = Split-Path -Leaf $j.Folder
            $argList = if ($leaf -eq $j.PaId) { @("/DESTINATION=$parent\") } else { @() }
            Write-Output "  Opening the installer. Check it says $($j.Folder), then click Install."
            if (-not $argList) { Write-Output "  The folder isn't called $($j.PaId), so pick $($j.Folder) in the installer yourself." }
            $proc = if ($argList) { Start-Process -FilePath $file -ArgumentList $argList -PassThru } else { Start-Process -FilePath $file -PassThru }
            $proc.WaitForExit()
            Write-Output "  The installer has closed."
            Write-Output ("@@DONE`t{0}`tok`t{1}" -f $j.Index, $j.Exe.Substring($j.Folder.Length).TrimStart('\'))
            continue
        }

        if ($j.Kind -eq 'github') {
            $file = Join-Path $dl $j.AssetName
            Write-Output "> Downloading $($j.AssetName) from GitHub ($($j.Repo))"
            Invoke-WebRequest -Uri $j.AssetUrl -OutFile $file -UseBasicParsing -TimeoutSec 900 -Headers $web -ErrorAction Stop
            $inst = Get-Item -LiteralPath $file
            $type = if ($inst.Extension -eq '.zip') { 'zip' } elseif ($inst.Extension -eq '.exe') { 'portable' } else { $inst.Extension.TrimStart('.') }
            $nested = ''
            Write-Output ("  Downloaded {0} ({1:N1} MB)" -f $inst.Name, ($inst.Length / 1MB))
        } else {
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
        }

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
        if ($_.Exception.Message -eq 'NOPAF') {
            Write-Output "  Couldn't download the installer, so its PortableApps.com page will open for you to get it there. Nothing was changed."
            Write-Output ("@@DONE`t{0}`tpage`t{1}" -f $j.Index, $j.Page)
            continue
        }
        Write-Output "  PROBLEM: $($_.Exception.Message)"
        if ($backup -and (Test-Path -LiteralPath $backup)) { Write-Output "  Anything already replaced has its old copy in $backup" }
        Write-Output ("@@DONE`t{0}`tfailed`t{1}" -f $j.Index, ($_.Exception.Message -replace '[\t\r\n]+', ' '))
    } finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}
'@

function Start-PortableSelfUpdater {
    # Runs an app's own updater in its own window, from the app's folder, as it would be
    # run by hand. updater.bat and the like get a console; "yt-dlp.exe -U" too, kept open.
    param($Row)
    $u = [string]$Row.SelfUpdater
    try {
        if ($u -eq 'yt-dlp.exe -U') {
            Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -WorkingDirectory $Row.FolderPath `
                -ArgumentList '/d /k "yt-dlp.exe -U"' | Out-Null
        } elseif ($u -match '\.(bat|cmd)$') {
            Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\cmd.exe') -WorkingDirectory $Row.FolderPath `
                -ArgumentList "/d /c `"`"$(Join-Path $Row.FolderPath $u)`"`"" | Out-Null
        } else {
            Start-Process -FilePath (Join-Path $Row.FolderPath $u) -WorkingDirectory $Row.FolderPath | Out-Null
        }
        Write-AppLog "Started $($Row.Name)'s own updater ($u). When it's finished, click Check Portable Apps to see the new version.`r`n"
        return $true
    } catch {
        Write-AppLog "Couldn't start $($Row.Name)'s updater ($u): $($_.Exception.Message)`r`n"
        return $false
    }
}

function Start-PortableUpdate {
    param([object[]]$Items)
    if ($script:Demo) {
        [void](Show-FriendlyDialog -Kind Info -Title 'Not in demo mode' -YesText 'OK' `
            -Message "Updating portable apps isn't part of the demo: it would download files and copy them into a real folder.")
        return
    }
    if (@($Items).Count -eq 0) {
        [void](Show-FriendlyDialog -Kind Info -Title 'Pick some apps first' -YesText 'Got it' `
            -Message "Click an app with ""Update available"" or ""Has its own updater"" to select it. Hold Ctrl to pick a few, or Shift to pick a whole run of them.")
        return
    }
    # What each one needs: copied in (winget, GitHub), its installer (PortableApps.com),
    # its own updater, or its download page.
    $ready   = @($Items | Where-Object { ($_.Status -like 'Update available*' -and $_.Kind -in @('winget', 'github', 'portableapps', 'page')) -or $_.Kind -eq 'self' })
    $ready   = @($ready | Where-Object { $_.Kind -ne 'page' -or $_.Homepage })
    $skipped = @($Items | Where-Object { $_ -notin $ready })
    if ($ready.Count -eq 0) {
        $why = if (@($Items | Where-Object { $_.Status -like 'Update available*' }).Count -gt 0) {
            "There's no download page to open for that one. Try the Homepage button in the Details pane."
        } else { "None of the selected apps has an update waiting. Pick ones that say ""Update available"" or ""Has its own updater""." }
        [void](Show-FriendlyDialog -Kind Info -Title 'Nothing to update' -YesText 'OK' -Message $why)
        return
    }

    # Suggested matches get confirmed here, so a wrong guess can't overwrite an app.
    $unconfirmed = @($ready | Where-Object { ($_.Kind -eq 'winget' -and -not $_.Confirmed) -or ($_.Kind -eq 'github' -and -not $_.RepoConfirmed) })
    if ($unconfirmed.Count -gt 0) {
        $ok = Show-FriendlyDialog -Kind Question -Title 'Are these the right apps?' `
            -Message "These were matched by name. If any is wrong, click Not now and fix it with Match Selected." `
            -Items @($unconfirmed | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; Id = $(if ($_.Kind -eq 'github') { "GitHub: $($_.Repo)" } else { $_.Id }) } }) `
            -ItemsTitle 'YOUR APP AND WHERE ITS UPDATE COMES FROM' -YesText 'Yes, they match' -NoText 'Not now'
        if (-not $ok) { return }
        foreach ($r in $unconfirmed) {
            $entry = Get-PortableMapEntry -Key $r.Key
            if ($r.Kind -eq 'github') {
                $entry.Repo = $r.Repo; $r.RepoConfirmed = $true
            } else {
                $entry.Id = $r.Id; $entry.NotInWinget = $false; $r.Confirmed = $true
            }
            Update-PortableRowStatus -Row $r
        }
        Export-PortableMap
        $dataGrid.Items.Refresh()
    }

    # Files in use can't be replaced (and updaters want the app closed too).
    $needClosed = @($ready | Where-Object { $_.Kind -ne 'page' })
    $running = @()
    try {
        foreach ($p in (Get-Process -ErrorAction SilentlyContinue)) {
            $path = $null
            try { $path = $p.Path } catch { }  # many system processes can't be read; they're skipped
            if (-not $path) { continue }
            foreach ($r in $needClosed) {
                if ($path.StartsWith($r.FolderPath + '\', [StringComparison]::OrdinalIgnoreCase)) { $running += "$($r.Name) ($($p.ProcessName))" }
            }
        }
    } catch { Write-AppLog "Couldn't check which portable apps are open: $($_.Exception.Message)`r`n" }
    if ($running.Count -gt 0) {
        [void](Show-FriendlyDialog -Kind Warning -Title 'Close these first' -YesText 'OK' `
            -Message 'These are running, so their files can''t be replaced. Close them, then click Update Selected again.' `
            -Items @($running | Select-Object -Unique) -ItemsTitle 'STILL RUNNING')
        return
    }

    $backupRoot = Join-Path $script:PortableFolder '_Old versions'
    $note = "Each app is updated the way that suits it. Files that get copied over are kept in $backupRoot first, and your settings files are left alone."
    if (@($ready | Where-Object { $_.Kind -eq 'portableapps' }).Count -gt 0) {
        $note += "`r`n`r`nPortableApps.com installers open one at a time, with the folder filled in: check it, then click Install."
    }
    if ($skipped.Count -gt 0) { $note += "`r`n`r`n$($skipped.Count) of the selected apps have nothing to update, so they're skipped." }
    $confirm = Show-FriendlyDialog -Kind Question -Title 'Update these portable apps?' -Message $note `
        -Items @($ready | ForEach-Object {
            $ver = if ($_.Kind -eq 'self') { 'newest' } else { "$($_.Version) to $($_.Available)" }
            [PSCustomObject]@{ Name = $_.Name; Id = "$($ver): $(Get-PortableKindText -Row $_)" }
        }) `
        -ItemsTitle $(if ($ready.Count -eq 1) { 'THIS APP' } else { "THESE $($ready.Count) APPS" }) -YesText 'Yes, update' -NoText 'Not now'
    if (-not $confirm) { return }

    # Download pages and own updaters start straight away; the rest go to the background job.
    $txtLog.Clear()
    foreach ($r in @($ready | Where-Object { $_.Kind -eq 'page' })) {
        Write-AppLog "Opening the download page for $($r.Name): $($r.Homepage)`r`n"
        Open-Url $r.Homepage
    }
    foreach ($r in @($ready | Where-Object { $_.Kind -eq 'self' })) { [void](Start-PortableSelfUpdater -Row $r) }

    $jobs = @($ready | Where-Object { $_.Kind -in @('winget', 'github', 'portableapps') } | ForEach-Object {
        [PSCustomObject]@{
            Index = $_.Index; Name = $_.Name; Id = $_.Id; Folder = $_.FolderPath; Exe = $_.ExePath
            OldVersion = $(if ($_.Kind -eq 'portableapps') { $_.PaPackage } else { $_.Version }); NewVersion = $_.Available; BackupRoot = $backupRoot
            Kind = $_.Kind; Repo = $_.Repo; AssetName = $_.GhAsset; AssetUrl = $_.GhUrl
            PaId = $_.PaId; PaFile = $_.PaFile; Page = $(if ($_.PaPage) { $_.PaPage } else { $_.Homepage })
        }
    })
    if ($jobs.Count -eq 0) { $txtStatus.Text = 'Started - see the log.'; return }
    Start-PortableScript -Body $script:PortableUpdateScript -Jobs $jobs -Mode 'portableUpdate' `
        -StatusText 'Updating portable apps...' -LogPrefix "> Updating $($jobs.Count) portable app(s)"
}

function Complete-PortableUpdate {
    param([string[]]$Lines)
    Remove-PortableTemp
    $ok = 0; $installer = 0; $failed = 0; $updated = @()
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
                # GitHub: next time, pick the same kind of file from the release.
                if ($row.Kind -eq 'github' -and $row.GhAsset) {
                    $entry = Get-PortableMapEntry -Key $row.Key
                    $entry.Repo = $row.Repo; $entry.Asset = Get-AssetPattern $row.GhAsset
                    $row.AssetPattern = $entry.Asset
                    Export-PortableMap
                }
                Update-PortableRowFromDisk -Row $row
                $updated += $row
            }
            'page' {
                $installer++
                if ($p[3]) { Open-Url $p[3] }
            }
            'installer' { $installer++; $row.InstallerType = $p[3] }
            default     { $failed++ }
        }
        Update-PortableRowStatus -Row $row
    }
    $dataGrid.Items.Refresh()
    Update-ViewLabel
    $stillOld = @($updated | Where-Object { $_.Status -like 'Update available*' -and $_.Kind -in @('winget', 'github') -and ($_.Confirmed -or $_.RepoConfirmed) })
    Write-AppLog ("`r`n===== Portable update summary: {0} updated, {1} left for you to get from their page, {2} with problems =====`r`n" -f $ok, $installer, $failed)
    foreach ($r in $stillOld) {
        Write-AppLog ("Note: {0} still reads as {1} after updating. Some apps don't put their real version in the exe; if it runs fine, it's the new one.`r`n" -f $r.Name, $r.Version)
    }
    $status = if ($failed -gt 0) { 'Some updates had problems - see the log.' } elseif ($ok -gt 0) { "Updated $ok portable app(s)." } else { 'Nothing was updated - see the log.' }
    Set-UiBusy -Busy $false -Status $status
}

