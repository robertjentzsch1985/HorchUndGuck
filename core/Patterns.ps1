#requires -Version 5.1
<#
.SYNOPSIS
    Horch&Guck V1 - Pattern Recognition Module

.DESCRIPTION
    Semantic analysis of code changes through pattern recognition.
    Identifies critical patterns like memory operations, threading,
    caching, and error handling to assess change risk.

.NOTES
    This is the "heart" of Horch&Guck's intelligent analysis.
    Patterns are language-aware but have sensible defaults.
#>

# ============================================================
# PATTERN DEFINITIONS
# ============================================================

# Pattern categories with regex patterns, severity, and metadata
$script:PatternDefinitions = @{

    # --------------------------------------------------------
    # MEMORY OPERATIONS - High risk, potential leaks/corruption
    # --------------------------------------------------------
    memory = @{
        severity = 'high'
        description = 'Memory allocation/deallocation operations'
        color = 'Red'
        patterns = @(
            @{ regex = '\bnew\s+\w+'; name = 'heap_alloc'; desc = 'Heap allocation (new)' }
            @{ regex = '\bdelete\s+'; name = 'heap_free'; desc = 'Heap deallocation (delete)' }
            @{ regex = '\bdelete\[\]'; name = 'array_delete'; desc = 'Array delete' }
            @{ regex = '\bmalloc\s*\('; name = 'malloc'; desc = 'C malloc' }
            @{ regex = '\bcalloc\s*\('; name = 'calloc'; desc = 'C calloc' }
            @{ regex = '\brealloc\s*\('; name = 'realloc'; desc = 'C realloc' }
            @{ regex = '\bfree\s*\('; name = 'free'; desc = 'C free' }
            @{ regex = '\bunique_ptr'; name = 'unique_ptr'; desc = 'Smart pointer (unique)' }
            @{ regex = '\bshared_ptr'; name = 'shared_ptr'; desc = 'Smart pointer (shared)' }
            @{ regex = '\bweak_ptr'; name = 'weak_ptr'; desc = 'Smart pointer (weak)' }
            @{ regex = '\bmake_unique'; name = 'make_unique'; desc = 'make_unique factory' }
            @{ regex = '\bmake_shared'; name = 'make_shared'; desc = 'make_shared factory' }
            @{ regex = '\.reset\s*\('; name = 'ptr_reset'; desc = 'Smart pointer reset' }
            @{ regex = '\.release\s*\('; name = 'ptr_release'; desc = 'Smart pointer release' }
            @{ regex = '\bmemcpy\s*\('; name = 'memcpy'; desc = 'Memory copy' }
            @{ regex = '\bmemmove\s*\('; name = 'memmove'; desc = 'Memory move' }
            @{ regex = '\bmemset\s*\('; name = 'memset'; desc = 'Memory set' }
        )
        languages = @('cpp', 'c')
    }

    # --------------------------------------------------------
    # THREADING - Critical, race conditions and deadlocks
    # --------------------------------------------------------
    threading = @{
        severity = 'critical'
        description = 'Thread synchronization and concurrency'
        color = 'Magenta'
        patterns = @(
            @{ regex = '\bmutex\b'; name = 'mutex'; desc = 'Mutex usage' }
            @{ regex = '\block_guard'; name = 'lock_guard'; desc = 'RAII lock guard' }
            @{ regex = '\bunique_lock'; name = 'unique_lock'; desc = 'Unique lock' }
            @{ regex = '\bshared_lock'; name = 'shared_lock'; desc = 'Shared/reader lock' }
            @{ regex = '\batomic\b'; name = 'atomic'; desc = 'Atomic operation' }
            @{ regex = '\bstd::thread'; name = 'std_thread'; desc = 'Thread creation' }
            @{ regex = '\bstd::async'; name = 'std_async'; desc = 'Async task' }
            @{ regex = '\bstd::future'; name = 'future'; desc = 'Future/promise' }
            @{ regex = '\bstd::promise'; name = 'promise'; desc = 'Promise' }
            @{ regex = '\bcondition_variable'; name = 'condvar'; desc = 'Condition variable' }
            @{ regex = '\.lock\s*\('; name = 'lock_call'; desc = 'Lock acquisition' }
            @{ regex = '\.unlock\s*\('; name = 'unlock_call'; desc = 'Lock release' }
            @{ regex = '\.wait\s*\('; name = 'wait_call'; desc = 'Wait/block' }
            @{ regex = '\.notify'; name = 'notify_call'; desc = 'Thread notification' }
            @{ regex = '\bvolatile\b'; name = 'volatile'; desc = 'Volatile qualifier' }
            @{ regex = '\bsynchronized\b'; name = 'synchronized'; desc = 'Synchronized block (Java)' }
            @{ regex = '\bsemaphore'; name = 'semaphore'; desc = 'Semaphore' }
        )
        languages = @('cpp', 'c', 'java', 'csharp')
    }

    # --------------------------------------------------------
    # CACHING - Medium risk, stale data issues
    # --------------------------------------------------------
    caching = @{
        severity = 'medium'
        description = 'Caching and memoization patterns'
        color = 'Yellow'
        patterns = @(
            @{ regex = '\bstatic\s+(?!const|constexpr)\w+\s+\w+\s*='; name = 'static_init'; desc = 'Static variable initialization' }
            @{ regex = '\bcache\b'; name = 'cache_keyword'; desc = 'Cache-related code' }
            @{ regex = '\bcached\b'; name = 'cached_keyword'; desc = 'Cached value' }
            @{ regex = '\bmemoize'; name = 'memoize'; desc = 'Memoization' }
            @{ regex = '\bsingleton'; name = 'singleton'; desc = 'Singleton pattern' }
            @{ regex = '::instance\s*\('; name = 'get_instance'; desc = 'Singleton access' }
            @{ regex = '\bthrottle'; name = 'throttle'; desc = 'Throttling' }
            @{ regex = '\bdebounce'; name = 'debounce'; desc = 'Debouncing' }
            @{ regex = '\binvalidate'; name = 'invalidate'; desc = 'Cache invalidation' }
            @{ regex = '\bdirty\s*=\s*true'; name = 'dirty_flag'; desc = 'Dirty flag set' }
            @{ regex = '\bm_cached|_cached|cached_'; name = 'cached_member'; desc = 'Cached member variable' }
            @{ regex = '\blazy\b'; name = 'lazy_init'; desc = 'Lazy initialization' }
        )
        languages = @('all')
    }

    # --------------------------------------------------------
    # ERROR HANDLING - Medium risk, exception safety
    # --------------------------------------------------------
    error_handling = @{
        severity = 'medium'
        description = 'Exception and error handling'
        color = 'Cyan'
        patterns = @(
            @{ regex = '\btry\s*\{'; name = 'try_block'; desc = 'Try block' }
            @{ regex = '\bcatch\s*\('; name = 'catch_block'; desc = 'Catch block' }
            @{ regex = '\bthrow\s+'; name = 'throw_stmt'; desc = 'Throw statement' }
            @{ regex = '\bnoexcept\b'; name = 'noexcept'; desc = 'noexcept specifier' }
            @{ regex = '\bassert\s*\('; name = 'assert'; desc = 'Assertion' }
            @{ regex = '\bstatic_assert'; name = 'static_assert'; desc = 'Static assertion' }
            @{ regex = '\berror\s*\('; name = 'error_call'; desc = 'Error function call' }
            @{ regex = '\bError\s*\('; name = 'error_ctor'; desc = 'Error constructor' }
            @{ regex = '\bexception\b'; name = 'exception'; desc = 'Exception related' }
            @{ regex = '\bfinally\s*\{'; name = 'finally'; desc = 'Finally block' }
            @{ regex = '\braise\s+'; name = 'raise'; desc = 'Raise exception (Python)' }
            @{ regex = '\bpanic!'; name = 'panic'; desc = 'Panic (Rust)' }
            @{ regex = '\bunwrap\s*\('; name = 'unwrap'; desc = 'Unwrap (Rust)' }
            @{ regex = '\bexpect\s*\('; name = 'expect'; desc = 'Expect (Rust)' }
            @{ regex = '\?;$'; name = 'question_mark'; desc = 'Error propagation (Rust ?)' }
        )
        languages = @('all')
    }

    # --------------------------------------------------------
    # IO OPERATIONS - Medium risk, resource leaks
    # --------------------------------------------------------
    io_operations = @{
        severity = 'medium'
        description = 'File and I/O operations'
        color = 'Blue'
        patterns = @(
            @{ regex = '\bfopen\s*\('; name = 'fopen'; desc = 'File open (C)' }
            @{ regex = '\bfclose\s*\('; name = 'fclose'; desc = 'File close (C)' }
            @{ regex = '\bfread\s*\('; name = 'fread'; desc = 'File read (C)' }
            @{ regex = '\bfwrite\s*\('; name = 'fwrite'; desc = 'File write (C)' }
            @{ regex = '\bstd::ifstream'; name = 'ifstream'; desc = 'Input file stream' }
            @{ regex = '\bstd::ofstream'; name = 'ofstream'; desc = 'Output file stream' }
            @{ regex = '\bstd::fstream'; name = 'fstream'; desc = 'File stream' }
            @{ regex = '\.open\s*\('; name = 'open_call'; desc = 'Open call' }
            @{ regex = '\.close\s*\('; name = 'close_call'; desc = 'Close call' }
            @{ regex = '\.read\s*\('; name = 'read_call'; desc = 'Read call' }
            @{ regex = '\.write\s*\('; name = 'write_call'; desc = 'Write call' }
            @{ regex = '\bsocket\b'; name = 'socket'; desc = 'Socket operation' }
            @{ regex = '\bconnect\s*\('; name = 'connect'; desc = 'Network connect' }
            @{ regex = '\bbind\s*\('; name = 'bind'; desc = 'Socket bind' }
            @{ regex = '\blisten\s*\('; name = 'listen'; desc = 'Socket listen' }
        )
        languages = @('cpp', 'c')
    }

    # --------------------------------------------------------
    # API CHANGES - Low-Medium risk, interface changes
    # --------------------------------------------------------
    api_changes = @{
        severity = 'medium'
        description = 'API and interface modifications'
        color = 'White'
        patterns = @(
            @{ regex = '\bpublic\s*:'; name = 'public_section'; desc = 'Public section' }
            @{ regex = '\bprivate\s*:'; name = 'private_section'; desc = 'Private section' }
            @{ regex = '\bprotected\s*:'; name = 'protected_section'; desc = 'Protected section' }
            @{ regex = '\bvirtual\b'; name = 'virtual'; desc = 'Virtual function' }
            @{ regex = '\boverride\b'; name = 'override'; desc = 'Override specifier' }
            @{ regex = '\b#include\s*[<"]'; name = 'include'; desc = 'Include directive' }
            @{ regex = '\busing\s+namespace'; name = 'using_namespace'; desc = 'Using namespace' }
            @{ regex = '\bnamespace\s+\w+'; name = 'namespace_decl'; desc = 'Namespace declaration' }
            @{ regex = '\btemplate\s*<'; name = 'template'; desc = 'Template' }
            @{ regex = '\bfriend\s+class'; name = 'friend_class'; desc = 'Friend class' }
            @{ regex = '\bexport\b'; name = 'export'; desc = 'Export (modules)' }
            @{ regex = '\bimport\b'; name = 'import'; desc = 'Import statement' }
        )
        languages = @('all')
    }

    # --------------------------------------------------------
    # UNSAFE OPERATIONS - Critical, security risks
    # --------------------------------------------------------
    unsafe = @{
        severity = 'critical'
        description = 'Potentially unsafe operations'
        color = 'DarkRed'
        patterns = @(
            @{ regex = '\bunsafe\s*\{'; name = 'unsafe_block'; desc = 'Unsafe block (Rust)' }
            @{ regex = '\breinterpret_cast'; name = 'reinterpret_cast'; desc = 'Reinterpret cast' }
            @{ regex = '\bconst_cast'; name = 'const_cast'; desc = 'Const cast' }
            @{ regex = '\b\(void\s*\*\)'; name = 'void_ptr_cast'; desc = 'Void pointer cast' }
            @{ regex = '\beval\s*\('; name = 'eval'; desc = 'Eval (JS/Python)' }
            @{ regex = '\bexec\s*\('; name = 'exec'; desc = 'Exec' }
            @{ regex = '\bsystem\s*\('; name = 'system'; desc = 'System call' }
            @{ regex = '\bpopen\s*\('; name = 'popen'; desc = 'Process open' }
            @{ regex = '\b__asm'; name = 'inline_asm'; desc = 'Inline assembly' }
            @{ regex = '\basm\s*\('; name = 'asm_block'; desc = 'Assembly block' }
            @{ regex = '#pragma\s+pack'; name = 'pragma_pack'; desc = 'Struct packing' }
            @{ regex = '\bgoto\s+\w+'; name = 'goto'; desc = 'Goto statement' }
        )
        languages = @('all')
    }

    # --------------------------------------------------------
    # CONFIGURATION - Low risk, but important for debugging
    # --------------------------------------------------------
    configuration = @{
        severity = 'low'
        description = 'Configuration and constants'
        color = 'Gray'
        patterns = @(
            @{ regex = '\b#define\s+\w+'; name = 'macro_define'; desc = 'Macro definition' }
            @{ regex = '\bconstexpr\b'; name = 'constexpr'; desc = 'Compile-time constant' }
            @{ regex = '\bconst\s+\w+\s+\w+\s*='; name = 'const_init'; desc = 'Constant initialization' }
            @{ regex = '\benum\s+(class\s+)?\w+'; name = 'enum_decl'; desc = 'Enum declaration' }
            @{ regex = '\b#ifdef\b'; name = 'ifdef'; desc = 'Conditional compilation' }
            @{ regex = '\b#ifndef\b'; name = 'ifndef'; desc = 'Conditional compilation' }
            @{ regex = '\b#if\s+defined'; name = 'if_defined'; desc = 'Conditional compilation' }
            @{ regex = '\b#pragma\b'; name = 'pragma'; desc = 'Pragma directive' }
        )
        languages = @('cpp', 'c')
    }
}

