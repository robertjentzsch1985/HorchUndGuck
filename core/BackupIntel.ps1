#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Backup Intelligence Module

.DESCRIPTION
    Advanced backup analysis features:
    - Compare: Diff between two backups
    - Bisect: Find which backup introduced a change
    - Impact: Predict effects of fixing old bugs
    - Checkpoint: Mark backups as stable
    - Regressions: Find code that was changed then reverted
#>

# ============================================================
# HELPER FUNCTIONS
# ============================================================

function Get-BackupFilePath {
    <#
    .SYNOPSIS
        Gets the full path to a backup ZIP file by number.
    #>
    param(
        [int]$Number,
        [string]$BackupDir
    )

    $files = Get-ChildItem $BackupDir -Filter "*.zip" -File | Where-Object {
        $_.Name -match '_(\d+)_\['
        [int]$matches[1] -eq $Number
    }

    if ($files) {
        return $files[0].FullName
    }
    return $null
}

function Get-FileFromBackup {
    <#
    .SYNOPSIS
        Extracts and reads a file from a backup ZIP.
    .PARAMETER BackupPath
        Path to the ZIP file.
    .PARAMETER RelativePath
        Relative path within the backup (e.g., "source/Note.cpp").
    .OUTPUTS
        File content as string, or $null if not found.
    #>
    param(
        [string]$BackupPath,
        [string]$RelativePath
    )

    if (-not (Test-Path $BackupPath)) {
        return $null
    }

    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        $zip = [System.IO.Compression.ZipFile]::OpenRead($BackupPath)
        try {
            # Normalize path separators
            $searchPath = $RelativePath -replace '\\', '/'

            # Try exact match first
            $entry = $zip.Entries | Where-Object { ($_.FullName -replace '\\', '/') -eq $searchPath } | Select-Object -First 1

            # Try with common prefixes if not found
            if (-not $entry) {
                $entry = $zip.Entries | Where-Object {
                    $name = $_.FullName -replace '\\', '/'
                    $name -eq $searchPath -or
                    $name -eq "source/$searchPath" -or
                    $name -like "*/$searchPath"
                } | Select-Object -First 1
            }

            if ($entry) {
                $stream = $entry.Open()
                $reader = New-Object System.IO.StreamReader($stream)
                $content = $reader.ReadToEnd()
                $reader.Close()
                $stream.Close()
                return $content
            }
        }
        finally {
            $zip.Dispose()
        }
    }
    catch {
        Write-Warning "Error reading from backup: $_"
    }

    return $null
}

function Get-BackupFileList {
    <#
    .SYNOPSIS
        Gets list of files in a backup ZIP.
    #>
    param([string]$BackupPath)

    if (-not (Test-Path $BackupPath)) {
        return @()
    }

    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($BackupPath)
        try {
            $files = $zip.Entries | Where-Object { -not $_.FullName.EndsWith('/') } |
                ForEach-Object { $_.FullName -replace '\\', '/' }
            return $files
        }
        finally {
            $zip.Dispose()
        }
    }
    catch {
        return @()
    }
}

function Get-BackupManifest {
    <#
    .SYNOPSIS
        Reads the manifest from a backup if present.
    #>
    param([string]$BackupPath)

    $manifestContent = Get-FileFromBackup -BackupPath $BackupPath -RelativePath '_backup_manifest.json'
    if ($manifestContent) {
        try {
            return $manifestContent | ConvertFrom-Json
        }
        catch {
            return $null
        }
    }
    return $null
}

# ============================================================
# CHECKPOINT SYSTEM
# ============================================================

function Get-CheckpointPath {
    param([string]$BackupDir)
    return Join-Path $BackupDir 'checkpoints.json'
}

function Get-Checkpoints {
    <#
    .SYNOPSIS
        Gets all checkpoints.
    #>
    param([string]$BackupDir)

    $path = Get-CheckpointPath $BackupDir
    if (Test-Path $path) {
        try {
            return Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        }
        catch {
            return @()
        }
    }
    return @()
}

