#!/usr/bin/env bash
# spotimic - send any app's audio through your microphone (PipeWire virtual mic)
#
# This script sets up the wiring: a virtual microphone "<your mic> + Apps" that
# carries your voice plus the apps you choose, while you keep hearing them.
# It also installs the Spotimic app, where you pick WHICH apps go to the mic.
# Works on Arch-, Fedora- and Debian/Ubuntu-based distros.
#
#   ./spotimic.sh               set up / choose a different mic
#   ./spotimic.sh --mic NAME    set up non-interactively (NAME = number or pactl source name)
#   ./spotimic.sh status        show what is running
#   ./spotimic.sh uninstall     remove everything spotimic created
#
# License: MIT
set -euo pipefail

VERSION="2.0.0"
REPO_RAW_BASE="https://raw.githubusercontent.com/GiovMaggi/spotimic/main"

CONF_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
BIN_DIR="$HOME/.local/bin"
BIN="$BIN_DIR/spotimic"
GUI_BIN="$BIN_DIR/spotimic-gui"
DESKTOP_FILE="${XDG_DATA_HOME:-$HOME/.local/share}/applications/io.github.giovmaggi.spotimic.desktop"
PW_CONF="$CONF_HOME/pipewire/spotimic.conf"
UNIT_DIR="$CONF_HOME/systemd/user"
STATE_DIR="$CONF_HOME/spotimic"
APPS_FILE="$STATE_DIR/apps"   # apps sent to the mic, managed by the GUI: "key<TAB>name<TAB>icon<TAB>aliases"
UNIT_MIX="spotimic.service"
UNIT_ROUTER="spotimic-router.service"

SINK="spotimic_send"      # "Spotimic: send to mic": chosen apps play here
SRC="spotimic"            # the virtual microphone
BUS="spotimic_bus"        # internal mixer, only used on PipeWire < 1.0

# ---------------------------------------------------------------- helpers --
if [[ -t 1 ]]; then B=$'\e[1m'; G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; C=$'\e[36m'; N=$'\e[0m'; else B='' G='' Y='' R='' C='' N=''; fi
info() { printf '%s==>%s %s\n' "$C" "$N" "$*"; }
ok()   { printf '%s ✓%s  %s\n' "$G" "$N" "$*"; }
warn() { printf '%s !%s  %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '%s ✗  %s%s\n' "$R" "$*" "$N" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
pa()   { LC_ALL=C pactl "$@"; }

as_root() {
    if [[ $EUID -eq 0 ]]; then "$@"
    elif have sudo; then sudo "$@"
    else die "Need root to install packages, but sudo is not installed. Install sudo or run the package install yourself."
    fi
}

# ----------------------------------------------------------------- distro --
DISTRO=""
detect_distro() {
    [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release, unknown distribution."
    # shellcheck disable=SC1091
    . /etc/os-release
    local ids=" ${ID:-} ${ID_LIKE:-} "
    case "$ids" in
        *" arch "*|*" archlinux "*|*" manjaro "*|*" endeavouros "*|*" cachyos "*|*" garuda "*) DISTRO=arch ;;
        *" fedora "*|*" rhel "*|*" centos "*|*" nobara "*|*" ultramarine "*) DISTRO=fedora ;;
        *" debian "*|*" ubuntu "*|*" linuxmint "*|*" pop "*|*" zorin "*|*" elementary "*) DISTRO=debian ;;
        *) die "Unsupported distribution '${PRETTY_NAME:-$ID}'. Supported: Arch, Fedora and Debian/Ubuntu based." ;;
    esac
    ok "Distribution: ${PRETTY_NAME:-$ID} (${DISTRO} family)"
}

# --------------------------------------------------------------- packages --
pw_module_dir() {
    local d
    for d in /usr/lib/pipewire-0.3 /usr/lib64/pipewire-0.3 /usr/lib/*-linux-gnu*/pipewire-0.3; do
        [[ -e "$d/libpipewire-module-loopback.so" ]] && { echo "$d"; return 0; }
    done
    return 1
}

