<#
.SYNOPSIS
Convenience wrapper for the Git worktree workflow documented in docs/GIT_WORKFLOW.md.

.DESCRIPTION
Commands:
  new <branch> [-Base <ref>]   Create (or attach) a worktree outside the repository.
  list                         List all worktrees.
  sync <branch-or-path>        Fetch and rebase an owned feature worktree onto origin/develop.
  remove <branch-or-path>      Remove a clean worktree (primary and protected worktrees are guarded).
  prune                        Prune stale worktree metadata.
  help                         Show this help.

Default worktree root: sibling directory "<main-repo>-wt" (override with -WorktreeRoot or VTG_WORKTREE_DIR).

.EXAMPLE
  .\scripts\worktree.ps1 new feat/m1-common-ir
.EXAMPLE
  .\scripts\worktree.ps1 sync feat/m1-common-ir
.EXAMPLE
  .\scripts\worktree.ps1 remove feat/m1-common-ir
.EXAMPLE
  .\scripts\worktree.ps1 list
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [ValidateSet('new', 'list', 'sync', 'remove', 'prune', 'help')]
    [string]$Command,

    [Parameter(Position = 1)]
    [string]$Selector,

    [string]$Base = 'origin/develop',

    [string]$WorktreeRoot = $env:VTG_WORKTREE_DIR,

    [switch]$NoFetch,

    [switch]$Force
)

$ErrorActionPreference = 'Stop'

function Write-Usage {
    @'
Usage:
  .\scripts\worktree.ps1 new <branch> [-Base <ref>] [-WorktreeRoot <dir>] [-NoFetch]
  .\scripts\worktree.ps1 list
  .\scripts\worktree.ps1 sync <branch-or-path> [-NoFetch]
  .\scripts\worktree.ps1 remove <branch-or-path> [-Force]
  .\scripts\worktree.ps1 prune

Notes:
  - New branches are created from -Base (default: origin/develop) after git fetch.
  - If the local branch exists, its worktree is created from that branch.
  - Else if origin/<branch> exists, a tracking local branch is created from it.
  - Worktrees are created outside the main repository (default: <main-repo>-wt).
  - Branch names containing '/' are flattened to '-' in the directory name.
  - sync rebases only a clean, non-protected (not develop/main) feature worktree.
  - remove refuses the primary worktree and dirty worktrees unless -Force is given.
'@ | Write-Host
}

function Get-WorktreeEntries {
    $entries = New-Object System.Collections.ArrayList
    $current = $null
    $lines = & git -C $script:MainRoot worktree list --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "Unable to inspect worktrees in '$($script:MainRoot)'."
    }
    foreach ($line in $lines) {
        if ($line -match '^worktree (.+)$') {
            if ($null -ne $current) {
                [void]$entries.Add([pscustomobject]$current)
            }
            $current = @{ Path = $Matches[1].Trim(); Branch = $null; Detached = $false; Bare = $false; Primary = $false }
        }
        elseif ($line -match '^branch refs/heads/(.+)$') {
            if ($null -ne $current) { $current.Branch = $Matches[1].Trim() }
        }
        elseif ($line -eq 'detached') {
            if ($null -ne $current) { $current.Detached = $true }
        }
        elseif ($line -eq 'bare') {
            if ($null -ne $current) { $current.Bare = $true }
        }
    }
    if ($null -ne $current) {
        [void]$entries.Add([pscustomobject]$current)
    }
    if ($entries.Count -gt 0) {
        $entries[0].Primary = $true
    }
    return $entries
}

function Test-RefExists {
    param([Parameter(Mandatory = $true)][string]$Ref)
    & git -C $script:MainRoot show-ref --verify --quiet $Ref
    return ($LASTEXITCODE -eq 0)
}

function Resolve-WorktreeEntry {
    param([Parameter(Mandatory = $true)][string]$Value)
    $entries = @(Get-WorktreeEntries)
    foreach ($entry in $entries) {
        if ($entry.Branch -and $entry.Branch -eq $Value) {
            return $entry
        }
    }
    $targetPath = $null
    try {
        $targetPath = [System.IO.Path]::GetFullPath($Value)
    }
    catch {
        $targetPath = $null
    }
    if ($targetPath) {
        foreach ($entry in $entries) {
            $entryPath = [System.IO.Path]::GetFullPath($entry.Path)
            if ($entryPath -ieq $targetPath) {
                return $entry
            }
        }
    }
    return $null
}

