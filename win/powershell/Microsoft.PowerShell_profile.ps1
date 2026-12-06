Import-Module ps-readline
# fd for fzf's lists: fast, respects .gitignore (skips node_modules, target, ...), shows dotfiles.
# --no-require-git: honor .gitignore even in folders that aren't git repos yet; node_modules excluded for projects without one.
$env:FZF_DEFAULT_COMMAND = 'fd --type f --hidden --exclude .git --exclude node_modules --no-require-git'
$env:FZF_ALT_C_COMMAND = 'fd --type d --hidden --exclude .git --exclude node_modules --no-require-git'

# PSFzf costs ~650ms to import, so the first Ctrl+r / Ctrl+t / Alt+c loads it.
# Set-PsFzfOption then rebinds the keys to PSFzf's own handlers, so this runs once.
function Import-PsFzf {
    Import-Module PSFzf -Global
    # -EnableFd: Ctrl+t uses FZF_DEFAULT_COMMAND instead of fzf's built-in walker
    Set-PsFzfOption -PSReadlineChordProvider 'Ctrl+t' -PSReadlineChordReverseHistory 'Ctrl+r' -PSReadlineChordSetLocation 'Alt+c' -EnableFd
}
Set-PSReadLineKeyHandler -Key Ctrl+r -BriefDescription FzfHistory -ScriptBlock { Import-PsFzf; Invoke-FzfPsReadlineHandlerHistory }
Set-PSReadLineKeyHandler -Key Ctrl+t -BriefDescription FzfProvider -ScriptBlock { Import-PsFzf; Invoke-FzfPsReadlineHandlerProvider }
Set-PSReadLineKeyHandler -Key Alt+c -BriefDescription FzfSetLocation -ScriptBlock { Import-PsFzf; Invoke-FzfPsReadlineHandlerSetLocation }

# posh-git costs ~450ms at startup and starship draws the prompt, so load it on the first git <Tab>.
# Its import registers its own completer; this first request is re-run through it.
Register-ArgumentCompleter -Native -CommandName git, tgit, gitk -ScriptBlock {
    param($wordToComplete, $commandAst, $cursorPosition)
    Import-Module posh-git -Global
    (TabExpansion2 $commandAst.ToString() ($cursorPosition - $commandAst.Extent.StartOffset)).CompletionMatches
}
Import-Module custom -Force
# Import-Module work-prompt -Force

# https://learn.microsoft.com/en-us/windows/terminal/tutorials/new-tab-same-directory
function Invoke-Starship-PreCommand {
    $loc = $executionContext.SessionState.Path.CurrentLocation;
    $prompt = "$([char]27)]9;12$([char]7)"
    if ($loc.Provider.Name -eq "FileSystem") {
        $prompt += "$([char]27)]9;9;`"$($loc.ProviderPath)`"$([char]27)\"
    }
    $host.ui.Write($prompt)
}

# Static init/completion scripts are cached: spawning every tool on each startup costs ~1s.
# A cache entry is regenerated when its exe is newer; delete the folder to force a refresh.
$ProfileCache = Join-Path $env:LOCALAPPDATA 'pwsh-profile-cache'
$null = New-Item -ItemType Directory -Force $ProfileCache

function Get-ProfileCachedScript([string]$Tool, [string[]]$ToolArgs) {
    $exe = Get-Command $Tool -CommandType Application -ErrorAction Ignore | Select-Object -First 1
    if (!$exe) { return } # tool not installed: skip instead of erroring on every startup
    $file = Join-Path $ProfileCache "$Tool $($ToolArgs -join ' ').ps1"
    if (!(Test-Path $file) -or (Get-Item $file).LastWriteTime -lt (Get-Item $exe.Source).LastWriteTime) {
        $script = & $exe.Source @ToolArgs | Out-String
        if ($LASTEXITCODE -ne 0) { return }
        Set-Content $file $script -Encoding utf8
    }
    $file
}

# Dot-sourced at top level (not inside the function) so their definitions land in global scope.
foreach ($c in @(
        @('gh', 'completion', '-s', 'powershell'),
        @('just', '--completions', 'powershell'),
        @('rustup', 'completions', 'powershell'),
        @('task', '--completion', 'powershell'),
        @('minikube', 'completion', 'powershell'),
        @('kubectl', 'completion', 'powershell'),
        @('docker', 'completion', 'powershell'),
        @('fnm', 'completions', '--shell', 'powershell'),
        @('pnpm', 'completion', 'pwsh'),
        @('javm', 'completion', 'powershell'),
        @('starship', 'init', 'powershell', '--print-full-init'),
        @('zoxide', 'init', 'powershell') # last: wraps the prompt starship defines
    )) {
    $f = Get-ProfileCachedScript $c[0] $c[1..($c.Count - 1)]
    if ($f) { . $f }
}

# Per-session output (temp paths), so these can't be cached.
fnm env --corepack-enabled | Out-String | Invoke-Expression
Invoke-Expression "$(javm init pwsh)"

# Replaces `fnm env --use-on-cd`, which only hooks the `cd` alias; this also fires for z, pushd, etc.
$ExecutionContext.InvokeCommand.LocationChangedAction = {
    if ((Test-Path .nvmrc) -or (Test-Path .node-version) -or (Test-Path package.json)) {
        fnm use --silent-if-unchanged
    }
}
