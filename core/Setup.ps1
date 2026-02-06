#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck - Setup/Init Module

.DESCRIPTION
    Detects project type, loads appropriate preset, creates configuration.
    Interactive wizard for first-time setup.

    For Claude/automated use, all decisions can be passed via parameters:
    - Language detection ambiguous? Use -Language cpp
    - Custom backup path? Use -BackupPath "../MyBackup"

.EXAMPLE
    # Interactive (human)
    Setup.ps1 -HugRoot "."

    # Non-interactive (Claude) - auto-detect
    Setup.ps1 -HugRoot "." -NonInteractive -JsonMode

    # Non-interactive with explicit language (when auto-detect is ambiguous)
    Setup.ps1 -HugRoot "." -NonInteractive -JsonMode -Language cpp
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$HugRoot,

    [switch]$JsonMode,
    [switch]$NonInteractive,

    # Direct parameters for Claude (skip interactive prompts)
    [string]$Language,          # e.g., "cpp", "python", "javascript"
    [string]$BackupPath,        # e.g., "../Backup"
    [switch]$SkipClaudeMd,      # Don't modify CLAUDE.md
    [switch]$NoWatcher          # Don't start watcher after setup
)

$ErrorActionPreference = 'Stop'

# Progress tracking for resumable setup
$script:ProgressFile = Join-Path $HugRoot 'data\setup_progress.json'
$script:Progress = @{
    started = $null
    language_selected = $null
    backup_path_set = $null
    config_saved = $false
    claude_md_updated = $false
    completed = $false
}

# ============================================================
# HELPER FUNCTIONS
# ============================================================

function Write-Setup {
    param([string]$Message, [string]$Type = 'info')
    if ($JsonMode) { return }

    $colors = @{
        'info'    = 'White'
        'success' = 'Green'
        'warn'    = 'Yellow'
        'error'   = 'Red'
        'header'  = 'Cyan'
        'dim'     = 'DarkGray'
        'prompt'  = 'Magenta'
    }
    Write-Host $Message -ForegroundColor $colors[$Type]
}

function Write-JsonResult {
    <#
    .SYNOPSIS
        Output structured JSON result for Claude
    #>
    param(
        [bool]$Success,
        [string]$Error = '',
        [string]$Message = '',
        [string]$Hint = '',
        [array]$Candidates = @(),
        [hashtable]$Data = @{}
    )

    $result = @{
        success = $Success
    }

    if ($Error) { $result.error = $Error }
    if ($Message) { $result.message = $Message }
    if ($Hint) { $result.hint = $Hint }
    if ($Candidates.Count -gt 0) { $result.candidates = $Candidates }
    if ($Data.Count -gt 0) {
        foreach ($key in $Data.Keys) {
            $result[$key] = $Data[$key]
        }
    }

    return $result | ConvertTo-Json -Depth 5
}

function Save-Progress {
    <#
    .SYNOPSIS
        Save setup progress for resumable setup
    #>
    param([hashtable]$Progress)

    $dataDir = Join-Path $HugRoot 'data'
    if (-not (Test-Path $dataDir)) {
        New-Item -Path $dataDir -ItemType Directory -Force | Out-Null
    }

    $Progress.last_updated = (Get-Date).ToString('o')
    $Progress | ConvertTo-Json -Depth 3 | Set-Content $script:ProgressFile -Encoding UTF8
}

function Get-Progress {
    <#
    .SYNOPSIS
        Load previous setup progress (if any)
    #>
    if (Test-Path $script:ProgressFile) {
        try {
            return Get-Content $script:ProgressFile -Raw | ConvertFrom-Json
        } catch {
            return $null
        }
    }
    return $null
}

function Clear-Progress {
    <#
    .SYNOPSIS
        Clear progress file after successful completion
    #>
    if (Test-Path $script:ProgressFile) {
        Remove-Item $script:ProgressFile -Force
    }
}

function Get-UserChoice {
    param(
        [string]$Prompt,
        [string]$Default = 'Y',
        [string[]]$Options = @('Y', 'N')
    )

    if ($NonInteractive) { return $Default }

    $optStr = ($Options -join '/') -replace $Default, "[$Default]"
    Write-Host "$Prompt ($optStr): " -ForegroundColor Magenta -NoNewline
    $input = Read-Host
    if (-not $input) { return $Default }
    return $input.ToUpper()
}

