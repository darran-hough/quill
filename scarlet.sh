#!/bin/bash
# ============================================================
#  Focusrite Scarlett 18i20 Gen 3 - ALSA Setup Script
#  For Zorin OS (Ubuntu-based)
#  Includes: driver install, ALSA config, PulseAudio/PipeWire
#            tuning, persistent udev rules, Gen 3 protocol unlock
# ============================================================

set -euo pipefail

# ── Colours ────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'

log()    { echo -e "${GREEN}[✔]${NC} $*"; }
info()   { echo -e "${BLUE}[i]${NC} $*"; }
warn()   { echo -e "${YELLOW}[!]${NC} $*"; }
error()  { echo -e "${RED}[✘]${NC} $*"; exit 1; }
section(){ echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; \
           echo -e "${CYAN}  $*${NC}"; \
           echo -e "${CYAN}══════════════════════════════════════════${NC}"; }

# ── Root check ─────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
  error "Please run as root:  sudo bash $0"
fi

REAL_USER="${SUDO_USER:-$USER}"
REAL_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6)

# ============================================================
section "1 · System update & core dependencies"
# ============================================================
apt-get update -qq
apt-get install -y \
  build-essential dkms linux-headers-$(uname -r) \
  git wget curl \
  alsa-utils alsa-tools alsamixergui \
  libasound2 libasound2-dev libasound2-plugins \
  pulseaudio pulseaudio-utils pavucontrol \
  pipewire pipewire-alsa pipewire-pulse wireplumber \
  jack2 libjack-jackd2-dev qjackctl \
  python3 python3-pip python3-pyudev \
  ffmpeg sox
log "Core packages installed"

# ============================================================
section "2 · Scarlett ALSA kernel driver (alsa-scarlett-gui + snd-usb-audio)"
# ============================================================

# The Scarlett 18i20 Gen 3 uses the upstream snd-usb-audio driver with the
# scarlett2 protocol. Gen 3 requires kernel 5.14+ and the protocol must be
# explicitly enabled via module option (disabled by default for safety).
# We build the latest DKMS version which has full Gen 3 support.

SCARLETT_REPO="https://github.com/geoffreybennett/scarlett-gen2"

if [[ ! -d /usr/src/scarlett-gen2 ]]; then
  info "Cloning scarlett-gen2 DKMS source…"
  git clone --depth=1 "$SCARLETT_REPO" /usr/src/scarlett-gen2
else
  info "scarlett-gen2 source already present, pulling latest…"
  git -C /usr/src/scarlett-gen2 pull --ff-only
fi

# Build & install via DKMS
KVER=$(uname -r)
cd /usr/src/scarlett-gen2

if dkms status | grep -q "scarlett-gen2"; then
  info "Removing old DKMS build…"
  dkms remove scarlett-gen2 --all 2>/dev/null || true
fi

dkms add /usr/src/scarlett-gen2        2>/dev/null || true
dkms build   scarlett-gen2/1.0 -k "$KVER"
dkms install scarlett-gen2/1.0 -k "$KVER" --force
log "scarlett-gen2 DKMS module installed for kernel $KVER"

# Force-load the module now
modprobe -r snd-usb-audio 2>/dev/null || true
modprobe snd-usb-audio
log "snd-usb-audio module loaded"

# ── Gen 3 protocol unlock ──────────────────────────────────
# CRITICAL: The scarlett2 mixer protocol is disabled by default on Gen 3.
# Without this, you only get basic stereo audio — no routing, no mixer control.
MODPROBE_CONF="/etc/modprobe.d/scarlett-gen3.conf"
cat > "$MODPROBE_CONF" <<'MOD'
# Enable the full scarlett2 ALSA mixer protocol for Scarlett 18i20 Gen 3
# USB ID 1235:8215 = Scarlett 18i20 Gen 3
options snd_usb_audio vid=0x1235 pid=0x8215 device_setup=1
MOD
log "Gen 3 protocol unlock written to $MODPROBE_CONF"

# Reload with the option active
modprobe -r snd-usb-audio 2>/dev/null || true
modprobe snd-usb-audio vid=0x1235 pid=0x8215 device_setup=1
log "snd-usb-audio reloaded with Gen 3 mixer protocol enabled"

# ============================================================
section "3 · Install alsa-scarlett-gui (graphical mixer)"
# ============================================================

GUI_DEPS=(libgtk-3-dev libglib2.0-dev)
apt-get install -y "${GUI_DEPS[@]}"

GUI_REPO="https://github.com/geoffreybennett/alsa-scarlett-gui"
GUI_DIR="/opt/alsa-scarlett-gui"

if [[ ! -d "$GUI_DIR" ]]; then
  git clone --depth=1 "$GUI_REPO" "$GUI_DIR"