# ============================================================
# ANALYSIS FUNCTIONS
# ============================================================

function Get-PatternMatches {
    <#
    .SYNOPSIS
        Finds all pattern matches in a line of code.
    .PARAMETER Line
        The code line to analyze.
    .PARAMETER Language
        The programming language (for filtering patterns).
    .OUTPUTS
        Array of matched patterns with category and details.
    #>
    param(
        [string]$Line,
        [string]$Language = 'cpp'
    )

    $matches = @()

    foreach ($category in $script:PatternDefinitions.Keys) {
        $catDef = $script:PatternDefinitions[$category]

        # Check if pattern applies to this language
        if ($catDef.languages -notcontains 'all' -and $catDef.languages -notcontains $Language) {
            continue
        }

        foreach ($pattern in $catDef.patterns) {
            if ($Line -match $pattern.regex) {
                $matches += @{
                    category    = $category
                    severity    = $catDef.severity
                    pattern     = $pattern.name
                    description = $pattern.desc
                    match       = $Matches[0]
                }
            }
        }
    }

    return $matches
}

function Invoke-DiffAnalysis {
    <#
    .SYNOPSIS
        Analyzes a diff for semantic patterns.
    .PARAMETER Diff
        The diff array from Get-TextDiff.
    .PARAMETER Language
        The programming language.
    .OUTPUTS
        Analysis result with tags, risk assessment, and details.
    #>
    param(
        [array]$Diff,
        [string]$Language = 'cpp'
    )

    if (-not $Diff -or $Diff.Count -eq 0) {
        return @{
            tags = @()
            risk = 'none'
            details = @()
            summary = 'No changes'
        }
    }

    # Check for binary
    if ($Diff[0].Type -eq 'binary') {
        return @{
            tags = @('binary')
            risk = 'unknown'
            details = @()
            summary = 'Binary file'
        }
    }

    $allMatches = @()
    $addedPatterns = @{}
    $removedPatterns = @{}

    foreach ($line in $Diff) {
        if ($line.Type -eq ' ') { continue }  # Skip unchanged lines

        $lineMatches = Get-PatternMatches -Line $line.Line -Language $Language

        foreach ($m in $lineMatches) {
            $allMatches += @{
                lineType    = $line.Type
                lineNumber  = if ($line.Type -eq '+') { $line.NewLine } else { $line.OldLine }
                category    = $m.category
                severity    = $m.severity
                pattern     = $m.pattern
                description = $m.description
                code        = $line.Line.Trim()
            }

            # Track added vs removed patterns
            $key = "$($m.category):$($m.pattern)"
            if ($line.Type -eq '+') {
                if (-not $addedPatterns.ContainsKey($key)) { $addedPatterns[$key] = 0 }
                $addedPatterns[$key]++
            } else {
                if (-not $removedPatterns.ContainsKey($key)) { $removedPatterns[$key] = 0 }
                $removedPatterns[$key]++
            }
        }
    }

    # Collect unique tags (categories that were found)
    $tags = @($allMatches | ForEach-Object { $_.category } | Sort-Object -Unique)

    # Determine overall risk
    $risk = 'low'
    $severities = @($allMatches | ForEach-Object { $_.severity } | Sort-Object -Unique)
    if ($severities -contains 'critical') {
        $risk = 'critical'
    } elseif ($severities -contains 'high') {
        $risk = 'high'
    } elseif ($severities -contains 'medium') {
        $risk = 'medium'
    }

    # Generate insights
    $insights = @()

    # Check for memory leaks (new without delete in same diff)
    $newCount = ($addedPatterns.Keys | Where-Object { $_ -match 'memory:(heap_alloc|malloc)' } |
        ForEach-Object { $addedPatterns[$_] } | Measure-Object -Sum).Sum
    $deleteCount = ($addedPatterns.Keys | Where-Object { $_ -match 'memory:(heap_free|free)' } |
        ForEach-Object { $addedPatterns[$_] } | Measure-Object -Sum).Sum

    if ($newCount -gt 0 -and $deleteCount -eq 0) {
        $smartPtrAdded = $addedPatterns.Keys | Where-Object { $_ -match 'memory:(unique_ptr|shared_ptr|make_unique|make_shared)' }
        if (-not $smartPtrAdded) {
            $insights += @{
                type = 'warning'
                code = 'HUG-001'
                message = "Memory allocation without deallocation - potential leak"
                suggestion = "Consider using smart pointers (unique_ptr, shared_ptr)"
            }
        }
    }

    # Check for threading without synchronization
    $threadOps = $addedPatterns.Keys | Where-Object { $_ -match 'threading:(std_thread|std_async)' }
    $syncOps = $addedPatterns.Keys | Where-Object { $_ -match 'threading:(mutex|lock_guard|atomic)' }
    if ($threadOps -and -not $syncOps) {
        $insights += @{
            type = 'warning'
            code = 'HUG-010'
            message = "Thread operations added without visible synchronization"
            suggestion = "Ensure proper synchronization for shared data"
        }
    }

    # Check for static variables (potential caching issues)
    $staticAdded = $addedPatterns.Keys | Where-Object { $_ -match 'caching:static_init' }
    if ($staticAdded) {
        $insights += @{
            type = 'info'
            code = 'HUG-020'
            message = "Static variable added - consider thread safety and initialization order"
            suggestion = "Ensure thread-safe initialization if accessed from multiple threads"
        }
    }

    # Check for removed error handling
    $removedTry = $removedPatterns.Keys | Where-Object { $_ -match 'error_handling:try_block' }
    $addedTry = $addedPatterns.Keys | Where-Object { $_ -match 'error_handling:try_block' }
    if ($removedTry -and -not $addedTry) {
        $insights += @{
            type = 'warning'
            code = 'HUG-030'
            message = "Error handling (try/catch) was removed"
            suggestion = "Ensure errors are still handled appropriately"
        }
    }

    # Check for unsafe operations added
    $unsafeAdded = $addedPatterns.Keys | Where-Object { $_ -match 'unsafe:' }
    if ($unsafeAdded) {
        $insights += @{
            type = 'critical'
            code = 'HUG-040'
            message = "Unsafe operation added"
            suggestion = "Review carefully for security and safety implications"
        }
    }

    # Generate summary
    $summaryParts = @()
    if ($tags -contains 'memory') { $summaryParts += 'Memory operations' }
    if ($tags -contains 'threading') { $summaryParts += 'Threading/concurrency' }
    if ($tags -contains 'caching') { $summaryParts += 'Caching/static data' }
    if ($tags -contains 'error_handling') { $summaryParts += 'Error handling' }
    if ($tags -contains 'unsafe') { $summaryParts += 'Unsafe operations' }
    if ($tags -contains 'io_operations') { $summaryParts += 'I/O operations' }
    if ($tags -contains 'api_changes') { $summaryParts += 'API changes' }

    $summary = if ($summaryParts.Count -gt 0) {
        $summaryParts -join ', '
    } else {
        'General code changes'
    }

    return @{
        tags        = $tags
        risk        = $risk
        details     = $allMatches
        insights    = $insights
        added       = $addedPatterns
        removed     = $removedPatterns
        summary     = $summary
        stats       = @{
            totalMatches   = $allMatches.Count
            addedPatterns  = $addedPatterns.Count
            removedPatterns = $removedPatterns.Count
        }
    }
}

