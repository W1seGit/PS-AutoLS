Set-StrictMode -Version Latest

$script:EasyExplorerState = @{
    Key                 = 'Ctrl+g'
    CompletionRegistered = $false
    Enabled             = $false
}

function ConvertTo-EasyExplorerLiteral {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Value
    )

    $trimmed = $Value.Trim()

    if ($trimmed.Length -ge 2) {
        $first = $trimmed[0]
        $last = $trimmed[$trimmed.Length - 1]

        if (($first -eq "'" -and $last -eq "'") -or ($first -eq '"' -and $last -eq '"')) {
            return $trimmed.Substring(1, $trimmed.Length - 2)
        }
    }

    return $trimmed
}

function Resolve-EasyExplorerLocalPath {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return (Get-Location).ProviderPath
    }

    try {
        $expanded = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    }
    catch {
        return $null
    }

    if (Test-Path -LiteralPath $expanded -PathType Container) {
        return (Resolve-Path -LiteralPath $expanded).ProviderPath
    }

    return $null
}

function Split-EasyExplorerPartialPath {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $PartialPath
    )

    $literal = ConvertTo-EasyExplorerLiteral -Value $PartialPath

    if ([string]::IsNullOrWhiteSpace($literal)) {
        return [pscustomobject]@{
            Base  = ''
            Query = ''
        }
    }

    $lastSlash = $literal.LastIndexOfAny([char[]]@('/', '\'))

    if ($lastSlash -lt 0) {
        return [pscustomobject]@{
            Base  = ''
            Query = $literal
        }
    }

    $base = $literal.Substring(0, $lastSlash)
    $query = $literal.Substring($lastSlash + 1)

    if ($base -eq '') {
        $base = $literal.Substring(0, 1)
    }
    elseif ($base -match '^[A-Za-z]:$') {
        $base = "$base\"
    }

    [pscustomobject]@{
        Base  = $base
        Query = $query
    }
}

function Get-EasyExplorerCommandRequest {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line
    )

    $errors = $null
    $tokens = @([System.Management.Automation.PSParser]::Tokenize($Line, [ref] $errors) |
        Where-Object { $_.Type -ne 'NewLine' -and $_.Type -ne 'LineContinuation' }
    )

    if (-not $tokens -or $tokens.Count -eq 0) {
        return [pscustomobject]@{
            Command = ''
            Partial = ''
            IsNavigation = $true
        }
    }

    $first = $tokens[0]
    $command = ConvertTo-EasyExplorerLiteral -Value $first.Content
    $commandLower = $command.ToLowerInvariant()
    $navigationCommands = @('cd', 'chdir', 'sl', 'set-location', 'z')

    if ($navigationCommands -contains $commandLower) {
        $argument = ''

        if ($tokens.Count -gt 1) {
            $argument = ($tokens |
                    Select-Object -Skip 1 |
                    Where-Object { $_.Type -in @('CommandArgument', 'String', 'StringExpandable', 'Command') } |
                    Select-Object -First 1).Content
        }

        return [pscustomobject]@{
            Command = $commandLower
            Partial = if ($null -eq $argument) { '' } else { $argument }
            IsNavigation = $true
        }
    }

    if ($Line -match '^[\s]*([~.]|[/\\]|[A-Za-z]:|[^\s]+[/\\])') {
        return [pscustomobject]@{
            Command = ''
            Partial = $Line.Trim()
            IsNavigation = $true
        }
    }

    [pscustomobject]@{
        Command = $commandLower
        Partial = ''
        IsNavigation = $false
    }
}

function Get-EasyExplorerChildDirectory {
    param(
        [Parameter(Mandatory)]
        [string] $BasePath,

        [AllowEmptyString()]
        [string] $Query = ''
    )

    $items = Get-ChildItem -LiteralPath $BasePath -Directory -Force -ErrorAction SilentlyContinue

    if (-not [string]::IsNullOrWhiteSpace($Query)) {
        $escaped = [WildcardPattern]::Escape($Query)
        $items = $items | Where-Object { $_.Name -like "$escaped*" -or $_.Name -like "*$escaped*" }
    }

    $escapedQuery = [WildcardPattern]::Escape($Query)

    $items |
        Sort-Object @{ Expression = { if ($_.Name -like "$escapedQuery*") { 0 } else { 1 } } }, Name |
        ForEach-Object {
            [pscustomobject]@{
                Name     = $_.Name
                FullName = $_.FullName
                Source   = 'filesystem'
            }
        }
}

function Resolve-EasyExplorerZoxidePath {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Query
    )

    if ([string]::IsNullOrWhiteSpace($Query)) {
        return $null
    }

    if (-not (Get-Command zoxide -ErrorAction SilentlyContinue)) {
        return $null
    }

    $current = (Get-Location).ProviderPath
    $result = & zoxide query --exclude $current -- $Query 2>$null

    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($result)) {
        $result = & zoxide query -- $Query 2>$null
    }

    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($result) -and (Test-Path -LiteralPath $result -PathType Container)) {
        return (Resolve-Path -LiteralPath $result).ProviderPath
    }

    return $null
}