function Add-Checkpoint {
    <#
    .SYNOPSIS
        Adds a checkpoint for a backup.
    #>
    param(
        [string]$BackupDir,
        [int]$Number,
        [string]$Label,
        [string]$Note = ''
    )

    $path = Get-CheckpointPath $BackupDir
    $checkpoints = @(Get-Checkpoints $BackupDir)

    # Remove existing checkpoint for this number
    $checkpoints = @($checkpoints | Where-Object { $_.number -ne $Number })

    # Add new checkpoint
    $checkpoints += @{
        number = $Number
        label = $Label
        note = $Note
        date = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
    }

    # Sort by number
    $checkpoints = @($checkpoints | Sort-Object { $_.number })

    $checkpoints | ConvertTo-Json -Depth 5 | Set-Content $path -Encoding UTF8
    return $true
}

function Remove-Checkpoint {
    <#
    .SYNOPSIS
        Removes a checkpoint.
    #>
    param(
        [string]$BackupDir,
        [int]$Number
    )

    $path = Get-CheckpointPath $BackupDir
    $checkpoints = @(Get-Checkpoints $BackupDir)
    $checkpoints = @($checkpoints | Where-Object { $_.number -ne $Number })
    $checkpoints | ConvertTo-Json -Depth 5 | Set-Content $path -Encoding UTF8
    return $true
}

function Get-NearestCheckpoint {
    <#
    .SYNOPSIS
        Finds the nearest checkpoint before a given backup number.
    #>
    param(
        [string]$BackupDir,
        [int]$Number
    )

    $checkpoints = @(Get-Checkpoints $BackupDir)
    $nearest = $checkpoints | Where-Object { $_.number -le $Number } |
        Sort-Object { $_.number } -Descending | Select-Object -First 1
    return $nearest
}

# ============================================================
# COMPARE FUNCTION
# ============================================================

function Compare-Backups {
    <#
    .SYNOPSIS
        Compares two backups and shows what changed between them.
    #>
    param(
        [int]$FromNumber,
        [int]$ToNumber,
        [string]$BackupDir,
        [array]$History
    )

    $fromPath = Get-BackupFilePath -Number $FromNumber -BackupDir $BackupDir
    $toPath = Get-BackupFilePath -Number $ToNumber -BackupDir $BackupDir

    if (-not $fromPath) {
        return @{ success = $false; error = "Backup #$FromNumber not found" }
    }
    if (-not $toPath) {
        return @{ success = $false; error = "Backup #$ToNumber not found" }
    }

    # Get file lists
    $fromFiles = @(Get-BackupFileList $fromPath)
    $toFiles = @(Get-BackupFileList $toPath)

    # Filter out manifest
    $fromFiles = $fromFiles | Where-Object { $_ -notlike '*_backup_manifest*' }
    $toFiles = $toFiles | Where-Object { $_ -notlike '*_backup_manifest*' }

    # Find differences
    $added = @($toFiles | Where-Object { $_ -notin $fromFiles })
    $removed = @($fromFiles | Where-Object { $_ -notin $toFiles })
    $common = @($fromFiles | Where-Object { $_ -in $toFiles })

    # Check which common files actually changed
    $modified = @()
    foreach ($file in $common) {
        $fromContent = Get-FileFromBackup -BackupPath $fromPath -RelativePath $file
        $toContent = Get-FileFromBackup -BackupPath $toPath -RelativePath $file

        if ($fromContent -ne $toContent) {
            $modified += $file
        }
    }

    # Get backups between
    $backupsBetween = @($History | Where-Object {
        $_.Number -gt $FromNumber -and $_.Number -le $ToNumber
    } | Sort-Object { $_.Number })

    # Collect descriptions
    $changes = $backupsBetween | ForEach-Object {
        @{
            number = $_.Number
            date = $_.Date
            description = $_.Description
        }
    }

    return @{
        success = $true
        from = $FromNumber
        to = $ToNumber
        backupsBetween = $backupsBetween.Count
        filesAdded = $added.Count
        filesRemoved = $removed.Count
        filesModified = $modified.Count
        added = $added
        removed = $removed
        modified = $modified
        changes = $changes
    }
}

