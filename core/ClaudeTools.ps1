#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Claude Integration Module

.DESCRIPTION
    Tools specifically designed for Claude Code integration.
    Provides context, suggestions, and insights optimized for AI assistance.

.NOTES
    Primary user: Claude (AI)
    Output: JSON-optimized for parsing
    Goal: Give Claude maximum context with minimum tokens
#>

# ============================================================
# CONTEXT - Everything Claude needs about a file
# ============================================================

function Get-FileContext {
    <#
    .SYNOPSIS
        Gets comprehensive context about a file for Claude.
    .DESCRIPTION
        Collects all relevant information about a file:
        - Dependencies (includes, imports)
        - Reverse dependencies (who uses this file)
        - Recent changes across backups
        - Open warnings from analysis
        - Co-changed files (often modified together)
        - Related checkpoints
    #>
    param(
        [string]$FilePath,
        [string]$ProjectRoot,
        [string]$BackupDir,
        [array]$History,
        [string]$Language = 'cpp',
        [int]$HistoryDepth = 10
    )

    $result = @{
        file = $FilePath
        exists = $false
        dependencies = @{
            includes = @()
            includedBy = @()
        }
        history = @()
        warnings = @()
        coChangedWith = @()
        relatedCheckpoints = @()
        stats = @{}
        suggestions = @()
    }

    # Normalize path
    $relPath = $FilePath -replace '\\', '/'
    $fullPath = Join-Path $ProjectRoot ($relPath -replace '/', '\')

    if (-not (Test-Path $fullPath)) {
        $result.error = "File not found"
        return $result
    }

    $result.exists = $true
    $content = Get-Content $fullPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue

    # File stats
    $fileInfo = Get-Item $fullPath
    $lines = if ($content) { ($content -split "`n").Count } else { 0 }
    $result.stats = @{
        size = $fileInfo.Length
        lines = $lines
        lastModified = $fileInfo.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
        extension = $fileInfo.Extension
    }

    # --------------------------------------------------------
    # DEPENDENCIES (C/C++ focused, extensible)
    # --------------------------------------------------------
    if ($content -and $Language -in @('cpp', 'c')) {
        # Find #include statements
        $includes = [regex]::Matches($content, '#include\s*[<"]([^>"]+)[>"]')
        $result.dependencies.includes = @($includes | ForEach-Object { $_.Groups[1].Value })

        # Find who includes this file (search in project)
        $fileName = Split-Path $relPath -Leaf
        $includers = @()
        Get-ChildItem $ProjectRoot -Recurse -Include "*.cpp","*.hpp","*.c","*.h" -ErrorAction SilentlyContinue | ForEach-Object {
            $fileContent = Get-Content $_.FullName -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($fileContent -match "#include\s*[<""].*$([regex]::Escape($fileName))[>""]") {
                $rel = $_.FullName.Substring($ProjectRoot.Length + 1) -replace '\\', '/'
                $includers += $rel
            }
        }
        $result.dependencies.includedBy = $includers | Select-Object -First 20
    }

    # --------------------------------------------------------
    # HISTORY - Changes across backups
    # --------------------------------------------------------
    $recentBackups = @($History | Sort-Object { $_.Number } -Descending | Select-Object -First $HistoryDepth)

    foreach ($backup in $recentBackups) {
        # Check if file was in ChangedFiles
        $wasChanged = $false
        $changeInfo = ""

        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -like "*$relPath*" -or $cfStr -like "*$fileName*") {
                    $wasChanged = $true
                    if ($cfStr -match '\(([^)]+)\)') {
                        $changeInfo = $matches[1]
                    }
                    break
                }
            }
        }

        if ($wasChanged) {
            $result.history += @{
                backup = $backup.Number
                date = $backup.Date
                description = $backup.Description
                info = $changeInfo
            }
        }
    }

    # --------------------------------------------------------
    # CO-CHANGED FILES - Files often modified together
    # --------------------------------------------------------
    $coChangeCount = @{}
    foreach ($backup in $recentBackups) {
        $changedInBackup = @()
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match '(NEW|CHANGED|DELETED):\s+(.+?)(?:\s+\(|$)') {
                    $changedInBackup += $matches[2]
                }
            }
        }

        # If our file was changed, count co-changes
        $ourFileChanged = $changedInBackup | Where-Object { $_ -like "*$fileName*" -or $_ -eq $relPath }
        if ($ourFileChanged) {
            foreach ($other in $changedInBackup) {
                if ($other -ne $relPath -and $other -notlike "*$fileName*") {
                    $otherClean = $other -replace '\\', '/'
                    if (-not $coChangeCount.ContainsKey($otherClean)) {
                        $coChangeCount[$otherClean] = 0
                    }
                    $coChangeCount[$otherClean]++
                }
            }
        }
    }

    # Sort by frequency
    $result.coChangedWith = @($coChangeCount.GetEnumerator() |
        Sort-Object { $_.Value } -Descending |
        Select-Object -First 5 |
        ForEach-Object { @{ file = $_.Key; count = $_.Value } })

    # --------------------------------------------------------
    # CHECKPOINTS related to this file
    # --------------------------------------------------------
    $checkpointPath = Join-Path $BackupDir 'checkpoints.json'
    if (Test-Path $checkpointPath) {
        $checkpoints = Get-Content $checkpointPath -Raw | ConvertFrom-Json
        foreach ($cp in $checkpoints) {
            # Check if file was changed around this checkpoint
            $nearbyChanges = $result.history | Where-Object {
                [Math]::Abs($_.backup - $cp.number) -le 3
            }
            if ($nearbyChanges) {
                $result.relatedCheckpoints += @{
                    backup = $cp.number
                    label = $cp.label
                    date = $cp.date
                }
            }
        }
    }

    # --------------------------------------------------------
    # SUGGESTIONS based on context
    # --------------------------------------------------------
    # Hotspot detection
    if ($result.history.Count -ge 5) {
        $result.suggestions += @{
            type = 'hotspot'
            message = "This file was changed $($result.history.Count) times in the last $HistoryDepth backups"
            severity = 'info'
        }
    }

    # Header without source
    if ($relPath -match '\.hpp$|\.h$') {
        $sourcePath = $relPath -replace '\.hpp$', '.cpp' -replace '\.h$', '.c'
        $sourceExists = Test-Path (Join-Path $ProjectRoot ($sourcePath -replace '/', '\'))
        if (-not $sourceExists) {
            $result.suggestions += @{
                type = 'missing_source'
                message = "Header file without corresponding source file"
                severity = 'info'
            }
        }
    }

    # Large file warning
    if ($lines -gt 1000) {
        $result.suggestions += @{
            type = 'large_file'
            message = "Large file ($lines lines) - consider splitting"
            severity = 'info'
        }
    }

    return $result
}

# ============================================================
# SUGGEST - Proactive problem detection
# ============================================================

function Get-Suggestions {
    <#
    .SYNOPSIS
        Generates suggestions and potential problems.
    .DESCRIPTION
        Analyzes the project state and suggests:
        - Hotspots (frequently changed files)
        - Incomplete changes (header without source update)
        - Missing descriptions
        - Potential conflicts
        - Review recommendations
    #>
    param(
        [string]$ProjectRoot,
        [string]$BackupDir,
        [string]$DataDir,
        [array]$History,
        [int]$AnalyzeBackups = 10
    )

    $suggestions = @()

    $recentBackups = @($History | Sort-Object { $_.Number } -Descending | Select-Object -First $AnalyzeBackups)

    # --------------------------------------------------------
    # HOTSPOT DETECTION
    # --------------------------------------------------------
    $changeCount = @{}
    foreach ($backup in $recentBackups) {
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match '(NEW|CHANGED):\s+(.+?)(?:\s+\(|$)') {
                    $file = $matches[2] -replace '\\', '/'
                    if (-not $changeCount.ContainsKey($file)) {
                        $changeCount[$file] = 0
                    }
                    $changeCount[$file]++
                }
            }
        }
    }

    $hotspots = $changeCount.GetEnumerator() |
        Where-Object { $_.Value -ge 3 } |
        Sort-Object { $_.Value } -Descending |
        Select-Object -First 10

    foreach ($hotspot in $hotspots) {
        $suggestions += @{
            priority = 'medium'
            type = 'hotspot'
            file = $hotspot.Key
            message = "Changed $($hotspot.Value) times in last $AnalyzeBackups backups"
            action = "Consider reviewing for stability"
        }
    }

    # --------------------------------------------------------
    # MISSING DESCRIPTIONS
    # --------------------------------------------------------
    $noDescription = $recentBackups | Where-Object {
        -not $_.Description -or $_.Description.Trim() -eq ''
    }

    foreach ($backup in $noDescription) {
        $suggestions += @{
            priority = 'low'
            type = 'missing_description'
            backup = $backup.Number
            message = "Backup #$($backup.Number) has no description"
            action = "Use: hug annotate $($backup.Number) ""description"""
        }
    }

    # --------------------------------------------------------
    # HEADER/SOURCE MISMATCH
    # --------------------------------------------------------
    $headerChanges = @{}
    $sourceChanges = @{}

    foreach ($backup in $recentBackups) {
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match 'CHANGED:\s+(.+\.hpp)') {
                    $headerChanges[$matches[1]] = $backup.Number
                }
                if ($cfStr -match 'CHANGED:\s+(.+\.cpp)') {
                    $sourceChanges[$matches[1]] = $backup.Number
                }
            }
        }
    }

    foreach ($header in $headerChanges.Keys) {
        $expectedSource = $header -replace '\.hpp$', '.cpp'
        if ($headerChanges[$header] -and -not $sourceChanges[$expectedSource]) {
            $suggestions += @{
                priority = 'medium'
                type = 'header_source_mismatch'
                file = $header
                message = "Header changed in #$($headerChanges[$header]) but $expectedSource not updated"
                action = "Check if source file needs updates"
            }
        }
    }

    # --------------------------------------------------------
    # PENDING CHANGES WARNING
    # --------------------------------------------------------
    $changesFile = Join-Path $DataDir 'changes.log'
    if (Test-Path $changesFile) {
        $pendingCount = (Get-Content $changesFile | Where-Object { $_ -match '\S' }).Count
        if ($pendingCount -gt 20) {
            $suggestions += @{
                priority = 'high'
                type = 'many_pending_changes'
                count = $pendingCount
                message = "$pendingCount pending changes - consider creating a backup"
                action = "hug backup ""description"""
            }
        }
    }

    # --------------------------------------------------------
    # NO RECENT CHECKPOINT
    # --------------------------------------------------------
    $checkpointPath = Join-Path $BackupDir 'checkpoints.json'
    $lastCheckpoint = $null
    if (Test-Path $checkpointPath) {
        $checkpoints = Get-Content $checkpointPath -Raw | ConvertFrom-Json
        $lastCheckpoint = $checkpoints | Sort-Object { $_.number } -Descending | Select-Object -First 1
    }

    $latestBackup = $recentBackups | Select-Object -First 1
    if ($latestBackup) {
        $backupsSinceCheckpoint = if ($lastCheckpoint) {
            $latestBackup.Number - $lastCheckpoint.number
        } else {
            $latestBackup.Number
        }

        if ($backupsSinceCheckpoint -gt 20) {
            $suggestions += @{
                priority = 'medium'
                type = 'no_recent_checkpoint'
                backupsSince = $backupsSinceCheckpoint
                message = "$backupsSinceCheckpoint backups since last checkpoint"
                action = "Consider: hug checkpoint $($latestBackup.Number) ""Stable point"""
            }
        }
    }

    # Sort by priority
    $priorityOrder = @{ 'high' = 1; 'medium' = 2; 'low' = 3 }
    $suggestions = $suggestions | Sort-Object { $priorityOrder[$_.priority] }

    return @{
        success = $true
        count = $suggestions.Count
        suggestions = $suggestions
    }
}

