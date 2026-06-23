# Quick build script for local development
# Usage: .\script\build-local.ps1

Write-Host "Building oh-my-openagent plugin..." -ForegroundColor Cyan

# Step 1: Build main plugin bundle
Write-Host "`n[1/3] Building plugin bundle..." -ForegroundColor Yellow
& bun build packages/omo-opencode/src/index.ts --outdir dist --target bun --format esm --external zod
if (-not $?) {
    Write-Host "Build failed!" -ForegroundColor Red
    exit 1
}

# Step 2: Copy skills assets
Write-Host "`n[2/3] Copying skills assets..." -ForegroundColor Yellow
if (Test-Path "dist\skills") {
    Remove-Item "dist\skills" -Recurse -Force
}
Copy-Item -Path "packages\shared-skills\skills" -Destination "dist\skills" -Recurse -Force

# Step 3: Verify
Write-Host "`n[3/3] Verifying plugin..." -ForegroundColor Yellow
$testResult = & bun -e "import('./dist/index.js').then(() => { process.stdout.write('ok') }).catch(() => { process.stderr.write('fail') })" 2>&1
if ($testResult -eq "ok") {
    Write-Host "`n✅ Plugin build successful! Restart opencode to apply." -ForegroundColor Green
} else {
    Write-Host "`n❌ Plugin verification failed: $testResult" -ForegroundColor Red
    exit 1
}
