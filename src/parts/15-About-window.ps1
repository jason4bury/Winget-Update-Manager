# Winget Update Manager, part 15 of 16: the About window.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# About window - same look as the main window. It shares the main window's
# styles (merged in after loading, so they're referenced with DynamicResource),
# so the two can't drift apart.
# ---------------------------------------------------------------------------
$script:AboutWhatsNew = [ordered]@{
    $script:AppVersion = @(
        'Help has a new look, like Download Queue Board''s: buttons along the top for each topic, a big title for the page, headings in the app''s colour, and bullets and numbers. The wording is the same, just grouped into pages'
    )
    '1.14' = @(
        'Demo mode now has made-up portable apps too, so the Portable Apps button shows a filled list (with every kind of status) instead of saying it isn''t part of the demo',
        'Easier-to-see scrollbars in the light look: the scrollbar handle is darker'
    )
    '1.13' = @(
        'A demo mode for tests and pictures (-Demo): made-up updates, no admin prompt, and winget is never run, so nothing is installed or upgraded'
    )
    '1.12' = @(
        'If something goes wrong when you click a button, the app now says so and keeps going, instead of closing',
        'Problems reading or saving settings now show in the log instead of passing silently'
    )
    '1.11' = @(
        'A clear button (x) beside the search box under Find New Apps (Esc does the same), and one beside the search box in Match Selected'
    )
    '1.10' = @(
        'About shows where your settings are kept and links to the app''s GitHub page'
    )
    '1.09' = @(
        'Apps winget won''t update because it only has a different kind of installer for them (such as Microsoft Edge, which comes with Windows) are marked "Updates itself" too, with a note saying why and what to do'
    )
    '1.08' = @(
        'Apps that are open (such as TapMap in the system tray) are closed before they''re updated, if you say so, and opened again afterwards - their installers can''t replace files while they run'
    )
    '1.07' = @(
        'Choosing a folder opens Windows'' own Explorer-style folder window instead of the old Browse For Folder tree.'
    )
    '1.06' = @(
        'Apps winget can''t update (such as Docker Desktop installed just for you) are marked "Updates itself", with a note saying why and what to do',
        'Upgrade Selected leaves those apps alone instead of failing, and the summary explains a "no installer fits" result',
        'The log wraps long lines, so there''s no scrolling sideways to read them'
    )
    '1.05' = @(
        'Portable Apps: checks a folder of apps that run from a folder (not installed) for newer versions in winget',
        'Match Selected picks each app''s winget package once; Update Selected copies the new version in, keeping the old files in _Old versions'
    )
    '1.04' = @(
        'Slim rounded scrollbars, like the Home Launcher'
    )
    '1.03' = @(
        'A dark look: the Look button picks Light, Dark or the same as Windows',
        'Help: the Help button (or F1) explains every button, the options and what to do when winget has trouble'
    )
    '1.02' = @(
        'No exe any more: it runs as a script from a shortcut, so antivirus no longer flags it by mistake',
        'Pin it to the taskbar and the button keeps its own icon; it still asks for admin rights when it starts'
    )
    '1.01' = @(
        'The Details pane fills in by itself when you select an app - no Show Details button to click',
        'Details you have already looked at appear instantly, and the list stays usable while they load'
    )
    '1.00' = @(
        'First release in the new house style, with settings now in %APPDATA%\Winget Update Manager',
        'A failed check now says so, instead of showing "You''re all up to date"',
        'Desktop icon tidy-up is pickier, so it leaves unrelated new icons alone',
        'Search ignores characters that could upset the winget command line'
    )
}