# ============================================================
# HOTSPOTS - Frequently changed files
# ============================================================

function Get-Hotspots {
    <#
    .SYNOPSIS
        Identifies frequently changed files (potential problem areas).
    #>
    param(
        [array]$History,
        [int]$AnalyzeBackups = 20,
        [int]$Threshold = 3
    )

    $recentBackups = @($History | Sort-Object { $_.Number } -Descending | Select-Object -First $AnalyzeBackups)

    $changeCount = @{}
    $lastChange = @{}

    foreach ($backup in $recentBackups) {
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match '(NEW|CHANGED):\s+(.+?)(?:\s+\(|$)') {
                    $file = $matches[2] -replace '\\', '/'
                    if (-not $changeCount.ContainsKey($file)) {
                        $changeCount[$file] = 0
                        $lastChange[$file] = $backup.Number
                    }
                    $changeCount[$file]++
                }
            }
        }
    }

    $hotspots = @($changeCount.GetEnumerator() |
        Where-Object { $_.Value -ge $Threshold } |
        Sort-Object { $_.Value } -Descending |
        ForEach-Object {
            @{
                file = $_.Key
                changeCount = $_.Value
                lastChanged = $lastChange[$_.Key]
                frequency = [math]::Round($_.Value / $AnalyzeBackups * 100, 1)
            }
        })

    return @{
        success = $true
        analyzed = $AnalyzeBackups
        threshold = $Threshold
        count = $hotspots.Count
        hotspots = $hotspots
    }
}