else
  git -C "$GUI_DIR" pull --ff-only
fi

cd "$GUI_DIR"
make -j"$(nproc)"
make install
log "alsa-scarlett-gui installed to /usr/local/bin/alsa-scarlett-gui"

# ============================================================
section "4 · udev rules — persistent USB permissions"
# ============================================================

UDEV_FILE="/etc/udev/rules.d/99-focusrite-scarlett.rules"
cat > "$UDEV_FILE" <<'UDEV'
# Focusrite Scarlett 18i20 Gen 3 — USB ID 1235:8215
SUBSYSTEM=="usb", ATTRS{idVendor}=="1235", ATTRS{idProduct}=="8215", \
  MODE="0664", GROUP="audio", TAG+="uaccess"
# Gen 2 18i20 (kept for reference, harmless if not present)
SUBSYSTEM=="usb", ATTRS{idVendor}=="1235", ATTRS{idProduct}=="8204", \
  MODE="0664", GROUP="audio", TAG+="uaccess"
# Allow real-time scheduling for audio group
KERNEL=="rtc0", GROUP="audio", MODE="0660"
KERNEL=="hpet",  GROUP="audio", MODE="0660"
UDEV

udevadm control --reload-rules
udevadm trigger
log "udev rules written to $UDEV_FILE"

# ============================================================
section "5 · Add user to required groups"
# ============================================================

for GRP in audio pulse pulse-access plugdev realtime; do
  if getent group "$GRP" &>/dev/null; then
    usermod -aG "$GRP" "$REAL_USER" && log "Added $REAL_USER → $GRP"
  fi
done

# ============================================================
section "6 · ALSA base configuration"
# ============================================================

ASOUND_CONF="/etc/asound.conf"
cat > "$ASOUND_CONF" <<'ALSA'
# /etc/asound.conf — Focusrite Scarlett 18i20 Gen 3
# Gen 3 kernel card name: "Scarlett18i20USB" (no spaces in ALSA card name)

pcm.scarlett {
    type hw
    card "Scarlett18i20USB"
    device 0
}

pcm.!default {
    type asym
    playback.pcm {
        type plug
        slave.pcm "scarlett"
    }
    capture.pcm {
        type plug
        slave.pcm "scarlett"
    }
}

ctl.!default {
    type hw
    card "Scarlett18i20USB"
}

# Softvol for master control via ALSA
pcm.softvol {
    type softvol
    slave { pcm "scarlett" }
    control {
        name "Master Playback Volume"
        card "Scarlett18i20USB"
    }
}
ALSA
log "Written $ASOUND_CONF"

# ============================================================
section "7 · PulseAudio configuration"
# ============================================================

PA_CONF="/etc/pulse/daemon.conf"
# Back up original
cp -n "$PA_CONF" "${PA_CONF}.bak" 2>/dev/null || true

# Patch key values (preserve any existing custom lines)
set_pa_option() {
  local key="$1" val="$2"
  if grep -q "^; *${key}" "$PA_CONF"; then
    sed -i "s|^; *${key}.*|${key} = ${val}|" "$PA_CONF"
  elif grep -q "^${key}" "$PA_CONF"; then
    sed -i "s|^${key}.*|${key} = ${val}|" "$PA_CONF"
  else
    echo "${key} = ${val}" >> "$PA_CONF"
  fi
}

set_pa_option "default-sample-format"    "s32le"
set_pa_option "default-sample-rate"      "48000"
set_pa_option "alternate-sample-rate"    "44100"
set_pa_option "default-sample-channels" "2"
set_pa_option "default-fragments"        "2"
set_pa_option "default-fragment-size-msec" "5"
set_pa_option "realtime-scheduling"      "yes"
set_pa_option "realtime-priority"        "9"
set_pa_option "high-priority"            "yes"
set_pa_option "nice-level"              "-11"
log "PulseAudio daemon.conf tuned"

# PulseAudio default.pa — load Scarlett sink/source
PA_DEFAULT="/etc/pulse/default.pa"
cp -n "$PA_DEFAULT" "${PA_DEFAULT}.bak" 2>/dev/null || true

grep -q "scarlett" "$PA_DEFAULT" || cat >> "$PA_DEFAULT" <<'PA'

### Focusrite Scarlett 18i20 Gen 3 sink & source
load-module module-alsa-sink   device=hw:Scarlett18i20USB sink_name=scarlett_out \
    sink_properties="device.description='Scarlett 18i20 Gen3 Output'"
load-module module-alsa-source device=hw:Scarlett18i20USB source_name=scarlett_in \
    source_properties="device.description='Scarlett 18i20 Gen3 Input'"
