# PowerShell

The PowerShell 7 profile and modules used on Windows. The home profile draws its prompt with starship. The `work-prompt` module provides a similar prompt on machines without starship or posh-git.

| Path | Purpose |
| --- | --- |
| `Microsoft.PowerShell_profile.ps1` | Home profile: key bindings, cached tool completions, starship, zoxide, and fnm |
| `Modules/custom` | Utility functions: `Test-Port`, `Invoke-RemoteScript`, `Optimize-Path`, and `Set-EnvVar` |
| `Modules/ps-readline` | PSReadLine options and key bindings |
| `Modules/work-prompt` | Starship-style prompt with git status and Windows Terminal shell integration |

## Install

PowerShell loads the profile from `$PROFILE` and finds modules in the `Modules` folder next to it, `Documents\PowerShell\Modules`. From the repository root, copy the folder there:

```powershell
Copy-Item win/powershell/* (Split-Path $PROFILE) -Exclude README.md -Recurse -Force
```

This overwrites the existing profile and any modules with the same names. Open a new shell to load the changes.

## Home profile

The profile expects these programs on `PATH`:

- `fnm` and `javm`: the profile runs their per-session setup without checking that they're installed.
- `fzf` and `fd`, together with the `PSFzf` module: Ctrl+r searches history, Ctrl+t inserts a file path, and Alt+c changes directory. PSFzf loads on the first key press.
- The `posh-git` module: it adds git tab completion and loads on the first `git <Tab>`.

Install both modules with:

```powershell
Install-Module PSFzf, posh-git -Scope CurrentUser
```

The profile loads completions and init scripts for `gh`, `just`, `rustup`, `task`, `minikube`, `kubectl`, `docker`, `fnm`, `pnpm`, `javm`, `starship`, and `zoxide`. It skips any tool that isn't installed. Their output is cached in `%LOCALAPPDATA%\pwsh-profile-cache` and regenerated when the tool's executable is newer than the cache entry. Delete that folder to force a refresh.

When you enter a directory containing `.nvmrc`, `.node-version`, or `package.json`, the profile runs `fnm use` for it. This applies to `cd`, `z`, `Push-Location`, and anything else that changes the current location.

## Modules

### custom

| Function | Behavior |
| --- | --- |
| `Test-Port <port>` | Lists the TCP connections and UDP endpoints on a local port, with the owning process. |
| `Invoke-RemoteScript <url> [args]` | Downloads a script and runs it in a child scope, passing any remaining arguments to it. |
| `Optimize-Path` | Lists missing and duplicate entries in the Machine and User `PATH`, then removes them after you confirm. Each changed value is first exported to a `.reg` backup in `%LOCALAPPDATA%\PathBackups`. Changing the Machine `PATH` requires an elevated shell. |
| `Set-EnvVar <name> [value] [-Scope User\|Machine]` | Sets a persistent environment variable and applies it to the current session. Omitting the value deletes the variable. The scope defaults to `User`. |

### ps-readline

Based on PSReadLine's [sample profile](https://github.com/PowerShell/PSReadLine/blob/master/PSReadLine/SamplePSReadLineProfile.ps1). It turns off the bell and adds these bindings:

| Key | Action |
| --- | --- |
| Tab | Complete the longest common prefix and list the matches, as in bash |
| Alt+Left / Alt+Right | Move to the start or end of the line |
| Ctrl+Alt+Left / Ctrl+Alt+Right | Select to the start or end of the line |
| Alt+w | Save the line to history without running it |
| `"` `'` `(` `{` `[` | Insert the matching closing character, or wrap the selection |
| `)` `]` `}` | Step over a closing character that's already there |
| Backspace | Delete an empty pair such as `()` or `""` together |

### work-prompt

Use this module where starship and posh-git aren't available. It targets PowerShell 7.4 or later and reproduces the prompt from the starship `pure` preset:

```text
domob in app/src main* (REBASING 1/3) ⇡≡ 3s
❯
```

| Segment | Shown when |
| --- | --- |
| `domob in` | The shell is elevated. The user name is shown in red. |
| Directory | Always. Inside a repository, the path starts at the repository folder; elsewhere it starts at `~` or the drive. Only the last three path segments are shown. |
| Branch | Inside a git repository. When `HEAD` is detached, it shows the short commit hash instead. |
| `*` | The working tree has staged, modified, untracked, or conflicted files. |
| `(REBASING 1/3)` | A rebase, merge, cherry-pick, revert, or bisect is in progress. Rebases include their step count. |
| `⇡` `⇣` `⇕` | The branch is ahead of, behind, or diverged from its upstream. |
| `≡` | The repository has stashed changes. |
| Duration | The last command ran for at least 2 seconds. |
| Virtual environment | `VIRTUAL_ENV` is set. The name appears before `❯`. |
| `❯` | Always. It turns red when the last command failed. |

The prompt never waits for git. It reads the branch, any in-progress operation, and the stash directly from the `.git` folder, then starts `git status` in the background for `*` and the arrows. When that finishes, the status line is redrawn in place, so `*` and the arrows can appear a moment after the rest of the prompt. Until then, the prompt shows the last result for the same repository. This matters on machines where antivirus scanning makes each git process slow to start: a prompt costs about 10 ms, however long `git status` takes. The background `git status` runs with `--no-optional-locks`, so it doesn't block git commands in other windows.

To use the module, add it to the profile after `ps-readline` and after anything else that defines `prompt`:

```powershell
Import-Module ps-readline
Import-Module work-prompt
```

#### Windows Terminal shell integration

The prompt sends Windows Terminal's [shell integration](https://learn.microsoft.com/en-us/windows/terminal/tutorials/shell-integration) sequences. They mark where each prompt, command, and command output begins, along with each command's exit code. To set the current directory used for new tabs and panes, it also sends the sequence described in [opening a tab in the same directory](https://learn.microsoft.com/en-us/windows/terminal/tutorials/new-tab-same-directory).

The "command started" mark comes from a wrapper around PSReadLine's `PSConsoleHostReadLine` function rather than an Enter key binding. It's sent once PSReadLine accepts the whole command, so pressing Enter to continue a multi-line command doesn't mark anything.

To show the marks on the scrollbar and jump between prompts, add these settings to Windows Terminal's `settings.json`. Merge them into the existing `profiles.defaults` and `actions` entries:

```jsonc
"profiles": {
    "defaults": {
        "showMarksOnScrollbar": true
    }
},
"actions": [
    { "command": { "action": "scrollToMark", "direction": "previous" }, "keys": "ctrl+up" },
    { "command": { "action": "scrollToMark", "direction": "next" }, "keys": "ctrl+down" }
]
```

#### Limitations

- The `*` color uses the 256-color palette. Windows Terminal supports it.
- In a linked worktree, `≡` doesn't appear, because the stash is stored in the main repository's git directory.
- The redraw happens only while the input line is empty, because PSReadLine raises its idle event only then. If you start typing before `git status` finishes, that prompt keeps the previous `*` and arrows.
- `Remove-Module work-prompt` doesn't remove the `PSConsoleHostReadLine` wrapper. The wrapper keeps sending its mark, which has no visible effect.
