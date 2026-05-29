Set-StrictMode -Version Latest

$script:EasyExplorerState = @{
    Key                 = 'Ctrl+g'
    CompletionRegistered = $false
    Enabled             = $false
    MenuHeight          = 10
    MaxCandidate        = 200
    DirectoryCache      = @{}
    DirectoryCacheTtl   = [TimeSpan]::FromSeconds(5)
    LastError           = $null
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

    $now = [DateTime]::UtcNow
    $cache = $script:EasyExplorerState.DirectoryCache
    $cacheEntry = $cache[$BasePath]

    if ($null -eq $cacheEntry -or ($now - $cacheEntry.CreatedAt) -gt $script:EasyExplorerState.DirectoryCacheTtl) {
        $items = [System.Collections.Generic.List[string]]::new()

        try {
            foreach ($path in [System.IO.Directory]::EnumerateDirectories($BasePath)) {
                $items.Add($path)
            }
        }
        catch {
            return
        }

        $cacheEntry = [pscustomobject]@{
            CreatedAt = $now
            Items     = $items.ToArray()
        }
        $cache[$BasePath] = $cacheEntry
    }

    $items = $cacheEntry.Items
    $prefixMatch = [System.Collections.Generic.List[string]]::new()
    $containsMatch = [System.Collections.Generic.List[string]]::new()

    foreach ($path in $items) {
        $name = [System.IO.Path]::GetFileName($path)

        if ([string]::IsNullOrWhiteSpace($Query) -or $name.StartsWith($Query, [StringComparison]::CurrentCultureIgnoreCase)) {
            $prefixMatch.Add($path)
        }
        elseif ($name.IndexOf($Query, [StringComparison]::CurrentCultureIgnoreCase) -ge 0) {
            $containsMatch.Add($path)
        }
    }

    $prefixMatch.Sort([StringComparer]::CurrentCultureIgnoreCase)
    $containsMatch.Sort([StringComparer]::CurrentCultureIgnoreCase)
    $emitted = 0

    foreach ($path in $prefixMatch) {
        [pscustomobject]@{
            Name     = [System.IO.Path]::GetFileName($path)
            FullName = $path
            Source   = 'filesystem'
        }

        $emitted++
        if ($emitted -ge $script:EasyExplorerState.MaxCandidate) {
            return
        }
    }

    foreach ($path in $containsMatch) {
        [pscustomobject]@{
            Name     = [System.IO.Path]::GetFileName($path)
            FullName = $path
            Source   = 'filesystem'
        }

        $emitted++
        if ($emitted -ge $script:EasyExplorerState.MaxCandidate) {
            return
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

            if ($localCandidate.Count -gt 0 -or $request.Command -ne 'z' -or [string]::IsNullOrWhiteSpace($split.Base) -or $request.Partial -match '[/\\]') {
                $localCandidate
                return
            }
        }

        if ($request.Command -eq 'z') {
            $zoxideBase = Resolve-EasyExplorerZoxidePath -Query $split.Base

            if ($null -ne $zoxideBase) {
                Get-EasyExplorerChildDirectory -BasePath $zoxideBase -Query $split.Query |
                    ForEach-Object {
                        $_.Source = 'zoxide-child'
                        $_
                    }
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

function Join-EasyExplorerPartialPath {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Base,

        [Parameter(Mandatory)]
        [string] $Name,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $OriginalPartial
    )

    if ([string]::IsNullOrWhiteSpace($Base)) {
        return $Name
    }

    $separator = if ($OriginalPartial.Contains('/')) { '/' } else { '\' }

    if ($Base.EndsWith('/') -or $Base.EndsWith('\')) {
        return "$Base$Name"
    }

    return "$Base$separator$Name"
}

function Get-EasyExplorerInsertionText {
    param(
        [Parameter(Mandatory)]
        [object] $Request,

        [Parameter(Mandatory)]
        [object] $Candidate
    )

    $split = Split-EasyExplorerPartialPath -PartialPath $Request.Partial

    if ($Candidate.Source -eq 'zoxide' -or $Candidate.Source -eq 'zoxide-child') {
        return ConvertTo-EasyExplorerCompletionText -Path $Candidate.FullName
    }

    return ConvertTo-EasyExplorerCompletionText -Path (Join-EasyExplorerPartialPath -Base $split.Base -Name $Candidate.Name -OriginalPartial $Request.Partial)
}

function Set-EasyExplorerBufferLine {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line,

        [Parameter(Mandatory)]
        [ref] $RenderedLineLength,

        [int] $Cursor = $Line.Length
    )

    $safeCursor = [Math]::Min([Math]::Max(0, $Cursor), $Line.Length)

    [Microsoft.PowerShell.PSConsoleReadLine]::Replace(0, $RenderedLineLength.Value, $Line)
    $RenderedLineLength.Value = $Line.Length
    [Microsoft.PowerShell.PSConsoleReadLine]::SetCursorPosition($safeCursor)
}

function Get-EasyExplorerPreviousWordStart {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line,

        [Parameter(Mandatory)]
        [int] $Cursor
    )

    $index = [Math]::Min([Math]::Max(0, $Cursor), $Line.Length)

    while ($index -gt 0 -and ([char]::IsWhiteSpace($Line[$index - 1]) -or $Line[$index - 1] -in @('/', '\'))) {
        $index--
    }

    while ($index -gt 0 -and -not [char]::IsWhiteSpace($Line[$index - 1]) -and $Line[$index - 1] -notin @('/', '\')) {
        $index--
    }

    return $index
}

function Get-EasyExplorerNextWordEnd {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line,

        [Parameter(Mandatory)]
        [int] $Cursor
    )

    $index = [Math]::Min([Math]::Max(0, $Cursor), $Line.Length)

    while ($index -lt $Line.Length -and ([char]::IsWhiteSpace($Line[$index]) -or $Line[$index] -in @('/', '\'))) {
        $index++
    }

    while ($index -lt $Line.Length -and -not [char]::IsWhiteSpace($Line[$index]) -and $Line[$index] -notin @('/', '\')) {
        $index++
    }

    return $index
}

function Get-EasyExplorerPreviewLine {
    param(
        [Parameter(Mandatory)]
        [string] $FilterLine,

        [Parameter(Mandatory)]
        [int] $ArgumentStart,

        [Parameter(Mandatory)]
        [object] $Request,

        [Parameter(Mandatory)]
        [object] $Candidate
    )

    $prefix = if ($ArgumentStart -le $FilterLine.Length) {
        $FilterLine.Substring(0, $ArgumentStart)
    }
    else {
        $FilterLine
    }

    if ($prefix.Length -gt 0 -and -not [char]::IsWhiteSpace($prefix[$prefix.Length - 1])) {
        $prefix = "$prefix "
    }

    $insert = Get-EasyExplorerInsertionText -Request $Request -Candidate $Candidate

    return "$prefix$insert"
}

function Add-EasyExplorerPathSeparator {
    param(
        [Parameter(Mandatory)]
        [string] $Line,

        [Parameter(Mandatory)]
        [char] $Separator
    )

    if ($Line.EndsWith('/') -or $Line.EndsWith('\')) {
        return $Line
    }

    return "$Line$Separator"
}

function Get-EasyExplorerBufferState {
    $line = ''
    $cursor = 0

    [Microsoft.PowerShell.PSConsoleReadLine]::GetBufferState([ref] $line, [ref] $cursor)

    [pscustomobject]@{
        Line = $line
        Cursor = $cursor
    }
}

function Get-EasyExplorerArgumentStart {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line
    )

    $errors = $null
    $tokens = @([System.Management.Automation.PSParser]::Tokenize($Line, [ref] $errors) |
        Where-Object { $_.Type -ne 'NewLine' -and $_.Type -ne 'LineContinuation' }
    )

    if ($tokens.Count -lt 2) {
        return $Line.Length
    }

    return $tokens[1].Start
}

function Test-EasyExplorerMenuLine {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string] $Line
    )

    $request = Get-EasyExplorerCommandRequest -Line $Line

    if (-not $request.IsNavigation) {
        return $false
    }

    if ([string]::IsNullOrWhiteSpace($request.Command) -and [string]::IsNullOrWhiteSpace($request.Partial)) {
        return $false
    }

    return $true
}

function Get-EasyExplorerMenuSnapshot {
    $buffer = Get-EasyExplorerBufferState
    $request = Get-EasyExplorerCommandRequest -Line $buffer.Line

    if (-not $request.IsNavigation -or [string]::IsNullOrWhiteSpace($request.Partial)) {
        return $null
    }

    $candidate = @(Get-EasyExplorerCandidate -Line $buffer.Line)

    if ($candidate.Count -eq 0) {
        return $null
    }

    [pscustomobject]@{
        Line = $buffer.Line
        Cursor = $buffer.Cursor
        Request = $request
        ArgumentStart = Get-EasyExplorerArgumentStart -Line $buffer.Line
        Candidate = $candidate
    }
}

function Clear-EasyExplorerMenu {
    param(
        [Parameter(Mandatory)]
        [int] $Left,

        [Parameter(Mandatory)]
        [int] $Top,

        [Parameter(Mandatory)]
        [int] $Height
    )

    $width = [Math]::Max(1, [Console]::BufferWidth - 1)

    for ($index = 0; $index -lt $Height; $index++) {
        $lineTop = $Top + $index

        if ($lineTop -ge [Console]::BufferHeight) {
            break
        }

        [Console]::SetCursorPosition(0, $lineTop)
        [Console]::Write((' ' * $width))
    }

    $safeLeft = [Math]::Min([Math]::Max(0, $Left), [Math]::Max(0, [Console]::BufferWidth - 1))
    $safeTop = [Math]::Min([Math]::Max(0, $Top - 1), [Math]::Max(0, [Console]::BufferHeight - 1))
    [Console]::SetCursorPosition($safeLeft, $safeTop)
}

function Show-EasyExplorerMenu {
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]] $Candidate,

        [Parameter(Mandatory)]
        [int] $SelectedIndex,

        [Parameter(Mandatory)]
        [int] $AnchorLeft,

        [Parameter(Mandatory)]
        [int] $AnchorTop,

        [Parameter(Mandatory)]
        [int] $Height
    )

    $width = [Math]::Max(20, [Console]::BufferWidth - 1)
    $visible = @($Candidate | Select-Object -First $Height)

    for ($index = 0; $index -lt $Height; $index++) {
        $lineTop = $AnchorTop + 1 + $index

        if ($lineTop -ge [Console]::BufferHeight) {
            break
        }

        [Console]::SetCursorPosition(0, $lineTop)

        if ($Candidate.Count -eq 0 -and $index -eq 0) {
            $text = '  no matches'
            [Console]::Write($text.PadRight($width))
        }
        elseif ($index -lt $visible.Count) {
            $prefix = if ($index -eq $SelectedIndex) { '> ' } else { '  ' }
            $item = $visible[$index]
            $text = "$prefix$($item.Name)  $($item.FullName)"

            if ($text.Length -gt $width) {
                $text = $text.Substring(0, $width - 1)
            }

            [Console]::Write($text.PadRight($width))
        }
        else {
            [Console]::Write((' ' * $width))
        }
    }

    $safeLeft = [Math]::Min([Math]::Max(0, $AnchorLeft), [Math]::Max(0, [Console]::BufferWidth - 1))
    $safeTop = [Math]::Min([Math]::Max(0, $AnchorTop), [Math]::Max(0, [Console]::BufferHeight - 1))
    [Console]::SetCursorPosition($safeLeft, $safeTop)
}

function Start-EasyExplorerMenu {
    $anchorLeft = 0
    $anchorTop = 0
    $height = 0

    try {
        $buffer = Get-EasyExplorerBufferState

        $filterLine = $buffer.Line
        $filterCursor = $buffer.Cursor
        $renderedLineLength = $filterLine.Length

        if (-not (Test-EasyExplorerMenuLine -Line $filterLine)) {
            [console]::Beep(800, 80)
            return
        }

        $request = Get-EasyExplorerCommandRequest -Line $filterLine
        $argumentStart = Get-EasyExplorerArgumentStart -Line $filterLine
        $candidate = @(Get-EasyExplorerCandidate -Line $filterLine)
        $anchorLeft = [Console]::CursorLeft
        $anchorTop = [Console]::CursorTop
        $height = [Math]::Min($script:EasyExplorerState.MenuHeight, [Math]::Max(1, [Console]::BufferHeight - $anchorTop - 2))
        $selected = if ($candidate.Count -gt 0) { 0 } else { -1 }
        $previewActive = $false

        Show-EasyExplorerMenu -Candidate $candidate -SelectedIndex $selected -AnchorLeft $anchorLeft -AnchorTop $anchorTop -Height $height

        while ($true) {
            $key = [Console]::ReadKey($true)
            $handled = $true
            $lineChanged = $false
            $selectionChanged = $false

            Clear-EasyExplorerMenu -Left $anchorLeft -Top ($anchorTop + 1) -Height $height

            if ($key.Key -eq 'G' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                return
            }

            if ($key.Key -eq 'C' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                return
            }

            switch ($key.Key) {
                'Escape' {
                    return
                }
                'Enter' {
                    Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor

                    [Microsoft.PowerShell.PSConsoleReadLine]::AcceptLine($null, $null)
                    return
                }
                'Tab' {
                    if ($selected -ge 0 -and $selected -lt $candidate.Count) {
                        $filterLine = Get-EasyExplorerPreviewLine -FilterLine $filterLine -ArgumentStart $argumentStart -Request $request -Candidate $candidate[$selected]
                        $filterCursor = $filterLine.Length
                        $lineChanged = $true
                    }
                    else {
                        [Microsoft.PowerShell.PSConsoleReadLine]::Ding()
                    }
                }
                'UpArrow' {
                    if ($candidate.Count -gt 0 -and $selected -gt 0) {
                        $selected--
                        $selectionChanged = $true
                    }
                }
                'DownArrow' {
                    if ($candidate.Count -gt 0 -and $selected -lt ([Math]::Min($candidate.Count, $height) - 1)) {
                        $selected++
                        $selectionChanged = $true
                    }
                }
                'Backspace' {
                    if ($key.Modifiers -band [ConsoleModifiers]::Control) {
                        $start = Get-EasyExplorerPreviousWordStart -Line $filterLine -Cursor $filterCursor

                        if ($start -lt $filterCursor) {
                            $filterLine = $filterLine.Remove($start, $filterCursor - $start)
                            $filterCursor = $start
                            $lineChanged = $true
                        }
                    }
                    elseif ($filterCursor -gt 0) {
                        $filterLine = $filterLine.Remove($filterCursor - 1, 1)
                        $filterCursor--
                        $lineChanged = $true
                    }
                }
                'Delete' {
                    if ($key.Modifiers -band [ConsoleModifiers]::Control) {
                        $end = Get-EasyExplorerNextWordEnd -Line $filterLine -Cursor $filterCursor

                        if ($end -gt $filterCursor) {
                            $filterLine = $filterLine.Remove($filterCursor, $end - $filterCursor)
                            $lineChanged = $true
                        }
                    }
                    elseif ($filterCursor -lt $filterLine.Length) {
                        $filterLine = $filterLine.Remove($filterCursor, 1)
                        $lineChanged = $true
                    }
                }
                'LeftArrow' {
                    if ($key.Modifiers -band [ConsoleModifiers]::Control) {
                        $filterCursor = Get-EasyExplorerPreviousWordStart -Line $filterLine -Cursor $filterCursor
                        Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                    }
                    elseif ($filterCursor -gt 0) {
                        $filterCursor--
                        Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                    }
                }
                'RightArrow' {
                    if ($key.Modifiers -band [ConsoleModifiers]::Control) {
                        $filterCursor = Get-EasyExplorerNextWordEnd -Line $filterLine -Cursor $filterCursor
                        Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                    }
                    elseif ($filterCursor -lt $filterLine.Length) {
                        $filterCursor++
                        Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                    }
                }
                'Home' {
                    $filterCursor = 0
                    Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                }
                'End' {
                    $filterCursor = $filterLine.Length
                    Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                }
                default {
                    $handled = $false
                }
            }

            if (-not $handled) {
                if ($key.Key -eq 'A' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                    $filterCursor = 0
                    Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                }
                elseif ($key.Key -eq 'E' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                    $filterCursor = $filterLine.Length
                    Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                }
                elseif ($key.Key -eq 'U' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                    if ($filterCursor -gt 0) {
                        $filterLine = $filterLine.Remove(0, $filterCursor)
                        $filterCursor = 0
                        $lineChanged = $true
                    }
                }
                elseif ($key.Key -eq 'K' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                    if ($filterCursor -lt $filterLine.Length) {
                        $filterLine = $filterLine.Remove($filterCursor)
                        $lineChanged = $true
                    }
                }
                elseif ($key.Key -eq 'W' -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                    $start = Get-EasyExplorerPreviousWordStart -Line $filterLine -Cursor $filterCursor

                    if ($start -lt $filterCursor) {
                        $filterLine = $filterLine.Remove($start, $filterCursor - $start)
                        $filterCursor = $start
                        $lineChanged = $true
                    }
                }
                elseif (($key.KeyChar -eq '/' -or $key.KeyChar -eq '\') -and $selected -ge 0 -and $selected -lt $candidate.Count -and $filterCursor -eq $filterLine.Length) {
                    $acceptedLine = Get-EasyExplorerPreviewLine -FilterLine $filterLine -ArgumentStart $argumentStart -Request $request -Candidate $candidate[$selected]
                    $filterLine = Add-EasyExplorerPathSeparator -Line $acceptedLine -Separator $key.KeyChar
                    $filterCursor = $filterLine.Length
                    $lineChanged = $true
                }
                elseif (-not [char]::IsControl($key.KeyChar)) {
                    $filterLine = $filterLine.Insert($filterCursor, [string] $key.KeyChar)
                    $filterCursor++
                    $lineChanged = $true
                }
                else {
                    [Microsoft.PowerShell.PSConsoleReadLine]::Ding()
                }
            }

            if ($lineChanged -and -not (Test-EasyExplorerMenuLine -Line $filterLine)) {
                Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
                return
            }

            if ($lineChanged) {
                $request = Get-EasyExplorerCommandRequest -Line $filterLine
                $argumentStart = Get-EasyExplorerArgumentStart -Line $filterLine
                $candidate = @(Get-EasyExplorerCandidate -Line $filterLine)
                $selected = if ($candidate.Count -gt 0) { 0 } else { -1 }
                $previewActive = $false
            }

            if ($selected -ge 0 -and ($selectionChanged -or $previewActive)) {
                $previewLine = Get-EasyExplorerPreviewLine -FilterLine $filterLine -ArgumentStart $argumentStart -Request $request -Candidate $candidate[$selected]
                Set-EasyExplorerBufferLine -Line $previewLine -RenderedLineLength ([ref] $renderedLineLength)
                $filterLine = $previewLine
                $filterCursor = $filterLine.Length
                $request = Get-EasyExplorerCommandRequest -Line $filterLine
                $argumentStart = Get-EasyExplorerArgumentStart -Line $filterLine
                $previewActive = $false
            }
            elseif ($lineChanged) {
                Set-EasyExplorerBufferLine -Line $filterLine -RenderedLineLength ([ref] $renderedLineLength) -Cursor $filterCursor
            }

            $anchorLeft = [Console]::CursorLeft
            $anchorTop = [Console]::CursorTop
            $height = [Math]::Min($script:EasyExplorerState.MenuHeight, [Math]::Max(1, [Console]::BufferHeight - $anchorTop - 2))

            Show-EasyExplorerMenu -Candidate $candidate -SelectedIndex $selected -AnchorLeft $anchorLeft -AnchorTop $anchorTop -Height $height
        }
    }
    catch {
        $script:EasyExplorerState.LastError = $_

        try {
            if ($height -gt 0) {
                Clear-EasyExplorerMenu -Left $anchorLeft -Top ($anchorTop + 1) -Height $height
            }
        }
        catch {
        }

        [Microsoft.PowerShell.PSConsoleReadLine]::Ding()
    }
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
    Start-EasyExplorerMenu
}

function Get-EasyExplorerLastError {
    $script:EasyExplorerState.LastError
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

    $module = $ExecutionContext.SessionState.Module

    Set-PSReadLineKeyHandler -Chord $Chord -BriefDescription 'EasyExplorer' -LongDescription 'Open live EasyExplorer directory menu' -ScriptBlock {
        try {
            & $module { Invoke-EasyExplorer }
        }
        catch {
            & $module {
                param($ErrorRecord)
                $script:EasyExplorerState.LastError = $ErrorRecord
            } $_

            [Microsoft.PowerShell.PSConsoleReadLine]::Ding()
        }
    }.GetNewClosure()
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

Export-ModuleMember -Function Enable-EasyExplorer, Disable-EasyExplorer, Invoke-EasyExplorer, Get-EasyExplorerCandidate, Get-EasyExplorerLastError
