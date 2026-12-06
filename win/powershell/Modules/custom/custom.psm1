
function Test-Port {
    param(
        [Parameter(Mandatory)]
        [int]$Port
    )

    @(Get-NetTCPConnection -LocalPort $Port -ErrorAction Ignore) +
    @(Get-NetUDPEndpoint -LocalPort $Port -ErrorAction Ignore) |
        Select-Object LocalAddress, LocalPort, State, OwningProcess,
            @{ n = 'Process'; e = { (Get-Process -Id $_.OwningProcess -ErrorAction Ignore).Name } }
}

function Invoke-RemoteScript {
    param(
        [Parameter(Mandatory)]
        [String]$Url,

        [Parameter(ValueFromRemainingArguments)]
        [object[]]$ScriptArgs
    )

    $content = (Invoke-WebRequest $Url.Trim()).Content

    # some scripts might have UTF-8 BOM at the start
    $content = $content.TrimStart([char]0xFEFF)
    
    # child scope instead of iex: no leaking into caller, and accepts arguments
    & ([scriptblock]::Create($content)) @ScriptArgs
}

function Optimize-Path {
    # Machine first: it precedes User in lookup order, so user entries already in Machine are dead weight
    $keys = [ordered]@{
        Machine = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
        User    = 'HKCU:\Environment'
    }
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $changes = [ordered]@{}

    foreach ($scope in $keys.Keys) {
        # raw value keeps %VAR% entries unexpanded
        $raw = (Get-Item $keys[$scope]).GetValue('Path', '', 'DoNotExpandEnvironmentNames')
        Write-Host "$scope PATH:" -ForegroundColor Cyan

        $kept = foreach ($entry in $raw -split ';') {
            $entry = $entry.Trim()
            if (!$entry) { continue }

            $full = [Environment]::ExpandEnvironmentVariables($entry)
            $reason = if (!(Test-Path -LiteralPath $full -PathType Container)) { 'missing' }
                      elseif (!$seen.Add($full.TrimEnd('\'))) { 'duplicate' }

            if ($reason) { Write-Host "  - $entry ($reason)" -ForegroundColor Red }
            else { $entry }
        }

        $new = $kept -join ';'
        if ($new -ne $raw) { $changes[$scope] = $new }
        else { Write-Host '  nothing to change' -ForegroundColor Green }
    }

    if (!$changes.Count) { return }
    if ((Read-Host 'Apply these changes? [y/N]') -ne 'y') { return }

    $backupDir = Join-Path $env:LOCALAPPDATA 'PathBackups'
    New-Item -ItemType Directory -Force $backupDir | Out-Null
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

    foreach ($scope in $changes.Keys) {
        $file = Join-Path $backupDir "$stamp-$scope.reg"
        reg export ($keys[$scope] -replace ':') $file /y | Out-Null
        if ($LASTEXITCODE) { throw "Backup of $scope PATH failed; nothing was changed for $scope." }
        Write-Host "Backup: $file (restore with: reg import `"$file`")" -ForegroundColor Yellow

        try {
            Set-ItemProperty $keys[$scope] -Name Path -Value $changes[$scope] -Type ExpandString -ErrorAction Stop
            Write-Host "$scope PATH updated." -ForegroundColor Green
        }
        catch {
            Write-Warning "$scope PATH not updated (Machine needs an elevated shell): $_"
        }
    }

    # SetEnvironmentVariable broadcasts WM_SETTINGCHANGE, so new processes pick up the change without logoff
    [Environment]::SetEnvironmentVariable('OptimizePathRefresh', $null, 'User')
}

function Set-EnvVar {
    param(
        [Parameter(Mandatory)]
        [string]$Name,

        [string]$Value,

        [ValidateSet("User", "Machine")]
        [string]$Scope = "User"
    )
    
    $currentValue = [System.Environment]::GetEnvironmentVariable($Name, $Scope)
    Write-Host "Current value of environment variable '$Name' for $Scope scope: '$currentValue'" -ForegroundColor Yellow

    if ([string]::IsNullOrEmpty($Value)) {
        if ([string]::IsNullOrEmpty($currentValue)) {
            Write-Host "Environment variable '$Name' does not exist for $Scope scope. Nothing to delete." -ForegroundColor Yellow
            return
        }

        [System.Environment]::SetEnvironmentVariable($Name, $null, $Scope)
        [System.Environment]::SetEnvironmentVariable($Name, $null, "Process")

        Write-Host "Environment variable '$Name' deleted for $Scope scope." -ForegroundColor Green
        return
    }

    [System.Environment]::SetEnvironmentVariable($Name, $Value, $Scope)
    [System.Environment]::SetEnvironmentVariable($Name, $Value, "Process")

    Write-Host "Environment variable '$Name' set for $Scope scope." -ForegroundColor Green
}

function Invoke-PnpmUpdate {
    corepack prepare pnpm@latest --activate
    pnpm setup
}
