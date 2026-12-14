#!/usr/bin/env bash
set -euo pipefail

REPO="stanojovski/wow-goblin-helper"
ADDON_NAME="WowGoblinHelper"
FORCE_REINSTALL=0
for arg in "$@"; do
    case "$arg" in
        -f|--force) FORCE_REINSTALL=1 ;;
    esac
done

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/WowGoblinHelper"
SAVED_PATH_FILE="$CONFIG_DIR/addons_path.txt"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$PWD/.}")" && pwd)"

C_YEL='\033[1;33m'
C_GRN='\033[1;32m'
C_CYN='\033[1;36m'
C_RED='\033[1;31m'
C_GRY='\033[0;37m'
C_RST='\033[0m'

pause_if_interactive() {
    if [ -t 0 ] && [ -z "${WGH_NO_PAUSE:-}" ]; then
        echo ""
        read -r -n 1 -s -p "Press any key to close..." || true
        echo ""
    fi
}

echo -e "${C_YEL}========================================================${C_RST}"
echo -e "${C_YEL}     WoW Goblin Helper - 1-Click Updater (Linux/macOS)  ${C_RST}"
echo -e "${C_YEL}========================================================${C_RST}"
echo ""

find_case_insensitive_child() {
    local parent="$1"
    local target="$2"
    [ -d "$parent" ] || return 1
    local entry
    for entry in "$parent"/*; do
        [ -e "$entry" ] || continue
        local base
        base="$(basename "$entry")"
        if [ "${base,,}" = "${target,,}" ]; then
            echo "$entry"
            return 0
        fi
    done
    return 1
}

resolve_addons_folder() {
    local cand="${1:-}"
    cand="${cand/#\~/$HOME}"
    [ -n "$cand" ] && [ -d "$cand" ] || return 1
    cand="$(cd "$cand" && pwd)"

    local leaf parent parent_leaf
    leaf="$(basename "$cand")"
    parent="$(dirname "$cand")"
    parent_leaf="$(basename "$parent")"

    if [ "${leaf,,}" = "${ADDON_NAME,,}" ] && [ "${parent_leaf,,}" = "addons" ]; then
        echo "$parent"
        return 0
    fi
    if [ "${leaf,,}" = "addons" ] && [ "${parent_leaf,,}" = "interface" ]; then
        echo "$cand"
        return 0
    fi
    if [ "${leaf,,}" = "interface" ]; then
        local ao
        ao="$(find_case_insensitive_child "$cand" "AddOns" || true)"
        if [ -z "$ao" ]; then
            ao="$cand/AddOns"
            mkdir -p "$ao"
        fi
        echo "$ao"
        return 0
    fi

    # Direct client folder (e.g. _forever_)
    local iface_dir=""
    iface_dir="$(find_case_insensitive_child "$cand" "Interface" || true)"
    if [ -n "$iface_dir" ] || [ -f "$cand/Wow.exe" ] || [ -f "$cand/WowClassic.exe" ] || [ -f "$cand/.build.info" ]; then
        [ -n "$iface_dir" ] || iface_dir="$cand/Interface"
        mkdir -p "$iface_dir"
        local ao_dir=""
        ao_dir="$(find_case_insensitive_child "$iface_dir" "AddOns" || true)"
        [ -n "$ao_dir" ] || ao_dir="$iface_dir/AddOns"
        mkdir -p "$ao_dir"
        echo "$ao_dir"
        return 0
    fi

    # Parent World of Warcraft folder containing _forever_
    local forever_dir=""
    forever_dir="$(find_case_insensitive_child "$cand" "_forever_" || true)"
    if [ -n "$forever_dir" ] && [ -d "$forever_dir" ]; then
        resolve_addons_folder "$forever_dir"
        return $?
    fi

    return 1
}

detect_addons_folder() {
    local d found
    for d in "$SCRIPT_DIR" "$(dirname "$SCRIPT_DIR")" "$(dirname "$(dirname "$SCRIPT_DIR")")"; do
        if found="$(resolve_addons_folder "$d" 2>/dev/null)"; then
            echo "$found"
            return 0
        fi
    done

    if [ -f "$SAVED_PATH_FILE" ]; then
        local saved
        saved="$(tr -d '\r\n' < "$SAVED_PATH_FILE")"
        if found="$(resolve_addons_folder "$saved" 2>/dev/null)"; then
            echo "$found"
            return 0
        fi
    fi

    # Scan common Wine / Lutris / Bottles / Steam / Heroic prefixes on Linux
    local search_roots=(
        "$HOME/Games"
        "$HOME/.wine/drive_c"
        "$HOME/.local/share/lutris"
        "$HOME/.var/app/net.lutris.Lutris/data/lutris"
        "$HOME/.local/share/bottles/bottles"
        "$HOME/.var/app/com.usebottles.bottles/data/bottles/bottles"
        "$HOME/Games/Heroic"
        "$HOME/.local/share/Steam/steamapps/compatdata"
        "$HOME/.steam/steam/steamapps/compatdata"
    )
    local root match
    for root in "${search_roots[@]}"; do
        [ -d "$root" ] || continue
        match="$(find "$root" -maxdepth 7 -type d -iname "_forever_" 2>/dev/null | head -n 1 || true)"
        if [ -n "$match" ] && found="$(resolve_addons_folder "$match" 2>/dev/null)"; then
            echo "$found"
            return 0
        fi
    done

    local picked=""
    if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
        if command -v zenity >/dev/null 2>&1; then
            picked="$(zenity --file-selection --directory --title="Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
        elif command -v kdialog >/dev/null 2>&1; then
            picked="$(kdialog --getexistingdirectory "$HOME" --title "Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
        fi
    fi

    if [ -z "$picked" ] && [ -t 0 ]; then
        echo -e "${C_YEL}Could not auto-detect your WoW: Forever folder.${C_RST}"
        read -r -e -p "Enter path to your '_forever_' (or Interface/AddOns) folder: " picked || true
    fi

    if [ -n "$picked" ]; then
        if found="$(resolve_addons_folder "$picked" 2>/dev/null)"; then
            echo "$found"
            return 0
        fi
        echo -e "${C_RED}[ERROR] '$picked' does not look like a WoW _forever_ or Interface/AddOns folder.${C_RST}" >&2
        return 1
    fi

    echo -e "${C_YEL}[CANCELLED] No WoW: Forever folder selected.${C_RST}" >&2
    return 1
}

fetch_url() {
    local url="$1"
    local out="${2:-}"
    if command -v curl >/dev/null 2>&1; then
        if [ -n "$out" ]; then
            curl -fsSL -H "User-Agent: WowGoblinHelper-Updater" -H "Accept: application/vnd.github+json" "$url" -o "$out"
        else
            curl -fsSL -H "User-Agent: WowGoblinHelper-Updater" -H "Accept: application/vnd.github+json" "$url"
        fi
    elif command -v wget >/dev/null 2>&1; then
        if [ -n "$out" ]; then
            wget -q --header="User-Agent: WowGoblinHelper-Updater" --header="Accept: application/vnd.github+json" -O "$out" "$url"
        else
            wget -q --header="User-Agent: WowGoblinHelper-Updater" --header="Accept: application/vnd.github+json" -O - "$url"
        fi
    else
        echo -e "${C_RED}[ERROR] Neither 'curl' nor 'wget' is installed.${C_RST}" >&2
        return 1
    fi
}

extract_zip() {
    local zip_path="$1"
    local dest_dir="$2"
    if command -v unzip >/dev/null 2>&1; then
        unzip -oq "$zip_path" -d "$dest_dir"
    elif command -v python3 >/dev/null 2>&1; then
        python3 -m zipfile -e "$zip_path" "$dest_dir"
    elif command -v bsdtar >/dev/null 2>&1; then
        bsdtar -xf "$zip_path" -C "$dest_dir"
    else
        echo -e "${C_RED}[ERROR] Please install 'unzip' or 'python3' to extract archives.${C_RST}" >&2
        return 1
    fi
}

# Returns 0 (true) strictly when semver $1 > semver $2
version_gt() {
    local IFS=.
    local -a a=($1) b=($2)
    local i
    for i in 0 1 2; do
        local av="${a[$i]:-0}"
        local bv="${b[$i]:-0}"
        if (( 10#$av > 10#$bv )); then return 0; fi
        if (( 10#$av < 10#$bv )); then return 1; fi
    done
    return 1
}

main() {
    local addons_dir
    if ! addons_dir="$(detect_addons_folder)"; then
        pause_if_interactive
        exit 1
    fi

    mkdir -p "$CONFIG_DIR"
    printf '%s\n' "$addons_dir" > "$SAVED_PATH_FILE"

    local target_addon_dir="$addons_dir/$ADDON_NAME"
    local target_toc="$target_addon_dir/$ADDON_NAME.toc"

    if [ -L "$target_addon_dir" ]; then
        echo -e "${C_YEL}[SKIP] '$target_addon_dir' is a developer symlink.${C_RST}"
        echo -e "${C_YEL}       Refusing to overwrite your live development workspace.${C_RST}"
        pause_if_interactive
        exit 0
    fi

    local installed_ver=""
    if [ -f "$target_toc" ]; then
        installed_ver="$(grep -E '^##[[:space:]]*Version:' "$target_toc" | head -n 1 | sed -E 's/^##[[:space:]]*Version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/' | tr -d '\r' || true)"
    fi

    echo -e "${C_GRY}Target AddOns : $addons_dir${C_RST}"
    if [ -n "$installed_ver" ]; then
        echo -e "${C_GRY}Installed     : v$installed_ver${C_RST}"
    else
        echo -e "${C_GRY}Installed     : Not installed${C_RST}"
    fi
    echo -e "${C_CYN}Checking GitHub ($REPO) for the latest release...${C_RST}"

    local api_url="https://api.github.com/repos/$REPO/releases/latest"
    local json=""
    if ! json="$(fetch_url "$api_url" 2>/dev/null)"; then
        echo ""
        echo -e "${C_YEL}[INFO] Could not fetch latest release from https://github.com/$REPO/releases${C_RST}"
        echo -e "${C_YEL}       (Either no release is published yet or your network is offline.)${C_RST}"
        pause_if_interactive
        exit 1
    fi

    local tag_name latest_ver
    tag_name="$(printf '%s\n' "$json" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
    latest_ver="${tag_name#v}"
    if [[ ! "$latest_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        echo -e "${C_RED}[ERROR] Unexpected release tag '$tag_name'.${C_RST}" >&2
        pause_if_interactive
        exit 1
    fi

    local needs_update=0
    if [ "$FORCE_REINSTALL" -eq 1 ] || [ -z "$installed_ver" ] || version_gt "$latest_ver" "$installed_ver"; then
        needs_update=1
    fi

    if [ "$needs_update" -eq 0 ]; then
        echo ""
        echo -e "${C_GRN}[OK] WoW Goblin Helper is already up to date (v$installed_ver)!${C_RST}"
        pause_if_interactive
        exit 0
    fi

    local download_url=""
    download_url="$(printf '%s\n' "$json" | grep -oE '"browser_download_url"[[:space:]]*:[[:space:]]*"[^"]*WowGoblinHelper\.zip"' | head -n 1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
    if [ -z "$download_url" ]; then
        download_url="$(printf '%s\n' "$json" | grep -oE '"zipball_url"[[:space:]]*:[[:space:]]*"[^"]+"' | head -n 1 | sed -E 's/.*"([^"]+)"$/\1/' || true)"
    fi
    if [ -z "$download_url" ]; then
        echo -e "${C_RED}[ERROR] Release does not contain a downloadable zip archive.${C_RST}" >&2
        pause_if_interactive
        exit 1
    fi

    local tmp_dir
    tmp_dir="$(mktemp -d 2>/dev/null || mktemp -d -t 'wgh_update')"
    trap 'rm -rf "$tmp_dir"' EXIT

    local zip_file="$tmp_dir/WowGoblinHelper.zip"
    local extract_dir="$tmp_dir/extracted"
    mkdir -p "$extract_dir"

    echo -e "${C_CYN}Downloading v$latest_ver...${C_RST}"
    fetch_url "$download_url" "$zip_file"
    extract_zip "$zip_file" "$extract_dir"

    local found_toc=""
    found_toc="$(find "$extract_dir" -type f -name "$ADDON_NAME.toc" | grep "/$ADDON_NAME/$ADDON_NAME.toc$" | head -n 1 || true)"
    if [ -z "$found_toc" ]; then
        echo -e "${C_RED}[ERROR] Downloaded archive did not contain '$ADDON_NAME/$ADDON_NAME.toc'.${C_RST}" >&2
        pause_if_interactive
        exit 1
    fi

    local src_addon_dir
    src_addon_dir="$(dirname "$found_toc")"
    local backup_dir="$tmp_dir/backup_old"

    if [ -d "$target_addon_dir" ]; then
        mv "$target_addon_dir" "$backup_dir"
    fi
    if ! cp -R "$src_addon_dir" "$target_addon_dir"; then
        if [ -d "$backup_dir" ] && [ ! -d "$target_addon_dir" ]; then
            mv "$backup_dir" "$target_addon_dir"
        fi
        echo -e "${C_RED}[ERROR] Failed copying new addon files into '$target_addon_dir'.${C_RST}" >&2
        pause_if_interactive
        exit 1
    fi

    echo ""
    if [ -n "$installed_ver" ]; then
        echo -e "${C_GRN}[OK] Updated WoW Goblin Helper: v$installed_ver -> v$latest_ver!${C_RST}"
    else
        echo -e "${C_GRN}[OK] Installed WoW Goblin Helper v$latest_ver!${C_RST}"
    fi
    echo -e "${C_GRY}     Location: $target_addon_dir${C_RST}"

    if command -v pgrep >/dev/null 2>&1 && pgrep -fi 'Wow(Classic|-64)?\.exe' >/dev/null 2>&1; then
        echo ""
        echo -e "${C_YEL}[NOTE] World of Warcraft is currently running — type /reload in-game to load the update!${C_RST}"
    fi

    pause_if_interactive
}

main "$@"
