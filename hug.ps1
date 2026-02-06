#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Modular Backup & Documentation System

.DESCRIPTION
    Portable backup system with diff tracking, versioning and restore.
    Optimized for Claude Code AND users.

.PARAMETER Command
    Main command: start, stop, status, backup, restore, list, log, help

.PARAMETER Args
    Additional arguments depending on command

.PARAMETER json
    JSON output (for Claude Code)

.EXAMPLE
    hug backup "Feature implemented"
    hug backup "Fix" -json
    hug restore 42
    hug status
    hug-help
#>

[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$Command,

    [Parameter(Position = 1, ValueFromRemainingArguments)]
    [string[]]$Args,

    [switch]$json,
    [switch]$v,
    [switch]$help,
    [switch]$h
)

# ============================================================
# INIT
# ============================================================

$ErrorActionPreference = 'Stop'
$HugRoot = $PSScriptRoot
$ConfigPath = Join-Path $HugRoot 'config\hug.config.json'

# ============================================================
# HELPER FUNCTIONS
# ============================================================

function Write-HugOutput {
    param(
        [string]$Message,
        [string]$Type = 'info',  # info, success, warn, error
        [switch]$NoNewline
    )

    if ($script:JsonMode) { return }

    $colors = @{
        'info'    = 'White'
        'success' = 'Green'
        'warn'    = 'Yellow'
        'error'   = 'Red'
        'header'  = 'Cyan'
        'dim'     = 'DarkGray'
    }

    $params = @{ ForegroundColor = $colors[$Type] }
    if ($NoNewline) { $params['NoNewline'] = $true }

    Write-Host $Message @params
}

function Get-HugConfig {
    if (-not (Test-Path $ConfigPath)) {
        throw "Config not found: $ConfigPath"
    }
    return Get-Content $ConfigPath -Raw | ConvertFrom-Json
}

function Get-ProjectRoot {
    param($Config)
    $rel = $Config.project.root
    return (Resolve-Path (Join-Path $HugRoot $rel)).Path
}

function Get-BackupDestination {
    param($Config)
    $rel = $Config.backup.destination
    $dest = Join-Path $HugRoot $rel
    if (-not (Test-Path $dest)) {
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
    }
    return (Resolve-Path $dest).Path
}

function Get-NextBackupNumber {
    param($BackupDir, $Prefix)

    $max = 0
    Get-ChildItem -Path $BackupDir -Filter "${Prefix}_*.zip" -File -ErrorAction SilentlyContinue | ForEach-Object {
        if ($_.BaseName -match "^${Prefix}_(\d+)") {
            $n = [int]$matches[1]
            if ($n -gt $max) { $max = $n }
        }
    }
    return $max + 1
}

function Get-HistoryPath {
    param($BackupDir)
    return Join-Path $BackupDir 'backup_history.json'
}

function Get-History {
    param($HistoryPath)

    $history = @()
    if (Test-Path $HistoryPath) {
        try {
            $content = Get-Content $HistoryPath -Raw -Encoding UTF8
            if ($content -and $content.Trim()) {
                $parsed = $content | ConvertFrom-Json
                if ($parsed -is [array]) {
                    $history = $parsed
                } else {
                    $history = @($parsed)
                }
            }
        } catch {
            # Restart history
        }
    }
    return $history
}

function Save-History {
    param($HistoryPath, $History)

    $jsonOutput = $History | ConvertTo-Json -Depth 5
    if ($History.Count -eq 1) {
        $jsonOutput = "[$jsonOutput]"
    }
    [System.IO.File]::WriteAllText($HistoryPath, $jsonOutput, [System.Text.Encoding]::UTF8)
}

# ============================================================
# COMMANDS
# ============================================================

function Show-Help {
    $helpText = @"

  Horch&Guck V1 - Backup & Documentation System
  ================================================

  USAGE:
    hug <command> [options]

  COMMANDS:

    BACKUP & RESTORE:
      backup "Text"           Create backup with description
      restore                 Interactive restore
      restore <nr>            Restore backup #nr
      restore -preview <nr>   Preview without changes
      list                    List all backups
      list -last <n>          Last n backups

    MONITORING:
      start                   Start watcher in background
      stop                    Stop watcher
      status                  Show current status

    CHANGES & DIFFS:
      log                     Show pending changes
      log -diffs              With detailed diffs
      log -clear              Clear changes log
      log -file "*.cpp"       Filter by file pattern
      log -since 2h           Changes in last 2h/30m/1d
      log -group              Group by session
      diff <file>             Show diff for single file
      diff <file> -context 5  With N context lines
      diff <file> -stats      Show +/- statistics

    SEMANTIC ANALYSIS:
      analyze <file>          Analyze single file for patterns
      analyze -all            Analyze all pending changes

    BACKUP INTELLIGENCE:
      compare <from> <to>     Compare two backups
      bisect <from> <to> <f>  Find which backup changed file
      impact <nr> <file>      Analyze impact on subsequent backups
      checkpoint <nr> "label" Mark backup as stable
      checkpoint list         List all checkpoints
      regressions             Find code that was changed then reverted

    CLAUDE INTEGRATION:
      context <file>          Everything Claude needs about a file
      suggest                 Proactive problem detection
      hotspots                Frequently changed files
      history <file>          Complete file change history
      summary                 Project health and status
      related <file>          Find related files
      search <pattern>        Search patterns in backup history
      annotate <nr> "note"    Add notes to backups

    REPORTS & ARCHIVE:
      report                  Summary of last 7 days
      report -days 30         Last N days
      archive                 Show what would be archived
      archive -force          Actually delete old backups

    SETUP:
      init                    Interactive setup wizard
      init -Language <id>     Specify language (cpp, python, ...)
      config                  Show configuration

    OPTIONS:
      -json                   JSON output (for Claude Code)
      -help, -h               This help

  EXAMPLES:
    hug start                           # Start session
    hug backup "Feature X implemented"  # Save progress
    hug context source/Note.cpp         # Get file context
    hug suggest -json                   # Get suggestions
    hug hotspots                        # Find problem areas
    hug compare 140 150                 # Compare two backups
    hug stop                            # End session

"@
    Write-Host $helpText
}

