$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$tocPath = Join-Path $repoRoot 'WowGoblinHelper\WowGoblinHelper.toc'
$testTocPath = Join-Path $repoRoot 'WowGoblinHelper_Tests\WowGoblinHelper_Tests.toc'
$initLuaPath = Join-Path $repoRoot 'WowGoblinHelper\Core\Init.lua'
$addonDir = Split-Path $tocPath -Parent
$testAddonDir = Split-Path $testTocPath -Parent

$prodFiles = Get-Content $tocPath | Where-Object { $_ -and $_ -notmatch '^\s*#' } | ForEach-Object {
    $rel = $_.Trim() -replace '/', [System.IO.Path]::DirectorySeparatorChar
    [System.IO.Path]::GetFullPath((Join-Path $addonDir $rel))
}
$testFiles = Get-Content $testTocPath | Where-Object { $_ -and $_ -notmatch '^\s*#' } | ForEach-Object {
    $rel = $_.Trim() -replace '/', [System.IO.Path]::DirectorySeparatorChar
    [System.IO.Path]::GetFullPath((Join-Path $testAddonDir $rel))
}
$files = @($prodFiles) + @($testFiles)
$errors = @()

# Verify semantic version consistency across WowGoblinHelper.toc, Core/Init.lua, and WowGoblinHelper_Tests.toc
$tocRaw = Get-Content $tocPath -Raw
$testTocRaw = Get-Content $testTocPath -Raw
$initRaw = Get-Content $initLuaPath -Raw
$tocVer = if ($tocRaw -match '(?m)^##\s*Version:\s*(\d+\.\d+\.\d+)\s*$') { $Matches[1] } else { '' }
$testVer = if ($testTocRaw -match '(?m)^##\s*Version:\s*(\d+\.\d+\.\d+)\s*$') { $Matches[1] } else { '' }
$initVer = if ($initRaw -match 'WGH\.version\s*=\s*"(\d+\.\d+\.\d+)"') { $Matches[1] } else { '' }

if (-not $tocVer) { $errors += "MISSING_VERSION in WowGoblinHelper.toc" }
if ($tocVer -ne $initVer) { $errors += "VERSION_MISMATCH: WowGoblinHelper.toc ($tocVer) != Core/Init.lua ($initVer)" }
if ($tocVer -ne $testVer) { $errors += "VERSION_MISMATCH: WowGoblinHelper.toc ($tocVer) != WowGoblinHelper_Tests.toc ($testVer)" }

if (Test-Path (Join-Path $addonDir 'Tests')) { $errors += "UNEXPECTED Tests folder still inside WowGoblinHelper" }

# Ensure zero untracked/orphan .lua files exist outside .toc manifests
$tocSet = @{}
foreach ($f in $files) { $tocSet[$f.ToLowerInvariant()] = $true }
foreach ($diskLua in (Get-ChildItem -Path $addonDir, $testAddonDir -Recurse -Filter '*.lua')) {
    $full = [System.IO.Path]::GetFullPath($diskLua.FullName).ToLowerInvariant()
    if (-not $tocSet.ContainsKey($full)) {
        $errors += "ORPHAN_LUA_NOT_IN_TOC: $($diskLua.FullName)"
    }
}

$totalLines = 0
$maxFileLines = 0
$maxFileName = ''

