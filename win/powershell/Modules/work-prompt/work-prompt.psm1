#region Native prompt
# Mimics starship's "pure" preset (~/.config/starship.toml) without needing starship.

$script:WorkPromptGitCommand = (Get-Command git -CommandType Application -ErrorAction Ignore | Select-Object -First 1).Source
$script:WorkPromptHomePath = if ($HOME) { [System.IO.Path]::GetFullPath($HOME) }
$script:WorkPromptIsAdmin = $IsWindows -and ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$script:WorkPromptLastHistoryId = -1
$script:WorkPromptPink = "$([char]27)[38;5;218m"
$script:WorkPromptStatusJob = $null      # running background `git status`
$script:WorkPromptGitStatus = $null      # last result: Root, IsDirty, Ahead, Behind
$script:WorkPromptRedrawing = $false     # prompt is being repainted by Invoke-WorkPromptIdle
$script:WorkPromptLastSucceeded = $true  # kept for repaints, where $? no longer refers to the user's command
$script:WorkPromptDuration = $null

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

# Everything the prompt can read from .git without starting a process. Dirty and ahead/behind come from the
# last background `git status` of this repository, so they can be one prompt stale until the repaint.
function Get-WorkPromptGitInfo {
    param(
        [string]$Path
    )

    $repositoryRoot = Get-WorkPromptRepositoryRoot -Path $Path
    if (-not $repositoryRoot) {
        return $null
    }

    $gitDir = Get-WorkPromptGitDir -RepositoryRoot $repositoryRoot
    if (-not $gitDir) {
        return $null
    }

    # HEAD can be briefly missing while git rewrites it.
    $head = try { [System.IO.File]::ReadAllText((Join-Path $gitDir 'HEAD')).Trim() } catch { '' }
    $branch = if ($head.StartsWith('ref: refs/heads/')) { $head.Substring(16) }
    elseif ($head.StartsWith('ref: ')) { $head.Substring(5) }
    elseif ($head) { $head.Substring(0, [Math]::Min(7, $head.Length)) }
    else { 'HEAD' }

    $status = $script:WorkPromptGitStatus
    if ($status -and $status.Root -ne $repositoryRoot) {
        $status = $null
    }

    return [pscustomobject]@{
        Root        = $repositoryRoot
        DisplayPath = Format-WorkPromptPath -Prefix (Split-Path -Leaf $repositoryRoot) -RelativePath ([System.IO.Path]::GetFullPath($Path).Substring($repositoryRoot.Length))
        Branch      = $branch
        State       = Get-WorkPromptGitState -GitDir $gitDir
        # shortcut: stash lives in the common git dir, so linked worktrees never show ≡; read "commondir" if that matters.
        IsStashed   = [System.IO.File]::Exists((Join-Path $gitDir 'logs/refs/stash'))
        IsDirty     = [bool]$status.IsDirty
        Ahead       = [int]$status.Ahead
        Behind      = [int]$status.Behind
    }
}

# Runs `git status` in the background so the prompt never waits for it: under some antivirus, starting git alone
# takes ~200 ms. Replaces (kills) a run that's still going; with no -Root, only stops it.
function Start-WorkPromptGitStatus {
    param(
        [string]$Root
    )

    $job = $script:WorkPromptStatusJob
    if ($job) {
        if (-not $job.Process.HasExited) {
            $job.Process.Kill()
        }

        $job.Process.Dispose()
        $script:WorkPromptStatusJob = $null
    }

    if (-not $Root -or -not $script:WorkPromptGitCommand) {
        return
    }

    $startInfo = [System.Diagnostics.ProcessStartInfo]::new($script:WorkPromptGitCommand)
    # --no-optional-locks: don't take index.lock and race with git commands running elsewhere.
    foreach ($argument in '--no-optional-locks', '-C', $Root, 'status', '--porcelain=v2', '--branch') {
        $startInfo.ArgumentList.Add($argument)
    }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = [System.Diagnostics.Process]::Start($startInfo)
    $script:WorkPromptStatusJob = @{
        Root    = $Root
        Process = $process
        Output  = $process.StandardOutput.ReadToEndAsync()
        # Drained so git can't block on a full stderr pipe.
        Errors  = $process.StandardError.ReadToEndAsync()
    }
}

# Collects a finished background `git status`. Returns $true when the result changes what the prompt shows.
function Receive-WorkPromptGitStatus {
    $job = $script:WorkPromptStatusJob
    if (-not $job -or -not $job.Output.IsCompleted) {
        return $false
    }

    $script:WorkPromptStatusJob = $null
    $job.Process.WaitForExit()
    $exitCode = $job.Process.ExitCode
    $job.Process.Dispose()
    if ($exitCode -ne 0) {
        return $false
    }

    $status = [pscustomobject]@{ Root = $job.Root; IsDirty = $false; Ahead = 0; Behind = 0 }

    foreach ($line in $job.Output.Result.Split("`n")) {
        # Headers come first; any entry line (changed, untracked, conflicted) means dirty.
        if ($line -and -not $line.StartsWith('#')) {
            $status.IsDirty = $true
            break
        }

        if ($line.StartsWith('# branch.ab ')) {
            $ab = $line.Split(' ')
            $status.Ahead = [int]$ab[2].Substring(1)
            $status.Behind = [int]$ab[3].Substring(1)
        }
    }

    $previous = $script:WorkPromptGitStatus
    $script:WorkPromptGitStatus = $status
    return -not $previous -or $previous.Root -ne $status.Root -or $previous.IsDirty -ne $status.IsDirty -or
        $previous.Ahead -ne $status.Ahead -or $previous.Behind -ne $status.Behind
}