function Get-EasyExplorerCandidate {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline)]
        [AllowEmptyString()]
        [string] $Line = ''
    )

    process {
        $request = Get-EasyExplorerCommandRequest -Line $Line

        if (-not $request.IsNavigation) {
            return
        }

        $split = Split-EasyExplorerPartialPath -PartialPath $request.Partial
        $localBase = Resolve-EasyExplorerLocalPath -Path $split.Base

        if ($null -ne $localBase) {
            $localCandidate = @(Get-EasyExplorerChildDirectory -BasePath $localBase -Query $split.Query)

            if ($localCandidate.Count -gt 0 -or $request.Command -ne 'z' -or -not [string]::IsNullOrWhiteSpace($split.Base)) {
                $localCandidate
                return
            }
        }

        if ($request.Command -eq 'z') {
            $zoxideBase = Resolve-EasyExplorerZoxidePath -Query $split.Base

            if ($null -ne $zoxideBase) {
                Get-EasyExplorerChildDirectory -BasePath $zoxideBase -Query $split.Query
                return
            }

            $zoxideTarget = Resolve-EasyExplorerZoxidePath -Query $request.Partial

            if ($null -ne $zoxideTarget) {
                [pscustomobject]@{
                    Name     = Split-Path -Leaf $zoxideTarget
                    FullName = $zoxideTarget
                    Source   = 'zoxide'
                }
            }
        }
    }
}

function ConvertTo-EasyExplorerCompletionText {
    param(
        [Parameter(Mandatory)]
        [string] $Path
    )

    if ($Path -match '[\s''"`$,;(){}[\]&|<>]') {
        return "'" + $Path.Replace("'", "''") + "'"
    }

    return $Path
}

function ConvertTo-EasyExplorerCompletionResult {
    param(
        [Parameter(Mandatory)]
        [object] $Candidate
    )

    $completionText = ConvertTo-EasyExplorerCompletionText -Path $Candidate.FullName
    $listItemText = if ([string]::IsNullOrWhiteSpace($Candidate.Name)) { $Candidate.FullName } else { $Candidate.Name }

    [System.Management.Automation.CompletionResult]::new(
        $completionText,
        $listItemText,
        [System.Management.Automation.CompletionResultType]::ParameterValue,
        $Candidate.FullName
    )
}

function Invoke-EasyExplorerCompletion {
    param(
        [AllowEmptyString()]
        [string] $CommandName,

        [AllowEmptyString()]
        [string] $WordToComplete = ''
    )

    if (-not $script:EasyExplorerState.Enabled) {
        return
    }

    $line = if ([string]::IsNullOrWhiteSpace($WordToComplete)) {
        "$CommandName "
    }
    else {
        "$CommandName $WordToComplete"
    }

    Get-EasyExplorerCandidate -Line $line |
        ForEach-Object { ConvertTo-EasyExplorerCompletionResult -Candidate $_ }
}

function Invoke-EasyExplorer {
    $line = ''
    $cursor = 0

    try {
        [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref] $line, [ref] $cursor)
    }
    catch {
        [console]::Beep(800, 80)
        return
    }

    $request = Get-EasyExplorerCommandRequest -Line $line

    if (-not $request.IsNavigation -or [string]::IsNullOrWhiteSpace($request.Partial)) {
        [console]::Beep(800, 80)
        return
    }

    [Microsoft.PowerShell.PSConsoleReadLine]::MenuComplete()
}

function Enable-EasyExplorer {
    [CmdletBinding()]
    param(
        [string] $Chord = $script:EasyExplorerState.Key
    )

    if (-not (Get-Module PSReadLine)) {
        Import-Module PSReadLine -ErrorAction Stop
    }

    $script:EasyExplorerState.Key = $Chord
    $script:EasyExplorerState.Enabled = $true

    if (-not $script:EasyExplorerState.CompletionRegistered) {
        $module = $ExecutionContext.SessionState.Module
        $completionHandler = {
            param($commandName, $parameterName, $wordToComplete, $commandAst, $fakeBoundParameters)

            & $module {
                param($CommandName, $WordToComplete, $CommandAst)

                if ([string]::IsNullOrWhiteSpace($CommandName) -and $null -ne $CommandAst) {
                    $CommandName = $CommandAst.GetCommandName()
                }

                Invoke-EasyExplorerCompletion -CommandName $CommandName -WordToComplete $WordToComplete
            } $commandName $wordToComplete $commandAst
        }.GetNewClosure()

        Register-ArgumentCompleter -CommandName cd, chdir, sl, Set-Location, z -ScriptBlock $completionHandler
        Register-ArgumentCompleter -Native -CommandName z -ScriptBlock {
            param($wordToComplete, $commandAst, $cursorPosition)

            & $module {
                param($CommandAst, $WordToComplete)

                $commandName = $CommandAst.GetCommandName()
                Invoke-EasyExplorerCompletion -CommandName $commandName -WordToComplete $WordToComplete
            } $commandAst $wordToComplete
        }.GetNewClosure()

        $script:EasyExplorerState.CompletionRegistered = $true
    }

    Set-PSReadLineKeyHandler -Chord $Chord -BriefDescription 'EasyExplorer' -LongDescription 'Open native EasyExplorer completion menu' -ScriptBlock {
        Invoke-EasyExplorer
    }
}

function Disable-EasyExplorer {
    [CmdletBinding()]
    param(
        [string] $Chord = $script:EasyExplorerState.Key
    )

    $script:EasyExplorerState.Enabled = $false

    if (Get-Command Remove-PSReadLineKeyHandler -ErrorAction SilentlyContinue) {
        Remove-PSReadLineKeyHandler -Chord $Chord -ErrorAction SilentlyContinue
    }
    else {
        Set-PSReadLineKeyHandler -Chord $Chord -Function SelfInsert
    }
}

Export-ModuleMember -Function Enable-EasyExplorer, Disable-EasyExplorer, Invoke-EasyExplorer, Get-EasyExplorerCandidate