# installed PipeWire version as "maj min patch" (empty if not installed)
pw_version() { pipewire --version 2>/dev/null | grep -oE 'libpipewire [0-9]+\.[0-9]+\.[0-9]+' | tail -1 | awk '{print $2}' | tr . ' '; }
pw_older_than() {   # $1 $2 $3 = maj min patch
    local v; v="$(pw_version)"; [[ -n "$v" ]] || return 0
    local a b c; read -r a b c <<<"$v"
    (( a < $1 || (a == $1 && (b < $2 || (b == $2 && c < $3))) ))
}

missing_tools() {
    local miss=()
    have pipewire    || miss+=(pipewire)
    have wireplumber || miss+=(wireplumber)
    have pactl       || miss+=(pactl)
    have pw-cli      || miss+=(pw-cli)
    pw_module_dir >/dev/null || miss+=(pipewire-modules)
    # pipewire-pulse provides the PulseAudio API that apps and pactl talk to
    { [[ -e /usr/bin/pipewire-pulse ]] || have pipewire-pulse; } || miss+=(pipewire-pulse)
    # the GUI: Python 3 + GTK 4 bindings
    python3 -c "import gi; gi.require_version('Gtk', '4.0'); from gi.repository import Gtk" >/dev/null 2>&1 \
        || miss+=(python-gtk4)
    printf '%s\n' "${miss[@]}"
}

# apt with automatic retries (Launchpad PPAs sometimes answer 503 for a moment)
apt_get() { as_root env DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 "$@"; }
retry() { local n; for n in 1 2 3; do "$@" && return 0; (( n < 3 )) && { warn "Failed, retrying in 10 s ($n/3)"; sleep 10; }; done; return 1; }

pkg_install() {   # $1 = 1 to add the PipeWire upstream PPAs (Ubuntu 22.04)
    case "$DISTRO" in
        arch)
            # --ask 4 auto-confirms replacing pulseaudio with pipewire-pulse
            local apkgs=(pipewire pipewire-pulse wireplumber libpulse python python-gobject gtk4)
            # a stale package database makes -S fail; fall back to the safe full sync+upgrade
            as_root pacman -S --needed --noconfirm --ask 4 "${apkgs[@]}" 2>/dev/null \
                || retry as_root pacman -Syu --needed --noconfirm --ask 4 "${apkgs[@]}" || return 1 ;;
        fedora)
            retry as_root dnf install -y --allowerasing pipewire pipewire-pulseaudio wireplumber pipewire-utils pulseaudio-utils python3 python3-gobject gtk4 || return 1 ;;
        debian)
            if (( $1 )); then
                retry apt_get update -qq || return 1
                have add-apt-repository || retry apt_get install -y -qq software-properties-common || return 1
                retry as_root add-apt-repository -y ppa:pipewire-debian/pipewire-upstream || return 1
                retry as_root add-apt-repository -y ppa:pipewire-debian/wireplumber-upstream || return 1
            fi
            retry apt_get update -qq || return 1
            local pkgs=(pipewire pipewire-pulse wireplumber pulseaudio-utils python3 python3-gi gir1.2-gtk-4.0)
            apt-cache show pipewire-bin >/dev/null 2>&1 && pkgs+=(pipewire-bin)
            apt-cache show libspa-0.2-modules >/dev/null 2>&1 && pkgs+=(libspa-0.2-modules)
            retry apt_get install -y "${pkgs[@]}" || return 1 ;;
    esac
}

DEPS_CHANGED=0
install_deps() {
    local miss need_ppa=0
    miss="$(missing_tools)"
    # Ubuntu 22.04 based systems ship PipeWire 0.3.48 / WirePlumber 0.4.8, which route
    # streams unreliably: upgrade them from the PipeWire upstream PPA
    if [[ "$DISTRO" == debian && "${UBUNTU_CODENAME:-}" == jammy ]] && pw_older_than 0 3 65; then need_ppa=1; fi
    if [[ -z "$miss" && $need_ppa -eq 0 ]]; then ok "Audio components already installed"; return; fi
    if (( need_ppa )); then
        info "Your PipeWire is too old for this; upgrading it from the PipeWire upstream PPA"
    else
        info "Installing missing audio components: $(echo "$miss" | tr '\n' ' ')"
    fi
    DEPS_CHANGED=1
    pkg_install "$need_ppa" || die "Installing the audio packages failed (see the messages above). Check your internet connection and run spotimic again."
    miss="$(missing_tools)"
    [[ -z "$miss" ]] || die "Still missing after install: $(echo "$miss" | tr '\n' ' ')"
    if (( need_ppa )) && pw_older_than 0 3 65; then die "PipeWire upgrade from the PPA did not work."; fi
    ok "Audio components installed"
}