# ============================================================
# BISECT FUNCTION
# ============================================================

function Invoke-Bisect {
    <#
    .SYNOPSIS
        Helps find which backup introduced a change to a file.
    .DESCRIPTION
        Shows the changes to a specific file across a range of backups
        to help identify when a bug was introduced.
    #>
    param(
        [int]$FromNumber,
        [int]$ToNumber,
        [string]$FilePath,
        [string]$BackupDir,
        [array]$History
    )

    # Validate range
    if ($FromNumber -ge $ToNumber) {
        return @{ success = $false; error = "From ($FromNumber) must be less than To ($ToNumber)" }
    }

    # Get backups in range
    $backupsInRange = @($History | Where-Object {
        $_.Number -ge $FromNumber -and $_.Number -le $ToNumber
    } | Sort-Object { $_.Number })

    if ($backupsInRange.Count -lt 2) {
        return @{ success = $false; error = "Need at least 2 backups in range" }
    }

    # Normalize file path
    $searchFile = $FilePath -replace '\\', '/'

    # Analyze each backup
    $timeline = @()
    $previousContent = $null

    foreach ($backup in $backupsInRange) {
        $backupPath = Get-BackupFilePath -Number $backup.Number -BackupDir $BackupDir
        if (-not $backupPath) { continue }

        $content = Get-FileFromBackup -BackupPath $backupPath -RelativePath $searchFile

        $entry = @{
            number = $backup.Number
            date = $backup.Date
            description = $backup.Description
            fileExists = $null -ne $content
            changed = $false
            linesChanged = 0
            changeType = 'unchanged'
        }

        if ($null -eq $content) {
            if ($null -ne $previousContent) {
                $entry.changeType = 'deleted'
                $entry.changed = $true
            } else {
                $entry.changeType = 'not_present'
            }
        }
        elseif ($null -eq $previousContent) {
            $entry.changeType = 'added'
            $entry.changed = $true
            $entry.linesChanged = ($content -split "`n").Count
        }
        elseif ($content -ne $previousContent) {
            $entry.changed = $true
            $entry.changeType = 'modified'

            # Count changed lines (simple diff)
            $oldLines = $previousContent -split "`n"
            $newLines = $content -split "`n"
            $entry.linesChanged = [Math]::Abs($newLines.Count - $oldLines.Count)

            # More accurate count
            $diffCount = 0
            $maxLines = [Math]::Max($oldLines.Count, $newLines.Count)
            for ($i = 0; $i -lt $maxLines; $i++) {
                $old = if ($i -lt $oldLines.Count) { $oldLines[$i] } else { '' }
                $new = if ($i -lt $newLines.Count) { $newLines[$i] } else { '' }
                if ($old -ne $new) { $diffCount++ }
            }
            $entry.linesChanged = $diffCount
        }

        $timeline += $entry
        $previousContent = $content
    }

    # Find significant changes
    $significantChanges = @($timeline | Where-Object { $_.changed })

    # Suggest where to look
    $suggestion = ""
    if ($significantChanges.Count -eq 0) {
        $suggestion = "File unchanged in this range"
    }
    elseif ($significantChanges.Count -eq 1) {
        $suggestion = "Change introduced in backup #$($significantChanges[0].number)"
    }
    else {
        $largest = $significantChanges | Sort-Object { $_.linesChanged } -Descending | Select-Object -First 1
        $suggestion = "Most significant change in backup #$($largest.number) ($($largest.linesChanged) lines)"
    }

    return @{
        success = $true
        file = $searchFile
        range = @{ from = $FromNumber; to = $ToNumber }
        backupsChecked = $backupsInRange.Count
        changesFound = $significantChanges.Count
        suggestion = $suggestion
        timeline = $timeline
    }
}

