# Winget Update Manager, part 16 of 16: the Help window, the Look button, and closing the window.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Help window: one page per topic, with buttons along the top (like Download Queue Board's),
# in the main window's colours and styles.
# ---------------------------------------------------------------------------
$script:HelpText = @'
=== Updates
## Checking and updating
Winget Update Manager checks for updates when it opens and lists the outdated apps.
- Upgrade All updates every one that isn't excluded.
- Upgrade Selected updates just the ones you pick (Ctrl+click or Shift+click to pick more than one).
- Check for Updates looks again.
## "Updates itself"
"Updates itself" in the last column means winget lists an update but can't install it, for one of two reasons:
- The app was installed just for you while winget only has an installer for everyone (Docker Desktop is a common one).
- Winget only has a different kind of installer from the one the app was put on with (Microsoft Edge, which comes with Windows, is the usual one).
Update those from inside the app itself; Upgrade All and Upgrade Selected leave them alone.
## Apps that are open
If an app you're updating is open (TapMap in the system tray, for example), you're asked whether to close it first. Its installer can't replace files while it runs. It's opened again when the updates finish.

=== Apps
## Finding and installing apps
Type in the search box and press Enter to search winget's sources, then Install Selected. Clear (the x beside it, or Esc) empties the search box.
## Installed apps
Installed Apps lists everything on the PC, including apps that didn't come from winget, and Uninstall Selected removes the ones you pick.
## Keeping apps as they are
Exclude Selected keeps the apps you pick out of Upgrade All. Exclusions are winget pins, so they also apply to winget upgrade --all and to unattended runs. Excluded Apps shows them, and lets you bring them back.
## Moving to another PC
Export List saves the apps on this PC to a file; Import List on the other PC installs them (winget export and winget import).