# ============================================================
# HISTORY - Complete history of a file
# ============================================================

function Get-FileHistory {
    <#
    .SYNOPSIS
        Gets the complete change history of a file.
    #>
    param(
        [string]$FilePath,
        [string]$BackupDir,
        [array]$History,
        [int]$Limit = 50
    )

    $fileName = Split-Path $FilePath -Leaf
    $relPath = $FilePath -replace '\\', '/'

    $fileHistory = @()

    foreach ($backup in ($History | Sort-Object { $_.Number } -Descending)) {
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }

                if ($cfStr -like "*$relPath*" -or $cfStr -like "*$fileName*") {
                    $action = 'unknown'
                    $info = ''

                    if ($cfStr -match '(NEW|CHANGED|DELETED)') {
                        $action = $matches[1].ToLower()
                    }
                    if ($cfStr -match '\(([^)]+)\)') {
                        $info = $matches[1]
                    }

                    $fileHistory += @{
                        backup = $backup.Number
                        date = $backup.Date
                        action = $action
                        info = $info
                        backupDescription = $backup.Description
                    }
                    break
                }
            }
        }

        if ($fileHistory.Count -ge $Limit) { break }
    }

    return @{
        success = $true
        file = $relPath
        count = $fileHistory.Count
        history = $fileHistory
        firstSeen = if ($fileHistory.Count -gt 0) { ($fileHistory | Select-Object -Last 1).backup } else { $null }
        lastChanged = if ($fileHistory.Count -gt 0) { ($fileHistory | Select-Object -First 1).backup } else { $null }
    }
}

