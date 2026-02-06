#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Diff Module

.DESCRIPTION
    Simple line-based diff implementation for text files.
    Creates unified diff output similar to git diff.
    Supports whitespace options and binary detection.
#>

# Binary file detection
function Test-BinaryFile {
    <#
    .SYNOPSIS
        Checks if a file appears to be binary.
    .PARAMETER FilePath
        Path to the file to check.
    .PARAMETER SampleSize
        Number of bytes to sample (default: 8192).
    .OUTPUTS
        Boolean - $true if file appears to be binary.
    #>
    param(
        [string]$FilePath,
        [int]$SampleSize = 8192
    )

    if (-not (Test-Path $FilePath)) {
        return $false
    }

    try {
        $bytes = [System.IO.File]::ReadAllBytes($FilePath) | Select-Object -First $SampleSize

        if ($bytes.Count -eq 0) {
            return $false  # Empty file is not binary
        }

        # Check for NULL bytes (strong indicator of binary)
        $nullCount = ($bytes | Where-Object { $_ -eq 0 }).Count
        if ($nullCount -gt 0) {
            return $true
        }

        # Check ratio of non-printable characters
        $nonPrintable = ($bytes | Where-Object {
            $_ -lt 32 -and $_ -notin @(9, 10, 13)  # Allow tab, LF, CR
        }).Count

        $ratio = $nonPrintable / $bytes.Count
        return $ratio -gt 0.1  # More than 10% non-printable = binary
    }
    catch {
        return $false
    }
}

function Test-BinaryContent {
    <#
    .SYNOPSIS
        Checks if text content appears to be binary.
    .PARAMETER Content
        The text content to check.
    #>
    param([string]$Content)

    if (-not $Content -or $Content.Length -eq 0) {
        return $false
    }

    # Check for NULL characters in string
    if ($Content.Contains([char]0)) {
        return $true
    }

    # Sample first 8KB
    $sample = if ($Content.Length -gt 8192) { $Content.Substring(0, 8192) } else { $Content }

    # Count control characters (excluding common ones)
    $controlChars = 0
    foreach ($char in $sample.ToCharArray()) {
        $code = [int]$char
        if ($code -lt 32 -and $code -notin @(9, 10, 13)) {
            $controlChars++
        }
    }

    $ratio = $controlChars / $sample.Length
    return $ratio -gt 0.1
}

function Normalize-Line {
    <#
    .SYNOPSIS
        Normalizes a line based on whitespace options.
    .PARAMETER Line
        The line to normalize.
    .PARAMETER IgnoreWhitespace
        If true, trim leading/trailing whitespace.
    .PARAMETER NormalizeWhitespace
        If true, collapse multiple spaces to one.
    #>
    param(
        [string]$Line,
        [switch]$IgnoreWhitespace,
        [switch]$NormalizeWhitespace
    )

    $result = $Line

    if ($IgnoreWhitespace) {
        $result = $result.Trim()
    }

    if ($NormalizeWhitespace) {
        # Collapse multiple spaces/tabs to single space
        $result = $result -replace '\s+', ' '
    }

    return $result
}

