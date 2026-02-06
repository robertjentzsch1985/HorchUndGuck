#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Watcher Module

.DESCRIPTION
    Monitors files for changes based on size changes.
    Supports duplicate filter and configurable folders/extensions.
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$ConfigPath,

    [Parameter(Mandatory = $true)]
    [string]$DataPath
)

$ErrorActionPreference = 'Stop'

# ============================================================
# INIT
# ============================================================

# Load config
$config = Get-Content $ConfigPath -Raw | ConvertFrom-Json
$projectRoot = (Resolve-Path (Join-Path (Split-Path $ConfigPath -Parent) "..\$($config.project.root)")).Path

# Paths
$StateFile = Join-Path $DataPath 'state.json'
$ChangesFile = Join-Path $DataPath 'changes.log'
$PidFile = Join-Path $DataPath 'watcher.pid'
$ShadowDir = Join-Path $DataPath 'shadow'

# Create shadow directory
if (-not (Test-Path $ShadowDir)) {
    New-Item -ItemType Directory -Path $ShadowDir -Force | Out-Null
}

# Text extensions for diff (binary files are skipped)
$TextExtensions = @('.cpp', '.hpp', '.h', '.c', '.json', '.md', '.txt', '.jxs', '.xml', '.js', '.css', '.html')

# Watch configuration
$WatchFolders = @()
foreach ($f in $config.watch.folders) {
    $path = Join-Path $projectRoot $f.path
    if (Test-Path $path) {
        $WatchFolders += @{
            Path      = $path
            Recursive = $f.recursive
        }
    }
}

$ExcludeFolders = $config.watch.exclude_folders
$WatchExtensions = $config.watch.extensions
$ExcludePatterns = $config.watch.exclude_patterns
$IntervalSeconds = $config.watch.interval_seconds
$DuplicateTimeout = $config.duplicate_filter.timeout_seconds
$MaxFileSizeKB = $config.watch.max_file_size_kb

# ============================================================
# FUNCTIONS
# ============================================================