function Get-UserInput {
    param(
        [string]$Prompt,
        [string]$Default = ''
    )

    if ($NonInteractive) { return $Default }

    $defaultStr = if ($Default) { " [$Default]" } else { '' }
    Write-Host "${Prompt}${defaultStr}: " -ForegroundColor Magenta -NoNewline
    $input = Read-Host
    if (-not $input) { return $Default }
    return $input
}

# ============================================================
# DETECTION FUNCTIONS
# ============================================================

function Get-ProjectRoot {
    # Project root is parent of HugRoot
    return (Resolve-Path (Join-Path $HugRoot '..')).Path
}

function Get-AvailablePresets {
    $presetsDir = Join-Path $HugRoot 'config\presets'
    $presets = @{}

    if (Test-Path $presetsDir) {
        Get-ChildItem $presetsDir -Filter '*.json' | ForEach-Object {
            try {
                $content = Get-Content $_.FullName -Raw | ConvertFrom-Json
                $presets[$content.id] = @{
                    Path = $_.FullName
                    Data = $content
                }
            } catch { }
        }
    }

    return $presets
}

function Find-ProjectType {
    param([string]$ProjectRoot, [hashtable]$Presets)

    $detected = @()

    foreach ($id in $Presets.Keys) {
        $preset = $Presets[$id].Data
        if (-not $preset.detection) { continue }

        $score = 0
        $hasIndicator = $false

        # Check for indicator files (HIGH weight - these are definitive)
        # e.g., package.json, CMakeLists.txt, Cargo.toml
        foreach ($pattern in $preset.detection.files) {
            $found = Get-ChildItem $ProjectRoot -Filter $pattern -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($found) {
                $score += 20
                $hasIndicator = $true
            }
        }

        # Check for source file extensions (LOW weight - these could be helper scripts)
        # e.g., .py files in a C++ project are likely build scripts, not the main language
        foreach ($ext in $preset.detection.extensions) {
            $pattern = "*$ext"
            $found = Get-ChildItem $ProjectRoot -Filter $pattern -File -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($found) { $score += 3 }
        }

        if ($score -gt 0) {
            $detected += @{
                Id = $id
                Name = $preset.name
                Score = $score
                HasIndicator = $hasIndicator
            }
        }
    }

    # Sort by score descending (use script block for hashtables)
    return $detected | Sort-Object { $_.Score } -Descending
}

function Test-AmbiguousDetection {
    <#
    .SYNOPSIS
        Check if detection result is ambiguous (multiple candidates, close scores)
    .RETURNS
        Hashtable with: IsAmbiguous, Candidates (top candidates that are close)
    #>
    param([array]$Detected)

    if ($Detected.Count -le 1) {
        return @{ IsAmbiguous = $false; Candidates = @() }
    }

    $top = $Detected[0]
    $candidates = @($top)

    # Find other candidates within 10 points of the top score
    # or candidates that also have an indicator file
    for ($i = 1; $i -lt $Detected.Count; $i++) {
        $current = $Detected[$i]
        $scoreDiff = $top.Score - $current.Score

        # Include if: close score OR both have indicator files
        if ($scoreDiff -le 10 -or ($top.HasIndicator -and $current.HasIndicator)) {
            $candidates += $current
        }
    }

    # Ambiguous if more than one serious candidate
    $isAmbiguous = $candidates.Count -gt 1

    return @{
        IsAmbiguous = $isAmbiguous
        Candidates = $candidates
    }
}

function Get-ProjectName {
    param([string]$ProjectRoot)

    # Try common config files
    $configFiles = @(
        @{ File = 'package.json'; Key = 'name' },
        @{ File = 'Cargo.toml'; Pattern = 'name\s*=\s*"([^"]+)"' },
        @{ File = 'setup.py'; Pattern = 'name\s*=\s*[''"]([^''"]+)[''"]' },
        @{ File = 'pyproject.toml'; Pattern = 'name\s*=\s*"([^"]+)"' }
    )

    foreach ($cfg in $configFiles) {
        $path = Join-Path $ProjectRoot $cfg.File
        if (Test-Path $path) {
            $content = Get-Content $path -Raw -ErrorAction SilentlyContinue
            if ($cfg.Key) {
                try {
                    $json = $content | ConvertFrom-Json
                    if ($json.$($cfg.Key)) { return $json.$($cfg.Key) }
                } catch { }
            }
            elseif ($cfg.Pattern -and $content -match $cfg.Pattern) {
                return $matches[1]
            }
        }
    }

    # Fallback to folder name
    return Split-Path $ProjectRoot -Leaf
}