function Get-TextDiff {
    <#
    .SYNOPSIS
        Computes a simple line-based diff between two texts.
    .PARAMETER OldText
        The original text content.
    .PARAMETER NewText
        The modified text content.
    .PARAMETER ContextLines
        Number of context lines around changes (default: 3).
    .PARAMETER IgnoreWhitespace
        If true, ignore leading/trailing whitespace when comparing.
    .PARAMETER NormalizeWhitespace
        If true, collapse multiple whitespace characters.
    .OUTPUTS
        Array of diff lines with +/- prefixes.
    #>
    param(
        [string]$OldText,
        [string]$NewText,
        [int]$ContextLines = 3,
        [switch]$IgnoreWhitespace,
        [switch]$NormalizeWhitespace
    )

    # Check for binary content
    if ((Test-BinaryContent $OldText) -or (Test-BinaryContent $NewText)) {
        return @(@{
            Type = 'binary'
            Message = 'Binary content detected'
        })
    }

    # Split into lines
    $oldLines = if ($OldText) { $OldText -split "`r?`n" } else { @() }
    $newLines = if ($NewText) { $NewText -split "`r?`n" } else { @() }

    # Create normalized versions for comparison if needed
    $oldNorm = $oldLines
    $newNorm = $newLines

    if ($IgnoreWhitespace -or $NormalizeWhitespace) {
        $oldNorm = $oldLines | ForEach-Object {
            Normalize-Line $_ -IgnoreWhitespace:$IgnoreWhitespace -NormalizeWhitespace:$NormalizeWhitespace
        }
        $newNorm = $newLines | ForEach-Object {
            Normalize-Line $_ -IgnoreWhitespace:$IgnoreWhitespace -NormalizeWhitespace:$NormalizeWhitespace
        }
    }

    # Simple LCS-based diff
    $diff = @()
    $oldIdx = 0
    $newIdx = 0

    # Find matching and differing lines
    while ($oldIdx -lt $oldLines.Count -or $newIdx -lt $newLines.Count) {
        if ($oldIdx -ge $oldLines.Count) {
            # Only new lines left
            $diff += @{ Type = '+'; Line = $newLines[$newIdx]; NewLine = $newIdx + 1 }
            $newIdx++
        }
        elseif ($newIdx -ge $newLines.Count) {
            # Only old lines left (deleted)
            $diff += @{ Type = '-'; Line = $oldLines[$oldIdx]; OldLine = $oldIdx + 1 }
            $oldIdx++
        }
        elseif ($oldNorm[$oldIdx] -eq $newNorm[$newIdx]) {
            # Lines match (using normalized comparison)
            $diff += @{ Type = ' '; Line = $oldLines[$oldIdx]; OldLine = $oldIdx + 1; NewLine = $newIdx + 1 }
            $oldIdx++
            $newIdx++
        }
        else {
            # Look ahead to find best match
            $foundOld = -1
            $foundNew = -1

            # Search for old line in new text
            for ($i = $newIdx; $i -lt [Math]::Min($newIdx + 10, $newLines.Count); $i++) {
                if ($newNorm[$i] -eq $oldNorm[$oldIdx]) {
                    $foundNew = $i
                    break
                }
            }

            # Search for new line in old text
            for ($i = $oldIdx; $i -lt [Math]::Min($oldIdx + 10, $oldLines.Count); $i++) {
                if ($oldNorm[$i] -eq $newNorm[$newIdx]) {
                    $foundOld = $i
                    break
                }
            }

            if ($foundNew -ge 0 -and ($foundOld -lt 0 -or ($foundNew - $newIdx) -le ($foundOld - $oldIdx))) {
                # Add new lines until match
                while ($newIdx -lt $foundNew) {
                    $diff += @{ Type = '+'; Line = $newLines[$newIdx]; NewLine = $newIdx + 1 }
                    $newIdx++
                }
            }
            elseif ($foundOld -ge 0) {
                # Remove old lines until match
                while ($oldIdx -lt $foundOld) {
                    $diff += @{ Type = '-'; Line = $oldLines[$oldIdx]; OldLine = $oldIdx + 1 }
                    $oldIdx++
                }
            }
            else {
                # No match found - mark as change
                $diff += @{ Type = '-'; Line = $oldLines[$oldIdx]; OldLine = $oldIdx + 1 }
                $oldIdx++
                $diff += @{ Type = '+'; Line = $newLines[$newIdx]; NewLine = $newIdx + 1 }
                $newIdx++
            }
        }
    }

    return $diff
}