function Invoke-Backup {
    param(
        [string]$Description = '',
        [switch]$Auto
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $prefix = $config.backup.prefix

    # Backup number
    $num = Get-NextBackupNumber $backupDir $prefix
    $numStr = $num.ToString('D3')

    # Filename
    $datePart = Get-Date -Format 'yyyy-MM-dd'
    $timePart = Get-Date -Format 'HH-mm'
    $zipName = "${prefix}_${numStr}_[${datePart}]-[${timePart}].zip"
    $zipPath = Join-Path $backupDir $zipName
    $zipTmp = "$zipPath.tmp"

    Write-HugOutput "=== Backup #$num ===" -Type header
    if ($Description) {
        Write-HugOutput "Description: $Description" -Type dim
    }

    # Read changes
    $changesFile = Join-Path $HugRoot 'data\changes.log'
    $changedFiles = @()
    if (Test-Path $changesFile) {
        $changedFiles = @(Get-Content $changesFile -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' })
    }

    if ($changedFiles.Count -gt 0) {
        Write-HugOutput "Changes: $($changedFiles.Count) files" -Type warn
    }

    # Collect files
    $filesList = [System.Collections.Generic.List[string]]::new()
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)

    # Folders
    foreach ($folder in $config.backup.folders_to_backup) {
        $path = Join-Path $projectRoot $folder
        if (Test-Path $path -PathType Container) {
            Get-ChildItem -LiteralPath $path -File -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                $skip = $false
                foreach ($pattern in $config.watch.exclude_patterns) {
                    if ($_.Name -like $pattern) { $skip = $true; break }
                }
                if (-not $skip -and $seen.Add($_.FullName)) {
                    $filesList.Add($_.FullName)
                }
            }
        }
    }

    # Single files
    foreach ($file in $config.backup.files_to_backup) {
        $path = Join-Path $projectRoot $file
        if (Test-Path $path -PathType Leaf) {
            $fi = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
            if ($fi -and $seen.Add($fi.FullName)) {
                $filesList.Add($fi.FullName)
            }
        }
    }

    if ($filesList.Count -eq 0) {
        $result = @{
            success = $false
            error = "No files found"
        }
        if ($script:JsonMode) {
            return $result | ConvertTo-Json -Depth 3
        }
        Write-HugOutput "No files found!" -Type error
        return
    }

    Write-HugOutput "Files: $($filesList.Count)" -Type dim

    # Create ZIP
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    try {
        $fs = [System.IO.FileStream]::new($zipTmp, [System.IO.FileMode]::Create)
        $zip = [System.IO.Compression.ZipArchive]::new($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)

        foreach ($filePath in $filesList) {
            $rel = $filePath.Substring($projectRoot.Length).TrimStart('\', '/') -replace '\\', '/'
            try {
                $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
                $inStream = [System.IO.FileStream]::new($filePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                $outStream = $entry.Open()
                $inStream.CopyTo($outStream)
                $outStream.Dispose()
                $inStream.Dispose()
            } catch {
                # Skip locked files
            }
        }

        # Manifest
        $manifest = @{
            BackupNumber  = $num
            Description   = $Description
            CreatedAt     = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            FileCount     = $filesList.Count
            CreatedBy     = 'Horch&Guck'
            ChangedFiles  = $changedFiles
            HugVersion    = '1.0'
        } | ConvertTo-Json -Depth 3

        $manifestEntry = $zip.CreateEntry('_backup_manifest.json', [System.IO.Compression.CompressionLevel]::Optimal)
        $manifestStream = $manifestEntry.Open()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($manifest)
        $manifestStream.Write($bytes, 0, $bytes.Length)
        $manifestStream.Dispose()

        $zip.Dispose()
        $fs.Dispose()

        # Rename
        Move-Item -LiteralPath $zipTmp -Destination $zipPath -Force

        # Update history
        $historyPath = Get-HistoryPath $backupDir
        $history = @(Get-History $historyPath)

        $newEntry = @{
            Number       = $num
            FileName     = $zipName
            Date         = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
            Description  = $Description
            FileCount    = $filesList.Count
            CreatedBy    = 'Horch&Guck'
            ChangedFiles = $changedFiles
        }
        $history += $newEntry
        Save-History $historyPath $history

        # Clear changes log
        if (Test-Path $changesFile) {
            '' | Set-Content $changesFile -Encoding UTF8
        }

        # Reset shadow copies (new baseline after backup)
        $shadowDir = Join-Path $HugRoot 'data\shadow'
        if (Test-Path $shadowDir) {
            # Clear old shadows
            Get-ChildItem $shadowDir -File -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

            # Create new shadows for text files
            $textExts = @('.cpp', '.hpp', '.h', '.c', '.json', '.md', '.txt', '.jxs', '.xml', '.js', '.css', '.html')
            foreach ($filePath in $filesList) {
                $ext = [System.IO.Path]::GetExtension($filePath).ToLower()
                if ($ext -in $textExts) {
                    $rel = $filePath.Substring($projectRoot.Length).TrimStart('\', '/') -replace '\\', '/'
                    $safeName = $rel -replace '[/\\:]', '_'
                    $shadowPath = Join-Path $shadowDir $safeName
                    try {
                        Copy-Item -LiteralPath $filePath -Destination $shadowPath -Force -ErrorAction SilentlyContinue
                    } catch { }
                }
            }
            Write-HugOutput "Shadow baseline reset" -Type dim
        }

        # Result
        $result = @{
            success     = $true
            number      = $num
            filename    = $zipName
            path        = $zipPath
            fileCount   = $filesList.Count
            changedFiles = $changedFiles.Count
            description = $Description
        }

        if ($script:JsonMode) {
            return $result | ConvertTo-Json -Depth 3
        }

        Write-HugOutput "OK: $zipName" -Type success
        Write-HugOutput "Done!" -Type success

    } catch {
        if (Test-Path $zipTmp) { Remove-Item $zipTmp -Force -ErrorAction SilentlyContinue }

        $result = @{
            success = $false
            error   = $_.Exception.Message
        }

        if ($script:JsonMode) {
            return $result | ConvertTo-Json -Depth 3
        }

        Write-HugOutput "ERROR: $_" -Type error
    }
}

function Invoke-List {
    param([int]$Last = 0)

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    if ($history.Count -eq 0) {
        if ($script:JsonMode) {
            return @{ success = $true; backups = @() } | ConvertTo-Json
        }
        Write-HugOutput "No backups found." -Type warn
        return
    }

    # Sort (newest first)
    $sorted = $history | Sort-Object -Property Number -Descending

    if ($Last -gt 0) {
        $sorted = $sorted | Select-Object -First $Last
    }

    if ($script:JsonMode) {
        return @{ success = $true; backups = $sorted } | ConvertTo-Json -Depth 5
    }

    Write-HugOutput "`n=== Backups ===" -Type header
    foreach ($b in $sorted) {
        $changed = if ($b.ChangedFiles) { $b.ChangedFiles.Count } else { 0 }
        Write-HugOutput "#$($b.Number) [$($b.Date)] $($b.Description)" -Type info
        Write-HugOutput "     -> $($b.FileCount) files, $changed changes" -Type dim
    }
    Write-HugOutput ""
}

function Invoke-Status {
    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config

    # Config values for output
    $maxChangedFiles = if ($config.status.max_changed_files) { $config.status.max_changed_files } else { 100 }
    $showFullPaths = if ($null -ne $config.status.show_full_paths) { $config.status.show_full_paths } else { $false }
    $truncatePaths = if ($null -ne $config.output.truncate_paths) { $config.output.truncate_paths } else { $true }

    # Watcher status
    $pidFile = Join-Path $HugRoot 'data\watcher.pid'
    $watcherRunning = $false
    $watcherPid = $null
    if (Test-Path $pidFile) {
        $savedPid = Get-Content $pidFile -Raw
        if ($savedPid) {
            $proc = Get-Process -Id $savedPid.Trim() -ErrorAction SilentlyContinue
            if ($proc) {
                $watcherRunning = $true
                $watcherPid = [int]$savedPid.Trim()
            }
        }
    }

    # Pending changes
    $changesFile = Join-Path $HugRoot 'data\changes.log'
    $pendingChanges = 0
    $pendingList = @()
    if (Test-Path $changesFile) {
        $rawChanges = @(Get-Content $changesFile -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' })
        $pendingChanges = $rawChanges.Count
        # Convert to simple strings, limit to max
        $pendingList = $rawChanges | Select-Object -First $maxChangedFiles
    }

    # Last backup
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)
    $lastBackupInfo = $null

    if ($history.Count -gt 0) {
        $lastRaw = $history | Sort-Object -Property Number -Descending | Select-Object -First 1

        # Clean up ChangedFiles - extract just the string values
        $changedFiles = @()
        if ($lastRaw.ChangedFiles) {
            foreach ($cf in $lastRaw.ChangedFiles) {
                $fileStr = if ($cf -is [string]) {
                    $cf
                } elseif ($cf.value) {
                    $cf.value
                } elseif ($cf.ToString) {
                    $cf.ToString()
                } else {
                    "$cf"
                }
                # Optionally truncate paths
                if ($truncatePaths -and -not $showFullPaths) {
                    $fileStr = $fileStr -replace [regex]::Escape($projectRoot), '.'
                }
                $changedFiles += $fileStr
            }
        }
        # Limit changed files
        $totalChanged = $changedFiles.Count
        $changedFiles = $changedFiles | Select-Object -First $maxChangedFiles

        $lastBackupInfo = @{
            number       = $lastRaw.Number
            date         = $lastRaw.Date
            description  = $lastRaw.Description
            fileCount    = $lastRaw.FileCount
            changedCount = $totalChanged
            changedFiles = $changedFiles
        }
        if ($totalChanged -gt $maxChangedFiles) {
            $lastBackupInfo.truncated = $true
            $lastBackupInfo.truncatedCount = $totalChanged - $maxChangedFiles
        }
    }

    $result = @{
        success        = $true
        project        = $config.project.name
        projectRoot    = if ($showFullPaths) { $projectRoot } else { '.' }
        watcherRunning = $watcherRunning
        watcherPid     = $watcherPid
        pendingChanges = $pendingChanges
        totalBackups   = $history.Count
        lastBackup     = $lastBackupInfo
    }

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 5
    }

    Write-HugOutput "`n=== Horch&Guck Status ===" -Type header
    Write-HugOutput "Project: $($config.project.name)" -Type info
    Write-HugOutput "Root: $projectRoot" -Type dim

    if ($watcherRunning) {
        Write-HugOutput "Watcher: Running (PID: $watcherPid)" -Type success
    } else {
        Write-HugOutput "Watcher: Stopped" -Type warn
    }

    Write-HugOutput "Pending changes: $pendingChanges" -Type info
    Write-HugOutput "Total backups: $($history.Count)" -Type info

    if ($lastBackupInfo) {
        Write-HugOutput "Last backup: #$($lastBackupInfo.number) [$($lastBackupInfo.date)]" -Type dim
        if ($lastBackupInfo.description) {
            Write-HugOutput "  $($lastBackupInfo.description)" -Type dim
        }
    }
    Write-HugOutput ""
}

function Invoke-WatcherStart {
    $config = Get-HugConfig
    $dataDir = Join-Path $HugRoot 'data'
    $pidFile = Join-Path $dataDir 'watcher.pid'
    $watcherScript = Join-Path $HugRoot 'core\Watcher.ps1'

    # Create data folder
    if (-not (Test-Path $dataDir)) {
        New-Item -ItemType Directory -Path $dataDir -Force | Out-Null
    }

    # Check if already running
    if (Test-Path $pidFile) {
        $savedPid = Get-Content $pidFile -Raw -ErrorAction SilentlyContinue
        if ($savedPid) {
            $savedPid = $savedPid.Trim()
            $proc = Get-Process -Id $savedPid -ErrorAction SilentlyContinue
            if ($proc) {
                $result = @{
                    success = $false
                    error   = "Watcher already running (PID: $savedPid)"
                    pid     = [int]$savedPid
                }
                if ($script:JsonMode) { return $result | ConvertTo-Json }
                Write-HugOutput "Watcher already running (PID: $savedPid)" -Type warn
                return
            }
        }
    }

    # Start watcher
    Write-HugOutput "Starting watcher..." -Type info

    # Determine PowerShell executable
    $psExe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }

    # Start background process - quote paths with spaces
    $procArgs = @(
        '-NoLogo'
        '-NoProfile'
        '-ExecutionPolicy', 'Bypass'
        '-File', "`"$watcherScript`""
        '-ConfigPath', "`"$ConfigPath`""
        '-DataPath', "`"$dataDir`""
    )

    try {
        $proc = Start-Process -FilePath $psExe -ArgumentList $procArgs -WindowStyle Minimized -PassThru -ErrorAction Stop

        # Save PID
        $proc.Id | Set-Content $pidFile -Encoding UTF8

        # Wait briefly and check if process is still running
        Start-Sleep -Milliseconds 1000
        $checkProc = Get-Process -Id $proc.Id -ErrorAction SilentlyContinue

        if ($checkProc) {
            $result = @{
                success = $true
                pid     = $proc.Id
                message = "Watcher started"
            }
            if ($script:JsonMode) { return $result | ConvertTo-Json }
            Write-HugOutput "OK: Watcher started (PID: $($proc.Id))" -Type success
        } else {
            Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
            $result = @{
                success = $false
                error   = "Watcher process exited immediately"
            }
            if ($script:JsonMode) { return $result | ConvertTo-Json }
            Write-HugOutput "ERROR: Watcher process exited immediately" -Type error
        }
    } catch {
        $result = @{
            success = $false
            error   = "Failed to start watcher: $($_.Exception.Message)"
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "ERROR: Failed to start watcher: $_" -Type error
    }
}

function Invoke-WatcherStop {
    $dataDir = Join-Path $HugRoot 'data'
    $pidFile = Join-Path $dataDir 'watcher.pid'

    if (-not (Test-Path $pidFile)) {
        $result = @{
            success = $false
            error   = "No PID file found - watcher not running"
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Watcher not running (no PID file)" -Type warn
        return
    }

    $savedPid = (Get-Content $pidFile -Raw -ErrorAction SilentlyContinue)
    if (-not $savedPid) {
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
        $result = @{ success = $false; error = "PID file empty" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "PID file was empty" -Type warn
        return
    }
    $savedPid = $savedPid.Trim()

    $proc = Get-Process -Id $savedPid -ErrorAction SilentlyContinue
    if (-not $proc) {
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue
        $result = @{
            success = $true
            message = "Watcher was already stopped"
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Watcher was already stopped (PID: $savedPid)" -Type warn
        return
    }

    # Stop process
    Write-HugOutput "Stopping watcher (PID: $savedPid)..." -Type info
    try {
        Stop-Process -Id $savedPid -Force -ErrorAction Stop
        Remove-Item $pidFile -Force -ErrorAction SilentlyContinue

        $result = @{
            success = $true
            pid     = [int]$savedPid
            message = "Watcher stopped"
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "OK: Watcher stopped" -Type success
    } catch {
        $result = @{
            success = $false
            error   = $_.Exception.Message
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "ERROR: $_" -Type error
    }
}

function Invoke-Restore {
    param(
        [int]$Number = 0,
        [switch]$Preview
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    if ($Number -eq 0) {
        # Interactive selection
        if ($script:JsonMode) {
            return @{ success = $false; error = "Backup number required in JSON mode" } | ConvertTo-Json
        }

        Invoke-List -Last 10
        Write-HugOutput "Enter backup number (or 0 to cancel): " -Type info -NoNewline
        $input = Read-Host
        if ($input -match '^\d+$') {
            $Number = [int]$input
        } else {
            Write-HugOutput "Cancelled." -Type warn
            return
        }
    }

    # Find backup
    $backup = $history | Where-Object { $_.Number -eq $Number } | Select-Object -First 1
    if (-not $backup) {
        $result = @{ success = $false; error = "Backup #$Number not found" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Backup #$Number not found!" -Type error
        return
    }

    $zipPath = Join-Path $backupDir $backup.FileName
    if (-not (Test-Path $zipPath)) {
        $result = @{ success = $false; error = "ZIP file not found: $($backup.FileName)" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "ZIP file not found: $($backup.FileName)" -Type error
        return
    }

    Write-HugOutput "`n=== Restore Backup #$Number ===" -Type header
    Write-HugOutput "Description: $($backup.Description)" -Type info
    Write-HugOutput "Date: $($backup.Date)" -Type dim
    Write-HugOutput "Files: $($backup.FileCount)" -Type dim

    if ($Preview) {
        Write-HugOutput "`nPreview - no changes made." -Type warn
        $result = @{
            success     = $true
            preview     = $true
            number      = $Number
            description = $backup.Description
            fileCount   = $backup.FileCount
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json -Depth 3 }
        return
    }

    # Confirmation (not in JSON mode)
    if (-not $script:JsonMode) {
        Write-HugOutput "`nRestore will start. Continue? [y/N]: " -Type warn -NoNewline
        $confirm = Read-Host
        if ($confirm -notmatch '^[jJyY]') {
            Write-HugOutput "Cancelled." -Type warn
            return
        }
    }

    # Pre-restore backup
    Write-HugOutput "Creating pre-restore backup..." -Type dim
    $preResult = Invoke-Backup -Description "PRE-RESTORE (before #$Number)"

    # Extract
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem

        # Delete old files in backup folders
        foreach ($folder in $config.backup.folders_to_backup) {
            $path = Join-Path $projectRoot $folder
            if (Test-Path $path) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        # Extract
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $projectRoot)

        $result = @{
            success     = $true
            number      = $Number
            description = $backup.Description
            fileCount   = $backup.FileCount
            restored    = $true
        }

        if ($script:JsonMode) { return $result | ConvertTo-Json -Depth 3 }

        Write-HugOutput "OK: Backup #$Number restored" -Type success

    } catch {
        $result = @{ success = $false; error = $_.Exception.Message }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "ERROR: $_" -Type error
    }
}

# ============================================================
# ANALYZE - Semantic pattern analysis
# ============================================================

function Invoke-Analyze {
    <#
    .SYNOPSIS
        Performs semantic analysis on file changes.
    .DESCRIPTION
        Analyzes diffs for patterns like memory operations, threading,
        caching, and error handling. Provides risk assessment and insights.
    #>
    param(
        [string]$FilePath,
        [switch]$Verbose,
        [switch]$All
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $shadowDir = Join-Path $HugRoot 'data\shadow'
    $changesFile = Join-Path $HugRoot 'data\changes.log'
    $language = if ($config.project.language) { $config.project.language } else { 'cpp' }

    # Load modules
    $diffModule = Join-Path $HugRoot 'core\Diff.ps1'
    $patternsModule = Join-Path $HugRoot 'core\Patterns.ps1'
    . $diffModule
    . $patternsModule

    # If -All flag, analyze all pending changes
    if ($All) {
        $changes = @()
        if (Test-Path $changesFile) {
            $rawChanges = Get-Content $changesFile -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' }
            foreach ($line in $rawChanges) {
                if ($line -match '^\[(\d{2}:\d{2}:\d{2})\]\s+(CHANGED):\s+(.+?)(?:\s+\(([^)]+)\))?$') {
                    $changes += $matches[3]
                }
            }
        }

        if ($changes.Count -eq 0) {
            $result = @{ success = $true; message = "No pending changes to analyze"; analyses = @() }
            if ($script:JsonMode) { return $result | ConvertTo-Json -Depth 10 }
            Write-HugOutput "No pending changes to analyze." -Type dim
            return
        }

        $allAnalyses = @()
        $overallRisk = 'low'
        $allTags = @()
        $allInsights = @()

        foreach ($file in $changes) {
            $relPath = $file -replace '\\', '/'
            $fullPath = Join-Path $projectRoot ($relPath -replace '/', '\')
            $safeName = $relPath -replace '[/\\:]', '_'
            $shadowPath = Join-Path $shadowDir $safeName

            if (-not (Test-Path $fullPath) -or -not (Test-Path $shadowPath)) {
                continue
            }

            if (Test-BinaryFile $fullPath) {
                continue
            }

            $oldText = Get-Content $shadowPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            $newText = Get-Content $fullPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue

            if ($oldText -eq $newText) { continue }

            $diff = Get-TextDiff -OldText $oldText -NewText $newText
            $analysis = Invoke-DiffAnalysis -Diff $diff -Language $language
            $classification = Get-ChangeClassification -Analysis $analysis

            $fileAnalysis = @{
                file           = $relPath
                risk           = $analysis.risk
                tags           = $analysis.tags
                classification = $classification
                summary        = $analysis.summary
                insights       = $analysis.insights
                stats          = $analysis.stats
            }

            $allAnalyses += $fileAnalysis
            $allTags += $analysis.tags
            $allInsights += $analysis.insights

            # Update overall risk
            if ($analysis.risk -eq 'critical') { $overallRisk = 'critical' }
            elseif ($analysis.risk -eq 'high' -and $overallRisk -notin @('critical')) { $overallRisk = 'high' }
            elseif ($analysis.risk -eq 'medium' -and $overallRisk -notin @('critical', 'high')) { $overallRisk = 'medium' }
        }

        $uniqueTags = @($allTags | Sort-Object -Unique)

        $result = @{
            success      = $true
            filesAnalyzed = $allAnalyses.Count
            overallRisk  = $overallRisk
            tags         = $uniqueTags
            insights     = @($allInsights | Select-Object -Unique -Property code, message)
            analyses     = $allAnalyses
        }

        if ($script:JsonMode) {
            return $result | ConvertTo-Json -Depth 10
        }

        # Console output
        Write-HugOutput "`n=== Semantic Analysis ($($allAnalyses.Count) files) ===" -Type header
        Write-HugOutput "Overall Risk: $($overallRisk.ToUpper())" -Type $(switch ($overallRisk) { 'critical' { 'error' }; 'high' { 'error' }; 'medium' { 'warn' }; default { 'success' } })
        Write-HugOutput "Tags: $($uniqueTags -join ', ')" -Type info

        if ($allInsights.Count -gt 0) {
            Write-HugOutput "`nInsights:" -Type header
            foreach ($insight in ($allInsights | Select-Object -Unique -Property code, message)) {
                $prefix = switch ($insight.type) { 'critical' { '!!!' }; 'warning' { '!' }; default { 'i' } }
                Write-HugOutput "  [$prefix] $($insight.code): $($insight.message)" -Type warn
            }
        }

        Write-HugOutput "`nFiles:" -Type header
        foreach ($fa in $allAnalyses) {
            $riskIndicator = switch ($fa.risk) { 'critical' { '[!!!]' }; 'high' { '[!!]' }; 'medium' { '[!]' }; default { '[ok]' } }
            Write-HugOutput "  $riskIndicator $($fa.file) - $($fa.classification)" -Type info
            if ($fa.tags.Count -gt 0) {
                Write-HugOutput "      Tags: $($fa.tags -join ', ')" -Type dim
            }
        }
        return
    }

    # Single file analysis
    if (-not $FilePath) {
        $result = @{ success = $false; error = "File path required. Usage: hug analyze <file> or hug analyze -all" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug analyze <file>" -Type error
        Write-HugOutput "       hug analyze -all    (analyze all pending changes)" -Type dim
        return
    }

    # Normalize path
    $relPath = $FilePath -replace '\\', '/'
    $fullPath = Join-Path $projectRoot ($relPath -replace '/', '\')
    $safeName = $relPath -replace '[/\\:]', '_'
    $shadowPath = Join-Path $shadowDir $safeName

    # Check files
    if (-not (Test-Path $fullPath)) {
        $result = @{ success = $false; error = "File not found: $relPath" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "File not found: $relPath" -Type error
        return
    }

    if (-not (Test-Path $shadowPath)) {
        $result = @{ success = $false; error = "No baseline for: $relPath" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "No baseline for: $relPath" -Type warn
        return
    }

    # Binary check
    if (Test-BinaryFile $fullPath) {
        $result = @{ success = $true; file = $relPath; isBinary = $true; message = "Binary file - no semantic analysis" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Binary file: $relPath" -Type warn
        return
    }

    $oldText = Get-Content $shadowPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    $newText = Get-Content $fullPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue

    if ($oldText -eq $newText) {
        $result = @{ success = $true; file = $relPath; changed = $false; message = "No changes" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "No changes in: $relPath" -Type success
        return
    }

    # Compute diff and analyze
    $diff = Get-TextDiff -OldText $oldText -NewText $newText
    $diffStats = Get-DiffStats -Diff $diff
    $analysis = Invoke-DiffAnalysis -Diff $diff -Language $language
    $classification = Get-ChangeClassification -Analysis $analysis

    if ($script:JsonMode) {
        $result = @{
            success        = $true
            file           = $relPath
            changed        = $true
            classification = $classification
            risk           = $analysis.risk
            tags           = $analysis.tags
            summary        = $analysis.summary
            insights       = $analysis.insights
            stats          = @{
                additions = $diffStats.additions
                deletions = $diffStats.deletions
                patterns  = $analysis.stats
            }
        }
        if ($Verbose) {
            $result.details = $analysis.details | Select-Object -First 50
        }
        return $result | ConvertTo-Json -Depth 10
    }

    # Console output
    Write-HugOutput "`n=== Analysis: $relPath ===" -Type header

    # Risk and classification
    $riskColor = switch ($analysis.risk) { 'critical' { 'error' }; 'high' { 'error' }; 'medium' { 'warn' }; default { 'success' } }
    Write-HugOutput "Risk: $($analysis.risk.ToUpper())" -Type $riskColor
    Write-HugOutput "Classification: $classification" -Type info
    Write-HugOutput "Stats: +$($diffStats.additions) -$($diffStats.deletions), $($analysis.stats.totalMatches) patterns matched" -Type dim

    if ($analysis.tags.Count -gt 0) {
        Write-HugOutput "Tags: $($analysis.tags -join ', ')" -Type info
    }

    Write-HugOutput "Summary: $($analysis.summary)" -Type info

    # Insights
    if ($analysis.insights.Count -gt 0) {
        Write-HugOutput "`nInsights:" -Type header
        foreach ($insight in $analysis.insights) {
            $prefix = switch ($insight.type) { 'critical' { '!!!' }; 'warning' { '!' }; default { 'i' } }
            $color = switch ($insight.type) { 'critical' { 'error' }; 'warning' { 'warn' }; default { 'info' } }
            Write-HugOutput "  [$prefix] $($insight.code): $($insight.message)" -Type $color
            if ($insight.suggestion) {
                Write-HugOutput "      -> $($insight.suggestion)" -Type dim
            }
        }
    }

    # Verbose: show pattern details
    if ($Verbose -and $analysis.details.Count -gt 0) {
        Write-HugOutput "`nPattern Matches:" -Type header
        $grouped = $analysis.details | Group-Object -Property category
        foreach ($group in $grouped) {
            Write-HugOutput "  [$($group.Name)] ($($group.Count) matches)" -Type info
            foreach ($detail in $group.Group | Select-Object -First 5) {
                $prefix = if ($detail.lineType -eq '+') { '+' } else { '-' }
                Write-HugOutput "    $prefix L$($detail.lineNumber): $($detail.description)" -Type dim
            }
            if ($group.Count -gt 5) {
                Write-HugOutput "    ... and $($group.Count - 5) more" -Type dim
            }
        }
    }

    Write-HugOutput ""
}

function Invoke-Report {
    param(
        [int]$Days = 7,
        [switch]$Summary
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Filter by date range
    $cutoff = (Get-Date).AddDays(-$Days)
    $recent = $history | Where-Object {
        try {
            $d = [DateTime]::ParseExact($_.Date, 'yyyy-MM-dd HH:mm:ss', $null)
            $d -ge $cutoff
        } catch { $false }
    } | Sort-Object -Property Date -Descending

    # Statistics
    $stats = @{
        TotalBackups     = $history.Count
        RecentBackups    = $recent.Count
        DaysAnalyzed     = $Days
        TotalFiles       = 0
        TotalChanges     = 0
        UniqueFiles      = @{}
        BackupsByDay     = @{}
    }

    foreach ($b in $recent) {
        $stats.TotalFiles += $b.FileCount
        if ($b.ChangedFiles) {
            $stats.TotalChanges += $b.ChangedFiles.Count
            foreach ($f in $b.ChangedFiles) {
                # Extract filename from change log entry
                if ($f -match '(NEW|CHANGED|DELETED):\s+(.+?)(?:\s+\(|$)') {
                    $file = $matches[2]
                    if (-not $stats.UniqueFiles.ContainsKey($file)) {
                        $stats.UniqueFiles[$file] = 0
                    }
                    $stats.UniqueFiles[$file]++
                }
            }
        }

        # Group by day
        if ($b.Date -match '^(\d{4}-\d{2}-\d{2})') {
            $day = $matches[1]
            if (-not $stats.BackupsByDay.ContainsKey($day)) {
                $stats.BackupsByDay[$day] = 0
            }
            $stats.BackupsByDay[$day]++
        }
    }

    # Most changed files
    $topChanged = $stats.UniqueFiles.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First 10

    if ($script:JsonMode) {
        $result = @{
            success       = $true
            days          = $Days
            totalBackups  = $stats.TotalBackups
            recentBackups = $stats.RecentBackups
            totalChanges  = $stats.TotalChanges
            topChanged    = @($topChanged | ForEach-Object { @{ file = $_.Key; count = $_.Value } })
            backupsByDay  = $stats.BackupsByDay
        }
        return $result | ConvertTo-Json -Depth 5
    }

    Write-HugOutput "`n=== Report (last $Days days) ===" -Type header
    Write-HugOutput "Total backups: $($stats.TotalBackups)" -Type info
    Write-HugOutput "Recent backups: $($stats.RecentBackups)" -Type info
    Write-HugOutput "Total changes tracked: $($stats.TotalChanges)" -Type info

    if (-not $Summary -and $topChanged.Count -gt 0) {
        Write-HugOutput "`nMost changed files:" -Type header
        foreach ($item in $topChanged) {
            Write-HugOutput "  $($item.Value)x $($item.Key)" -Type dim
        }
    }

    if (-not $Summary -and $stats.BackupsByDay.Count -gt 0) {
        Write-HugOutput "`nBackups by day:" -Type header
        $stats.BackupsByDay.GetEnumerator() | Sort-Object -Property Key -Descending | ForEach-Object {
            Write-HugOutput "  $($_.Key): $($_.Value) backups" -Type dim
        }
    }

    Write-HugOutput ""
}

# ============================================================
# BACKUP INTELLIGENCE COMMANDS
# ============================================================

function Invoke-Compare {
    <#
    .SYNOPSIS
        Compares two backups.
    #>
    param(
        [int]$From,
        [int]$To
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $intelModule = Join-Path $HugRoot 'core\BackupIntel.ps1'
    . $intelModule

    if ($From -eq 0 -or $To -eq 0) {
        $result = @{ success = $false; error = "Usage: hug compare <from> <to>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug compare <from-number> <to-number>" -Type error
        return
    }

    $comparison = Compare-Backups -FromNumber $From -ToNumber $To -BackupDir $backupDir -History $history

    if (-not $comparison.success) {
        if ($script:JsonMode) { return $comparison | ConvertTo-Json }
        Write-HugOutput $comparison.error -Type error
        return
    }

    if ($script:JsonMode) {
        return $comparison | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Compare: #$From -> #$To ===" -Type header
    Write-HugOutput "Backups between: $($comparison.backupsBetween)" -Type info
    Write-HugOutput "Files added: $($comparison.filesAdded)" -Type success
    Write-HugOutput "Files removed: $($comparison.filesRemoved)" -Type error
    Write-HugOutput "Files modified: $($comparison.filesModified)" -Type warn

    if ($comparison.changes.Count -gt 0) {
        Write-HugOutput "`nChanges:" -Type header
        foreach ($change in $comparison.changes) {
            Write-HugOutput "  #$($change.number) [$($change.date)]: $($change.description)" -Type dim
        }
    }

    if ($comparison.modified.Count -gt 0 -and $comparison.modified.Count -le 20) {
        Write-HugOutput "`nModified files:" -Type header
        foreach ($file in $comparison.modified) {
            Write-HugOutput "  $file" -Type warn
        }
    }

    Write-HugOutput ""
}

function Invoke-Bisect {
    <#
    .SYNOPSIS
        Finds which backup introduced a change.
    #>
    param(
        [int]$From,
        [int]$To,
        [string]$FilePath
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load modules
    $intelModule = Join-Path $HugRoot 'core\BackupIntel.ps1'
    . $intelModule

    if ($From -eq 0 -or $To -eq 0 -or -not $FilePath) {
        $result = @{ success = $false; error = "Usage: hug bisect <from> <to> <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug bisect <from-number> <to-number> <file-path>" -Type error
        Write-HugOutput "Example: hug bisect 140 150 source/Note.cpp" -Type dim
        return
    }

    $result = Invoke-Bisect -FromNumber $From -ToNumber $To -FilePath $FilePath -BackupDir $backupDir -History $history

    if (-not $result.success) {
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput $result.error -Type error
        return
    }

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Bisect: $($result.file) ===" -Type header
    Write-HugOutput "Range: #$($result.range.from) -> #$($result.range.to)" -Type info
    Write-HugOutput "Backups checked: $($result.backupsChecked)" -Type info
    Write-HugOutput "Changes found: $($result.changesFound)" -Type info
    Write-HugOutput "Suggestion: $($result.suggestion)" -Type warn

    Write-HugOutput "`nTimeline:" -Type header
    foreach ($entry in $result.timeline) {
        $indicator = switch ($entry.changeType) {
            'added'     { '[+]' }
            'deleted'   { '[-]' }
            'modified'  { '[M]' }
            'not_present' { '[ ]' }
            default     { '[=]' }
        }
        $color = switch ($entry.changeType) {
            'added'     { 'success' }
            'deleted'   { 'error' }
            'modified'  { 'warn' }
            default     { 'dim' }
        }
        $lines = if ($entry.linesChanged -gt 0) { " ($($entry.linesChanged) lines)" } else { '' }
        Write-HugOutput "  $indicator #$($entry.number) $($entry.changeType)$lines" -Type $color
    }

    Write-HugOutput ""
}

function Invoke-Impact {
    <#
    .SYNOPSIS
        Analyzes impact of fixing a bug in an old backup.
    #>
    param(
        [int]$BackupNumber,
        [string]$FilePath,
        [int]$LookAhead = 5
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $intelModule = Join-Path $HugRoot 'core\BackupIntel.ps1'
    . $intelModule

    if ($BackupNumber -eq 0 -or -not $FilePath) {
        $result = @{ success = $false; error = "Usage: hug impact <backup-number> <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug impact <backup-number> <file-path>" -Type error
        Write-HugOutput "Example: hug impact 145 source/Note.cpp" -Type dim
        return
    }

    $result = Get-ChangeImpact -BackupNumber $BackupNumber -FilePath $FilePath -BackupDir $backupDir -History $history -LookAhead $LookAhead

    if (-not $result.success) {
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput $result.error -Type error
        return
    }

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Impact Analysis: #$BackupNumber / $($result.file) ===" -Type header

    $riskColor = switch ($result.cascadeRisk) {
        'high'   { 'error' }
        'medium' { 'warn' }
        default  { 'success' }
    }
    Write-HugOutput "Cascade Risk: $($result.cascadeRisk.ToUpper())" -Type $riskColor
    Write-HugOutput "Recommendation: $($result.recommendation)" -Type info

    Write-HugOutput "`nImpact on subsequent backups:" -Type header
    foreach ($impact in $result.impacts) {
        $indicator = switch ($impact.impactLevel) {
            'high'   { '[!!!]' }
            'medium' { '[!!]' }
            'low'    { '[!]' }
            default  { '[ok]' }
        }
        $color = switch ($impact.impactLevel) {
            'high'   { 'error' }
            'medium' { 'warn' }
            'low'    { 'info' }
            default  { 'success' }
        }
        Write-HugOutput "  $indicator #$($impact.number): $($impact.reason)" -Type $color
        if ($impact.warning) {
            Write-HugOutput "      $($impact.warning)" -Type dim
        }
    }

    Write-HugOutput ""
}

function Invoke-Checkpoint {
    <#
    .SYNOPSIS
        Manages checkpoints (stable backup markers).
    #>
    param(
        [string]$Action,  # 'add', 'remove', 'list'
        [int]$Number = 0,
        [string]$Label = '',
        [string]$Note = ''
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config

    # Load module
    $intelModule = Join-Path $HugRoot 'core\BackupIntel.ps1'
    . $intelModule

    switch ($Action) {
        'list' {
            $checkpoints = @(Get-Checkpoints $backupDir)

            if ($script:JsonMode) {
                return @{ success = $true; checkpoints = $checkpoints } | ConvertTo-Json -Depth 5
            }

            Write-HugOutput "`n=== Checkpoints ===" -Type header
            if ($checkpoints.Count -eq 0) {
                Write-HugOutput "No checkpoints defined." -Type dim
                Write-HugOutput "Use: hug checkpoint <number> ""label""" -Type dim
            }
            else {
                foreach ($cp in $checkpoints) {
                    Write-HugOutput "  #$($cp.number): $($cp.label)" -Type info
                    if ($cp.note) {
                        Write-HugOutput "    $($cp.note)" -Type dim
                    }
                    Write-HugOutput "    Created: $($cp.date)" -Type dim
                }
            }
            Write-HugOutput ""
        }

        'add' {
            if ($Number -eq 0 -or -not $Label) {
                $result = @{ success = $false; error = "Usage: hug checkpoint <number> ""label""" }
                if ($script:JsonMode) { return $result | ConvertTo-Json }
                Write-HugOutput "Usage: hug checkpoint <backup-number> ""label""" -Type error
                return
            }

            Add-Checkpoint -BackupDir $backupDir -Number $Number -Label $Label -Note $Note

            $result = @{ success = $true; message = "Checkpoint added for backup #$Number" }
            if ($script:JsonMode) { return $result | ConvertTo-Json }
            Write-HugOutput "Checkpoint added: #$Number - $Label" -Type success
        }

        'remove' {
            if ($Number -eq 0) {
                $result = @{ success = $false; error = "Usage: hug checkpoint -remove <number>" }
                if ($script:JsonMode) { return $result | ConvertTo-Json }
                Write-HugOutput "Usage: hug checkpoint -remove <backup-number>" -Type error
                return
            }

            Remove-Checkpoint -BackupDir $backupDir -Number $Number

            $result = @{ success = $true; message = "Checkpoint removed for backup #$Number" }
            if ($script:JsonMode) { return $result | ConvertTo-Json }
            Write-HugOutput "Checkpoint removed for #$Number" -Type success
        }

        default {
            # If no action but number given, assume 'add'
            if ($Number -gt 0 -and $Label) {
                Add-Checkpoint -BackupDir $backupDir -Number $Number -Label $Label -Note $Note
                $result = @{ success = $true; message = "Checkpoint added for backup #$Number" }
                if ($script:JsonMode) { return $result | ConvertTo-Json }
                Write-HugOutput "Checkpoint added: #$Number - $Label" -Type success
            }
            else {
                # Default to list
                Invoke-Checkpoint -Action 'list'
            }
        }
    }
}

function Invoke-Regressions {
    <#
    .SYNOPSIS
        Finds code that was changed and then reverted.
    #>
    param(
        [int]$LastN = 10
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $intelModule = Join-Path $HugRoot 'core\BackupIntel.ps1'
    . $intelModule

    $result = Find-Regressions -BackupDir $backupDir -History $history -LastN $LastN

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Regression Detection ===" -Type header
    Write-HugOutput "Backups checked: $($result.backupsChecked)" -Type info
    Write-HugOutput "Files checked: $($result.filesChecked)" -Type info
    Write-HugOutput "Regressions found: $($result.regressionsFound)" -Type $(if ($result.regressionsFound -gt 0) { 'warn' } else { 'success' })

    if ($result.regressions.Count -gt 0) {
        Write-HugOutput "`nRegressions:" -Type header
        foreach ($reg in $result.regressions) {
            Write-HugOutput "  $($reg.file)" -Type warn
            Write-HugOutput "    $($reg.note)" -Type dim
        }
    }
    else {
        Write-HugOutput "`nNo regressions detected in the last $LastN backups." -Type success
    }

    Write-HugOutput ""
}

# ============================================================
# CLAUDE INTEGRATION COMMANDS
# ============================================================

function Invoke-Context {
    <#
    .SYNOPSIS
        Gets comprehensive context about a file for Claude.
    #>
    param(
        [string]$FilePath,
        [int]$Depth = 10
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)
    $language = if ($config.project.language) { $config.project.language } else { 'cpp' }

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    if (-not $FilePath) {
        $result = @{ success = $false; error = "Usage: hug context <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug context <file-path>" -Type error
        Write-HugOutput "Example: hug context source/noteedit/src/Note.cpp" -Type dim
        return
    }

    $result = Get-FileContext -FilePath $FilePath -ProjectRoot $projectRoot `
        -BackupDir $backupDir -History $history -Language $language -HistoryDepth $Depth

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Context: $FilePath ===" -Type header

    if (-not $result.exists) {
        Write-HugOutput "File not found" -Type error
        return
    }

    Write-HugOutput "Size: $($result.stats.size) bytes, $($result.stats.lines) lines" -Type dim
    Write-HugOutput "Last modified: $($result.stats.lastModified)" -Type dim

    if ($result.dependencies.includes.Count -gt 0) {
        Write-HugOutput "`nIncludes ($($result.dependencies.includes.Count)):" -Type header
        foreach ($inc in ($result.dependencies.includes | Select-Object -First 10)) {
            Write-HugOutput "  $inc" -Type dim
        }
    }

    if ($result.dependencies.includedBy.Count -gt 0) {
        Write-HugOutput "`nIncluded by ($($result.dependencies.includedBy.Count)):" -Type header
        foreach ($inc in ($result.dependencies.includedBy | Select-Object -First 10)) {
            Write-HugOutput "  $inc" -Type dim
        }
    }

    if ($result.history.Count -gt 0) {
        Write-HugOutput "`nRecent changes ($($result.history.Count)):" -Type header
        foreach ($h in ($result.history | Select-Object -First 5)) {
            Write-HugOutput "  #$($h.backup) [$($h.date)]: $($h.description)" -Type info
        }
    }

    if ($result.coChangedWith.Count -gt 0) {
        Write-HugOutput "`nOften changed together with:" -Type header
        foreach ($co in $result.coChangedWith) {
            Write-HugOutput "  $($co.count)x $($co.file)" -Type dim
        }
    }

    if ($result.suggestions.Count -gt 0) {
        Write-HugOutput "`nSuggestions:" -Type header
        foreach ($sug in $result.suggestions) {
            Write-HugOutput "  [$($sug.type)] $($sug.message)" -Type warn
        }
    }

    Write-HugOutput ""
}

function Invoke-Suggest {
    <#
    .SYNOPSIS
        Generates proactive suggestions and potential problems.
    #>
    param(
        [int]$Backups = 10
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $dataDir = Join-Path $HugRoot 'data'
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    $result = Get-Suggestions -ProjectRoot $projectRoot -BackupDir $backupDir `
        -DataDir $dataDir -History $history -AnalyzeBackups $Backups

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Suggestions ===" -Type header
    Write-HugOutput "Analyzing last $Backups backups..." -Type dim

    if ($result.suggestions.Count -eq 0) {
        Write-HugOutput "`nNo suggestions - everything looks good!" -Type success
        return
    }

    Write-HugOutput "`nFound $($result.count) suggestions:" -Type info

    foreach ($sug in $result.suggestions) {
        $color = switch ($sug.priority) {
            'high'   { 'error' }
            'medium' { 'warn' }
            default  { 'info' }
        }
        $prefix = switch ($sug.priority) {
            'high'   { '[!!!]' }
            'medium' { '[!!]' }
            default  { '[i]' }
        }

        Write-HugOutput "`n$prefix $($sug.type)" -Type $color
        Write-HugOutput "   $($sug.message)" -Type info
        if ($sug.file) {
            Write-HugOutput "   File: $($sug.file)" -Type dim
        }
        if ($sug.action) {
            Write-HugOutput "   -> $($sug.action)" -Type dim
        }
    }

    Write-HugOutput ""
}

function Invoke-Hotspots {
    <#
    .SYNOPSIS
        Identifies frequently changed files.
    #>
    param(
        [int]$Backups = 20,
        [int]$Threshold = 3
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    $result = Get-Hotspots -History $history -AnalyzeBackups $Backups -Threshold $Threshold

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Hotspots (changed >= $Threshold times) ===" -Type header
    Write-HugOutput "Analyzing last $Backups backups..." -Type dim

    if ($result.hotspots.Count -eq 0) {
        Write-HugOutput "`nNo hotspots found." -Type success
        return
    }

    Write-HugOutput "`nFound $($result.count) hotspots:" -Type warn

    foreach ($hs in $result.hotspots) {
        $bar = '=' * [Math]::Min($hs.changeCount, 20)
        Write-HugOutput "`n  $($hs.file)" -Type info
        Write-HugOutput "  [$bar] $($hs.changeCount) changes ($($hs.frequency)%)" -Type warn
        Write-HugOutput "  Last changed in backup #$($hs.lastChanged)" -Type dim
    }

    Write-HugOutput ""
}

function Invoke-History {
    <#
    .SYNOPSIS
        Gets the complete change history of a file.
    #>
    param(
        [string]$FilePath,
        [int]$Limit = 50
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    if (-not $FilePath) {
        $result = @{ success = $false; error = "Usage: hug history <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug history <file-path>" -Type error
        Write-HugOutput "Example: hug history source/Note.cpp" -Type dim
        return
    }

    $result = Get-FileHistory -FilePath $FilePath -BackupDir $backupDir -History $history -Limit $Limit

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== History: $($result.file) ===" -Type header

    if ($result.count -eq 0) {
        Write-HugOutput "No changes recorded for this file." -Type dim
        return
    }

    Write-HugOutput "First seen: Backup #$($result.firstSeen)" -Type dim
    Write-HugOutput "Last changed: Backup #$($result.lastChanged)" -Type dim
    Write-HugOutput "Total changes: $($result.count)" -Type info

    Write-HugOutput "`nTimeline:" -Type header
    foreach ($h in $result.history) {
        $indicator = switch ($h.action) {
            'new'     { '[+]' }
            'changed' { '[M]' }
            'deleted' { '[-]' }
            default   { '[?]' }
        }
        $color = switch ($h.action) {
            'new'     { 'success' }
            'deleted' { 'error' }
            'changed' { 'warn' }
            default   { 'dim' }
        }
        $info = if ($h.info) { " ($($h.info))" } else { '' }
        Write-HugOutput "  $indicator #$($h.backup) [$($h.date)]$info" -Type $color
        if ($h.backupDescription) {
            Write-HugOutput "      $($h.backupDescription)" -Type dim
        }
    }

    Write-HugOutput ""
}

function Invoke-Summary {
    <#
    .SYNOPSIS
        Gets a summary of the project state.
    #>

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $dataDir = Join-Path $HugRoot 'data'
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    $result = Get-ProjectSummary -ProjectRoot $projectRoot -BackupDir $backupDir `
        -DataDir $dataDir -History $history -Config $config

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Project Summary: $($result.project) ===" -Type header
    Write-HugOutput "Language: $($result.language)" -Type dim

    # Status
    $healthColor = switch ($result.status.healthStatus) {
        'good'            { 'success' }
        'fair'            { 'warn' }
        'needs_attention' { 'error' }
        default           { 'info' }
    }
    Write-HugOutput "`nHealth: $($result.status.health)/100 ($($result.status.healthStatus))" -Type $healthColor

    $watcherStatus = if ($result.status.watcherRunning) { "Running" } else { "Stopped" }
    $watcherColor = if ($result.status.watcherRunning) { 'success' } else { 'warn' }
    Write-HugOutput "Watcher: $watcherStatus" -Type $watcherColor
    Write-HugOutput "Pending changes: $($result.status.pendingChanges)" -Type info
    Write-HugOutput "Total backups: $($result.status.totalBackups)" -Type info
    Write-HugOutput "Checkpoints: $($result.status.checkpoints)" -Type info

    # Today's activity
    if ($result.today.backupsCreated -gt 0) {
        Write-HugOutput "`nToday: $($result.today.backupsCreated) backups" -Type success
        foreach ($desc in ($result.today.descriptions | Select-Object -First 5)) {
            Write-HugOutput "  - $desc" -Type dim
        }
    }

    # Last backup
    if ($result.lastBackup) {
        Write-HugOutput "`nLast backup: #$($result.lastBackup.number) [$($result.lastBackup.date)]" -Type info
        if ($result.lastBackup.description) {
            Write-HugOutput "  $($result.lastBackup.description)" -Type dim
        }
    }

    # Last checkpoint
    if ($result.lastCheckpoint) {
        Write-HugOutput "Last checkpoint: #$($result.lastCheckpoint.number) - $($result.lastCheckpoint.label)" -Type info
    }

    # Recommendations
    if ($result.recommendations.Count -gt 0) {
        Write-HugOutput "`nRecommendations:" -Type header
        foreach ($rec in $result.recommendations) {
            Write-HugOutput "  -> $rec" -Type warn
        }
    }

    Write-HugOutput ""
}

function Invoke-Related {
    <#
    .SYNOPSIS
        Finds files related to a given file.
    #>
    param(
        [string]$FilePath,
        [int]$Backups = 20
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    if (-not $FilePath) {
        $result = @{ success = $false; error = "Usage: hug related <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug related <file-path>" -Type error
        Write-HugOutput "Example: hug related source/Note.cpp" -Type dim
        return
    }

    $result = Get-RelatedFiles -FilePath $FilePath -ProjectRoot $projectRoot `
        -History $history -AnalyzeBackups $Backups

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Related to: $($result.file) ===" -Type header

    # Same base name
    if ($result.related.sameBaseName.Count -gt 0) {
        Write-HugOutput "`nSame base name:" -Type header
        foreach ($f in $result.related.sameBaseName) {
            Write-HugOutput "  $f" -Type info
        }
    }

    # Co-changed
    if ($result.related.coChanged.Count -gt 0) {
        Write-HugOutput "`nOften changed together:" -Type header
        foreach ($co in $result.related.coChanged) {
            Write-HugOutput "  $($co.count)x $($co.file)" -Type dim
        }
    }

    # Includes
    if ($result.related.includes.Count -gt 0) {
        Write-HugOutput "`nIncludes ($($result.related.includes.Count)):" -Type header
        foreach ($inc in ($result.related.includes | Select-Object -First 10)) {
            Write-HugOutput "  $inc" -Type dim
        }
    }

    Write-HugOutput ""
}

function Invoke-Search {
    <#
    .SYNOPSIS
        Searches for a pattern across backup history.
    #>
    param(
        [string]$Pattern,
        [int]$Limit = 20
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    if (-not $Pattern) {
        $result = @{ success = $false; error = "Usage: hug search <pattern>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug search <pattern>" -Type error
        Write-HugOutput "Example: hug search ""Note""" -Type dim
        Write-HugOutput "Example: hug search ""Fix.*bug""" -Type dim
        return
    }

    $result = Search-BackupHistory -Pattern $Pattern -BackupDir $backupDir `
        -History $history -Limit $Limit

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 10
    }

    Write-HugOutput "`n=== Search: $Pattern ===" -Type header
    Write-HugOutput "Found $($result.count) matches:" -Type info

    foreach ($match in $result.results) {
        $typeIcon = switch ($match.type) {
            'description'  { '[D]' }
            'file_change'  { '[F]' }
            default        { '[?]' }
        }
        Write-HugOutput "`n$typeIcon #$($match.backup) [$($match.date)]" -Type header
        Write-HugOutput "   $($match.match)" -Type dim
    }

    Write-HugOutput ""
}

function Invoke-Annotate {
    <#
    .SYNOPSIS
        Adds annotation/note to a backup.
    #>
    param(
        [int]$Number,
        [string]$Note
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir

    # Load module
    $claudeModule = Join-Path $HugRoot 'core\ClaudeTools.ps1'
    . $claudeModule

    if ($Number -eq 0 -or -not $Note) {
        $result = @{ success = $false; error = "Usage: hug annotate <backup-number> ""note""" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug annotate <backup-number> ""note""" -Type error
        Write-HugOutput "Example: hug annotate 145 ""Fixed memory leak in Note.cpp""" -Type dim
        return
    }

    $result = Add-BackupAnnotation -Number $Number -Note $Note -HistoryPath $historyPath

    if ($script:JsonMode) {
        return $result | ConvertTo-Json -Depth 5
    }

    if ($result.success) {
        Write-HugOutput "Annotation added to backup #$Number" -Type success
    } else {
        Write-HugOutput $result.error -Type error
    }
}

function Invoke-Archive {
    <#
    .SYNOPSIS
        Archives old backups based on retention policy.
    #>
    param(
        [switch]$DryRun,
        [switch]$Force
    )

    $config = Get-HugConfig
    $backupDir = Get-BackupDestination $config
    $historyPath = Get-HistoryPath $backupDir
    $history = @(Get-History $historyPath)

    $keepDaily = $config.archive.keep_daily
    $keepWeekly = $config.archive.keep_weekly

    if (-not $keepDaily) { $keepDaily = 7 }
    if (-not $keepWeekly) { $keepWeekly = 4 }

    $today = Get-Date
    $dailyCutoff = $today.AddDays(-$keepDaily)
    $weeklyCutoff = $today.AddDays(-($keepWeekly * 7))

    $toKeep = @()
    $toArchive = @()
    $weeklyKept = @{}

    foreach ($b in ($history | Sort-Object -Property Number -Descending)) {
        try {
            $backupDate = [DateTime]::ParseExact($b.Date, 'yyyy-MM-dd HH:mm:ss', $null)
        } catch {
            $toKeep += $b
            continue
        }

        if ($backupDate -ge $dailyCutoff) {
            # Keep all daily backups
            $toKeep += $b
        }
        elseif ($backupDate -ge $weeklyCutoff) {
            # Keep one per week
            $weekNum = [int]($backupDate.DayOfYear / 7)
            $weekKey = "$($backupDate.Year)-W$weekNum"
            if (-not $weeklyKept.ContainsKey($weekKey)) {
                $weeklyKept[$weekKey] = $true
                $toKeep += $b
            } else {
                $toArchive += $b
            }
        }
        else {
            # Archive old backups
            $toArchive += $b
        }
    }

    if ($script:JsonMode) {
        $result = @{
            success   = $true
            dryRun    = $DryRun.IsPresent
            toKeep    = $toKeep.Count
            toArchive = $toArchive.Count
            archived  = @($toArchive | ForEach-Object { $_.FileName })
        }
        return $result | ConvertTo-Json -Depth 5
    }

    Write-HugOutput "`n=== Archive ===" -Type header
    Write-HugOutput "Policy: Keep $keepDaily daily, $keepWeekly weekly" -Type dim
    Write-HugOutput "Keeping: $($toKeep.Count) backups" -Type info
    Write-HugOutput "Archiving: $($toArchive.Count) backups" -Type warn

    if ($toArchive.Count -eq 0) {
        Write-HugOutput "Nothing to archive." -Type success
        return
    }

    if ($DryRun) {
        Write-HugOutput "`nWould archive:" -Type warn
        foreach ($b in $toArchive) {
            Write-HugOutput "  #$($b.Number) $($b.FileName)" -Type dim
        }
        Write-HugOutput "`nUse 'hug archive -force' to actually delete." -Type dim
        return
    }

    if (-not $Force) {
        Write-HugOutput "Use 'hug archive -force' to delete old backups." -Type warn
        return
    }

    # Actually delete
    $deleted = 0
    foreach ($b in $toArchive) {
        $zipPath = Join-Path $backupDir $b.FileName
        if (Test-Path $zipPath) {
            Remove-Item $zipPath -Force -ErrorAction SilentlyContinue
            $deleted++
        }
    }

    # Update history
    $newHistory = $toKeep | Sort-Object -Property Number
    Save-History $historyPath $newHistory

    Write-HugOutput "Deleted $deleted old backups." -Type success
}

function Invoke-Diff {
    param(
        [string]$FilePath,
        [int]$Context = 0,
        [switch]$IgnoreWhitespace,
        [switch]$NormalizeWhitespace,
        [switch]$Stats
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $shadowDir = Join-Path $HugRoot 'data\shadow'

    # Use config values as defaults
    $contextLines = if ($Context -gt 0) { $Context } elseif ($config.diff.context_lines) { $config.diff.context_lines } else { 3 }
    $maxLines = if ($config.diff.max_diff_lines) { $config.diff.max_diff_lines } else { 500 }
    $ignoreWs = if ($IgnoreWhitespace) { $true } elseif ($null -ne $config.diff.ignore_whitespace) { $config.diff.ignore_whitespace } else { $false }

    if (-not $FilePath) {
        $result = @{ success = $false; error = "File path required. Usage: hug diff <file>" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Usage: hug diff <file>" -Type error
        Write-HugOutput "Example: hug diff source/noteedit/src/main.cpp" -Type dim
        Write-HugOutput "Options: -context N, -ignore-whitespace, -normalize, -stats" -Type dim
        return
    }

    # Normalize path
    $relPath = $FilePath -replace '\\', '/'
    $fullPath = Join-Path $projectRoot ($relPath -replace '/', '\')
    $safeName = $relPath -replace '[/\\:]', '_'
    $shadowPath = Join-Path $shadowDir $safeName

    # Check files exist
    if (-not (Test-Path $fullPath)) {
        $result = @{ success = $false; error = "File not found: $relPath" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "File not found: $relPath" -Type error
        return
    }

    if (-not (Test-Path $shadowPath)) {
        $result = @{ success = $false; error = "No baseline for: $relPath (file not tracked or no backup yet)" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "No baseline for: $relPath" -Type warn
        Write-HugOutput "File not tracked or no backup created yet." -Type dim
        return
    }

    # Load diff module
    $diffModule = Join-Path $HugRoot 'core\Diff.ps1'
    . $diffModule

    # Check for binary files
    if (Test-BinaryFile $fullPath) {
        $result = @{
            success = $true
            changed = $true
            file = $relPath
            isBinary = $true
            message = "Binary file"
        }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Binary file: $relPath" -Type warn
        return
    }

    $oldText = Get-Content $shadowPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
    $newText = Get-Content $fullPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue

    # Check if identical
    if ($oldText -eq $newText) {
        $result = @{ success = $true; changed = $false; message = "No changes" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "No changes in: $relPath" -Type success
        return
    }

    # Compute diff with options
    $diff = Get-TextDiff -OldText $oldText -NewText $newText -ContextLines $contextLines `
        -IgnoreWhitespace:$ignoreWs -NormalizeWhitespace:$NormalizeWhitespace

    # Get statistics
    $diffStats = Get-DiffStats -Diff $diff

    # Format output
    $formatted = Format-UnifiedDiff -Diff $diff -OldPath "baseline/$relPath" -NewPath "current/$relPath" `
        -ContextLines $contextLines -MaxLines $maxLines

    if ($script:JsonMode) {
        $result = @{
            success    = $true
            changed    = $true
            file       = $relPath
            stats      = $diffStats
            diff       = $formatted
        }
        if ($ignoreWs) { $result.ignoreWhitespace = $true }
        return $result | ConvertTo-Json -Depth 5
    }

    Write-HugOutput "`n=== Diff: $relPath ===" -Type header

    # Show stats if requested or always show summary
    if ($Stats -or $diffStats.additions -gt 0 -or $diffStats.deletions -gt 0) {
        $statsLine = "+$($diffStats.additions) -$($diffStats.deletions)"
        if ($ignoreWs) { $statsLine += " (whitespace ignored)" }
        Write-HugOutput $statsLine -Type info
    }

    foreach ($line in $formatted) {
        $color = switch -Regex ($line) {
            '^\+' { 'success' }
            '^-'  { 'error' }
            '^@@' { 'header' }
            '^Binary' { 'warn' }
            default { 'dim' }
        }
        Write-HugOutput $line -Type $color
    }
    Write-HugOutput ""
}

function Invoke-Log {
    param(
        [switch]$Diffs,
        [switch]$Today,
        [switch]$Clear,
        [string]$FileFilter = '',
        [string]$Since = '',
        [int]$Limit = 0,
        [switch]$GroupBySession
    )

    $config = Get-HugConfig
    $projectRoot = Get-ProjectRoot $config
    $dataDir = Join-Path $HugRoot 'data'
    $changesFile = Join-Path $dataDir 'changes.log'
    $shadowDir = Join-Path $dataDir 'shadow'

    # Config values
    $maxEntries = if ($Limit -gt 0) { $Limit } elseif ($config.log.max_entries) { $config.log.max_entries } else { 100 }
    $truncatePaths = if ($null -ne $config.output.truncate_paths) { $config.output.truncate_paths } else { $true }
    $groupSession = if ($GroupBySession) { $true } elseif ($null -ne $config.log.group_by_session) { $config.log.group_by_session } else { $false }

    # Clear option
    if ($Clear) {
        if (Test-Path $changesFile) {
            '' | Set-Content $changesFile -Encoding UTF8
        }
        # Clear shadow copies
        if (Test-Path $shadowDir) {
            Get-ChildItem $shadowDir -File | Remove-Item -Force -ErrorAction SilentlyContinue
        }
        $result = @{ success = $true; message = "Changes log cleared" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "Changes log cleared." -Type success
        return
    }

    # Read changes
    $changes = @()
    if (Test-Path $changesFile) {
        $changes = @(Get-Content $changesFile -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ -match '\S' })
    }

    if ($changes.Count -eq 0) {
        $result = @{ success = $true; changes = @(); count = 0; message = "No pending changes" }
        if ($script:JsonMode) { return $result | ConvertTo-Json }
        Write-HugOutput "No pending changes." -Type dim
        return
    }

    # Parse changes
    $parsed = @()
    foreach ($line in $changes) {
        if ($line -match '^\[(\d{2}:\d{2}:\d{2})\]\s+(NEW|CHANGED|DELETED):\s+(.+?)(?:\s+\(([^)]+)\))?$') {
            $filePath = $matches[3]

            # Apply file filter
            if ($FileFilter -and $filePath -notlike "*$FileFilter*") {
                continue
            }

            # Truncate paths if configured
            $displayPath = $filePath
            if ($truncatePaths) {
                # Remove common prefixes for cleaner display
                $displayPath = $filePath -replace '^source/', 's/'
                $displayPath = $displayPath -replace '^docs/', 'd/'
            }

            $parsed += @{
                Time        = $matches[1]
                Action      = $matches[2]
                File        = $filePath
                DisplayFile = $displayPath
                Info        = $matches[4]
                RawLine     = $line
            }
        }
    }

    # Apply time filter (-since)
    if ($Since) {
        $now = Get-Date
        $sinceTime = $null

        # Parse -since value (e.g., "2h", "30m", "1d")
        if ($Since -match '^(\d+)([hmd])$') {
            $value = [int]$matches[1]
            switch ($matches[2]) {
                'h' { $sinceTime = $now.AddHours(-$value) }
                'm' { $sinceTime = $now.AddMinutes(-$value) }
                'd' { $sinceTime = $now.AddDays(-$value) }
            }
        }

        if ($sinceTime) {
            $sinceTimeStr = $sinceTime.ToString('HH:mm:ss')
            # Only filter if same day (time-only comparison)
            $parsed = $parsed | Where-Object { $_.Time -ge $sinceTimeStr }
        }
    }

    # Filter for today (based on file modification if possible)
    if ($Today) {
        $todayStart = (Get-Date).Date.ToString('HH:mm:ss')
        # Since we only have time, assume all entries are from today
        # In future: add date to log format
    }

    # Apply limit
    $totalCount = $parsed.Count
    $truncated = $false
    if ($parsed.Count -gt $maxEntries) {
        $parsed = $parsed | Select-Object -Last $maxEntries
        $truncated = $true
    }

    # Group by session (changes within 5 minutes = same session)
    $sessions = @()
    if ($groupSession -and $parsed.Count -gt 0) {
        $currentSession = @{
            StartTime = $parsed[0].Time
            EndTime   = $parsed[0].Time
            Changes   = @($parsed[0])
        }

        for ($i = 1; $i -lt $parsed.Count; $i++) {
            $prevTime = [datetime]::ParseExact($parsed[$i-1].Time, 'HH:mm:ss', $null)
            $currTime = [datetime]::ParseExact($parsed[$i].Time, 'HH:mm:ss', $null)
            $gap = ($currTime - $prevTime).TotalMinutes

            if ($gap -gt 5) {
                # New session
                $sessions += $currentSession
                $currentSession = @{
                    StartTime = $parsed[$i].Time
                    EndTime   = $parsed[$i].Time
                    Changes   = @($parsed[$i])
                }
            } else {
                # Same session
                $currentSession.EndTime = $parsed[$i].Time
                $currentSession.Changes += $parsed[$i]
            }
        }
        $sessions += $currentSession
    }

    # Build result
    if ($script:JsonMode) {
        $result = @{
            success    = $true
            totalCount = $totalCount
            count      = $parsed.Count
            truncated  = $truncated
        }

        if ($groupSession) {
            $result.sessions = @()
            foreach ($sess in $sessions) {
                $result.sessions += @{
                    startTime = $sess.StartTime
                    endTime   = $sess.EndTime
                    count     = $sess.Changes.Count
                    changes   = $sess.Changes | ForEach-Object {
                        @{
                            time   = $_.Time
                            action = $_.Action
                            file   = $_.DisplayFile
                            info   = $_.Info
                        }
                    }
                }
            }
        } else {
            $result.changes = $parsed | ForEach-Object {
                @{
                    time   = $_.Time
                    action = $_.Action
                    file   = $_.DisplayFile
                    info   = $_.Info
                }
            }
        }

        if ($truncated) {
            $result.truncatedCount = $totalCount - $parsed.Count
        }

        return $result | ConvertTo-Json -Depth 5
    }

    # Console output
    $countInfo = if ($truncated) { "$($parsed.Count) of $totalCount" } else { "$($parsed.Count)" }
    Write-HugOutput "`n=== Pending Changes ($countInfo) ===" -Type header

    if ($FileFilter) {
        Write-HugOutput "Filter: *$FileFilter*" -Type dim
    }

    if ($groupSession -and $sessions.Count -gt 0) {
        foreach ($sess in $sessions) {
            Write-HugOutput "`n[$($sess.StartTime) - $($sess.EndTime)] Session ($($sess.Changes.Count) changes)" -Type header
            foreach ($change in $sess.Changes) {
                $color = switch ($change.Action) {
                    'NEW'     { 'success' }
                    'CHANGED' { 'warn' }
                    'DELETED' { 'error' }
                    default   { 'info' }
                }
                $info = if ($change.Info) { " ($($change.Info))" } else { '' }
                Write-HugOutput "  $($change.Action): $($change.DisplayFile)$info" -Type $color
            }
        }
    } else {
        foreach ($change in $parsed) {
            $color = switch ($change.Action) {
                'NEW'     { 'success' }
                'CHANGED' { 'warn' }
                'DELETED' { 'error' }
                default   { 'info' }
            }
            $info = if ($change.Info) { " ($($change.Info))" } else { '' }
            Write-HugOutput "[$($change.Time)] $($change.Action): $($change.DisplayFile)$info" -Type $color

            # Show diff if requested
            if ($Diffs -and $change.Action -eq 'CHANGED') {
                $safeName = $change.File -replace '[/\\:]', '_'
                $shadowPath = Join-Path $shadowDir $safeName
                $currentPath = Join-Path $projectRoot ($change.File -replace '/', '\')

                if ((Test-Path $shadowPath) -and (Test-Path $currentPath)) {
                    $diffModule = Join-Path $HugRoot 'core\Diff.ps1'
                    if (Test-Path $diffModule) {
                        . $diffModule

                        $oldText = Get-Content $shadowPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
                        $newText = Get-Content $currentPath -Raw -Encoding UTF8 -ErrorAction SilentlyContinue

                        if ($oldText -and $newText) {
                            $diff = Get-TextDiff -OldText $oldText -NewText $newText
                            $formatted = Format-UnifiedDiff -Diff $diff -OldPath "old/$($change.File)" -NewPath "new/$($change.File)" -MaxLines 50

                            if ($formatted.Count -gt 2) {
                                Write-HugOutput "  ---" -Type dim
                                foreach ($diffLine in $formatted | Select-Object -Skip 2) {
                                    $diffColor = switch -Regex ($diffLine) {
                                        '^\+' { 'success' }
                                        '^-'  { 'error' }
                                        '^@@' { 'header' }
                                        default { 'dim' }
                                    }
                                    Write-HugOutput "  $diffLine" -Type $diffColor
                                }
                                Write-HugOutput "  ---" -Type dim
                            }
                        }
                    }
                }
            }
        }
    }

    if ($truncated) {
        Write-HugOutput "`n... and $($totalCount - $parsed.Count) more (use -limit to see more)" -Type dim
    }
    Write-HugOutput ""
}

# ============================================================
# MAIN
# ============================================================

# Set JSON mode
$script:JsonMode = $json.IsPresent

# Help
if ($help -or $h -or $Command -eq '-help' -or $Command -eq '-h' -or $Command -eq 'help') {
    Show-Help
    exit 0
}

# Dispatch commands
switch ($Command) {
    'backup' {
        $desc = if ($Args.Count -gt 0) { $Args[0] } else { '' }
        $auto = $Args -contains '-auto'
        Invoke-Backup -Description $desc -Auto:$auto
    }

    'list' {
        $last = 0
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-last' -and $i + 1 -lt $Args.Count) {
                $last = [int]$Args[$i + 1]
            }
        }
        Invoke-List -Last $last
    }

    'restore' {
        $num = 0
        $preview = $Args -contains '-preview'
        foreach ($a in $Args) {
            if ($a -match '^\d+$') { $num = [int]$a }
        }
        Invoke-Restore -Number $num -Preview:$preview
    }

    'status' {
        Invoke-Status
    }

    'start' {
        Invoke-WatcherStart
    }

    'stop' {
        Invoke-WatcherStop
    }

    'log' {
        $diffs = $Args -contains '-diffs'
        $today = $Args -contains '-today'
        $clear = $Args -contains '-clear'
        $groupSession = $Args -contains '-group'
        $fileFilter = ''
        $since = ''
        $limit = 0

        for ($i = 0; $i -lt $Args.Count; $i++) {
            switch ($Args[$i]) {
                '-file' {
                    if ($i + 1 -lt $Args.Count) {
                        $fileFilter = $Args[$i + 1]
                        $i++
                    }
                }
                '-since' {
                    if ($i + 1 -lt $Args.Count) {
                        $since = $Args[$i + 1]
                        $i++
                    }
                }
                '-limit' {
                    if ($i + 1 -lt $Args.Count) {
                        $limit = [int]$Args[$i + 1]
                        $i++
                    }
                }
            }
        }

        Invoke-Log -Diffs:$diffs -Today:$today -Clear:$clear -FileFilter $fileFilter -Since $since -Limit $limit -GroupBySession:$groupSession
    }

    'diff' {
        $filePath = ''
        $context = 0
        $ignoreWs = $Args -contains '-ignore-whitespace'
        $normalizeWs = $Args -contains '-normalize'
        $stats = $Args -contains '-stats'

        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-context' -and $i + 1 -lt $Args.Count) {
                $context = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -notlike '-*' -and -not $filePath) {
                $filePath = $Args[$i]
            }
        }

        Invoke-Diff -FilePath $filePath -Context $context -IgnoreWhitespace:$ignoreWs -NormalizeWhitespace:$normalizeWs -Stats:$stats
    }

    'analyze' {
        $filePath = ''
        $verbose = $Args -contains '-verbose' -or $Args -contains '-v'
        $all = $Args -contains '-all'

        foreach ($a in $Args) {
            if ($a -notlike '-*' -and -not $filePath) {
                $filePath = $a
            }
        }

        Invoke-Analyze -FilePath $filePath -Verbose:$verbose -All:$all
    }

    # --------------------------------------------------------
    # BACKUP INTELLIGENCE COMMANDS
    # --------------------------------------------------------

    'compare' {
        $from = 0
        $to = 0
        foreach ($a in $Args) {
            if ($a -match '^\d+$') {
                if ($from -eq 0) { $from = [int]$a }
                else { $to = [int]$a }
            }
        }
        Invoke-Compare -From $from -To $to
    }

    'bisect' {
        $from = 0
        $to = 0
        $filePath = ''
        foreach ($a in $Args) {
            if ($a -match '^\d+$') {
                if ($from -eq 0) { $from = [int]$a }
                elseif ($to -eq 0) { $to = [int]$a }
            }
            elseif ($a -notlike '-*') {
                $filePath = $a
            }
        }
        Invoke-Bisect -From $from -To $to -FilePath $filePath
    }

    'impact' {
        $backupNumber = 0
        $filePath = ''
        $lookAhead = 5
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-lookahead' -and $i + 1 -lt $Args.Count) {
                $lookAhead = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -match '^\d+$' -and $backupNumber -eq 0) {
                $backupNumber = [int]$Args[$i]
            }
            elseif ($Args[$i] -notlike '-*') {
                $filePath = $Args[$i]
            }
        }
        Invoke-Impact -BackupNumber $backupNumber -FilePath $filePath -LookAhead $lookAhead
    }

    'checkpoint' {
        $action = 'list'
        $number = 0
        $label = ''
        $remove = $Args -contains '-remove'

        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-remove') {
                $action = 'remove'
            }
            elseif ($Args[$i] -match '^\d+$') {
                $number = [int]$Args[$i]
                if (-not $remove) { $action = 'add' }
            }
            elseif ($Args[$i] -notlike '-*' -and $number -gt 0) {
                $label = $Args[$i]
            }
        }

        Invoke-Checkpoint -Action $action -Number $number -Label $label
    }

    'regressions' {
        $lastN = 10
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-last' -and $i + 1 -lt $Args.Count) {
                $lastN = [int]$Args[$i + 1]
            }
        }
        Invoke-Regressions -LastN $lastN
    }

    'report' {
        $days = 7
        $summary = $Args -contains '-summary'
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-days' -and $i + 1 -lt $Args.Count) {
                $days = [int]$Args[$i + 1]
            }
        }
        Invoke-Report -Days $days -Summary:$summary
    }

    'archive' {
        $dryRun = $Args -contains '-dry-run'
        $force = $Args -contains '-force'
        Invoke-Archive -DryRun:$dryRun -Force:$force
    }

    # --------------------------------------------------------
    # CLAUDE INTEGRATION COMMANDS
    # --------------------------------------------------------

    'context' {
        $filePath = ''
        $depth = 10
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-depth' -and $i + 1 -lt $Args.Count) {
                $depth = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -notlike '-*' -and -not $filePath) {
                $filePath = $Args[$i]
            }
        }
        Invoke-Context -FilePath $filePath -Depth $depth
    }

    'suggest' {
        $backups = 10
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-backups' -and $i + 1 -lt $Args.Count) {
                $backups = [int]$Args[$i + 1]
            }
        }
        Invoke-Suggest -Backups $backups
    }

    'hotspots' {
        $backups = 20
        $threshold = 3
        for ($i = 0; $i -lt $Args.Count; $i++) {
            switch ($Args[$i]) {
                '-backups' {
                    if ($i + 1 -lt $Args.Count) {
                        $backups = [int]$Args[$i + 1]
                        $i++
                    }
                }
                '-threshold' {
                    if ($i + 1 -lt $Args.Count) {
                        $threshold = [int]$Args[$i + 1]
                        $i++
                    }
                }
            }
        }
        Invoke-Hotspots -Backups $backups -Threshold $threshold
    }

    'history' {
        $filePath = ''
        $limit = 50
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-limit' -and $i + 1 -lt $Args.Count) {
                $limit = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -notlike '-*' -and -not $filePath) {
                $filePath = $Args[$i]
            }
        }
        Invoke-History -FilePath $filePath -Limit $limit
    }

    'summary' {
        Invoke-Summary
    }

    'related' {
        $filePath = ''
        $backups = 20
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-backups' -and $i + 1 -lt $Args.Count) {
                $backups = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -notlike '-*' -and -not $filePath) {
                $filePath = $Args[$i]
            }
        }
        Invoke-Related -FilePath $filePath -Backups $backups
    }

    'search' {
        $pattern = ''
        $limit = 20
        for ($i = 0; $i -lt $Args.Count; $i++) {
            if ($Args[$i] -eq '-limit' -and $i + 1 -lt $Args.Count) {
                $limit = [int]$Args[$i + 1]
                $i++
            }
            elseif ($Args[$i] -notlike '-*' -and -not $pattern) {
                $pattern = $Args[$i]
            }
        }
        Invoke-Search -Pattern $pattern -Limit $limit
    }

    'annotate' {
        $number = 0
        $note = ''
        foreach ($a in $Args) {
            if ($a -match '^\d+$' -and $number -eq 0) {
                $number = [int]$a
            }
            elseif ($a -notlike '-*' -and $number -gt 0) {
                $note = $a
            }
        }
        Invoke-Annotate -Number $number -Note $note
    }

    'config' {
        $config = Get-HugConfig
        if ($script:JsonMode) {
            $config | ConvertTo-Json -Depth 5
        } else {
            Write-HugOutput "`n=== Configuration ===" -Type header
            Write-HugOutput ($config | ConvertTo-Json -Depth 3)
        }
    }

    'init' {
        $setupScript = Join-Path $HugRoot 'core\Setup.ps1'
        if (-not (Test-Path $setupScript)) {
            Write-HugOutput "Setup module not found: $setupScript" -Type error
            exit 1
        }

        # Parse init-specific arguments
        $initLanguage = ''
        $initBackupPath = ''
        $initSkipClaudeMd = $false
        $initNoWatcher = $false

        for ($i = 0; $i -lt $Args.Count; $i++) {
            switch ($Args[$i]) {
                '-Language' {
                    if ($i + 1 -lt $Args.Count) {
                        $initLanguage = $Args[$i + 1]
                        $i++
                    }
                }
                '-BackupPath' {
                    if ($i + 1 -lt $Args.Count) {
                        $initBackupPath = $Args[$i + 1]
                        $i++
                    }
                }
                '-SkipClaudeMd' { $initSkipClaudeMd = $true }
                '-NoWatcher' { $initNoWatcher = $true }
            }
        }

        # Build parameter hashtable
        $setupParams = @{
            HugRoot = $HugRoot
            JsonMode = $script:JsonMode
            NonInteractive = $script:JsonMode  # JSON mode implies non-interactive
        }
        if ($initLanguage) { $setupParams.Language = $initLanguage }
        if ($initBackupPath) { $setupParams.BackupPath = $initBackupPath }
        if ($initSkipClaudeMd) { $setupParams.SkipClaudeMd = $true }
        if ($initNoWatcher) { $setupParams.NoWatcher = $true }

        $result = & $setupScript @setupParams

        # Handle result
        if ($script:JsonMode) {
            # Output is already JSON from Setup.ps1
            Write-Output $result
        } else {
            if ($result -and $result.success -and $result.startWatcher) {
                Invoke-WatcherStart
            }
        }
    }

    default {
        if (-not $Command) {
            Show-Help
        } else {
            Write-HugOutput "Unknown command: $Command" -Type error
            Write-HugOutput "Use 'hug-help' for help." -Type dim
        }
    }
}