# ============================================================
# IMPACT ANALYSIS
# ============================================================

function Get-ChangeImpact {
    <#
    .SYNOPSIS
        Analyzes the impact of a change on subsequent backups.
    .DESCRIPTION
        If you fix a bug in backup X, this shows what changed in
        X+1, X+2, etc. that might be affected.
    #>
    param(
        [int]$BackupNumber,
        [string]$FilePath,
        [string]$BackupDir,
        [array]$History,
        [int]$LookAhead = 5
    )

    $searchFile = $FilePath -replace '\\', '/'

    # Get the base backup
    $basePath = Get-BackupFilePath -Number $BackupNumber -BackupDir $BackupDir
    if (-not $basePath) {
        return @{ success = $false; error = "Backup #$BackupNumber not found" }
    }

    $baseContent = Get-FileFromBackup -BackupPath $basePath -RelativePath $searchFile
    if (-not $baseContent) {
        return @{ success = $false; error = "File '$searchFile' not found in backup #$BackupNumber" }
    }

    # Get subsequent backups
    $subsequentBackups = @($History | Where-Object {
        $_.Number -gt $BackupNumber
    } | Sort-Object { $_.Number } | Select-Object -First $LookAhead)

    if ($subsequentBackups.Count -eq 0) {
        return @{
            success = $true
            backupNumber = $BackupNumber
            file = $searchFile
            message = "No subsequent backups found"
            impacts = @()
        }
    }

    # Analyze impact on each subsequent backup
    $impacts = @()
    $previousContent = $baseContent

    foreach ($backup in $subsequentBackups) {
        $backupPath = Get-BackupFilePath -Number $backup.Number -BackupDir $BackupDir
        if (-not $backupPath) { continue }

        $content = Get-FileFromBackup -BackupPath $backupPath -RelativePath $searchFile

        $impact = @{
            number = $backup.Number
            date = $backup.Date
            description = $backup.Description
            impactLevel = 'none'
            reason = ''
            warning = ''
        }

        if ($null -eq $content) {
            $impact.impactLevel = 'high'
            $impact.reason = 'File was deleted'
            $impact.warning = "Fix in #$BackupNumber won't matter - file deleted in #$($backup.Number)"
        }
        elseif ($content -ne $previousContent) {
            # File was modified - check what changed
            $oldLines = @($previousContent -split "`n")
            $newLines = @($content -split "`n")

            $changedLines = 0
            $maxLines = [Math]::Max($oldLines.Count, $newLines.Count)
            for ($i = 0; $i -lt $maxLines; $i++) {
                $old = if ($i -lt $oldLines.Count) { $oldLines[$i] } else { '' }
                $new = if ($i -lt $newLines.Count) { $newLines[$i] } else { '' }
                if ($old -ne $new) { $changedLines++ }
            }

            if ($changedLines -gt 50) {
                $impact.impactLevel = 'high'
                $impact.reason = "Major changes ($changedLines lines)"
                $impact.warning = "Fix in #$BackupNumber may conflict with changes in #$($backup.Number)"
            }
            elseif ($changedLines -gt 10) {
                $impact.impactLevel = 'medium'
                $impact.reason = "Moderate changes ($changedLines lines)"
                $impact.warning = "Review changes in #$($backup.Number) after fixing"
            }
            else {
                $impact.impactLevel = 'low'
                $impact.reason = "Minor changes ($changedLines lines)"
            }
        }
        else {
            $impact.reason = 'No changes to this file'
        }

        $impacts += $impact
        if ($content) { $previousContent = $content }
    }

    # Overall assessment
    $highImpacts = @($impacts | Where-Object { $_.impactLevel -eq 'high' })
    $mediumImpacts = @($impacts | Where-Object { $_.impactLevel -eq 'medium' })

    $recommendation = ""
    if ($highImpacts.Count -gt 0) {
        $recommendation = "HIGH RISK: Fix in #$BackupNumber will likely cause issues in backups: $($highImpacts.number -join ', '). Consider fixing from latest backup instead."
    }
    elseif ($mediumImpacts.Count -gt 0) {
        $recommendation = "MEDIUM RISK: Review changes in backups $($mediumImpacts.number -join ', ') after applying fix."
    }
    else {
        $recommendation = "LOW RISK: File has minimal changes in subsequent backups. Fix should be safe."
    }

    return @{
        success = $true
        backupNumber = $BackupNumber
        file = $searchFile
        lookAhead = $LookAhead
        recommendation = $recommendation
        cascadeRisk = if ($highImpacts.Count -gt 0) { 'high' } elseif ($mediumImpacts.Count -gt 0) { 'medium' } else { 'low' }
        impacts = $impacts
    }
}

