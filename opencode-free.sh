#!/usr/bin/env bash
# OpenCode Free v1.5.1 (CachyOS / Linux port - AppImage ready)

set -u

VERSION="1.5.1"
PROXY_PORT="${OC_PROXY_PORT:-40000}"
PROXY_URL="http://127.0.0.1:${PROXY_PORT}"
COOLDOWN="${OC_COOLDOWN:-45}"
NO_ROTATE="${OC_NO_ROTATE:-0}"
FATAL_RE='Free usage limit reached|FreeUsageLimitError|provider\.free-limit|QuotaExceeded|Rate limit exceeded'

DEFAULT_APP="/run/media/deck/Games/winload/opencode/opencode-desktop-linux-x86_64.AppImage"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/opencode-free"
PID_FILE="${STATE_DIR}/wrapper.pid"
LOG_OUT="${STATE_DIR}/launch.log"

mkdir -p "$STATE_DIR"
: > "$LOG_OUT"

# Colors
C_RESET="\033[0m"
C_GREEN="\033[32m"
C_CYAN="\033[36m"
C_YELLOW="\033[33m"
C_RED="\033[31m"
C_GRAY="\033[90m"

APP_EXE=""
APP_PATTERN=""
WARP_CLI=""
LOG_FILE=""
USE_PROXY=0
APP_PID=""
PROXY_IP=""
WARP_ERR=""
LAST_ROT=0
ROTATIONS=0

say() {
    local msg="$1"
    local color="${2:-$C_GRAY}"
    printf "%b%s%b\n" "$color" "$msg" "$C_RESET"
    printf "[%s] %s\n" "$(date +%H:%M:%S)" "$msg" >> "$LOG_OUT" 2>/dev/null || true
}

cleanup() {
    local cur
    cur="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ "$cur" == "$$" ]]; then
        rm -f "$PID_FILE"
    fi
}

re_escape() {
    printf '%s' "$1" | sed 's/[][\.^$*+?(){}|]/\\&/g'
}

find_warp() {
    if [[ -n "${OC_WARP:-}" && -x "$OC_WARP" ]]; then
        printf "%s\n" "$OC_WARP"
        return 0
    fi
    command -v warp-cli 2>/dev/null || return 1
}

find_app() {
    if [[ -n "${OC_APP:-}" ]]; then
        if [[ -f "$OC_APP" ]]; then
            printf "%s\n" "$OC_APP"
            return 0
        elif command -v "$OC_APP" >/dev/null 2>&1; then
            command -v "$OC_APP"
            return 0
        fi
    fi
    if [[ -f "$DEFAULT_APP" ]]; then
        printf "%s\n" "$DEFAULT_APP"
        return 0
    fi
    local name
    for name in opencode OpenCode opencode-desktop; do
        if command -v "$name" >/dev/null 2>&1; then
            command -v "$name"
            return 0
        fi
    done
    local c
    for c in \
        "$HOME/.local/bin/opencode" \
        "$HOME/.opencode/bin/opencode" \
        "/usr/bin/opencode" \
        "/opt/opencode/opencode" \
        "/opt/OpenCode/OpenCode"; do
        if [[ -f "$c" ]]; then
            printf "%s\n" "$c"
            return 0
        fi
    done
    return 1
}

find_log() {
    if [[ -n "${OC_LOG:-}" ]]; then
        printf "%s\n" "$OC_LOG"
        return 0
    fi
    local data_dir="${XDG_DATA_HOME:-$HOME/.local/share}"
    local cands=(
        "$data_dir/opencode/log/opencode.log"
        "$HOME/.config/opencode/log/opencode.log"
        "$HOME/.opencode/log/opencode.log"
    )
    local c
    for c in "${cands[@]}"; do
        if [[ -f "$c" ]]; then
            printf "%s\n" "$c"
            return 0
        fi
    done
    printf "%s\n" "${cands[0]}"
}

app_is_running() {
    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        return 0
    fi
    if [[ -n "$APP_PATTERN" ]] && pgrep -f -- "$APP_PATTERN" >/dev/null 2>&1; then
        return 0
    fi
    pgrep -f -- 'opencode-cli serve --service' >/dev/null 2>&1
}

