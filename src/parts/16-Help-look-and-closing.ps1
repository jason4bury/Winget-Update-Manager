# Winget Update Manager, part 16 of 16: the Help window, the Look button, and closing the window.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Help window - the same look as About, sharing the main window's styles.
# ---------------------------------------------------------------------------
$script:HelpTopics = @(
    ,@('Updates', "Winget Update Manager checks for updates when it opens and lists the outdated apps. Upgrade All updates every one that isn't excluded; Upgrade Selected updates just the ones you pick (Ctrl+click or Shift+click to pick more than one). Check for Updates looks again.`n""Updates itself"" in the last column means winget lists an update but can't install it, for one of two reasons. The app was installed just for you while winget only has an installer for everyone (Docker Desktop is a common one), or winget only has a different kind of installer from the one the app was put on with (Microsoft Edge, which comes with Windows, is the usual one). Update those from inside the app itself; Upgrade All and Upgrade Selected leave them alone.`nIf an app you're updating is open (TapMap in the system tray, for example), you're asked whether to close it first. Its installer can't replace files while it runs. It's opened again when the updates finish.")
    ,@('Finding and installing apps', "Type in the search box and press Enter to search winget's sources, then Install Selected. Clear (the x beside it, or Esc) empties the search box. Installed Apps lists everything on the PC, including apps that didn't come from winget, and Uninstall Selected removes the ones you pick.")
    ,@('Keeping apps as they are', "Exclude Selected keeps the apps you pick out of Upgrade All. Exclusions are winget pins, so they also apply to winget upgrade --all and to unattended runs. Excluded Apps shows them, and lets you bring them back.")
    ,@('Moving to another PC', "Export List saves the apps on this PC to a file; Import List on the other PC installs them (winget export and winget import).")
    ,@('Portable apps', "For programs that run from a folder instead of being installed. Choose Folder picks the folder they're in (each app in its own folder inside it), then Check Portable Apps reads each app's version from its .exe and compares it with winget. Apps are matched to winget by name: a suggested match says ""check the match"" until you confirm it, either with Match Selected (which can also mark an app as not in winget, or pick a different .exe; the x beside its search box empties it) or when you update it.`nUpdate Selected downloads the new version with winget and copies it into the app's folder. Every file it replaces is kept in _Old versions inside your portable apps folder first, and settings files are left alone. Close the apps before updating. Apps that winget only has as an installer say ""installer only"" and are left for you to install.")
    ,@('Details and the log', "Select an app and the Details pane fills in by itself: publisher, licence, description, release notes and links. The log shows what winget is doing, with a progress card and a Cancel button that also stops the installer winget started. Save Log keeps a copy.")
    ,@('Options', "Include unknown versions: also list apps whose installed version winget can't read.`nSkip Microsoft Store source: leave Store apps out of checks and upgrades.`nTidy up new desktop icons: after installs and upgrades, remove new desktop icons whose names match the apps involved.")
    ,@('When winget has trouble', "Failed when searching source: try Reset Sources, then Diagnose Network, which also checks for a proxy or SSL inspection. Winget Update Manager needs administrator rights, so it asks when it starts.")
    ,@('Look and keys', "Look switches between Light, Dark and the same as Windows; the new look is used the next time it starts.`nF1  this help     Enter in the search box  search     Esc in the search box  empty it")
)
function Show-HelpWindow {
    [xml]$helpXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Help" Width="680" Height="640" MinWidth="480" MinHeight="400"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <DockPanel Margin="16">
        <Border DockPanel.Dock="Top" CornerRadius="20" Padding="16,12" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <StackPanel Orientation="Horizontal">
                <Image x:Name="HelpLogo" Width="54" Height="54" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel VerticalAlignment="Center">
                    <TextBlock Text="Help" FontSize="22" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <TextBlock Text="How Winget Update Manager works" Foreground="#FEFEFE"/>
                </StackPanel>
            </StackPanel>
        </Border>
        <Button x:Name="HelpClose" DockPanel.Dock="Bottom" HorizontalAlignment="Right" Content="Close" Tag="&#xE73E;" Style="{DynamicResource MintButton}"
                Margin="0,14,0,4" IsDefault="True" IsCancel="True"/>
        <ScrollViewer Margin="0,14,0,0" VerticalScrollBarVisibility="Auto">
            <StackPanel x:Name="HelpBody"/>
        </ScrollViewer>
    </DockPanel>
</Window>
'@
    $help = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $helpXaml)))
    $help.Add_SourceInitialized({ Set-DarkTitleBar $this })
    $help.Resources.MergedDictionaries.Add($window.Resources)
    $help.Owner = $window
    if ($window.Icon) { $help.Icon = $window.Icon }
    $help.Title = "Help - $($script:AppName) v$($script:AppVersion)"
    $help.FindName('HelpLogo').Source = $imgLogo.Source
    $body = $help.FindName('HelpBody')
    foreach ($t in $script:HelpTopics) {
        $card = New-Object System.Windows.Controls.Border
        $card.Style = $window.FindResource('CardBox')
        $card.Padding = New-Object System.Windows.Thickness 14, 12, 14, 12
        $card.Margin = New-Object System.Windows.Thickness 0, 0, 0, 10
        $stack = New-Object System.Windows.Controls.StackPanel
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = $t[0].ToUpper(); $title.Style = $window.FindResource('CardTitle')
        $text = New-Object System.Windows.Controls.TextBlock
        $text.Text = $t[1]; $text.TextWrapping = 'Wrap'; $text.LineHeight = 20
        [void]$stack.Children.Add($title); [void]$stack.Children.Add($text)
        $card.Child = $stack
        [void]$body.Children.Add($card)
    }
    $help.FindName('HelpClose').Add_Click({ Invoke-Safely { $help.Close() } })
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

