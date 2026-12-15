# WoW Goblin Helper

All-in-one, zero-taint gold-making addon for **World of Warcraft: Forever** (`Interface: 16001`).

## Quick Install & 1-Click Updates (For Players)

### Windows
1. Open **[`Update-WGH.bat`](https://github.com/stanojovski/wow-goblin-helper/blob/main/Update-WGH.bat)** on GitHub and click the **Download raw file** button (top-right of the file box).
2. Put `Update-WGH.bat` anywhere convenient (your `World of Warcraft\_forever_` folder or your Desktop) and **double-click it**.

### Linux (Lutris / Bottles / Steam Proton / Wine)
1. Download **[`update-wgh.sh`](https://github.com/stanojovski/wow-goblin-helper/blob/main/update-wgh.sh)** from `main` and run it:
   ```bash
   curl -fsSL https://raw.githubusercontent.com/stanojovski/wow-goblin-helper/main/update-wgh.sh -o update-wgh.sh
   chmod +x update-wgh.sh
   ./update-wgh.sh
   ```
   *(Or run it straight from a terminal in one line: `curl -fsSL https://raw.githubusercontent.com/stanojovski/wow-goblin-helper/main/update-wgh.sh | bash` — use `./update-wgh.sh --choose` anytime to switch disks/folders.)*

Both updaters automatically locate your `_forever_/Interface/AddOns` folder (remembering it for future runs), install or update `WowGoblinHelper` from the latest GitHub Release only when a newer version exists, and never touch your `WTF` / `SavedVariables` data.

*(Alternative: If you use **WowUp**, click **Get Addons -> Install from URL** and paste `https://github.com/stanojovski/wow-goblin-helper`.)*

---

## Features

- **Integrated Auction House (`Shopping / Deals` & `Canceling`):**
  - Fast commodity & item AH scanning (`Full AH Scan` & `Quick Scan (Mats)`), Neutral vs. Faction AH price tracking, `NPC -> AH` & `Neutral -> Faction` deal finder, and 1-click undercut canceling.
- **Professions Profit, Queue & Skill-Up Planner:**
  - Ranked **Profitable Crafts** (honoring Forever's **Bartering** `-5%`/`-10%` and **Master Chef** `+10%`..`+50%` Legacy Tree perks), cross-alt **Queue & Shopping List**, and expected-value **Skill-Up Planner** (`1 -> 300`).
- **Smart Vendor Sniper:**
  - 1-click **Buy Queued Reagents** (strictly when the vendor after Bartering/Rep is cheaper than the AH) plus high-signal alerts for limited-stock vendor flips and `0 on AH` unlisted limited recipes.
- **Rich Item Tooltips:**
  - AH buyout, Neutral AH prices, expected Disenchant value (hold `Shift` for exact roll odds & stack totals), personal sale rate, and realm-wide alt inventory counts.
- **Market Catalog (`/wgh items`):**
  - Searchable standalone catalog of every cached Faction & Neutral AH item without needing the item in your bags—complete with Category & Source filters, full WGH hover tooltips, `Best Source` acquisition comparison (`NPC` vs `Craft` vs `Faction` vs `Neutral`), and an interactive daily price trend mini-sparkline.
- **Personal Ledger, Net Worth Graph & Gold/Hr Tracker:**
  - Full accounting dashboard (`/wgh`), cross-alt mail transfer reconciliation, smooth net worth history graph, and draggable live **Gold/Hr** farming overlay with rarity chimes.

## Slash Commands

- `/wgh` (or `/goblin`) — Help & command list
- `/wgh ledger` — Toggle Personal Ledger & Net Worth Dashboard
- `/wgh items` — Toggle standalone Market Catalog & Price Trend lookup
- `/wgh shop` — Toggle Crafting Shopping List popout
- `/wgh farm [start|pause|reset]` — Toggle or control Gold/Hr farming overlay
- `/wgh config` — Open AddOn Options
- `/wgh version` — Show installed version and check guild/party peers for updates

---

## Publishing a New Release (Maintainer)

1. Bump the version across `.toc` files and `Core/Init.lua` and run static verification:
   ```bash
   powershell -ExecutionPolicy Bypass -File ./scripts/release.ps1 2.7.0
   ```
2. Commit, tag, and push (or pass `-Push` to `release.ps1`):
   ```powershell
   git add -A
   git commit -m "Release v2.6.1"
   git tag v2.6.1
   git push origin main --tags
   ```
   GitHub Actions ([`.github/workflows/release.yml`](.github/workflows/release.yml)) automatically runs `scripts/check_lua.ps1`, packages **only** `WowGoblinHelper/` (excluding `WowGoblinHelper_Tests/`), and publishes `WowGoblinHelper.zip` to GitHub Releases.
