#!/usr/bin/env bash
set -euo pipefail

REPO="stanojovski/wow-goblin-helper"
ADDON_NAME="WowGoblinHelper"
FORCE_REINSTALL=0
CHOOSE_PATH=0
EXPLICIT_PATH=""

while [ $# -gt 0 ]; do
    case "$1" in
        -f|--force)
            FORCE_REINSTALL=1
            shift
            ;;
        -c|--choose|--reset-path)
            CHOOSE_PATH=1
            shift
            ;;
        -p|--path)
            if [ $# -lt 2 ]; then
                echo "[ERROR] Missing directory argument after $1" >&2
                exit 1
            fi
            EXPLICIT_PATH="$2"
            shift 2
            ;;
        --path=*)
            EXPLICIT_PATH="${1#*=}"
            shift
            ;;
        -h|--help)
            echo "Usage: ./update-wgh.sh [options]"
            echo "  -p, --path <dir>   Specify your WoW '_forever_' (or 'World of Warcraft') directory"
            echo "  -c, --choose       Re-select the target installation (ignores saved path)"
            echo "  -f, --force        Force reinstall even if already on the latest version"
            exit 0
            ;;
        *)
            shift
            ;;
    esac
done

CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/WowGoblinHelper"
SAVED_PATH_FILE="$CONFIG_DIR/addons_path.txt"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$PWD/.}")" && pwd -P)"

C_YEL='\033[1;33m'
C_GRN='\033[1;32m'
C_CYN='\033[1;36m'
C_RED='\033[1;31m'
C_GRY='\033[0;37m'
C_RST='\033[0m'

# Result populated by select_target_client_dir without $(...) stdout capture
SELECTED_CLIENT_DIR=""

has_interactive_tty() {
    [ -t 1 ] && [ -r /dev/tty ] && [ -w /dev/tty ]
}

pause_if_interactive() {
    if [ -t 0 ] && [ -t 1 ] && [ -z "${WGH_NO_PAUSE:-}" ]; then
        echo ""
        read -r -n 1 -s -p "Press any key to close..." </dev/tty || true
        echo ""
    fi
}

