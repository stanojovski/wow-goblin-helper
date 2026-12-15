param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Version,

    [switch]$Push
)

$ErrorActionPreference = 'Stop'
$cleanVer = $Version.Trim() -replace '^v', ''
if ($cleanVer -notmatch '^\d+\.\d+\.\d+$') {
    throw "Invalid version '$Version'. Expected semantic version like 2.6.1 or v2.6.1."
}

$repoRoot = Split-Path -Parent $PSScriptRoot
$tocPath = Join-Path $repoRoot 'WowGoblinHelper\WowGoblinHelper.toc'
$testTocPath = Join-Path $repoRoot 'WowGoblinHelper_Tests\WowGoblinHelper_Tests.toc'
$initLuaPath = Join-Path $repoRoot 'WowGoblinHelper\Core\Init.lua'

function Set-FileVersion($path, $pattern, $replacement) {
    $raw = [System.IO.File]::ReadAllText($path)
    $updated = [regex]::Replace($raw, $pattern, $replacement)
    if ($updated -eq $raw -and $raw -notmatch [regex]::Escape($cleanVer)) {
        throw "Failed to update version pattern in $path"
    }
    [System.IO.File]::WriteAllText($path, $updated, (New-Object System.Text.UTF8Encoding($false)))
}

Set-FileVersion $tocPath '(?m)^##\s*Version:\s*\S+.*$' "## Version: $cleanVer"
Set-FileVersion $testTocPath '(?m)^##\s*Version:\s*\S+.*$' "## Version: $cleanVer"
Set-FileVersion $initLuaPath 'WGH\.version\s*=\s*"[^"]+"' "WGH.version = `"$cleanVer`""

Write-Host "[OK] Stamped version v$cleanVer across WowGoblinHelper.toc, Init.lua, and WowGoblinHelper_Tests.toc." -ForegroundColor Green

$global:LASTEXITCODE = 0
& (Join-Path $PSScriptRoot 'check_lua.ps1')
if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
    throw "Static verification failed; aborting release."
}

if ($Push) {
    Push-Location $repoRoot
    try {
        git add WowGoblinHelper WowGoblinHelper_Tests scripts .github Update-WGH.bat update-wgh.sh README.md .gitignore .gitattributes
        git commit -m "Release v$cleanVer"
        git tag "v$cleanVer"
        git push origin main --tags
        Write-Host "[OK] Pushed commit and tag v$cleanVer to GitHub! GitHub Actions is now building the release." -ForegroundColor Green
    } finally {
        Pop-Location
    }
} else {
    Write-Host ""
    Write-Host "Next steps to publish v$cleanVer on GitHub Releases:" -ForegroundColor Cyan
    Write-Host "  git add -A"
    Write-Host "  git commit -m `"Release v$cleanVer`""
    Write-Host "  git tag v$cleanVer"
    Write-Host "  git push origin main --tags"
}
