@{
    RootModule        = 'EasyExplorer.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '8f6f7a40-2bb1-4c76-908e-79f0389a1a3a'
    Author            = 'EasyExplorer'
    CompanyName       = 'Unknown'
    Copyright         = '(c) 2026 EasyExplorer. All rights reserved.'
    Description       = 'A lightweight PSReadLine directory picker for fast PowerShell navigation.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Enable-EasyExplorer',
        'Disable-EasyExplorer',
        'Invoke-EasyExplorer',
        'Get-EasyExplorerCandidate',
        'Get-EasyExplorerLastError'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags = @('PowerShell', 'PSReadLine', 'fzf', 'navigation')
        }
    }
}