# Sanitizes user-entered / drag-and-dropped / URI directory strings
sanitize_input_path() {
    local raw="${1:-}"
    raw="$(printf '%s' "$raw" | tr -d '\r\n')"
    # Trim leading/trailing whitespace
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    # Strip matching surrounding single or double quotes (common when dragging a folder into a Linux terminal)
    if [[ "$raw" == \'*\' && ${#raw} -ge 2 ]]; then
        raw="${raw:1:${#raw}-2}"
    elif [[ "$raw" == \"*\" && ${#raw} -ge 2 ]]; then
        raw="${raw:1:${#raw}-2}"
    fi
    # Strip file:// prefix if pasted from a file manager
    if [[ "$raw" == file://* ]]; then
        raw="${raw#file://}"
        raw="${raw//%20/ }"
    fi
    # Unescape backslash-escaped spaces from unquoted terminal drag-and-drop
    if [ ! -d "$raw" ] && [[ "$raw" == *"\\ "* ]]; then
        local unescaped="${raw//\\ / }"
        if [ -d "$unescaped" ]; then
            raw="$unescaped"
        fi
    fi
    raw="${raw/#\~/$HOME}"
    printf '%s' "$raw"
}

# Pure read-only case-insensitive child lookup (NEVER creates directories)
find_ci_child_dir() {
    local parent="$1"
    local target_lower="${2,,}"
    [ -d "$parent" ] || return 1
    local entry base
    for entry in "$parent"/*; do
        [ -d "$entry" ] || continue
        base="$(basename "$entry")"
        if [ "${base,,}" = "$target_lower" ]; then
            (cd "$entry" && pwd -P)
            return 0
        fi
    done
    return 1
}

has_ci_child_file() {
    local parent="$1"
    shift
    [ -d "$parent" ] || return 1
    local entry base want
    for entry in "$parent"/* "$parent"/.*; do
        [ -f "$entry" ] || continue
        base="$(basename "$entry")"
        base="${base,,}"
        for want in "$@"; do
            if [ "$base" = "${want,,}" ]; then
                return 0
            fi
        done
    done
    return 1
}

# Pure read-only validator: returns 0 ONLY if $1 is a real WoW: Forever game client directory (never a drive root or Battle.net parent!)
is_valid_forever_client_dir() {
    local dir="${1:-}"
    [ -n "$dir" ] && [ -d "$dir" ] || return 1
    dir="$(cd "$dir" 2>/dev/null && pwd -P)" || return 1

    # Never accept filesystem root or top-level mount containers
    case "$dir" in
        /|/mnt|/media|/run|/run/media|/home|"$HOME")
            return 1
            ;;
    esac

    # If this folder STILL contains a child `_forever_` folder, it is a parent folder (e.g. `World of Warcraft` with `.build.info`), NOT the client dir!
    if find_ci_child_dir "$dir" "_forever_" >/dev/null 2>&1; then
        return 1
    fi
    local wow_child=""
    if wow_child="$(find_ci_child_dir "$dir" "World of Warcraft" 2>/dev/null)"; then
        if find_ci_child_dir "$wow_child" "_forever_" >/dev/null 2>&1; then
            return 1
        fi
    fi

    local leaf
    leaf="$(basename "$dir")"
    if [ "${leaf,,}" = "_forever_" ]; then
        # Must look like an initialized or extracted Forever client directory (exe, .flavor.info, Data, WTF, or Interface)
        if has_ci_child_file "$dir" "Wow.exe" "WowClassic.exe" "Wow-64.exe" ".flavor.info" \
            || find_ci_child_dir "$dir" "Data" >/dev/null 2>&1 \
            || find_ci_child_dir "$dir" "WTF" >/dev/null 2>&1 \
            || find_ci_child_dir "$dir" "Interface" >/dev/null 2>&1; then
            return 0
        fi
        return 1
    fi

    # Standalone non-subfolder Forever client install: must directly contain a WoW executable (never `.build.info` or stray `Interface` alone!)
    if has_ci_child_file "$dir" "Wow.exe" "WowClassic.exe" "Wow-64.exe"; then
        return 0
    fi

    return 1
}

# Pure read-only resolver: maps a candidate path (_forever_, World of Warcraft, drive root containing World of Warcraft/_forever_,
# Interface, Interface/AddOns, or Interface/AddOns/WowGoblinHelper) to the canonical Forever CLIENT directory.
# NEVER creates folders on disk! Returns 1 if ambiguous or invalid.
resolve_to_client_dir_exact() {
    local raw
    raw="$(sanitize_input_path "${1:-}")"
    [ -n "$raw" ] && [ -d "$raw" ] || return 1
    local cand
    cand="$(cd "$raw" 2>/dev/null && pwd -P)" || return 1

    local leaf parent p_leaf gparent gp_leaf ggparent
    leaf="$(basename "$cand")"
    parent="$(dirname "$cand")"
    p_leaf="$(basename "$parent")"
    gparent="$(dirname "$parent")"
    gp_leaf="$(basename "$gparent")"
    ggparent="$(dirname "$gparent")"

    # 1. Pointed directly at .../Interface/AddOns/WowGoblinHelper
    if [ "${leaf,,}" = "${ADDON_NAME,,}" ] && [ "${p_leaf,,}" = "addons" ] && [ "${gp_leaf,,}" = "interface" ]; then
        if is_valid_forever_client_dir "$ggparent"; then
            echo "$ggparent"
            return 0
        fi
        return 1
    fi

    # 2. Pointed directly at .../Interface/AddOns
    if [ "${leaf,,}" = "addons" ] && [ "${p_leaf,,}" = "interface" ]; then
        if is_valid_forever_client_dir "$gparent"; then
            echo "$gparent"
            return 0
        fi
        return 1
    fi

    # 3. Pointed directly at .../Interface
    if [ "${leaf,,}" = "interface" ]; then
        if is_valid_forever_client_dir "$parent"; then
            echo "$parent"
            return 0
        fi
        return 1
    fi

    # 4. Always check child `World of Warcraft/_forever_` and child `_forever_` BEFORE testing `$cand` itself!
    local wow_dir forever_dir
    if wow_dir="$(find_ci_child_dir "$cand" "World of Warcraft" 2>/dev/null)"; then
        if forever_dir="$(find_ci_child_dir "$wow_dir" "_forever_" 2>/dev/null)"; then
            if is_valid_forever_client_dir "$forever_dir"; then
                echo "$forever_dir"
                return 0
            fi
        fi
    fi
    if forever_dir="$(find_ci_child_dir "$cand" "_forever_" 2>/dev/null)"; then
        if is_valid_forever_client_dir "$forever_dir"; then
            echo "$forever_dir"
            return 0
        fi
    fi

    # 5. Direct client directory itself (e.g. `_forever_`)
    if is_valid_forever_client_dir "$cand"; then
        echo "$cand"
        return 0
    fi

    return 1
}

# Given a validated Forever client dir, returns (and creates if needed) its exact Interface/AddOns path, preserving existing casing
ensure_addons_dir_for_client() {
    local client_dir="$1"
    if ! is_valid_forever_client_dir "$client_dir"; then
        echo -e "${C_RED}[ERROR] Refusing to create Interface/AddOns outside a valid WoW: Forever directory ('$client_dir').${C_RST}" >&2
        return 1
    fi
    local iface_dir=""
    iface_dir="$(find_ci_child_dir "$client_dir" "Interface" 2>/dev/null || true)"
    if [ -z "$iface_dir" ]; then
        iface_dir="$client_dir/Interface"
        mkdir -p "$iface_dir"
    fi
    local addons_dir=""
    addons_dir="$(find_ci_child_dir "$iface_dir" "AddOns" 2>/dev/null || true)"
    if [ -z "$addons_dir" ]; then
        addons_dir="$iface_dir/AddOns"
        mkdir -p "$addons_dir"
    fi
    (cd "$addons_dir" && pwd -P)
}

# Scans a list of root directories for all unique valid `_forever_` client folders (one per line)
scan_forever_installations() {
    local max_depth="$1"
    shift
    local -A seen_dirs=()
    local root match canon
    for root in "$@"; do
        [ -n "$root" ] && [ -d "$root" ] || continue
        while IFS= read -r -d '' match; do
            if canon="$(cd "$match" 2>/dev/null && pwd -P)" && is_valid_forever_client_dir "$canon"; then
                if [ -z "${seen_dirs[$canon]:-}" ]; then
                    seen_dirs["$canon"]=1
                    printf '%s\n' "$canon"
                fi
            fi
        done < <(find "$root" -maxdepth "$max_depth" -type d -iname "_forever_" -print0 2>/dev/null || true)
    done
}

prompt_manual_folder() {
    local picked=""
    if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && ! has_interactive_tty; then
        if command -v zenity >/dev/null 2>&1; then
            picked="$(zenity --file-selection --directory --title="Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
        elif command -v kdialog >/dev/null 2>&1; then
            picked="$(kdialog --getexistingdirectory "$HOME" --title "Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
        fi
    fi

    if [ -z "$picked" ] && has_interactive_tty; then
        echo ""
        echo -e "${C_CYN}Tip: Type the path (Tab-completion works) or drag-and-drop your '_forever_' folder here.${C_RST}"
        if [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && (command -v zenity >/dev/null 2>&1 || command -v kdialog >/dev/null 2>&1); then
            echo -e "${C_GRY}     (Or type 'gui' to open a graphical folder picker window.)${C_RST}"
        fi
        read -r -e -p "Path to '_forever_' folder: " picked </dev/tty || true
        if [ "${picked,,}" = "gui" ]; then
            if command -v zenity >/dev/null 2>&1; then
                picked="$(zenity --file-selection --directory --title="Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
            elif command -v kdialog >/dev/null 2>&1; then
                picked="$(kdialog --getexistingdirectory "$HOME" --title "Select your World of Warcraft/_forever_ folder" 2>/dev/null || true)"
            fi
        fi
    fi

    picked="$(sanitize_input_path "$picked")"
    if [ -z "$picked" ]; then
        echo -e "${C_YEL}[CANCELLED] No folder selected.${C_RST}" >&2
        return 1
    fi

    local exact=""
    if exact="$(resolve_to_client_dir_exact "$picked" 2>/dev/null)"; then
        SELECTED_CLIENT_DIR="$exact"
        return 0
    fi

    # If the user selected a broader parent folder (e.g. a secondary disk mount `/mnt/nvme` or Lutris prefix), search inside it
    if [ -d "$picked" ]; then
        local -a sub_matches=()
        local line=""
        while IFS= read -r line; do
            if [ -n "$line" ]; then
                sub_matches+=("$line")
            fi
        done < <(scan_forever_installations 6 "$picked")

        if [ "${#sub_matches[@]}" -eq 1 ]; then
            SELECTED_CLIENT_DIR="${sub_matches[0]}"
            return 0
        elif [ "${#sub_matches[@]}" -gt 1 ]; then
            choose_from_candidates "${sub_matches[@]}"
            return $?
        fi
    fi

    echo -e "${C_RED}[ERROR] Could not find a valid WoW: Forever installation at '$picked'.${C_RST}" >&2
    echo -e "${C_YEL}        Please point to your '_forever_' folder (the one containing Wow.exe / Data / WTF).${C_RST}" >&2
    return 1
}

choose_from_candidates() {
    local -a candidates=("$@")
    local count="${#candidates[@]}"

    if [ "$count" -eq 0 ]; then
        prompt_manual_folder
        return $?
    fi

    if ! has_interactive_tty; then
        # Non-interactive GUI double-click without a terminal
        if [ "$count" -eq 1 ]; then
            SELECTED_CLIENT_DIR="${candidates[0]}"
            return 0
        elif command -v zenity >/dev/null 2>&1; then
            local choice=""
            choice="$(printf '%s\n' "${candidates[@]}" | zenity --list --title="Select WoW: Forever Installation" --column="Detected _forever_ Path" --width=700 --height=320 2>/dev/null || true)"
            if [ -n "$choice" ] && is_valid_forever_client_dir "$choice"; then
                SELECTED_CLIENT_DIR="$choice"
                return 0
            fi
        fi
        prompt_manual_folder
        return $?
    fi

    if [ "$count" -eq 1 ]; then
        echo -e "${C_CYN}Detected WoW: Forever installation:${C_RST}"
        echo -e "  ${C_GRN}${candidates[0]}${C_RST}"
        local ans=""
        read -r -p "Use this folder? [Y/n] (n = enter a different disk/folder): " ans </dev/tty || true
        ans="${ans,,}"
        if [ -z "$ans" ] || [ "$ans" = "y" ] || [ "$ans" = "yes" ]; then
            SELECTED_CLIENT_DIR="${candidates[0]}"
            return 0
        fi
        prompt_manual_folder
        return $?
    fi

    echo -e "${C_YEL}Multiple WoW: Forever folders were found across your disks:${C_RST}"
    local idx
    for idx in "${!candidates[@]}"; do
        printf "  ${C_GRN}[%d]${C_RST} %s\n" "$((idx + 1))" "${candidates[$idx]}"
    done
    printf "  ${C_CYN}[M]${C_RST} Enter a custom path manually\n"
    echo ""

    local sel=""
    while true; do
        read -r -p "Select installation [1-$count or M]: " sel </dev/tty || return 1
        sel="${sel,,}"
        if [ "$sel" = "m" ]; then
            prompt_manual_folder
            return $?
        elif [[ "$sel" =~ ^[0-9]+$ ]] && [ "$sel" -ge 1 ] && [ "$sel" -le "$count" ]; then
            SELECTED_CLIENT_DIR="${candidates[$((sel - 1))]}"
            return 0
        fi
        echo -e "${C_YEL}Please enter a number between 1 and $count, or M.${C_RST}"
    done
}

select_target_client_dir() {
    local resolved=""

    # 1. Explicit `--path <dir>` CLI argument always wins
    if [ -n "$EXPLICIT_PATH" ]; then
        if resolved="$(resolve_to_client_dir_exact "$EXPLICIT_PATH" 2>/dev/null)"; then
            SELECTED_CLIENT_DIR="$resolved"
            return 0
        fi
        EXPLICIT_PATH="$(sanitize_input_path "$EXPLICIT_PATH")"
        if [ -d "$EXPLICIT_PATH" ]; then
            local -a exp_matches=()
            local line=""
            while IFS= read -r line; do
                if [ -n "$line" ]; then
                    exp_matches+=("$line")
                fi
            done < <(scan_forever_installations 6 "$EXPLICIT_PATH")
            if [ "${#exp_matches[@]}" -gt 0 ]; then
                choose_from_candidates "${exp_matches[@]}"
                return $?
            fi
        fi
        echo -e "${C_RED}[ERROR] '--path $EXPLICIT_PATH' is not a valid WoW: Forever directory.${C_RST}" >&2
        return 1
    fi

    # 2. Script placed directly inside `_forever_`, `_forever_/Interface`, `_forever_/Interface/AddOns`, or `World of Warcraft`
    #    (Never walks up to generic parent directories like $HOME, /mnt, or /!)
    if [ "$CHOOSE_PATH" -eq 0 ]; then
        if resolved="$(resolve_to_client_dir_exact "$SCRIPT_DIR" 2>/dev/null)"; then
            SELECTED_CLIENT_DIR="$resolved"
            return 0
        fi
    fi

    # 3. Previously confirmed path in `~/.config/WowGoblinHelper/addons_path.txt`
    #    Strictly re-validated so any bogus path created by an older script is automatically discarded and healed!
    if [ "$CHOOSE_PATH" -eq 0 ] && [ -f "$SAVED_PATH_FILE" ]; then
        local saved
        saved="$(sanitize_input_path "$(cat "$SAVED_PATH_FILE" 2>/dev/null || true)")"
        if [ -n "$saved" ] && resolved="$(resolve_to_client_dir_exact "$saved" 2>/dev/null)"; then
            SELECTED_CLIENT_DIR="$resolved"
            return 0
        else
            rm -f "$SAVED_PATH_FILE" 2>/dev/null || true
        fi
    fi

    # 4. Full multi-disk scan across secondary Linux drives (/run/media, /mnt, /media) AND $HOME prefixes
    echo -e "${C_CYN}Scanning disks for WoW: Forever installations...${C_RST}"
    local current_user="${USER:-$(id -un 2>/dev/null || echo "")}"
    local -a search_roots=()

    # Secondary / mounted game disks first (NVMe / SSD mounts on Arch, Fedora, Ubuntu, SteamOS, Mint, etc.)
    if [ -n "$current_user" ] && [ -d "/run/media/$current_user" ]; then
        search_roots+=("/run/media/$current_user")
    fi
    if [ -n "$current_user" ] && [ -d "/media/$current_user" ]; then
        search_roots+=("/media/$current_user")
    fi
    if [ -d "/mnt" ]; then
        search_roots+=("/mnt")
    fi
    if [ -d "/media" ]; then
        search_roots+=("/media")
    fi

    # Standard $HOME Wine / Lutris / Bottles / Heroic / Steam prefixes
    local cand_root
    for cand_root in \
        "$HOME/Games" \
        "$HOME/.wine/drive_c" \
        "$HOME/.local/share/lutris" \
        "$HOME/.var/app/net.lutris.Lutris/data/lutris" \
        "$HOME/.local/share/bottles/bottles" \
        "$HOME/.var/app/com.usebottles.bottles/data/bottles/bottles" \
        "$HOME/.local/share/Steam/steamapps/compatdata" \
        "$HOME/.steam/steam/steamapps/compatdata"; do
        if [ -d "$cand_root" ]; then
            search_roots+=("$cand_root")
        fi
    done

    local -a found_all=()
    if [ "${#search_roots[@]}" -gt 0 ]; then
        local line=""
        while IFS= read -r line; do
            if [ -n "$line" ]; then
                found_all+=("$line")
            fi
        done < <(scan_forever_installations 7 "${search_roots[@]}")
    fi

    if [ "${#found_all[@]}" -gt 0 ]; then
        choose_from_candidates "${found_all[@]}"
        return $?
    fi

    prompt_manual_folder
    return $?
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
    echo -e "${C_YEL}========================================================${C_RST}"
    echo -e "${C_YEL}     WoW Goblin Helper - 1-Click Updater (Linux/macOS)  ${C_RST}"
    echo -e "${C_YEL}========================================================${C_RST}"
    echo ""

    if ! select_target_client_dir || [ -z "$SELECTED_CLIENT_DIR" ]; then
        pause_if_interactive
        exit 1
    fi

    local addons_dir=""
    if ! addons_dir="$(ensure_addons_dir_for_client "$SELECTED_CLIENT_DIR")"; then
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

    echo -e "${C_GRY}Forever Dir   : $SELECTED_CLIENT_DIR${C_RST}"
    echo -e "${C_GRY}Target AddOns : $addons_dir${C_RST}"
    echo -e "${C_GRY}Switch Folder : ./update-wgh.sh --choose${C_RST}"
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

if [ "${WGH_SOURCE_ONLY:-0}" != "1" ]; then
    main "$@"
fi