stop_app() {
    local sig="${1:-TERM}"
    local i

    if [[ -n "$APP_PID" ]] && kill -0 "$APP_PID" 2>/dev/null; then
        kill "-$sig" "$APP_PID" 2>/dev/null || true
    fi
    if [[ -n "$APP_PATTERN" ]]; then
        pkill "-$sig" -f -- "$APP_PATTERN" 2>/dev/null || true
    fi
    pkill "-$sig" -f -- 'opencode-cli serve --service' 2>/dev/null || true

    if [[ "$sig" == "TERM" ]]; then
        for i in $(seq 1 20); do
            if ! app_is_running; then
                return 0
            fi
            sleep 0.2
        done

        # Still alive after a short grace period - force kill.
        if [[ -n "$APP_PID" ]]; then
            kill -KILL "$APP_PID" 2>/dev/null || true
        fi
        if [[ -n "$APP_PATTERN" ]]; then
            pkill -KILL -f -- "$APP_PATTERN" 2>/dev/null || true
        fi
        pkill -KILL -f -- 'opencode-cli serve --service' 2>/dev/null || true
        sleep 0.3
    fi
}

proxy_trace() {
    command -v curl >/dev/null 2>&1 || return 1
    curl -fsS --max-time 8 --proxy "$PROXY_URL" "https://www.cloudflare.com/cdn-cgi/trace" 2>/dev/null
}

test_proxy() {
    local trace
    trace="$(proxy_trace)" || return 1
    [[ "$trace" == *"warp=on"* ]]
}

get_proxy_ip() {
    local trace
    trace="$(proxy_trace)" || return 1
    printf '%s\n' "$trace" | sed -n 's/^ip=//p' | head -n1
}

invoke_warp() {
    local out
    if ! out="$(timeout 40 "$WARP_CLI" "$@" 2>&1)"; then
        WARP_ERR="$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"
        return 1
    fi
    return 0
}

wait_for_proxy() {
    local i
    for i in $(seq 1 25); do
        if test_proxy; then
            return 0
        fi
        sleep 1
    done
    return 1
}

rotate_warp() {
    local old_ip new_ip try

    old_ip="$(get_proxy_ip 2>/dev/null || true)"
    PROXY_IP=""
    WARP_ERR=""

    for try in 1 2 3; do
        invoke_warp mode proxy || true
        invoke_warp proxy port "$PROXY_PORT" || true
        invoke_warp disconnect || true
        sleep 1
        invoke_warp --accept-tos registration delete || true
        sleep 1
        invoke_warp --accept-tos registration new || true
        sleep 1
        invoke_warp connect || true

        if ! wait_for_proxy; then
            continue
        fi
        new_ip="$(get_proxy_ip 2>/dev/null || true)"
        if [[ -z "$new_ip" ]]; then
            continue
        fi
        # If the exit IP did not change yet, force another registration (last try accepts it).
        if [[ -n "$old_ip" && "$new_ip" == "$old_ip" && "$try" -lt 3 ]]; then
            continue
        fi

        PROXY_IP="$new_ip"
        return 0
    done
    return 1
}

start_app() {
    if [[ "$USE_PROXY" -eq 1 ]]; then
        HTTP_PROXY="$PROXY_URL" \
        HTTPS_PROXY="$PROXY_URL" \
        ALL_PROXY="$PROXY_URL" \
        NO_PROXY="localhost,127.0.0.1,::1" \
        http_proxy="$PROXY_URL" \
        https_proxy="$PROXY_URL" \
        all_proxy="$PROXY_URL" \
        no_proxy="localhost,127.0.0.1,::1" \
        "$APP_EXE" &
    else
        env -u HTTP_PROXY -u HTTPS_PROXY -u ALL_PROXY -u NO_PROXY \
            -u http_proxy -u https_proxy -u all_proxy -u no_proxy \
            "$APP_EXE" &
    fi
    APP_PID=$!
}

get_log_offset() {
    if [[ -f "$LOG_FILE" ]]; then
        stat -c %s -- "$LOG_FILE" 2>/dev/null || printf "0\n"
    else
        printf "0\n"
    fi
}

on_signal() {
    say "  [stop] stopping opencode-free" "$C_GRAY"
    stop_app
    exit 0
}

trap cleanup EXIT
trap on_signal INT TERM HUP

say "opencode-free ${VERSION}" "$C_GREEN"
say "  keeps the free tier alive by moving the egress IP" "$C_GRAY"
say "  state dir: ${STATE_DIR}" "$C_GRAY"

# Replace any previous wrapper instance. Only signal it if the PID really
# belongs to this script, to avoid killing an unrelated recycled PID.
if [[ -f "$PID_FILE" ]]; then
    old_pid="$(cat "$PID_FILE" 2>/dev/null || true)"
    if [[ "$old_pid" =~ ^[0-9]+$ && "$old_pid" != "$$" ]] && kill -0 "$old_pid" 2>/dev/null; then
        old_cmd="$(tr '\0' ' ' < "/proc/$old_pid/cmdline" 2>/dev/null || true)"
        if [[ "$old_cmd" == *"$(basename "$0")"* ]]; then
            kill -TERM "$old_pid" 2>/dev/null || true
            for _ in $(seq 1 25); do
                kill -0 "$old_pid" 2>/dev/null || break
                sleep 0.2
            done
            kill -KILL "$old_pid" 2>/dev/null || true
        fi
    fi
