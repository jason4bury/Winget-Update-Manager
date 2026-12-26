# Winget Update Manager, part 6 of 16: shared state and remembered settings.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
    } catch {
        Write-AppLog "Couldn't read the settings: $($_.Exception.Message)`r`n"
        return
    }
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
    } catch { Write-AppLog "Couldn't use some of the saved settings: $($_.Exception.Message)`r`n" }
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
    } catch { }  # cosmetic: the window keeps its saved size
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
    } catch { Write-AppLog "Couldn't save the settings: $($_.Exception.Message)`r`n" }
}

