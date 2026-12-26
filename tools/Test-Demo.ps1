<#
.SYNOPSIS
    Tests Winget Update Manager's demo mode: no admin relaunch, made-up updates, and winget
    (or any other program) is never run, so nothing is installed or upgraded.

.DESCRIPTION
    Starts the app (a release folder, or Source\src by default) with WUM_DEMO=1, without
    admin rights, APPDATA/LOCALAPPDATA/TEMP pointed at a throwaway folder, and a test hook
    that, once the made-up updates are listed, opens one package's details, runs
    "Upgrade" on two packages through the normal queue, lists the made-up portable apps and
    opens one's details, then reads what the window shows and closes it. Meanwhile this script watches every process the app starts: in demo
    mode the only ones allowed are the cmd.exe "/d /c exit 0" stand-ins (and conhost).

.EXAMPLE
    powershell -NoProfile -File tools\Test-Demo.ps1 -Script "..\Builds\Winget Update Manager v1.13\Winget-Update-Manager.ps1"
#>
param(
    [string]$Script = (Join-Path (Split-Path -Parent $PSScriptRoot) 'src\Winget-Update-Manager.ps1'),
    [string]$WorkDir = (Join-Path ([IO.Path]::GetTempPath()) "wum-demo-test-$PID")
)
$ErrorActionPreference = 'Stop'

$null = New-Item -ItemType Directory -Force -Path $WorkDir, "$WorkDir\AppData", "$WorkDir\LocalAppData", "$WorkDir\Temp"
$result = Join-Path $WorkDir 'result.json'
$hook = Join-Path $WorkDir 'hook.ps1'
Set-Content -LiteralPath $hook -Encoding UTF8 -Value @"
`$script:TestStep = 0
`$script:TestTimer = New-Object Windows.Threading.DispatcherTimer
`$script:TestTimer.Interval = [TimeSpan]::FromSeconds(1)
`$script:TestTimer.Add_Tick({
    `$script:TestStep++
    if (`$script:TestStep -eq 5) { `$dataGrid.SelectedIndex = 3 }
    if (`$script:TestStep -eq 8) { `$script:TestDetails = (`$pnlDetails.Children | ForEach-Object { if (`$_.Text) { `$_.Text } }) -join ' | ' }
    if (`$script:TestStep -eq 9) { `$script:TestRows = @(`$dataGrid.Items | ForEach-Object { '{0}|{1}|{2}|{3}' -f `$_.Name, `$_.Id, `$_.Version, `$_.Available }); Start-PackageQueue -Items @(`$dataGrid.Items | Select-Object -First 2) -Action 'upgrade' }
    if (`$script:TestStep -eq 19) { `$script:TestLog = `$txtLog.Text }
    if (`$script:TestStep -eq 20) { Start-PortableCheck }
    if (`$script:TestStep -eq 22) { `$script:TestPortable = @(`$dataGrid.Items | ForEach-Object { '{0}|{1}|{2}|{3}|{4}' -f `$_.Name, `$_.Id, `$_.Version, `$_.Available, `$_.Status }); `$dataGrid.SelectedIndex = 4 }
    if (`$script:TestStep -eq 25) { `$script:TestPortableDetails = (`$pnlDetails.Children | ForEach-Object { if (`$_.Text) { `$_.Text } }) -join ' | ' }
    if (`$script:TestStep -lt 26) { return }
    `$script:TestTimer.Stop()
    [ordered]@{
        Demo    = `$script:Demo
        Title   = `$window.Title
        Rows    = @(`$script:TestRows)
        Portable = @(`$script:TestPortable)
        PortableDetails = [string]`$script:TestPortableDetails
        Details = [string]`$script:TestDetails
        Runs    = @(`$script:DemoRuns)
        StandIns = @(`$script:DemoStandIns)
        Status  = `$txtStatus.Text
        Log     = [string]`$script:TestLog
        PortableLog = `$txtLog.Text
    } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath '$result' -Encoding UTF8
    `$window.Close()
})
`$script:TestTimer.Start()
"@

$psi = New-Object Diagnostics.ProcessStartInfo (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
$psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA -File `"$Script`""
$psi.UseShellExecute = $false
foreach ($kv in @{ APPDATA = "$WorkDir\AppData"; LOCALAPPDATA = "$WorkDir\LocalAppData"; TEMP = "$WorkDir\Temp"; TMP = "$WorkDir\Temp"; WUM_DEMO = '1'; WUM_TEST_HOOK = $hook }.GetEnumerator()) {
    $psi.EnvironmentVariables[$kv.Key] = $kv.Value
}
$p = [Diagnostics.Process]::Start($psi)
$children = @{}
$wingets = @{}   # any winget.exe on the PC while the test runs
$until = (Get-Date).AddSeconds(90)
while (-not $p.HasExited -and (Get-Date) -lt $until) {
    foreach ($c in @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($p.Id)" -ErrorAction SilentlyContinue)) {
        $children[[int]$c.ProcessId] = "$($c.Name) :: $($c.CommandLine)"
    }
    foreach ($w in @(Get-Process -Name winget -ErrorAction SilentlyContinue)) { $wingets[$w.Id] = $true }
    Start-Sleep -Milliseconds 100
}
if (-not $p.HasExited) { $p.Kill(); throw 'The app did not close within 90 s.' }

