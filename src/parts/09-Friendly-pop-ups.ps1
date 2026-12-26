# Winget Update Manager, part 9 of 16: questions and notes in the app's own style.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Friendly pop-ups (questions and notes in the app's own style)
# ---------------------------------------------------------------------------
function Show-FriendlyDialog {
    # The app's own pop-up, in place of the plain Windows message box: same cream
    # background, rounded cards and chunky buttons as the main window.
    # Returns $true for the Yes/OK button, $false for No or closing the window.
    param(
        [string]$Title,
        [string]$Message,
        [ValidateSet('Question', 'Warning', 'Error', 'Info')][string]$Kind = 'Info',
        [object[]]$Items,
        [string]$ItemsTitle = 'THESE APPS',
        [string]$YesText = 'OK',
        [string]$NoText,
        [switch]$Danger,
        [int]$MaxItems = 40
    )

    $look = switch ($Kind) {
        'Question' { @{ Fill = '#7FD8FF'; Glyph = [string][char]0xE897; Sound = $null } }
        'Warning'  { @{ Fill = '#FFE066'; Glyph = [string][char]0xE7BA; Sound = 'Exclamation' } }
        'Error'    { @{ Fill = '#FFB4C2'; Glyph = [string][char]0xE783; Sound = 'Hand' } }
        default    { @{ Fill = '#7BE0A0'; Glyph = [string][char]0xE946; Sound = $null } }
    }

    try {
        [xml]$dlgXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="500" SizeToContent="Height" ResizeMode="NoResize"
        WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13" Foreground="#2B2340">
    <StackPanel Margin="16">
        <Border CornerRadius="20" Padding="14,10" BorderBrush="#2B2340" BorderThickness="1.5">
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
                <Image x:Name="DlgLogo" Width="54" Height="54" Margin="0,0,12,0" RenderOptions.BitmapScalingMode="HighQuality"/>
                <TextBlock x:Name="DlgTitle" Grid.Column="1" FontSize="19" FontWeight="Bold" Foreground="#FEFEFE"
                           TextWrapping="Wrap" VerticalAlignment="Center"/>
            </Grid>
        </Border>

        <Border Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,14,0,0">
            <Grid>
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                </Grid.ColumnDefinitions>
                <Border x:Name="DlgBadge" Width="40" Height="40" CornerRadius="20" BorderBrush="#2B2340" BorderThickness="1.5"
                        VerticalAlignment="Top" Margin="0,0,12,0">
                    <TextBlock x:Name="DlgGlyph" FontFamily="Segoe MDL2 Assets" FontSize="18" Foreground="#2B2341"
                               HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Border>
                <TextBlock x:Name="DlgMessage" Grid.Column="1" TextWrapping="Wrap" LineHeight="20" VerticalAlignment="Center"/>
            </Grid>
        </Border>

        <Border x:Name="DlgItemsCard" Style="{DynamicResource CardBox}" Padding="14,12" Margin="0,12,0,0" Visibility="Collapsed">
            <StackPanel>
                <TextBlock x:Name="DlgItemsTitle" Style="{DynamicResource CardTitle}"/>
                <ScrollViewer MaxHeight="210" VerticalScrollBarVisibility="Auto">
                    <StackPanel x:Name="DlgItems"/>
                </ScrollViewer>
            </StackPanel>
        </Border>

        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,16,0,0">
            <Button x:Name="DlgNo" Tag="&#xE711;" Style="{DynamicResource LilacButton}" Margin="0,0,10,4"/>
            <Button x:Name="DlgYes" Tag="&#xE73E;" Style="{DynamicResource MintButton}" Margin="0,0,0,4"/>
        </StackPanel>
    </StackPanel>
</Window>
'@
        $dlg = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader (ConvertTo-ThemedXml $dlgXaml)))
        $dlg.Add_SourceInitialized({ Set-DarkTitleBar $this })
        $dlg.Resources.MergedDictionaries.Add($window.Resources)
        if ($window.IsLoaded) { $dlg.Owner = $window } else { $dlg.WindowStartupLocation = 'CenterScreen' }
        if ($window.Icon) { $dlg.Icon = $window.Icon }

        $dlg.Title = $Title
        $dlg.FindName('DlgLogo').Source  = $imgLogo.Source
        $dlg.FindName('DlgTitle').Text   = $Title
        $dlg.FindName('DlgMessage').Text = $Message
        $dlg.FindName('DlgGlyph').Text   = $look.Glyph
        $dlg.FindName('DlgBadge').Background = (New-Object System.Windows.Media.BrushConverter).ConvertFromString($look.Fill)

        $list = @($Items | Where-Object { $_ })
        if ($list.Count -gt 0) {
            $dlg.FindName('DlgItemsCard').Visibility = 'Visible'
            $dlg.FindName('DlgItemsTitle').Text = $ItemsTitle
            $panel = $dlg.FindName('DlgItems')
            $soft  = (New-Object System.Windows.Media.BrushConverter).ConvertFromString((Convert-ThemeColour '#5E5672'))
            foreach ($item in ($list | Select-Object -First $MaxItems)) {
                $row = New-Object System.Windows.Controls.TextBlock
                $row.TextWrapping = 'Wrap'
                $row.Margin = New-Object System.Windows.Thickness(2, 0, 0, 5)
                $row.Inlines.Add((New-Object System.Windows.Documents.Run(([string][char]0x2022) + '  ')))
                if ($item -is [string]) {
                    $row.Inlines.Add((New-Object System.Windows.Documents.Run($item)))
                } else {
                    $name = New-Object System.Windows.Documents.Run([string]$item.Name)
                    $name.FontWeight = 'SemiBold'
                    $row.Inlines.Add($name)
                    if ($item.Id -and $item.Id -ne $item.Name) {
                        $id = New-Object System.Windows.Documents.Run("   $($item.Id)")
                        $id.Foreground = $soft
                        $id.FontSize = 12
                        $row.Inlines.Add($id)
                    }
                }
                [void]$panel.Children.Add($row)
            }
            if ($list.Count -gt $MaxItems) {
                $more = New-Object System.Windows.Controls.TextBlock
                $more.Text = "...and $($list.Count - $MaxItems) more"
                $more.Foreground = $soft
                $more.Margin = New-Object System.Windows.Thickness(2, 2, 0, 0)
                [void]$panel.Children.Add($more)
            }
        }

        $yes = $dlg.FindName('DlgYes')
        $no  = $dlg.FindName('DlgNo')
        $yes.Content = $YesText
        if ($Danger) { $yes.Style = $dlg.FindResource('BlushButton') }
        if ($NoText) {
            $no.Content = $NoText
            $no.IsCancel = $true
            # For risky actions, Enter means "no" - the safe choice has to be the easy one.
            if ($Danger) { $no.IsDefault = $true } else { $yes.IsDefault = $true }
        } else {
            $no.Visibility = 'Collapsed'
            $yes.IsDefault = $true
            $yes.IsCancel  = $true
        }
        $yes.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).DialogResult = $true })
        $no.Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).DialogResult = $false })
        $dlg.Add_ContentRendered({ param($s, $e)
            $target = if ($s.FindName('DlgNo').IsDefault) { $s.FindName('DlgNo') } else { $s.FindName('DlgYes') }
            [void]$target.Focus()
        })

        if ($look.Sound) { try { [System.Media.SystemSounds]::($look.Sound).Play() } catch { } }  # cosmetic: no sound
        return ($dlg.ShowDialog() -eq $true)
    } catch {
        # Never lose the question: fall back to the plain Windows box.
        $text = $Message
        if (@($Items).Count -gt 0) {
            $text += "`r`n`r`n" + ((@($Items) | Select-Object -First 15 | ForEach-Object {
                if ($_ -is [string]) { "  - $_" } else { "  - $($_.Name) ($($_.Id))" } }) -join "`r`n")
        }
        $icon = switch ($Kind) { 'Info' { 'Information' } default { $Kind } }
        if ($NoText) {
            return ([System.Windows.MessageBox]::Show($text, $Title, 'YesNo', $icon) -eq 'Yes')
        }
        [void][System.Windows.MessageBox]::Show($text, $Title, 'OK', $icon)
        return $true
    }
}

# Every event handler runs through this guard. If something goes wrong in one, the log pane says
# what and where, a plain message says so, and the app keeps going instead of closing.
function Invoke-Safely([scriptblock]$Action) {
    try { & $Action }
    catch {
        $problem = $_
        try { Write-AppLog "`r`nError: $($problem.Exception.Message) $($problem.InvocationInfo.PositionMessage)`r`n" } catch { }  # the log pane itself may be what failed
        # One message at a time: a timer that keeps failing while the message is open only logs.
        if ($script:showingSafelyError) { return }
        $script:showingSafelyError = $true
        try { [void](Show-FriendlyDialog -Kind Error -Title 'Something went wrong' -YesText 'OK' -Message "Something went wrong:`r`n`r`n$($problem.Exception.Message)") }
        finally { $script:showingSafelyError = $false }
    }
}