# ============================================================
# SUMMARY - Session/project summary
# ============================================================

function Get-ProjectSummary {
    <#
    .SYNOPSIS
        Gets a summary of the project state.
    #>
    param(
        [string]$ProjectRoot,
        [string]$BackupDir,
        [string]$DataDir,
        [array]$History,
        $Config  # PSCustomObject from JSON
    )

    # Pending changes
    $changesFile = Join-Path $DataDir 'changes.log'
    $pendingChanges = 0
    if (Test-Path $changesFile) {
        $pendingChanges = (Get-Content $changesFile | Where-Object { $_ -match '\S' }).Count
    }

    # Watcher status
    $pidFile = Join-Path $DataDir 'watcher.pid'
    $watcherRunning = $false
    if (Test-Path $pidFile) {
        $watcherPid = Get-Content $pidFile -Raw
        if ($watcherPid) {
            $proc = Get-Process -Id $watcherPid.Trim() -ErrorAction SilentlyContinue
            $watcherRunning = $null -ne $proc
        }
    }

    # Recent activity
    $today = Get-Date -Format 'yyyy-MM-dd'
    $todayBackups = @($History | Where-Object { $_.Date -like "$today*" })

    # Checkpoints
    $checkpointPath = Join-Path $BackupDir 'checkpoints.json'
    $checkpoints = @()
    if (Test-Path $checkpointPath) {
        $checkpoints = @(Get-Content $checkpointPath -Raw | ConvertFrom-Json)
    }

    # Last backup
    $lastBackup = $History | Sort-Object { $_.Number } -Descending | Select-Object -First 1

    # Calculate health score (simple heuristic)
    $health = 100
    if ($pendingChanges -gt 50) { $health -= 20 }
    elseif ($pendingChanges -gt 20) { $health -= 10 }
    if (-not $watcherRunning) { $health -= 10 }
    if ($checkpoints.Count -eq 0) { $health -= 10 }
    if ($lastBackup) {
        $lastBackupAge = (Get-Date) - [datetime]::ParseExact($lastBackup.Date, 'yyyy-MM-dd HH:mm:ss', $null)
        if ($lastBackupAge.TotalHours -gt 24) { $health -= 15 }
        elseif ($lastBackupAge.TotalHours -gt 4) { $health -= 5 }
    }

    $healthStatus = if ($health -ge 80) { 'good' } elseif ($health -ge 60) { 'fair' } else { 'needs_attention' }

    return @{
        success = $true
        project = $Config.project.name
        language = $Config.project.language
        status = @{
            watcherRunning = $watcherRunning
            pendingChanges = $pendingChanges
            totalBackups = $History.Count
            checkpoints = $checkpoints.Count
            health = $health
            healthStatus = $healthStatus
        }
        today = @{
            backupsCreated = $todayBackups.Count
            descriptions = @($todayBackups | ForEach-Object { $_.Description } | Where-Object { $_ })
        }
        lastBackup = if ($lastBackup) {
            @{
                number = $lastBackup.Number
                date = $lastBackup.Date
                description = $lastBackup.Description
            }
        } else { $null }
        lastCheckpoint = if ($checkpoints.Count -gt 0) {
            $checkpoints | Sort-Object { $_.number } -Descending | Select-Object -First 1
        } else { $null }
        recommendations = @(
            if (-not $watcherRunning) { "Start watcher: hug start" }
            if ($pendingChanges -gt 20) { "Create backup: hug backup ""description""" }
            if ($checkpoints.Count -eq 0) { "Create checkpoint: hug checkpoint <number> ""label""" }
        ) | Where-Object { $_ }
    }
}