function Find-SourceFolders {
    param([string]$ProjectRoot, [array]$CandidateFolders)

    $found = @()
    foreach ($folder in $CandidateFolders) {
        $path = Join-Path $ProjectRoot $folder
        if (Test-Path $path -PathType Container) {
            $found += $folder
        }
    }
    return $found
}

# ============================================================
# CONFIG GENERATION
# ============================================================

function New-ConfigFromPreset {
    param(
        [string]$ProjectRoot,
        [string]$ProjectName,
        [hashtable]$Preset,
        [string]$BackupDestination = '../Backup'
    )

    $presetData = $Preset.Data

    # Find which folders actually exist
    $watchFolders = @()
    foreach ($folder in $presetData.watch.folders) {
        $path = Join-Path $ProjectRoot $folder
        if (Test-Path $path -PathType Container) {
            $watchFolders += @{ path = $folder; recursive = $true }
        }
    }

    # If no preset folders found, scan for common patterns
    if ($watchFolders.Count -eq 0) {
        $commonFolders = @('src', 'source', 'lib', 'app', 'docs')
        foreach ($folder in $commonFolders) {
            $path = Join-Path $ProjectRoot $folder
            if (Test-Path $path -PathType Container) {
                $watchFolders += @{ path = $folder; recursive = $true }
            }
        }
    }

    # Still nothing? Watch root (but not recursively for safety)
    if ($watchFolders.Count -eq 0) {
        $watchFolders += @{ path = '.'; recursive = $false }
    }

    # Build backup folders list
    $backupFolders = @()
    foreach ($folder in $presetData.backup.folders) {
        $path = Join-Path $ProjectRoot $folder
        if (Test-Path $path -PathType Container) {
            $backupFolders += $folder
        }
    }

    # Find backup files that exist
    $backupFiles = @()
    foreach ($pattern in $presetData.backup.files) {
        if ($pattern -match '\*') {
            # It's a pattern, check if any match
            $matches = Get-ChildItem $ProjectRoot -Filter $pattern -File -ErrorAction SilentlyContinue
            foreach ($m in $matches) {
                $backupFiles += $m.Name
            }
        } else {
            $path = Join-Path $ProjectRoot $pattern
            if (Test-Path $path) {
                $backupFiles += $pattern
            }
        }
    }

    # Always include common files if they exist
    $commonFiles = @('README.md', 'LICENSE', 'CLAUDE.md', 'CODING_RULES.md')
    foreach ($f in $commonFiles) {
        if ($f -notin $backupFiles) {
            $path = Join-Path $ProjectRoot $f
            if (Test-Path $path) {
                $backupFiles += $f
            }
        }
    }

    # Create config object
    $config = @{
        '$schema' = 'hug.config.schema.json'
        version = '2.0'

        project = @{
            name = $ProjectName
            root = '..'
            language = $presetData.id
            description = ''
        }

        watch = @{
            enabled = $true
            interval_seconds = 5
            folders = $watchFolders
            extensions = $presetData.watch.extensions
            exclude_folders = $presetData.watch.exclude_folders
            exclude_patterns = $presetData.watch.exclude_patterns
            max_file_size_kb = $presetData.max_file_size_kb
        }

        backup = @{
            destination = $BackupDestination
            prefix = ($ProjectName -replace '[^a-zA-Z0-9]', '')
            compression = 'optimal'
            include_manifest = $true
            include_diffs = $true
            folders_to_backup = $backupFolders
            files_to_backup = $backupFiles
            auto_backup = @{
                enabled = $false
                interval_minutes = 60
                require_changes = $true
            }
        }

        diff = @{
            enabled = $true
            context_lines = 3
            max_diff_lines = 500
            ignore_whitespace = $false
        }

        planning = @{
            enabled = $true
            patterns = @('*_Plan*.md', '*_Planung*.md', 'TODO.md', 'ROADMAP.md', 'PLANNING.md')
            track_progress = $true
        }

        archive = @{
            enabled = $true
            keep_daily = 7
            keep_weekly = 4
        }

        duplicate_filter = @{
            enabled = $true
            timeout_seconds = 10
        }

        claude = @{
            auto_start_watcher = $true
            show_reminders = $true
            reminder_threshold_minutes = 30
        }

        output = @{
            colors = $true
            json_mode = $false
            verbose = $false
            language = 'en'
        }
    }

    return $config
}

