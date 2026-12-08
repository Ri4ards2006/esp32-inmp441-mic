#!/usr/bin/env bash
# ==============================================================================
# Edge Impulse Connection Helper for ESP32 + INMP441 Microphone
# ==============================================================================
# Usage:
#   ./scripts/edge-impulse-connect.sh [--daemon | --forwarder] [--clean] [--api-key <KEY>]
# ==============================================================================

set -euo pipefail

# Project metadata
DEFAULT_PROJECT_ID="1113935"
DEFAULT_PROJECT_NAME="Ri4iboy-project-1"
DEFAULT_BAUD="115200"
DEFAULT_SENSOR_NAME="microphone"
DEFAULT_FREQ="3840"

# Colors for terminal output
BOLD="\033[1m"
GREEN="\033[0;32m"
YELLOW="\033[1;33m"
CYAN="\033[0;36m"
RED="\033[0;31m"
RESET="\033[0m"

usage() {
    cat <<EOF
Usage: $0 [--daemon | --forwarder] [--clean] [--api-key <KEY>] [extra args...]

Options:
  --forwarder   Launch edge-impulse-data-forwarder (default)
  --daemon      Launch edge-impulse-daemon
  -h, --help    Show this help message and exit
EOF
}

# Parse CLI flags before probing hardware/binaries so --help works offline
MODE="forwarder"
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --daemon)
            MODE="daemon"
            shift
            ;;
        --forwarder)
            MODE="forwarder"
            shift
            ;;
        *)
            EXTRA_ARGS+=("$1")
            shift
            ;;
    esac
done

echo -e "${BOLD}${CYAN}======================================================${RESET}"
echo -e "${BOLD}${CYAN}   ESP32 <-> Edge Impulse Cloud Connection Bridge     ${RESET}"
echo -e "${BOLD}${CYAN}======================================================${RESET}"
echo -e "Target Project : ${GREEN}${DEFAULT_PROJECT_NAME}${RESET} (ID: ${DEFAULT_PROJECT_ID})"
echo -e "Default Sensor : ${GREEN}${DEFAULT_SENSOR_NAME}${RESET} @ ${DEFAULT_FREQ} Hz"
echo ""

# Determine runner (host vs flatpak sandbox)
RUNNER=()
if command -v flatpak-spawn >/dev/null 2>&1; then
    RUNNER=(flatpak-spawn --host)
fi

# Locate CLI binaries (prefer PATH, fall back to ~/.npm-global/bin)
CLI_DIR="$HOME/.npm-global/bin"
resolve_cli() {
    local name="$1"
    if command -v "$name" >/dev/null 2>&1; then
        command -v "$name"
    elif [ -x "$CLI_DIR/$name" ]; then
        printf '%s\n' "$CLI_DIR/$name"
    else
        return 1
    fi
}

if ! DAEMON_BIN="$(resolve_cli edge-impulse-daemon)" || ! FORWARDER_BIN="$(resolve_cli edge-impulse-data-forwarder)"; then
    echo -e "${RED}[ERROR] Edge Impulse CLI binaries not found in PATH or $CLI_DIR.${RESET}" >&2
    echo "Please run: npm install -g edge-impulse-cli" >&2
    exit 1
fi

# Detect serial port
DETECTED_PORTS=()
if [ ${#RUNNER[@]} -gt 0 ]; then
    mapfile -t DETECTED_PORTS < <("${RUNNER[@]}" sh -c 'for p in /dev/ttyUSB* /dev/ttyACM*; do [ -e "$p" ] && printf "%s\n" "$p"; done' 2>/dev/null || true)
else
    shopt -s nullglob
    DETECTED_PORTS=(/dev/ttyUSB* /dev/ttyACM*)
    shopt -u nullglob
fi

if [ ${#DETECTED_PORTS[@]} -eq 0 ]; then
    echo -e "${RED}[ERROR] No serial devices found (/dev/ttyUSB* or /dev/ttyACM*).${RESET}" >&2
    echo "Please ensure your ESP32-WROOM-32D is plugged into a USB port." >&2
    exit 1
fi

PORT="${DETECTED_PORTS[0]}"
echo -e "${GREEN}[OK] Detected serial port: ${BOLD}${PORT}${RESET}"

# Verify permissions
if ! ${RUNNER[@]+"${RUNNER[@]}"} test -r "$PORT" || ! ${RUNNER[@]+"${RUNNER[@]}"} test -w "$PORT"; then
    echo -e "${YELLOW}[WARNING] Insufficient permissions on ${PORT}.${RESET}" >&2
    echo "Run: sudo usermod -aG dialout \$USER (Debian/Ubuntu) or sudo usermod -aG uucp \$USER (Arch), then log back in." >&2
fi

if [ "$MODE" = "daemon" ]; then
    echo -e "${CYAN}Launching Edge Impulse Daemon...${RESET}"
    echo "Note: edge-impulse-daemon connects to boards running AT-command firmware."
    exec ${RUNNER[@]+"${RUNNER[@]}"} "$DAEMON_BIN" --baud-rate "$DEFAULT_BAUD" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
else
    echo -e "${CYAN}Launching Edge Impulse Data Forwarder...${RESET}"
    echo "Streaming serial sensor data to project ${DEFAULT_PROJECT_NAME}..."
    exec ${RUNNER[@]+"${RUNNER[@]}"} "$FORWARDER_BIN" \
        --baud-rate "$DEFAULT_BAUD" \
        --frequency "$DEFAULT_FREQ" \
        ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}
fi

