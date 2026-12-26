# Winget Update Manager, part 10 of 16: the queue of packages to install, update or uninstall.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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

