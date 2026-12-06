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

gh completion -s powershell | Out-String | Invoke-Expression
just --completions powershell | Out-String | Invoke-Expression
rustup completions powershell | Out-String | Invoke-Expression
task --completion powershell | Out-String | Invoke-Expression
minikube completion powershell | Out-String | Invoke-Expression
kubectl completion powershell | Out-String | Invoke-Expression
docker completion powershell | Out-String | Invoke-Expression

fnm completions --shell powershell | Out-String | Invoke-Expression
fnm env --use-on-cd --corepack-enabled | Out-String | Invoke-Expression

pnpm completion pwsh | Out-String | Invoke-Expression

Invoke-Expression (&starship init powershell)