function Format-UnifiedDiff {
    <#
    .SYNOPSIS
        Formats diff output in unified diff style.
    .PARAMETER Diff
        The diff array from Get-TextDiff.
    .PARAMETER OldPath
        Path label for the old file.
    .PARAMETER NewPath
        Path label for the new file.
    .PARAMETER ContextLines
        Number of context lines to show (default: 3).
    .PARAMETER MaxLines
        Maximum lines to output (default: 500).
    #>
    param(
        [array]$Diff,
        [string]$OldPath = 'a/file',
        [string]$NewPath = 'b/file',
        [int]$ContextLines = 3,
        [int]$MaxLines = 500
    )

    if (-not $Diff -or $Diff.Count -eq 0) {
        return @()
    }

    # Check for binary marker
    if ($Diff[0].Type -eq 'binary') {
        return @(
            "Binary files $OldPath and $NewPath differ"
        )
    }

    $output = [System.Collections.ArrayList]::new()
    [void]$output.Add("--- $OldPath")
    [void]$output.Add("+++ $NewPath")

    # Find hunks (groups of changes with context)
    $hunks = @()
    $currentHunk = $null
    $lastChangeIdx = -100

    for ($i = 0; $i -lt $Diff.Count; $i++) {
        $line = $Diff[$i]

        if ($line.Type -ne ' ') {
            # This is a change
            if ($i - $lastChangeIdx -gt ($ContextLines * 2 + 1)) {
                # Start new hunk
                if ($currentHunk) {
                    $hunks += $currentHunk
                }
                $currentHunk = @{
                    StartIdx = [Math]::Max(0, $i - $ContextLines)
                    EndIdx = $i
                }
            }
            else {
                # Extend current hunk
                $currentHunk.EndIdx = $i
            }
            $lastChangeIdx = $i
        }
    }

    if ($currentHunk) {
        $currentHunk.EndIdx = [Math]::Min($Diff.Count - 1, $currentHunk.EndIdx + $ContextLines)
        $hunks += $currentHunk
    }

    # Output hunks
    $lineCount = 2  # Header lines
    foreach ($hunk in $hunks) {
        if ($lineCount -ge $MaxLines) {
            [void]$output.Add("... (truncated at $MaxLines lines)")
            break
        }

        # Calculate hunk header
        $oldStart = 1
        $newStart = 1
        $oldCount = 0
        $newCount = 0

        for ($i = $hunk.StartIdx; $i -le $hunk.EndIdx; $i++) {
            $line = $Diff[$i]
            if ($i -eq $hunk.StartIdx) {
                if ($line.OldLine) { $oldStart = $line.OldLine }
                if ($line.NewLine) { $newStart = $line.NewLine }
            }
            if ($line.Type -eq '-' -or $line.Type -eq ' ') { $oldCount++ }
            if ($line.Type -eq '+' -or $line.Type -eq ' ') { $newCount++ }
        }

        [void]$output.Add("@@ -$oldStart,$oldCount +$newStart,$newCount @@")
        $lineCount++

        # Output lines
        for ($i = $hunk.StartIdx; $i -le $hunk.EndIdx -and $lineCount -lt $MaxLines; $i++) {
            $line = $Diff[$i]
            $prefix = $line.Type
            [void]$output.Add("$prefix$($line.Line)")
            $lineCount++
        }
    }

    return $output
}

function Get-FileDiff {
    <#
    .SYNOPSIS
        Computes diff between two files.
    .PARAMETER OldPath
        Path to the original file.
    .PARAMETER NewPath
        Path to the modified file.
    .PARAMETER ContextLines
        Number of context lines (default: 3).
    .PARAMETER MaxLines
        Maximum lines to output (default: 500).
    .PARAMETER IgnoreWhitespace
        If true, ignore leading/trailing whitespace.
    .PARAMETER NormalizeWhitespace
        If true, collapse multiple whitespace characters.
    #>
    param(
        [string]$OldPath,
        [string]$NewPath,
        [int]$ContextLines = 3,
        [int]$MaxLines = 500,
        [switch]$IgnoreWhitespace,
        [switch]$NormalizeWhitespace
    )

    # Check for binary files first
    if ((Test-Path $OldPath) -and (Test-BinaryFile $OldPath)) {
        return @("Binary files $OldPath and $NewPath differ")
    }
    if ((Test-Path $NewPath) -and (Test-BinaryFile $NewPath)) {
        return @("Binary files $OldPath and $NewPath differ")
    }

    $oldText = ''
    $newText = ''

    if ($OldPath -and (Test-Path $OldPath)) {
        $oldText = Get-Content $OldPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    }

    if ($NewPath -and (Test-Path $NewPath)) {
        $newText = Get-Content $NewPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    }

    $diff = Get-TextDiff -OldText $oldText -NewText $newText -ContextLines $ContextLines `
        -IgnoreWhitespace:$IgnoreWhitespace -NormalizeWhitespace:$NormalizeWhitespace

    return Format-UnifiedDiff -Diff $diff -OldPath $OldPath -NewPath $NewPath `
        -ContextLines $ContextLines -MaxLines $MaxLines
}

function Get-DiffStats {
    <#
    .SYNOPSIS
        Returns statistics about a diff.
    .PARAMETER Diff
        The diff array from Get-TextDiff.
    .OUTPUTS
        Hashtable with additions, deletions, and changes count.
    #>
    param([array]$Diff)

    if (-not $Diff -or $Diff.Count -eq 0) {
        return @{
            additions = 0
            deletions = 0
            unchanged = 0
            isBinary = $false
        }
    }

    if ($Diff[0].Type -eq 'binary') {
        return @{
            additions = 0
            deletions = 0
            unchanged = 0
            isBinary = $true
        }
    }

    $additions = ($Diff | Where-Object { $_.Type -eq '+' }).Count
    $deletions = ($Diff | Where-Object { $_.Type -eq '-' }).Count
    $unchanged = ($Diff | Where-Object { $_.Type -eq ' ' }).Count

    return @{
        additions = $additions
        deletions = $deletions
        unchanged = $unchanged
        isBinary = $false
    }
}

# Note: Functions are available when dot-sourced (. .\Diff.ps1)