=== Portable apps
## Portable apps
For programs that run from a folder instead of being installed.
1. Choose Folder picks the folder they're in (each app in its own folder inside it).
2. Check Portable Apps reads each app's version from its .exe and looks for a newer one. The Updates from column says where.
3. Apps are matched to winget by name: a suggested match says "check the match" until you confirm it, either with Match Selected (which can also mark an app as not in winget, pick a different .exe, or point it at a GitHub project; the x beside each box empties it) or when you update it.
## Where updates come from
- winget, when it has the app as a zip or a single .exe.
- GitHub, when winget only has an installer (or doesn't have the app) and the app's GitHub project has a Windows zip in its latest release. Many are found by themselves; for others, paste the GitHub page into Match Selected.
- PortableApps.com, for apps from there (GIMP Portable and so on): the version on the app's page is checked.
- Its own updater, for apps that come with one (an updater.bat, AutoUpdater.exe and the like).
## Updating them
Update Selected does what suits each app:
- winget and GitHub: downloads the new version and copies it into the app's folder. Every file it replaces is kept in _Old versions inside your portable apps folder first, and settings files are left alone.
- PortableApps.com: downloads its installer and opens it with the folder filled in. Check the folder, then click Install; your Data folder is kept.
- Its own updater: runs it in its own window. Click Check Portable Apps afterwards to see the new version.
- Installer only: opens the app's download page.
Close the apps before updating.

=== Details and options
## Details and the log
Select an app and the Details pane fills in by itself: publisher, licence, description, release notes and links. The log shows what winget is doing, with a progress card and a Cancel button that also stops the installer winget started. Save Log keeps a copy.
## Options
- Include unknown versions: also list apps whose installed version winget can't read.
- Skip Microsoft Store source: leave Store apps out of checks and upgrades.
- Tidy up new desktop icons: after installs and upgrades, remove new desktop icons whose names match the apps involved.

=== More
## When winget has trouble
Failed when searching source: try Reset Sources, then Diagnose Network, which also checks for a proxy or SSL inspection. Winget Update Manager needs administrator rights, so it asks when it starts.
## Look
Look switches between Light, Dark and the same as Windows; the new look is used the next time it starts.
## Keys
- F1: this help.
- Enter in the search box: search.
- Esc in the search box: empty it.
'@
function Show-HelpWindow {
    <# -Topic opens a page, such as More. #>
    param([string]$Topic = 'Updates')
    [xml]$helpXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Help" Width="1100" Height="880" MinWidth="560" MinHeight="420"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="14.5" Foreground="#2B2340">
    <DockPanel Margin="22,18,22,16">
        <WrapPanel x:Name="HelpTabs" DockPanel.Dock="Top" Margin="0,0,0,14"/>
        <Button x:Name="HelpClose" DockPanel.Dock="Bottom" HorizontalAlignment="Right" Content="Close" Tag="&#xE73E;" Style="{DynamicResource MintButton}"
                Margin="0,14,0,4" IsDefault="True" IsCancel="True"/>
        <Border BorderBrush="#EADFCB" BorderThickness="0,1,0,0" Padding="0,12,0,0">
            <ScrollViewer x:Name="HelpScroll" VerticalScrollBarVisibility="Auto">
                <StackPanel x:Name="HelpHost" Margin="0,0,14,0" MaxWidth="880" HorizontalAlignment="Left"/>
            </ScrollViewer>
        </Border>
    </DockPanel>
</Window>
'@
    $help = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $helpXaml)))
    $help.Add_SourceInitialized({ Set-DarkTitleBar $this })
    $help.Resources.MergedDictionaries.Add($window.Resources)
    $help.Owner = $window
    if ($window.Icon) { $help.Icon = $window.Icon }
    $wa = [Windows.SystemParameters]::WorkArea
    $help.Width = [math]::Min(1100, $wa.Width * 0.95); $help.Height = [math]::Min(880, $wa.Height * 0.95)
    $help.Title = "Help - $($script:AppName) v$($script:AppVersion)"
    $pages = [ordered]@{}
    $name = ''
    foreach ($line in ($script:HelpText -split "`r?`n")) {
        if ($line -match '^=== (.+)$') { $name = $Matches[1]; $pages[$name] = New-Object System.Collections.Generic.List[string]; continue }
        if ($name) { $pages[$name].Add($line) }
    }
    $state = @{ Window = $help; Pages = $pages; Host = $help.FindName('HelpHost'); Scroll = $help.FindName('HelpScroll'); Buttons = @{}; Accent = $window.FindResource('Periwinkle') }
    $state.Show = {
        param($st, [string]$Page)
        $panel = $st.Host
        $panel.Children.Clear()
        foreach ($k in $st.Buttons.Keys) {
            if ($k -eq $Page) { $st.Buttons[$k].Style = $st.Window.FindResource('SkyButton') } else { $st.Buttons[$k].Style = $st.Window.FindResource([System.Windows.Controls.Button]) }
        }
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = $Page; $title.FontSize = 22; $title.FontWeight = 'Bold'; $title.Margin = '0,0,0,4'
        [void]$panel.Children.Add($title)
        foreach ($line in $st.Pages[$Page]) {
            if (-not $line.Trim()) { continue }
            $tb = New-Object System.Windows.Controls.TextBlock
            $tb.TextWrapping = 'Wrap'; $tb.LineHeight = 22
            if ($line -match '^## (.+)$') {
                $tb.Text = $Matches[1]; $tb.FontWeight = 'SemiBold'; $tb.FontSize = 16; $tb.Foreground = $st.Accent; $tb.Margin = '0,16,0,6'
                [void]$panel.Children.Add($tb); continue
            }
            $mark = ''
            if ($line -match '^(\d+)\. (.+)$') { $mark = "$($Matches[1])."; $line = $Matches[2] }
            elseif ($line -match '^- (.+)$') { $mark = [string][char]0x2022; $line = $Matches[1] }
            if ($mark) {
                $row = New-Object System.Windows.Controls.DockPanel
                $row.Margin = '6,2,0,4'
                $m = New-Object System.Windows.Controls.TextBlock
                $m.Text = $mark; $m.Width = 26; $m.Foreground = $st.Accent; $m.FontWeight = 'SemiBold'; $m.LineHeight = 22
                [System.Windows.Controls.DockPanel]::SetDock($m, 'Left')
                $tb.Text = $line
                [void]$row.Children.Add($m); [void]$row.Children.Add($tb)
                [void]$panel.Children.Add($row); continue
            }
            $tb.Text = $line; $tb.Margin = '0,0,0,6'
            [void]$panel.Children.Add($tb)
        }
        $st.Scroll.ScrollToTop()
    }
    $tabs = $help.FindName('HelpTabs')
    foreach ($p in $pages.Keys) {
        $b = New-Object System.Windows.Controls.Button
        $b.Content = $p; $b.Margin = '0,0,8,8'; $b.MinWidth = 90; $b.Tag = @{ St = $state; Page = $p }
        $b.Add_Click({ & $this.Tag.St.Show $this.Tag.St $this.Tag.Page })
        $state.Buttons[$p] = $b
        [void]$tabs.Children.Add($b)
    }
    if (-not $pages.Contains($Topic)) { $Topic = @($pages.Keys)[0] }
    & $state.Show $state $Topic
    $help.FindName('HelpClose').Add_Click({ Invoke-Safely { [Windows.Window]::GetWindow($this).Close() } })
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
$btnLook.Add_Click({ Invoke-Safely { Switch-Look } })
$btnHelp.Add_Click({ Invoke-Safely { Show-HelpWindow } })
$window.Add_PreviewKeyDown({ param($s, $e) Invoke-Safely { if ($e.Key -eq 'F1') { Show-HelpWindow; $e.Handled = $true } } })

$btnAbout.Add_Click({ Invoke-Safely {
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
} })

# Exit button and the window's own close (X) button go through the same check.
$btnExit.Add_Click({ Invoke-Safely { $window.Close() } })

$window.Add_Closing({ param($source, $e) Invoke-Safely {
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
} })