# ---------------------------------------------------------- audio server --
need_user_systemd() {
    [[ $EUID -ne 0 ]] || die "Run spotimic as your normal user, not root (it will ask for sudo when needed)."
    systemctl --user show-environment >/dev/null 2>&1 \
        || die "No systemd user session found. Run spotimic from your desktop session (not over plain su/sudo)."
}

server_is_pipewire() { pa info 2>/dev/null | awk '/^Server Name:.*PipeWire/ {f=1} END {exit !f}'; }
has_source() { pa list short sources 2>/dev/null | awk -v n="$1" '$2 == n {f=1} END {exit !f}'; }
has_sink()   { pa list short sinks   2>/dev/null | awk -v n="$1" '$2 == n {f=1} END {exit !f}'; }

ensure_pipewire_server() {
    if server_is_pipewire; then
        if (( DEPS_CHANGED )); then   # make the freshly installed version the running one
            info "Restarting PipeWire to load the new version"
            systemctl --user disable --now pipewire-media-session.service >/dev/null 2>&1 || true
            systemctl --user enable wireplumber.service >/dev/null 2>&1 || true
            systemctl --user restart pipewire.service pipewire-pulse.service wireplumber.service >/dev/null 2>&1 || true
            local i; for i in $(seq 20); do server_is_pipewire && break; sleep 0.5; done
        fi
        ok "Audio server: PipeWire"; return
    fi
    info "Switching your audio server from PulseAudio to PipeWire"
    systemctl --user disable --now pulseaudio.service pulseaudio.socket >/dev/null 2>&1 || true
    systemctl --user mask pulseaudio.service pulseaudio.socket >/dev/null 2>&1 || true
    # some Debian/Ubuntu releases still ship the old session manager
    systemctl --user disable --now pipewire-media-session.service >/dev/null 2>&1 || true
    systemctl --user enable --now pipewire.socket pipewire-pulse.socket >/dev/null 2>&1 || true
    systemctl --user enable --now pipewire.service pipewire-pulse.service wireplumber.service >/dev/null 2>&1 || true
    local i
    for i in $(seq 20); do server_is_pipewire && break; sleep 0.5; done
    server_is_pipewire || die "Could not start PipeWire. Log out and back in (or reboot), then run spotimic again."
    ok "Audio server: PipeWire (switched; apps that were playing may need a restart)"
}

PW_VER=""
MODE=""
detect_mode() {
    PW_VER="$(pipewire --version 2>/dev/null | grep -oE 'libpipewire [0-9]+\.[0-9]+\.[0-9]+' | tail -1 | awk '{print $2}')"
    [[ -n "$PW_VER" ]] || die "Could not determine the PipeWire version."
    local maj min pat; IFS=. read -r maj min pat <<<"$PW_VER"
    if (( maj == 0 && (min < 3 || (min == 3 && pat < 65)) )); then
        die "PipeWire $PW_VER is too old: spotimic needs 0.3.65 or newer. Update your system first."
    fi
    local dir; dir="$(pw_module_dir)"
    # combine-stream only sums its inputs reliably from PipeWire 1.4 (1.0.x overwrites)
    if (( maj > 1 || (maj == 1 && min >= 4) )) && [[ -e "$dir/libpipewire-module-combine-stream.so" ]]; then
        MODE=combine
    else
        MODE=bus
    fi
    [[ -n "${SPOTIMIC_FORCE_MODE:-}" ]] && MODE="$SPOTIMIC_FORCE_MODE"
    ok "PipeWire $PW_VER (mixer: $MODE)"
}