foreach ($f in $files) {
    if (-not (Test-Path $f)) { $errors += "MISSING FILE: $f"; continue }
    $raw = Get-Content $f -Raw
    $lines = Get-Content $f
    $totalLines += $lines.Count
    if ($lines.Count -gt $maxFileLines) {
        $maxFileLines = $lines.Count
        $maxFileName = Split-Path $f -Leaf
    }
    if ($lines.Count -gt 900) {
        $errors += "OVERSIZED_FILE (>900 lines): $(Split-Path $f -Leaf) has $($lines.Count) lines"
    }

    $clean = [regex]::Replace($raw, '--\[(=*)\[[\s\S]*?\]\1\]', '')
    $clean = [regex]::Replace($clean, '\[(=*)\[[\s\S]*?\]\1\]', '""')

    $cleanLines = foreach ($l in ($clean -split "`r?`n")) {
        $sb = New-Object System.Text.StringBuilder
        $inStr = $null
        for ($i = 0; $i -lt $l.Length; $i++) {
            $ch = $l[$i]
            if ($null -ne $inStr) {
                if ($ch -eq '\') { $i++; continue }
                if ($ch -eq $inStr) { $inStr = $null }
            } else {
                if ($ch -eq '-' -and ($i + 1) -lt $l.Length -and $l[$i + 1] -eq '-') { break }
                if ($ch -eq '"' -or $ch -eq "'") {
                    $inStr = $ch
                    [void]$sb.Append('""')
                } else {
                    [void]$sb.Append($ch)
                }
            }
        }
        $sb.ToString()
    }
    $c = $cleanLines -join "`n"
    $opens = ([regex]::Matches($c, '\b(?:function|if|do)\b')).Count
    $ends  = ([regex]::Matches($c, '\bend\b')).Count
    $reps  = ([regex]::Matches($c, '\brepeat\b')).Count
    $untils = ([regex]::Matches($c, '\buntil\b')).Count
    $lpar  = ([regex]::Matches($c, '\(')).Count
    $rpar  = ([regex]::Matches($c, '\)')).Count
    $lcur  = ([regex]::Matches($c, '\{')).Count
    $rcur  = ([regex]::Matches($c, '\}')).Count
    $lsqb  = ([regex]::Matches($c, '\[')).Count
    $rsqb  = ([regex]::Matches($c, '\]')).Count
    if ($opens -ne $ends) { $errors += "BLOCK_MISMATCH in $(Split-Path $f -Leaf): opens=$opens ends=$ends" }
    if ($reps -ne $untils) { $errors += "REPEAT_MISMATCH in $(Split-Path $f -Leaf): repeat=$reps until=$untils" }
    if ($lpar -ne $rpar) { $errors += "PAREN_MISMATCH in $(Split-Path $f -Leaf): (=$lpar )=$rpar" }
    if ($lcur -ne $rcur) { $errors += "BRACE_MISMATCH in $(Split-Path $f -Leaf): {=$lcur }=$rcur" }
    if ($lsqb -ne $rsqb) { $errors += "BRACKET_MISMATCH in $(Split-Path $f -Leaf): [=$lsqb ]=$rsqb" }
    if ($c -match '\bgoto\b') { $errors += "GOTO in $(Split-Path $f -Leaf)" }

    # Lua 5.1 LUAI_MAXVARS = 200 active local variables per function check
    $blockStack = New-Object System.Collections.Generic.List[hashtable]
    $blockStack.Add(@{ kind = 'chunk'; locals = 0 })
    $tokenPattern = '\blocal\s+function\s+[A-Za-z_]\w*\s*\(([^)]*)\)|\bfunction\s*(?:[A-Za-z_]\w*(?:[:\.][A-Za-z_]\w*)*)?\s*\(([^)]*)\)|\blocal\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)|\bfor\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)\s+(?:=|\bin\b)\s*[^d]*\bdo\b|\b(if|do|repeat|end|until)\b'
    foreach ($tm in [regex]::Matches($c, $tokenPattern)) {
        if ($tm.Value -like 'local function*') {
            $blockStack[$blockStack.Count - 1].locals += 1
            $pCount = @($tm.Groups[1].Value -split ',' | Where-Object { $_.Trim() -and $_.Trim() -ne '...' }).Count
            $blockStack.Add(@{ kind = 'func'; locals = $pCount })
        } elseif ($tm.Value -like 'function*') {
            $pCount = @($tm.Groups[2].Value -split ',' | Where-Object { $_.Trim() -and $_.Trim() -ne '...' }).Count
            $blockStack.Add(@{ kind = 'func'; locals = $pCount })
        } elseif ($tm.Groups[3].Success) {
            $vCount = ($tm.Groups[3].Value -split ',').Count
            $blockStack[$blockStack.Count - 1].locals += $vCount
        } elseif ($tm.Groups[4].Success) {
            $vCount = ($tm.Groups[4].Value -split ',').Count + 3
            $blockStack.Add(@{ kind = 'block'; locals = $vCount })
        } else {
            $kw = $tm.Groups[5].Value
            if ($kw -in @('if','do','repeat')) {
                $blockStack.Add(@{ kind = 'block'; locals = 0 })
            } elseif ($kw -in @('end','until')) {
                if ($blockStack.Count -gt 1) { $blockStack.RemoveAt($blockStack.Count - 1) }
            }
        }
        $activeLocals = 0
        for ($bi = $blockStack.Count - 1; $bi -ge 0; $bi--) {
            $activeLocals += $blockStack[$bi].locals
            if ($blockStack[$bi].kind -in @('func','chunk')) { break }
        }
        if ($activeLocals -gt 180) {
            $errors += "TOO_MANY_LOCALS ($activeLocals > 180) in $(Split-Path $f -Leaf)"
            break
        }
    }
}

# Verify Data/VendorSupplies.lua NPC tables: zero duplicate keys, exact count = 195, zero orphan keys, zero faction overlap
$suppliesRaw = Get-Content (Join-Path $addonDir 'Data\VendorSupplies.lua') -Raw
function Get-TableKeys($name) {
    $m = [regex]::Match($suppliesRaw, "local\s+$name\s*=\s*\{([\s\S]*?)\r?\n\}")
    if (-not $m.Success) { throw "Table $name not found in VendorSupplies.lua" }
    $body = ($m.Groups[1].Value -split "`r?`n" | ForEach-Object { $_ -replace '--.*$', '' }) -join "`n"
    return @([regex]::Matches($body, '\[(\d+)\]\s*=') | ForEach-Object { [int]$_.Groups[1].Value })
}

$reagentKeys = Get-TableKeys 'VENDOR_REAGENT_PRICES'
$sourceKeys  = Get-TableKeys 'VENDOR_SUPPLY_SOURCES'
$allyKeys    = Get-TableKeys 'ALLIANCE_ONLY_SUPPLIES'
$hordeKeys   = Get-TableKeys 'HORDE_ONLY_SUPPLIES'

function Check-Duplicates($label, $arr) {
    $seen = @{}
    foreach ($k in $arr) {
        if ($seen.ContainsKey($k)) { $script:errors += "DUPLICATE_KEY in ${label}: $k" }
        $seen[$k] = $true
    }
    return $seen
}

$reagentSet = Check-Duplicates 'VENDOR_REAGENT_PRICES' $reagentKeys
$sourceSet  = Check-Duplicates 'VENDOR_SUPPLY_SOURCES' $sourceKeys
$allySet    = Check-Duplicates 'ALLIANCE_ONLY_SUPPLIES' $allyKeys
$hordeSet   = Check-Duplicates 'HORDE_ONLY_SUPPLIES' $hordeKeys

if ($reagentSet.Count -ne 195) { $errors += "EXPECTED 195 unique keys in VENDOR_REAGENT_PRICES, got $($reagentSet.Count)" }
foreach ($k in $sourceKeys) { if (-not $reagentSet.ContainsKey($k)) { $errors += "ORPHAN source key: $k" } }
foreach ($k in $allyKeys)   { if (-not $reagentSet.ContainsKey($k)) { $errors += "ORPHAN ally key: $k" }; if ($hordeSet.ContainsKey($k)) { $errors += "FACTION_OVERLAP key: $k" } }
foreach ($k in $hordeKeys)  { if (-not $reagentSet.ContainsKey($k)) { $errors += "ORPHAN horde key: $k" } }

# Verify every identifier in each test file is declared local or known global
$totalAsserts = 0
foreach ($tf in $testFiles) {
    $tfLeaf = Split-Path $tf -Leaf
    $tLines = Get-Content $tf | ForEach-Object { $_ -replace '--.*$', '' }
    $tText = $tLines -join "`n"
    $assertCountInFile = ([regex]::Matches($tText, '\bassertEq\s*\(')).Count
    if ($tfLeaf -eq 'run_tests.lua') { $assertCountInFile -= 1 }
    $totalAsserts += $assertCountInFile

    $declaredInTest = @{}
    foreach ($g in @('_G','WGH','WowGoblinHelper','print','tostring','tonumber','type','pairs','ipairs','next','pcall','select','unpack','time','math','string','table','ItemLocation','C_AuctionHouse','C_Item','Enum','true','false','nil','local','function','if','then','else','elseif','end','for','in','do','while','repeat','until','return','and','or','not','break')) {
        $declaredInTest[$g] = $true
    }
    $tStripped = [regex]::Replace($tText, '"(?:\\.|[^"\\])*"', '""')
    $tStripped = [regex]::Replace($tStripped, "'(?:\\.|[^'\\])*'", "''")
    foreach ($m in [regex]::Matches($tStripped, '\blocal\s+(?:function\s+)?([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)')) {
        foreach ($v in ($m.Groups[1].Value -split '\s*,\s*')) { $declaredInTest[$v.Trim()] = $true }
    }
    foreach ($m in [regex]::Matches($tStripped, '\bfor\s+([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)\s+(?:=|\bin\b)')) {
        foreach ($v in ($m.Groups[1].Value -split '\s*,\s*')) { $declaredInTest[$v.Trim()] = $true }
    }
    foreach ($m in [regex]::Matches($tStripped, '\bfunction\s*(?:[A-Za-z_]\w*[:\.]?[A-Za-z_]\w*)?\s*\(([^)]*)\)')) {
        foreach ($v in ($m.Groups[1].Value -split '\s*,\s*')) {
            $vt = $v.Trim()
            if ($vt -and $vt -ne '...') { $declaredInTest[$vt] = $true }
        }
    }
    $noFields = [regex]::Replace($tStripped, '[:\.][A-Za-z_]\w*', '')
    $noTableKeys = [regex]::Replace($noFields, '(?<=[{,])\s*[A-Za-z_]\w*\s*=', ' =')
    foreach ($m in [regex]::Matches($noTableKeys, '\b([A-Za-z_]\w*)\b')) {
        $id = $m.Groups[1].Value
        if (-not $declaredInTest.ContainsKey($id)) {
            $errors += "UNDECLARED_IDENT in ${tfLeaf}: $id"
        }
    }
}

$deadSymbols = @('ReplicateItems','GetLiveQueueProgress','GetScanDiagnostics','HasModernAH','GetMaxPossibleValue','listingKey','lastReplicateScan','lastFullScanCount','SetModuleEnabled','GetSelectedIndex','charNames','CalculatePostPlan','CycleItemStackSize','CycleItemDuration','IsVendorFlipCollectible','BuildBagItemKey','blockBelowFloor','hideVendorSupplies','BuildSellingView','RefreshSelling','GetCurrentDealBudgetCopper','dealAffordableOnly','BuildOpenVendorFlips','OnFlipRowClicked','GetSoundKitForQuality','QueueRaritySound','SetBlizzTabSelected','HideBlizzContent','EnsureBlizzTabVisible','RefreshBlizzBrowseScroll','InvalidateIndex','GetNeutralItemData','GetActiveMarketValue')
foreach ($dead in $deadSymbols) {
    foreach ($f in $files) {
        if ((Split-Path $f -Leaf) -ne 'Database.lua') {
            $ft = (Get-Content $f | ForEach-Object { $_ -replace '--.*$', '' }) -join "`n"
            if ($ft -match "\b$dead\b") {
                $errors += "DEAD_SYMBOL $dead in $(Split-Path $f -Leaf)"
            }
        }
    }
}

# Verify every Compat.*, Utils.*, Widgets.*, Database:*, Events:*, DisenchantTable.* member referenced anywhere exists
function Check-NamespaceCalls($defFiles, $nsName, $allowExtra) {
    $defs = @{}
    foreach ($a in $allowExtra) { $defs[$a] = $true }
    foreach ($df in $defFiles) {
        Select-String -Path $df -Pattern "(?:function\s+$nsName[:\.](\w+)|$nsName\.(\w+)\s*=)" | ForEach-Object {
            $name = if ($_.Matches[0].Groups[1].Value) { $_.Matches[0].Groups[1].Value } else { $_.Matches[0].Groups[2].Value }
            $defs[$name] = $true
        }
    }
    foreach ($f in $script:files) {
        $linesNoComment = Get-Content $f | ForEach-Object { $_ -replace '--.*$', '' }
        for ($idx = 0; $idx -lt $linesNoComment.Count; $idx++) {
            foreach ($m in [regex]::Matches($linesNoComment[$idx], "\b$nsName[:\.](\w+)")) {
                $fn = $m.Groups[1].Value
                if (-not $defs.ContainsKey($fn)) {
                    $script:errors += "UNDEFINED_MEMBER ${nsName}.${fn} in $(Split-Path $f -Leaf):$($idx + 1)"
                }
            }
        }
    }
}

Check-NamespaceCalls @((Join-Path $addonDir 'Core\Compat.lua'), (Join-Path $addonDir 'Core\CompatTrade.lua'), (Join-Path $addonDir 'Core\CompatPerks.lua')) 'Compat' @()
Check-NamespaceCalls @((Join-Path $addonDir 'Core\Utils.lua'))    'Utils'    @()
Check-NamespaceCalls @((Join-Path $addonDir 'UI\Widgets.lua'), (Join-Path $addonDir 'UI\WidgetsScrollList.lua'))    'Widgets'  @()
Check-NamespaceCalls @((Join-Path $addonDir 'Core\Database.lua')) 'Database' @('defaults')
Check-NamespaceCalls @((Join-Path $addonDir 'Core\Events.lua'))   'Events'   @()
Check-NamespaceCalls @((Join-Path $addonDir 'Data\DisenchantTable.lua')) 'DisenchantTable' @()

# Verify split module method calls
function Check-ModuleMethods($defFiles, $modVarAliases, $callVarRegex, $allowMembers) {
    $defs = @{ 'name' = $true }
    foreach ($a in $allowMembers) { $defs[$a] = $true }
    $aliasPat = ($modVarAliases -join '|')
    foreach ($df in $defFiles) {
        Select-String -Path $df -Pattern "(?:function\s+(?:$aliasPat)[:\.](\w+)|(?:$aliasPat)\.(\w+)\s*=)" | ForEach-Object {
            $name = if ($_.Matches[0].Groups[1].Value) { $_.Matches[0].Groups[1].Value } else { $_.Matches[0].Groups[2].Value }
            $defs[$name] = $true
        }
    }
    foreach ($f in $script:files) {
        $linesNoComment = Get-Content $f | ForEach-Object { $_ -replace '--.*$', '' }
        for ($idx = 0; $idx -lt $linesNoComment.Count; $idx++) {
            foreach ($m in [regex]::Matches($linesNoComment[$idx], "(?<![\.\w])(?:$callVarRegex)[:\.](\w+)")) {
                $fn = $m.Groups[1].Value
                if (-not $defs.ContainsKey($fn)) {
                    $script:errors += "UNDEFINED_MODULE_MEMBER ${callVarRegex}.${fn} in $(Split-Path $f -Leaf):$($idx + 1)"
                }
            }
        }
    }
}

Check-ModuleMethods @((Join-Path $addonDir 'Modules\Pricing.lua'), (Join-Path $addonDir 'Modules\PricingProgress.lua'), (Join-Path $addonDir 'Modules\PricingScan.lua')) @('Pricing') 'Pricing|pricing' @('_state','dataVersion')
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Ledger.lua'), (Join-Path $addonDir 'Modules\LedgerNetWorth.lua'), (Join-Path $addonDir 'Modules\LedgerMail.lua'), (Join-Path $addonDir 'Modules\LedgerQueries.lua')) @('Ledger') 'Ledger|ledger' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\AuctionHouse.lua'), (Join-Path $addonDir 'UI\AHNativeGuard.lua'), (Join-Path $addonDir 'UI\AHLiveQueue.lua'), (Join-Path $addonDir 'UI\AHDeals.lua'), (Join-Path $addonDir 'UI\AHCanceling.lua')) @('AH') 'AH|AHMod|ah' @('views')
Check-ModuleMethods @((Join-Path $addonDir 'UI\Dashboard.lua'), (Join-Path $addonDir 'UI\DashboardGraphMath.lua'), (Join-Path $addonDir 'UI\DashboardGraph.lua')) @('Dashboard') 'Dashboard|Dash|dash' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Crafting.lua'), (Join-Path $addonDir 'Modules\CraftingFastSolver.lua')) @('Crafting') 'Crafting|crafting' @('costVersion','MAX_SUBCRAFT_DEPTH')
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Arbitrage.lua')) @('Arbitrage') 'Arbitrage|Arb|arb' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\SkillUpPlanner.lua')) @('SkillUpPlanner') 'SkillUpPlanner|Planner|planner' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Inventory.lua')) @('Inventory') 'Inventory|Inv|inv' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Tooltips.lua')) @('Tooltips') 'Tooltips|tooltips' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Farming.lua')) @('Farming') 'Farming|farming' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\VersionCheck.lua')) @('VersionCheck') 'VersionCheck|VC|vc' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\MarketCatalog.lua')) @('MarketCatalog') 'MarketCatalog|MC|mc|catMod' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\MarketCatalogView.lua'), (Join-Path $addonDir 'UI\MarketCatalogDetail.lua')) @('MarketCatalogView') 'MarketCatalogView|catView' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\FarmingOverlay.lua')) @('FarmingOverlay') 'FarmingOverlay|FarmUI|farmUI' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\MinimapButton.lua')) @('MinimapButton') 'MinimapButton|MiniBtn|mb' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\Merchant.lua')) @('Merchant') 'Merchant|Merch|merch' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\BagCleanup.lua'), (Join-Path $addonDir 'Modules\BagCleanupBlocklist.lua')) @('BagCleanup') 'BagCleanup|bc' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\BagCleanupOverlay.lua')) @('BagCleanupOverlay') 'BagCleanupOverlay|bco' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\Warehouse.lua')) @('Warehouse') 'Warehouse|wh' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\PriceSync.lua'), (Join-Path $addonDir 'Modules\PriceSyncStream.lua')) @('PriceSync') 'PriceSync|priceSync' @()
Check-ModuleMethods @((Join-Path $addonDir 'Modules\FarmingHistory.lua')) @('FarmingHistory') 'FarmingHistory|fh' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\GoblinHub.lua')) @('GoblinHub') 'GoblinHub|hub' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\HubWarehouseView.lua')) @('HubWarehouseView') 'HubWarehouseView' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\HubShoppingView.lua')) @('HubShoppingView') 'HubShoppingView|hubShop' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\HubFarmingView.lua')) @('HubFarmingView') 'HubFarmingView' @()
Check-ModuleMethods @((Join-Path $addonDir 'UI\AHSellAdvisor.lua')) @('AHSellAdvisor') 'AHSellAdvisor|sellAdv' @()