# ============================================================
# RELATED - Find related files
# ============================================================

function Get-RelatedFiles {
    <#
    .SYNOPSIS
        Finds files related to a given file.
    #>
    param(
        [string]$FilePath,
        [string]$ProjectRoot,
        [array]$History,
        [int]$AnalyzeBackups = 20
    )

    $fileName = Split-Path $FilePath -Leaf
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($fileName)
    $relPath = $FilePath -replace '\\', '/'

    $related = @{
        sameBaseName = @()
        coChanged = @()
        includes = @()
        includedBy = @()
    }

    # Same base name (e.g., Note.cpp, Note.hpp, Note.h)
    Get-ChildItem $ProjectRoot -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -eq $baseName -and $_.Name -ne $fileName } |
        ForEach-Object {
            $rel = $_.FullName.Substring($ProjectRoot.Length + 1) -replace '\\', '/'
            $related.sameBaseName += $rel
        }

    # Co-changed files
    $recentBackups = @($History | Sort-Object { $_.Number } -Descending | Select-Object -First $AnalyzeBackups)
    $coChangeCount = @{}

    foreach ($backup in $recentBackups) {
        $changedInBackup = @()
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match '(NEW|CHANGED|DELETED):\s+(.+?)(?:\s+\(|$)') {
                    $changedInBackup += $matches[2] -replace '\\', '/'
                }
            }
        }

        $ourFileChanged = $changedInBackup | Where-Object { $_ -like "*$fileName*" -or $_ -eq $relPath }
        if ($ourFileChanged) {
            foreach ($other in $changedInBackup) {
                if ($other -ne $relPath -and $other -notlike "*$fileName*") {
                    if (-not $coChangeCount.ContainsKey($other)) {
                        $coChangeCount[$other] = 0
                    }
                    $coChangeCount[$other]++
                }
            }
        }
    }

    $related.coChanged = @($coChangeCount.GetEnumerator() |
        Sort-Object { $_.Value } -Descending |
        Select-Object -First 10 |
        ForEach-Object { @{ file = $_.Key; count = $_.Value } })

    # Include analysis
    $fullPath = Join-Path $ProjectRoot ($relPath -replace '/', '\')
    if (Test-Path $fullPath) {
        $content = Get-Content $fullPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if ($content) {
            $includes = [regex]::Matches($content, '#include\s*[<"]([^>"]+)[>"]')
            $related.includes = @($includes | ForEach-Object { $_.Groups[1].Value })
        }
    }

    return @{
        success = $true
        file = $relPath
        related = $related
    }
}