$fails = New-Object System.Collections.ArrayList
if (-not (Test-Path -LiteralPath $result)) { throw "No result: the hook didn't run (the app may have relaunched as admin or failed to start)." }
$r = Get-Content -LiteralPath $result -Raw -Encoding UTF8 | ConvertFrom-Json
if (-not $r.Demo) { [void]$fails.Add('demo mode was not on') }
if (@($r.Rows).Count -ne 6) { [void]$fails.Add("expected 6 made-up updates, got $(@($r.Rows).Count)") }
if (-not (@($r.Runs) -match '^winget\.exe upgrade --id')) { [void]$fails.Add('the Upgrade queue did not reach the stand-in') }
if (-not (@($r.Runs) -match '^winget\.exe show --id')) { [void]$fails.Add('the details lookup did not reach the stand-in') }
if ($r.Details -notmatch 'Fabrikam Notes') { [void]$fails.Add("details pane: $($r.Details)") }
if ($r.Log -notmatch 'winget was not run') { [void]$fails.Add('the log pane has no demo note') }
$wantPortable = @('Contoso Disk Viewer|Update available (installer only)', 'Fabrikam Clipboard|Up to date', 'Northwind Timer|No match - use Match Selected',
    'Old Example Tool|Not in winget', 'Pixel Painter|Update available', 'Sample Screen Ruler|Up to date - check the match', 'Spare Folder|No program found')
$gotPortable = @($r.Portable | ForEach-Object { $f = $_ -split '\|'; "$($f[0])|$($f[4])" })
if (($gotPortable -join ';') -ne ($wantPortable -join ';')) { [void]$fails.Add("portable apps: $($gotPortable -join '; ')") }
if ($r.PortableDetails -notmatch 'Pixel Painter' -or $r.PortableDetails -notmatch 'made-up paint program') { [void]$fails.Add("portable details pane: $($r.PortableDetails)") }
# Allowed: the cmd.exe stand-ins the app itself recorded, conhost, and csc.exe (Add-Type compiling the app's own C#; one that ends before its command line can be read shows an empty one).
$bad = @($children.Keys | Where-Object {
    $v = $children[$_]
    -not (($v -like 'cmd.exe ::*' -and @($r.StandIns) -contains $_) -or $v -like 'conhost.exe ::*' -or $v -match '^csc\.exe :: (.*\\csc\.exe" /noconfig|\s*$)') } | ForEach-Object { $children[$_] })
if ($bad.Count) { [void]$fails.Add("programs other than the stand-in were started: $($bad -join '; ')") }
if ($wingets.Count) { [void]$fails.Add("winget.exe ran on this PC during the test ($($wingets.Count) process(es))") }
if (Test-Path -LiteralPath "$WorkDir\AppData\Winget Update Manager\settings.json") { [void]$fails.Add('settings were saved to APPDATA, not the demo folder') }

'Rows shown:'; $r.Rows | ForEach-Object { "  $_" }
'Portable apps shown:'; $r.Portable | ForEach-Object { "  $_" }
"Portable details: $($r.PortableDetails)"
"Title: $($r.Title)"
"Details: $($r.Details)"
'Stand-in runs (winget never started):'; $r.Runs | ForEach-Object { "  $_" }
"Child processes seen: $($children.Count) ($(@($children.Values | ForEach-Object { ($_ -split ' :: ')[0] } | Group-Object | ForEach-Object { "$($_.Count) x $($_.Name)" }) -join ', '))"
if ($fails.Count) { 'FAIL:'; $fails | ForEach-Object { "  $_" }; exit 1 }
'PASS: demo mode ran without admin, showed 6 made-up updates and 7 made-up portable apps, and started no program but the cmd.exe stand-ins.'
Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
