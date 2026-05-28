# EasyExplorer

EasyExplorer is a small PowerShell module that adds a `Ctrl+g` inline directory menu to the current prompt.

Type a partial navigation command, press `Ctrl+g`, choose a directory from the native PowerShell completion menu, and press Enter to run the completed navigation command.

```powershell
Import-Module "$PSScriptRoot\EasyExplorer"
Enable-EasyExplorer
```

For your profile:

```powershell
Import-Module "C:\Users\msleo\OneDrive\Desktop\dev-2\powershell\EasyExplorer"
Enable-EasyExplorer
```

## Examples

```powershell
cd .\src
# press Ctrl+g
```

```powershell
z platform/we
# press Ctrl+g
```

The menu appears below the line you are typing. It uses native PSReadLine completion, so arrow keys move through the menu and Enter accepts the selected path.

EasyExplorer registers directory completions for `cd`, `Set-Location`, and `z`. It resolves paths from the local filesystem first, then falls back to zoxide for `z`.
