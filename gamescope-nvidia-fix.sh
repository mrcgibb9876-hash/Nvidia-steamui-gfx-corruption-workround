#!/usr/bin/env bash
#
# gamescope-nvidia-fix — fix embedded-gamescope display corruption on NVIDIA
#
# What it does:
#   NVIDIA's driver corrupts embedded gamescope output at high modes
#   (notoriously: anything above 2560x1440@120, always with HDR, often
#   visible in SDR as artifacts around Steam UI elements / button glyphs).
#   This tool pins the gamescope session to a safe refresh rate (default
#   120) and switches mode generation to 'cvt' so that rate exists even
#   when the panel's EDID doesn't advertise it.
#
# How it works (everything lives in $HOME — no system files touched):
#   1. A shim named 'gamescope' is placed in ~/.local/bin/gamescope-shim/.
#      It rewrites the session's gamescope arguments, then execs the real
#      /usr/bin/gamescope.
#   2. A systemd user drop-in prepends the shim dir to the session
#      service's PATH, so the session script launches the shim.
#   Survives OS updates on SteamOS (immutable /usr never modified).
#
# Requirements:
#   - Session launched as a systemd user unit (SteamOS Game Mode,
#     ChimeraOS-style gamescope-session setups).
#   - Session script must exec 'gamescope' via PATH (SteamOS does).
#
# Usage:
#   ./gamescope-nvidia-fix.sh install [--rate N] [--hdr]
#   ./gamescope-nvidia-fix.sh uninstall
#   ./gamescope-nvidia-fix.sh status
#
set -euo pipefail

SHIM_DIR="$HOME/.local/bin/gamescope-shim"
SHIM="$SHIM_DIR/gamescope"
RATE=120
HDR=0
UNIT=""

# Session units this tool knows how to hook, in preference order.
UNIT_CANDIDATES=(
    "gamescope-session.service"                # official SteamOS
    "gamescope-session-plus@steam.service"     # ChimeraOS gamescope-session
)

msg()  { printf '>> %s\n' "$*"; }
warn() { printf '!! %s\n' "$*" >&2; }
die()  { warn "$*"; exit 1; }

detect_unit() {
    local u
    for u in "${UNIT_CANDIDATES[@]}"; do
        if systemctl --user cat "$u" &>/dev/null; then
            UNIT="$u"
            return 0
        fi
    done
    return 1
}

dropin_dir() { printf '%s' "$HOME/.config/systemd/user/$UNIT.d"; }

check_path_exec() {
    # Best effort: warn if the session script calls gamescope by absolute
    # path, which the PATH shim cannot intercept.
    local exec_line script
    exec_line=$(systemctl --user show "$UNIT" -p ExecStart --value 2>/dev/null || true)
    script=$(grep -oE '(/[[:alnum:]._/-]+)+' <<<"$exec_line" | head -1 || true)
    if [[ -n "$script" && -r "$script" ]] \
       && grep -qE '(^|[[:space:]])(/usr(/local)?/bin/gamescope)([[:space:]]|$)' "$script"; then
        warn "Session script $script launches gamescope by absolute path."
        warn "The PATH shim will NOT take effect on this system."
        return 1
    fi
    return 0
}

do_install() {
    detect_unit || die "No known gamescope session unit found. Is this a gamescope-session system?"
    msg "Hooking session unit: $UNIT"
    check_path_exec || die "Aborting: shim cannot intercept this session."

    mkdir -p "$SHIM_DIR"
    cat > "$SHIM" <<EOF
#!/bin/bash
# Installed by gamescope-nvidia-fix. Safe to delete (see uninstall).
logger -t gamescope-shim "shim active, original args: \$*"
args=()
skip=0
for a in "\$@"; do
    if [[ \$skip == 1 ]]; then skip=0; continue; fi
    if [[ \$a == --generate-drm-mode ]]; then skip=1; continue; fi
    args+=("\$a")
done
extra=(--generate-drm-mode cvt -r $RATE)
$( ((HDR)) && echo 'extra+=(--hdr-enabled)' )
exec /usr/bin/gamescope "\${args[@]}" "\${extra[@]}"
EOF
    chmod +x "$SHIM"
    msg "Shim written: $SHIM (rate=${RATE}, hdr=$( ((HDR)) && echo on || echo off ))"

    local dir; dir=$(dropin_dir)
    mkdir -p "$dir"
    {
        echo "[Service]"
        echo "Environment=PATH=%h/.local/bin/gamescope-shim:/usr/local/bin:/usr/bin:/bin"
        if ((HDR)); then
            echo "Environment=STEAM_GAMESCOPE_FORCE_HDR_DEFAULT=1"
            echo "Environment=STEAM_GAMESCOPE_FORCE_OUTPUT_TO_HDR10PQ_DEFAULT=1"
        fi
    } > "$dir/gamescope-nvidia-fix.conf"
    msg "Drop-in written: $dir/gamescope-nvidia-fix.conf"

    systemctl --user daemon-reload
    msg "Done. Restart the gamescope session (reboot, or switch to desktop and back)."
    msg "Verify afterwards with: $0 status"
}

do_uninstall() {
    detect_unit || true
    rm -f "$SHIM"
    rmdir "$SHIM_DIR" 2>/dev/null || true
    if [[ -n "$UNIT" ]]; then
        rm -f "$(dropin_dir)/gamescope-nvidia-fix.conf"
        rmdir "$(dropin_dir)" 2>/dev/null || true
    fi
    systemctl --user daemon-reload
    msg "Removed. Restart the gamescope session to return to stock behavior."
}

do_status() {
    detect_unit && msg "Session unit: $UNIT" || warn "No known session unit found."
    [[ -x "$SHIM" ]] && msg "Shim installed: $SHIM" || warn "Shim not installed."
    if [[ -n "$UNIT" && -f "$(dropin_dir)/gamescope-nvidia-fix.conf" ]]; then
        msg "Drop-in installed: $(dropin_dir)/gamescope-nvidia-fix.conf"
        systemctl --user show "$UNIT" -p Environment --value | grep -q gamescope-shim \
            && msg "Drop-in is loaded by systemd." \
            || warn "Drop-in present but not loaded — run: systemctl --user daemon-reload"
    else
        warn "Drop-in not installed."
    fi
    msg "Last shim activity (empty until the session has started once):"
    journalctl --user -t gamescope-shim -n 3 --no-pager 2>/dev/null || true
}

CMD="${1:-}"
shift || true
while (($#)); do
    case "$1" in
        --rate) RATE="${2:?--rate needs a value}"; shift 2 ;;
        --hdr)  HDR=1; shift ;;
        *) die "Unknown option: $1" ;;
    esac
done
[[ "$RATE" =~ ^[0-9]+$ ]] || die "--rate must be a number"

case "$CMD" in
    install)   do_install ;;
    uninstall) do_uninstall ;;
    status)    do_status ;;
    *) grep '^#' "$0" | sed 's/^# \{0,1\}//' | sed -n '2,32p'; exit 1 ;;
esac