# Verify test addon ns.* member calls against run_tests.lua definitions
$testNsDefs = @{ 'WGH' = $true; 'TestSuites' = $true }
Select-String -Path (Join-Path $testAddonDir 'run_tests.lua') -Pattern '(?:function\s+ns[:\.](\w+)|ns\.(\w+)\s*=)' | ForEach-Object {
    $n = if ($_.Matches[0].Groups[1].Value) { $_.Matches[0].Groups[1].Value } else { $_.Matches[0].Groups[2].Value }
    $testNsDefs[$n] = $true
}
foreach ($tf in $testFiles) {
    $linesNoComment = Get-Content $tf | ForEach-Object { $_ -replace '--.*$', '' }
    for ($idx = 0; $idx -lt $linesNoComment.Count; $idx++) {
        foreach ($m in [regex]::Matches($linesNoComment[$idx], '\bns[:\.](\w+)')) {
            $fn = $m.Groups[1].Value
            if (-not $testNsDefs.ContainsKey($fn)) {
                $errors += "UNDEFINED_TEST_NS_MEMBER ns.${fn} in $(Split-Path $tf -Leaf):$($idx + 1)"
            }
        }
    }
}

Write-Output "Version=v$tocVer, Files=$($files.Count) (Prod=$($prodFiles.Count), Tests=$($testFiles.Count)), MaxFile=$maxFileName ($maxFileLines lines), TotalLines=$totalLines, NPC_Items=$($reagentSet.Count), Asserts=$totalAsserts, Errors=$($errors.Count)"
if ($errors.Count -gt 0) {
    $errors | ForEach-Object { Write-Output "ERROR: $_" }
    exit 1
}
Write-Output 'ALL CHECKS PASSED'
