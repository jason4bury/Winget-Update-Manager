<#
.SYNOPSIS
    Checks a real portable apps folder the way Check Portable Apps does, without the window,
    and can try one update on a COPY of an app. Nothing in the folder itself is changed.

.DESCRIPTION
    Loads the portable apps code from src\parts\12-Portable-apps.ps1 (and the winget table
    readers from part 1), reads the saved matches from %APPDATA%\Winget Update Manager
    (read-only), runs the same background check script against winget, GitHub and
    PortableApps.com, and prints what each app would show in the list.

    -TryUpdate <folder name> copies that app's folder to %TEMP% and runs the update script on
    the copy, so a GitHub or winget download and unpack can be tried for real. A
    PortableApps.com app only has its installer downloaded and checked; it isn't run.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\Test-PortableSources.ps1 -Folder E:\Programs
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\Test-PortableSources.ps1 -Folder E:\Programs -TryUpdate Feishin
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Folder,
    [string[]]$TryUpdate
)
$ErrorActionPreference = 'Stop'
$parts = Join-Path $PSScriptRoot '..\src\parts'

# Every function from the portable apps part and the winget table readers, without running
# their top-level code (which needs the window).
$script:AppName = 'Winget Update Manager'
foreach ($file in @('01-Winget-and-logging.ps1', '12-Portable-apps.ps1')) {
    $ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $parts $file), [ref]$null, [ref]$null)
    foreach ($fn in $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $false)) {
        . ([scriptblock]::Create($fn.Extent.Text))
    }
    if ($file -like '12-*') {
        foreach ($a in $ast.EndBlock.Statements | Where-Object { $_ -is [System.Management.Automation.Language.AssignmentStatementAst] }) {
            . ([scriptblock]::Create($a.Extent.Text))
        }
    }
}
# Stand-ins for the window's pieces.
function Write-AppLog { param([string]$Text) Write-Host -NoNewline $Text -ForegroundColor DarkGray }
function Set-GridItem { }
function Set-UiBusy { }
function Update-ViewLabel { }
function Open-Url { param([string]$Url) Write-Host "  (would open $Url)" -ForegroundColor Yellow }

$winget = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
if (-not $winget) { $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe' }
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'

function Invoke-PortableBody {
    param([string]$Body, [object[]]$Jobs)
    $helpers = (@('Get-WingetTableColumn', 'ConvertFrom-WingetUpgradeTable', 'ConvertTo-MatchKey', 'Select-PortableCandidate',
                  'Get-VersionText', 'ConvertTo-GitHubRepo', 'Select-GitHubAsset') | ForEach-Object {
        "function $_ {`r`n$((Get-Item "function:$_").ScriptBlock)`r`n}`r`n" }) -join ''
    $tmp = Join-Path ([IO.Path]::GetTempPath()) "wum-test-$PID"
    $jobFile = "$tmp.json"; $scriptFile = "$tmp.ps1"
    [IO.File]::WriteAllText($jobFile, (ConvertTo-Json -InputObject @($Jobs) -Depth 4), (New-Object Text.UTF8Encoding($false)))
    [IO.File]::WriteAllText($scriptFile, $Body.Replace('#HELPERS#', $helpers), (New-Object Text.UTF8Encoding($true)))
    try {
        $out = @(& $ps -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $scriptFile -JobFile $jobFile -Winget $winget 2>&1 | ForEach-Object { [string]$_ })
    } finally { Remove-Item -LiteralPath $jobFile, $scriptFile -ErrorAction SilentlyContinue }
    $out | Where-Object { $_ -notlike '@@*' } | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
    return $out
}

Import-PortableMap
$script:PortableFolder = $Folder
$rows = @(Get-PortableApp -Root $Folder)
$script:portableRows = $rows
$jobs = @(Get-PortableCheckJob -Rows $rows)
foreach ($r in $rows) { if ($r.Status -ne 'Checking...') { Update-PortableRowStatus -Row $r } }
Write-Host "Checking $($jobs.Count) of $($rows.Count) apps in $Folder..." -ForegroundColor Cyan
$lines = Invoke-PortableBody -Body $script:PortableCheckScript -Jobs $jobs
Complete-PortableCheck -Lines $lines
Write-Host ''
$rows | Select-Object Name, SourceText, Version, Available, Status, Kind | Format-Table -AutoSize -Wrap | Out-String -Width 220 | Write-Host

foreach ($name in $TryUpdate) {
    $row = $rows | Where-Object { $_.Name -eq $name } | Select-Object -First 1
    if (-not $row) { Write-Host "No app called $name." -ForegroundColor Red; continue }
    Write-Host "Trying the update for $name ($($row.Kind)) on a copy..." -ForegroundColor Cyan
    if ($row.Kind -notin @('winget', 'github', 'portableapps')) { Write-Host "  Nothing to download for it ($($row.Status))."; continue }
    $copyRoot = Join-Path ([IO.Path]::GetTempPath()) "wum-test-copy-$PID"
    $copy = Join-Path $copyRoot $row.Name
    if ($row.Kind -ne 'portableapps') {
        New-Item -ItemType Directory -Path $copyRoot -Force | Out-Null
        Copy-Item -LiteralPath $row.FolderPath -Destination $copyRoot -Recurse -Force
    }
    $job = [PSCustomObject]@{
        Index = $row.Index; Name = $row.Name; Id = $row.Id; Folder = $copy; Exe = $row.ExePath.Replace($row.FolderPath, $copy)
        OldVersion = $row.Version; NewVersion = $row.Available; BackupRoot = (Join-Path $copyRoot '_Old versions')
        Kind = $row.Kind; Repo = $row.Repo; AssetName = $row.GhAsset; AssetUrl = $row.GhUrl
        PaId = $row.PaId; PaFile = $row.PaFile; Page = $row.PaPage
    }
    $body = $script:PortableUpdateScript
    if ($row.Kind -eq 'portableapps') {
        # Download and check the installer only: stop before it would be opened.
        $body = $body.Replace('$proc = if ($argList)', 'Write-Output "  TEST: installer downloaded OK ($((Get-Item -LiteralPath $file).Length) bytes, $argList), not opened."; Write-Output ("@@DONE`t{0}`tok`ttest" -f $j.Index); continue; $proc = if ($argList)')
    }
    $out = Invoke-PortableBody -Body $body -Jobs @($job)
    $out | Where-Object { $_ -like '@@DONE*' } | ForEach-Object { Write-Host "  Result: $_" -ForegroundColor Green }
    if ($row.Kind -ne 'portableapps') {
        $newExe = Get-ChildItem -LiteralPath $copy -Filter (Split-Path -Leaf $row.ExePath) -Recurse -File | Select-Object -First 1
        if ($newExe) { Write-Host "  The copy's program now reads as: $((Get-PortableExeInfo -Exe $newExe -FolderName $row.Key).Version)" -ForegroundColor Green }
        Remove-Item -LiteralPath $copyRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}
