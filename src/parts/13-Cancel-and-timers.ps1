# Winget Update Manager, part 13 of 16: Cancel, and the timers.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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
$desktopWatchTimer.Add_Tick({ Invoke-Safely {
    if ($script:desktopWatchBefore) {
        Remove-NewDesktopShortcut -Before $script:desktopWatchBefore -RelatedNames $script:desktopWatchRelatedNames
    }
    $script:desktopWatchTicksLeft--
    if ($script:desktopWatchTicksLeft -le 0) {
        $desktopWatchTimer.Stop()
    }
} })

$timer.Add_Tick({ Invoke-Safely {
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
        try { $exitCode = $script:proc.ExitCode } catch { }  # no exit code: the output alone decides below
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
} })

