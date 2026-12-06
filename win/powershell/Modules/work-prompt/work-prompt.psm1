#region Native prompt
# Mimics starship's "pure" preset (~/.config/starship.toml) without needing starship.

$script:WorkPromptGitCommand = (Get-Command git -CommandType Application -ErrorAction Ignore | Select-Object -First 1).Source
$script:WorkPromptHomePath = if ($HOME) { [System.IO.Path]::GetFullPath($HOME) }
$script:WorkPromptIsAdmin = $IsWindows -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$script:WorkPromptLastHistoryId = -1
$script:WorkPromptPink = "$([char]27)[38;5;218m"

function Test-WorkPromptIsSameOrChildPath {
    param(
        [string]$Path,
        [string]$BasePath
    )

    if ([string]::IsNullOrEmpty($BasePath)) {
        return $false
    }

    if (-not $Path.StartsWith($BasePath, [System.StringComparison]::OrdinalIgnoreCase)) {
        return $false
    }

    if ($Path.Length -eq $BasePath.Length) {
        return $true
    }

    $nextChar = $Path[$BasePath.Length]
    return $nextChar -eq '\' -or $nextChar -eq '/'
}

# Starship directory defaults: prefix (~, repo name or drive) plus segments, truncated to the last 3, no truncation symbol.
function Format-WorkPromptPath {
    param(
        [string]$Prefix,
        [string]$RelativePath
    )

    $segments = @($Prefix) + @(($RelativePath -split '[\\/]').Where({ $_ }))
    return ($segments | Select-Object -Last 3) -join '/'
}

