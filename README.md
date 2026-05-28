# EasyExplorer

EasyExplorer is a small PowerShell module that adds a `Ctrl+g` live directory menu to the current prompt.

Type a partial navigation command, press `Ctrl+g`, keep typing or backspacing to filter the list, then press Enter to navigate to the selected directory.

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

The menu appears below the line you are typing. Arrow keys move through the menu, typing updates the prompt and re-filters results, Backspace broadens the results, Escape or `Ctrl+g` cancels, Tab accepts the highlighted item, `/` or `\` accepts the highlighted directory and descends into it, and Enter runs the visible command line.

EasyExplorer registers directory completions for `cd`, `Set-Location`, and `z`. It resolves paths from the local filesystem first, then falls back to zoxide for `z`.
