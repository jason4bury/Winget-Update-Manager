# Winget Update Manager, part 4 of 16: the light and dark looks, and the main window's layout (XAML).
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Look: the light look (cream, white cards) or a dark version of it. The Theme
# setting picks one when the window opens: Light, Dark or System (follow
# Windows). Every window's XAML and every colour made in code passes through
# Convert-ThemeColour, which swaps each light colour for its dark partner.
# The blue header, the mascot and the bright message badges stay the same.
# ---------------------------------------------------------------------------
$script:DarkColours = @{
    '#FFF7EA' = '#1B1824'; '#FFFFFF' = '#26222F'; '#FBF7F0' = '#221E2B'; '#F3ECDD' = '#2C2838'; '#EADFCB' = '#3B3549'
    '#2B2340' = '#ECE6F7'; '#5E5672' = '#BDB4D0'; '#8A80A0' = '#A69CBE'; '#9D93C0' = '#ACA2CB'; '#EEE8FF' = '#3A3354'
    '#EDE8FF' = '#3A3354'; '#CDEFFF' = '#24465C'; '#CFE0FF' = '#33406B'; '#7BE0A0' = '#2E7D4F'; '#FFE066' = '#7A6414'
    '#FFB4C2' = '#7E3B4A'; '#7FD8FF' = '#2C6A86'
    '#C9CDD8' = '#3E4350'; '#8A90A2' = '#8E95A6'; '#5A6072' = '#A3A9B8'
}
$script:ThemeMode = 'Light'
try {
    if (Test-Path -LiteralPath (Join-Path $env:APPDATA "$($script:AppName)\settings.json")) {
        $t = (Get-Content -LiteralPath (Join-Path $env:APPDATA "$($script:AppName)\settings.json") -Raw -Encoding UTF8 | ConvertFrom-Json).Theme
        if ($t -in 'Light', 'Dark', 'System') { $script:ThemeMode = [string]$t }
    }
} catch { }  # no log pane yet; Import-AppSetting reads the same file later and logs a problem
function Test-DarkLook([string]$Mode) {
    if ($Mode -eq 'Dark') { return $true }
    if ($Mode -eq 'System') {
        try { return ([int](Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' -Name AppsUseLightTheme -ErrorAction Stop).AppsUseLightTheme -eq 0) } catch { return $false }  # no such setting: Windows is in its light look
    }
    return $false
}
$script:IsDark = Test-DarkLook $script:ThemeMode
function Convert-ThemeColour([string]$Text) {
    if (-not $script:IsDark -or -not $Text) { return $Text }
    return [regex]::Replace($Text, '#([0-9A-Fa-f]{2})?([0-9A-Fa-f]{6})\b', {
        param($m)
        $key = '#' + $m.Groups[2].Value.ToUpperInvariant()
        if ($script:DarkColours.ContainsKey($key)) { '#' + $m.Groups[1].Value + $script:DarkColours[$key].Substring(1) } else { $m.Value }
    })
}
function ConvertTo-ThemedXml([xml]$Doc) { return [xml](Convert-ThemeColour $Doc.OuterXml) }
function Set-DarkTitleBar($Win) {
    if (-not $script:IsDark) { return }
    try {
        if (-not ('WingetUpdateManager.Dwm' -as [type])) {
            Add-Type -Namespace 'WingetUpdateManager' -Name 'Dwm' -MemberDefinition '[DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);'
        }
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($Win)).Handle
        $v = 1
        if ($hwnd -ne [IntPtr]::Zero) { [void][WingetUpdateManager.Dwm]::DwmSetWindowAttribute($hwnd, 20, [ref]$v, 4) }
    } catch { }  # cosmetic: older Windows keeps a light title bar
}

# ---------------------------------------------------------------------------
# UI definition
# ---------------------------------------------------------------------------
[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Winget Update Manager" Height="1120" Width="2200" MinWidth="940" MinHeight="660"
        WindowStartupLocation="CenterScreen" Background="#FFF7EA" FontFamily="Segoe UI" FontSize="13"
        Foreground="#2B2340">
    <Window.Resources>
        <!-- Palette, matching the box mascot -->
        <SolidColorBrush x:Key="Ink" Color="#2B2340"/>
        <SolidColorBrush x:Key="SoftInk" Color="#5E5672"/>
        <SolidColorBrush x:Key="Card" Color="#FFFFFF"/>
        <SolidColorBrush x:Key="CardEdge" Color="#EADFCB"/>
        <SolidColorBrush x:Key="Mint" Color="#7BE0A0"/>
        <SolidColorBrush x:Key="Sky" Color="#7FD8FF"/>
        <SolidColorBrush x:Key="Periwinkle" Color="#5B7CFA"/>
        <SolidColorBrush x:Key="Sun" Color="#FFE066"/>
        <SolidColorBrush x:Key="Blush" Color="#FFB4C2"/>
        <SolidColorBrush x:Key="Lilac" Color="#EEE8FF"/>

        <!-- Rounded "pill" buttons. Tag holds an optional Segoe MDL2 Assets icon glyph. -->
        <Style TargetType="Button">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="BorderBrush" Value="#2B2340"/>
            <Setter Property="BorderThickness" Value="1.5"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Height" Value="34"/>
            <Setter Property="Padding" Value="14,0"/>
            <Setter Property="Margin" Value="0,0,8,8"/>
            <Setter Property="MinWidth" Value="40"/>
            <Setter Property="Cursor" Value="Hand"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="Button">
                        <Grid>
                            <Border x:Name="Shadow" CornerRadius="17" Background="#2B2341" Margin="0,3,0,-3" Opacity="0.9"/>
                            <Border x:Name="Face" CornerRadius="17" Background="{TemplateBinding Background}"
                                    BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}">
                                <Grid>
                                    <Border x:Name="Glow" CornerRadius="16" Background="#FFFFFF" Opacity="0"/>
                                    <StackPanel Orientation="Horizontal" HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"
                                                Margin="{TemplateBinding Padding}">
                                        <TextBlock x:Name="Glyph" Text="{TemplateBinding Tag}" FontFamily="Segoe MDL2 Assets"
                                                   FontSize="14" FontWeight="Normal" VerticalAlignment="Center" Margin="0,1,7,0"/>
                                        <ContentPresenter VerticalAlignment="Center"/>
                                    </StackPanel>
                                </Grid>
                            </Border>
                        </Grid>
                        <ControlTemplate.Triggers>
                            <Trigger Property="Tag" Value="{x:Null}">
                                <Setter TargetName="Glyph" Property="Visibility" Value="Collapsed"/>
                            </Trigger>
                            <Trigger Property="IsMouseOver" Value="True">
                                <Setter TargetName="Glow" Property="Opacity" Value="0.35"/>
                            </Trigger>
                            <Trigger Property="IsPressed" Value="True">
                                <Setter TargetName="Face" Property="RenderTransform">
                                    <Setter.Value><TranslateTransform Y="2"/></Setter.Value>
                                </Setter>
                                <Setter TargetName="Shadow" Property="Margin" Value="0,1,0,-1"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.4"/>
                                <Setter Property="Cursor" Value="Arrow"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>
        <Style x:Key="MintButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#7BE0A0"/>
        </Style>
        <Style x:Key="SkyButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#CDEFFF"/>
        </Style>
        <Style x:Key="SunButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFE066"/>
        </Style>
        <Style x:Key="BlushButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFB4C2"/>
        </Style>
        <Style x:Key="LilacButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#EEE8FF"/>
        </Style>
        <Style x:Key="HeaderButton" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="Margin" Value="8,0,0,0"/>
        </Style>

        <!-- Rounded text boxes for search and filter -->
        <Style x:Key="PillBox" TargetType="TextBox">
            <Setter Property="Height" Value="34"/>
            <Setter Property="Padding" Value="12,0"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="TextBox">
                        <Border x:Name="Box" CornerRadius="17" Background="#FFFFFF" BorderBrush="#2B2340" BorderThickness="1.5">
                            <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}" VerticalAlignment="Center"/>
                        </Border>
                        <ControlTemplate.Triggers>
                            <Trigger Property="IsKeyboardFocused" Value="True">
                                <Setter TargetName="Box" Property="BorderBrush" Value="#5B7CFA"/>
                                <Setter TargetName="Box" Property="BorderThickness" Value="2"/>
                            </Trigger>
                            <Trigger Property="IsEnabled" Value="False">
                                <Setter Property="Opacity" Value="0.5"/>
                            </Trigger>
                        </ControlTemplate.Triggers>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
        </Style>

        <!-- White rounded cards -->
        <Style x:Key="CardBox" TargetType="Border">
            <Setter Property="Background" Value="#FFFFFF"/>
            <Setter Property="BorderBrush" Value="#EADFCB"/>
            <Setter Property="BorderThickness" Value="1.5"/>
            <Setter Property="CornerRadius" Value="16"/>
            <Setter Property="Padding" Value="12,12,4,4"/>
        </Style>
        <Style x:Key="CardTitle" TargetType="TextBlock">
            <Setter Property="FontSize" Value="11"/>
            <Setter Property="FontWeight" Value="Bold"/>
            <Setter Property="Foreground" Value="#8A80A0"/>
            <Setter Property="Margin" Value="2,0,0,6"/>
        </Style>

        <!-- Friendly data grid -->
        <Style TargetType="DataGridColumnHeader">
            <Setter Property="Background" Value="#EEE8FF"/>
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="FontWeight" Value="SemiBold"/>
            <Setter Property="Padding" Value="10,8"/>
            <Setter Property="BorderThickness" Value="0"/>
        </Style>
        <Style TargetType="DataGridCell">
            <Setter Property="BorderThickness" Value="0"/>
            <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
            <Setter Property="Template">
                <Setter.Value>
                    <ControlTemplate TargetType="DataGridCell">
                        <Border Background="{TemplateBinding Background}" Padding="10,0">
                            <ContentPresenter VerticalAlignment="Center"/>
                        </Border>
                    </ControlTemplate>
                </Setter.Value>
            </Setter>
            <Style.Triggers>
                <Trigger Property="IsSelected" Value="True">
                    <Setter Property="Background" Value="#CFE0FF"/>
                    <Setter Property="Foreground" Value="#2B2340"/>
                </Trigger>
            </Style.Triggers>
        </Style>
        <Style TargetType="CheckBox">
            <Setter Property="Foreground" Value="#2B2340"/>
            <Setter Property="VerticalContentAlignment" Value="Center"/>
        </Style>
        <!-- Slim rounded scrollbar, as in the Home Launcher: a thin handle with no arrow buttons on a
             clear track. It widens a little while the pointer is over the bar and darkens on hover and drag. -->
        <Style TargetType="ScrollBar">
            <Setter Property="Background" Value="Transparent"/>
            <Style.Triggers>
                <Trigger Property="Orientation" Value="Vertical">
                    <Setter Property="Width" Value="12"/>
                    <Setter Property="MinWidth" Value="12"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent">
                                    <Track x:Name="PART_Track" IsDirectionReversed="True">
                                        <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb>
                                                <Thumb.Template>
                                                    <ControlTemplate TargetType="Thumb">
                                                        <Border x:Name="ThumbBar" Width="6" Margin="0,3" CornerRadius="4" HorizontalAlignment="Center" Background="#C9CDD8"/>
                                                        <ControlTemplate.Triggers>
                                                            <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Width" Value="9"/></DataTrigger>
                                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#8A90A2"/></Trigger>
                                                            <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#5A6072"/></Trigger>
                                                        </ControlTemplate.Triggers>
                                                    </ControlTemplate>
                                                </Thumb.Template>
                                            </Thumb>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
                <Trigger Property="Orientation" Value="Horizontal">
                    <Setter Property="Height" Value="12"/>
                    <Setter Property="MinHeight" Value="12"/>
                    <Setter Property="Template">
                        <Setter.Value>
                            <ControlTemplate TargetType="ScrollBar">
                                <Grid Background="Transparent">
                                    <Track x:Name="PART_Track">
                                        <Track.DecreaseRepeatButton><RepeatButton Command="ScrollBar.PageLeftCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.DecreaseRepeatButton>
                                        <Track.Thumb>
                                            <Thumb>
                                                <Thumb.Template>
                                                    <ControlTemplate TargetType="Thumb">
                                                        <Border x:Name="ThumbBar" Height="6" Margin="3,0" CornerRadius="4" VerticalAlignment="Center" Background="#C9CDD8"/>
                                                        <ControlTemplate.Triggers>
                                                            <DataTrigger Binding="{Binding IsMouseOver, RelativeSource={RelativeSource AncestorType=ScrollBar}}" Value="True"><Setter TargetName="ThumbBar" Property="Height" Value="9"/></DataTrigger>
                                                            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#8A90A2"/></Trigger>
                                                            <Trigger Property="IsDragging" Value="True"><Setter TargetName="ThumbBar" Property="Background" Value="#5A6072"/></Trigger>
                                                        </ControlTemplate.Triggers>
                                                    </ControlTemplate>
                                                </Thumb.Template>
                                            </Thumb>
                                        </Track.Thumb>
                                        <Track.IncreaseRepeatButton><RepeatButton Command="ScrollBar.PageRightCommand" Opacity="0" Focusable="False" IsTabStop="False"/></Track.IncreaseRepeatButton>
                                    </Track>
                                </Grid>
                            </ControlTemplate>
                        </Setter.Value>
                    </Setter>
                </Trigger>
            </Style.Triggers>
        </Style>
        <!-- The small square where the two scrollbars meet: clear, not light grey. -->
        <Style TargetType="ScrollViewer"><Style.Resources><SolidColorBrush x:Key="{x:Static SystemColors.ControlBrushKey}" Color="Transparent"/></Style.Resources></Style>
    </Window.Resources>

    <Grid Margin="16">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
            <ColumnDefinition Width="232"/>
            <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <!-- Header -->
        <Border Grid.Row="0" Grid.ColumnSpan="2" CornerRadius="20" Padding="14,8" Margin="0,0,0,14" BorderBrush="#2B2340" BorderThickness="1.5">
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
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Image x:Name="ImgLogo" Grid.Column="0" Width="58" Height="58" Margin="0,0,12,0" VerticalAlignment="Center"
                       RenderOptions.BitmapScalingMode="HighQuality"/>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                    <TextBlock x:Name="TxtAppName" Text="Winget Update Manager" FontSize="23" FontWeight="Bold" Foreground="#FEFEFE"/>
                    <TextBlock x:Name="TxtGreeting" Text="Keeping your apps fresh, no terminal needed." FontSize="13" Foreground="#FEFEFE" Margin="1,1,0,0"/>
                </StackPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <Button x:Name="BtnLook" Content="Look" Tag="&#xE790;" Style="{StaticResource HeaderButton}" ToolTip="Light, dark, or the same as Windows. Used the next time it starts."/>
                    <Button x:Name="BtnHelp" Content="Help" Tag="&#xE897;" Style="{StaticResource HeaderButton}" ToolTip="How Winget Update Manager works (F1)"/>
                    <Button x:Name="BtnAbout" Content="About" Tag="&#xE946;" Style="{StaticResource HeaderButton}"/>
                    <Button x:Name="BtnExit" Content="Exit" Tag="&#xE7E8;" Style="{StaticResource HeaderButton}"/>
                </StackPanel>
            </Grid>
        </Border>

        <!-- Sidebar with all the actions -->
        <ScrollViewer Grid.Row="1" Grid.Column="0" VerticalScrollBarVisibility="Auto" Margin="0,0,14,0">
            <StackPanel>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="UPDATES" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnCheck" Content="Check for Updates" Tag="&#xE72C;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show packages with an update available"/>
                        <Button x:Name="BtnUpgradeSelected" Content="Upgrade Selected" Tag="&#xE74A;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Upgrade the selected package(s). Ctrl+click or Shift+click to select several."/>
                        <Button x:Name="BtnUpgradeAll" Content="Upgrade All" Tag="&#xE895;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Upgrade everything with an update available (excluded apps are skipped)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="FIND NEW APPS" Style="{StaticResource CardTitle}"/>
                        <Grid Margin="0,0,0,7">
                            <Grid.ColumnDefinitions>
                                <ColumnDefinition Width="*"/>
                                <ColumnDefinition Width="Auto"/>
                            </Grid.ColumnDefinitions>
                            <TextBox x:Name="TxtSearchQuery" Style="{StaticResource PillBox}"
                                     ToolTip="Type a name (e.g. 'notepad++') then press Enter or click Search"/>
                            <Button x:Name="BtnClearSearch" Grid.Column="1" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                                    Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear search (Esc)"/>
                        </Grid>
                        <Button x:Name="BtnSearch" Content="Search" Tag="&#xE721;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"/>
                        <Button x:Name="BtnInstallSelected" Content="Install Selected" Tag="&#xE896;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Install the selected search result(s). Ctrl+click or Shift+click to select several."/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="INSTALLED APPS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnInstalled" Content="Installed Apps" Tag="&#xE71D;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show everything installed on this PC"/>
                        <Button x:Name="BtnUninstallSelected" Content="Uninstall Selected" Tag="&#xE74D;" Style="{StaticResource BlushButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Uninstall the selected app(s)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="PORTABLE APPS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnPortable" Content="Check Portable Apps" Tag="&#xE8B7;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Look through your folder of portable apps (ones that run from a folder, not installed) for newer versions in winget"/>
                        <Button x:Name="BtnPortableMatch" Content="Match Selected..." Tag="&#xE71B;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Pick which winget package the selected app is, or mark it as not in winget"/>
                        <Button x:Name="BtnPortableUpdate" Content="Update Selected" Tag="&#xE896;" Style="{StaticResource MintButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Download the new version of the selected app(s) into their folders. Replaced files are kept in _Old versions."/>
                        <Button x:Name="BtnPortableFolder" Content="Choose Folder..." Tag="&#xE8DA;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Pick the folder your portable apps live in (one folder per app)"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,10">
                    <StackPanel>
                        <TextBlock Text="LEAVE ALONE" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnExcluded" Content="Excluded Apps" Tag="&#xE8FD;" Style="{StaticResource SkyButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Show apps excluded from Upgrade All (winget pins)"/>
                        <Button x:Name="BtnExcludeSelected" Content="Exclude Selected" Tag="&#xE72E;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Stop Upgrade All (and -UpgradeAll mode) from upgrading the selected app(s)"/>
                        <Button x:Name="BtnRemoveExclusion" Content="Remove Exclusion" Tag="&#xE785;" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Let Upgrade All upgrade the selected app(s) again"/>
                    </StackPanel>
                </Border>
                <Border Style="{StaticResource CardBox}" Padding="12,10,12,4" Margin="0,0,0,0">
                    <StackPanel>
                        <TextBlock Text="TOOLS" Style="{StaticResource CardTitle}"/>
                        <Button x:Name="BtnExport" Content="Export List..." Tag="&#xE74E;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Save a list of installed apps to a file (winget export)"/>
                        <Button x:Name="BtnImport" Content="Import List..." Tag="&#xE8E5;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Install every app in a list saved with Export List (winget import)"/>
                        <Button x:Name="BtnResetSources" Content="Reset Sources" Tag="&#xE777;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Reset winget's sources when searches keep failing"/>
                        <Button x:Name="BtnDiagnose" Content="Diagnose Network" Tag="&#xE9D9;" Style="{StaticResource LilacButton}" HorizontalContentAlignment="Left" Margin="0,0,0,7"
                                ToolTip="Check whether winget can reach its servers"/>
                    </StackPanel>
                </Border>
            </StackPanel>
        </ScrollViewer>

        <!-- Main area -->
        <Grid Grid.Row="1" Grid.Column="1">
            <Grid.RowDefinitions>
                <RowDefinition Height="Auto"/>
                <RowDefinition Height="*" MinHeight="160"/>
                <RowDefinition Height="8"/>
                <RowDefinition x:Name="LogRow" Height="380" MinHeight="120"/>
                <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>

            <!-- Current view, options, filter -->
            <Grid Grid.Row="0" Margin="0,0,0,10">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Border Grid.Column="0" CornerRadius="14" Background="#2B2341" Padding="14,6" Margin="0,0,16,0" VerticalAlignment="Center">
                    <TextBlock x:Name="TxtView" FontWeight="Bold" FontSize="14" Foreground="#FEFEFE" Text="Updates available"/>
                </Border>
                <WrapPanel Grid.Column="1" VerticalAlignment="Center">
                    <CheckBox x:Name="ChkIncludeUnknown" Content="Include unknown versions" Margin="0,3,16,3" IsChecked="True"/>
                    <CheckBox x:Name="ChkSkipStore" Content="Skip Microsoft Store source" Margin="0,3,16,3" IsChecked="True"
                              ToolTip="Only use the winget source, skipping the Microsoft Store (msstore) source"/>
                    <CheckBox x:Name="ChkRemoveDesktopIcons" Content="Tidy up new desktop icons" Margin="0,3,16,3" IsChecked="True"
                              ToolTip="Remove desktop icons that installs and upgrades create"/>
                </WrapPanel>
                <StackPanel Grid.Column="2" Orientation="Horizontal" VerticalAlignment="Center">
                    <TextBlock Text="&#xE71C;" FontFamily="Segoe MDL2 Assets" FontSize="14" VerticalAlignment="Center" Margin="0,0,8,0" Foreground="#5E5672"/>
                    <TextBox x:Name="TxtFilter" Width="200" Style="{StaticResource PillBox}"
                             ToolTip="Show only rows whose name or Id contains this text. Doesn't affect Upgrade All."/>
                    <Button x:Name="BtnClearFilter" Content="&#xE711;" FontFamily="Segoe MDL2 Assets" FontWeight="Normal"
                            Width="34" MinWidth="34" Padding="0" Margin="6,0,0,0" ToolTip="Clear filter"/>
                </StackPanel>
            </Grid>

            <!-- Package list + details pane -->
            <Grid Grid.Row="1">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="*" MinWidth="300"/>
                    <ColumnDefinition Width="10"/>
                    <ColumnDefinition Width="320" MinWidth="200"/>
                </Grid.ColumnDefinitions>

                <Border Grid.Column="0" Style="{StaticResource CardBox}" Padding="6">
                    <Grid>
                        <DataGrid x:Name="Grid1" AutoGenerateColumns="False" IsReadOnly="True"
                                  SelectionMode="Extended" SelectionUnit="FullRow"
                                  Background="#FFFFFF" RowBackground="#FFFFFF" AlternatingRowBackground="#FBF7F0"
                                  BorderThickness="0" RowHeight="32" Foreground="#2B2340"
                                  CanUserAddRows="False" CanUserDeleteRows="False" GridLinesVisibility="None"
                                  HeadersVisibility="Column"
                                  ToolTip="Ctrl+click or Shift+click to select several. Double-click for details.">
                            <DataGrid.Columns>
                                <DataGridTextColumn Header="Name" Binding="{Binding Name}" Width="2*"/>
                                <DataGridTextColumn Header="Id" Binding="{Binding Id}" Width="2*"/>
                                <DataGridTextColumn Header="Version" Binding="{Binding Version}" Width="1*"/>
                                <DataGridTextColumn Header="Available" Binding="{Binding Available}" Width="1*"/>
                                <DataGridTextColumn Header="Source" Binding="{Binding Source}" Width="1*"/>
                            </DataGrid.Columns>
                        </DataGrid>
                        <StackPanel x:Name="PnlEmpty" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"
                                    IsHitTestVisible="False">
                            <Image x:Name="ImgEmpty" Width="84" Height="84" RenderOptions.BitmapScalingMode="HighQuality"/>
                            <TextBlock x:Name="TxtEmpty" FontSize="15" FontWeight="SemiBold" Foreground="#5E5672"
                                       HorizontalAlignment="Center" TextAlignment="Center" Margin="0,8,0,0"/>
                        </StackPanel>
                    </Grid>
                </Border>

                <GridSplitter Grid.Column="1" Width="10" HorizontalAlignment="Stretch" Background="Transparent"/>

                <Border Grid.Column="2" Style="{StaticResource CardBox}" Padding="14,12,6,4">
                    <DockPanel>
                        <TextBlock DockPanel.Dock="Top" Text="DETAILS" Style="{StaticResource CardTitle}"/>
                        <WrapPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
                            <Button x:Name="BtnHomepage" Content="Homepage" Tag="&#xE8A7;" IsEnabled="False"/>
                            <Button x:Name="BtnReleaseNotes" Content="Release Notes" Tag="&#xE8A7;" IsEnabled="False"/>
                        </WrapPanel>
                        <ScrollViewer x:Name="ScrDetails" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled" Margin="0,0,0,0">
                            <StackPanel x:Name="PnlDetails" Margin="0,0,10,0">
                                <TextBlock x:Name="TxtDetails" TextWrapping="Wrap" Foreground="#5E5672" LineHeight="20"
                                           Text="Pick an app in the list to see who makes it, what it does and where to find out more."/>
                            </StackPanel>
                        </ScrollViewer>
                    </DockPanel>
                </Border>

                <!-- Progress card, shown over the list while winget is working -->
                <Border x:Name="PnlBusy" Grid.ColumnSpan="3" Background="#D9FFF7EA" CornerRadius="16" Visibility="Collapsed">
                    <Border Style="{StaticResource CardBox}" Padding="22,18,22,14" BorderBrush="#2B2340"
                            HorizontalAlignment="Center" VerticalAlignment="Center" Width="460">
                        <StackPanel>
                            <StackPanel Orientation="Horizontal">
                                <!-- A Canvas never clips, and the mascot starts 8 px down so its 6 px hop stays inside the card. -->
                                <Canvas Width="52" Height="60" Margin="0,0,14,0" VerticalAlignment="Center" ClipToBounds="False">
                                    <Image x:Name="ImgBusy" Width="52" Height="52" Canvas.Top="8" RenderOptions.BitmapScalingMode="HighQuality">
                                        <Image.RenderTransform>
                                            <TranslateTransform/>
                                        </Image.RenderTransform>
                                        <Image.Triggers>
                                            <EventTrigger RoutedEvent="FrameworkElement.Loaded">
                                                <BeginStoryboard>
                                                    <Storyboard RepeatBehavior="Forever" AutoReverse="True">
                                                        <DoubleAnimation Storyboard.TargetProperty="(UIElement.RenderTransform).(TranslateTransform.Y)"
                                                                         From="0" To="-6" Duration="0:0:0.6">
                                                            <DoubleAnimation.EasingFunction>
                                                                <SineEase EasingMode="EaseInOut"/>
                                                            </DoubleAnimation.EasingFunction>
                                                        </DoubleAnimation>
                                                    </Storyboard>
                                                </BeginStoryboard>
                                            </EventTrigger>
                                        </Image.Triggers>
                                    </Image>
                                </Canvas>
                                <StackPanel VerticalAlignment="Center" Width="350">
                                    <TextBlock x:Name="TxtBusyTitle" FontSize="16" FontWeight="Bold" TextWrapping="Wrap" Text="Working..."/>
                                    <TextBlock x:Name="TxtBusyDetail" Foreground="#5E5672" Margin="0,3,0,0" TextTrimming="CharacterEllipsis"/>
                                </StackPanel>
                            </StackPanel>
                            <ProgressBar x:Name="BusyBar" Height="14" Margin="0,16,0,10" IsIndeterminate="True"
                                         Foreground="#7BE0A0" Background="#F3ECDD" BorderBrush="#2B2340" BorderThickness="1"/>
                            <Grid>
                                <TextBlock x:Name="TxtBusyTime" Foreground="#8A80A0" VerticalAlignment="Center"/>
                                <Button x:Name="BtnBusyCancel" Content="Cancel" Tag="&#xE711;" Style="{StaticResource SunButton}"
                                        HorizontalAlignment="Right" Margin="0,0,0,4"/>
                            </Grid>
                        </StackPanel>
                    </Border>
                </Border>
            </Grid>

            <GridSplitter Grid.Row="2" Height="8" HorizontalAlignment="Stretch" VerticalAlignment="Center"
                          ResizeDirection="Rows" ResizeBehavior="PreviousAndNext" Background="Transparent"/>

            <!-- Log -->
            <Border Grid.Row="3" CornerRadius="16" Background="#2B2341" Padding="12,8,4,4" BorderBrush="#2B2340" BorderThickness="1.5">
                <DockPanel>
                    <Grid DockPanel.Dock="Top" Margin="2,0,8,6">
                        <TextBlock Text="WHAT'S HAPPENING" FontSize="11" FontWeight="Bold" Foreground="#9D93C0" VerticalAlignment="Center"/>
                        <Button x:Name="BtnSaveLog" Content="Save Log..." Tag="&#xE74E;" Style="{StaticResource LilacButton}"
                                HorizontalAlignment="Right" Height="28" Margin="0" BorderBrush="#EEE8FF"
                                ToolTip="Save this log to a text file"/>
                    </Grid>
                    <TextBox x:Name="TxtLog" FontFamily="Consolas" FontSize="12"
                             VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled"
                             IsReadOnly="True" TextWrapping="Wrap" Background="#2B2341" Foreground="#EDE8FE" BorderThickness="0"/>
                </DockPanel>
            </Border>

            <!-- Status, progress and Cancel -->
            <Grid Grid.Row="4" Margin="2,12,0,0">
                <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="Auto"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBlock x:Name="TxtStatus" Grid.Column="0" Text="Hi! Getting ready..." FontWeight="SemiBold" Foreground="#5E5672"
                           VerticalAlignment="Center" Margin="0,0,16,0"/>
                <ProgressBar x:Name="Progress" Grid.Column="1" Height="8" IsIndeterminate="False" Visibility="Collapsed"
                             Foreground="#7BE0A0" Background="#EADFCB" BorderThickness="0" VerticalAlignment="Center" Margin="0,0,12,0"/>
                <Button x:Name="BtnCancel" Grid.Column="2" Content="Cancel" Tag="&#xE711;" Style="{StaticResource SunButton}" IsEnabled="False"
                        Margin="0" ToolTip="Stop the current operation and skip anything still queued"/>
            </Grid>
        </Grid>
    </Grid>
</Window>
'@

$xaml = ConvertTo-ThemedXml $xaml
$reader = New-Object System.Xml.XmlNodeReader $xaml
$window = [Windows.Markup.XamlReader]::Load($reader)
$window.Add_SourceInitialized({ Set-DarkTitleBar $this })
$window.Title = "$($script:AppName) v$($script:AppVersion)"
$window.FindName('TxtAppName').Text = $script:AppName