function Show-AboutWindow {
    [xml]$aboutXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="About" Width="560" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <StackPanel Margin="16">
        <Border CornerRadius="20" Padding="16,12" BorderBrush="#2B2340" BorderThickness="1.5">
            <Border.Background>
                <LinearGradientBrush StartPoint="0,0" EndPoint="1,1">
                    <GradientStop Color="#3FA4EE" Offset="0"/>
                    <GradientStop Color="#5B6CF0" Offset="1"/>
                </LinearGradientBrush>
            </Border.Background>
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Image x:Name="AboutLogo" Width="76" Height="76" Margin="0,0,14,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock x:Name="AboutName" FontSize="22" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <Border CornerRadius="10" Background="#2B2341" Padding="10,3" Margin="0,6,0,0" HorizontalAlignment="Left">
                        <TextBlock x:Name="AboutVersion" Foreground="#FEFEFE" FontWeight="SemiBold"/>
                    </Border>
                </StackPanel>
            </Grid>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="16,14" Margin="0,14,0,0">
            <StackPanel>
                <TextBlock Text="WHAT IT DOES" Style="{DynamicResource CardTitle}"/>
                <TextBlock TextWrapping="Wrap" LineHeight="20">
                    A friendly front end for winget, the Windows Package Manager. Check for updates and
                    upgrade one app, several or everything at once; find and install new software; see and
                    uninstall what's installed; keep chosen apps out of bulk upgrades; and copy a set of apps
                    to another PC. It can also run unattended with -UpgradeAll for Task Scheduler or Intune.
                </TextBlock>
            </StackPanel>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="16,14" Margin="0,12,0,0">
            <StackPanel x:Name="AboutNew"/>
        </Border>

        <Grid Margin="2,14,0,0">
            <Grid.ColumnDefinitions>
                <ColumnDefinition Width="*"/>
                <ColumnDefinition Width="Auto"/>
            </Grid.ColumnDefinitions>
            <StackPanel Grid.Column="0" VerticalAlignment="Center">
                <TextBlock x:Name="AboutFooter" Foreground="#5E5672" TextWrapping="Wrap"/>
                <TextBlock x:Name="AboutData" Foreground="#5E5672" TextWrapping="Wrap" Margin="0,2,0,0"/>
                <TextBlock Margin="0,2,0,0" TextWrapping="Wrap"><Hyperlink x:Name="AboutRepo" Foreground="#5B6CF0"><Run x:Name="AboutRepoText"/></Hyperlink></TextBlock>
                <TextBlock x:Name="AboutCopyright" Foreground="#8A80A0" FontSize="12" Margin="0,2,0,0" TextWrapping="Wrap"/>
            </StackPanel>
            <Button x:Name="AboutClose" Grid.Column="1" Content="Close" Tag="&#xE73E;" Style="{DynamicResource MintButton}"
                    Margin="12,0,0,0" IsDefault="True" IsCancel="True"/>
        </Grid>
    </StackPanel>
</Window>
'@

    $about = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $aboutXaml)))
    $about.Add_SourceInitialized({ Set-DarkTitleBar $this })
    # Share the main window's styles (buttons, cards, titles).
    $about.Resources.MergedDictionaries.Add($window.Resources)
    $about.Owner = $window
    if ($window.Icon) { $about.Icon = $window.Icon }

    $about.FindName('AboutLogo').Source   = $imgLogo.Source
    $about.Title = "About $($script:AppName)"
    $about.FindName('AboutName').Text     = $script:AppName
    $about.FindName('AboutVersion').Text  = "Version $script:AppVersion"
    $about.FindName('AboutCopyright').Text = "Copyright (c) 2026 Jason Rhodes - MIT licence"
    $about.FindName('AboutData').Text = "Your settings and lists are kept on this PC in $(Join-Path $env:APPDATA $script:AppName)"
    $repoUrl = 'https://github.com/jason4bury/Winget-Update-Manager'
    $about.FindName('AboutRepoText').Text = $repoUrl
    $about.FindName('AboutRepo').NavigateUri = [Uri]$repoUrl
    $about.FindName('AboutRepo').Add_RequestNavigate({ param($s, $e) Invoke-Safely { Open-Url -Url $e.Uri.AbsoluteUri; $e.Handled = $true } })

    $wingetVersion = Get-WingetVersion
    $about.FindName('AboutFooter').Text = "winget $wingetVersion  -  running as Administrator"

    # "What's new" lists, newest first.
    $panel  = $about.FindName('AboutNew')
    $bullet = [string][char]0x2022
    $first  = $true
    foreach ($version in $script:AboutWhatsNew.Keys) {
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = if ($first) { "WHAT'S NEW IN V$version" } else { "ALSO NEW IN V$version" }
        $title.Style = $about.FindResource('CardTitle')
        if (-not $first) { $title.Margin = New-Object System.Windows.Thickness(2, 12, 0, 6) }
        [void]$panel.Children.Add($title)

        foreach ($line in $script:AboutWhatsNew[$version]) {
            $row = New-Object System.Windows.Controls.TextBlock
            $row.Text = "$bullet  $line"
            $row.TextWrapping = 'Wrap'
            $row.Margin = New-Object System.Windows.Thickness(4, 0, 0, 4)
            [void]$panel.Children.Add($row)
        }
        $first = $false
    }

    $about.FindName('AboutClose').Add_Click({ Invoke-Safely { $about.Close() } }.GetNewClosure())
    [void]$about.ShowDialog()
}