# PSReadLine raises PowerShell.OnIdle every 300 ms while the input line is empty. Once the background
# `git status` changes the prompt, repaint the status line in place.
function Invoke-WorkPromptIdle {
    if (-not (Receive-WorkPromptGitStatus)) {
        return
    }

    $script:WorkPromptRedrawing = $true
    try {
        # Explicit row: start at the status line, one above the ❯ line holding the cursor. Without it PSReadLine
        # blanks ExtraPromptLineCount rows above, which would erase output that didn't end in a newline.
        [Microsoft.PowerShell.PSConsoleReadLine]::InvokePrompt($null, $Host.UI.RawUI.CursorPosition.Y - 1)
    }
    finally {
        $script:WorkPromptRedrawing = $false
    }
}

function prompt {
    $lastCommandSucceeded = $?
    $style = $PSStyle.Foreground
    $reset = $PSStyle.Reset
    $loc = $executionContext.SessionState.Path.CurrentLocation
    $redrawing = $script:WorkPromptRedrawing
    $out = ''
    $parts = [System.Collections.Generic.List[string]]::new()

    # A repaint only rewrites the visible text: no new marks, status or duration.
    if (-not $redrawing) {
        $script:WorkPromptLastSucceeded = $lastCommandSucceeded
        $script:WorkPromptDuration = $null

        # Windows Terminal shell integration: command marks on the scrollbar, Ctrl+Up/Down between prompts.
        # https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration
        $lastHistory = Get-History -Count 1
        if ($lastHistory -and $lastHistory.Id -ne $script:WorkPromptLastHistoryId) {
            $script:WorkPromptLastHistoryId = $lastHistory.Id
            $exitCode = if ($lastCommandSucceeded) { 0 } elseif ($global:LASTEXITCODE) { $global:LASTEXITCODE } else { 1 }
            $out += "`e]133;D;$exitCode`a"

            # starship cmd_duration: once per command (not again on an empty Enter), min 2s, formatted like 1h2m3s.
            $duration = $lastHistory.EndExecutionTime - $lastHistory.StartExecutionTime
            if ($duration.TotalSeconds -ge 2) {
                $durationText = "$($duration.Seconds)s"
                if ($duration.TotalMinutes -ge 1) { $durationText = "$($duration.Minutes)m$durationText" }
                if ($duration.TotalHours -ge 1) { $durationText = "$($duration.Hours)h$durationText" }
                if ($duration.TotalDays -ge 1) { $durationText = "$($duration.Days)d$durationText" }
                $script:WorkPromptDuration = $durationText
            }
        }
        elseif ($script:WorkPromptLastHistoryId -ne -1) {
            # Empty Enter or Ctrl+C: close the previous mark without a status.
            $out += "`e]133;D`a"
        }
        $out += "`e]133;A`a"

        # https://learn.microsoft.com/en-us/windows/terminal/tutorials/new-tab-same-directory
        if ($loc.Provider.Name -eq 'FileSystem') {
            $out += "$([char]27)]9;9;`"$($loc.ProviderPath)`"$([char]27)\"
        }
        $out += "`r`n"

        # Keep a result that finished while the user was typing before replacing the run.
        $null = Receive-WorkPromptGitStatus
    }

    # starship username module: only shown when elevated.
    if ($script:WorkPromptIsAdmin) {
        $parts.Add("$($PSStyle.Bold)$($style.Red)$env:USERNAME$reset in")
    }

    $git = if ($loc.Provider.Name -eq 'FileSystem') { Get-WorkPromptGitInfo -Path $loc.ProviderPath }
    if (-not $redrawing) {
        Start-WorkPromptGitStatus -Root $git.Root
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

    if ($script:WorkPromptDuration) {
        $parts.Add("$($style.Yellow)$script:WorkPromptDuration$reset")
    }

    $venv = if ($env:VIRTUAL_ENV) { "$($style.BrightBlack)$(Split-Path -Leaf $env:VIRTUAL_ENV)$reset " }
    $promptColor = if ($script:WorkPromptLastSucceeded) { $style.Magenta } else { $style.Red }

    if ($redrawing) {
        # `e[K clears what's left of a longer previous status line.
        return "$($parts -join ' ')`e[K`r`n$venv$promptColor❯$reset "
    }

    return "$out$($parts -join ' ')`r`n$venv$promptColor❯$reset `e]133;B`a"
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

# Repaints come from PSReadLine's idle event, so there's nothing to subscribe without PSReadLine.
# Event actions run in their own module (closures and -MessageData don't reach them), so look this one up by name.
if (Get-Module PSReadLine) {
    $script:WorkPromptIdleJob = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -Action {
        & (Get-Module work-prompt) { Invoke-WorkPromptIdle }
    }
}

$ExecutionContext.SessionState.Module.OnRemove = {
    Start-WorkPromptGitStatus
    if ($script:WorkPromptIdleJob) {
        Get-EventSubscriber | Where-Object Action -EQ $script:WorkPromptIdleJob |
            ForEach-Object { Unregister-Event -SubscriptionId $_.SubscriptionId }
        Remove-Job $script:WorkPromptIdleJob -Force
    }
}

#endregion Native prompt