function Get-WatchedFiles {
    $files = @{}

    foreach ($folder in $WatchFolders) {
        if (-not (Test-Path $folder.Path)) { continue }

        $params = @{
            LiteralPath   = $folder.Path
            File          = $true
            Force         = $true
            ErrorAction   = 'SilentlyContinue'
        }
        if ($folder.Recursive) {
            $params['Recurse'] = $true
        }

        Get-ChildItem @params | ForEach-Object {
            # Check extension
            $ext = $_.Extension.ToLower()
            if ($ext -notin $WatchExtensions) { return }

            # Check exclude patterns
            foreach ($pattern in $ExcludePatterns) {
                if ($_.Name -like $pattern) { return }
            }

            # Check exclude folders
            $relPath = $_.FullName.Substring($projectRoot.Length).TrimStart('\', '/')
            foreach ($excludeFolder in $ExcludeFolders) {
                if ($relPath -like "$excludeFolder*" -or $relPath -like "$excludeFolder\*") { return }
            }

            # Check size limit
            if ($_.Length -gt ($MaxFileSizeKB * 1024)) { return }

            # Relative path as key
            $rel = $relPath -replace '\\', '/'
            $files[$rel] = $_.Length
        }
    }

    return $files
}

function Test-IsDuplicate {
    param($file, $newSize, $lastChange)

    if ($lastChange.ContainsKey($file)) {
        $last = $lastChange[$file]
        $timeDiff = (Get-Date) - $last.Time

        if ($last.Size -eq $newSize -and $timeDiff.TotalSeconds -lt $DuplicateTimeout) {
            return $true
        }
    }
    return $false
}

function Save-LastChange {
    param($file, $newSize, [ref]$lastChange)

    $lastChange.Value[$file] = @{
        Size = $newSize
        Time = Get-Date
    }
}

function Save-Shadow {
    <#
    .SYNOPSIS
        Saves a copy of the file as baseline for diff.
        Only creates shadow if one doesn't exist yet (preserves old version).
    #>
    param(
        [string]$RelPath,
        [switch]$Force  # Force update even if exists
    )

    # Only save text files
    $ext = [System.IO.Path]::GetExtension($RelPath).ToLower()
    if ($ext -notin $TextExtensions) { return }

    $fullPath = Join-Path $projectRoot ($RelPath -replace '/', '\')
    if (-not (Test-Path $fullPath)) { return }

    # Create shadow path (flatten structure to avoid conflicts)
    $safeName = $RelPath -replace '[/\\:]', '_'
    $shadowPath = Join-Path $ShadowDir $safeName

    # Only create if doesn't exist (unless Force)
    if ((Test-Path $shadowPath) -and -not $Force) { return }

    try {
        Copy-Item -LiteralPath $fullPath -Destination $shadowPath -Force -ErrorAction SilentlyContinue
    } catch {
        # Ignore copy errors (file might be locked)
    }
}

function Remove-Shadow {
    <#
    .SYNOPSIS
        Removes shadow copy when file is deleted.
    #>
    param([string]$RelPath)

    $safeName = $RelPath -replace '[/\\:]', '_'
    $shadowPath = Join-Path $ShadowDir $safeName

    if (Test-Path $shadowPath) {
        Remove-Item $shadowPath -Force -ErrorAction SilentlyContinue
    }
}

# ============================================================
# MAIN LOGIC
# ============================================================

Write-Host "=== Horch&Guck Watcher ===" -ForegroundColor Cyan
Write-Host "Project: $($config.project.name)" -ForegroundColor Gray
Write-Host "Root: $projectRoot" -ForegroundColor Gray
Write-Host "Interval: ${IntervalSeconds}s" -ForegroundColor Gray
Write-Host "Duplicate timeout: ${DuplicateTimeout}s" -ForegroundColor Gray
Write-Host "Watching: $($WatchFolders.Count) folders" -ForegroundColor Gray
Write-Host "Ctrl+C to stop" -ForegroundColor DarkGray
Write-Host ""

# Load or initialize state
$state = @{}
if (Test-Path $StateFile) {
    try {
        $content = Get-Content $StateFile -Raw -Encoding UTF8
        if ($content) {
            $loaded = $content | ConvertFrom-Json
            $loaded.PSObject.Properties | ForEach-Object {
                $state[$_.Name] = $_.Value
            }
        }
    } catch {
        # Restart fresh
    }
}

# Last changes (for duplicate detection)
$lastChange = @{}

# Initial measurement
if ($state.Count -eq 0) {
    Write-Host "Initializing file state..." -ForegroundColor Yellow
    $state = Get-WatchedFiles
    $state | ConvertTo-Json -Depth 2 | Set-Content $StateFile -Encoding UTF8
    Write-Host "  $($state.Count) files captured" -ForegroundColor Gray

    # Create initial shadow copies for all files (baseline)
    Write-Host "Creating baseline shadows..." -ForegroundColor Yellow
    $shadowCount = 0
    foreach ($file in $state.Keys) {
        Save-Shadow $file -Force
        $shadowCount++
    }
    Write-Host "  $shadowCount shadow copies created" -ForegroundColor Gray
}

# Watcher loop
while ($true) {
    Start-Sleep -Seconds $IntervalSeconds

    $current = Get-WatchedFiles
    $changes = [System.Collections.ArrayList]::new()
    $timestamp = Get-Date -Format 'HH:mm:ss'

    # Changed or new files
    foreach ($file in $current.Keys) {
        $newSize = $current[$file]
        $oldSize = if ($state.ContainsKey($file)) { $state[$file] } else { -1 }

        if ($oldSize -eq -1) {
            # New file
            $msg = "[$timestamp] NEW: $file ($newSize bytes)"
            [void]$changes.Add($msg)
            Write-Host $msg -ForegroundColor Green
            Save-LastChange $file $newSize ([ref]$lastChange)
        }
        elseif ($newSize -ne $oldSize) {
            # Size changed - duplicate check
            if (-not (Test-IsDuplicate $file $newSize $lastChange)) {
                # Save shadow BEFORE logging (captures old version)
                Save-Shadow $file

                $diff = $newSize - $oldSize
                $diffStr = if ($diff -gt 0) { "+$diff" } else { "$diff" }
                $msg = "[$timestamp] CHANGED: $file ($diffStr bytes)"
                [void]$changes.Add($msg)
                Write-Host $msg -ForegroundColor Yellow
                Save-LastChange $file $newSize ([ref]$lastChange)
            }
        }
    }

    # Deleted files
    foreach ($file in $state.Keys) {
        if (-not $current.ContainsKey($file)) {
            $msg = "[$timestamp] DELETED: $file"
            [void]$changes.Add($msg)
            Write-Host $msg -ForegroundColor Red

            # Remove shadow copy
            Remove-Shadow $file

            if ($lastChange.ContainsKey($file)) {
                $lastChange.Remove($file)
            }
        }
    }

    # Save changes
    if ($changes.Count -gt 0) {
        # Append to changes log
        $changes | Add-Content $ChangesFile -Encoding UTF8

        # Update state
        $state = $current
        $state | ConvertTo-Json -Depth 2 | Set-Content $StateFile -Encoding UTF8
    }
}
