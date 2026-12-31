# Winget Update Manager, part 7 of 16: helpers for the list, buttons and log pane.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
                       ([string]$row.Id).IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                       ([string]$row.SourceText).IndexOf($t, [StringComparison]::OrdinalIgnoreCase) -ge 0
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
    # Portable apps: where each one's update comes from (winget, GitHub, PortableApps.com...).
    $dataGrid.Columns[1].Header = if ($portable) { 'Updates from' } else { 'Id' }
    $dataGrid.Columns[1].Binding = New-Object System.Windows.Data.Binding($(if ($portable) { 'SourceText' } else { 'Id' }))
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
try { winget source list --disable-interactivity 2>&1 | ForEach-Object { "  $_" } } catch { }  # the winget check above already reports a winget that won't run

Write-Output ""
Write-Output "=== Proxy settings ==="
$winhttp = (netsh winhttp show proxy) -join ' '
$winhttpDirect = $winhttp -match 'Direct access'
$inet = $null
try { $inet = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop } catch { }  # no browser proxy settings: reported as "no proxy" below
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

try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }  # best effort: newer .NET already has TLS 1.2 on

foreach ($c in $checks) {
    Write-Output ""
    Write-Output "=== $($c.Name) ==="

    # DNS
    $ips = @()
    try { $ips = @([Net.Dns]::GetHostAddresses($c.Host) | ForEach-Object { $_.IPAddressToString }) } catch { }  # reported just below as a DNS problem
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
    } catch { }  # reported just below as a connection problem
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
        try { $code = [int]$_.Exception.Response.StatusCode } catch { }  # no answer from the server: reported below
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

