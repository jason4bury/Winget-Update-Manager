# Winget Update Manager, part 5 of 16: the window icon and the box mascot picture.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# Window / taskbar icon: assets\Winget-Update-Manager.ico (beside the script in
# a release, one folder up from src\ in the repo). If it can't be loaded the
# window just keeps the default icon - purely cosmetic, so never fatal.
# ---------------------------------------------------------------------------
try {
    if ($script:AssetsDir) {
        $icoPath = Join-Path $script:AssetsDir 'Winget-Update-Manager.ico'
        if (Test-Path -LiteralPath $icoPath) {
            $window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create([Uri]$icoPath)
        }
    }
} catch {
    # Cosmetic only - keep the default icon.
}

$btnCheck             = $window.FindName('BtnCheck')
$btnUpgradeSelected   = $window.FindName('BtnUpgradeSelected')
$btnUpgradeAll        = $window.FindName('BtnUpgradeAll')
$btnInstalled         = $window.FindName('BtnInstalled')
$btnUninstallSelected = $window.FindName('BtnUninstallSelected')
$btnExcluded          = $window.FindName('BtnExcluded')
$btnExcludeSelected   = $window.FindName('BtnExcludeSelected')
$btnRemoveExclusion   = $window.FindName('BtnRemoveExclusion')
$btnCancel            = $window.FindName('BtnCancel')
$btnAbout             = $window.FindName('BtnAbout')
$btnLook              = $window.FindName('BtnLook')
$btnHelp              = $window.FindName('BtnHelp')
$btnExit              = $window.FindName('BtnExit')
$txtSearchQuery       = $window.FindName('TxtSearchQuery')
$btnClearSearch       = $window.FindName('BtnClearSearch')
$btnSearch            = $window.FindName('BtnSearch')
$btnInstallSelected   = $window.FindName('BtnInstallSelected')
$btnExport            = $window.FindName('BtnExport')
$btnImport            = $window.FindName('BtnImport')
$btnSaveLog           = $window.FindName('BtnSaveLog')
$btnResetSources      = $window.FindName('BtnResetSources')
$btnDiagnose          = $window.FindName('BtnDiagnose')
$btnPortable          = $window.FindName('BtnPortable')
$btnPortableMatch     = $window.FindName('BtnPortableMatch')
$btnPortableUpdate    = $window.FindName('BtnPortableUpdate')
$btnPortableFolder    = $window.FindName('BtnPortableFolder')
$txtView              = $window.FindName('TxtView')
$chkIncludeUnknown    = $window.FindName('ChkIncludeUnknown')
$chkSkipStore         = $window.FindName('ChkSkipStore')
$chkRemoveDesktopIcons = $window.FindName('ChkRemoveDesktopIcons')
$txtFilter            = $window.FindName('TxtFilter')
$btnClearFilter       = $window.FindName('BtnClearFilter')
$dataGrid             = $window.FindName('Grid1')
$btnHomepage          = $window.FindName('BtnHomepage')
$btnReleaseNotes      = $window.FindName('BtnReleaseNotes')
$pnlDetails           = $window.FindName('PnlDetails')
$scrDetails           = $window.FindName('ScrDetails')
$txtLog               = $window.FindName('TxtLog')
$txtStatus            = $window.FindName('TxtStatus')
$progress             = $window.FindName('Progress')
$logRow               = $window.FindName('LogRow')
$imgLogo              = $window.FindName('ImgLogo')
$txtGreeting          = $window.FindName('TxtGreeting')
$pnlEmpty             = $window.FindName('PnlEmpty')
$imgEmpty             = $window.FindName('ImgEmpty')
$txtEmpty             = $window.FindName('TxtEmpty')
$pnlBusy              = $window.FindName('PnlBusy')
$imgBusy              = $window.FindName('ImgBusy')
$txtBusyTitle         = $window.FindName('TxtBusyTitle')
$txtBusyDetail        = $window.FindName('TxtBusyDetail')
$busyBar              = $window.FindName('BusyBar')
$txtBusyTime          = $window.FindName('TxtBusyTime')
$btnBusyCancel        = $window.FindName('BtnBusyCancel')
$script:busyStart     = $null
$script:listSource    = ''
$script:HomepageUrl   = $null
$script:ReleaseNotesUrl = $null
$script:JustUpgraded  = @()
$script:diagTemp      = $null

# ---------------------------------------------------------------------------
# The box mascot, embedded so the header and empty-list picture work even
# without any image files next to the script.
# ---------------------------------------------------------------------------
$script:MascotPng = @'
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
'@

try {
    $bytes  = [Convert]::FromBase64String(($script:MascotPng -replace '\s', ''))
    $stream = New-Object System.IO.MemoryStream(,$bytes)
    $mascot = New-Object System.Windows.Media.Imaging.BitmapImage
    $mascot.BeginInit()
    $mascot.CacheOption  = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
    $mascot.StreamSource = $stream
    $mascot.EndInit()
    $mascot.Freeze()
    $imgLogo.Source  = $mascot
    $imgEmpty.Source = $mascot
    $imgBusy.Source  = $mascot
} catch {
    # Cosmetic only.
    $imgLogo.Visibility = 'Collapsed'
}

# A little hello that depends on the time of day.
$hour = (Get-Date).Hour
$txtGreeting.Text = if ($hour -lt 12) { 'Good morning! Let''s keep your apps fresh - no terminal needed.' }
                    elseif ($hour -lt 18) { 'Good afternoon! Let''s keep your apps fresh - no terminal needed.' }
                    else { 'Good evening! Let''s keep your apps fresh - no terminal needed.' }

