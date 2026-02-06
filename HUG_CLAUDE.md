# Horch&Guck V1

**A local backup, change tracking, and code intelligence system for development projects.**

Designed for **Claude Code** integration but works standalone too.

```
hug backup "Feature implemented"    # Create backup
hug suggest -json                   # Get AI-ready suggestions
hug bisect 140 150 Note.cpp        # Find when bug was introduced
```

---

## What is Horch&Guck?

Horch&Guck ("Listen&Watch" in German) is a **lightweight alternative to Git** for scenarios where Git is overkill or not available. It provides:

| Feature | What it does |
|---------|--------------|
| **ZIP Backups** | Numbered, timestamped backups with descriptions |
| **Change Tracking** | File watcher logs what changed between backups |
| **Diff Engine** | Compare current files against last backup |
| **Semantic Analysis** | Pattern detection for memory, threading, caching issues |
| **Backup Intelligence** | Compare backups, find regressions, bisect bugs |
| **Claude Integration** | JSON output optimized for AI assistants |

### Why not Git?

Horch&Guck is designed for:
- Projects where Git feels too heavy
- Learning environments
- Quick prototyping
- Environments without Git access
- AI-assisted development (Claude Code)

It's **not** a replacement for Git in team environments or production code.

---

## Feature Overview

### 1. Backup & Restore
```
hug backup "Fixed login bug"     Create numbered backup
hug list -last 10                Show recent backups
hug restore 145                  Restore specific backup
```
- Automatic ZIP compression
- Manifest with metadata
- Pre-restore safety backup

### 2. Change Tracking
```
hug start                        Start file watcher
hug status                       See pending changes
hug log -diffs                   Show what changed with diffs
hug stop                         Stop watcher
```
- Background watcher process
- Tracks NEW, CHANGED, DELETED files
- Shadow copies for diff comparison

### 3. Semantic Analysis
```
hug analyze source/Note.cpp      Analyze single file
hug analyze -all                 Analyze all pending changes
```
Detects patterns:
- **memory**: new/delete, smart pointers, RAII
- **threading**: mutex, locks, atomics
- **caching**: static variables, singletons
- **error_handling**: try/catch, throw
- **unsafe**: raw casts, eval, system calls

Returns risk level: `low` | `medium` | `high` | `critical`

### 4. Backup Intelligence
```
hug compare 140 150              What changed between backups?
hug bisect 140 150 Note.cpp      Which backup introduced the bug?
hug impact 145 Note.cpp          What happens if I fix this old code?
hug checkpoint 150 "v1.0"        Mark as stable release
hug regressions                  Find code that was reverted
```
- Binary search through backup history
- Impact analysis for cascade effects
- Checkpoint system for milestones

### 5. Claude Integration
```
hug context Note.cpp -json       Everything Claude needs about a file
hug suggest -json                Proactive problem detection
hug hotspots -json               Frequently changed files
hug summary -json                Project health score
```
Returns structured JSON with:
- File dependencies and reverse dependencies
- Change history across backups
- Co-changed files (files often modified together)
- Actionable suggestions

---

## Quick Start

### 1. Install (Copy folder)
```
YourProject/
└── HorchUndGuckV1/    <-- Copy this folder into your project
```

### 2. Initialize
```bash
cd HorchUndGuckV1
hug init -json -Language cpp    # or: python, javascript, rust, go...
```

### 3. Start Session
```bash
hug start                       # Start file watcher
```

### 4. Work & Backup
```bash
# ... edit your code ...
hug backup "Implemented feature X"
```

### 5. End Session
```bash
hug stop
```

---

## Command Reference

### Backup & Restore

| Command | Description |
|---------|-------------|
| `hug backup "text"` | Create backup with description |
| `hug list` | List all backups |
| `hug list -last 5` | Last 5 backups |
| `hug restore <nr>` | Restore backup #nr |
| `hug restore -preview <nr>` | Preview without changes |

### Monitoring

| Command | Description |
|---------|-------------|
| `hug start` | Start file watcher |
| `hug stop` | Stop file watcher |
| `hug status` | Show current status |

### Changes & Diffs