set-default-sink   scarlett_out
set-default-source scarlett_in
PA
log "PulseAudio default.pa updated"

# ============================================================
section "8 · PipeWire configuration (Zorin 16+ uses PipeWire)"
# ============================================================

PW_CONF_DIR="/etc/pipewire/pipewire.conf.d"
mkdir -p "$PW_CONF_DIR"

cat > "$PW_CONF_DIR/10-scarlett-18i20.conf" <<'PW'
# PipeWire overrides for Focusrite Scarlett 18i20 Gen 3
# Gen 3 supports 44.1, 48, 88.2, 96, 176.4, 192 kHz
context.properties = {
    default.clock.rate          = 48000
    default.clock.allowed-rates = [ 44100 48000 88200 96000 176400 192000 ]
    default.clock.quantum       = 1024
    default.clock.min-quantum   = 32
    default.clock.max-quantum   = 2048
}
PW

cat > "$PW_CONF_DIR/11-scarlett-alsa.conf" <<'PWALSA'
# Force ALSA node for Scarlett Gen 3
# Gen 3 kernel card name is "Scarlett 18i20 USB"
monitor.alsa.rules = [
  {
    matches = [ { node.name = "~alsa_.*Scarlett.*" } ]
    actions = {
      update-props = {
        audio.format   = S32LE
        audio.rate     = 48000
        api.alsa.period-size   = 1024
        api.alsa.headroom      = 0
        session.suspend-timeout-seconds = 0
      }
    }
  }
]
PWALSA
log "PipeWire config written to $PW_CONF_DIR"

# ============================================================
section "9 · Real-time / low-latency limits"
# ============================================================

LIMITS_FILE="/etc/security/limits.d/99-audio-rt.conf"
cat > "$LIMITS_FILE" <<'LIMITS'
@audio   -  rtprio     99
@audio   -  memlock    unlimited
@audio   -  nice      -20
LIMITS
log "RT limits written to $LIMITS_FILE"

# ============================================================
section "10 · Install scarlett2 mixer CLI tool (optional)"
# ============================================================

pip3 install --break-system-packages scarlett2-midi 2>/dev/null || \
  warn "scarlett2-midi pip package not available — skipping (not critical)"

# ============================================================
section "11 · Desktop shortcut for alsa-scarlett-gui"
# ============================================================

DESKTOP_FILE="/usr/share/applications/alsa-scarlett-gui.desktop"
cat > "$DESKTOP_FILE" <<'DESK'
[Desktop Entry]
Name=Scarlett Mixer
Comment=ALSA mixer for Focusrite Scarlett interfaces
Exec=alsa-scarlett-gui
Icon=audio-card
Terminal=false
Type=Application
Categories=Audio;Mixer;
DESK
log "Desktop shortcut created"

# ============================================================
section "12 · Verify device is detected"
# ============================================================

echo ""
info "Checking for Focusrite USB device…"
if lsusb | grep -i "focusrite\|1235:"; then
  log "Focusrite Scarlett detected via lsusb:"
  lsusb | grep -i "focusrite\|1235:"
else
  warn "Focusrite device not found via lsusb — make sure it is plugged in via USB."
fi

echo ""
info "ALSA cards detected:"
aplay -l 2>/dev/null || warn "aplay not returning cards yet — try after reboot"

# ============================================================
section "Done! Post-install checklist"
# ============================================================

echo -e "
${GREEN}╔══════════════════════════════════════════════════════╗
║           Setup Complete — Action Required           ║
╠══════════════════════════════════════════════════════╣
║                                                      ║
║  1. REBOOT your system so all changes take effect.   ║
║                                                      ║
║  2. Plug in the Scarlett 18i20 via USB if not done.  ║
║                                                      ║
║  3. Launch the graphical mixer:                      ║
║       alsa-scarlett-gui                              ║
║     or find 'Scarlett Mixer' in your app menu.       ║
║                                                      ║
║  4. Set input/output routing in the mixer GUI:       ║
║       • Assign analogue inputs to mix buses          ║
║       • Set hardware outputs to your monitors/cans   ║
║                                                      ║
║  5. For guitar input: plug into Input 1 or 2 (Inst). ║
║     Enable the INST button on the front panel or in  ║
║     the GUI to switch to instrument impedance.       ║
║                                                      ║
║  6. Adjust levels with:  alsamixer -c Scarlett18i20USB   ║
║     or open PavuControl for PulseAudio routing.          ║
║                                                      ║
║  7. For low-latency recording use JACK:                  ║
║       qjackctl  (device → hw:Scarlett18i20USB, 48000 Hz) ║
║     Gen 3 also supports 96kHz for lower latency.         ║
║                                                      ║
╚══════════════════════════════════════════════════════╝${NC}
"