function Format-AnalysisReport {
    <#
    .SYNOPSIS
        Formats analysis results for display.
    .PARAMETER Analysis
        The analysis result from Invoke-DiffAnalysis.
    .PARAMETER Verbose
        Show detailed pattern matches.
    #>
    param(
        [hashtable]$Analysis,
        [switch]$Verbose
    )

    $output = @()

    # Risk indicator
    $riskColor = switch ($Analysis.risk) {
        'critical' { 'DarkRed' }
        'high'     { 'Red' }
        'medium'   { 'Yellow' }
        'low'      { 'Green' }
        default    { 'Gray' }
    }

    $output += "Risk: $($Analysis.risk.ToUpper())"
    $output += "Tags: $($Analysis.tags -join ', ')"
    $output += "Summary: $($Analysis.summary)"

    # Insights/Warnings
    if ($Analysis.insights.Count -gt 0) {
        $output += ""
        $output += "=== Insights ==="
        foreach ($insight in $Analysis.insights) {
            $prefix = switch ($insight.type) {
                'critical' { '[!!!]' }
                'warning'  { '[!]' }
                'info'     { '[i]' }
                default    { '[-]' }
            }
            $output += "$prefix $($insight.code): $($insight.message)"
            if ($insight.suggestion) {
                $output += "    -> $($insight.suggestion)"
            }
        }
    }

    # Detailed matches (if verbose)
    if ($Verbose -and $Analysis.details.Count -gt 0) {
        $output += ""
        $output += "=== Pattern Matches ==="
        foreach ($detail in $Analysis.details | Select-Object -First 20) {
            $prefix = if ($detail.lineType -eq '+') { '+' } else { '-' }
            $output += "$prefix L$($detail.lineNumber) [$($detail.category)] $($detail.description)"
            $output += "  $($detail.code)"
        }
        if ($Analysis.details.Count -gt 20) {
            $output += "... and $($Analysis.details.Count - 20) more matches"
        }
    }

    return $output
}

