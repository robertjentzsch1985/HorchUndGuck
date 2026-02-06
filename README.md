# Horch&Guck

**Local backup and code intelligence system for development projects.**

![PowerShell](https://img.shields.io/badge/PowerShell-5.1+-blue)
![Platform](https://img.shields.io/badge/Platform-Windows-lightgrey)
![License](https://img.shields.io/badge/License-MIT-green)

```powershell
hug backup "Feature implemented"    # Create numbered backup
hug bisect 140 150 Note.cpp         # Find when bug was introduced
hug suggest -json                   # AI-ready suggestions
```

## What is Horch&Guck?

Horch&Guck ("Listen&Watch" in German) is a **lightweight local backup system** with intelligent features:

- **ZIP Backups** - Numbered, timestamped, with descriptions
- **Change Tracking** - File watcher logs modifications
- **Diff Engine** - Compare files against last backup
- **Semantic Analysis** - Pattern detection (memory leaks, threading issues)
- **Backup Intelligence** - Compare, bisect, find regressions
- **Claude Code Integration** - JSON output for AI assistants

### When to use Horch&Guck

- Projects where Git feels overkill
- Learning/teaching environments
- Quick prototyping
- AI-assisted development (Claude Code, Copilot)
- Environments without Git access

### When NOT to use it

- Team collaboration (no merge/branch)
- Production code (use Git)
- Remote backup needed (local only)

## Quick Start

### 1. Copy to your project

```
YourProject/
├── source/
├── docs/
└── HorchUndGuckV1/    <-- Copy this folder
```

### 2. Initialize

```powershell
cd HorchUndGuckV1
.\hug.ps1 init -json -Language cpp
# Supported: cpp, python, javascript, java, rust, go, csharp, ruby, php
```

### 3. Start working

```powershell
.\hug.ps1 start                      # Start file watcher
# ... edit your code ...
.\hug.ps1 backup "Added login feature"
.\hug.ps1 stop                       # End session
```

## Key Features

### Backup & Restore
```powershell
hug backup "Description"    # Create backup
hug list -last 10           # Recent backups
hug restore 145             # Restore backup #145
```

### Change Tracking
```powershell
hug start                   # Start watcher
hug log -diffs              # See changes with diffs
hug diff source/Note.cpp    # Single file diff
```

### Semantic Analysis
```powershell
hug analyze source/Note.cpp    # Analyze patterns
hug analyze -all               # All pending changes
```

Detects: memory operations, threading, caching, error handling, unsafe code

### Backup Intelligence
```powershell
hug compare 140 150              # What changed?
hug bisect 140 150 Note.cpp      # When was bug introduced?
hug impact 145 Note.cpp          # What breaks if I fix this?
hug checkpoint 150 "v1.0"        # Mark as stable
```

### Claude Code Integration

Add `-json` for structured output:
```powershell
hug summary -json       # Project health score
hug suggest -json       # Problem detection
hug context file -json  # Everything about a file
```

## Documentation

- **[HUG_CLAUDE.md](HUG_CLAUDE.md)** - Complete documentation
- **[config/hug.config.json](config/hug.config.json)** - Configuration options

## Requirements

- Windows 10/11
- PowerShell 5.1+ (built-in)
- ~10MB disk space

## License

MIT License - Free to use, modify, and distribute.

## Credits

Created for the NoteEdit project (Max MSP Pianoroll).

*"Hugging" your project with backups*
