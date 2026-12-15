@echo off
setlocal
title WoW Goblin Helper - 1-Click Updater
set "WGH_SELF=%~f0"
set "WGH_ARGS=%*"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$lines = [System.IO.File]::ReadAllLines($env:WGH_SELF); $idx = [Array]::IndexOf($lines, '# ::WGH_PS_START::'); if ($idx -lt 0) { Write-Error 'Corrupt updater script.'; exit 1 }; Invoke-Expression (($lines[($idx + 1)..($lines.Length - 1)]) -join \"`n\")"
echo.
pause
exit /b

# ::WGH_PS_START::
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Repo = 'stanojovski/wow-goblin-helper'
$AddonName = 'WowGoblinHelper'
$ForceReinstall = ($env:WGH_ARGS -match '(^|\s)(-f|--force|/force)(\s|$)')
$ConfigDir = Join-Path $env:APPDATA 'WowGoblinHelper'
$SavedPathFile = Join-Path $ConfigDir 'addons_path.txt'

Write-Host '========================================================' -ForegroundColor DarkYellow
Write-Host '       WoW Goblin Helper - 1-Click Addon Updater        ' -ForegroundColor Yellow
Write-Host '========================================================' -ForegroundColor DarkYellow
Write-Host ''

function Test-ValidForeverClientFolder([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir) -or -not (Test-Path -LiteralPath $Dir -PathType Container)) {
        return $false
    }
    $full = (Resolve-Path -LiteralPath $Dir).Path.TrimEnd('\', '/')
    if ($full -match '^[A-Za-z]:$') {
        return $false
    }
    # If this folder still contains a child _forever_ or World of Warcraft\_forever_, it is a parent folder (not the client folder)
    if ((Test-Path -LiteralPath (Join-Path $full '_forever_') -PathType Container) -or
        (Test-Path -LiteralPath (Join-Path $full 'World of Warcraft\_forever_') -PathType Container)) {
        return $false
    }
    $leaf = Split-Path $full -Leaf
    if ($leaf -ieq '_forever_') {
        return (Test-Path -LiteralPath (Join-Path $full 'Wow.exe')) -or
               (Test-Path -LiteralPath (Join-Path $full 'WowClassic.exe')) -or
               (Test-Path -LiteralPath (Join-Path $full 'Wow-64.exe')) -or
               (Test-Path -LiteralPath (Join-Path $full '.flavor.info')) -or
               (Test-Path -LiteralPath (Join-Path $full 'Data') -PathType Container) -or
               (Test-Path -LiteralPath (Join-Path $full 'WTF') -PathType Container) -or
               (Test-Path -LiteralPath (Join-Path $full 'Interface') -PathType Container)
    }
    return (Test-Path -LiteralPath (Join-Path $full 'Wow.exe')) -or
           (Test-Path -LiteralPath (Join-Path $full 'WowClassic.exe')) -or
           (Test-Path -LiteralPath (Join-Path $full 'Wow-64.exe'))
}

# Pure read-only resolver (never creates folders on disk during probing); returns the canonical Forever client folder or $null
function Resolve-ForeverClientFolder([string]$Candidate) {
    if ([string]::IsNullOrWhiteSpace($Candidate) -or -not (Test-Path -LiteralPath $Candidate -PathType Container)) {
        return $null
    }
    $full = (Resolve-Path -LiteralPath $Candidate).Path.TrimEnd('\', '/')
    $leaf = Split-Path $full -Leaf
    $parent = Split-Path $full -Parent
    $pLeaf = if ($parent) { Split-Path $parent -Leaf } else { '' }
    $gParent = if ($parent) { Split-Path $parent -Parent } else { '' }
    $gpLeaf = if ($gParent) { Split-Path $gParent -Leaf } else { '' }
    $ggParent = if ($gParent) { Split-Path $gParent -Parent } else { '' }

    if ($leaf -ieq $AddonName -and $pLeaf -ieq 'AddOns' -and $gpLeaf -ieq 'Interface') {
        if (Test-ValidForeverClientFolder $ggParent) { return $ggParent }
        return $null
    }
    if ($leaf -ieq 'AddOns' -and $pLeaf -ieq 'Interface') {
        if (Test-ValidForeverClientFolder $gParent) { return $gParent }
        return $null
    }
    if ($leaf -ieq 'Interface') {
        if (Test-ValidForeverClientFolder $parent) { return $parent }
        return $null
    }

    # Check child World of Warcraft\_forever_ and child _forever_ BEFORE testing $full itself!
    $wowForever = Join-Path $full 'World of Warcraft\_forever_'
    if (Test-ValidForeverClientFolder $wowForever) { return $wowForever }

    $childForever = Join-Path $full '_forever_'
    if (Test-ValidForeverClientFolder $childForever) { return $childForever }

    if (Test-ValidForeverClientFolder $full) { return $full }
    return $null
}

function Ensure-AddOnsFolderForClient([string]$ClientDir) {
    if (-not (Test-ValidForeverClientFolder $ClientDir)) {
        return $null
    }
    $ao = Join-Path $ClientDir 'Interface\AddOns'
    if (-not (Test-Path -LiteralPath $ao -PathType Container)) {
        New-Item -ItemType Directory -Path $ao -Force | Out-Null
    }
    return (Resolve-Path -LiteralPath $ao).Path
}

function Find-AddOnsFolder {
    $scriptDir = Split-Path $env:WGH_SELF -Parent
    $clientFromScript = Resolve-ForeverClientFolder $scriptDir
    if ($clientFromScript) {
        return Ensure-AddOnsFolderForClient $clientFromScript
    }

    if (Test-Path -LiteralPath $SavedPathFile) {
        $saved = (Get-Content -LiteralPath $SavedPathFile -Raw).Trim()
        $clientFromSaved = Resolve-ForeverClientFolder $saved
        if ($clientFromSaved) {
            return Ensure-AddOnsFolderForClient $clientFromSaved
        }
    }

    $relCandidates = @(
        'World of Warcraft\_forever_',
        'Games\World of Warcraft\_forever_',
        'Program Files (x86)\World of Warcraft\_forever_',
        'Program Files\World of Warcraft\_forever_',
        'WoW Forever\_forever_',
        'WoW Forever',
        'Games\WoW Forever'
    )
    foreach ($drive in (Get-PSDrive -PSProvider FileSystem | Where-Object { $_.Root -match '^[A-Z]:\\$' })) {
        foreach ($rel in $relCandidates) {
            $cand = Join-Path $drive.Root $rel
            $clientFound = Resolve-ForeverClientFolder $cand
            if ($clientFound) {
                return Ensure-AddOnsFolderForClient $clientFound
            }
        }
    }

    Write-Host 'Could not auto-detect your WoW: Forever folder.' -ForegroundColor Yellow
    Write-Host 'Please select your "World of Warcraft\_forever_" folder in the dialog...' -ForegroundColor Cyan
    Add-Type -AssemblyName System.Windows.Forms
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Select your World of Warcraft\_forever_ folder (or Interface\AddOns folder)'
    $dlg.ShowNewFolderButton = $false
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $clientPicked = Resolve-ForeverClientFolder $dlg.SelectedPath
        if ($clientPicked) {
            $resolvedAO = Ensure-AddOnsFolderForClient $clientPicked
            if (-not (Test-Path -LiteralPath $ConfigDir)) { New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null }
            [System.IO.File]::WriteAllText($SavedPathFile, $resolvedAO)
            return $resolvedAO
        }
        Write-Host "[ERROR] Selected folder '$($dlg.SelectedPath)' does not look like a WoW _forever_ or Interface\AddOns folder." -ForegroundColor Red
        return $null
    }
    Write-Host '[CANCELLED] No folder selected.' -ForegroundColor Yellow
    return $null
}

try {
    $addOnsDir = Find-AddOnsFolder
    if (-not $addOnsDir) { exit 1 }

    # Remember detected path for instant future runs from Desktop
    if (-not (Test-Path -LiteralPath $ConfigDir)) { New-Item -ItemType Directory -Path $ConfigDir -Force | Out-Null }
    [System.IO.File]::WriteAllText($SavedPathFile, $addOnsDir)

    $targetAddonDir = Join-Path $addOnsDir $AddonName
    $targetToc = Join-Path $targetAddonDir "$AddonName.toc"

    if (Test-Path -LiteralPath $targetAddonDir) {
        $item = Get-Item -LiteralPath $targetAddonDir -Force
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
            Write-Host "[SKIP] '$targetAddonDir' is a developer symlink/junction." -ForegroundColor Yellow
            Write-Host '       Refusing to overwrite your live development workspace.' -ForegroundColor Yellow
            exit 0
        }
    }

    $installedVerStr = $null
    if (Test-Path -LiteralPath $targetToc) {
        $tocRaw = Get-Content -LiteralPath $targetToc -Raw
        if ($tocRaw -match '(?m)^##\s*Version:\s*(\d+\.\d+\.\d+)\s*$') {
            $installedVerStr = $Matches[1]
        }
    }

    Write-Host "Target AddOns : $addOnsDir" -ForegroundColor Gray
    Write-Host "Installed     : $(if ($installedVerStr) { 'v' + $installedVerStr } else { 'Not installed' })" -ForegroundColor Gray
    Write-Host "Checking GitHub ($Repo) for the latest release..." -ForegroundColor Cyan

    $apiUrl = "https://api.github.com/repos/$Repo/releases/latest"
    $headers = @{
        'User-Agent' = 'WowGoblinHelper-Updater'
        'Accept'     = 'application/vnd.github+json'
    }

    try {
        $release = Invoke-RestMethod -Uri $apiUrl -Headers $headers -Method Get
    } catch {
        $statusCode = $null
        if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
            $statusCode = [int]$_.Exception.Response.StatusCode
        }
        if ($statusCode -eq 404) {
            Write-Host ''
            Write-Host "[INFO] No release has been published yet at https://github.com/$Repo/releases" -ForegroundColor Yellow
            exit 1
        }
        throw
    }

    $latestVerStr = ($release.tag_name -replace '^v', '').Trim()
    if ($latestVerStr -notmatch '^\d+\.\d+\.\d+$') {
        throw "Unexpected release tag format '$($release.tag_name)'."
    }

    $needsUpdate = $ForceReinstall -or (-not $installedVerStr) -or ([version]$latestVerStr -gt [version]$installedVerStr)
    if (-not $needsUpdate) {
        Write-Host ''
        Write-Host "[OK] WoW Goblin Helper is already up to date (v$installedVerStr)!" -ForegroundColor Green
        exit 0
    }

    $asset = $release.assets | Where-Object { $_.name -ieq 'WowGoblinHelper.zip' } | Select-Object -First 1
    $downloadUrl = if ($asset) { $asset.browser_download_url } else { $release.zipball_url }
    if (-not $downloadUrl) {
        throw 'Release does not contain a downloadable zip archive.'
    }

    $tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("wgh_update_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
    try {
        $zipFile = Join-Path $tempRoot 'WowGoblinHelper.zip'
        Write-Host "Downloading v$latestVerStr..." -ForegroundColor Cyan
        Invoke-WebRequest -Uri $downloadUrl -Headers $headers -OutFile $zipFile -UseBasicParsing

        $extractDir = Join-Path $tempRoot 'extracted'
        Expand-Archive -LiteralPath $zipFile -DestinationPath $extractDir -Force

        $extractedToc = Get-ChildItem -Path $extractDir -Recurse -Filter "$AddonName.toc" -File |
            Where-Object { (Split-Path $_.DirectoryName -Leaf) -ieq $AddonName } |
            Select-Object -First 1

        if (-not $extractedToc) {
            throw "Downloaded archive did not contain '$AddonName\$AddonName.toc'."
        }

        $sourceAddonDir = $extractedToc.DirectoryName

        # Stage & swap cleanly so WTF/SavedVariables are never touched and partial downloads never delete existing files
        $backupDir = Join-Path $tempRoot 'backup_old'
        if (Test-Path -LiteralPath $targetAddonDir) {
            Move-Item -LiteralPath $targetAddonDir -Destination $backupDir -Force
        }
        try {
            Copy-Item -LiteralPath $sourceAddonDir -Destination $targetAddonDir -Recurse -Force
        } catch {
            if ((Test-Path -LiteralPath $backupDir) -and -not (Test-Path -LiteralPath $targetAddonDir)) {
                Move-Item -LiteralPath $backupDir -Destination $targetAddonDir -Force
            }
            throw
        }

        Write-Host ''
        if ($installedVerStr) {
            Write-Host "[OK] Updated WoW Goblin Helper: v$installedVerStr -> v$latestVerStr!" -ForegroundColor Green
        } else {
            Write-Host "[OK] Installed WoW Goblin Helper v$latestVerStr!" -ForegroundColor Green
        }
        Write-Host "     Location: $targetAddonDir" -ForegroundColor Gray

        $wowProc = Get-Process -Name 'Wow', 'WowClassic', 'Wow-64' -ErrorAction SilentlyContinue
        if ($wowProc) {
            Write-Host ''
            Write-Host '[NOTE] World of Warcraft is currently running — type /reload in-game to load the update!' -ForegroundColor Yellow
        }
    } finally {
        if (Test-Path -LiteralPath $tempRoot) {
            Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
} catch {
    Write-Host ''
    Write-Host "[ERROR] Update failed: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}