# ============================================================
# MAIN WIZARD
# ============================================================

function Invoke-SetupWizard {
    $projectRoot = Get-ProjectRoot
    $presets = Get-AvailablePresets

    # Check for previous progress
    $prevProgress = Get-Progress
    if ($prevProgress -and -not $prevProgress.completed) {
        Write-Setup "Resuming previous setup..." -Type info
        $script:Progress = $prevProgress
    }

    Write-Setup "`n========================================" -Type header
    Write-Setup "  Horch&Guck - Project Setup Wizard" -Type header
    Write-Setup "========================================`n" -Type header

    # Step 1: Detect project
    Write-Setup "Step 1: Detecting project type..." -Type info
    Write-Setup "Project folder: $projectRoot" -Type dim

    $detected = Find-ProjectType $projectRoot $presets
    $projectName = Get-ProjectName $projectRoot

    Write-Setup "Project name: $projectName" -Type success

    # Step 2: Select preset
    $selectedPreset = $null

    # Check if language was provided via parameter (for Claude)
    if ($Language) {
        if ($presets.ContainsKey($Language)) {
            $selectedPreset = $presets[$Language]
            Write-Setup "`nUsing specified language: $($selectedPreset.Data.name)" -Type success
            $script:Progress.language_selected = $Language
        } else {
            # Invalid language parameter
            $validIds = $presets.Keys | Sort-Object
            if ($JsonMode) {
                return Write-JsonResult -Success $false `
                    -Error 'invalid_language' `
                    -Message "Unknown language: $Language" `
                    -Hint "Valid options: $($validIds -join ', ')" `
                    -Candidates $validIds
            } else {
                Write-Setup "Unknown language: $Language" -Type error
                Write-Setup "Valid options: $($validIds -join ', ')" -Type dim
                return @{ success = $false; error = 'invalid_language' }
            }
        }
    }
    elseif ($detected.Count -gt 0) {
        $ambiguity = Test-AmbiguousDetection $detected

        if ($ambiguity.IsAmbiguous) {
            # Multiple languages detected
            $candidateIds = $ambiguity.Candidates | ForEach-Object { $_.Id }

            if ($NonInteractive) {
                # IMPORTANT: For Claude - don't auto-select, return error with options!
                $script:Progress.started = (Get-Date).ToString('o')
                Save-Progress $script:Progress

                if ($JsonMode) {
                    return Write-JsonResult -Success $false `
                        -Error 'ambiguous_language' `
                        -Message "Multiple project types detected with similar confidence" `
                        -Hint "Run again with: hug init -Language $($candidateIds[0])" `
                        -Candidates $candidateIds `
                        -Data @{
                            detected = $ambiguity.Candidates | ForEach-Object {
                                @{ id = $_.Id; name = $_.Name; score = $_.Score; hasIndicator = $_.HasIndicator }
                            }
                        }
                } else {
                    Write-Setup "`nAmbiguous detection - cannot auto-select!" -Type error
                    Write-Setup "Detected candidates:" -Type warn
                    foreach ($c in $ambiguity.Candidates) {
                        Write-Setup "  - $($c.Name) (score: $($c.Score))" -Type info
                    }
                    Write-Setup "`nRun again with: hug init -Language $($candidateIds[0])" -Type info
                    return @{ success = $false; error = 'ambiguous_language'; candidates = $candidateIds }
                }
            } else {
                # Interactive: ask user to choose
                Write-Setup "`nMultiple project types detected:" -Type warn
                $i = 1
                $candidateList = @()
                foreach ($c in $ambiguity.Candidates) {
                    $indicator = if ($c.HasIndicator) { " [has config file]" } else { "" }
                    Write-Setup "  [$i] $($c.Name) (score: $($c.Score))$indicator" -Type info
                    $candidateList += $c
                    $i++
                }
                Write-Setup "" -Type info
                Write-Setup "  Tip: Helper scripts (e.g., Python in a C++ project) may" -Type dim
                Write-Setup "       cause multiple detections. Choose your MAIN language." -Type dim

                $choice = Get-UserInput "`nSelect main language (1-$($candidateList.Count))" '1'
                $idx = [int]$choice - 1
                if ($idx -ge 0 -and $idx -lt $candidateList.Count) {
                    $selectedPreset = $presets[$candidateList[$idx].Id]
                } else {
                    $selectedPreset = $presets[$candidateList[0].Id]
                }
            }
        } else {
            # Clear winner - just confirm
            $best = $detected[0]
            Write-Setup "`nDetected: $($best.Name) (confidence: $($best.Score))" -Type success

            $choice = Get-UserChoice "Use $($best.Name) preset?" 'Y'
            if ($choice -eq 'Y') {
                $selectedPreset = $presets[$best.Id]
            }
        }
    }

    if (-not $selectedPreset) {
        # No detection or user declined - show all presets
        Write-Setup "`nAvailable presets:" -Type info
        $i = 1
        $presetList = @()
        foreach ($id in ($presets.Keys | Sort-Object)) {
            $p = $presets[$id].Data
            Write-Setup "  [$i] $($p.name)" -Type dim
            $presetList += $id
            $i++
        }

        $choice = Get-UserInput "Select preset (1-$($presetList.Count))" '1'
        $idx = [int]$choice - 1
        if ($idx -ge 0 -and $idx -lt $presetList.Count) {
            $selectedPreset = $presets[$presetList[$idx]]
        } else {
            $selectedPreset = $presets['generic']
        }
    }

    Write-Setup "Using preset: $($selectedPreset.Data.name)" -Type success
    $script:Progress.language_selected = $selectedPreset.Data.id
    Save-Progress $script:Progress

    # Step 3: Backup location
    Write-Setup "`nStep 2: Backup location" -Type info
    $defaultBackup = '../Backup'

    # Use parameter if provided, otherwise ask (or use default in NonInteractive)
    if ($BackupPath) {
        $backupDest = $BackupPath
        Write-Setup "Using specified backup path: $backupDest" -Type success
    } else {
        $backupDest = Get-UserInput "Backup folder" $defaultBackup
    }
    $script:Progress.backup_path_set = $backupDest
    Save-Progress $script:Progress

    # Step 4: Generate config
    Write-Setup "`nStep 3: Generating configuration..." -Type info

    $config = New-ConfigFromPreset -ProjectRoot $projectRoot -ProjectName $projectName -Preset $selectedPreset -BackupDestination $backupDest

    # Show summary
    Write-Setup "`nConfiguration Summary:" -Type header
    Write-Setup "  Project: $($config.project.name)" -Type dim
    Write-Setup "  Language: $($config.project.language)" -Type dim
    Write-Setup "  Watch folders: $($config.watch.folders.Count)" -Type dim
    Write-Setup "  Extensions: $($config.watch.extensions.Count)" -Type dim
    Write-Setup "  Backup to: $($config.backup.destination)" -Type dim

    # Step 5: Confirm and save (auto-confirm in NonInteractive mode)
    $confirm = Get-UserChoice "`nSave configuration?" 'Y'

    if ($confirm -ne 'Y') {
        Write-Setup "Setup cancelled." -Type warn
        return @{ success = $false; reason = 'cancelled' }
    }

    # Save config
    $configPath = Join-Path $HugRoot 'config\hug.config.json'
    $config | ConvertTo-Json -Depth 10 | Set-Content $configPath -Encoding UTF8
    $script:Progress.config_saved = $true
    Save-Progress $script:Progress

    Write-Setup "`nConfiguration saved to: config\hug.config.json" -Type success

    # Step 6: CLAUDE.md integration
    if ($SkipClaudeMd) {
        Write-Setup "`nStep 4: CLAUDE.md Integration - SKIPPED (parameter)" -Type dim
    } else {
        Write-Setup "`nStep 4: CLAUDE.md Integration" -Type info

        $claudeMdPath = Join-Path $projectRoot 'CLAUDE.md'
        $hasClaudeMd = Test-Path $claudeMdPath

        if ($hasClaudeMd) {
            Write-Setup "Found existing CLAUDE.md" -Type success
            $integrate = Get-UserChoice "Add Horch&Guck section to CLAUDE.md?" 'Y'

            if ($integrate -eq 'Y') {
                $section = Get-ClaudeMdSection
                $existing = Get-Content $claudeMdPath -Raw -Encoding UTF8

                if ($existing -notmatch 'Horch\s*[&]?\s*Guck') {
                    # Add at the end
                    $newContent = $existing.TrimEnd() + "`n`n" + $section
                    Set-Content $claudeMdPath $newContent -Encoding UTF8
                    Write-Setup "Added Horch&Guck section to CLAUDE.md" -Type success
                    $script:Progress.claude_md_updated = $true
                } else {
                    Write-Setup "CLAUDE.md already has Horch&Guck section" -Type warn
                }
            }
        } else {
            $create = Get-UserChoice "No CLAUDE.md found. Create one with Horch&Guck info?" 'N'
            if ($create -eq 'Y') {
                $section = Get-ClaudeMdSection -Full
                Set-Content $claudeMdPath $section -Encoding UTF8
                Write-Setup "Created CLAUDE.md with Horch&Guck section" -Type success
                $script:Progress.claude_md_updated = $true
            }
        }
    }
    Save-Progress $script:Progress

    # Step 7: Start watcher?
    $shouldStartWatcher = $false
    if ($NoWatcher) {
        Write-Setup "`nWatcher start: SKIPPED (parameter)" -Type dim
    } else {
        $startWatcher = Get-UserChoice "`nStart file watcher now?" 'Y'
        $shouldStartWatcher = ($startWatcher -eq 'Y')
    }

    # Mark setup as complete and clear progress
    $script:Progress.completed = $true
    Save-Progress $script:Progress
    Clear-Progress

    Write-Setup "`n========================================" -Type header
    Write-Setup "  Setup Complete!" -Type success
    Write-Setup "========================================" -Type header
    Write-Setup "`nNext steps:" -Type info
    Write-Setup "  1. Make changes to your project" -Type dim
    Write-Setup "  2. Run: hug backup `"description`"" -Type dim
    Write-Setup "  3. View changes: hug log -diffs" -Type dim
    Write-Setup ""

    if ($JsonMode) {
        return Write-JsonResult -Success $true -Data @{
            config = $config
            startWatcher = $shouldStartWatcher
            language = $selectedPreset.Data.id
            backupPath = $backupDest
        }
    }

    return @{
        success = $true
        config = $config
        startWatcher = $shouldStartWatcher
    }
}

function Get-ClaudeMdSection {
    param([switch]$Full)

    $section = @"

---

## Horch&Guck - Backup System

This project uses **Horch&Guck** for local backup and change tracking.

### Quick Commands

| Command | Description |
|---------|-------------|
| ``hug start`` | Start file watcher |
| ``hug stop`` | Stop file watcher |
| ``hug status`` | Show current status |
| ``hug backup "msg"`` | Create backup with description |
| ``hug log`` | Show pending changes |
| ``hug log -diffs`` | Show changes with diffs |
| ``hug diff <file>`` | Diff single file |
| ``hug list`` | List all backups |
| ``hug restore <nr>`` | Restore backup |

### Session Workflow

1. Start: ``hug start`` (if not running)
2. Work on your code
3. Save progress: ``hug backup "description"``
4. End session: ``hug stop``

### JSON Mode

All commands support ``-json`` for structured output:
``hug status -json``

For full documentation, see: ``HorchUndGuckV1/HUG_CLAUDE.md``
"@

    if ($Full) {
        $header = @"
# Project Name

## Overview

[Project description]

"@
        return $header + $section
    }

    return $section
}

# ============================================================
# ENTRY POINT
# ============================================================

if ($JsonMode) {
    $result = Invoke-SetupWizard
    return $result | ConvertTo-Json -Depth 5
} else {
    $result = Invoke-SetupWizard
    return $result
}
