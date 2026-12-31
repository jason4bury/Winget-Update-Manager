# Winget Update Manager, part 8 of 16: the details pane.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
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

    if ($script:gridMode -eq 'portable' -and (-not $item.Id -or $item.Kind -in @('github', 'portableapps', 'self') -or $item.SourceText -like 'GitHub*')) {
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
        try { if (-not $script:detailsProc.HasExited) { Stop-ProcessTree -Process $script:detailsProc } } catch { }  # best effort: it may have ended
        try { $script:detailsProc.Dispose() } catch { }  # best effort: disposing
    }
    if ($script:detailsOut -or $script:detailsErr) {
        Remove-Item -LiteralPath $script:detailsOut, $script:detailsErr -ErrorAction SilentlyContinue
    }
    $script:detailsProc = $null; $script:detailsOut = $null; $script:detailsErr = $null
    $script:detailsKey  = $null; $script:detailsLookupItem = $null
}

$detailsDelayTimer.Add_Tick({ Invoke-Safely { Show-PackageDetail } })

$detailsPollTimer.Add_Tick({ Invoke-Safely {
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
    try { $code = $p.ExitCode } catch { }  # no exit code counts as a failed lookup below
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
} })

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
    if ($script:Demo) { Write-AppLog "Demo mode: the browser isn't opened ($Url is made up).`r`n"; return }
    # Launched via explorer.exe so the browser opens un-elevated as the normal user,
    # rather than inheriting this app's administrator rights.
    try { Start-Process -FilePath 'explorer.exe' -ArgumentList "`"$Url`"" } catch { Write-AppLog "Couldn't open $($Url): $($_.Exception.Message)`r`n" }
}