| Command | Description |
|---------|-------------|
| `hug log` | Show pending changes |
| `hug log -diffs` | With detailed diffs |
| `hug log -file "*.cpp"` | Filter by file pattern |
| `hug log -since 2h` | Changes in last 2h/30m/1d |
| `hug log -group` | Group by session (5 min gaps) |
| `hug diff <file>` | Diff single file |
| `hug diff <file> -context 5` | With N context lines |
| `hug diff <file> -stats` | Show +/- statistics |

### Semantic Analysis

| Command | Description |
|---------|-------------|
| `hug analyze <file>` | Analyze single file for patterns |
| `hug analyze -all` | Analyze all pending changes |
| `hug analyze <file> -verbose` | Show detailed pattern matches |

**Pattern Categories:**
- `memory` - new/delete, smart pointers, RAII
- `threading` - mutex, locks, atomics, threads
- `caching` - static variables, singletons, dirty flags
- `error_handling` - try/catch, throw, assert
- `io_operations` - File/socket operations
- `unsafe` - Unsafe casts, eval, system calls

**Risk Levels:** `critical` | `high` | `medium` | `low`

### Backup Intelligence

| Command | Description |
|---------|-------------|
| `hug compare <from> <to>` | Compare two backups |
| `hug bisect <from> <to> <file>` | Find which backup changed a file |
| `hug impact <backup> <file>` | Analyze impact on subsequent backups |
| `hug checkpoint <nr> "label"` | Mark backup as stable |
| `hug checkpoint list` | List all checkpoints |
| `hug regressions` | Find code that was changed then reverted |

**Example Use Cases:**
```bash
# Bug found in backup 150 - when was it introduced?
hug bisect 140 150 source/Note.cpp

# I want to fix code from backup 145 - what might break?
hug impact 145 source/Note.cpp

# Mark current state as release
hug checkpoint 150 "Release v1.0"
```

### Claude Integration

| Command | Description |
|---------|-------------|
| `hug context <file>` | Everything about a file (deps, history, suggestions) |
| `hug suggest` | Proactive problem detection |
| `hug hotspots` | Frequently changed files (potential problems) |
| `hug history <file>` | Complete file change history |
| `hug summary` | Project health score and recommendations |
| `hug related <file>` | Find related files |
| `hug search <pattern>` | Search backup history |
| `hug annotate <nr> "note"` | Add notes to backups |

**What `context` returns:**
```json
{
  "file": "source/Note.cpp",
  "stats": { "lines": 250, "size": 8192 },
  "dependencies": {
    "includes": ["Note.hpp", "Utils.hpp"],
    "includedBy": ["NoteManager.cpp", "Editor.cpp"]
  },
  "history": [
    {"backup": 150, "date": "2026-02-05", "description": "Fixed bug"}
  ],
  "coChangedWith": [
    {"file": "Note.hpp", "count": 5}
  ],
  "suggestions": [
    {"type": "hotspot", "message": "Changed 5 times in last 10 backups"}
  ]
}
```

**What `summary` returns:**
```json
{
  "project": "myproject",
  "status": {
    "health": 85,
    "healthStatus": "good",
    "watcherRunning": true,
    "pendingChanges": 3,
    "totalBackups": 150
  },
  "recommendations": [
    "Create checkpoint: hug checkpoint 150 \"Stable\""
  ]
}
```

### Reports & Archive

| Command | Description |
|---------|-------------|
| `hug report` | Summary of last 7 days |
| `hug report -days 30` | Last N days |
| `hug archive` | Show what would be archived |
| `hug archive -force` | Delete old backups per retention policy |

### Setup

| Command | Description |
|---------|-------------|
| `hug init` | Interactive setup wizard |
| `hug init -json -Language <id>` | Non-interactive setup |
| `hug config` | Show current configuration |

**Supported Languages:** `cpp`, `python`, `javascript`, `typescript`, `java`, `rust`, `go`, `csharp`, `ruby`, `php`, `generic`

---

## Claude Code Integration

### Always Use JSON Mode

Add `-json` to any command for structured output:

```bash
hug status -json
hug backup "Fix" -json
hug suggest -json
```