# ============================================================
# SEARCH - Search in backup history
# ============================================================

function Search-BackupHistory {
    <#
    .SYNOPSIS
        Searches for a pattern across backup history.
    #>
    param(
        [string]$Pattern,
        [string]$BackupDir,
        [array]$History,
        [int]$Limit = 20
    )

    $results = @()

    foreach ($backup in ($History | Sort-Object { $_.Number } -Descending)) {
        # Search in description
        if ($backup.Description -match $Pattern) {
            $results += @{
                type = 'description'
                backup = $backup.Number
                date = $backup.Date
                match = $backup.Description
            }
        }

        # Search in changed files
        if ($backup.ChangedFiles) {
            foreach ($cf in $backup.ChangedFiles) {
                $cfStr = if ($cf -is [string]) { $cf } elseif ($cf.value) { $cf.value } else { "$cf" }
                if ($cfStr -match $Pattern) {
                    $results += @{
                        type = 'file_change'
                        backup = $backup.Number
                        date = $backup.Date
                        match = $cfStr
                    }
                }
            }
        }

        if ($results.Count -ge $Limit) { break }
    }

    return @{
        success = $true
        pattern = $Pattern
        count = $results.Count
        results = $results
    }
}

# ============================================================
# ANNOTATE - Add notes to backups
# ============================================================

function Add-BackupAnnotation {
    <#
    .SYNOPSIS
        Adds annotation to a backup in history.
    #>
    param(
        [int]$Number,
        [string]$Note,
        [string]$HistoryPath
    )

    if (-not (Test-Path $HistoryPath)) {
        return @{ success = $false; error = "History file not found" }
    }

    $history = Get-Content $HistoryPath -Raw | ConvertFrom-Json
    $found = $false

    for ($i = 0; $i -lt $history.Count; $i++) {
        if ($history[$i].Number -eq $Number) {
            if (-not $history[$i].Description -or $history[$i].Description -eq '') {
                $history[$i].Description = $Note
            } else {
                $history[$i].Description = "$($history[$i].Description) | $Note"
            }
            $found = $true
            break
        }
    }

    if (-not $found) {
        return @{ success = $false; error = "Backup #$Number not found" }
    }

    $history | ConvertTo-Json -Depth 10 | Set-Content $HistoryPath -Encoding UTF8

    return @{ success = $true; message = "Annotation added to backup #$Number" }
}

# Note: Functions are available when dot-sourced (. .\ClaudeTools.ps1)