# ============================================================
# REGRESSION DETECTION
# ============================================================

function Find-Regressions {
    <#
    .SYNOPSIS
        Finds code that was changed and then reverted.
    .DESCRIPTION
        Detects when a line/block was modified and later changed back
        to something similar to the original.
    #>
    param(
        [string]$BackupDir,
        [array]$History,
        [int]$LastN = 10
    )

    # Get recent backups
    $recentBackups = @($History | Sort-Object { $_.Number } -Descending | Select-Object -First $LastN)

    if ($recentBackups.Count -lt 3) {
        return @{
            success = $true
            message = "Need at least 3 backups for regression detection"
            regressions = @()
        }
    }

    $regressions = @()

    # Get file list from most recent backup
    $latestPath = Get-BackupFilePath -Number $recentBackups[0].Number -BackupDir $BackupDir
    $files = Get-BackupFileList $latestPath | Where-Object {
        $_ -notlike '*_backup_manifest*' -and
        $_ -match '\.(cpp|hpp|c|h|js|ts|py|rs|java)$'
    }

    foreach ($file in $files) {
        # Get content from each backup
        $versions = @()
        foreach ($backup in ($recentBackups | Sort-Object { $_.Number })) {
            $backupPath = Get-BackupFilePath -Number $backup.Number -BackupDir $BackupDir
            $content = Get-FileFromBackup -BackupPath $backupPath -RelativePath $file

            if ($content) {
                $versions += @{
                    number = $backup.Number
                    content = $content
                    hash = [System.BitConverter]::ToString(
                        [System.Security.Cryptography.SHA256]::Create().ComputeHash(
                            [System.Text.Encoding]::UTF8.GetBytes($content)
                        )
                    ).Replace('-', '').Substring(0, 16)
                }
            }
        }

        if ($versions.Count -lt 3) { continue }

        # Look for A -> B -> A pattern (same hash at start and end, different in middle)
        for ($i = 0; $i -lt $versions.Count - 2; $i++) {
            $a = $versions[$i]
            $b = $versions[$i + 1]
            $c = $versions[$i + 2]

            # Check if content reverted (A != B and A == C, or very similar)
            if ($a.hash -ne $b.hash -and $a.hash -eq $c.hash) {
                $regressions += @{
                    file = $file
                    pattern = 'exact_revert'
                    original = $a.number
                    changed = $b.number
                    reverted = $c.number
                    note = "Changed in #$($b.number), reverted to original in #$($c.number)"
                }
            }
        }
    }

    return @{
        success = $true
        backupsChecked = $recentBackups.Count
        filesChecked = $files.Count
        regressionsFound = $regressions.Count
        regressions = $regressions
    }
}

# Note: Functions are available when dot-sourced (. .\BackupIntel.ps1)