### Typical Claude Workflow

```
1. Session Start
   └── hug start -json

2. Get Project Overview
   └── hug summary -json
   └── hug suggest -json

3. Work on Code
   └── hug context <file> -json    # Before editing
   └── ... make changes ...
   └── hug analyze -all -json      # After editing

4. Create Backup
   └── hug backup "Description" -json

5. Session End
   └── hug stop -json
```

### JSON Response Format

All responses include `success` field:

```json
// Success
{"success": true, "data": ...}

// Error
{"success": false, "error": "error_code", "message": "Details"}
```

---

## Configuration

Configuration file: `config/hug.config.json`

Key settings:
```json
{
  "project": {
    "name": "myproject",
    "language": "cpp"
  },
  "backup": {
    "destination": "../Backup",
    "folders_to_backup": ["source", "include", "docs"],
    "files_to_backup": ["CMakeLists.txt", "README.md"]
  },
  "watch": {
    "extensions": [".cpp", ".hpp", ".h", ".json"],
    "exclude_folders": ["build", "node_modules", ".git"],
    "exclude_patterns": ["*.tmp", "*.log"]
  },
  "archive": {
    "keep_daily": 7,
    "keep_weekly": 4
  }
}
```

---

## File Structure

```
HorchUndGuckV1/
├── hug.ps1              # Main script (PowerShell)
├── hug.cmd              # Windows wrapper
├── HUG_CLAUDE.md        # This documentation
│
├── config/
│   ├── hug.config.json  # Project configuration
│   └── presets/         # Language presets
│
├── core/
│   ├── Setup.ps1        # Init wizard
│   ├── Watcher.ps1      # File watcher daemon
│   ├── Diff.ps1         # Diff engine
│   ├── Patterns.ps1     # Semantic pattern detection
│   ├── BackupIntel.ps1  # Backup intelligence
│   └── ClaudeTools.ps1  # Claude integration helpers
│
├── data/                # Runtime data (auto-created)
│   ├── watcher.pid      # Watcher process ID
│   ├── changes.log      # Pending changes
│   ├── state.json       # File state cache
│   └── shadow/          # Shadow copies for diff
│
└── docs/                # Additional documentation
```

---

## Troubleshooting

### Watcher Won't Start
```bash
hug status -json    # Check if already running
# If stuck, delete: data/watcher.pid
```

### Config Not Found
```bash
hug init -json -Language <your-language>
```

### Excluding Folders
Edit `config/hug.config.json`:
```json
"exclude_folders": ["build", "node_modules", ".git", "vendor"]
```

### Shadow Copy Issues
```bash
# Delete shadow folder and restart
rm -rf data/shadow/
hug stop && hug start
```

---

## Quick Reference Card

```
SETUP:
  hug init -json -Language cpp    Initialize project

SESSION:
  hug start / stop / status       Manage watcher

BACKUP:
  hug backup "message"            Create backup
  hug list -last 10               Show recent
  hug restore <nr>                Restore backup

CHANGES:
  hug log -diffs                  Show changes with diffs
  hug diff <file>                 Single file diff

ANALYSIS:
  hug analyze <file>              Pattern analysis
  hug analyze -all                All pending changes

INTELLIGENCE:
  hug compare 140 150             Compare backups
  hug bisect 140 150 file         Find bug introduction
  hug impact 145 file             Cascade analysis
  hug checkpoint 150 "v1.0"       Mark stable

CLAUDE:
  hug context <file> -json        File context
  hug suggest -json               Problem detection
  hug hotspots -json              Hot files
  hug summary -json               Project health
  hug related <file> -json        Related files
  hug search "pattern" -json      Search history
```

---

## Limitations

- **Regex-based analysis**: Pattern detection uses regex, not AST parsing. ~85% accuracy for common patterns.
- **Windows-focused**: Primary target is Windows/PowerShell. May work on PowerShell Core (Linux/Mac) but untested.
- **Single-user**: No branching, merging, or collaboration features.
- **Local only**: No remote sync or cloud backup.

---

## License

MIT License - Free to use, modify, and distribute.

---

*Horch&Guck V1 - "Hugging" your project with backups*