function Get-ChangeClassification {
    <#
    .SYNOPSIS
        Classifies a change based on its patterns.
    .PARAMETER Analysis
        The analysis result.
    .OUTPUTS
        Classification: refactoring, feature, bugfix, optimization, or general
    #>
    param([hashtable]$Analysis)

    # Simple heuristics for classification
    $tags = $Analysis.tags
    $added = $Analysis.added
    $removed = $Analysis.removed

    # Refactoring: Patterns removed and similar added (e.g., raw ptr -> smart ptr)
    $memoryUpgrade = ($removed.Keys | Where-Object { $_ -match 'memory:heap_alloc' }) -and
                     ($added.Keys | Where-Object { $_ -match 'memory:(unique_ptr|shared_ptr)' })
    if ($memoryUpgrade) {
        return 'refactoring'
    }

    # Feature: New functionality added
    if ($added.Count -gt $removed.Count * 2) {
        return 'feature'
    }

    # Bugfix: Error handling added or defensive code
    if ($tags -contains 'error_handling' -and $added.Count -gt $removed.Count) {
        return 'bugfix'
    }

    # Optimization: Caching added
    if ($tags -contains 'caching' -and $added.Count -gt $removed.Count) {
        return 'optimization'
    }

    return 'general'
}

# ============================================================
# EXPORT INFO
# ============================================================

function Get-PatternCategories {
    <#
    .SYNOPSIS
        Returns list of all pattern categories.
    #>
    return $script:PatternDefinitions.Keys
}

function Get-PatternInfo {
    <#
    .SYNOPSIS
        Returns info about a specific pattern category.
    #>
    param([string]$Category)

    if ($script:PatternDefinitions.ContainsKey($Category)) {
        return $script:PatternDefinitions[$Category]
    }
    return $null
}

# Note: Functions are available when dot-sourced (. .\Patterns.ps1)
