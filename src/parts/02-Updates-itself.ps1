# Winget Update Manager, part 2 of 16: "Updates itself": apps winget lists but can't update.
# Loaded in order by ..\Winget-Update-Manager.ps1 into its own scope; it does not run on its own.
# ---------------------------------------------------------------------------
# "Updates itself": apps winget lists an update for but can't install it. The usual
# reason is how the app was installed - e.g. Docker Desktop put in just for you (in your
# own user folder) while winget's package only has an installer for everyone. winget then
# says "no applicable upgrade" and Upgrade All skips it without a word, so the app keeps
# appearing in the list. Each update is checked once and the answer kept here.
# ---------------------------------------------------------------------------
$script:selfUpdateCachePath = Join-Path $env:APPDATA "$($script:AppName)\updates-itself.json"
$script:selfUpdateCache = @{}
# Answers kept before v1.09 only looked at how the app was installed (for you or for
# everyone), not the kind of installer, so they're checked again once.
$script:selfUpdateCheckVersion = 2

function New-SelfUpdateEntry {
    # Reason: 'scope' (installed for you / for everyone) or 'technology' (a different
    # kind of installer, like Microsoft Edge). Check: which version of the check gave it.
    param([string]$Available, [string]$Scope, [bool]$UpdatesItself, [string]$Reason = '',
          [string]$InstalledKind = '', [string]$OfferedKind = '', [int]$Check = $script:selfUpdateCheckVersion)
    if ($UpdatesItself -and -not $Reason) { $Reason = 'scope' }
    return [PSCustomObject]@{
        Available = $Available; Scope = $Scope; UpdatesItself = $UpdatesItself; Reason = $Reason
        InstalledKind = $InstalledKind; OfferedKind = $OfferedKind; Check = $Check
    }
}

function Import-SelfUpdateCache {
    $script:selfUpdateCache = @{}
    try {
        if (-not (Test-Path -LiteralPath $script:selfUpdateCachePath)) { return }
        $data = Get-Content -LiteralPath $script:selfUpdateCachePath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $data.PSObject.Properties) {
            $v = $p.Value
            $script:selfUpdateCache[$p.Name] = New-SelfUpdateEntry -Available ([string]$v.Available) -Scope ([string]$v.Scope) `
                -UpdatesItself ([bool]$v.UpdatesItself) -Reason ([string]$v.Reason) -InstalledKind ([string]$v.InstalledKind) `
                -OfferedKind ([string]$v.OfferedKind) -Check $(if ($v.Check) { [int]$v.Check } else { 1 })
        }
    } catch {
        Write-AppLog "Couldn't read the 'Updates itself' list: $($_.Exception.Message)`r`n"
        $script:selfUpdateCache = @{}
    }
}

function Export-SelfUpdateCache {
    try {
        $folder = Split-Path -Parent $script:selfUpdateCachePath
        if (-not (Test-Path -LiteralPath $folder)) { New-Item -ItemType Directory -Path $folder -Force | Out-Null }
        $out = [ordered]@{}
        foreach ($k in ($script:selfUpdateCache.Keys | Sort-Object)) { $out[$k] = $script:selfUpdateCache[$k] }
        ([PSCustomObject]$out | ConvertTo-Json -Depth 3) | Set-Content -LiteralPath $script:selfUpdateCachePath -Encoding UTF8
    } catch { Write-AppLog "Couldn't save the 'Updates itself' list: $($_.Exception.Message)`r`n" }
}

function Get-SelfUpdateEntry {
    # The kept answer for this row, if it was checked for the version on offer now.
    param($Row)
    $e = $script:selfUpdateCache[[string]$Row.Id]
    if (-not $e -or $e.Available -ne [string]$Row.Available) { return $null }
    # An old "winget can update it" answer is checked again with the newer check; an
    # "updates itself" answer stays true whichever check gave it.
    if (-not $e.UpdatesItself -and $e.Check -lt $script:selfUpdateCheckVersion) { return $null }
    return $e
}

function Get-SelfUpdateNote {
    param($Row, [string]$Scope, $Entry = $null)
    if ($Entry -and $Entry.Reason -eq 'technology') {
        $kinds = if ($Entry.InstalledKind -and $Entry.OfferedKind) { " (an $($Entry.InstalledKind) install, and winget only has an $($Entry.OfferedKind))" } else { '' }
        return ("Note: {0} was put on this PC with a different kind of installer from the one winget has for it{1}, so winget can't install this update ({2} offered). " +
            "Upgrade All skips it and Upgrade Selected leaves it alone. Apps like this keep themselves up to date - Microsoft Edge, which comes with Windows, is the usual one. " +
            "Close it and open it again, or use its own About or ""check for updates"" page. It's marked ""Updates itself"" in the list.") -f $Row.Name, $kinds, $Row.Available
    }
    $how = if ($Scope -eq 'Machine') {
        'is installed for everyone on this PC, but winget only has an installer that puts it in just for you'
    } else {
        'is installed just for you (in your own user folder), but winget only has an installer that puts it in for everyone'
    }
    return ("Note: {0} {1}, so winget can't install this update ({2} offered). Upgrade All skips it and Upgrade Selected leaves it alone. " +
        "Update it from inside the app itself (its own update or ""check for updates"" option). It's marked ""Updates itself"" in the list.") -f $Row.Name, $how, $Row.Available
}