# ------------------------------------------------------------- mic choice --
# Prints "name<TAB>description" for every real input (no monitors, not ours)
list_mics() {
    pa list sources | awk '
        /^Source #/          { if (n != "") print n "\t" d; n=""; d="" }
        /^[ \t]+Name: /      { sub(/^[ \t]+Name: /, ""); n=$0 }
        /^[ \t]+Description: /{ sub(/^[ \t]+Description: /, ""); d=$0 }
        END                  { if (n != "") print n "\t" d }' |
    awk -F'\t' -v s="$SRC" -v b="$BUS" '$1 !~ /\.monitor$/ && $1 != s && $1 != b'
}

MIC_NAME=""
MIC_DESC=""
choose_mic() {
    local want="${1:-}" mics def i=1 choice
    mics="$(list_mics)"
    [[ -n "$mics" ]] || die "No microphone found. Plug in your mic and run spotimic again."
    def="$(pa get-default-source 2>/dev/null || true)"
    local names=() descs=()
    while IFS=$'\t' read -r n d; do names+=("$n"); descs+=("${d:-$n}"); done <<<"$mics"

    if [[ -n "$want" ]]; then
        if [[ "$want" =~ ^[0-9]+$ ]] && (( want >= 1 && want <= ${#names[@]} )); then choice=$want
        else
            for i in "${!names[@]}"; do [[ "${names[$i]}" == "$want" ]] && choice=$((i + 1)); done
            [[ -n "${choice:-}" ]] || die "Mic '$want' not found. Run without --mic to pick from a list."
        fi
    elif (( ${#names[@]} == 1 )); then
        choice=1
        info "Only one microphone found: ${descs[0]}"
    else
        [[ -r /dev/tty ]] || die "No terminal to ask on. Use: spotimic --mic <number|name>"
        echo
        printf '%sWhich microphone do you want to use?%s\n' "$B" "$N"
        for i in "${!names[@]}"; do
            printf '  %s%2d)%s %s' "$B" $((i + 1)) "$N" "${descs[$i]}"
            [[ "${names[$i]}" == "$def" ]] && printf ' %s(current default)%s' "$G" "$N"
            echo
        done
        while :; do
            read -r -p "Enter a number [1-${#names[@]}]: " choice </dev/tty || die "Cancelled."
            [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#names[@]} )) && break
            warn "Please type a number between 1 and ${#names[@]}."
        done
    fi
    MIC_NAME="${names[$((choice - 1))]}"
    MIC_DESC="${descs[$((choice - 1))]}"
    ok "Microphone: $MIC_DESC"
}

# ---------------------------------------------------------- config files --
spa_str() { local s="${1//\\/}"; s="${s//\"/\'}"; printf '%s' "$s"; }

write_pw_conf() {
    local mic; mic="$(spa_str "$MIC_NAME")"
    local vdesc; vdesc="$(spa_str "$MIC_DESC") + Apps"
    mkdir -p "$(dirname "$PW_CONF")"
    {
        cat <<EOF
# Generated by spotimic $VERSION ($MODE mode). Re-run spotimic to change the mic.
# Virtual mic: "$vdesc" = $MIC_NAME + the apps chosen in the Spotimic app
context.properties = { log.level = 2 }
context.spa-libs = {
    audio.convert.* = audioconvert/libspa-audioconvert
    support.*       = support/libspa-support
}
context.modules = [
    { name = libpipewire-module-rt flags = [ ifexists nofail ] }
    { name = libpipewire-module-protocol-native }
    { name = libpipewire-module-client-node }
    { name = libpipewire-module-adapter }

    # Chosen apps play into "Spotimic: send to mic"; it is forwarded to your speakers too
    { name = libpipewire-module-loopback
      args = {
        audio.position = [ FL FR ]
        capture.props  = { node.name = "$SINK" node.description = "Spotimic: send to mic" media.class = "Audio/Sink"
                           priority.session = 0 priority.driver = 0 }
        playback.props = { node.name = "$SINK.out" node.description = "Spotimic: to speakers" node.passive = true }
      }
    }
EOF
        if [[ "$MODE" == combine ]]; then
            cat <<EOF

    # The virtual microphone: your mic + chosen apps, mixed (32-bit float, unity gain)
    { name = libpipewire-module-combine-stream
      args = {
        combine.mode = source
        node.name = "$SRC"
        node.description = "$vdesc"
        combine.latency-compensate = false
        combine.props = { audio.position = [ FL FR ] priority.session = 0 priority.driver = 0 }
        stream.rules = [
          { matches = [ { node.name = "$mic" } ]
            actions = { create-stream = { combine.audio.position = [ FL FR ] audio.position = [ FL FR ] } } }
          { matches = [ { node.name = "$SINK" } ]
            actions = { create-stream = { combine.audio.position = [ FL FR ] audio.position = [ FL FR ] stream.capture.sink = true } } }
        ]
      }
    }
]
EOF
        else
            cat <<EOF

    # Internal mixer -> virtual microphone (older PipeWire without combine-stream)
    { name = libpipewire-module-loopback
      args = {
        audio.position = [ FL FR ]
        capture.props  = { node.name = "$BUS" node.description = "Spotimic mixer (internal, do not select)"
                           media.class = "Audio/Sink" node.virtual = true priority.session = 0 priority.driver = 0 }
        playback.props = { node.name = "$SRC" node.description = "$vdesc" media.class = "Audio/Source"
                           priority.session = 0 priority.driver = 0 }
      }
    }
    # Your mic -> mixer
    { name = libpipewire-module-loopback
      args = {
        audio.position = [ FL FR ]
        capture.props  = { node.name = "$SRC.mic" node.description = "Spotimic: mic feed"
                           target.object = "$mic" node.target = "$mic" }
        playback.props = { node.name = "$SRC.mic.out" node.description = "Spotimic: mic feed"
                           target.object = "$BUS" node.target = "$BUS" node.dont-fallback = true }
      }
    }
    # Chosen apps -> mixer
    { name = libpipewire-module-loopback
      args = {
        audio.position = [ FL FR ]
        capture.props  = { node.name = "$SRC.apps" node.description = "Spotimic: apps feed"
                           target.object = "$SINK" node.target = "$SINK" stream.capture.sink = true }
        playback.props = { node.name = "$SRC.apps.out" node.description = "Spotimic: apps feed"
                           target.object = "$BUS" node.target = "$BUS" node.dont-fallback = true }
      }
    }
]
EOF
        fi
    } >"$PW_CONF"
    ok "Wrote $PW_CONF"
}

write_units() {
    local pwbin; pwbin="$(command -v pipewire)"
    mkdir -p "$UNIT_DIR"
    cat >"$UNIT_DIR/$UNIT_MIX" <<EOF
[Unit]
Description=spotimic: microphone + apps virtual mic
After=pipewire.service pipewire-pulse.service wireplumber.service
BindsTo=pipewire.service
StartLimitIntervalSec=0

[Service]
ExecStart=$pwbin -c $PW_CONF
Restart=on-failure
RestartSec=2

[Install]
WantedBy=pipewire.service
EOF
    cat >"$UNIT_DIR/$UNIT_ROUTER" <<EOF
[Unit]
Description=spotimic: send the chosen apps to the virtual mic
After=$UNIT_MIX pipewire-pulse.service
BindsTo=$UNIT_MIX
StartLimitIntervalSec=0

[Service]
ExecStart=$BIN __router
Restart=always
RestartSec=2

[Install]
WantedBy=$UNIT_MIX
EOF
    ok "Wrote systemd user services"
}

# Copy a file next to this script into place, or download it when piped from curl.
# When this script IS the installed command (run by the GUI to switch mics), the
# installed files are already the right ones: keep them, never re-download.
fetch_file() {   # $1 = file name in the repo, $2 = destination
    local self here src=""
    self="$(readlink -f "${BASH_SOURCE[0]:-/nonexistent}" 2>/dev/null || true)"
    here="$(dirname "$self")"
    if [[ -f "$self" ]]; then
        if [[ "$1" == spotimic.sh ]]; then src="$self"; elif [[ -f "$here/$1" ]]; then src="$here/$1"; fi
    fi
    if [[ -n "$src" ]]; then
        if [[ "$src" != "$(readlink -f "$2" 2>/dev/null || true)" ]]; then
            install -m 755 "$src" "$2.tmp" && mv "$2.tmp" "$2"
        fi
    elif [[ "$self" == "$(readlink -f "$BIN" 2>/dev/null || true)" && -f "$2" ]]; then
        :   # installed command, file already installed
    else
        have curl || die "curl is needed to download $1."
        if ! { curl -fsSL "$REPO_RAW_BASE/$1" -o "$2.tmp" && chmod 755 "$2.tmp" && mv "$2.tmp" "$2"; }; then
            die "Could not download $1 from GitHub."
        fi
    fi
}

install_self() {
    mkdir -p "$BIN_DIR" "$(dirname "$DESKTOP_FILE")"
    fetch_file spotimic.sh "$BIN"
    fetch_file spotimic-gui "$GUI_BIN"
    cat >"$DESKTOP_FILE" <<EOF
[Desktop Entry]
Type=Application
Name=Spotimic
GenericName=Send apps to your mic
Comment=Choose which apps are sent through your microphone
Exec=$GUI_BIN
Icon=audio-input-microphone
Terminal=false
Categories=AudioVideo;Audio;Mixer;
Keywords=microphone;mic;spotify;music;discord;soundboard;
StartupWMClass=io.github.giovmaggi.spotimic
EOF
    have update-desktop-database && update-desktop-database "$(dirname "$DESKTOP_FILE")" >/dev/null 2>&1 || true
    [[ -f "$APPS_FILE" ]] || : >"$APPS_FILE"
    ok "Installed the Spotimic app and the spotimic command"
}

# ------------------------------------------------------------ the router --
# Sends the streams of the apps listed in $APPS_FILE (chosen in the GUI) to the
# send-to-mic sink at 100% volume, and moves everything else off it.
#
# "id US sink-index US node.name US app name US binary" (US = \037, keeps empty fields)
list_inputs() {
    pa list sink-inputs 2>/dev/null | awk '
        function val(l) { sub(/^[^"]*"/, "", l); sub(/"$/, "", l); return l }
        function out()  { if (id != "") print id "\037" dev "\037" nn "\037" tolower(an) "\037" tolower(bin) }
        /^Sink Input #/                           { out(); id = substr($3, 2); dev = nn = an = bin = "" }
        /^[ \t]+Sink: /                           { dev = $2 }
        /^[ \t]+node\.name = /                    { nn = val($0) }
        /^[ \t]+application\.name = /             { an = val($0) }
        /^[ \t]+application\.process\.binary = /  { bin = val($0) }
        END                                       { out() }'
}
# Is a stream's app chosen? Apps file lines: key TAB name TAB icon TAB alias,alias,...
app_listed() {   # $1 = app name (lowercase), $2 = binary (lowercase)
    [[ -r "$APPS_FILE" ]] || return 1
    awk -F'\t' -v n="$1" -v b="$2" '
        { m[tolower($1)] = 1; k = split(tolower($4), al, ","); for (i = 1; i <= k; i++) if (al[i] != "") m[al[i]] = 1 }
        END { exit !((n != "" && (n in m)) || (b != "" && (b in m))) }' "$APPS_FILE"
}
default_out() {
    local d; d="$(pa get-default-sink 2>/dev/null)"
    if [[ -z "$d" || "$d" == "$SINK" || "$d" == "$BUS" ]]; then
        d="$(pa list short sinks | awk -v s="$SINK" -v b="$BUS" '$2 != s && $2 != b {print $2; exit}')"
    fi
    printf '%s' "$d"
}
route_all() {
    local sink_i id dev nn name bin
    sink_i="$(dev_index sinks "$SINK")"; [[ -n "$sink_i" ]] || return 0
    while IFS=$'\037' read -r id dev nn name bin; do
        [[ "$nn" == spotimic* ]] && continue          # our own internal streams
        if app_listed "$name" "$bin"; then
            if [[ "$dev" != "$sink_i" ]]; then
                pa move-sink-input "$id" "$SINK" 2>/dev/null || continue
                pa set-sink-input-volume "$id" 100% 2>/dev/null || true
                pa set-sink-input-mute "$id" 0 2>/dev/null || true
            fi
        elif [[ "$dev" == "$sink_i" ]]; then
            # not (or no longer) chosen: back to the normal output
            pa move-sink-input "$id" "$(default_out)" 2>/dev/null || true
        fi
    done < <(list_inputs)
}
# "id US device-index US node.name" for every sink-input / source-output
list_streams() {   # $1 = sink-inputs | source-outputs
    pa list "$1" 2>/dev/null | awk '
        /^(Sink Input|Source Output) #/ { if (id != "") print id "\037" dev "\037" nn; id = substr($3, 2); dev = ""; nn = "" }
        /^[ \t]+(Sink|Source): /       { dev = $2 }
        /^[ \t]+node\.name = /        { v = $0; sub(/^[^"]*"/, "", v); sub(/"$/, "", v); nn = v }
        END                            { if (id != "") print id "\037" dev "\037" nn }'
}
dev_index() { pa list short "$1" 2>/dev/null | awk -v n="$2" '$2 == n {print $1; exit}'; }

# Bus mode only: older WirePlumber (e.g. Ubuntu 22.04) can ignore stream targets and
# link our internal feeds to the wrong device. Put them back where they belong, and
# mute the mic feed while the chosen mic is unplugged (never loop the virtual mic).
fix_feeds() {
    local bus mic mic_i spot_i id dev nn
    bus="$(dev_index sinks "$BUS")"; [[ -n "$bus" ]] || return 0
    [[ -r "$STATE_DIR/mic" ]] && mic="$(cat "$STATE_DIR/mic")" || mic=""
    mic_i="$(dev_index sources "$mic")"; spot_i="$(dev_index sources "$SINK.monitor")"
    while IFS=$'\037' read -r id dev nn; do
        case "$nn" in
            "$SRC.mic.out"|"$SRC.apps.out") [[ "$dev" == "$bus" ]] || pa move-sink-input "$id" "$BUS" 2>/dev/null || true ;;
        esac
    done < <(list_streams sink-inputs)
    while IFS=$'\037' read -r id dev nn; do
        case "$nn" in
            "$SRC.mic")
                if [[ -n "$mic_i" ]]; then
                    [[ "$dev" == "$mic_i" ]] || pa move-source-output "$id" "$mic" 2>/dev/null || true
                    pa set-source-output-mute "$id" 0 2>/dev/null || true
                else
                    pa set-source-output-mute "$id" 1 2>/dev/null || true
                fi ;;
            "$SRC.apps")
                [[ -z "$spot_i" || "$dev" == "$spot_i" ]] || pa move-source-output "$id" "$SINK.monitor" 2>/dev/null || true ;;
        esac
    done < <(list_streams source-outputs)
}

router() {
    local i
    for i in $(seq 40); do has_sink "$SINK" && break; sleep 0.5; done
    fix_feeds
    route_all
    pa subscribe | while read -r line; do
        if [[ "$line" =~ ^Event\ \'new\'\ on\ sink-input\  ]]; then
            sleep 0.2; route_all; fix_feeds
        elif [[ "$line" =~ ^Event\ \'(new|change|remove)\'\ on\ (source|sink|source-output|sink-input)\  ]]; then
            fix_feeds
        fi
    done
}

# ----------------------------------------------------------------- start --
start_services() {
    systemctl --user daemon-reload
    systemctl --user enable "$UNIT_MIX" "$UNIT_ROUTER" >/dev/null 2>&1
    systemctl --user reset-failed "$UNIT_MIX" "$UNIT_ROUTER" >/dev/null 2>&1 || true
    systemctl --user restart "$UNIT_MIX"
    systemctl --user restart "$UNIT_ROUTER"
    local i
    for i in $(seq 30); do
        has_source "$SRC" && has_sink "$SINK" && break
        sleep 0.5
    done
    has_source "$SRC" \
        || die "The virtual mic did not appear. Check: journalctl --user -u $UNIT_MIX"
    ok "Virtual mic is running"
}

set_volumes() {
    if ! { pa set-source-volume "$MIC_NAME" 100% && pa set-source-mute "$MIC_NAME" 0; }; then
        warn "Could not set the mic volume to 100%"
    fi
    pa set-source-volume "$SRC" 100% && pa set-source-mute "$SRC" 0 || true
    pa set-sink-volume "$SINK" 100% && pa set-sink-mute "$SINK" 0 || true
    # never leave spotimic's own devices as the system default
    [[ "$(pa get-default-source 2>/dev/null)" == "$SRC" ]] && pa set-default-source "$MIC_NAME"
    if [[ "$(pa get-default-sink 2>/dev/null)" == "$SINK" ]]; then
        local other; other="$(pa list short sinks | awk -v s="$SINK" -v b="$BUS" '$2 != s && $2 != b {print $2; exit}')"
        [[ -n "$other" ]] && pa set-default-sink "$other"
    fi
    ok "Mic volume set to 100%"
}

verify() {
    # the mix must be fed by the mic
    local links; links="$(pw-link -l 2>/dev/null || true)"
    [[ "$links" == *"$MIC_NAME:capture"* ]] || warn "Your mic is not connected yet (is it plugged in?)"
}

# -------------------------------------------------------------- commands --
cmd_setup() {
    local want_mic="${1:-}"
    printf '%sspotimic %s%s - send apps through your microphone\n\n' "$B" "$VERSION" "$N"
    need_user_systemd
    detect_distro
    install_deps
    ensure_pipewire_server
    detect_mode
    choose_mic "$want_mic"
    mkdir -p "$STATE_DIR"; printf '%s\n' "$MIC_NAME" >"$STATE_DIR/mic"
    install_self
    write_pw_conf
    write_units
    start_services
    set_volumes
    verify
    echo
    printf '%sDone!%s In Discord / your game / OBS select this microphone:\n\n' "$G$B" "$N"
    printf '    %s%s + Apps%s\n\n' "$B" "$MIC_DESC" "$N"
    echo "Now open the Spotimic app (in your app menu) and switch on the apps to send to the mic."
    echo "You keep hearing them normally."
    echo "Change mic: spotimic (or in the app)   Status: spotimic status   Remove: spotimic uninstall"
    echo "Tip: in Discord turn off Noise Suppression / Echo Cancellation / Auto Gain, or music sounds bad."
    if [[ -z "${SPOTIMIC_NO_GUI:-}" && -n "${WAYLAND_DISPLAY:-}${DISPLAY:-}" ]]; then
        setsid -f "$GUI_BIN" >/dev/null 2>&1 </dev/null || true
    fi
}

cmd_status() {
    local s
    for s in "$UNIT_MIX" "$UNIT_ROUTER"; do
        printf '%-26s %s\n' "$s" "$(systemctl --user is-active "$s" 2>/dev/null || true)"
    done
    [[ -r "$STATE_DIR/mic" ]] && echo "mic: $(cat "$STATE_DIR/mic")"
    pa list short sources 2>/dev/null | awk -v s="$SRC" '$2==s {print "virtual mic: present"}'
}

cmd_uninstall() {
    systemctl --user disable --now "$UNIT_ROUTER" "$UNIT_MIX" >/dev/null 2>&1 || true
    pkill -f "^[^ ]*python3[^ ]* $GUI_BIN" >/dev/null 2>&1 || true
    rm -f "$UNIT_DIR/$UNIT_MIX" "$UNIT_DIR/$UNIT_ROUTER" "$PW_CONF" "$GUI_BIN" "$DESKTOP_FILE"
    rm -rf "$STATE_DIR"
    systemctl --user daemon-reload || true
    rm -f "$BIN"
    ok "spotimic removed. All apps go back to your normal output."
}

case "${1:-}" in
    ""|setup)        cmd_setup ;;
    --mic|-m)        [[ -n "${2:-}" ]] || die "Usage: spotimic --mic <number|name>"; cmd_setup "$2" ;;
    status)          cmd_status ;;
    uninstall|remove) cmd_uninstall ;;
    __router)        router ;;
    __genconf)       detect_mode; MIC_NAME="$2"; MIC_DESC="$3"; write_pw_conf
                     mkdir -p "$STATE_DIR"; printf '%s\n' "$MIC_NAME" >"$STATE_DIR/mic" ;;   # used by tests
    __deps)          detect_distro; install_deps; detect_mode ;;   # used by tests
    __route)         route_all ;;   # used by the GUI after the app list changes
    -v|--version)    echo "spotimic $VERSION" ;;
    -h|--help|help)  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' ;;
    *)               die "Unknown command '$1'. Try: spotimic --help" ;;
esac
