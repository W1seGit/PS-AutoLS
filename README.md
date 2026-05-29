# PS-AutoLS

PS-AutoLS is a lightweight PowerShell module that adds a `Ctrl+g` live directory picker to the current prompt.

It helps you complete and navigate directories without leaving the command line. Type a partial navigation command, press `Ctrl+g`, keep typing to filter the list, then accept the directory you want.

## Requirements

- PowerShell 5.1 or newer
- PSReadLine
- Windows PowerShell or PowerShell 7+
- Optional: [zoxide](https://github.com/ajeetdsouza/zoxide) for `z` command lookups

## Install

Clone the repository:

```powershell
git clone https://github.com/W1seGit/PS-AutoLS.git C:\Development\PS-AutoLS
```

Import and enable the module:

```powershell
Import-Module "C:\Development\PS-AutoLS"
Enable-EasyExplorer
```

## Start Automatically

Add this to your PowerShell profile:

```powershell
$psAutoLsModule = 'C:\Development\PS-AutoLS'
if (Test-Path -LiteralPath $psAutoLsModule) {
  Import-Module $psAutoLsModule
  Enable-EasyExplorer
}
```

Open your profile with:

```powershell
notepad $PROFILE
```

Reload the profile in the current shell:

```powershell
. $PROFILE
```

## Usage

Type a navigation command and a partial path, then press `Ctrl+g`:

```powershell
cd .\src
# press Ctrl+g
```

```powershell
Set-Location C:\Dev\po
# press Ctrl+g
```

```powershell
z platform/we
# press Ctrl+g
```

The menu appears below the current prompt. Continue typing or deleting characters to update the filter.

## Keys

| Key | Action |
| --- | --- |
| `Ctrl+g` | Open or cancel the PS-AutoLS menu |
| `UpArrow` / `DownArrow` | Move the highlighted item |
| `Tab` | Insert the highlighted directory |
| `Enter` | Run the visible command line |
| `Escape` | Close the menu |
| `Backspace` | Delete a character and broaden the filter |
| `Ctrl+Backspace` / `Ctrl+w` | Delete the previous path segment |
| `/` or `\` | Accept the highlighted directory and descend into it |
| `Ctrl+c` | Cancel the menu |

## Supported Commands

PS-AutoLS recognizes navigation-style input from:

- `cd`
- `chdir`
- `sl`
- `Set-Location`
- `z`
- Direct relative or absolute paths, such as `.\src`, `..\tools`, or `C:\Dev`

It also registers argument completions for:

- `cd`
- `chdir`
- `sl`
- `Set-Location`
- `z`

## zoxide Behavior

For `z`, PS-AutoLS checks local filesystem matches first. If no suitable local match is found, it asks zoxide for a matching directory and then shows child directories from that result.

If zoxide is not installed, local filesystem navigation still works.

## Performance

PS-AutoLS keeps the interactive path small:

- Directory listings are cached briefly while filtering.
- Candidate output is capped to avoid returning thousands of objects for broad searches.
- Directory matching uses .NET enumeration and sorting instead of heavy PowerShell pipeline work in the hot path.

If a directory changes while the menu is open, wait a few seconds or type again after the cache expires.

## Commands

### Enable-EasyExplorer

Enables EasyExplorer and binds the menu to `Ctrl+g`.

```powershell
Enable-EasyExplorer
```

Use a custom key chord:

```powershell
Enable-EasyExplorer -Chord 'Ctrl+j'
```

### Disable-EasyExplorer

Disables EasyExplorer and removes the key binding.

```powershell
Disable-EasyExplorer
```

### Invoke-EasyExplorer

Opens the EasyExplorer menu. This is normally called by the key binding.

```powershell
Invoke-EasyExplorer
```

### Get-EasyExplorerCandidate

Returns matching directory candidates for a command line.

```powershell
Get-EasyExplorerCandidate -Line 'cd src'
```

### Get-EasyExplorerLastError

Returns the last internal EasyExplorer error captured by the interactive handler.

```powershell
Get-EasyExplorerLastError
```

## Troubleshooting

### `Ctrl+g` does nothing

Reload the module and enable the binding:

```powershell
Import-Module "C:\Development\PS-AutoLS" -Force
Enable-EasyExplorer
```

Check the binding:

```powershell
Get-PSReadLineKeyHandler -Bound |
  Where-Object { $_.Key -eq 'Ctrl+g' }
```

Check the last PS-AutoLS error:

```powershell
Get-EasyExplorerLastError
```

### PowerShell blocks script loading

Set the current user execution policy:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

### The menu does not show zoxide results

Confirm zoxide is installed and available:

```powershell
Get-Command zoxide
```

PS-AutoLS works without zoxide, but `z` fallback behavior requires it.

## Repository

GitHub: https://github.com/W1seGit/PS-AutoLS