function Get-WorkPromptPathDisplay {
    param(
        [string]$Path
    )

    $fullPath = [System.IO.Path]::GetFullPath($Path)

    if (Test-WorkPromptIsSameOrChildPath -Path $fullPath -BasePath $script:WorkPromptHomePath) {
        return Format-WorkPromptPath -Prefix '~' -RelativePath $fullPath.Substring($script:WorkPromptHomePath.Length)
    }

    $root = [System.IO.Path]::GetPathRoot($fullPath)
    $relativePath = $fullPath.Substring($root.Length)
    $root = $root.TrimEnd('\', '/')

    if ([string]::IsNullOrEmpty($relativePath)) {
        return "$root/"
    }

    return Format-WorkPromptPath -Prefix $root -RelativePath $relativePath
}

function Get-WorkPromptRepositoryRoot {
    param(
        [string]$Path
    )

    $directory = [System.IO.DirectoryInfo]::new([System.IO.Path]::GetFullPath($Path))

    while ($directory) {
        if (Test-Path -LiteralPath (Join-Path $directory.FullName '.git')) {
            return $directory.FullName
        }

        $directory = $directory.Parent
    }

    return $null
}

function Get-WorkPromptGitDir {
    param(
        [string]$RepositoryRoot
    )

    $dotGit = Join-Path $RepositoryRoot '.git'
    if (Test-Path -LiteralPath $dotGit -PathType Container) {
        return $dotGit
    }

    # Worktrees and submodules use a ".git" file containing "gitdir: <path>".
    $line = Get-Content -LiteralPath $dotGit -TotalCount 1 -ErrorAction Ignore
    if ($line -match '^gitdir:\s*(.+)$') {
        return [System.IO.Path]::GetFullPath($Matches[1], $RepositoryRoot)
    }

    return $null
}

# Starship git_state: "REBASING 1/3", "MERGING", ...
function Get-WorkPromptGitState {
    param(
        [string]$GitDir
    )

    foreach ($rebase in @(@('rebase-merge', 'msgnum', 'end'), @('rebase-apply', 'next', 'last'))) {
        $rebaseDir = Join-Path $GitDir $rebase[0]
        if (Test-Path -LiteralPath $rebaseDir) {
            $current = Get-Content -LiteralPath (Join-Path $rebaseDir $rebase[1]) -TotalCount 1 -ErrorAction Ignore
            $total = Get-Content -LiteralPath (Join-Path $rebaseDir $rebase[2]) -TotalCount 1 -ErrorAction Ignore
            return $(if ($current -and $total) { "REBASING $current/$total" } else { 'REBASING' })
        }
    }

    if (Test-Path -LiteralPath (Join-Path $GitDir 'MERGE_HEAD')) { return 'MERGING' }
    if (Test-Path -LiteralPath (Join-Path $GitDir 'CHERRY_PICK_HEAD')) { return 'CHERRY-PICKING' }
    if (Test-Path -LiteralPath (Join-Path $GitDir 'REVERT_HEAD')) { return 'REVERTING' }
    if (Test-Path -LiteralPath (Join-Path $GitDir 'BISECT_LOG')) { return 'BISECTING' }
    return $null
}

function Get-WorkPromptGitInfo {
    param(
        [string]$Path
    )

    if (-not $script:WorkPromptGitCommand) {
        return $null
    }

    $repositoryRoot = Get-WorkPromptRepositoryRoot -Path $Path
    if (-not $repositoryRoot) {
        return $null
    }

    # --no-optional-locks: don't take index.lock and race with git commands running elsewhere.
    $statusLines = & $script:WorkPromptGitCommand --no-optional-locks -C $repositoryRoot status --porcelain=v2 --branch 2>$null
    if ($LASTEXITCODE -ne 0) {
        return $null
    }

    $info = [pscustomobject]@{
        DisplayPath = Format-WorkPromptPath -Prefix (Split-Path -Leaf $repositoryRoot) -RelativePath ([System.IO.Path]::GetFullPath($Path).Substring($repositoryRoot.Length))
        Branch      = 'HEAD'
        Ahead       = 0
        Behind      = 0
        IsDirty     = $false
        IsStashed   = $false
        State       = $null
    }
    $oid = $null

    foreach ($line in $statusLines) {
        # Headers come first; any entry line (changed, untracked, conflicted) means dirty.
        if (-not $line.StartsWith('#')) {
            $info.IsDirty = $true
            break
        }

        if ($line.StartsWith('# branch.oid ')) { $oid = $line.Substring(13) }
        elseif ($line.StartsWith('# branch.head ')) { $info.Branch = $line.Substring(14) }
        elseif ($line.StartsWith('# branch.ab ')) {
            $ab = $line.Split(' ')
            $info.Ahead = [int]$ab[2].Substring(1)
            $info.Behind = [int]$ab[3].Substring(1)
        }
    }

    if ($info.Branch -eq '(detached)' -and $oid -and $oid -ne '(initial)') {
        $info.Branch = $oid.Substring(0, 7)
    }

    $gitDir = Get-WorkPromptGitDir -RepositoryRoot $repositoryRoot
    if ($gitDir) {
        $info.State = Get-WorkPromptGitState -GitDir $gitDir
        # shortcut: stash lives in the common git dir, so linked worktrees never show ≡; read "commondir" if that matters.
        $info.IsStashed = [System.IO.File]::Exists((Join-Path $gitDir 'logs/refs/stash'))
    }

    return $info
}

function prompt {
    $lastCommandSucceeded = $?
    # git calls below overwrite $LASTEXITCODE; restore it so the user still sees their command's exit code.
    $savedLastExitCode = $global:LASTEXITCODE
    $style = $PSStyle.Foreground
    $reset = $PSStyle.Reset

    # https://learn.microsoft.com/en-us/windows/terminal/tutorials/new-tab-same-directory
    $loc = $executionContext.SessionState.Path.CurrentLocation
    $out = ''
    $parts = [System.Collections.Generic.List[string]]::new()

    # Windows Terminal shell integration: command marks on the scrollbar, Ctrl+Up/Down between prompts.
    # https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration
    $lastHistory = Get-History -Count 1
    $isNewCommand = $lastHistory -and $lastHistory.Id -ne $script:WorkPromptLastHistoryId
    if ($isNewCommand) {
        $exitCode = if ($lastCommandSucceeded) { 0 } elseif ($savedLastExitCode) { $savedLastExitCode } else { 1 }
        $out += "`e]133;D;$exitCode`a"
    }
    elseif ($script:WorkPromptLastHistoryId -ne -1) {
        # Empty Enter or Ctrl+C: close the previous mark without a status.
        $out += "`e]133;D`a"
    }
    $out += "`e]133;A`a"

    # starship username module: only shown when elevated.
    if ($script:WorkPromptIsAdmin) {
        $parts.Add("$($PSStyle.Bold)$($style.Red)$env:USERNAME$reset in")
    }

    if ($loc.Provider.Name -eq 'FileSystem') {
        $out += "$([char]27)]9;9;`"$($loc.ProviderPath)`"$([char]27)\"
        $git = Get-WorkPromptGitInfo -Path $loc.ProviderPath
    }
    else {
        $git = $null
    }

    if ($git) {
        $parts.Add("$($style.Blue)$($git.DisplayPath)$reset")
        $parts.Add("$($style.BrightBlack)$($git.Branch)$reset$(if ($git.IsDirty) { "$script:WorkPromptPink*$reset" })")

        if ($git.State) {
            $parts.Add("($($style.BrightBlack)$($git.State)$reset)")
        }

        $arrows = if ($git.Ahead -and $git.Behind) { '⇕' } elseif ($git.Ahead) { '⇡' } elseif ($git.Behind) { '⇣' }
        if ($git.IsStashed) { $arrows += '≡' }
        if ($arrows) {
            $parts.Add("$($style.Cyan)$arrows$reset")
        }
    }
    elseif ($loc.Provider.Name -eq 'FileSystem') {
        $parts.Add("$($style.Blue)$(Get-WorkPromptPathDisplay -Path $loc.ProviderPath)$reset")
    }
    else {
        $parts.Add("$($style.Blue)$($loc.Path)$reset")
    }

    # starship cmd_duration: once per command (not again on an empty Enter), min 2s, formatted like 1h2m3s.
    if ($isNewCommand) {
        $script:WorkPromptLastHistoryId = $lastHistory.Id
        $duration = $lastHistory.EndExecutionTime - $lastHistory.StartExecutionTime

        if ($duration.TotalSeconds -ge 2) {
            $durationText = "$($duration.Seconds)s"
            if ($duration.TotalMinutes -ge 1) { $durationText = "$($duration.Minutes)m$durationText" }
            if ($duration.TotalHours -ge 1) { $durationText = "$($duration.Hours)h$durationText" }
            if ($duration.TotalDays -ge 1) { $durationText = "$($duration.Days)d$durationText" }
            $parts.Add("$($style.Yellow)$durationText$reset")
        }
    }

    $venv = if ($env:VIRTUAL_ENV) { "$($style.BrightBlack)$(Split-Path -Leaf $env:VIRTUAL_ENV)$reset " }
    $promptColor = if ($lastCommandSucceeded) { $style.Magenta } else { $style.Red }

    $global:LASTEXITCODE = $savedLastExitCode
    return "$out`r`n$($parts -join ' ')`r`n$venv$promptColor❯$reset `e]133;B`a"
}

# Shell integration "command executed" mark (133;C), emitted once PSReadLine has accepted the whole input.
# Wrapping PSConsoleHostReadLine (as VS Code does) rather than binding Enter: multi-line continuations and custom Enter bindings stay correct.
# The wrapper is built unbound from this module: Remove-Module (and Import-Module -Force) deletes module-defined
# global functions, which would take PSReadLine down with it. Installed once per session.
if ($function:PSConsoleHostReadLine -and -not $global:WorkPromptOriginalReadLine) {
    $global:WorkPromptOriginalReadLine = $function:PSConsoleHostReadLine
    Set-Item -Path function:global:PSConsoleHostReadLine -Value ([scriptblock]::Create(
            '$line = & $global:WorkPromptOriginalReadLine; [Console]::Write("`e]133;C`a"); $line'))
}

#endregion Native prompt