fi
printf "%s\n" "$$" > "$PID_FILE"

APP_EXE="$(find_app || true)"
WARP_CLI="$(find_warp || true)"
LOG_FILE="$(find_log)"

if [[ -z "$APP_EXE" ]]; then
    say "  [err] OpenCode not found." "$C_RED"
    say "        Expected: ${DEFAULT_APP}" "$C_GRAY"
    say "        Override: env OC_APP=/full/path/to/opencode ~/opencode-free.sh" "$C_GRAY"
    exit 1
fi

chmod +x "$APP_EXE" 2>/dev/null || true
APP_PATTERN="$(re_escape "$APP_EXE")"

say "  app : ${APP_EXE}" "$C_GRAY"
say "  log : ${LOG_FILE}" "$C_GRAY"

# Clean up any instance started before this wrapper.
stop_app

if [[ -z "$WARP_CLI" ]]; then
    say "  [warp] not installed - running direct, no rotation" "$C_YELLOW"
    say "        install cloudflare-warp-bin from AUR" "$C_GRAY"
elif [[ "$NO_ROTATE" == "1" ]]; then
    say "  [warp] rotation disabled by OC_NO_ROTATE" "$C_YELLOW"
else
    say "  [warp] rotating egress..." "$C_CYAN"
    if rotate_warp; then
        USE_PROXY=1
        say "  [warp] exit ${PROXY_IP}" "$C_CYAN"
    else
        say "  [warp] rotation failed - running direct${WARP_ERR:+ (${WARP_ERR})}" "$C_YELLOW"
    fi
fi

LAST_ROT="$(date +%s)"

while true; do
    OFFSET="$(get_log_offset)"

    start_app
    sleep 1
    if ! app_is_running; then
        say "  [err] failed to launch app" "$C_RED"
        exit 1
    fi
    say "  [ok] opencode started, pid ${APP_PID}" "$C_GREEN"

    while true; do
        sleep 2
        if ! app_is_running; then
            say "  [exit] app closed" "$C_GRAY"
            exit 0
        fi

        if [[ ! -f "$LOG_FILE" ]]; then
            continue
        fi

        SIZE="$(get_log_offset)"
        if (( SIZE < OFFSET )); then
            OFFSET=0
        fi
        if (( SIZE == OFFSET )); then
            continue
        fi

        CHUNK="$(tail -c +$((OFFSET + 1)) "$LOG_FILE" 2>/dev/null || true)"
        OFFSET="$SIZE"

        if [[ -z "$CHUNK" ]]; then
            continue
        fi
        if ! printf "%s" "$CHUNK" | grep -Eq "$FATAL_RE"; then
            continue
        fi

        if [[ "$NO_ROTATE" == "1" ]]; then
            say "  [limit] free quota hit (rotation disabled by OC_NO_ROTATE)" "$C_YELLOW"
            continue
        fi
        if [[ -z "$WARP_CLI" ]]; then
            say "  [limit] free quota hit (warp-cli not installed; cannot rotate)" "$C_YELLOW"
            continue
        fi

        NOW="$(date +%s)"
        if (( NOW - LAST_ROT < COOLDOWN )); then
            WAIT=$(( COOLDOWN - (NOW - LAST_ROT) ))
            say "  [limit] free quota hit again; waiting ${WAIT}s for cooldown" "$C_YELLOW"
            sleep "$WAIT"
            if ! app_is_running; then
                say "  [exit] app closed" "$C_GRAY"
                exit 0
            fi
        fi

        say "  [limit] free quota hit" "$C_YELLOW"
        stop_app

        DONE=0
        for try in 1 2; do
            say "  [warp] rotating (try ${try})" "$C_CYAN"
            if rotate_warp; then
                DONE=1
                break
            fi
            sleep 2
        done

        LAST_ROT="$(date +%s)"
        if [[ "$DONE" -eq 1 ]]; then
            USE_PROXY=1
            ROTATIONS=$((ROTATIONS + 1))
            say "  [warp] exit ${PROXY_IP}" "$C_CYAN"
            say "  [rot] count ${ROTATIONS}" "$C_CYAN"
        else
            USE_PROXY=0
            say "  [warp] rotation failed - starting direct${WARP_ERR:+ (${WARP_ERR})}" "$C_RED"
        fi
        sleep 1
        break
    done
done
