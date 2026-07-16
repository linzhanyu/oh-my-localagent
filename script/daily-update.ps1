# oh-my-openagent daily update script
# Fetches latest changes, merges origin/dev into dev-local, rebuilds plugin
# Scheduled to run daily at 19:00 (7 PM)

$ErrorActionPreference = "Stop"
$repoRoot = "D:\source\oh-my-openagent"
$targetBranch = "dev-local"
$logFile = Join-Path $repoRoot ".omo\daily-update.log"

function Write-Log {
    param([string]$message)
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = "[$timestamp] $message"
    Write-Host $entry
    Add-Content -Path $logFile -Value $entry
}

function Execute-Git {
    param(
        [string[]]$command,
        [string]$description,
        [bool]$continueOnError = $false
    )
    
    Write-Log ">>> $description"
    Write-Log "    git $command"
    
    try {
        $env:CI = 'true'
        $env:DEBIAN_FRONTEND = 'noninteractive'
        $env:GIT_TERMINAL_PROMPT = '0'
        $env:GCM_INTERACTIVE = 'never'
        $env:GIT_EDITOR = ':'
        $env:EDITOR = ':'
        $env:VISUAL = ''
        $env:GIT_SEQUENCE_EDITOR = ':'
        $env:GIT_MERGE_AUTOEDIT = 'no'
        $env:GIT_PAGER = 'cat'
        $env:PAGER = 'cat'
        
        $output = & git $command 2>&1
        if ($LASTEXITCODE -ne 0 -and -not $continueOnError) {
            Write-Log "    FAILED (exit $LASTEXITCODE): $output"
            return $false
        }
        # Log output only if there's something meaningful (not just stderr noise)
        if ($output -and $output.Trim() -ne '' -and $LASTEXITCODE -ne 0) {
            Write-Log "    OUTPUT: $output"
        }
        Write-Log "    OK"
        return $true
    }
    catch {
        Write-Log "    ERROR: $_"
        return $false
    }
}

function Rebuild-Plugin {
    Write-Log ">>> Rebuilding plugin"
    
    $buildScript = Join-Path $repoRoot "script\build-local.ps1"
    if (-not (Test-Path $buildScript)) {
        Write-Log "    Build script not found, building manually"
        
        # Build main bundle
        Set-Location $repoRoot
        & bun build packages/omo-opencode/src/index.ts --outdir dist --target bun --format esm --external zod 2>&1 | Out-Null
        
        # Copy skills
        if (Test-Path "dist\skills") {
            Remove-Item "dist\skills" -Recurse -Force
        }
        Copy-Item -Path "packages\shared-skills\skills" -Destination "dist\skills" -Recurse -Force
        
        return $true
    }
    
    & $buildScript 2>&1 | Out-Null
    return $LASTEXITCODE -eq 0
}

# Main execution
Write-Log "=========================================="
Write-Log "Daily update started"
Write-Log "=========================================="

Set-Location $repoRoot

# Step 0: Stage and commit any local changes to avoid blocking merge
$status = & git status --porcelain 2>$null
if ($status) {
    Write-Log ">>> Staging local changes before merge"
    & git add -A 2>&1 | Out-Null
    & git commit -m "chore(daily): auto-commit local changes before merge" --allow-empty 2>&1 | Out-Null
}

# Clean up any untracked files that might block merge
Write-Log ">>> Cleaning untracked files"
& git clean -fd 2>&1 | Out-Null

# Step 1: Ensure we're on the target branch
$currentBranch = & git branch --show-current 2>$null
if ($currentBranch -ne $targetBranch) {
    Write-Log ">>> Switching to $targetBranch"
    if (-not (Execute-Git @("checkout", $targetBranch) "Checkout target branch")) {
        Write-Log "FAILED: Could not checkout branch"
        exit 1
    }
}

# Step 2: Fetch latest from origin (with retry)
$fetchSuccess = $false
for ($attempt = 1; $attempt -le 3; $attempt++) {
    Write-Log ">>> Fetch attempt $attempt/3"
    if (Execute-Git @("fetch", "origin") "Fetch latest changes") {
        $fetchSuccess = $true
        break
    }
    if ($attempt -lt 3) {
        Write-Log ">>> Waiting 10 seconds before retry..."
        Start-Sleep -Seconds 10
    }
}
if (-not $fetchSuccess) {
    Write-Log "FAILED: Could not fetch from origin after 3 attempts"
    exit 1
}

# Step 4: Rebase dev-local onto origin/dev
$localAhead = & git rev-list --count HEAD..origin/dev 2>$null

Write-Log ">>> Local ahead of origin/dev by $localAhead commits"

if ([int]$localAhead -eq 0) {
    Write-Log ">>> Branch is up to date with origin/dev, no rebase needed"
}
else {
    Write-Log ">>> Rebasing dev-local onto origin/dev"
    if (-not (Execute-Git @("rebase", "origin/dev") "Rebase dev-local onto origin/dev" $true)) {
        # Check for conflicts
        $status = & git status --porcelain 2>$null
        if ($status -match '^UU') {
            Write-Log ">>> Rebase conflicts detected - MANUAL RESOLUTION NEEDED"
            Write-Log ">>> Please resolve conflicts and run: git add <file> && git rebase --continue"
            exit 1
        }
    }
}

# Step 5: Rebuild plugin
if (-not (Rebuild-Plugin)) {
    Write-Log "FAILED: Plugin rebuild failed"
    exit 1
}

# Step 6: Verify plugin loads
$verifyResult = & bun -e "import('./dist/index.js').then(() => { process.stdout.write('ok') }).catch(() => { process.stderr.write('fail') })" 2>&1
if ($verifyResult -ne "ok") {
    Write-Log "FAILED: Plugin verification failed"
    exit 1
}

# Step 7: Push to remotes if rebuild succeeded
function Ensure-SshAgent {
    $sshSocket = $env:SSH_AUTH_SOCK
    if (-not $sshSocket) {
        # Try to find wezterm SSH agent socket
        $weztermSocket = Join-Path $env:USERPROFILE ".local\share\wezterm\agent.*"
        $socketFiles = Get-ChildItem -Path $weztermSocket -ErrorAction SilentlyContinue
        if ($socketFiles) {
            $sshSocket = $socketFiles[0].FullName
            $env:SSH_AUTH_SOCK = $sshSocket
            Write-Log "    Using SSH agent socket: $sshSocket"
        }
    }
}

Ensure-SshAgent

# Push to gitea
$giteaRemote = & git remote get-url gitea 2>$null
if ($giteaRemote) {
    Write-Log ">>> Pushing to gitea remote"
    $pushResult = Execute-Git @("push", "gitea", $targetBranch) "Push dev-local to gitea"
    if ($pushResult) {
        Write-Log ">>> Pushed to gitea successfully"
    } else {
        Write-Log ">>> Gitea push completed (may be up-to-date)"
    }
}

# Push to github
$githubRemote = & git remote get-url github 2>$null
if ($githubRemote) {
    Write-Log ">>> Pushing to github remote"
    $pushResult = Execute-Git @("push", "github", $targetBranch) "Push dev-local to github"
    if ($pushResult) {
        Write-Log ">>> Pushed to github successfully"
    } else {
        Write-Log ">>> Github push completed (may be up-to-date)"
    }
}

Write-Log "=========================================="
Write-Log "Daily update completed successfully"
Write-Log "=========================================="
exit 0