function Invoke-GitChecked {
    param(
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$Directory
    )
    & git -C $Directory @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "git $($Arguments -join ' ') failed with exit code $LASTEXITCODE."
    }
}

function New-Worktree {
    if ([string]::IsNullOrWhiteSpace($Selector)) {
        throw 'Usage: .\scripts\worktree.ps1 new <branch> [-Base <ref>]'
    }
    $branch = $Selector.Trim()
    $null = & git -C $script:MainRoot check-ref-format --branch $branch
    if ($LASTEXITCODE -ne 0) {
        throw "Invalid branch name: '$branch'."
    }

    if (-not $NoFetch) {
        Invoke-GitChecked -Directory $script:MainRoot -Arguments @('fetch', 'origin', '--prune')
    }

    $existing = @(Get-WorktreeEntries) | Where-Object { $_.Branch -eq $branch } | Select-Object -First 1
    if ($existing) {
        throw "Branch '$branch' is already checked out at '$($existing.Path)'."
    }

    $leaf = $branch -replace '[\\/:*?"<>|]', '-'
    if ([string]::IsNullOrWhiteSpace($WorktreeRoot)) {
        $wtRoot = "$($script:MainRoot)-wt"
    }
    else {
        $wtRoot = $WorktreeRoot
    }
    $path = [System.IO.Path]::GetFullPath((Join-Path $wtRoot $leaf))
    $mainFull = [System.IO.Path]::GetFullPath($script:MainRoot).TrimEnd('\', '/')
    $sep = [System.IO.Path]::DirectorySeparatorChar

    if ($path -ieq $mainFull -or $path.StartsWith($mainFull + $sep, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Refusing to create a worktree inside the repository: '$path'. Use a sibling directory (see docs/GIT_WORKFLOW.md)."
    }
    $existingPaths = @(Get-WorktreeEntries) | ForEach-Object { [System.IO.Path]::GetFullPath($_.Path) }
    foreach ($p in $existingPaths) {
        if ($p -ieq $path) {
            throw "A worktree already exists at '$path'."
        }
    }
    if (Test-Path -LiteralPath $path) {
        throw "Path already exists: '$path'. Remove it first or pass -WorktreeRoot."
    }

    [void](New-Item -ItemType Directory -Force -Path $wtRoot)

    $localExists = Test-RefExists -Ref "refs/heads/$branch"
    $remoteExists = Test-RefExists -Ref "refs/remotes/origin/$branch"

    if ($localExists) {
        Invoke-GitChecked -Directory $script:MainRoot -Arguments @('worktree', 'add', $path, $branch)
        $source = "existing local branch '$branch'"
    }
    elseif ($remoteExists) {
        Invoke-GitChecked -Directory $script:MainRoot -Arguments @('worktree', 'add', '--track', '-b', $branch, $path, "origin/$branch")
        $source = "existing remote branch 'origin/$branch'"
    }
    else {
        $baseSpec = "$($Base)^{commit}"
        $null = & git -C $script:MainRoot rev-parse --verify --quiet $baseSpec
        if ($LASTEXITCODE -ne 0) {
            throw "Base ref '$Base' does not exist. Create and push 'develop' first (docs/GIT_WORKFLOW.md section 3), or pass -Base."
        }
        $baseShort = (& git -C $script:MainRoot rev-parse --short $baseSpec).Trim()
        Invoke-GitChecked -Directory $script:MainRoot -Arguments @('worktree', 'add', '--no-track', '-b', $branch, $path, $Base)
        $source = "$Base @ $baseShort"
    }

    Write-Host ''
    Write-Host 'Worktree ready'
    Write-Host "  Path  : $path"
    Write-Host "  Branch: $branch ($source)"
    Write-Host ''
    Write-Host 'Next:'
    Write-Host "  cd `"$path`""
    Write-Host '  # If the app needs local env: Copy-Item .env.example .env (never commit it)'
    Write-Host '  .\mvnw.cmd -B verify'
}

function Show-Worktrees {
    Invoke-GitChecked -Directory $script:MainRoot -Arguments @('worktree', 'list')
}

function Sync-Worktree {
    if ([string]::IsNullOrWhiteSpace($Selector)) {
        throw 'Usage: .\scripts\worktree.ps1 sync <branch-or-path>'
    }
    $entry = Resolve-WorktreeEntry -Value $Selector
    if ($null -eq $entry) {
        throw "No worktree found for '$Selector'."
    }
    if ($entry.Branch -eq 'develop' -or $entry.Branch -eq 'main') {
        throw "Refusing to rebase protected branch '$($entry.Branch)'. Update it only with 'git pull --ff-only origin <branch>' from its worktree."
    }
    if ($entry.Detached -or -not $entry.Branch) {
        throw "Worktree '$($entry.Path)' is not on a local branch; sync aborted."
    }
    if (-not $NoFetch) {
        Invoke-GitChecked -Directory $script:MainRoot -Arguments @('fetch', 'origin', '--prune')
    }
    $dirty = & git -C $entry.Path status --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "git status failed in '$($entry.Path)'."
    }
    if ($dirty) {
        throw "Worktree '$($entry.Path)' has uncommitted or untracked changes. Commit or stash them before syncing."
    }
    $null = & git -C $entry.Path rev-parse --verify --quiet origin/develop
    if ($LASTEXITCODE -ne 0) {
        throw "Ref 'origin/develop' does not exist. Push develop first or use -NoFetch only after fetching."
    }
    & git -C $entry.Path rebase origin/develop
    if ($LASTEXITCODE -ne 0) {
        throw "Rebase stopped (exit $LASTEXITCODE). Resolve conflicts in '$($entry.Path)', then run 'git rebase --continue' (or 'git rebase --abort'). Re-run verify afterward."
    }
    Write-Host "Rebased '$($entry.Branch)' onto origin/develop."
    Write-Host "If '$($entry.Branch)' is already pushed, run: git push --force-with-lease (only for your own feature branch)."
}

function Remove-Worktree {
    if ([string]::IsNullOrWhiteSpace($Selector)) {
        throw 'Usage: .\scripts\worktree.ps1 remove <branch-or-path> [-Force]'
    }
    $entry = Resolve-WorktreeEntry -Value $Selector
    if ($null -eq $entry) {
        throw "No worktree found for '$Selector'."
    }
    if ($entry.Primary) {
        throw "Refusing to remove the primary worktree at '$($entry.Path)'."
    }
    if ($entry.Branch -eq 'develop' -and -not $Force) {
        throw "Refusing to remove the 'develop' integration worktree without -Force."
    }
    $dirty = & git -C $entry.Path status --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "git status failed in '$($entry.Path)'."
    }
    if ($dirty -and -not $Force) {
        throw "Worktree '$($entry.Path)' has uncommitted or untracked changes. Commit/stash them, or pass -Force to discard them."
    }
    $arguments = @('worktree', 'remove')
    if ($Force) {
        $arguments += '--force'
    }
    $arguments += $entry.Path
    Invoke-GitChecked -Directory $script:MainRoot -Arguments $arguments
    Write-Host "Removed worktree '$($entry.Path)'."
    if ($entry.Branch) {
        Write-Host "Branch '$($entry.Branch)' still exists. Delete it only after its PR is merged (e.g. git branch -D $($entry.Branch))."
    }
}

try {
    $lines = & git -C $PSScriptRoot worktree list --porcelain
    if ($LASTEXITCODE -ne 0) {
        throw "Not inside a Git work tree: '$PSScriptRoot'."
    }
    $script:MainRoot = $null
    foreach ($line in $lines) {
        if ($line -match '^worktree (.+)$') {
            $script:MainRoot = $Matches[1].Trim()
            break
        }
    }
    if (-not $script:MainRoot) {
        throw "Unable to determine the primary worktree."
    }

    switch ($Command) {
        'new' { New-Worktree }
        'list' { Show-Worktrees }
        'sync' { Sync-Worktree }
        'remove' { Remove-Worktree }
        'prune' { Invoke-GitChecked -Directory $script:MainRoot -Arguments @('worktree', 'prune', '--verbose') }
        'help' { Write-Usage }
    }
}
catch {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
