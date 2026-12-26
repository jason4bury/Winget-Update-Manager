# Winget Update Manager, part 14 of 16: the main window's event handlers.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Event handlers
# ---------------------------------------------------------------------------
$dataGrid.Add_SelectionChanged({ Invoke-Safely {
    Update-ActionButton
    # Restart the short pause; the details load once the selection settles.
    $detailsDelayTimer.Stop()
    $detailsDelayTimer.Start()
} })

$dataGrid.Add_MouseDoubleClick({
    param($source, $e)
    # Only react to double-clicks on an actual row, not the column headers or scrollbar.
    try {
        $node = $e.OriginalSource
        while ($node -and -not ($node -is [System.Windows.Controls.DataGridRow])) {
            $node = [System.Windows.Media.VisualTreeHelper]::GetParent($node)
        }
        if ($node) { Show-PackageDetail }
    } catch { }  # a click on something that isn't part of a row (such as a bit of text): nothing to show
})

$btnCheck.Add_Click({ Invoke-Safely { Start-UpdateCheck } })
$btnInstalled.Add_Click({ Invoke-Safely { Start-ListInstalled } })
$btnExcluded.Add_Click({ Invoke-Safely { Start-PinList } })
$btnCancel.Add_Click({ Invoke-Safely { Request-Cancel } })
$btnBusyCancel.Add_Click({ Invoke-Safely { Request-Cancel } })
$btnHomepage.Add_Click({ Invoke-Safely { Open-Url -Url $script:HomepageUrl } })
$btnReleaseNotes.Add_Click({ Invoke-Safely { Open-Url -Url $script:ReleaseNotesUrl } })

$txtFilter.Add_TextChanged({ Invoke-Safely {
    $script:filterText = $txtFilter.Text.Trim()
    Update-GridFilter
} })
$btnClearFilter.Add_Click({ Invoke-Safely { $txtFilter.Text = '' } })

$btnUpgradeAll.Add_Click({ Invoke-Safely {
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
} })

$btnUpgradeSelected.Add_Click({ Invoke-Safely {
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Update these apps?' -YesText 'Yes, update' `
            -Question "Winget will update each one in turn. You can keep an eye on it in the log while it works.") {
        Start-PackageQueue -Items $items -Action 'upgrade'
    }
} })

$btnInstallSelected.Add_Click({ Invoke-Safely {
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Install these apps?' -YesText 'Yes, install' `
            -Question "Winget will download and install each one in turn.") {
        Start-PackageQueue -Items $items -Action 'install'
    }
} })

$btnUninstallSelected.Add_Click({ Invoke-Safely {
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Remove these apps?' -YesText 'Yes, remove' -NoText 'Keep them' -Danger `
            -Question "They'll be uninstalled from this PC. You can always install them again later from Search.") {
        Start-PackageQueue -Items $items -Action 'uninstall'
    }
} })

$btnExcludeSelected.Add_Click({ Invoke-Safely {
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Leave these out of Upgrade All?' -YesText 'Yes, exclude' `
            -Question "Upgrade All will skip them from now on. You can still update them one at a time, and bring them back any time from Excluded Apps.") {
        Start-PackageQueue -Items $items -Action 'pin'
    }
} })

$btnRemoveExclusion.Add_Click({ Invoke-Safely {
    $items = Get-SelectedPackage
    if (Confirm-Selection -Items $items -Title 'Bring these back into Upgrade All?' -YesText 'Yes, include' `
            -Question "Upgrade All will update them along with everything else again.") {
        Start-PackageQueue -Items $items -Action 'unpin'
    }
} })

$btnExport.Add_Click({ Invoke-Safely {
    $dialog = New-Object Microsoft.Win32.SaveFileDialog
    $dialog.Title    = 'Export list of installed apps'
    $dialog.Filter   = 'winget app list (*.json)|*.json'
    $dialog.FileName = "winget-apps-$env:COMPUTERNAME-$(Get-Date -Format 'yyyyMMdd').json"
    if ($dialog.ShowDialog($window) -ne $true) { return }
    $path = $dialog.FileName
    Start-WingetOperation -Arguments "export -o `"$path`" $(Get-SourceArg) --accept-source-agreements --disable-interactivity" `
        -Mode 'export' -StatusText 'Exporting app list...'
} })

$btnImport.Add_Click({ Invoke-Safely {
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
} })

$btnSaveLog.Add_Click({ Invoke-Safely {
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
} })

$btnResetSources.Add_Click({ Invoke-Safely {
    $confirm = Show-FriendlyDialog -Kind Warning -Title "Reset winget's sources?" `
        -Message ("This puts winget's app sources back to their defaults and refreshes them. It's the fix to try when searches fail with `"Failed when searching source`".`r`n`r`n" +
                  "If you've added any custom sources of your own, you'll need to add them again afterwards.") `
        -YesText 'Yes, reset' -NoText 'Cancel'
    if ($confirm) {
        Start-WingetOperation -Arguments 'source reset --force' `
            -Mode 'resetSources' -StatusText 'Resetting winget sources...'
    }
} })

$btnDiagnose.Add_Click({ Invoke-Safely { Start-NetworkDiagnostic } })

$btnPortable.Add_Click({ Invoke-Safely { Start-PortableCheck } })
$btnPortableFolder.Add_Click({ Invoke-Safely { if (Select-PortableFolder) { Start-PortableCheck } } })
$btnPortableMatch.Add_Click({ Invoke-Safely { Show-PortableMatchDialog -Row (@($dataGrid.SelectedItems) | Select-Object -First 1) } })
$btnPortableUpdate.Add_Click({ Invoke-Safely { Start-PortableUpdate -Items (Get-SelectedPackage) } })

$btnSearch.Add_Click({ Invoke-Safely { Start-SearchSoftware -Query $txtSearchQuery.Text } })

$txtSearchQuery.Add_KeyDown({ param($source, $e) Invoke-Safely {
    if ($e.Key -eq 'Return') { Start-SearchSoftware -Query $txtSearchQuery.Text }
} })
$txtSearchQuery.Add_PreviewKeyDown({ param($source, $e) Invoke-Safely {
    if ($e.Key -eq 'Escape' -and $txtSearchQuery.Text) { $e.Handled = $true; $txtSearchQuery.Clear() }
} })
$btnClearSearch.Add_Click({ Invoke-Safely { $txtSearchQuery.Clear(); [void]$txtSearchQuery.Focus() } })

