#!/usr/bin/env bash
# OpsBench installer. One-shot, idempotent, safe to re-run.
# Works on macOS, Linux, and Windows via Git Bash or WSL2.
#
# Walkthrough:
#   1. Detects the container runtime; if none is present, installs Rancher
#      Desktop (preferred: free, open source) or a Docker Desktop fallback,
#      and bootstraps Homebrew on macOS if that's also missing. On Linux, setting one up asks for the
#      computer password once, up front, with the reason (get_admin_rights_linux).
#   2. Checks prerequisites: Docker Compose v2, curl, port, disk, RAM.
#   2b. Finds an older OpsBench (its app container through Docker labels, its folder, its data
#      volume) and offers: 1 upgrade and keep everything (the default), 2 clean up and install fresh
#      keeping the progress, 3 remove everything and start over. Before any clean-up it saves a copy
#      of the progress in <install folder>/backups/ (with the old app stopped). The old app is only
#      removed once the new one is downloaded (step 7); if the installer stops before that, the old
#      app is started again. The learner's own port and names in the old .env are kept. The
#      uninstall keeps the backups folder unless the learner also chooses to delete it.
#   3. Asks for the GitHub pull token (the learner reads "access code") and logs into ghcr.io
#      (step 5 keeps it in .env, for the app).
#   4. Downloads compose.yaml and .env.example into ~/opsbench/ (an older install in ~/devops-labs
#      that is upgraded stays there).
#   5. Asks for your license key, writes .env, picks the port (80 if it can be used).
#   6. Chooses the address: http://opsbench.localhost (with :<port> unless the port is 80). Names
#      ending in .localhost reach this computer by themselves, so nothing is added to the hosts file
#      and no computer password is asked. An older install that has the hosts-file name
#      (OLD_HOSTS_NAME below) keeps answering at it; its launcher moves to opsbench.localhost.
#   7. Pulls the app's image and starts it. The app prepares the lab images itself, in the background
#      (since v0.13.0); lab images already on this computer (an upgrade) are refreshed here, so the
#      new app never runs old labs. The app signs in with the access code, which is kept in .env and
#      handed to it by compose.yaml. Every lab image is pulled up front instead when the app could not
#      sign in for them (no access code in .env, and the engine keeps its sign-in in a credential
#      store) or with DEVOPS_LABS_PRELOAD_LABS=1 below.
#   8. Confirms /api/license shows kind=licensed.
#   9. Installs the OpsBench launcher (macOS: ~/Applications/OpsBench.app, Linux: an applications
#      menu entry) and turns on "start at login" for the container runtime where that is safe.
#
# Re-run any time to tweak anything. Values already set in .env survive, the port included.
#
# Remove OpsBench (the launcher, the login item this installer turned on, and the hosts-file name an
# older version added; removing that one may ask for the computer password):
#   bash install.sh --uninstall
#   curl -fsSL .../install.sh | bash -s -- --uninstall
#
# Non-interactive install (CI, automation):
#   DEVOPS_LABS_RUNTIME=rancher|docker|skip  pick without prompting.
#     skip = fail if no runtime (don't install one).
#   DEVOPS_LABS_AUTO_INSTALL=1  accept all "install this?" prompts as yes. With an older install
#     found, it takes choice 1 (upgrade and keep everything); nothing is ever deleted unattended.
#   DEVOPS_LABS_PRELOAD_LABS=1  also pull every lab image during the install (support, or a slow line
#     you want done in one go). Without it the app is pulled, plus the lab images that are already
#     here (an upgrade); the app fetches the rest itself.
#
# What the learner sees is kept short and plain (no tool names): the details of every step, the raw
# output of the engine included, go to the install log (install.log in the install folder).
#
# Paths you can point somewhere else (used by the tests, which never touch the real ones):
#   DEVOPS_LABS_HOME                 install folder (default ~/opsbench; an existing ~/devops-labs
#                                    install is found and kept there when it is upgraded)
#   DEVOPS_LABS_HOSTS_FILE           hosts file (default /etc/hosts), read to find an older install's
#                                    name and edited only by --uninstall. A file named here is only
#                                    edited when you can already write to it: sudo is used for
#                                    /etc/hosts and nothing else, so this can never point the
#                                    administrator step at another system file.
#   DEVOPS_LABS_APPS_DIR             where the launcher goes (default ~/Applications on macOS,
#                                    ~/.local/share/applications on Linux)
#   DEVOPS_LABS_LAUNCH_AGENTS_DIR    macOS login items (default ~/Library/LaunchAgents)
#   DEVOPS_LABS_DOCKER_SETTINGS      Docker Desktop settings file, only ever read
#   DEVOPS_LABS_RAW                  where compose.yaml and the icons are downloaded from
set -euo pipefail

# The name older versions of this installer added to the hosts file, in the line
# "127.0.0.1 opsbench.teach # OpsBench".
# New installs no longer add it: plain http://opsbench.teach shows "Not Secure" in browsers, and it
# needed the computer password. It returns with a certificate in the packaged installer (issue #50).
# It is kept here so an upgrade keeps answering at it where the line exists (never removed on
# upgrade), and so --uninstall removes the line.
OLD_HOSTS_NAME="opsbench.teach"
# Every hosts line this installer writes ends with this marker; it is how the line is found again.
HOSTS_MARKER="# OpsBench"

# Internal names stay as they were (design section 7): the Docker project, the data volume that
# holds progress and licence state, the image names and the lab label. The progress is found by the
# volume's name, whatever folder an install was made from.
COMPOSE_PROJECT="devops-labs"
DATA_VOLUME="devops-labs_data"
IMAGE_PREFIX="ghcr.io/limanalhassan/devops-labs-"
LAB_LABEL="devops-labs.lab"
# The app stamps every lab container and lab network it starts with its own install id (kept in
# install.json in the data volume). A clean-up removes lab containers by that id only, so another
# OpsBench on the same computer (a second copy, a development copy) keeps its labs.
INSTALL_LABEL="devops-labs.install"
# New installs go to ~/opsbench. Installs made by older versions live in ~/devops-labs; an upgrade
# leaves them there.
NEW_DEFAULT_DIR="$HOME/opsbench"
LEGACY_DIR="$HOME/devops-labs"
HOME_OVERRIDE="${DEVOPS_LABS_HOME:-}"
if [ -n "$HOME_OVERRIDE" ]; then
    INSTALL_DIR="$HOME_OVERRIDE"
elif [ -f "$NEW_DEFAULT_DIR/compose.yaml" ] || [ -f "$NEW_DEFAULT_DIR/.env" ]; then
    INSTALL_DIR="$NEW_DEFAULT_DIR"
elif [ -f "$LEGACY_DIR/compose.yaml" ] || [ -f "$LEGACY_DIR/.env" ]; then
    INSTALL_DIR="$LEGACY_DIR"
else
    INSTALL_DIR="$NEW_DEFAULT_DIR"
fi
RAW="${DEVOPS_LABS_RAW:-https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main}"
SYSTEM_HOSTS_FILE="/etc/hosts"
HOSTS_FILE="${DEVOPS_LABS_HOSTS_FILE:-$SYSTEM_HOSTS_FILE}"
APPS_DIR_OVERRIDE="${DEVOPS_LABS_APPS_DIR:-}"
LAUNCH_AGENTS_DIR="${DEVOPS_LABS_LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
DOCKER_SETTINGS_OVERRIDE="${DEVOPS_LABS_DOCKER_SETTINGS:-}"
# Read here, before .env is loaded, so a line in .env can never turn the installer into a no-op.
SOURCE_ONLY="${DEVOPS_LABS_SOURCE_ONLY:-0}"
GHCR_USER="limanalhassan"
# Where every message sends people for help, keys and renewals.
SUPPORT="support@opsbench.fun"
MIN_DISK_GB=10
MIN_RAM_GB=8
# Port order for a NEW install: 80 (the address needs no port) if it really works, else 8224, else
# the next free port after it. An existing install keeps the port already in its .env.
FALLBACK_PORT=8224
# The address OpsBench opens at: http://opsbench.localhost, with :<port> unless the port is 80.
# Names ending in .localhost reach this computer by themselves (no network, no hosts file) in Chrome,
# Edge and Firefox. Safari and the other browsers built on Apple's WebKit refuse them, so on a Mac
# OpsBench always opens in Google Chrome when it is installed, else Microsoft Edge (mac_browser_app
# below). Only a Mac with neither, whose default browser is a WebKit one, opens
# http://localhost:<port> instead (browser_url below). The installer's own checks always use
# localhost, never this name.
DEFAULT_PUBLIC_HOST=opsbench.localhost
# The file in the install folder that records what this installer turned on, so the uninstaller
# undoes exactly that and nothing else.
STATE_FILE_NAME=".opsbench-installed"
# Filled in as the install goes; used by the final message.
RUNTIME_KIND=""
PORT_PLAN="keep"
PORT_REASON=""
NAME_REASON=""
LOGIN_REPORT=""
FINAL_URL=""
LAUNCHER_HOW=""
LICENSE_NOTE=""
# What to do in the browser when OpsBench uses accounts (logging in, moving the account): one line
# for the final message, set from the kind /api/license answers.
ACCOUNT_NOTE=""
# 1 when the install has no licence key yet: start_stack asks for one only if the app wants it.
NEED_KEY=0
# Rancher Desktop's first boot provisions a VM and starts dockerd. That's slow:
# plan for 6 minutes before giving up. Docker Desktop first boot is ~60-90s.
RANCHER_BOOT_SECONDS=360
DOCKER_BOOT_SECONDS=90

# Drop any inherited DEVOPS_LABS_* env vars from the caller's shell. Docker
# compose checks the shell environment BEFORE the .env file, so a stale
# `DEVOPS_LABS_LICENSE_KEY=` (empty but set) from a prior shell session, a
# sourced .env, or some editor plugin would silently override the real key
# the user is about to paste. Unsetting here forces .env to be the single
# source of truth. DEVOPS_LABS_HOME was already captured into INSTALL_DIR
# above, so it's safe to clear.
unset DEVOPS_LABS_LICENSE_KEY DEVOPS_LABS_PORT DEVOPS_LABS_HOME DEVOPS_LABS_VERSION \
    DEVOPS_LABS_PUBLIC_HOST DEVOPS_LABS_ALLOWED_HOSTS
# The computer id is read from the computer itself (export_machine_id), never taken from the shell.
unset OPSBENCH_MACHINE_ID
# A project name or compose file left in the shell would win over compose.yaml's own
# `name: devops-labs`, and the app would start with a new, empty data volume next to the one that
# holds the progress.
unset COMPOSE_PROJECT_NAME COMPOSE_FILE

# If a pre-filled .env exists in the install dir, pick up every value from it
# so a low-friction customer can edit two blanks and run the installer unattended.
# Shell env still wins (letting a scripted install override).
#
# We parse the file line by line instead of `source`-ing it, for two reasons:
#   - a stray `$DEV_LICENSE` in the file would be expanded (and fatal under
#     `set -u`), silently killing the installer.
#   - unquoted shell metachars (`;`, backticks) in a value would execute.
# Here the value is always read as a literal string.
# The names it set are kept in LOADED_ENV_KEYS, so a switch to another install folder can drop them.
LOADED_ENV_KEYS=""
load_env_file() {
    local file="$1" line key value
    while IFS= read -r line || [ -n "$line" ]; do
        # Skip blanks and comments.
        case "$line" in
            ''|'#'*) continue ;;
        esac
        # Must look like KEY=... with an upper-case/underscore key.
        case "$line" in
            [A-Z_]*=*) ;;
            *) continue ;;
        esac
        key="${line%%=*}"
        value="${line#*=}"
        # A key that is not a plain variable name (a stray space or dash) is skipped, not fatal.
        case "$key" in
            *[!A-Za-z0-9_]*) continue ;;
        esac
        # Strip one layer of surrounding single or double quotes if present.
        case "$value" in
            \"*\") value="${value#\"}"; value="${value%\"}" ;;
            \'*\') value="${value#\'}"; value="${value%\'}" ;;
        esac
        # Shell env wins: don't clobber a value already set in the environment.
        set +u
        if [ -z "${!key}" ]; then
            export "$key=$value"
            LOADED_ENV_KEYS="$LOADED_ENV_KEYS $key"
        fi
        set -u
    done < "$file"
}

if [ -f "$INSTALL_DIR/.env" ]; then
    load_env_file "$INSTALL_DIR/.env"
fi

# Every message is also written to a log the learner can send (the installer's own messages only,
# never what is typed at a question, so the licence key and the pull token are not in it). It starts
# in the temporary folder and moves to $INSTALL_DIR/install.log once that folder exists.
INSTALL_LOG=""
log_line() {
    [ -n "$INSTALL_LOG" ] || return 0
    printf '%s %s\n' "$(date '+%H:%M:%S')" "$*" >> "$INSTALL_LOG" 2>/dev/null || true
}
say()  { busy_end; log_line "==> $*"; printf '\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { busy_end; log_line "    ok $*"; printf '    \033[1;32m✓\033[0m %s\n' "$*"; }
warn() { busy_end; log_line "    !  $*"; printf '    \033[1;33m!\033[0m %s\n' "$*" >&2; }
fail() { busy_end; log_line "!!  $*"; printf '\033[1;31m!!  %s\033[0m\n' "$*" >&2; exit 1; }
# For the log only: the details a learner does not need on screen (versions, paths, ports, tool
# names), kept for support.
note() { log_line "    $*"; }

# ---- the computer id ---------------------------------------------------------------------------
# The id an OpsBench account is tied to (docs/ACCOUNTS_DESIGN.md 3.4). The same recipe in install.sh,
# install.ps1 and the OpsBench app: the computer's own id, trimmed of spaces and line ends, then
# SHA-256 of the UTF-8 text "opsbench:" + id, as 64 lower case hex. The raw id never leaves the
# computer. Read on every start, never saved (not in .env, not in the data folder).
#   macOS: IOPlatformUUID from `ioreg -rd1 -c IOPlatformExpertDevice`, exactly as printed.
#   Linux: /etc/machine-id, else /var/lib/dbus/machine-id.
# Prints the id, or nothing (and returns 1) when it cannot be read. This function is copied into the
# launcher as it is (write_launcher_script), so it uses nothing else from this file.
opsbench_machine_id() {
    local raw="" id="" f
    case "$(uname -s)" in
        Darwin)
            raw=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | awk -F'"' '$2 == "IOPlatformUUID" { print $4; exit }')
            ;;
        Linux)
            for f in /etc/machine-id /var/lib/dbus/machine-id; do
                if [ -r "$f" ]; then
                    raw=$(cat "$f" 2>/dev/null)
                    raw="${raw#"${raw%%[![:space:]]*}"}"
                    [ -n "$raw" ] && break
                fi
            done
            ;;
    esac
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    [ -n "$raw" ] || return 1
    if command -v shasum >/dev/null 2>&1; then
        id=$(printf 'opsbench:%s' "$raw" | shasum -a 256 2>/dev/null | cut -d' ' -f1)
    elif command -v sha256sum >/dev/null 2>&1; then
        id=$(printf 'opsbench:%s' "$raw" | sha256sum 2>/dev/null | cut -d' ' -f1)
    fi
    case "$id" in
        *[!0-9a-f]*|'') return 1 ;;
    esac
    [ "${#id}" -eq 64 ] || return 1
    printf '%s\n' "$id"
}

# Put the computer id in the environment, where every `docker compose` this installer runs reads it
# (compose.yaml hands OPSBENCH_MACHINE_ID to the app). Never written to .env.
export_machine_id() {
    local id
    if id=$(opsbench_machine_id); then
        export OPSBENCH_MACHINE_ID="$id"
        note "Computer id read (it is passed to OpsBench on every start, never saved)."
    else
        unset OPSBENCH_MACHINE_ID
        warn "This computer's id could not be read, so OpsBench starts without it (logging in to an OpsBench account will not work until it can be read)."
    fi
}

# The licence key and the access code, as far as the installer knows them: the values in .env, the
# ones carried over from an older install, and the access code typed at the question (PASTED_TOKEN).
# Values shorter than 4 characters are left out (hiding them would blank ordinary text).
PASTED_TOKEN=""
# The access code docker login accepted in this run; write_env saves it in .env (issue #92).
ACCEPTED_TOKEN=""
known_secrets() {
    local s
    for s in "$PASTED_TOKEN" "${GHCR_TOKEN:-}" "${DEVOPS_LABS_LICENSE_KEY:-}" "${CARRY_TOKEN:-}" "${CARRY_KEY:-}" \
        "$(env_get GHCR_TOKEN 2>/dev/null || true)" "$(env_get DEVOPS_LABS_LICENSE_KEY 2>/dev/null || true)"; do
        [ "${#s}" -ge 4 ] && printf '%s\n' "$s"
    done
    return 0
}

# Copies stdin to the install log with every known secret replaced by [hidden]. The engine can repeat
# a line of .env in an error message (a line it cannot read, for example), and the app's own log is
# copied in when it does not start; the log must stay safe to send to support.
log_stream() {
    local line s secrets
    secrets=$(known_secrets)
    while IFS= read -r line || [ -n "$line" ]; do
        if [ -n "$secrets" ]; then
            while IFS= read -r s; do
                [ -n "$s" ] && line="${line//"$s"/[hidden]}"
            done <<EOF
$secrets
EOF
        fi
        printf '%s\n' "$line"
    done >> "$INSTALL_LOG" 2>/dev/null
    return 0
}

# Run a command with all its output in the install log (never on screen), the licence key and the
# access code blanked out should the engine repeat them. Used for the engine's own output, which
# names images and counts megabytes. Returns the command's own exit code.
to_log() {
    local rc=0
    if [ -n "$INSTALL_LOG" ]; then
        log_line "    \$ $*"
        "$@" 2>&1 | log_stream || rc="${PIPESTATUS[0]}"
    else
        "$@" > /dev/null 2>&1 || rc=$?
    fi
    return "$rc"
}

# One plain line with a small spinner while a long step runs (on a terminal; elsewhere the line is
# printed once). busy_end finishes the line with a tick, or with nothing when a message interrupts it.
BUSY_PID=""
BUSY_TEXT=""
busy_start() {
    busy_end
    BUSY_TEXT="$1"
    log_line "==> $1"
    if [ -t 1 ]; then
        printf '\033[1;36m==> %s\033[0m ' "$1"
        (
            trap 'exit 0' TERM
            # $$ is the installer itself: the spinner ends with it, however it ended.
            while kill -0 "$$" 2>/dev/null; do
                for c in '|' '/' '-' "\\"; do
                    printf '%s\b' "$c" 2>/dev/null || exit 0
                    sleep 0.2
                done
            done
        ) &
        BUSY_PID=$!
    else
        printf '\033[1;36m==> %s\033[0m\n' "$1"
    fi
}
busy_end() {
    local mark="${1:-}"
    [ -n "$BUSY_TEXT" ] || return 0
    if [ -n "$BUSY_PID" ]; then
        kill "$BUSY_PID" 2>/dev/null || true
        wait "$BUSY_PID" 2>/dev/null || true
        BUSY_PID=""
        if [ -n "$mark" ]; then
            printf ' \b\033[1;32m%s\033[0m\n' "$mark"
        else
            printf ' \n'
        fi
    elif [ -n "$mark" ]; then
        printf '    \033[1;32m%s\033[0m\n' "$mark"
    fi
    BUSY_TEXT=""
}

start_install_log() {
    local dir="${TMPDIR:-/tmp}"
    INSTALL_LOG="${dir%/}/opsbench-install-$(date '+%Y%m%d-%H%M%S').log"
    # The file must be new and ours (mode 600). noclobber refuses a name that already exists, so a
    # file or a link someone else put under that name in a shared /tmp is never written through.
    if ! ( umask 077; set -C; : > "$INSTALL_LOG" ) 2>/dev/null; then
        INSTALL_LOG="${INSTALL_LOG%.log}-$$.log"
        if ! ( umask 077; set -C; : > "$INSTALL_LOG" ) 2>/dev/null; then INSTALL_LOG=""; fi
    fi
    log_line "OpsBench installer, bash $BASH_VERSION on $(uname -sr 2>/dev/null || echo unknown)"
    trap 'on_install_exit $?' EXIT
}

# Whatever stopped the installer (a fail message, or a command that failed under set -e without
# one), the learner is told where the log is and where to get help.
on_install_exit() {
    local code="$1"
    busy_end
    # A clean reinstall stopped the old app for the safety copy and stopped before the new one was
    # downloaded: put its settings back and start it again, so OpsBench is not left stopped and its
    # launcher still works (OPSB-63).
    [ "$CLEAN_UP_PENDING" = 1 ] && restore_old_settings
    if [ -n "$STOPPED_FOR_COPY" ]; then
        start_old_app
        if [ "$OLD_APP_BACK" = yes ]; then
            printf '\n    Your old OpsBench is running again, with your progress. You can keep using it and run the installer again later.\n' >&2
        else
            printf '\n    Your old OpsBench could not be started again. Open it with the OpsBench launcher, or run the installer again.\n' >&2
        fi
    fi
    [ "$code" = 0 ] && return 0
    log_line "stopped with exit code $code"
    [ -n "$INSTALL_LOG" ] || return 0
    printf '\n    The installer stopped before the end (exit code %s).\n' "$code" >&2
    printf '    What happened is written in this file: %s\n' "$INSTALL_LOG" >&2
    printf '    Need help? Email %s and attach that file (it holds no licence key or access code).\n' "$SUPPORT" >&2
}

# Once the install folder exists, the log lives there (install.log; an earlier run's is kept as
# install.log.previous). A link in its place is never written through: the log then stays where it is.
move_install_log() {
    local target="$INSTALL_DIR/install.log"
    if [ -z "$INSTALL_LOG" ] || [ "$INSTALL_LOG" = "$target" ] || [ ! -d "$INSTALL_DIR" ]; then return 0; fi
    if [ -L "$target" ] || [ -L "$target.previous" ]; then return 0; fi
    if [ -f "$target" ]; then mv -f "$target" "$target.previous" 2>/dev/null || true; fi
    if ( umask 077; cat "$INSTALL_LOG" > "$target" ) 2>/dev/null; then
        rm -f "$INSTALL_LOG"
        INSTALL_LOG="$target"
    fi
    return 0
}

# True if we can prompt the user interactively. Covers two cases:
#   1. Script was `bash install.sh`, stdin is a terminal.
#   2. Script was `curl ... | bash`, stdin is the pipe, but /dev/tty is
#      still open on the user's terminal. Reading from /dev/tty bypasses
#      the pipe, so interactive prompts still work. Same trick rustup
#      and homebrew use.
can_prompt() {
    # Open /dev/tty for real: it can exist with rw permissions and still fail to open when there is
    # no controlling terminal (a CI job, a launchd task), and a prompt there must be skipped, not hang.
    [ -t 0 ] || { [ -r /dev/tty ] && [ -w /dev/tty ] && (: </dev/tty) 2>/dev/null; }
}

# Read a value from the user, hidden ($1="hidden") or visible, into
# the variable named by $2. Reads from stdin if it's a terminal, otherwise
# from /dev/tty so `curl | bash` can still prompt.
# shellcheck disable=SC2229 # read fills the variable whose NAME is in $varname, on purpose
prompt() {
    local mode="$1" varname="$2" message="$3"
    if [ -t 0 ]; then
        if [ "$mode" = "hidden" ]; then
            read -r -s -p "$message" "$varname"; echo
        else
            read -r -p "$message" "$varname"
        fi
    else
        if [ "$mode" = "hidden" ]; then
            read -r -s -p "$message" "$varname" </dev/tty; echo
        else
            read -r -p "$message" "$varname" </dev/tty
        fi
    fi
}

detect_os() {
    case "$(uname -s)" in
        Darwin)         echo "macos" ;;
        Linux)          echo "linux" ;;
        MINGW*|CYGWIN*|MSYS*) echo "windows" ;;
        *)              echo "unknown" ;;
    esac
}

free_disk_gb() {
    # Return free GB on the filesystem that holds $INSTALL_DIR's parent.
    local target="$HOME"
    df -k "$target" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1024/1024}'
}

total_ram_gb() {
    case "$(detect_os)" in
        macos)   sysctl -n hw.memsize 2>/dev/null | awk '{printf "%d", $1/1024/1024/1024}' ;;
        linux)   awk '/^MemTotal:/ {printf "%d", $2/1024/1024}' /proc/meminfo 2>/dev/null ;;
        windows) echo "0" ;; # Can't portably detect under Git Bash; skip the check.
        *)       echo "0" ;;
    esac
}

port_in_use() {
    local port="$1"
    # Try several ways to detect "something listening on this port".
    if command -v lsof >/dev/null 2>&1; then
        lsof -nP -i ":$port" -sTCP:LISTEN >/dev/null 2>&1 && return 0
    fi
    if command -v ss >/dev/null 2>&1; then
        ss -ltn "sport = :$port" 2>/dev/null | tail -n +2 | grep -q "" && return 0
    fi
    if command -v netstat >/dev/null 2>&1; then
        netstat -an 2>/dev/null | grep -E "[.:]${port}[[:space:]].*LISTEN" >/dev/null && return 0
    fi
    # A listener that belongs to another user (a web server on port 80 run by root) is invisible to
    # lsof run as this user on macOS, so also try to connect, over IPv4 and IPv6: a browser may try
    # ::1 first for a localhost name. Only "connection refused" (curl exit 7) means nothing is there.
    local addr code
    for addr in 127.0.0.1 '[::1]'; do
        code=0
        curl -s -g -o /dev/null --connect-timeout 2 --max-time 3 "http://$addr:$port/" || code=$?
        [ "$code" != 7 ] && return 0
    done
    return 1
}

wait_for_runtime_daemon() {
    # Try to launch the GUI runtime app (Mac/Windows) if it's installed, then poll
    # `docker info` until the daemon answers or the budget runs out.
    # Returns 0 if the daemon comes up, 1 otherwise.
    #   $1 = os (macos|linux|windows)
    #   $2 = runtime ("docker" or "rancher"); which app to launch and how long to wait.
    local os="$1" runtime="$2"
    local budget
    if [ "$runtime" = "rancher" ]; then
        budget="$RANCHER_BOOT_SECONDS"
    else
        budget="$DOCKER_BOOT_SECONDS"
    fi
    case "$os" in
        macos)
            if [ "$runtime" = "rancher" ] && [ -d "/Applications/Rancher Desktop.app" ]; then
                warn "Starting Rancher Desktop, which OpsBench runs on (the first start can take 3 to 6 minutes)..."
                open -a "Rancher Desktop" >/dev/null 2>&1 || true
            elif [ -d "/Applications/Docker.app" ]; then
                warn "Starting Docker Desktop, which OpsBench runs on (the first start takes about a minute)..."
                open -a Docker >/dev/null 2>&1 || true
            else
                warn "No container runtime app found in /Applications. Install Rancher Desktop (https://rancherdesktop.io/) or Docker Desktop and re-run."
                return 1
            fi
            ;;
        windows)
            local exe=""
            if [ "$runtime" = "rancher" ]; then
                for cand in \
                    "/c/Program Files/Rancher Desktop/Rancher Desktop.exe" \
                    "$HOME/AppData/Local/Programs/Rancher Desktop/Rancher Desktop.exe"; do
                    [ -f "$cand" ] && exe="$cand" && break
                done
            fi
            if [ -z "$exe" ]; then
                for cand in \
                    "/c/Program Files/Docker/Docker/Docker Desktop.exe" \
                    "$HOME/AppData/Local/Docker/Docker Desktop.exe"; do
                    [ -f "$cand" ] && exe="$cand" && break
                done
            fi
            if [ -n "$exe" ]; then
                warn "Container runtime isn't running. Launching \"$(basename "$exe")\" (first boot can take a couple of minutes)..."
                "$exe" >/dev/null 2>&1 &
                disown 2>/dev/null || true
            else
                warn "No container runtime found. Install Rancher Desktop (https://rancherdesktop.io/) or Docker Desktop and re-run."
                return 1
            fi
            ;;
        linux)
            # Linux has no "GUI app" to open generically; dockerd is a service, and
            # Rancher Desktop on Linux is launched from the applications menu.
            if [ "$runtime" = "rancher" ]; then
                warn "Rancher Desktop isn't running. Launch it from your applications menu and wait for 'Running' before re-running the installer."
            else
                warn "Docker daemon isn't running. Start it with: sudo systemctl start docker"
            fi
            return 1
            ;;
        *)
            return 1
            ;;
    esac
    # Poll in 2s increments.
    local tries=0 max=$((budget / 2))
    while [ $tries -lt $max ]; do
        if docker info >/dev/null 2>&1; then
            return 0
        fi
        sleep 2
        tries=$((tries + 1))
    done
    return 1
}

# Back-compat shim: older copies of this script called wait_for_docker_daemon
# with a single arg. Keep the symbol around so a repeated invocation from a
# script bundle doesn't break.
wait_for_docker_daemon() { wait_for_runtime_daemon "$1" docker; }

# -- Container runtime detection --
#
# Returns one of:
#   docker-running    docker info succeeds; the context is Docker Desktop or native dockerd.
#   rancher-running   docker info succeeds; the active docker context is Rancher Desktop.
#   docker-installed  docker binary present, Docker Desktop app detected, daemon down.
#   rancher-installed rancher-desktop app detected, daemon down.
#   none              nothing usable here; we'll offer to install Rancher Desktop.
is_rancher_active_context() {
    # Several signals: an active context named rancher-desktop, or an app known
    # to be installed on this platform. Any one of them is enough.
    docker context ls 2>/dev/null | grep -qE '^\*?\s*rancher-desktop\s' \
        && docker context ls 2>/dev/null | awk '/^\*/{print $1,$2}' | grep -q rancher-desktop \
        && return 0
    # Fallback: app bundle present and no Docker Desktop one is.
    case "$(detect_os)" in
        macos)
            [ -d "/Applications/Rancher Desktop.app" ] && [ ! -d "/Applications/Docker.app" ] && return 0
            ;;
    esac
    return 1
}

detect_runtime() {
    local os
    os=$(detect_os)
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        if is_rancher_active_context; then
            echo "rancher-running"
        else
            echo "docker-running"
        fi
        return
    fi
    # No reachable daemon. Check installed GUI apps.
    case "$os" in
        macos)
            if [ -d "/Applications/Rancher Desktop.app" ]; then
                echo "rancher-installed"
            elif [ -d "/Applications/Docker.app" ]; then
                echo "docker-installed"
            elif command -v docker >/dev/null 2>&1; then
                echo "docker-installed"
            else
                echo "none"
            fi
            ;;
        linux)
            # On Linux, Rancher Desktop lives in /opt or is launched from the
            # menu; we treat a present `rancher-desktop` binary as installed.
            if command -v rancher-desktop >/dev/null 2>&1 || [ -x /opt/rancher-desktop/rancher-desktop ]; then
                echo "rancher-installed"
            elif command -v docker >/dev/null 2>&1; then
                echo "docker-installed"
            else
                echo "none"
            fi
            ;;
        windows)
            if [ -d "/c/Program Files/Rancher Desktop" ] || [ -d "$HOME/AppData/Local/Programs/Rancher Desktop" ]; then
                echo "rancher-installed"
            elif [ -d "/c/Program Files/Docker" ] || command -v docker >/dev/null 2>&1; then
                echo "docker-installed"
            else
                echo "none"
            fi
            ;;
        *)
            command -v docker >/dev/null 2>&1 && echo "docker-installed" || echo "none"
            ;;
    esac
}

# Ask Y/N with a default. $1 = prompt text, $2 = default (Y or N).
# Honors DEVOPS_LABS_AUTO_INSTALL=1 (treats everything as Y).
confirm() {
    local message="$1" default="$2"
    [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" = "1" ] && return 0
    if ! can_prompt; then
        # Non-interactive: a default of Y means "go ahead".
        [ "$default" = "Y" ] && return 0 || return 1
    fi
    local ans
    prompt visible ans "    $message "
    ans="${ans:-$default}"
    case "$ans" in
        y|Y|yes|YES) return 0 ;;
        *) return 1 ;;
    esac
}

# Make sure homebrew is on PATH after installing it fresh.
brew_path_fixup() {
    for p in /opt/homebrew/bin /usr/local/bin; do
        if [ -x "$p/brew" ] && ! command -v brew >/dev/null 2>&1; then
            export PATH="$p:$PATH"
        fi
    done
}

ensure_homebrew_macos() {
    command -v brew >/dev/null 2>&1 && return 0
    say "Homebrew is required to install Rancher Desktop on macOS"
    if ! confirm "Install Homebrew now (requires your password)? [Y/n]:" Y; then
        fail "Homebrew is required. Install from https://brew.sh/, then re-run this script."
    fi
    # The homebrew installer is interactive and may ask for sudo. It handles
    # /opt/homebrew (Apple Silicon) vs /usr/local (Intel) automatically.
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)" \
        || fail "Homebrew install failed. Install it manually from https://brew.sh/ and re-run."
    brew_path_fixup
    command -v brew >/dev/null 2>&1 \
        || fail "Homebrew installed but 'brew' isn't on PATH yet. Open a new shell and re-run."
    ok "Homebrew installed."
}

install_rancher_desktop_macos() {
    ensure_homebrew_macos
    say "Installing Rancher Desktop via Homebrew (brew install --cask rancher)"
    brew install --cask rancher \
        || fail "brew install --cask rancher failed. Install manually from https://rancherdesktop.io/ then re-run."
    ok "Rancher Desktop installed."
}

# Run a command with administrator rights: directly when the installer already runs as root,
# else through sudo (whose rights get_admin_rights_linux asked for up front).
as_admin() {
    if [ "$(id -u)" = 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

# Adding Rancher Desktop's package source and installing it changes system folders, so Linux needs
# the computer password for it. It is asked for ONCE, here, before anything is changed, with a plain
# reason (OPSB-63). sudo asks for it itself (the installer never reads, holds or passes it on) and
# then remembers it for its usual few minutes, which covers the whole install, so the steps after
# do not ask again. A computer whose sudo rules say "ask every time" (timestamp_timeout=0) still
# asks at each step: that is the computer's own rule, and the installer does not change it.
get_admin_rights_linux() {
    [ "$(id -u)" = 0 ] && return 0
    if ! command -v sudo >/dev/null 2>&1; then
        note "No sudo on this computer."
        fail "Setting up Rancher Desktop needs administrator rights, which this computer does not give the installer. Install Rancher Desktop yourself from https://rancherdesktop.io/ (or ask whoever looks after this computer), then run the installer again."
    fi
    # Already allowed (rights given a moment ago, or no password needed): nothing to ask.
    sudo -n true </dev/null >/dev/null 2>&1 && return 0
    if ! can_prompt; then
        fail "Setting up Rancher Desktop needs your computer password, and there is no window here to ask for it. Run the installer again in a terminal, or install Rancher Desktop yourself from https://rancherdesktop.io/ and then run the installer again."
    fi
    echo
    echo "    Setting up Rancher Desktop needs your computer password, once, now. It is used only to"
    echo "    add Rancher Desktop to this computer; OpsBench never sees or keeps it."
    sudo -p "    Your password for this computer (it is not shown as you type): " -v </dev/null \
        || fail "The password was not accepted, so Rancher Desktop was not set up and nothing was changed. Run the installer again to try once more, or install Rancher Desktop yourself from https://rancherdesktop.io/."
}

install_rancher_desktop_linux() {
    say "Installing Rancher Desktop for Linux"
    if ! command -v apt-get >/dev/null 2>&1 && ! command -v dnf >/dev/null 2>&1 && ! command -v yum >/dev/null 2>&1; then
        fail "Could not find apt-get, dnf or yum on this Linux. Install Rancher Desktop manually from https://rancherdesktop.io/, then re-run."
    fi
    get_admin_rights_linux
    # Use the openSUSE Build Service repo that Rancher Desktop publishes to.
    # See https://docs.rancherdesktop.io/getting-started/installation/.
    # Every step's input is /dev/null, so under `curl | bash` none of them can read the rest of this
    # script as an answer.
    if command -v apt-get >/dev/null 2>&1; then
        as_admin mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d </dev/null
        curl -fsSL https://download.opensuse.org/repositories/isv:/Rancher:/stable/deb/Release.key \
            | gpg --dearmor 2>/dev/null \
            | as_admin tee /etc/apt/keyrings/isv-rancher-stable-archive-keyring.gpg >/dev/null
        echo 'deb [signed-by=/etc/apt/keyrings/isv-rancher-stable-archive-keyring.gpg] https://download.opensuse.org/repositories/isv:/Rancher:/stable/deb/ ./' \
            | as_admin tee /etc/apt/sources.list.d/isv-rancher-stable.list >/dev/null
        as_admin apt-get update </dev/null
        as_admin apt-get install -y rancher-desktop </dev/null \
            || fail "apt-get install rancher-desktop failed. Install from https://rancherdesktop.io/ and re-run."
        ok "Rancher Desktop installed via apt."
    else
        local yum_cmd=dnf
        command -v dnf >/dev/null 2>&1 || yum_cmd=yum
        as_admin tee /etc/yum.repos.d/isv_Rancher_stable.repo >/dev/null <<EOF
[isv_Rancher_stable]
name=Rancher Desktop (stable)
baseurl=https://download.opensuse.org/repositories/isv:/Rancher:/stable/rpm/
enabled=1
gpgcheck=1
gpgkey=https://download.opensuse.org/repositories/isv:/Rancher:/stable/rpm/repodata/repomd.xml.key
EOF
        as_admin "$yum_cmd" install -y rancher-desktop </dev/null \
            || fail "$yum_cmd install rancher-desktop failed. Install from https://rancherdesktop.io/ and re-run."
        ok "Rancher Desktop installed via $yum_cmd."
    fi
    warn "Rancher Desktop was just installed. You'll need to open it from your applications menu, accept the first-launch wizard (dockerd engine, defaults are fine), and wait for the status to say 'Running' before re-running this installer."
    exit 0
}

install_rancher_desktop_windows() {
    say "Installing Rancher Desktop via winget"
    if ! command -v winget.exe >/dev/null 2>&1 && ! command -v winget >/dev/null 2>&1; then
        fail "winget isn't available here (needs recent Windows + App Installer). Install Rancher Desktop manually from https://rancherdesktop.io/ then re-run."
    fi
    winget install -e --id SUSE.RancherDesktop --accept-source-agreements --accept-package-agreements \
        || fail "winget install SUSE.RancherDesktop failed. Install manually from https://rancherdesktop.io/ and re-run."
    ok "Rancher Desktop installed."
}

install_docker_desktop_macos() {
    ensure_homebrew_macos
    say "Installing Docker Desktop via Homebrew (brew install --cask docker)"
    brew install --cask docker \
        || fail "brew install --cask docker failed. Install manually from https://www.docker.com/products/docker-desktop/ then re-run."
    ok "Docker Desktop installed."
}

install_docker_desktop_windows() {
    say "Installing Docker Desktop via winget"
    winget install -e --id Docker.DockerDesktop --accept-source-agreements --accept-package-agreements \
        || fail "winget install Docker.DockerDesktop failed. Install manually from https://www.docker.com/products/docker-desktop/ and re-run."
    ok "Docker Desktop installed."
}

install_docker_desktop_linux() {
    # Docker Desktop on Linux needs an installer per distro (.deb, .rpm, .arch).
    # We keep this short: point the user at the official docs and exit so they
    # can finish the manual install.
    warn "Docker Desktop on Linux requires a distro-specific package. Install it from https://docs.docker.com/desktop/install/linux-install/ and re-run."
    exit 0
}

# Pick a runtime and install it, honoring DEVOPS_LABS_RUNTIME or asking.
choose_and_install_runtime() {
    local os="$1"
    local pick="${DEVOPS_LABS_RUNTIME:-}"
    if [ -z "$pick" ]; then
        echo
        echo "    OpsBench needs a container runtime. Pick one:"
        echo "      1) Rancher Desktop  (recommended: free, open source, same docker CLI)"
        echo "      2) Docker Desktop   (closed source, free for small teams only)"
        echo "      3) Skip  (you'll install one yourself and re-run)"
        if can_prompt; then
            local n
            prompt visible n "    Choice [1]: "
            case "${n:-1}" in
                1|'') pick=rancher ;;
                2)    pick=docker ;;
                *)    pick=skip ;;
            esac
        else
            pick=rancher
            warn "No TTY; defaulting to Rancher Desktop. Set DEVOPS_LABS_RUNTIME=docker to pick Docker Desktop."
        fi
    fi
    case "$pick" in
        rancher)
            case "$os" in
                macos)   install_rancher_desktop_macos ;;
                linux)   install_rancher_desktop_linux ;;
                windows) install_rancher_desktop_windows ;;
                *)       fail "Unsupported OS for auto-install. Install Rancher Desktop from https://rancherdesktop.io/ then re-run." ;;
            esac
            ;;
        docker)
            case "$os" in
                macos)   install_docker_desktop_macos ;;
                linux)   install_docker_desktop_linux ;;
                windows) install_docker_desktop_windows ;;
                *)       fail "Unsupported OS for auto-install. Install Docker Desktop manually then re-run." ;;
            esac
            ;;
        skip)
            fail "No container runtime available. Install Rancher Desktop (https://rancherdesktop.io/) or Docker Desktop and re-run."
            ;;
        *)
            fail "DEVOPS_LABS_RUNTIME=$pick is not one of: rancher, docker, skip."
            ;;
    esac
}

ensure_container_runtime() {
    local os="$1"
    local state
    state=$(detect_runtime)
    case "$state" in
        docker-running)
            local v
            v=$(docker version --format '{{.Client.Version}}' 2>/dev/null || echo "unknown")
            note "Container runtime: Docker ($v)"
            RUNTIME_KIND=docker
            ;;
        rancher-running)
            local v
            v=$(docker version --format '{{.Client.Version}}' 2>/dev/null || echo "unknown")
            note "Container runtime: Rancher Desktop (docker $v)"
            RUNTIME_KIND=rancher
            ;;
        docker-installed)
            note "Docker is installed but the daemon isn't running."
            wait_for_runtime_daemon "$os" docker \
                || fail "Docker Desktop did not start in time. Open Docker Desktop, wait until it says it is running, and run the installer again."
            note "Docker daemon: running"
            RUNTIME_KIND=docker
            ;;
        rancher-installed)
            note "Rancher Desktop is installed but the daemon isn't running."
            wait_for_runtime_daemon "$os" rancher \
                || fail "Rancher Desktop did not start in time. Open it, wait until it says 'Running', and run the installer again."
            note "Rancher Desktop daemon: running"
            RUNTIME_KIND=rancher
            ;;
        none)
            warn "No container runtime detected on this machine."
            choose_and_install_runtime "$os"
            # After an install, launch and poll. Try Rancher first, fall back to
            # Docker: whichever one we just installed will answer.
            if wait_for_runtime_daemon "$os" rancher 2>/dev/null; then
                ok "Rancher Desktop daemon: running"
                RUNTIME_KIND=rancher
            elif wait_for_runtime_daemon "$os" docker 2>/dev/null; then
                ok "Docker daemon: running"
                RUNTIME_KIND=docker
            else
                fail "Runtime installed, but the daemon never came up. Open the runtime app, wait for 'Running', and re-run this installer."
            fi
            ;;
        *)
            fail "Unexpected runtime detection state: $state"
            ;;
    esac
}

check_prereqs() {
    say "Checking this computer"

    # OS
    local os
    os=$(detect_os)
    note "OS: $os"
    [ "$os" = "unknown" ] && warn "This system is not one OpsBench knows. Carrying on."

    # Container runtime (detects Docker / Rancher Desktop; offers to install
    # Rancher Desktop if nothing's there yet).
    ensure_container_runtime "$os"

    # Compose v2 (shipped with both Docker Desktop and Rancher Desktop)
    docker compose version >/dev/null 2>&1 || fail "OpsBench cannot start here: the engine it runs on is too old (Docker Compose v2 is missing). Update Docker Desktop or Rancher Desktop (both include it), or on Linux install the compose plugin: https://docs.docker.com/compose/install/"
    local compose_version
    compose_version=$(docker compose version --short)
    note "Docker Compose: $compose_version"

    # Script dependencies
    command -v curl >/dev/null || fail "curl is required. Install it from your package manager."
    note "curl: present"

    # Disk space
    local disk_gb
    disk_gb=$(free_disk_gb)
    if [ -n "$disk_gb" ] && [ "$disk_gb" -gt 0 ]; then
        if [ "$disk_gb" -lt "$MIN_DISK_GB" ]; then
            warn "Only ${disk_gb} GB of free space. OpsBench needs about ${MIN_DISK_GB} GB; it may still fit."
        else
            note "Disk: ${disk_gb}G free (need ~${MIN_DISK_GB}G)"
        fi
    fi

    # RAM
    local ram_gb
    ram_gb=$(total_ram_gb)
    if [ -n "$ram_gb" ] && [ "$ram_gb" -gt 0 ]; then
        if [ "$ram_gb" -lt "$MIN_RAM_GB" ]; then
            warn "This computer has ${ram_gb} GB of memory. OpsBench works best with ${MIN_RAM_GB} GB or more; labs may feel slow."
        else
            note "RAM: ${ram_gb}G (need ~${MIN_RAM_GB}G)"
        fi
    fi

    # Docker socket (needed because the API spawns lab containers through it)
    local sock="/var/run/docker.sock"
    if [ "$os" = "windows" ]; then
        note "Docker socket: Docker Desktop handles the socket on Windows."
    elif [ -S "$sock" ] || [ -e "$sock" ]; then
        note "Docker socket: $sock present"
    else
        note "No $sock. If labs can't start later, check your Docker Desktop setting 'Allow default Docker socket to be used'."
    fi
    ok "Ready"
}

# Sign in to ghcr.io with the token in $1 (passed on stdin, never on a command line). The engine's own
# messages go to the log only, with the token blanked out should they ever repeat it.
# When it fails, SIGNIN_PROBLEM says why, so the learner is not sent looking for a new access code
# when the connection is down: refused (the code), network, or other (the engine itself). The same
# words install.ps1 looks for.
SIGNIN_PROBLEM=""
ghcr_signin() {
    local out rc=0 line
    SIGNIN_PROBLEM=""
    out=$(printf '%s\n' "$1" | docker login ghcr.io -u "$GHCR_USER" --password-stdin 2>&1) || rc=$?
    while IFS= read -r line; do
        [ -n "$line" ] && note "docker login: ${line//"$1"/[hidden]}"
    done <<EOF
$out
EOF
    if [ "$rc" != 0 ]; then
        if printf '%s' "$out" | grep -Eiq 'docker daemon|docker\.sock|dockerDesktop'; then
            SIGNIN_PROBLEM=other
        elif printf '%s' "$out" | grep -Eiq 'unauthorized|denied|forbidden|(^|[^0-9])40[13]([^0-9]|$)|incorrect username or password|bad credentials|authentication required'; then
            SIGNIN_PROBLEM=refused
        elif printf '%s' "$out" | grep -Eiq 'no such host|dial tcp|i/o timeout|timed out|timeout|connection refused|connection reset|tls handshake|proxyconnect|network is unreachable|could not resolve|lookup '; then
            SIGNIN_PROBLEM=network
        else
            # Words this installer does not know: handled as before, as a code that was not accepted
            # (a saved code is asked for again).
            SIGNIN_PROBLEM=refused
        fi
        note "Signing in failed ($SIGNIN_PROBLEM)."
    fi
    return "$rc"
}

# Stops the install when signing in failed for a reason that is not the access code.
fail_unless_code_refused() {
    case "$SIGNIN_PROBLEM" in
        network) fail "OpsBench's servers could not be reached: there is no internet connection, or a firewall, proxy or VPN blocks them. Check the connection and run the installer again." ;;
        other) fail "Signing in did not work, and it does not look like the access code. Check that Docker Desktop or Rancher Desktop is running, then run the installer again. If it keeps happening, email $SUPPORT and attach the install log." ;;
    esac
}

# The learner reads "access code" for the pull token (issue #83): it is the second value in the
# welcome email. The log names it for support.
ghcr_login() {
    say "Setting up OpsBench"
    local tok saved=0
    if [ -n "${GHCR_TOKEN:-}" ]; then
        tok="$GHCR_TOKEN"
        saved=1
        note "(using GHCR_TOKEN from $INSTALL_DIR/.env or the environment)"
    elif can_prompt; then
        prompt hidden tok "    Paste the access code you were emailed (it is not shown as you type): "
        PASTED_TOKEN="$tok"
    else
        fail "The access code from your email is needed, and there is no terminal to ask for it. Put it in $INSTALL_DIR/.env as GHCR_TOKEN=... and run the installer again."
    fi
    [ -n "$tok" ] || fail "No access code was pasted. Run the installer again and paste the access code from your email when asked (or put it in $INSTALL_DIR/.env as GHCR_TOKEN=...)."
    note "Signing in to ghcr.io as $GHCR_USER"
    if ! ghcr_signin "$tok"; then
        fail_unless_code_refused
        # A saved token (pull tokens are replaced every 90 days, and a reinstall copies the old one
        # over) must not lock the learner out: ask for the new one, and keep it where the old one was.
        if [ "$saved" = 1 ] && can_prompt; then
            warn "The saved access code was not accepted; it has probably expired."
            prompt hidden tok "    Paste the newest access code you were emailed: "
            PASTED_TOKEN="$tok"
            [ -n "$tok" ] || fail "No access code was pasted. Run the installer again and paste the newest access code from your email, or put it after GHCR_TOKEN= in $INSTALL_DIR/.env."
            if ! ghcr_signin "$tok"; then
                fail_unless_code_refused
                fail "The access code was not accepted. It may be mistyped or expired: paste the newest one from your email, or email $SUPPORT."
            fi
            if [ -n "$(env_get GHCR_TOKEN)" ]; then
                env_set GHCR_TOKEN "$tok"
            fi
        else
            fail "The access code was not accepted. It may be mistyped or expired: paste the newest one from your email. If $INSTALL_DIR/.env has an old GHCR_TOKEN= line, put the newest code there. Or email $SUPPORT."
        fi
    fi
    note "Signed in to ghcr.io as $GHCR_USER"
    ACCEPTED_TOKEN="$tok"
    [ "$saved" = 1 ] || ok "Access code accepted"
}

fetch_files() {
    note "Setting up $INSTALL_DIR"
    mkdir -p "$INSTALL_DIR"
    move_install_log
    curl -fsSL "$RAW/compose.yaml"    -o "$INSTALL_DIR/compose.yaml" \
        || { note "Could not download $RAW/compose.yaml"; fail "OpsBench's setup files could not be fetched. Check the internet connection and run the installer again."; }
    curl -fsSL "$RAW/.env.example"    -o "$INSTALL_DIR/.env.example" \
        || { note "Could not download $RAW/.env.example"; fail "OpsBench's setup files could not be fetched. Check the internet connection and run the installer again."; }
    note "compose.yaml and .env.example in place"
    note "This install's log: $INSTALL_LOG"
}

# ---- small helpers: .env, the state file, timeouts, addresses ---------------------------------

# One value from .env: the last KEY= line, without spaces, CR or quotes. Empty when absent.
env_get() { env_get_file "$INSTALL_DIR/.env" "$1"; }
env_get_file() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 0
    { grep "^$key=" "$file" 2>/dev/null || true; } | tail -n 1 | cut -d= -f2- | tr -d " \t\r\n\"'"
}

# Set KEY=VALUE in .env: the first KEY= line is replaced (later duplicates dropped) or a line is
# added; every other line is kept as it is. The file is rewritten in place so its mode (600) stays.
# The value is exported too: docker compose reads the shell environment before .env, and
# load_env_file exported the old value.
env_set() {
    local key="$1" value="$2" file="$INSTALL_DIR/.env" tmp
    mkdir -p "$INSTALL_DIR"
    # .env holds the licence key and the access code. It is never written through a link (the values
    # would land in whatever file the link names, with that file's permissions).
    if [ -L "$file" ]; then
        fail "$file is a link to another file. OpsBench keeps your licence key and access code in a real file there. Remove the link and run the installer again."
    fi
    # A new .env is private from its first byte, and an older one that others could read is made
    # private before anything is written to it.
    [ -f "$file" ] || (umask 077; : > "$file")
    chmod 600 "$file" 2>/dev/null || true
    tmp=$(mktemp "${TMPDIR:-/tmp}/opsbench-env.XXXXXX")
    KEY="$key" VALUE="$value" awk 'BEGIN { k = ENVIRON["KEY"]; v = ENVIRON["VALUE"]; done = 0 }
        index($0, k "=") == 1 { if (!done) { print k "=" v; done = 1 }; next }
        { print }
        END { if (!done) print k "=" v }' "$file" > "$tmp"
    cat "$tmp" > "$file"
    rm -f "$tmp"
    export "$key=$value"
}

# Remove every KEY= line from .env (and from this shell's environment).
env_unset() {
    local key="$1" file="$INSTALL_DIR/.env" tmp
    unset "$key"
    [ -f "$file" ] || return 0
    tmp=$(mktemp "${TMPDIR:-/tmp}/opsbench-env.XXXXXX")
    KEY="$key" awk 'index($0, ENVIRON["KEY"] "=") != 1' "$file" > "$tmp"
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

# What this installer turned on, one KEY=VALUE per line. Lines are only ever added (a re-run that
# finds a setting already on must not forget that an earlier run turned it on); the uninstaller
# reads them and deletes the file.
state_file() { printf '%s/%s' "$INSTALL_DIR" "$STATE_FILE_NAME"; }
state_get() {
    { grep "^$1=" "$(state_file)" 2>/dev/null || true; } | tail -n 1 | cut -d= -f2-
}
state_add() {
    [ -n "$(state_get "$1")" ] && return 0
    mkdir -p "$INSTALL_DIR"
    printf '%s=%s\n' "$1" "$2" >> "$(state_file)"
}
# Forget KEY: only for a setting that is no longer on (the old name once its hosts line is gone).
state_remove() {
    local file tmp
    file=$(state_file)
    [ -f "$file" ] || return 0
    tmp=$(mktemp "${TMPDIR:-/tmp}/opsbench-state.XXXXXX")
    KEY="$1" awk 'index($0, ENVIRON["KEY"] "=") != 1' "$file" > "$tmp"
    cat "$tmp" > "$file"
    rm -f "$tmp"
}

# Run a command for at most $1 seconds. Returns its status, or 124 when it was stopped.
with_timeout() {
    local secs="$1" pid ticks=0
    shift
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((secs * 5)) ]; then
            kill "$pid" 2>/dev/null || true
            sleep 1
            kill -9 "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            return 124
        fi
        sleep 0.2
        ticks=$((ticks + 1))
    done
    wait "$pid"
}

# http://<name> when the port is 80, otherwise http://<name>:<port>. Always with http:// in front: a
# name with an ending browsers do not know would otherwise be sent to a search engine.
public_url() {
    if [ "$2" = "80" ]; then
        printf 'http://%s' "$1"
    else
        printf 'http://%s:%s' "$1" "$2"
    fi
}

# ---- an older install: upgrade, clean reinstall, or start over (design section 15 C) ---------

# Filled in by detect_existing_install.
EXISTING_FOUND=0
OLD_CONTAINERS=""   # OpsBench's app containers: Docker project devops-labs, running an OpsBench image
OLD_STATE=""        # the app container's state (running, exited, ...)
OLD_IMAGE_ID=""     # the image the app container was made from (used for the safety copy)
OLD_APP_CONTAINER="" # the app container those were read from
OLD_INSTALL_ID=""   # the id the old app stamped on its lab containers (label devops-labs.install)
OLD_PORT=""         # the port the app container is published on
OLD_DIR=""          # the old install folder, when it still holds OpsBench's files
OLD_DIR_GONE=""     # the folder the app container was started from, when that is gone
HAS_VOLUME=0        # 1 when the data volume (progress and licence state) exists
REINSTALL_MODE=new  # new | upgrade | clean | wipe
BACKUP_FILE=""
STOPPED_FOR_COPY="" # the old app containers stopped for the safety copy (started again if it fails)
# 1 from the safety copy of a clean reinstall until the old app is removed (finish_old_clean_up).
# The old app stays stopped, not removed, until the new one is downloaded; if the installer stops
# before that, on_install_exit starts it again (OPSB-63).
CLEAN_UP_PENDING=0
OLD_APP_BACK=""     # after a stop: "yes" when the old app was started again, "no" when that failed
CARRY_KEY=""
CARRY_TOKEN=""
CARRY_STATE=""
# Settings the learner may have set by hand in the old .env, kept by a clean reinstall (OPSB-63).
# Never printed or logged.
CARRY_PORT=""
CARRY_PUBLIC_HOST=""
CARRY_ALLOWED_HOSTS=""
OLD_LOGIN_AGENT=""  # the login item the old state file named (read before the old files are removed)

# The files an OpsBench installer (this one or an older one) puts in its folder. A clean-up removes
# these and nothing else.
OPSBENCH_FILES="compose.yaml .env .env.example opsbench-launcher.sh OpsBench.ps1 OpsBench.icns OpsBench.ico opsbench.png launcher.log launcher.log.previous install.log install.log.previous .opsbench-installed"
# What a reinstall copies over from the old install's state file (what it turned on, so the
# uninstaller can still undo it). The login item is removed and made again, so it is not copied.
CARRY_STATE_KEYS="RANCHER_AUTOSTART DOCKER_DESKTOP_USER_UNIT HOSTS_LINE"

has_install_files() { [ -f "$1/compose.yaml" ] || [ -f "$1/.env" ]; }

state_get_file() {
    { grep "^$2=" "$1" 2>/dev/null || true; } | tail -n 1 | cut -d= -f2-
}

# docker with a time limit and no error output; never ends the installer.
docker_quiet() {
    local secs="$1"
    shift
    with_timeout "$secs" docker "$@" 2>/dev/null || true
}

# After the downloads: remove the old copy of each OpsBench image that a download replaced (OPSB-21).
# $1 is opsbench_images from before the downloads. A copy is removed only when the same repository
# and tag now point at a different id, the old id has no name left (nobody kept it as a backup), and
# no container uses it (docker refuses then; force is never used). Never a `docker image prune`: that
# would also clear the learner's own unused images. Offline, quiet on screen, counted in the log.
remove_replaced_copies() {
    local before="$1" after repo tag id now names removed=0 kept=0
    after=$(opsbench_images)
    while IFS='|' read -r repo tag id; do
        # A row with no tag is already an old copy: only a tag a download moved counts.
        [ -n "$id" ] && [ "$tag" != "<none>" ] || continue
        now=$(printf '%s\n' "$after" | awk -F'|' -v r="$repo" -v t="$tag" '$1 == r && $2 == t { print $3; exit }')
        [ -n "$now" ] && [ "$now" != "$id" ] || continue
        names=$(docker_quiet 30 image inspect --format '{{len .RepoTags}}' "$id")
        [ "$names" = 0 ] || continue
        if with_timeout 60 docker image rm "$id" </dev/null >/dev/null 2>&1; then
            removed=$((removed + 1))
        else
            kept=$((kept + 1))
        fi
    done <<EOF
$before
EOF
    note "Old lab copies: $removed removed, $kept kept (in use, or docker did not remove them)"
}

# OpsBench's images on this computer, one "repository|tag|id" per line. Only repositories named
# ghcr.io/limanalhassan/devops-labs-*; every other image is left out.
opsbench_images() {
    local list repo tag id
    list=$(docker_quiet 60 image ls --no-trunc --format '{{.Repository}}|{{.Tag}}|{{.ID}}')
    while IFS='|' read -r repo tag id; do
        case "$repo" in
            "$IMAGE_PREFIX"*) printf '%s|%s|%s\n' "$repo" "$tag" "$id" ;;
        esac
    done <<EOF
$list
EOF
}

# Finds an older OpsBench however it was started: its app container through Docker's own labels
# (running or stopped, with or without its folder), its folder, and the data volume.
detect_existing_install() {
    local ids id line service state image_id config_image wdir ports port got_api=0
    ids=$(docker_quiet 30 ps -aq --filter "label=com.docker.compose.project=$COMPOSE_PROJECT")
    for id in $ids; do
        line=$(docker_quiet 30 inspect --format '{{index .Config.Labels "com.docker.compose.service"}}|{{.State.Status}}|{{.Image}}|{{.Config.Image}}|{{index .Config.Labels "com.docker.compose.project.working_dir"}}|{{json .HostConfig.PortBindings}}' "$id")
        [ -n "$line" ] || continue
        IFS='|' read -r service state image_id config_image wdir ports <<EOF
$line
EOF
        case "$config_image" in
            "$IMAGE_PREFIX"*) ;;
            *)
                note "A container in the Docker project $COMPOSE_PROJECT runs another image ($config_image): left alone."
                warn "Something on this computer uses OpsBench's name but is not OpsBench's; it is left alone."
                continue
                ;;
        esac
        OLD_CONTAINERS="${OLD_CONTAINERS:+$OLD_CONTAINERS }$id"
        if [ "$got_api" = 0 ] && { [ "$service" = api ] || [ -z "$OLD_STATE" ]; }; then
            [ "$service" = api ] && got_api=1
            OLD_STATE="$state"
            OLD_IMAGE_ID="$image_id"
            OLD_APP_CONTAINER="$id"
            [ "$wdir" = "<no value>" ] && wdir=""
            port=$(printf '%s' "$ports" | sed -n 's/.*"HostPort":"\([0-9][0-9]*\)".*/\1/p' | head -n 1)
            OLD_PORT="$port"
            if [ -n "$wdir" ]; then
                if [ -d "$wdir" ] && has_install_files "$wdir"; then
                    OLD_DIR="$wdir"
                else
                    OLD_DIR_GONE="$wdir"
                fi
            fi
        fi
    done
    if [ -z "$OLD_DIR" ]; then
        if has_install_files "$INSTALL_DIR"; then
            OLD_DIR="$INSTALL_DIR"
        elif has_install_files "$LEGACY_DIR"; then
            OLD_DIR="$LEGACY_DIR"
        fi
    fi
    if with_timeout 30 docker volume inspect "$DATA_VOLUME" >/dev/null 2>&1; then
        HAS_VOLUME=1
    fi
    if [ -n "$OLD_CONTAINERS$OLD_DIR" ] || [ "$HAS_VOLUME" = 1 ]; then
        EXISTING_FOUND=1
    fi
}

# One line typed by the learner, into the variable named $1. Empty when nobody answers within 10
# minutes or the terminal cannot be read: callers take empty as the safe default.
ask_line() {
    local __answer=""
    if [ -t 0 ]; then
        read -r -t 600 -p "$2" __answer || __answer=""
    else
        printf '%s' "$2" >&2
        { read -r -t 600 __answer </dev/tty; } 2>/dev/null || __answer=""
    fi
    printf -v "$1" '%s' "$__answer"
}

# The folder a clean reinstall installs into.
clean_target() { printf '%s' "${HOME_OVERRIDE:-$NEW_DEFAULT_DIR}"; }

# Choice 3 deletes the data volume, so it needs a second, explicit yes that names what is lost.
confirm_wipe() {
    local ans
    echo
    note "Choice 3 deletes the volume $DATA_VOLUME."
    warn "Choice 3 deletes, for good, your progress in every lesson and the licence state saved in the app. A copy is saved first in $(clean_target)/backups."
    ask_line ans "    To delete them, type DELETE. To keep them, press Enter: "
    [ "$ans" = DELETE ]
}

choose_reinstall_mode() {
    detect_existing_install
    if [ "$EXISTING_FOUND" != 1 ]; then
        REINSTALL_MODE=new
        return 0
    fi
    say "An older OpsBench is on this computer"
    if [ -n "$OLD_CONTAINERS" ]; then
        local how=stopped
        [ "$OLD_STATE" = running ] && how=running
        echo "    The OpsBench app is installed ($how${OLD_PORT:+, on port $OLD_PORT})."
    fi
    [ -n "$OLD_DIR" ] && echo "    Its folder: $OLD_DIR"
    [ -n "$OLD_DIR_GONE" ] && echo "    It was installed from $OLD_DIR_GONE, which is no longer there. That is fine."
    [ "$HAS_VOLUME" = 1 ] && note "The volume $DATA_VOLUME is there."
    [ "$HAS_VOLUME" = 1 ] && echo "    Your progress is kept by OpsBench itself, not in a folder."
    echo
    echo "    What would you like to do?"
    echo "      1) Upgrade and keep everything (recommended)"
    echo "      2) Clean up the old install and install fresh, keeping your progress"
    echo "      3) Remove everything, your progress too, and start over"
    if [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" = 1 ] || ! can_prompt; then
        REINSTALL_MODE=upgrade
        ok "There is nobody to ask here, so OpsBench takes 1: upgrade and keep everything."
        return 0
    fi
    local n
    ask_line n "    Choice [1]: "
    case "$n" in
        ''|1)
            REINSTALL_MODE=upgrade
            ;;
        2)
            REINSTALL_MODE=clean
            ;;
        3)
            if confirm_wipe; then
                REINSTALL_MODE=wipe
            else
                REINSTALL_MODE=upgrade
                ok "Nothing will be deleted. OpsBench takes 1: upgrade and keep everything."
            fi
            ;;
        *)
            REINSTALL_MODE=upgrade
            ok "That is not one of the choices, so OpsBench takes 1: upgrade and keep everything."
            ;;
    esac
}

# Make $1 the install folder. Values an earlier .env put in the environment are dropped first, and
# the folder's own .env (if any) is read. $2 = reset also drops them when the folder stays the same
# (a clean reinstall into the old folder starts from a fresh .env).
use_install_dir() {
    local dir="$1" k
    if [ "${2:-}" != reset ] && [ "$dir" = "$INSTALL_DIR" ]; then
        return 0
    fi
    for k in $LOADED_ENV_KEYS; do
        unset "$k"
    done
    LOADED_ENV_KEYS=""
    INSTALL_DIR="$dir"
    if [ -f "$INSTALL_DIR/.env" ]; then
        load_env_file "$INSTALL_DIR/.env"
    fi
}

# Remember the licence key, the pull token and what the old installer turned on. Never printed.
read_carry_over() {
    local dir="$1" k v
    [ -n "$dir" ] || return 0
    CARRY_KEY=$(env_get_file "$dir/.env" DEVOPS_LABS_LICENSE_KEY)
    CARRY_TOKEN=$(env_get_file "$dir/.env" GHCR_TOKEN)
    CARRY_STATE=""
    for k in $CARRY_STATE_KEYS; do
        v=$(state_get_file "$dir/$STATE_FILE_NAME" "$k")
        [ -n "$v" ] && CARRY_STATE="$CARRY_STATE $k=$v"
    done
    OLD_LOGIN_AGENT=$(state_get_file "$dir/$STATE_FILE_NAME" LAUNCH_AGENT)
    read_carry_settings "$dir"
    return 0
}

# The port, the name and the extra allowed names in the old .env (OPSB-63). What the old installer
# put there itself (its state file names it) is left out, so only the learner's own settings move;
# setup_friendly_name adds the installer's names again where they are still needed.
read_carry_settings() {
    local dir="$1" v recorded kept="" n
    v=$(env_get_file "$dir/.env" DEVOPS_LABS_PORT)
    case "$v" in
        ''|*[!0-9]*) CARRY_PORT="" ;;
        *) CARRY_PORT="$v" ;;
    esac
    v=$(env_get_file "$dir/.env" DEVOPS_LABS_PUBLIC_HOST)
    recorded=$(state_get_file "$dir/$STATE_FILE_NAME" PUBLIC_HOST)
    CARRY_PUBLIC_HOST=""
    if [ -n "$v" ] && [ "$v" != "$recorded" ] && [ "$v" != "$OLD_HOSTS_NAME" ] && [ "$v" != "$DEFAULT_PUBLIC_HOST" ]; then
        CARRY_PUBLIC_HOST="$v"
    fi
    v=$(env_get_file "$dir/.env" DEVOPS_LABS_ALLOWED_HOSTS)
    recorded=$(state_get_file "$dir/$STATE_FILE_NAME" ALLOWED_HOST)
    # Split at the commas by hand: an unquoted $v would also expand a name such as * into the names
    # of the files in the current folder.
    v="$v,"
    while [ -n "$v" ]; do
        n="${v%%,*}"
        v="${v#*,}"
        [ -n "$n" ] && [ "$n" != "$recorded" ] && kept="${kept:+$kept,}$n"
    done
    CARRY_ALLOWED_HOSTS="$kept"
    return 0
}

# Put what read_carry_over remembered into the new install folder, where it has none of its own.
write_carry_over() {
    local kv
    if [ -n "$CARRY_KEY" ] && [ -z "$(env_get DEVOPS_LABS_LICENSE_KEY)" ]; then
        env_set DEVOPS_LABS_LICENSE_KEY "$CARRY_KEY"
        note "Copied the licence key from the old install's .env."
    fi
    if [ -n "$CARRY_TOKEN" ] && [ -z "$(env_get GHCR_TOKEN)" ] && [ -z "${GHCR_TOKEN:-}" ]; then
        env_set GHCR_TOKEN "$CARRY_TOKEN"
        note "Copied GHCR_TOKEN from the old install's .env."
    fi
    [ -f "$INSTALL_DIR/.env" ] && chmod 600 "$INSTALL_DIR/.env" 2>/dev/null
    for kv in $CARRY_STATE; do
        state_add "${kv%%=*}" "${kv#*=}"
    done
    # The learner's own port, name and allowed names from the old .env (the values are never logged).
    if [ -n "$CARRY_PORT" ] && [ -z "$(env_get DEVOPS_LABS_PORT)" ] && [ -z "${DEVOPS_LABS_PORT:-}" ]; then
        env_set DEVOPS_LABS_PORT "$CARRY_PORT"
        note "Copied DEVOPS_LABS_PORT from the old install's .env."
    fi
    if [ -n "$CARRY_PUBLIC_HOST" ] && [ -z "$(env_get DEVOPS_LABS_PUBLIC_HOST)" ]; then
        env_set DEVOPS_LABS_PUBLIC_HOST "$CARRY_PUBLIC_HOST"
        note "Copied DEVOPS_LABS_PUBLIC_HOST from the old install's .env."
    fi
    if [ -n "$CARRY_ALLOWED_HOSTS" ] && [ -z "$(env_get DEVOPS_LABS_ALLOWED_HOSTS)" ]; then
        env_set DEVOPS_LABS_ALLOWED_HOSTS "$CARRY_ALLOWED_HOSTS"
        note "Copied DEVOPS_LABS_ALLOWED_HOSTS from the old install's .env."
    fi
    # The port the old app was published on, when the new folder does not name one.
    if [ -n "$OLD_PORT" ] && [ -z "${DEVOPS_LABS_PORT:-}" ]; then
        export DEVOPS_LABS_PORT="$OLD_PORT"
    fi
    return 0
}

# An image that is already on this computer, to make the safety copy with: the old app's own image,
# else any OpsBench image. Nothing is downloaded for this.
backup_image() {
    local id
    if [ -n "$OLD_IMAGE_ID" ] && with_timeout 30 docker image inspect "$OLD_IMAGE_ID" >/dev/null 2>&1; then
        printf '%s' "$OLD_IMAGE_ID"
        return 0
    fi
    id=$(opsbench_images | awk -F'|' -v r="${IMAGE_PREFIX}api" '$1 == r { print $3; exit }')
    [ -n "$id" ] || id=$(opsbench_images | head -n 1 | cut -d'|' -f3)
    [ -n "$id" ] || return 1
    printf '%s' "$id"
}

# A copy of everything in the data volume, in $1/backups/opsbench-data-<date>.tgz (mode 600), made
# by a throwaway container that mounts the volume read-only and has no network. Fails (and leaves
# nothing behind) unless the copy is complete and readable.
backup_progress() {
    local target="$1" image dir file err line made_target=0 made_dir=0
    if [ "$HAS_VOLUME" != 1 ]; then
        note "No volume $DATA_VOLUME, so no copy to make."
        ok "There is no saved progress to copy."
        return 0
    fi
    say "Saving a copy of your progress before anything is removed"
    if ! image=$(backup_image); then
        note "No OpsBench image is on this computer to make the copy with (the copy never fetches one)."
        warn "OpsBench has nothing on this computer to make the copy with."
        return 1
    fi
    [ -d "$target" ] || made_target=1
    dir="$target/backups"
    [ -d "$dir" ] || made_dir=1
    (umask 077 && mkdir -p "$dir") || return 1
    file="$dir/opsbench-data-$(date +%Y-%m-%d-%H%M%S).tgz"
    err=$(mktemp "${TMPDIR:-/tmp}/opsbench-backup.XXXXXX")
    if (umask 077 && with_timeout 900 docker run --rm --pull never --network none --user 0:0 \
            -v "$DATA_VOLUME:/data:ro" --entrypoint tar "$image" -czf - -C /data . > "$file") 2>"$err" \
        && [ -s "$file" ] && tar -tzf "$file" >/dev/null 2>&1; then
        chmod 600 "$file"
        rm -f "$err"
        BACKUP_FILE="$file"
        ok "Saved a copy of your progress: $file (only you can read it)."
        return 0
    fi
    if [ -s "$err" ]; then
        note "The copy failed:"
        while IFS= read -r line; do note "    $line"; done < "$err"
    fi
    rm -f "$file" "$err"
    [ "$made_dir" = 1 ] && rmdir "$dir" 2>/dev/null
    [ "$made_target" = 1 ] && rmdir "$target" 2>/dev/null
    return 1
}

# Is $1 part of a source checkout (a .git in it or a folder above it, below the home folder)? Such a
# folder is someone's project, so a clean-up never removes files from it.
in_source_checkout() {
    local d
    d=$(cd "$1" 2>/dev/null && pwd -P) || return 1
    while [ -n "$d" ] && [ "$d" != / ] && [ "$d" != "$(cd "$HOME" 2>/dev/null && pwd -P)" ]; do
        [ -e "$d/.git" ] && return 0
        d=$(dirname "$d")
    done
    return 1
}

# Was this file written by an OpsBench installer? $1 = path, $2 = its name.
is_opsbench_file() {
    case "$2" in
        compose.yaml) grep -q 'ghcr.io/limanalhassan/devops-labs-api' "$1" 2>/dev/null ;;
        .env|.env.example) grep -Eq '^#? ?(DEVOPS_LABS_[A-Z_]*|GHCR_TOKEN)=' "$1" 2>/dev/null ;;
        opsbench-launcher.sh|OpsBench.ps1) grep -q 'OpsBench launcher, written by the OpsBench installer' "$1" 2>/dev/null ;;
        *) return 0 ;;
    esac
}

# Remove the files an OpsBench installer made in the old folder $1, then the folder itself when
# nothing else is left in it. $2 = the new install folder (never removed).
remove_old_folder_files() {
    local dir="$1" target="$2" f left
    [ -d "$dir" ] || return 0
    if [ "$dir" -ef "$HOME" ] || [ "$dir" -ef / ]; then
        warn "The old install was made straight into $dir, which is not a folder of its own, so nothing there was removed."
        return 0
    fi
    if in_source_checkout "$dir"; then
        warn "The old install folder $dir is part of a source checkout, so nothing there was removed."
        return 0
    fi
    for f in $OPSBENCH_FILES; do
        if [ "$f" = .env ] && [ -z "$CARRY_KEY" ] && [ -f "$dir/$f" ] \
            && grep -Eq 'DEVOPS_LABS_LICENSE_KEY[[:space:]]*=[[:space:]]*[^[:space:]]' "$dir/$f" 2>/dev/null; then
            # It names a licence key this installer could not read and carry over: never delete it.
            warn "Kept $dir/.env: it holds a licence key that could not be copied over."
            continue
        fi
        if [ -f "$dir/$f" ] && [ ! -L "$dir/$f" ] && is_opsbench_file "$dir/$f" "$f"; then
            rm -f "$dir/$f"
        fi
    done
    if [ -d "$dir/.launcher.lock" ] && [ ! -L "$dir/.launcher.lock" ]; then
        rm -rf "$dir/.launcher.lock"
    fi
    if [ -d "$target" ] && [ "$dir" -ef "$target" ]; then
        ok "Removed the old OpsBench files from $dir."
        return 0
    fi
    # macOS's own folder-view file is not anyone's work.
    [ "$(ls -A "$dir" 2>/dev/null)" = .DS_Store ] && rm -f "$dir/.DS_Store"
    left=$(ls -A "$dir" 2>/dev/null || true)
    if [ -z "$left" ]; then
        rmdir "$dir" 2>/dev/null && ok "Removed the old folder $dir."
    else
        warn "Removed the old OpsBench files from $dir, but kept the folder: it holds other things OpsBench did not put there ($(printf '%s\n' "$left" | head -n 5 | tr '\n' ' ' | sed 's/ $//'))."
    fi
}

# The old login item (macOS), found by its label, only at its own file name.
remove_old_login_item() {
    local agent a
    agent=""
    [ -n "$OLD_DIR" ] && agent=$(state_get_file "$OLD_DIR/$STATE_FILE_NAME" LAUNCH_AGENT)
    # Read by read_carry_over, for when the old state file is already gone (a clean reinstall into
    # the old folder empties it before the download).
    [ -n "$agent" ] || agent="$OLD_LOGIN_AGENT"
    for a in "$agent" "$LAUNCH_AGENTS_DIR/$LOGIN_AGENT_LABEL.plist"; do
        [ -n "$a" ] || continue
        case "$a" in
            */"$LOGIN_AGENT_LABEL.plist") ;;
            *) continue ;;
        esac
        if [ -f "$a" ] && grep -q "$LOGIN_AGENT_LABEL" "$a" 2>/dev/null; then
            rm -f "$a"
            note "Removed the old login item $a."
        fi
    done
}

# The install id of the old app: from install.json in the safety copy just made, else read from
# the old app container while it runs. Empty when it cannot be told; then no lab container is
# removed here (the app removes its own left-over labs when it starts).
find_old_install_id() {
    local json="" id=""
    if [ -n "$BACKUP_FILE" ] && [ -f "$BACKUP_FILE" ]; then
        json=$(tar -xzOf "$BACKUP_FILE" ./install.json 2>/dev/null || true)
    fi
    if [ -z "$json" ] && [ -n "$OLD_APP_CONTAINER" ] && [ "$OLD_STATE" = running ]; then
        json=$(docker_quiet 20 exec "$OLD_APP_CONTAINER" cat /data/install.json)
    fi
    id=$(printf '%s' "$json" | tr -d '\n\r' | sed -n 's/.*"install_id"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F-]*\)".*/\1/p')
    # Only a plain id (a UUID) is ever put into a Docker filter.
    case "$id" in
        ''|*[!0-9a-fA-F-]*) id="" ;;
    esac
    [ "${#id}" -eq 36 ] || id=""
    OLD_INSTALL_ID="$id"
}

# Remove the lab containers the old app started: label devops-labs.lab AND this install's id. Labs
# of any other OpsBench on this computer carry another id and are never listed. -v takes the
# containers' unnamed volumes with them, as the app does when a lab ends. $1 = networks also removes
# this install's lab networks and the labs' scratch volumes (needed only when the progress is
# deleted too: the new app then has a new id and would never clean them up; otherwise the app does
# it when it starts). A scratch volume carries the same two labels; the data volume carries neither,
# and a volume rm without force is refused while anything still uses it.
remove_own_labs() {
    local ids nets net vols vol gone=0
    [ -n "$OLD_INSTALL_ID" ] || return 0
    ids=$(docker_quiet 30 ps -aq --filter "label=$LAB_LABEL" --filter "label=$INSTALL_LABEL=$OLD_INSTALL_ID")
    if [ -n "$ids" ]; then
        # shellcheck disable=SC2086 # one id per word, on purpose
        with_timeout 300 docker rm -f -v $ids >/dev/null 2>&1 || true
        note "Removed $(printf '%s\n' "$ids" | wc -l | tr -d ' ') old lab container(s)."
    fi
    [ "${1:-}" = networks ] || return 0
    nets=$(docker_quiet 30 network ls -q --filter "label=$LAB_LABEL" --filter "label=$INSTALL_LABEL=$OLD_INSTALL_ID")
    for net in $nets; do
        with_timeout 30 docker network rm "$net" >/dev/null 2>&1 || true
    done
    vols=$(docker_quiet 30 volume ls -q --filter "label=$LAB_LABEL" --filter "label=$INSTALL_LABEL=$OLD_INSTALL_ID")
    for vol in $vols; do
        [ "$vol" = "$DATA_VOLUME" ] && continue
        if with_timeout 60 docker volume rm "$vol" >/dev/null 2>&1; then
            gone=$((gone + 1))
        fi
    done
    [ "$gone" -gt 0 ] && note "Removed $gone old lab scratch volume(s)."
    return 0
}

# The safety copy is made with the old app stopped, so nothing writes to the progress while it is
# read. Only the old app containers that were running are stopped (not removed), and start_old_app
# starts them again when the copy fails, so a failed copy still changes nothing.
stop_old_app() {
    local running id
    STOPPED_FOR_COPY=""
    [ -n "$OLD_CONTAINERS" ] || return 0
    running=" $(docker_quiet 30 ps -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT" | tr '\n' ' ') "
    for id in $OLD_CONTAINERS; do
        case "$running" in
            *" $id "*) STOPPED_FOR_COPY="${STOPPED_FOR_COPY:+$STOPPED_FOR_COPY }$id" ;;
        esac
    done
    [ -n "$STOPPED_FOR_COPY" ] || return 0
    # shellcheck disable=SC2086 # one id per word, on purpose
    if with_timeout 120 docker stop $STOPPED_FOR_COPY >/dev/null 2>&1; then
        note "Stopped the old app for the copy of the progress: $STOPPED_FOR_COPY"
    else
        note "docker stop $STOPPED_FOR_COPY failed; the copy is made while it runs."
    fi
    return 0
}

start_old_app() {
    [ -n "$STOPPED_FOR_COPY" ] || return 0
    # shellcheck disable=SC2086 # one id per word, on purpose
    if with_timeout 120 docker start $STOPPED_FOR_COPY >/dev/null 2>&1; then
        note "Started the old app again: $STOPPED_FOR_COPY"
        OLD_APP_BACK=yes
    else
        note "docker start $STOPPED_FOR_COPY failed"
        OLD_APP_BACK=no
    fi
    STOPPED_FOR_COPY=""
    return 0
}

# A clean reinstall into the old folder (OPSB-63): the old settings files are copied to a private
# folder (mode 700) before the new .env is written, and put back if the installer stops before the
# new app is here, so the old app and its launcher work as before. The copy is never printed.
OLD_SETTINGS_FILES=".env compose.yaml $STATE_FILE_NAME"
SAVED_OLD_SETTINGS=""
save_old_settings() {
    local dir="$1" keep f
    keep="$dir/.opsbench-before-reinstall"
    if [ -L "$keep" ]; then rm -f "$keep"; else rm -rf "$keep"; fi
    (umask 077 && mkdir "$keep") || return 1
    for f in $OLD_SETTINGS_FILES; do
        if [ -f "$dir/$f" ] && [ ! -L "$dir/$f" ]; then
            # A copy that could not be finished is not left behind (it may hold the old .env).
            (umask 077 && cp "$dir/$f" "$keep/$f") || { rm -rf "$keep"; return 1; }
        fi
    done
    SAVED_OLD_SETTINGS="$keep"
    note "Kept a private copy of the old settings in $keep until the new version is in place."
}

# Only what must not be read by the new install: the settings (.env, .env.example) and the state
# file. A .env holding a licence key that could not be carried over stays (as remove_old_folder_files).
remove_old_settings_files() {
    local dir="$1" f
    for f in .env .env.example "$STATE_FILE_NAME"; do
        if [ "$f" = .env ] && [ -z "$CARRY_KEY" ] && [ -f "$dir/$f" ] \
            && grep -Eq 'DEVOPS_LABS_LICENSE_KEY[[:space:]]*=[[:space:]]*[^[:space:]]' "$dir/$f" 2>/dev/null; then
            continue
        fi
        if [ -f "$dir/$f" ] && [ ! -L "$dir/$f" ] && is_opsbench_file "$dir/$f" "$f"; then
            rm -f "$dir/$f"
        fi
    done
    return 0
}

# The installer stopped before the new app was here: the old settings go back where they were.
restore_old_settings() {
    local dir f
    [ -n "$SAVED_OLD_SETTINGS" ] && [ -d "$SAVED_OLD_SETTINGS" ] || return 0
    dir=$(dirname "$SAVED_OLD_SETTINGS")
    for f in $OLD_SETTINGS_FILES; do
        if [ -f "$SAVED_OLD_SETTINGS/$f" ] && [ ! -L "$dir/$f" ]; then
            cat "$SAVED_OLD_SETTINGS/$f" > "$dir/$f" 2>/dev/null || true
        fi
    done
    chmod 600 "$dir/.env" 2>/dev/null || true
    rm -rf "$SAVED_OLD_SETTINGS"
    SAVED_OLD_SETTINGS=""
    note "Put the old settings back."
    return 0
}

# The new app is here: the copy is no longer needed.
discard_old_settings() {
    [ -n "$SAVED_OLD_SETTINGS" ] || return 0
    rm -rf "$SAVED_OLD_SETTINGS"
    SAVED_OLD_SETTINGS=""
    return 0
}

# The destructive half of a clean reinstall, run by start_stack only once the new app has been
# downloaded (OPSB-63): until then the old app is only stopped, and a failure starts it again.
finish_old_clean_up() {
    [ "$CLEAN_UP_PENDING" = 1 ] || return 0
    clean_old_install "$INSTALL_DIR"
    [ "$REINSTALL_MODE" = wipe ] && delete_data_volume
    discard_old_settings
    CLEAN_UP_PENDING=0
    # The old app containers are gone now: nothing to start again.
    STOPPED_FOR_COPY=""
    return 0
}

# Stop and remove the old app container and its own lab containers, the old launcher, login item
# and folder files. The data volume is not touched here. The old folder's files are removed here
# only when it is not the new install folder (that one was emptied before the download).
clean_old_install() {
    local target="$1" nets net
    say "Cleaning up the old install"
    # Read before the safety copy, while the old app still ran; read again only when it was not found.
    [ -n "$OLD_INSTALL_ID" ] || find_old_install_id
    if [ -n "$OLD_CONTAINERS" ]; then
        # shellcheck disable=SC2086 # one id per word, on purpose
        if with_timeout 180 docker rm -f $OLD_CONTAINERS >/dev/null 2>&1; then
            note "Removed the old app container(s): $OLD_CONTAINERS"
            # Gone for good: nothing for on_install_exit to start again if the installer stops now.
            STOPPED_FOR_COPY=""
            ok "Stopped the old OpsBench."
        else
            note "docker rm -f $OLD_CONTAINERS failed"
            warn "The old OpsBench could not be stopped; the new one replaces it."
        fi
    fi
    if [ "$REINSTALL_MODE" = wipe ]; then
        remove_own_labs networks
    else
        remove_own_labs
    fi
    # The app's own network (devops-labs_default); Docker refuses to remove one still in use.
    nets=$(docker_quiet 30 network ls -q --filter "label=com.docker.compose.project=$COMPOSE_PROJECT")
    for net in $nets; do
        with_timeout 30 docker network rm "$net" >/dev/null 2>&1 || true
    done
    remove_launcher_entries
    remove_old_login_item
    if [ -n "$OLD_DIR" ] && ! { [ -d "$target" ] && [ "$OLD_DIR" -ef "$target" ]; }; then
        remove_old_folder_files "$OLD_DIR" "$target"
    fi
    return 0
}

delete_data_volume() {
    # Never without the safety copy: when the volume was not seen (so no copy was made), it is not
    # deleted either, even if Docker would answer now.
    if [ "$HAS_VOLUME" != 1 ]; then
        return 0
    fi
    if [ -z "$BACKUP_FILE" ] || [ ! -s "$BACKUP_FILE" ]; then
        note "No safety copy: the volume $DATA_VOLUME was not deleted."
        warn "There is no safety copy of your progress, so your old progress was not deleted."
        return 0
    fi
    if with_timeout 120 docker volume rm "$DATA_VOLUME" >/dev/null 2>&1; then
        note "Deleted the volume $DATA_VOLUME."
        ok "Deleted your old progress.${BACKUP_FILE:+ A copy is in $BACKUP_FILE.}"
    else
        note "docker volume rm $DATA_VOLUME failed (a container still uses it)."
        warn "Your old progress could not be deleted (it is still in use), so it stays."
    fi
}

# Act on the choice. Runs before anything is downloaded or written.
apply_reinstall_mode() {
    local target from
    case "$REINSTALL_MODE" in
        upgrade)
            if [ -n "$HOME_OVERRIDE" ]; then
                target="$HOME_OVERRIDE"
            elif [ -n "$OLD_DIR" ]; then
                target="$OLD_DIR"
            else
                target="$INSTALL_DIR"
            fi
            from="$OLD_DIR"
            [ -n "$from" ] && [ "$from" != "$target" ] && read_carry_over "$from"
            use_install_dir "$target"
            write_carry_over
            note "Upgrading in $INSTALL_DIR"
            ok "Upgrading OpsBench. Your progress is kept."
            ;;
        clean|wipe)
            target=$(clean_target)
            read_carry_over "$OLD_DIR"
            # The install id is read from inside the old app while it still runs; then it is stopped
            # so the copy is complete (OPSB-63).
            find_old_install_id
            stop_old_app
            backup_progress "$target" \
                || { start_old_app; false; } \
                || fail "The copy of your progress could not be made, so nothing was changed. Run the installer again and choose 1 (upgrade and keep everything), or email $SUPPORT."
            # The old app stays stopped but is not removed yet: signing in and downloading come
            # first, and if one of them fails the old app is started again (on_install_exit).
            # finish_old_clean_up removes it, and in choice 3 the progress, once the new app is here.
            CLEAN_UP_PENDING=1
            # Installing fresh into the old folder: only its settings go now (a fresh .env is written
            # below), after a private copy is kept. compose.yaml, the launcher and the icons stay
            # until the new install writes over them, so the old app, if it is started again, still
            # has everything it uses (restore_old_settings puts the copy back).
            # Never in the home folder itself or in a source checkout: nothing is removed from those
            # (as remove_old_folder_files).
            if [ -n "$OLD_DIR" ] && [ -d "$target" ] && [ "$OLD_DIR" -ef "$target" ] \
                && ! [ "$OLD_DIR" -ef "$HOME" ] && ! [ "$OLD_DIR" -ef / ] && ! in_source_checkout "$OLD_DIR"; then
                save_old_settings "$OLD_DIR" \
                    || { start_old_app; false; } \
                    || fail "OpsBench could not keep a copy of its old settings, so nothing was changed. Run the installer again and choose 1 (upgrade and keep everything), or email $SUPPORT."
                remove_old_settings_files "$OLD_DIR"
            fi
            use_install_dir "$target" reset
            write_carry_over
            note "Installing fresh in $INSTALL_DIR"
            if [ "$REINSTALL_MODE" = wipe ]; then
                ok "Installing fresh."
            else
                ok "Installing fresh. Your progress is kept."
            fi
            ;;
    esac
    return 0
}

# After a clean reinstall: remove the superseded copies of the images the new version uses. An
# image is removed only when its repository is, name for name, one that the new compose.yaml lists
# (and starts with ghcr.io/limanalhassan/devops-labs-), and it is not the copy the new version runs.
# A repository the new compose.yaml does not list is left alone, whatever its name looks like (a lab
# image the app downloads on first use, your own build under a similar name). Never with force, so
# an image a container still uses stays.
remove_unused_opsbench_images() {
    local refs ref id keep="" repos="" list repo tag removed=0
    refs=$(cd "$INSTALL_DIR" && docker_quiet 60 compose --profile images config --images)
    for ref in $refs; do
        case "$ref" in
            "$IMAGE_PREFIX"*) ;;
            *) continue ;;
        esac
        id=$(docker_quiet 30 image inspect --format '{{.Id}}' "$ref")
        [ -n "$id" ] && keep="$keep $id"
        # The repository is the reference without its @digest or :tag (these names have no port).
        repo="${ref%%@*}"
        repo="${repo%:*}"
        repos="$repos $repo"
    done
    if [ -z "$keep" ]; then
        note "Could not tell which images the new version uses, so no old image was removed."
        return 0
    fi
    list=$(opsbench_images)
    while IFS='|' read -r repo tag id; do
        [ -n "$id" ] || continue
        case " $repos " in
            *" $repo "*) ;;
            *) continue ;;
        esac
        case " $keep " in
            *" $id "*) continue ;;
        esac
        if [ "$tag" = "<none>" ]; then ref="$id"; else ref="$repo:$tag"; fi
        if with_timeout 120 docker rmi "$ref" >/dev/null 2>&1; then
            removed=$((removed + 1))
        fi
    done <<EOF
$list
EOF
    [ "$removed" -gt 0 ] && note "Removed $removed old OpsBench image(s) the new version does not use."
    return 0
}

# ---- the port ----------------------------------------------------------------------------------

next_free_port() {
    local port="$1" last=$(($1 + 200))
    while [ "$port" -le "$last" ]; do
        if ! port_in_use "$port"; then
            echo "$port"
            return 0
        fi
        port=$((port + 1))
    done
    return 1
}

# The port this install's OpsBench container is published on right now; empty when it is not running.
running_port() {
    [ -f "$INSTALL_DIR/compose.yaml" ] || return 0
    { (cd "$INSTALL_DIR" && with_timeout 20 docker compose port api 8080) 2>/dev/null || true; } \
        | sed -n 's/^.*:\([0-9][0-9]*\)[[:space:]]*$/\1/p' | head -n 1
}

# An existing install keeps the port in its .env (nobody is moved off 8090 by an upgrade). A new one
# tries 80 when nothing listens there (proved for real in start_stack), else 8224, else the next free
# port after it. Whatever holds port 80 is never stopped or changed.
choose_port() {
    local port
    port=$(printf '%s' "${DEVOPS_LABS_PORT:-}" | tr -d " \t\r\n\"'")
    case "$port" in
        ''|*[!0-9]*) ;;
        *)
            [ "$(env_get DEVOPS_LABS_PORT)" = "$port" ] || env_set DEVOPS_LABS_PORT "$port"
            PORT_PLAN=keep
            PORT_REASON="port $port is the one this install already uses"
            note "Keeping port $port from .env."
            return 0
            ;;
    esac
    # An older install whose .env has no port line still runs on the port compose gave it (8090):
    # that is an existing install too, and it keeps its port.
    port=$(running_port)
    if [ -n "$port" ] && [ "$port" -gt 0 ]; then
        env_set DEVOPS_LABS_PORT "$port"
        PORT_PLAN=keep
        PORT_REASON="port $port is the one this install already uses"
        note "Keeping port $port, which OpsBench already runs on."
        return 0
    fi
    if port_in_use 80; then
        port=$(next_free_port "$FALLBACK_PORT") \
            || fail "No free port from $FALLBACK_PORT on. Set DEVOPS_LABS_PORT=<free port> in $INSTALL_DIR/.env and re-run."
        PORT_PLAN=fallback
        PORT_REASON="port 80 is used by another program on this computer, so OpsBench uses port $port"
        note "Port 80 is used by another program (left alone). OpsBench will use port $port."
    else
        port=80
        PORT_PLAN=try80
        note "Port 80 looks free. OpsBench will try it first, so the address needs no port number."
    fi
    env_set DEVOPS_LABS_PORT "$port"
}

# Save a licence key in .env, as the installer always has.
save_license_key() {
    env_set DEVOPS_LABS_LICENSE_KEY "$1"
    note "License key saved in .env."
    if [ -n "$1" ]; then
        ok "Licence key saved"
    fi
}

# An app from before OpsBench accounts answered `no-key`: ask for the key, as the installer did before
# it started OpsBench. Returns 0 when a key was typed (OpsBench must restart to use it), 1 when the
# answer was empty (the app asks for the key itself when it opens). With no terminal to ask in,
# returns 2.
ask_license_key() {
    local key=""
    can_prompt || return 2
    busy_end
    prompt visible key "    Paste the licence key you were emailed (it starts with eyJ): "
    save_license_key "$key"
    chmod 600 "$INSTALL_DIR/.env" 2>/dev/null || true
    [ -n "$key" ]
}

write_env() {
    local env_file="$INSTALL_DIR/.env"
    note "Writing $env_file"
    mkdir -p "$INSTALL_DIR"
    if [ -f "$env_file" ] && grep -q "^DEVOPS_LABS_LICENSE_KEY=.." "$env_file"; then
        note "An existing .env already has a license key; keeping it. Delete it to redo."
    elif [ -n "${DEVOPS_LABS_LICENSE_KEY:-}" ]; then
        save_license_key "$DEVOPS_LABS_LICENSE_KEY"
    else
        # No key yet. An app with OpsBench accounts needs none (the learner logs in in the browser),
        # an older app asks for one: start_stack starts it first, reads /api/license, and asks for
        # the key only when the app says `no-key` (ask_license_key).
        NEED_KEY=1
        note "No licence key yet: OpsBench starts first, then the installer asks for a key only if this version of OpsBench needs one."
    fi
    # The access code that was just accepted is kept in .env too (issue #92): compose.yaml hands it
    # to the app, which signs in with it to prepare the labs itself, whatever the engine keeps its
    # own sign-in in. A pasted code used to be kept by the engine only, so the app could not use it.
    if [ -n "$ACCEPTED_TOKEN" ] && [ "$(env_get GHCR_TOKEN)" != "$ACCEPTED_TOKEN" ]; then
        env_set GHCR_TOKEN "$ACCEPTED_TOKEN"
        note "Access code saved in .env."
    fi
    chmod 600 "$env_file" 2>/dev/null || true  # chmod no-op on Windows FS; ignore.
    choose_port
}

# ---- the address, and the hosts-file name of older installs ------------------------------------

hosts_line() { printf '127.0.0.1 %s %s' "$OLD_HOSTS_NAME" "$HOSTS_MARKER"; }

# The script that edits the hosts file. The install never runs it; --uninstall runs it to remove the
# line an older version added (and the packaged installer, issue #50, may use it to add a name). It
# runs through ONE sudo call (or directly when the file is writable, as in the tests). It adds or
# removes only lines that end with the marker, keeps every other line byte for byte (a CR at the end
# included, so CRLF files stay CRLF), and writes the file in place, so its owner, permissions and
# security labels stay as they were.
#   $1 = add|remove   $2 = hosts file   $3 = the line to add   $4 = the marker
HOSTS_EDIT_SCRIPT=$(cat <<'EOS'
set -eu
# Runs as root: use the system's own tools only, never a program from the caller's PATH, and keep
# the scratch files in /tmp whatever TMPDIR says.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
mode="$1"; file="$2"; line="$3"; marker="$4"
[ -f "$file" ] || { echo "No hosts file at $file." >&2; exit 3; }
tmp=$(mktemp /tmp/opsbench-hosts.XXXXXX)
bak=$(mktemp /tmp/opsbench-hosts.XXXXXX)
trap 'rm -f "$tmp" "$bak"' EXIT
# Our lines, with any CR and trailing spaces taken off.
ours=$(awk -v m="$marker" '{ l = $0; sub(/\r$/, "", l); sub(/[ \t]+$/, "", l)
    n = length(l) - length(m); if (n > 0 && substr(l, n + 1) == m) print l }' "$file")
if [ "$mode" = add ] && [ "$ours" = "$line" ]; then
    exit 0
fi
if [ "$mode" = remove ] && [ -z "$ours" ]; then
    exit 0
fi
# A copy of the file as it is now, to put back if the write below goes wrong.
cat "$file" > "$bak"
cmp -s "$file" "$bak" || { echo "Could not copy $file; nothing was changed." >&2; exit 4; }
# Every other line, unchanged.
awk -v m="$marker" '{ l = $0; sub(/\r$/, "", l); sub(/[ \t]+$/, "", l)
    n = length(l) - length(m); if (n > 0 && substr(l, n + 1) == m) next; print }' "$file" > "$tmp"
if [ "$mode" = add ]; then
    eol=""
    if head -n 1 "$file" | grep -q "$(printf '\r')\$"; then eol=$(printf '\r'); fi
    printf '%s%s\n' "$line" "$eol" >> "$tmp"
fi
# The new file must have every line of the old one except ours (plus the one added). If the count
# is off (a full disk cut the scratch file short), stop before touching the hosts file.
was=$(awk 'END { print NR }' "$file")
gone=$(awk -v m="$marker" '{ l = $0; sub(/\r$/, "", l); sub(/[ \t]+$/, "", l)
    n = length(l) - length(m); if (n > 0 && substr(l, n + 1) == m) c++ } END { print c + 0 }' "$file")
want=$((was - gone))
[ "$mode" = add ] && want=$((want + 1))
if [ "$(awk 'END { print NR }' "$tmp")" != "$want" ]; then
    echo "The new hosts file did not come out right; nothing was changed." >&2
    exit 4
fi
# Write in place (owner, permissions and labels stay). Ctrl-C cannot stop it half way, and if the
# write fails or the result differs from what was meant, the old content goes back.
trap '' INT TERM HUP
if ! cat "$tmp" > "$file" || ! cmp -s "$tmp" "$file"; then
    cat "$bak" > "$file" 2>/dev/null || true
    echo "Could not write $file; it was put back as it was." >&2
    exit 4
fi
# macOS caches names; forget the old answer for this one.
if [ "$(id -u)" = 0 ] && [ "$(uname -s)" = Darwin ]; then
    dscacheutil -flushcache 2>/dev/null || true
    killall -HUP mDNSResponder 2>/dev/null || true
fi
EOS
)

# The hosts-file edit itself, for a caller that already has the rights to write the file (root, a
# packaged installer that runs as administrator, or a test file that can be written). It never asks
# for anything. $1 = add|remove.
hosts_edit_with_rights() {
    /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$1" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER"
}

# Gets the rights (sudo) and runs the same edit as root (used by --uninstall only). $1 = add|remove,
# $2 = 1 to go through sudo (0 = hosts_edit_with_rights), $3 = 1 for sudo without asking (fails if
# it would ask), $4 = the words sudo asks for the password with.
#
# sudo asks for the password ITSELF, on the terminal: the installer never reads, holds or passes on
# the computer password (no variable, no pipe, nothing a trace or a process list could show). That
# also keeps what sudo already does well: Touch ID where it is set up, its own three tries and its
# delay after a wrong one, its time limit, and the rules of the system's sudoers policy. sudo's
# stdin is /dev/null, so under `curl | bash` it can never read the rest of the script as an answer.
SUDO_ASK_REMOVE="    Your password for this computer (it is not shown as you type): "
hosts_edit() {
    local mode="$1" use_sudo="$2" nonint="${3:-0}" ask="${4:-$SUDO_ASK_REMOVE}"
    if [ "$use_sudo" != 1 ]; then
        hosts_edit_with_rights "$mode"
        return
    fi
    # Administrator rights are for the system hosts file only, never for a path from the environment.
    if [ "$HOSTS_FILE" != "$SYSTEM_HOSTS_FILE" ]; then
        return 1
    fi
    if [ "$nonint" = 1 ]; then
        sudo -n /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$mode" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER" </dev/null
    else
        sudo -p "$ask" \
            /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$mode" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER" </dev/null
    fi
}

# Lines ending in the marker, CR and trailing spaces taken off.
hosts_marked_lines() {
    [ -f "$HOSTS_FILE" ] || return 0
    awk -v m="$HOSTS_MARKER" '{ l = $0; sub(/\r$/, "", l); sub(/[ \t]+$/, "", l)
        n = length(l) - length(m); if (n > 0 && substr(l, n + 1) == m) print l }' "$HOSTS_FILE"
}
hosts_has_line() { [ "$(hosts_marked_lines)" = "$(hosts_line)" ]; }

# Does a line in the hosts file send OLD_HOSTS_NAME to this computer? Any line that is not commented
# out, whose address is 127.0.0.1 and whose names include the name, so a line whose spacing or
# comment was edited by hand counts too. Without such a line the name would be looked up on the
# internet, so the app must not answer to it.
hosts_maps_old_name() {
    [ -f "$HOSTS_FILE" ] || return 1
    awk -v n="$OLD_HOSTS_NAME" '{ l = $0; sub(/\r$/, "", l); sub(/#.*/, "", l)
        k = split(l, f, /[ \t]+/); a = ""; found = 0
        for (i = 1; i <= k; i++) { if (f[i] == "") continue; if (a == "") { a = f[i]; continue }; if (tolower(f[i]) == n) found = 1 }
        if (a == "127.0.0.1" && found) { hit = 1; exit } } END { exit hit ? 0 : 1 }' "$HOSTS_FILE"
}

# Enter (or "yes") = go ahead; S = skip. No answer within 10 minutes, or no terminal = skip.
ask_enter_or_skip() {
    local intro="$1" ans=""
    echo
    printf '%s\n' "$intro" | fold -s -w 96 | sed 's/^/    /'
    if [ -t 0 ]; then
        read -r -t 600 -p "    > " ans || ans=S
    else
        printf '    > ' >&2
        { read -r -t 600 ans </dev/tty; } 2>/dev/null || ans=S
    fi
    case "$ans" in
        s|S|skip|Skip|SKIP|n|N|no|No|NO) return 1 ;;
    esac
    return 0
}

# Adds $1 to DEVOPS_LABS_ALLOWED_HOSTS in .env (a comma-separated list), keeping the names already
# there. The app answers to every name in it.
allowed_hosts_add() {
    local name="$1" list
    list=$(env_get DEVOPS_LABS_ALLOWED_HOSTS)
    case ",$list," in
        *",$name,"*) return 0 ;;
    esac
    env_set DEVOPS_LABS_ALLOWED_HOSTS "${list:+$list,}$name"
}

# Takes $1 out of DEVOPS_LABS_ALLOWED_HOSTS in .env; the other names stay.
allowed_hosts_remove() {
    local name="$1" list kept="" n
    list=$(env_get DEVOPS_LABS_ALLOWED_HOSTS)
    case ",$list," in
        *",$name,"*) ;;
        *) return 0 ;;
    esac
    # Split at the commas by hand: an unquoted $list would also expand a name such as * into the
    # names of the files in the current folder.
    list="$list,"
    while [ -n "$list" ]; do
        n="${list%%,*}"
        list="${list#*,}"
        [ -n "$n" ] && [ "$n" != "$name" ] && kept="${kept:+$kept,}$n"
    done
    if [ -n "$kept" ]; then
        env_set DEVOPS_LABS_ALLOWED_HOSTS "$kept"
    else
        env_unset DEVOPS_LABS_ALLOWED_HOSTS
    fi
}

# The address is http://opsbench.localhost (issue #96): nothing is added to the hosts file and
# nothing is asked. Two cases are kept as they were:
#   - a name the learner set in .env themselves (DEVOPS_LABS_PUBLIC_HOST) wins;
#   - an older install whose hosts file still sends OLD_HOSTS_NAME to 127.0.0.1 keeps answering at
#     it: the name moves from DEVOPS_LABS_PUBLIC_HOST to DEVOPS_LABS_ALLOWED_HOSTS, so the app still
#     accepts it while the launcher and the printed address move to opsbench.localhost. The hosts
#     line is never removed on upgrade. Only while that line is there: once it is gone, a later run
#     takes the name back out (names the learner added stay).
setup_friendly_name() {
    note "Choosing the address OpsBench opens at"
    local current
    current=$(env_get DEVOPS_LABS_PUBLIC_HOST)
    if [ -n "$current" ] && [ "$current" != "$OLD_HOSTS_NAME" ] && [ "$current" != "$DEFAULT_PUBLIC_HOST" ] \
        && [ "$current" != "$(state_get PUBLIC_HOST)" ]; then
        NAME_REASON="you set the name $current in .env"
        note "Keeping your own name $current from .env."
        return 0
    fi
    if hosts_maps_old_name; then
        allowed_hosts_add "$OLD_HOSTS_NAME"
        state_add ALLOWED_HOST "$OLD_HOSTS_NAME"
        note "The name $OLD_HOSTS_NAME an older version set up keeps working; the hosts file is left as it is."
    elif [ -n "$(state_get ALLOWED_HOST)" ]; then
        # The line is gone (removed by hand): the name now means a computer on the internet.
        allowed_hosts_remove "$(state_get ALLOWED_HOST)"
        state_remove ALLOWED_HOST
        note "The hosts-file line for $OLD_HOSTS_NAME is gone, so OpsBench no longer answers at that name."
    fi
    if [ -n "$current" ]; then
        env_unset DEVOPS_LABS_PUBLIC_HOST
    fi
    NAME_REASON="names ending in .localhost reach this computer by themselves"
    note "OpsBench opens at $DEFAULT_PUBLIC_HOST; nothing is added to the hosts file."
}

# ---- start ------------------------------------------------------------------------------------

# Start the api on $1 and wait up to $2 seconds for /healthz on this computer. Fails early when the
# app answers inside its container but not on the port: the runtime is not passing the port through
# (rootless engines and some VMs refuse ports below 1024 even when nothing else uses them).
start_api_and_wait() {
    local port="$1" budget="$2" start inside_ok=0
    (cd "$INSTALL_DIR" && to_log docker compose up -d --force-recreate api) || return 1
    start=$SECONDS
    while [ $((SECONDS - start)) -lt "$budget" ]; do
        if curl -fsS --max-time 2 "http://127.0.0.1:$port/healthz" 2>/dev/null | grep -q '"ok"'; then
            return 0
        fi
        if (cd "$INSTALL_DIR" && with_timeout 10 docker compose exec -T api python3 -c \
            'import urllib.request; urllib.request.urlopen("http://127.0.0.1:8080/healthz", timeout=2)') >/dev/null 2>&1; then
            inside_ok=$((inside_ok + 1))
            [ "$inside_ok" -ge 6 ] && return 1
        fi
        sleep 2
    done
    return 1
}

# An upgrade: the lab images already on this computer are brought up to the new version too, before
# the new app starts. The app and its lab images are released together and nothing checks one against
# the other, so a new app would otherwise run its lessons in old lab images until its own update
# check has fetched them (a minute after it starts, when "Prepare labs in the background" is on; never
# when it is off or paused). Only images that are here already, with the tag the new app uses, are
# fetched: a new install has none, so it fetches nothing here. A failure is not fatal (the app's
# update check tries again); the engine's output goes to the log.
refresh_present_labs() {
    local refs ref app="" tag list repo itag id n=0 failed=0
    refs=$(cd "$INSTALL_DIR" && docker_quiet 60 compose --profile images config --images)
    for ref in $refs; do
        case "$ref" in
            "${IMAGE_PREFIX}api:"*) app="$ref" ;;
        esac
    done
    if [ -z "$app" ]; then
        note "Could not tell which version the new app is, so no lab image was refreshed (the app's update check does it)."
        return 0
    fi
    tag="${app##*:}"
    list=$(opsbench_images)
    while IFS='|' read -r repo itag id; do
        [ -n "$id" ] || continue
        [ "$itag" = "$tag" ] || continue
        [ "$repo:$itag" = "$app" ] && continue
        n=$((n + 1))
        # stdin from /dev/null: the loop reads its list on stdin, and the engine must not take it.
        to_log docker pull "$repo:$itag" </dev/null || failed=$((failed + 1))
    done <<EOF
$list
EOF
    if [ "$n" -gt 0 ]; then
        note "Refreshed the $n lab image(s) already on this computer ($failed could not be fetched; the app's update check tries those again)."
    fi
    return 0
}

# Can the app fetch lab images by itself? Since issue #92 it signs in with the access code from .env,
# which compose.yaml passes to it (GHCR_TOKEN): then it can, whatever the engine keeps its own sign-in
# in. Without the code in .env (or with a compose.yaml that does not pass it on) the app falls back to
# the engine's saved sign-in, which it can only read from ~/.docker/config.json (compose.yaml mounts
# that one file), and only when the engine keeps it there. Docker Desktop and Rancher Desktop usually
# keep it in the system's keychain instead ("credsStore" in that file), which the app cannot reach:
# its downloads would then never start, and a new install would have no lab at all. So in that case,
# unless the file holds a sign-in for ghcr.io and names no credential store, the installer fetches
# every lab image itself, as it always did. Only the shape of the file is looked at; nothing of it is
# kept.
compose_passes_code() {
    grep -Eq '^[[:space:]]*-[[:space:]]*GHCR_TOKEN=[$][{]GHCR_TOKEN' "$INSTALL_DIR/compose.yaml" 2>/dev/null
}

# An install pinned to one app version (DEVOPS_LABS_VERSION in .env, anything but the moving "0" or
# "latest") may run an app from before issue #92, which ignores the code it is handed: it is not
# counted on, and the answer comes from the shape of config.json as before.
app_version_pinned() {
    case "$(env_get DEVOPS_LABS_VERSION)" in
        ''|0|latest) return 1 ;;
    esac
    return 0
}

app_can_fetch_labs() {
    if [ -n "$(env_get GHCR_TOKEN)" ] && compose_passes_code && ! app_version_pinned; then return 0; fi
    local file="$HOME/.docker/config.json" flat
    [ -f "$file" ] && [ -r "$file" ] || return 1
    flat=$(tr -d ' \t\r\n' < "$file" 2>/dev/null) || return 1
    case "$flat" in
        *'"credsStore":""'*) ;;
        *'"credsStore":'*) return 1 ;;
    esac
    if printf '%s' "$flat" | grep -Eq '"credHelpers":\{[^{}]*ghcr\.io'; then return 1; fi
    printf '%s' "$flat" | grep -Eq '"[^"]*ghcr\.io[^"]*":\{[^{}]*"auth":"[^"]+"'
}

# GET /api/license on $1, flattened to one line (no spaces or line ends). Tries for up to 60 seconds,
# each try capped at 2 seconds so a slow or hung API does not use the whole time on one call (the
# first start after a fresh download can take a while). Prints nothing when it never answered.
read_license_status() {
    local port="$1" tries=0 status=""
    note "(polling http://localhost:$port/api/license)"
    while [ $tries -lt 30 ]; do
        status=$(curl -fsS --max-time 2 "http://localhost:$port/api/license" 2>/dev/null | tr -d ' \n' || true)
        [ -n "$status" ] && break
        sleep 2
        tries=$((tries + 1))
    done
    printf '%s' "$status"
}

# One text field ($1) of the flattened /api/license answer ($2), or nothing.
license_field() {
    printf '%s' "$2" | sed -n "s/.*\"$1\":\"\\([^\"]*\\)\".*/\\1/p"
}

# What the installer does with the kind /api/license answered ($1), its source ($2: account or key)
# on port $3. Sets LICENSE_NOTE (the app asks for a key) or ACCOUNT_NOTE (the learner finishes in the
# browser: logging in, moving the account). A kind it does not know stops OpsBench (stop_and_fail).
handle_license_kind() {
    local kind="$1" source="$2" port="$3"
    case "$kind" in
        licensed)
            note "License is active."
            ;;
        no-key|refused)
            # The app has its own enter-a-key screen (design section 14), so it keeps running: this
            # is how a reinstall that carried over an older key ends, and the progress is safe.
            if [ "$kind" = no-key ]; then
                LICENSE_NOTE="OpsBench needs your licence key: it asks for it when it opens. Paste the key you were emailed and press Activate. No key yet? Email $SUPPORT."
            else
                LICENSE_NOTE="Your licence key was not accepted (keys from before this version no longer work). OpsBench asks for a key when it opens: paste the new key you were emailed and press Activate. No new key yet? Email $SUPPORT."
            fi
            note "$LICENSE_NOTE"
            ;;
        expired-grace)
            # Older apps only: grace days were removed, so this app never reports it.
            warn "Your licence has expired. Email $SUPPORT to renew."
            ;;
        expired-blocked)
            stop_and_fail "Your licence has expired. Email $SUPPORT to renew it, then paste the new key into OpsBench (or put it in $INSTALL_DIR/.env) and run the installer again."
            ;;
        # OpsBench accounts (docs/ACCOUNTS_DESIGN.md 4): OpsBench is ready, the page in the browser
        # explains the rest. None of these stops OpsBench.
        logged-out)
            ACCOUNT_NOTE="OpsBench opens in your browser. Log in with the email address your invitation was sent to and the temporary password in that email."
            note "Not logged in yet. $ACCOUNT_NOTE"
            ;;
        no-computer-id)
            ACCOUNT_NOTE="This computer's id could not be read, so OpsBench cannot check your account. Open OpsBench from the launcher; if the page still says so, email $SUPPORT and attach the install log."
            note "Logged in, but OpsBench has no computer id. $ACCOUNT_NOTE"
            ;;
        on-another-computer)
            ACCOUNT_NOTE="Your account is in use on another computer. The page in your browser offers to move it to this computer, or says how to contact $SUPPORT."
            note "$ACCOUNT_NOTE"
            ;;
        activation-pending)
            if [ "$source" = account ]; then
                ACCOUNT_NOTE="You are logged in. OpsBench needs the internet once to finish setting up your account: connect to the internet and the page in your browser carries on by itself."
                note "Logged in, waiting for the internet. $ACCOUNT_NOTE"
            else
                note "Unexpected license state '$kind' (source '$source') from http://localhost:$port/api/license"
                stop_and_fail "OpsBench answered in a way this installer does not know. Email $SUPPORT and attach the install log."
            fi
            ;;
        "")
            note "The API never responded on http://localhost:$port/api/license after 60s."
            stop_and_fail "OpsBench started but did not answer within a minute. Run the installer again; if it happens again, email $SUPPORT and attach the install log."
            ;;
        *)
            note "Unexpected license state '$kind' from http://localhost:$port/api/license"
            stop_and_fail "OpsBench answered in a way this installer does not know. Email $SUPPORT and attach the install log."
            ;;
    esac
}

start_stack() {
    # Lab containers this install's app started are removed BEFORE the pull+recreate, so no running
    # lesson keeps a stale image alive (a learner upgrading would otherwise see the new API talking
    # to an old Gitea sidecar or workspace-terraform until they "End lab"). Only labs stamped with
    # this install's id (label devops-labs.install) are touched: the labs of another OpsBench on
    # the same computer stay. When the id cannot be told (the old app is not running), nothing is
    # removed here; the app removes its own left-over labs and their networks when it starts.
    note "Stopping any running lab containers (so the upgrade actually takes effect)"
    [ -n "$OLD_INSTALL_ID" ] || find_old_install_id
    remove_own_labs

    # Only the app's image by default: since v0.13.0 the app prepares the lab images itself, in the
    # background (api/devops_labs/downloads.py), the lab the learner opens first, signing in with the
    # access code from .env. Lab images that are already here (an upgrade) are refreshed too, see
    # refresh_present_labs. When the app cannot sign in for them (app_can_fetch_labs: no code in .env
    # and no sign-in it can read), or with DEVOPS_LABS_PRELOAD_LABS=1, every lab image is pulled
    # here, as before. The engine's raw output (image names, megabytes) goes to the log; the screen
    # shows one line.
    local pull_what="api" pull_rc=0 preload=0 images_before
    # What is here before the downloads, so the copies they replace can be removed afterwards (OPSB-21).
    images_before=$(opsbench_images)
    if [ "${DEVOPS_LABS_PRELOAD_LABS:-0}" = 1 ]; then
        preload=1
    elif ! app_can_fetch_labs; then
        preload=1
        note "The app cannot be counted on to sign in with the access code (none in .env, compose.yaml does not pass it on, or .env pins an app version), and the engine keeps its ghcr.io sign-in where the app cannot read it (a credential store, or no entry in ~/.docker/config.json), so the installer fetches every lab image itself."
    fi
    if [ "$preload" = 1 ]; then
        busy_start "Getting OpsBench and all its labs ready (this can take a while)..."
        (cd "$INSTALL_DIR" && to_log docker compose --profile images pull) || pull_rc=$?
        pull_what="every image"
    else
        busy_start "Getting OpsBench ready..."
        (cd "$INSTALL_DIR" && to_log docker compose pull api) || pull_rc=$?
    fi
    if [ "$pull_rc" != 0 ]; then
        note "docker compose pull ($pull_what) failed with exit code $pull_rc"
        fail "OpsBench could not be fetched. Check the internet connection and run the installer again (what was already fetched is kept). If it says the access code was refused, paste the newest one from your email. The install log has the details."
    fi
    [ "$preload" = 1 ] || refresh_present_labs
    # A clean reinstall removes the old app (stopped since the safety copy) only now that the new one
    # is here (OPSB-63).
    finish_old_clean_up

    # --force-recreate: if a previous install left an api container around with
    # a stale port mapping OR an older image id, docker compose up alone would
    # just start it again with the old binding. Force-recreate ensures the
    # current .env + freshly-pulled image win.
    note "Starting the stack"
    if [ "$PORT_PLAN" = try80 ]; then
        if start_api_and_wait 80 90; then
            PORT_REASON="port 80 was free, so the address needs no port number"
            note "OpsBench answers on port 80."
        else
            local fallback
            note "Port 80 cannot be used on this computer (another program has it, or the container runtime does not allow it). Nothing else was changed."
            (cd "$INSTALL_DIR" && to_log docker compose down) || true
            fallback=$(next_free_port "$FALLBACK_PORT") \
                || fail "OpsBench found no free port on this computer (tried $FALLBACK_PORT and the 200 after it). Set DEVOPS_LABS_PORT=<free port> in $INSTALL_DIR/.env and run the installer again."
            env_set DEVOPS_LABS_PORT "$fallback"
            PORT_REASON="port 80 could not be used on this computer, so OpsBench uses port $fallback"
            note "Using port $fallback instead."
            (cd "$INSTALL_DIR" && to_log docker compose up -d --force-recreate api) \
                || fail "OpsBench did not start. Run the installer again; if it happens again, email $SUPPORT and attach the install log."
        fi
    else
        (cd "$INSTALL_DIR" && to_log docker compose up -d --force-recreate api) \
            || fail "OpsBench did not start. Run the installer again; if it happens again, email $SUPPORT and attach the install log."
    fi

    # Free the disk the replaced versions used (OPSB-21): only OpsBench's own old copies.
    remove_replaced_copies "$images_before"
    note "Confirming the license took effect"
    local port
    # env_get strips CR, whitespace and quotes. Without this, a Windows-style line
    # ending in .env would leave an invisible \r in $port and every curl below
    # would silently fail against a malformed URL.
    port=$(env_get DEVOPS_LABS_PORT)
    # Belt-and-suspenders: port must be a reasonable positive integer.
    case "$port" in
        ''|*[!0-9]*)
            fail "The port in OpsBench's settings is not a number (DEVOPS_LABS_PORT='$port' in $INSTALL_DIR/.env). Fix it and run the installer again."
            ;;
    esac
    # The diagnosis (port mapping, the app's last 40 log lines) goes to the install log, and a bad
    # licence state leaves nothing half-running.
    stop_and_fail() {
        note "Container port mapping:"
        to_log docker port devops-labs-api-1 || true
        note "Last 40 lines of the api container log:"
        (cd "$INSTALL_DIR" && to_log docker compose logs api --tail 40) || true
        note "Tearing down the half-started stack so it doesn't sit in a broken state."
        (cd "$INSTALL_DIR" && to_log docker compose down) || true
        fail "$1"
    }
    local status kind source asked=0
    while :; do
        status=$(read_license_status "$port")
        kind=$(license_field kind "$status")
        source=$(license_field source "$status")
        # No key yet, and this app is one from before OpsBench accounts: ask for the key now, as the
        # installer did before it started OpsBench, and start OpsBench again with it. An app with
        # accounts answers `logged-out` instead, and no key is asked for.
        if [ "$kind" = no-key ] && [ "$NEED_KEY" = 1 ] && [ "$asked" = 0 ]; then
            asked=1
            # A new app answers `no-key` instead of `logged-out` when it has no computer id: say why
            # an account cannot be used, so a learner with an invitation is not left guessing.
            if printf '%s' "$status" | grep -q '"accounts":true'; then
                warn "This computer's id could not be read, so logging in to an OpsBench account does not work here yet. If you have a licence key, paste it below; if not, press Enter and email $SUPPORT."
            fi
            local ask_rc=0
            ask_license_key || ask_rc=$?
            # With no terminal to ask in, OpsBench keeps running: it asks for the key itself when it
            # opens, and a key pasted there is kept with the progress (OPSB-63). handle_license_kind
            # below says so.
            [ "$ask_rc" = 2 ] && note "No terminal to ask for the licence key in: OpsBench asks for it when it opens."
            if [ "$ask_rc" = 0 ]; then
                busy_start "Starting OpsBench with your licence key..."
                (cd "$INSTALL_DIR" && to_log docker compose up -d --force-recreate api) \
                    || stop_and_fail "OpsBench did not start. Run the installer again; if it happens again, email $SUPPORT and attach the install log."
                continue
            fi
        fi
        break
    done
    handle_license_kind "$kind" "$source" "$port"
    compute_final_url "$port"
    busy_end "✓"
}

# The address to print and open: a name the learner set in .env, else
# opsbench.localhost, with the port unless it is 80.
compute_final_url() {
    local port="$1" host
    host=$(env_get DEVOPS_LABS_PUBLIC_HOST)
    case "$host" in
        ''|*[!A-Za-z0-9.-]*) host="$DEFAULT_PUBLIC_HOST" ;;
    esac
    FINAL_URL=$(browser_url "$host" "$port")
    if [ "$FINAL_URL" != "$(public_url "$host" "$port")" ]; then
        NAME_REASON="$NAME_REASON; Chrome and Edge are not installed and your default browser (Safari or another WebKit browser) does not open .localhost names, so the plain localhost address is used"
    fi
}

# The address for host $1 and port $2. Safari does not resolve *.localhost names (Apple's networking
# refuses them), and neither do the other browsers built on Apple's WebKit (DuckDuckGo, Orion). A Mac
# opens OpsBench in Chrome or Edge when one is installed (open_browser); only a Mac with neither,
# whose default browser is a WebKit one, opens the plain localhost address instead.
browser_url() {
    local host="$1" port="$2"
    if [ "$(detect_os)" = "macos" ] && [ "$host" != "${host%.localhost}" ] && [ -z "$(mac_browser_app)" ]; then
        case "$(mac_default_browser)" in
            ''|com.apple.safari*|com.duckduckgo.*|com.kagi.*) host=localhost ;;
        esac
    fi
    public_url "$host" "$port"
}

# The browser OpsBench opens in on a Mac: Google Chrome when installed, else Microsoft Edge (both open
# *.localhost names). Prints nothing when neither is installed: the default browser is used.
mac_browser_app() {
    local app
    for app in "Google Chrome" "Microsoft Edge"; do
        if open -Ra "$app" >/dev/null 2>&1; then
            printf '%s' "$app"
            return 0
        fi
    done
    return 0
}

mac_default_browser() {
    # The app that opens http links, e.g. com.google.chrome; empty when never changed (Safari).
    defaults read com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null \
        | awk '/LSHandlerRoleAll/ {role=$3} /LSHandlerURLScheme = http;/ {gsub(/[";]/, "", role); print role; exit}' \
        || true
}

open_browser() {
    # Auto-open the URL unless the user opted out or we're headless.
    #   DEVOPS_LABS_NO_BROWSER=1     scripted / CI installs
    #   SSH_CONNECTION / SSH_CLIENT  running over SSH, no display
    local url="$1"
    [ "${DEVOPS_LABS_NO_BROWSER:-0}" = "1" ] && return 0
    [ -n "${SSH_CONNECTION:-}${SSH_CLIENT:-}" ] && return 0
    case "$(detect_os)" in
        macos)
            local app
            app=$(mac_browser_app)
            if [ -n "$app" ]; then
                open -a "$app" "$url" >/dev/null 2>&1 || open "$url" >/dev/null 2>&1 || true
            else
                open "$url" >/dev/null 2>&1 || true
            fi
            ;;
        linux)
            { command -v xdg-open >/dev/null 2>&1 && xdg-open "$url" >/dev/null 2>&1; } || true
            ;;
        windows)
            # Git Bash / MSYS inherits `start` from cmd.
            start "" "$url" >/dev/null 2>&1 || true
            ;;
    esac
}

# ---- the launcher ------------------------------------------------------------------------------

apps_dir() {
    if [ -n "$APPS_DIR_OVERRIDE" ]; then
        printf '%s' "$APPS_DIR_OVERRIDE"
    elif [ "$(detect_os)" = macos ]; then
        printf '%s' "$HOME/Applications"
    else
        printf '%s' "${XDG_DATA_HOME:-$HOME/.local/share}/applications"
    fi
}
launcher_path() { printf '%s/opsbench-launcher.sh' "$INSTALL_DIR"; }

# The launcher's logic. Written into the install folder after a few lines that set
# OPSBENCH_HOME, OPSBENCH_RUNTIME, OPSBENCH_DOCKER_DIR, OPSBENCH_SUPPORT and OPSBENCH_FALLBACK_HOST.
# It reads the port and the name from .env every time, so it never needs rewriting when they change.
launcher_body() {
    cat <<'LAUNCHER'

# Opens OpsBench: starts the container runtime when it is not running, starts the OpsBench container,
# waits until it answers, and opens the browser. "stop" stops the OpsBench container (progress kept).
# Every wait has a time limit; on any failure the learner sees a message in plain words.
set -u
ACTION="${1:-start}"
OS="$(uname -s)"
if [ "$OPSBENCH_RUNTIME" = rancher ]; then
    RUNTIME_NAME="Rancher Desktop"
    RUNTIME_WAIT="${DEVOPS_LABS_RUNTIME_WAIT:-360}"
else
    RUNTIME_NAME="Docker"
    RUNTIME_WAIT="${DEVOPS_LABS_RUNTIME_WAIT:-240}"
fi
HEALTH_WAIT="${DEVOPS_LABS_HEALTH_WAIT:-180}"
COMPOSE_WAIT="${DEVOPS_LABS_COMPOSE_WAIT:-900}"
POLL="${DEVOPS_LABS_POLL:-2}"
# Opened from the Dock, Finder or a menu, PATH is short; add the places the runtimes put docker.
PATH="$PATH:$OPSBENCH_DOCKER_DIR:$HOME/.rd/bin:/usr/local/bin:/opt/homebrew/bin:/Applications/Docker.app/Contents/Resources/bin"
export PATH
# docker compose reads the environment before .env; .env must be the only source.
unset DEVOPS_LABS_LICENSE_KEY DEVOPS_LABS_PORT DEVOPS_LABS_PUBLIC_HOST DEVOPS_LABS_ALLOWED_HOSTS DEVOPS_LABS_VERSION \
    GHCR_TOKEN GHCR_USER OPSBENCH_MACHINE_ID

if [ -d "$OPSBENCH_HOME" ]; then
    LOG="$OPSBENCH_HOME/launcher.log"
else
    LOG="${TMPDIR:-/tmp}/opsbench-launcher.log"
fi
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$LOG" 2>/dev/null || true; }

with_timeout() {
    local secs="$1" pid ticks=0
    shift
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((secs * 5)) ]; then
            kill "$pid" 2>/dev/null
            sleep 1
            kill -9 "$pid" 2>/dev/null
            wait "$pid" 2>/dev/null
            log "gave up after ${secs}s: $*"
            return 124
        fi
        sleep 0.2
        ticks=$((ticks + 1))
    done
    wait "$pid"
}

STARTING_PID=""
# $1 = starting|info|error, $2 = the text. "starting" stays on screen until dismiss_starting.
message() {
    local kind="$1" text="$2" giveup=600
    log "message ($kind): $text"
    [ "$kind" = starting ] && giveup=$((RUNTIME_WAIT + HEALTH_WAIT + 120))
    case "$OS" in
        Darwin)
            local icon=note
            [ "$kind" = error ] && icon=stop
            local script="display dialog (item 1 of argv) with title \"OpsBench\" buttons {\"OK\"} default button \"OK\" with icon $icon giving up after $giveup"
            if [ "$kind" = starting ]; then
                osascript -e 'on run argv' -e 'activate' -e "$script" -e 'end run' "$text" >/dev/null 2>&1 &
                STARTING_PID=$!
            else
                with_timeout $((giveup + 10)) osascript -e 'on run argv' -e 'activate' -e "$script" -e 'end run' "$text" >/dev/null 2>&1
            fi
            ;;
        *)
            printf 'OpsBench: %s\n' "$text" >&2
            if [ "$kind" = starting ]; then
                command -v notify-send >/dev/null 2>&1 && with_timeout 10 notify-send -a OpsBench "OpsBench" "$text" >/dev/null 2>&1
            elif command -v zenity >/dev/null 2>&1; then
                local z=--info
                [ "$kind" = error ] && z=--error
                with_timeout "$giveup" zenity "$z" --title OpsBench --no-wrap --text "$text" >/dev/null 2>&1 \
                    || with_timeout "$giveup" zenity "$z" --title OpsBench --text "$text" >/dev/null 2>&1
            elif command -v kdialog >/dev/null 2>&1; then
                local k=--msgbox
                [ "$kind" = error ] && k=--error
                with_timeout "$giveup" kdialog --title OpsBench "$k" "$text" >/dev/null 2>&1
            elif command -v notify-send >/dev/null 2>&1; then
                with_timeout 10 notify-send -a OpsBench -u critical "OpsBench" "$text" >/dev/null 2>&1
            elif command -v xmessage >/dev/null 2>&1; then
                with_timeout "$giveup" xmessage -center "$text" >/dev/null 2>&1
            fi
            ;;
    esac
    return 0
}

dismiss_starting() {
    if [ -n "$STARTING_PID" ]; then
        kill "$STARTING_PID" 2>/dev/null
        STARTING_PID=""
    fi
    return 0
}

fail_with() {
    dismiss_starting
    log "FAILED: $1"
    message error "$1

Try opening OpsBench again. If it still does not work, email $OPSBENCH_SUPPORT and attach this file:
$LOG"
    exit 1
}

env_get() {
    local file="$OPSBENCH_HOME/.env"
    [ -f "$file" ] || return 0
    { grep "^$1=" "$file" 2>/dev/null || true; } | tail -n 1 | cut -d= -f2- | tr -d " \t\r\n\"'"
}

runtime_ready() { with_timeout 20 docker info >/dev/null 2>&1; }

start_runtime() {
    log "starting $RUNTIME_NAME"
    case "$OS" in
        Darwin)
            local first="Docker" second="Rancher Desktop"
            if [ "$OPSBENCH_RUNTIME" = rancher ]; then first="Rancher Desktop"; second="Docker"; fi
            open -g -a "$first" >>"$LOG" 2>&1 || open -g -a "$second" >>"$LOG" 2>&1
            ;;
        Linux)
            local c
            if [ "$OPSBENCH_RUNTIME" = rancher ]; then
                for c in rancher-desktop /opt/rancher-desktop/rancher-desktop; do
                    if command -v "$c" >/dev/null 2>&1; then
                        nohup "$c" >>"$LOG" 2>&1 &
                        return 0
                    fi
                done
            fi
            if systemctl --user cat docker-desktop >/dev/null 2>&1; then
                with_timeout 30 systemctl --user start docker-desktop >>"$LOG" 2>&1
                return
            fi
            # Docker Engine is a system service: starting it needs administrator rights.
            return 1
            ;;
        *)
            return 1
            ;;
    esac
}

wait_for_runtime() {
    local start=$SECONDS
    while [ $((SECONDS - start)) -lt "$RUNTIME_WAIT" ]; do
        runtime_ready && return 0
        sleep "$POLL"
    done
    return 1
}

healthy() {
    curl -fsS --max-time 3 "http://127.0.0.1:$1/healthz" 2>/dev/null | grep -q '"ok"'
}

wait_for_health() {
    local start=$SECONDS
    while [ $((SECONDS - start)) -lt "$HEALTH_WAIT" ]; do
        healthy "$1" && return 0
        sleep "$POLL"
    done
    return 1
}

mac_default_browser() {
    defaults read com.apple.LaunchServices/com.apple.launchservices.secure LSHandlers 2>/dev/null \
        | awk '/LSHandlerRoleAll/ {role=$3} /LSHandlerURLScheme = http;/ {gsub(/[";]/, "", role); print role; exit}'
}

# OpsBench opens in Google Chrome when installed, else Microsoft Edge (both open *.localhost names);
# nothing printed means neither is installed and the default browser is used.
mac_browser_app() {
    local app
    for app in "Google Chrome" "Microsoft Edge"; do
        if open -Ra "$app" >/dev/null 2>&1; then
            printf '%s' "$app"
            return 0
        fi
    done
    return 0
}

name_resolves() {
    case "$OS" in
        Darwin) dscacheutil -q host -a name "$1" 2>/dev/null | grep -q '^ip_address: 127\.0\.0\.1$' ;;
        Linux) getent ahostsv4 "$1" 2>/dev/null | grep -q '^127\.0\.0\.1[[:space:]]' ;;
        *) return 1 ;;
    esac
}

# The address from .env: http://<name> on port 80, http://<name>:<port> otherwise.
address() {
    local port host
    port=$(env_get DEVOPS_LABS_PORT)
    case "$port" in ''|*[!0-9]*) port=8090 ;; esac
    host=$(env_get DEVOPS_LABS_PUBLIC_HOST)
    case "$host" in ''|*[!A-Za-z0-9.-]*) host="$OPSBENCH_FALLBACK_HOST" ;; esac
    # A hosts-file name that is gone (removed by hand) would open a broken page: use the fallback.
    case "$host" in
        localhost|*.localhost) ;;
        *) name_resolves "$host" || host="$OPSBENCH_FALLBACK_HOST" ;;
    esac
    # Safari and the other WebKit browsers do not open *.localhost names; Chrome and Edge do.
    if [ "$OS" = Darwin ] && [ "$host" != "${host%.localhost}" ] && [ -z "$(mac_browser_app)" ]; then
        case "$(mac_default_browser)" in
            ''|com.apple.safari*|com.duckduckgo.*|com.kagi.*) host=localhost ;;
        esac
    fi
    if [ "$port" = 80 ]; then printf 'http://%s' "$host"; else printf 'http://%s:%s' "$host" "$port"; fi
}

port_of_env() {
    local port
    port=$(env_get DEVOPS_LABS_PORT)
    case "$port" in ''|*[!0-9]*) port=8090 ;; esac
    printf '%s' "$port"
}

open_url() {
    log "opening $1"
    case "$OS" in
        Darwin)
            local app
            app=$(mac_browser_app)
            if [ -n "$app" ]; then
                log "in $app"
                with_timeout 30 open -a "$app" "$1" >>"$LOG" 2>&1 || with_timeout 30 open "$1" >>"$LOG" 2>&1
            else
                with_timeout 30 open "$1" >>"$LOG" 2>&1
            fi
            ;;
        Linux) with_timeout 30 xdg-open "$1" >>"$LOG" 2>&1 ;;
        *) return 1 ;;
    esac
}

do_start() {
    local port url
    [ -f "$OPSBENCH_HOME/compose.yaml" ] \
        || fail_with "OpsBench's files are missing from $OPSBENCH_HOME. Run the OpsBench installer again to put them back."
    port=$(port_of_env)
    # The computer id an OpsBench account is tied to, read on every start and never saved
    # (opsbench_machine_id, above). compose.yaml hands it to the app.
    local have_id=0 machine_id
    if machine_id=$(opsbench_machine_id); then
        export OPSBENCH_MACHINE_ID="$machine_id"
        have_id=1
        log "computer id read"
    else
        unset OPSBENCH_MACHINE_ID
        log "This computer's id could not be read, so OpsBench starts without it (logging in to an OpsBench account will not work)."
    fi
    if runtime_ready && healthy "$port"; then
        log "already running"
        # OpsBench may have been started another way (by hand, or by an older installer) without this
        # computer's id. `docker compose up -d` changes nothing when the running container already has
        # it, and starts it again with the id when not. Never done when the id could not be read: that
        # would take the id away from a container that has it. OpsBench is already answering here, so a
        # `docker compose up -d` that goes wrong must not cost the learner the page: it is logged, and
        # the browser still opens as long as OpsBench still answers.
        if [ "$have_id" = 1 ]; then
            cd "$OPSBENCH_HOME" || fail_with "OpsBench's folder $OPSBENCH_HOME cannot be opened."
            if with_timeout "$COMPOSE_WAIT" docker compose up -d >>"$LOG" 2>&1; then
                wait_for_health "$port" || fail_with "OpsBench did not answer within $(( (HEALTH_WAIT + 59) / 60 )) minutes."
            else
                log "docker compose up -d (to pass the computer id on) did not work; OpsBench was already running"
                healthy "$port" || fail_with "OpsBench's container did not start."
            fi
        fi
    else
        message starting "OpsBench is starting. This can take a few minutes, most of all just after the computer starts. Your browser opens by itself when OpsBench is ready."
        if ! runtime_ready; then
            start_runtime || fail_with "OpsBench needs $RUNTIME_NAME to run, and it could not be started on this computer. Open $RUNTIME_NAME yourself, wait until it says it is running, then open OpsBench again."
            wait_for_runtime || fail_with "$RUNTIME_NAME did not finish starting within $(( (RUNTIME_WAIT + 59) / 60 )) minutes."
        fi
        log "runtime is ready; starting the OpsBench container"
        cd "$OPSBENCH_HOME" || fail_with "OpsBench's folder $OPSBENCH_HOME cannot be opened."
        with_timeout "$COMPOSE_WAIT" docker compose up -d >>"$LOG" 2>&1 \
            || fail_with "OpsBench's container did not start."
        wait_for_health "$port" || fail_with "OpsBench did not answer within $(( (HEALTH_WAIT + 59) / 60 )) minutes."
    fi
    dismiss_starting
    url=$(address)
    open_url "$url" || fail_with "OpsBench is running, but the browser could not be opened. Open this address in your browser: $url"
    log "done: $url"
}

do_stop() {
    if ! runtime_ready; then
        message info "OpsBench is not running."
        return 0
    fi
    cd "$OPSBENCH_HOME" || fail_with "OpsBench's folder $OPSBENCH_HOME cannot be opened."
    log "stopping"
    with_timeout 180 docker compose stop -t 60 >>"$LOG" 2>&1 || fail_with "OpsBench could not be stopped."
    message info "OpsBench has stopped. Your progress is saved. Open OpsBench again whenever you want to carry on."
}

# One launcher at a time: a second click while the first is still starting just says so.
LOCK="$OPSBENCH_HOME/.launcher.lock"
if [ -d "$OPSBENCH_HOME" ]; then
    if ! mkdir "$LOCK" 2>/dev/null; then
        # The lock is stale when it is old, or when the launcher that made it is gone (the computer
        # was restarted or the launcher was ended half way): then this click simply takes over.
        OTHER=$(cat "$LOCK/pid" 2>/dev/null)
        case "$OTHER" in *[!0-9]*) OTHER="" ;; esac
        if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +20 2>/dev/null)" ] \
            || { [ -n "$OTHER" ] && ! kill -0 "$OTHER" 2>/dev/null; }; then
            rm -rf "$LOCK"
            mkdir "$LOCK" 2>/dev/null || exit 0
        else
            message info "OpsBench is already starting or stopping. Please wait a moment."
            exit 0
        fi
    fi
    echo "$$" > "$LOCK/pid" 2>/dev/null
    trap 'dismiss_starting; rm -rf "$LOCK"' EXIT
    [ -f "$LOG" ] && mv -f "$LOG" "$LOG.previous" 2>/dev/null
else
    fail_with "OpsBench's folder $OPSBENCH_HOME is missing. Run the OpsBench installer again."
fi
log "OpsBench launcher: $ACTION"
case "$ACTION" in
    start) do_start ;;
    stop) do_stop ;;
    *) fail_with "Unknown launcher action '$ACTION'." ;;
esac
LAUNCHER
}

write_launcher_script() {
    local target docker_dir
    target=$(launcher_path)
    docker_dir=$(dirname "$(command -v docker 2>/dev/null || echo /usr/bin/docker)")
    {
        echo '#!/usr/bin/env bash'
        echo '# OpsBench launcher, written by the OpsBench installer (running the installer again rewrites it).'
        echo '# Usage: opsbench-launcher.sh [start|stop]'
        printf 'OPSBENCH_HOME=%q\n' "$INSTALL_DIR"
        printf 'OPSBENCH_RUNTIME=%q\n' "${RUNTIME_KIND:-docker}"
        printf 'OPSBENCH_DOCKER_DIR=%q\n' "$docker_dir"
        printf 'OPSBENCH_SUPPORT=%q\n' "$SUPPORT"
        printf 'OPSBENCH_FALLBACK_HOST=%q\n' "$DEFAULT_PUBLIC_HOST"
        echo
        echo '# The computer id (the same recipe as the installer and the OpsBench app).'
        declare -f opsbench_machine_id
        launcher_body
    } > "$target.tmp"
    chmod 755 "$target.tmp"
    mv -f "$target.tmp" "$target"
}

# An AppleScript applet (osacompile, part of every macOS) whose only job is to start the launcher in
# the background. An applet has a real native binary, so it opens like any app on Intel and Apple
# silicon alike; a bundle whose executable is a shell script can make macOS offer to install Rosetta.
# The minimal script bundle is the fallback when osacompile is missing.
#   $1 = app name, $2 = launcher action, $3 = bundle id
write_mac_app() {
    local name="$1" action="$2" id="$3" dir app launcher esc tmpdir
    dir=$(apps_dir)
    app="$dir/$name.app"
    launcher=$(launcher_path)
    # Never replace an app that is not ours.
    if [ -e "$app" ] && ! grep -q "$id" "$app/Contents/Info.plist" 2>/dev/null; then
        warn "$app exists and was not made by this installer; left alone."
        return 1
    fi
    mkdir -p "$dir"
    tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/opsbench-app.XXXXXX")
    esc=$(printf '%s' "$launcher" | sed 's/\\/\\\\/g; s/"/\\"/g')
    if command -v osacompile >/dev/null 2>&1 \
        && osacompile -o "$tmpdir/$name.app" \
            -e 'on run' \
            -e "do shell script \"/bin/bash \" & quoted form of \"$esc\" & \" $action >/dev/null 2>&1 &\"" \
            -e 'end run' >/dev/null 2>&1; then
        /usr/bin/plutil -replace CFBundleIdentifier -string "$id" "$tmpdir/$name.app/Contents/Info.plist" 2>/dev/null || true
        /usr/bin/plutil -replace CFBundleName -string "$name" "$tmpdir/$name.app/Contents/Info.plist" 2>/dev/null || true
        if [ -f "$INSTALL_DIR/OpsBench.icns" ]; then
            cp "$INSTALL_DIR/OpsBench.icns" "$tmpdir/$name.app/Contents/Resources/applet.icns"
        fi
        # The plist and icon changed after osacompile signed the applet: sign it again (ad hoc).
        codesign --force --sign - "$tmpdir/$name.app" >/dev/null 2>&1 || true
    else
        mkdir -p "$tmpdir/$name.app/Contents/MacOS" "$tmpdir/$name.app/Contents/Resources"
        cat > "$tmpdir/$name.app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>OpsBench</string>
    <key>CFBundleIdentifier</key><string>$id</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleIconFile</key><string>OpsBench</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF
        {
            echo '#!/bin/bash'
            printf 'exec /bin/bash %q %q\n' "$launcher" "$action"
        } > "$tmpdir/$name.app/Contents/MacOS/OpsBench"
        chmod 755 "$tmpdir/$name.app/Contents/MacOS/OpsBench"
        if [ -f "$INSTALL_DIR/OpsBench.icns" ]; then
            cp "$INSTALL_DIR/OpsBench.icns" "$tmpdir/$name.app/Contents/Resources/OpsBench.icns"
        fi
    fi
    rm -rf "$app"
    mv "$tmpdir/$name.app" "$app"
    rm -rf "$tmpdir"
    touch "$app"
    note "Launcher: $app"
}

# A .desktop entry in the applications menu. $1 = file name, $2 = shown name, $3 = action, $4 = comment.
write_desktop_entry() {
    local file="$1" name="$2" action="$3" comment="$4" dir exec_path
    dir=$(apps_dir)
    mkdir -p "$dir"
    # Desktop-entry quoting: inside "..." a \ " ` or $ gets a backslash, and the file's own string
    # escaping doubles every backslash again (so \ becomes \\\\ and $ becomes \\$); % is written %%.
    # shellcheck disable=SC2016 # the sed program is literal on purpose
    exec_path=$(launcher_path | sed 's/\\/\\\\\\\\/g; s/"/\\\\"/g; s/`/\\\\`/g; s/\$/\\\\$/g; s/%/%%/g')
    {
        echo '[Desktop Entry]'
        echo 'Type=Application'
        echo 'Version=1.0'
        echo "Name=$name"
        echo "Comment=$comment"
        echo "Exec=bash \"$exec_path\" $action"
        [ -f "$INSTALL_DIR/opsbench.png" ] && echo "Icon=$INSTALL_DIR/opsbench.png"
        echo 'Terminal=false'
        echo 'Categories=Education;Development;'
        echo 'X-OpsBench=true'
    } > "$dir/$file"
    chmod 755 "$dir/$file"
    note "Launcher: $dir/$file"
}

install_launcher() {
    local os
    os=$(detect_os)
    note "Installing the OpsBench launcher"
    case "$os" in
        macos)
            curl -fsSL "$RAW/OpsBench.icns" -o "$INSTALL_DIR/OpsBench.icns" 2>/dev/null || rm -f "$INSTALL_DIR/OpsBench.icns"
            write_launcher_script
            write_mac_app "OpsBench" start fun.opsbench.launcher || true
            write_mac_app "Stop OpsBench" stop fun.opsbench.stop || true
            LAUNCHER_HOW="Open it from Launchpad"
            ;;
        linux)
            curl -fsSL "$RAW/opsbench.png" -o "$INSTALL_DIR/opsbench.png" 2>/dev/null || rm -f "$INSTALL_DIR/opsbench.png"
            write_launcher_script
            write_desktop_entry opsbench.desktop "OpsBench" start "Start OpsBench and open it in your browser"
            write_desktop_entry opsbench-stop.desktop "Stop OpsBench" stop "Stop OpsBench (your progress is kept)"
            if command -v update-desktop-database >/dev/null 2>&1; then
                update-desktop-database "$(apps_dir)" >/dev/null 2>&1 || true
            fi
            LAUNCHER_HOW="Open it from your applications menu"
            ;;
        *)
            LAUNCHER_HOW=""
            note "No launcher here: on Windows, run install.ps1 in PowerShell to get the Start menu and Desktop shortcuts."
            ;;
    esac
}

# ---- start at login ----------------------------------------------------------------------------

find_rdctl() {
    local c
    for c in "$(command -v rdctl 2>/dev/null || true)" "$HOME/.rd/bin/rdctl" \
        "/Applications/Rancher Desktop.app/Contents/Resources/resources/darwin/bin/rdctl" \
        "/opt/rancher-desktop/resources/resources/linux/bin/rdctl"; do
        if [ -n "$c" ] && [ -x "$c" ]; then
            printf '%s' "$c"
            return 0
        fi
    done
    return 1
}

# true, false or empty (unknown), read from `rdctl list-settings` (application.autoStart).
rancher_autostart_value() {
    with_timeout 30 "$1" list-settings 2>/dev/null | tr -d ' \t\r\n' \
        | grep -o '"autoStart":[a-z]*' | head -n 1 | cut -d: -f2 || true
}

rancher_start_at_login() {
    local rd value
    if ! rd=$(find_rdctl); then
        LOGIN_REPORT="Not changed: Rancher Desktop's rdctl tool was not found. To have OpsBench come back by itself after a restart, turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login."
        return 0
    fi
    value=$(rancher_autostart_value "$rd")
    case "$value" in
        true)
            LOGIN_REPORT="Rancher Desktop already starts when you log in, and OpsBench starts with it."
            ;;
        false)
            if with_timeout 60 "$rd" set --application.auto-start=true >/dev/null 2>&1 \
                && [ "$(rancher_autostart_value "$rd")" = true ]; then
                state_add RANCHER_AUTOSTART 1
                LOGIN_REPORT="Turned on: Rancher Desktop now starts when you log in, and OpsBench starts with it (change it in Rancher Desktop, Preferences, Application, Behavior)."
            else
                LOGIN_REPORT="Not changed: Rancher Desktop did not accept the setting. Turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login, or open OpsBench after a restart."
            fi
            ;;
        *)
            LOGIN_REPORT="Not changed: Rancher Desktop's settings could not be read. Turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login, or open OpsBench after a restart."
            ;;
    esac
}

docker_desktop_settings_file() {
    local f
    if [ -n "$DOCKER_SETTINGS_OVERRIDE" ]; then
        printf '%s' "$DOCKER_SETTINGS_OVERRIDE"
        return 0
    fi
    for f in "$HOME/Library/Group Containers/group.com.docker/settings-store.json" \
        "$HOME/Library/Group Containers/group.com.docker/settings.json"; do
        if [ -f "$f" ]; then
            printf '%s' "$f"
            return 0
        fi
    done
    return 1
}

LOGIN_AGENT_LABEL="fun.opsbench.runtime-at-login"

# Docker Desktop keeps "Start Docker Desktop when you sign in" in its own settings file, which has no
# documented way to be changed from outside, and writing it while Docker Desktop runs can be undone or
# corrupted by Docker Desktop itself. So the file is only READ. When the setting is not on, OpsBench
# adds its own macOS login item (a LaunchAgent that opens Docker Desktop in the background), which is
# a separate file the uninstaller deletes.
docker_desktop_start_at_login_mac() {
    local settings="" agent
    settings=$(docker_desktop_settings_file || true)
    if [ -n "$settings" ] && [ -f "$settings" ] \
        && tr -d ' \t\r\n' < "$settings" | grep -qi '"autoStart":true'; then
        LOGIN_REPORT="Docker Desktop already starts when you log in, and OpsBench starts with it."
        return 0
    fi
    agent="$LAUNCH_AGENTS_DIR/$LOGIN_AGENT_LABEL.plist"
    mkdir -p "$LAUNCH_AGENTS_DIR"
    cat > "$agent.tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LOGIN_AGENT_LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-g</string>
        <string>-a</string>
        <string>Docker</string>
    </array>
    <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
    mv -f "$agent.tmp" "$agent"
    state_add LAUNCH_AGENT "$agent"
    LOGIN_REPORT="Turned on: Docker Desktop now starts when you log in (a login item named $LOGIN_AGENT_LABEL; macOS may show a note about it), and OpsBench starts with it."
}

docker_start_at_login_linux() {
    if command -v systemctl >/dev/null 2>&1 && systemctl --user cat docker-desktop >/dev/null 2>&1; then
        if systemctl --user is-enabled docker-desktop >/dev/null 2>&1; then
            LOGIN_REPORT="Docker Desktop already starts when you log in, and OpsBench starts with it."
        elif with_timeout 30 systemctl --user enable docker-desktop >/dev/null 2>&1; then
            state_add DOCKER_DESKTOP_USER_UNIT 1
            LOGIN_REPORT="Turned on: Docker Desktop now starts when you log in, and OpsBench starts with it."
        else
            LOGIN_REPORT="Not changed: Docker Desktop's start at login could not be turned on. Turn it on in Docker Desktop, Settings, General, or open OpsBench after a restart."
        fi
    elif command -v systemctl >/dev/null 2>&1 && systemctl is-enabled docker >/dev/null 2>&1; then
        LOGIN_REPORT="Docker already starts with the computer, and OpsBench starts with it."
    else
        LOGIN_REPORT="Not changed: Docker is not set to start with the computer, and changing that needs administrator rights. Open OpsBench after a restart; it starts what it can and tells you if Docker needs starting."
    fi
}

enable_start_at_login() {
    note "Making OpsBench come back after a restart"
    case "$(detect_os)/${RUNTIME_KIND:-docker}" in
        macos/rancher|linux/rancher) rancher_start_at_login ;;
        macos/docker) docker_desktop_start_at_login_mac ;;
        linux/docker) docker_start_at_login_linux ;;
        *) LOGIN_REPORT="Not changed on this system. Open OpsBench after a restart." ;;
    esac
    note "After a restart: $LOGIN_REPORT"
}

# The closing summary: at most four short lines. Everything else (why this address, the login item,
# the folder, the copy of the progress, how to uninstall) goes to the install log.
finish() {
    note "Address chosen: $FINAL_URL ($NAME_REASON; $PORT_REASON)."
    case "$FINAL_URL" in
        *opsbench.localhost*) note "(http://localhost${FINAL_URL##*.localhost} works too.)" ;;
    esac
    note "From now on: open OpsBench from the launcher. It starts everything and opens your browser. 'Stop OpsBench' stops it; your progress is kept."
    note "After a restart: $LOGIN_REPORT"
    note "OpsBench's folder: $INSTALL_DIR"
    [ -n "$BACKUP_FILE" ] && note "A copy of your progress from before the clean-up: $BACKUP_FILE"
    [ -n "$LICENSE_NOTE" ] && note "Licence: $LICENSE_NOTE"
    [ -n "$ACCOUNT_NOTE" ] && note "Account: $ACCOUNT_NOTE"
    if [ "$INSTALL_DIR" = "$NEW_DEFAULT_DIR" ] || [ "$INSTALL_DIR" = "$LEGACY_DIR" ]; then
        note "To remove OpsBench later: curl -fsSL $RAW/install.sh | bash -s -- --uninstall"
    else
        note "To remove OpsBench later: curl -fsSL $RAW/install.sh | DEVOPS_LABS_HOME=$(printf '%q' "$INSTALL_DIR") bash -s -- --uninstall"
    fi
    echo
    say "OpsBench is ready."
    if [ -n "$LAUNCHER_HOW" ]; then
        show_line "    $LAUNCHER_HOW, or go to $FINAL_URL"
    else
        show_line "    Open $FINAL_URL in your browser."
    fi
    if [ -n "$LICENSE_NOTE" ]; then
        show_line "    OpsBench will ask for your licence key when it opens."
    fi
    if [ -n "$ACCOUNT_NOTE" ]; then
        show_line "    $ACCOUNT_NOTE"
    fi
    show_line "    Install log: ${INSTALL_LOG:-(none could be written)}"
    open_browser "$FINAL_URL"
}

# A plain line on screen, kept in the log too.
show_line() { log_line "$*"; printf '%s\n' "$*"; }

# ---- uninstall ---------------------------------------------------------------------------------

remove_launcher() {
    remove_launcher_entries
    rm -f "$(launcher_path)" "$INSTALL_DIR/OpsBench.icns" "$INSTALL_DIR/opsbench.png"
    rm -rf "$INSTALL_DIR/.launcher.lock"
}

# The OpsBench and Stop OpsBench entries in the applications folder or menu, found by their own
# bundle id or marker line (an app of the same name that is not ours stays).
remove_launcher_entries() {
    local dir name id
    dir=$(apps_dir)
    for name in "OpsBench:fun.opsbench.launcher" "Stop OpsBench:fun.opsbench.stop"; do
        id="${name##*:}"
        name="${name%%:*}"
        if [ -d "$dir/$name.app" ] && grep -q "$id" "$dir/$name.app/Contents/Info.plist" 2>/dev/null; then
            rm -rf "$dir/$name.app"
            ok "Removed $dir/$name.app"
        fi
    done
    for name in opsbench.desktop opsbench-stop.desktop; do
        if [ -f "$dir/$name" ] && grep -q '^X-OpsBench=true' "$dir/$name"; then
            rm -f "$dir/$name"
            ok "Removed $dir/$name"
        fi
    done
}

# The line an older version added (new installs add none). Only this step may ask for the password.
remove_hosts_line() {
    [ -n "$(hosts_marked_lines)" ] || return 0
    # The screen says it in plain words; the details (the file and the line) go to the install log.
    local manual="To remove it by hand, delete the line ending in '$HOSTS_MARKER' from $HOSTS_FILE."
    local removed="Removed the name $OLD_HOSTS_NAME that an older OpsBench added to this computer."
    local left="The name $OLD_HOSTS_NAME that an older OpsBench added to this computer was left in place. It does no harm."
    if [ -w "$HOSTS_FILE" ]; then
        hosts_edit remove 0 && { note "Removed the OpsBench line from $HOSTS_FILE"; ok "$removed"; return 0; }
    elif [ "$HOSTS_FILE" != "$SYSTEM_HOSTS_FILE" ]; then
        note "$HOSTS_FILE cannot be written, and administrator rights are used for $SYSTEM_HOSTS_FILE only. $manual"
        warn "$left"
        return 0
    elif ! command -v sudo >/dev/null 2>&1; then
        note "No sudo on this computer, so $HOSTS_FILE cannot be changed. $manual"
        warn "$left Removing it needs administrator rights, which this computer does not give the installer."
        return 0
    elif [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" = "1" ]; then
        hosts_edit remove 1 1 && { note "Removed the OpsBench line from $HOSTS_FILE"; ok "$removed"; return 0; }
    elif can_prompt && ask_enter_or_skip "An older OpsBench added the name $OLD_HOSTS_NAME to this computer. Removing it needs your password once. Press Enter to continue or S to skip."; then
        hosts_edit remove 1 && { note "Removed the OpsBench line from $HOSTS_FILE"; ok "$removed"; return 0; }
    fi
    note "The OpsBench line in $HOSTS_FILE was left in place. $manual"
    warn "$left"
}

undo_start_at_login() {
    local agent rd
    if [ "$(state_get RANCHER_AUTOSTART)" = 1 ]; then
        if rd=$(find_rdctl) && with_timeout 60 "$rd" set --application.auto-start=false >/dev/null 2>&1; then
            ok "Rancher Desktop no longer starts at login (OpsBench had turned that on)."
        else
            warn "Could not turn off Rancher Desktop's start at login (Rancher Desktop must be running). Turn it off in Rancher Desktop, Preferences, Application, Behavior."
        fi
    fi
    agent=$(state_get LAUNCH_AGENT)
    if [ -n "$agent" ] && [ -f "$agent" ] && grep -q "$LOGIN_AGENT_LABEL" "$agent"; then
        rm -f "$agent"
        ok "Removed the login item $LOGIN_AGENT_LABEL."
    fi
    if [ "$(state_get DOCKER_DESKTOP_USER_UNIT)" = 1 ]; then
        if with_timeout 30 systemctl --user disable docker-desktop >/dev/null 2>&1; then
            ok "Docker Desktop no longer starts at login (OpsBench had turned that on)."
        else
            warn "Could not turn off Docker Desktop's start at login. Turn it off in Docker Desktop, Settings, General."
        fi
    fi
}

# Does $1/backups (a real folder, not a link) hold any saved copy of the progress?
has_backups() {
    [ -d "$1/backups" ] && [ ! -L "$1/backups" ] && [ -n "$(ls -A "$1/backups" 2>/dev/null)" ]
}

uninstall_main() {
    say "Removing OpsBench from this computer"
    if ! confirm "Remove OpsBench (the app, its shortcuts and the login item it turned on)? Your progress is kept unless you also choose to delete it. [y/N]:" N; then
        echo "    Nothing was changed."
        return 0
    fi
    local wipe=0 keep_backups=0
    if [ -f "$INSTALL_DIR/compose.yaml" ] && command -v docker >/dev/null 2>&1 \
        && with_timeout 20 docker info >/dev/null 2>&1; then
        if [ "${DEVOPS_LABS_UNINSTALL_DELETE_DATA:-0}" = 1 ] \
            || { can_prompt && [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" != 1 ] \
                && confirm "Also delete your progress and lab files? This cannot be undone. [y/N]:" N; }; then
            wipe=1
            # The saved copies of the progress a clean reinstall made are kept unless the learner
            # also says to delete them (OPSB-63).
            if has_backups "$INSTALL_DIR"; then
                keep_backups=1
                if [ "${DEVOPS_LABS_UNINSTALL_DELETE_BACKUPS:-0}" = 1 ] \
                    || { can_prompt && [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" != 1 ] \
                        && confirm "Also delete the saved copies of your progress in $INSTALL_DIR/backups? [y/N]:" N; }; then
                    keep_backups=0
                fi
            fi
            (cd "$INSTALL_DIR" && docker compose down -v) >/dev/null 2>&1 || true
            ok "Stopped OpsBench and deleted its data."
        else
            (cd "$INSTALL_DIR" && docker compose down) >/dev/null 2>&1 || true
            note "The progress stays in the volume $DATA_VOLUME."
            ok "Stopped OpsBench. Your progress is kept."
        fi
    elif [ -f "$INSTALL_DIR/compose.yaml" ]; then
        # With the runtime down nothing can be stopped, and the container would come back with it.
        warn "Docker Desktop or Rancher Desktop, which OpsBench runs on, is not running, so OpsBench itself could not be stopped and removed. Start it and run this uninstall again to finish; nothing of your progress was deleted."
    fi
    remove_launcher
    remove_hosts_line
    undo_start_at_login
    local recorded
    recorded=$(state_get PUBLIC_HOST)
    if [ -n "$recorded" ] && [ "$(env_get DEVOPS_LABS_PUBLIC_HOST)" = "$recorded" ]; then
        env_unset DEVOPS_LABS_PUBLIC_HOST
    fi
    recorded=$(state_get ALLOWED_HOST)
    if [ -n "$recorded" ] && ! hosts_maps_old_name; then
        allowed_hosts_remove "$recorded"
    fi
    rm -f "$(state_file)" "$INSTALL_DIR/launcher.log" "$INSTALL_DIR/launcher.log.previous"
    if [ "$wipe" = 1 ] && { [ "$INSTALL_DIR" -ef "$HOME" ] || [ "$INSTALL_DIR" -ef / ]; }; then
        # DEVOPS_LABS_HOME pointed at the home folder itself: never delete that.
        warn "$INSTALL_DIR is not a folder of its own, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    elif [ "$wipe" = 1 ] && in_source_checkout "$INSTALL_DIR"; then
        # A folder inside a source checkout is someone's project: never delete it.
        warn "$INSTALL_DIR is part of a source checkout, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    elif [ "$wipe" = 1 ] && [ "$keep_backups" = 1 ]; then
        # The saved copies of the progress (made by a clean reinstall) stay unless the learner says
        # to delete them too (OPSB-63). rm -rf removes a link itself, never what it points to.
        find "$INSTALL_DIR" -mindepth 1 -maxdepth 1 ! -name backups -exec rm -rf {} + 2>/dev/null || true
        ok "Removed OpsBench's files from $INSTALL_DIR. The saved copies of your progress are kept in $INSTALL_DIR/backups."
    elif [ "$wipe" = 1 ]; then
        rm -rf "$INSTALL_DIR"
        ok "Removed $INSTALL_DIR"
    elif [ -d "$INSTALL_DIR" ]; then
        ok "Kept $INSTALL_DIR (your licence key and settings), so installing again picks up where you left off."
    fi
    say "OpsBench is removed. Docker Desktop or Rancher Desktop, which it ran on, was left installed."
}

main() {
    start_install_log
    case "${1:-}" in
        --uninstall|uninstall)
            uninstall_main
            return
            ;;
        ''|--install) ;;
        *) fail "Unknown option '$1'. Run with no option to install, or --uninstall to remove OpsBench." ;;
    esac
    if [ "${DEVOPS_LABS_UNINSTALL:-0}" = 1 ]; then
        uninstall_main
        return
    fi
    check_prereqs
    # Before anything starts OpsBench: every `docker compose` below passes the computer id on.
    export_machine_id
    choose_reinstall_mode
    apply_reinstall_mode
    ghcr_login
    fetch_files
    write_env
    setup_friendly_name
    start_stack
    case "$REINSTALL_MODE" in
        clean|wipe) remove_unused_opsbench_images ;;
    esac
    install_launcher
    enable_start_at_login
    finish
}

# DEVOPS_LABS_SOURCE_ONLY=1 loads the functions without running anything (used by the tests).
if [ "$SOURCE_ONLY" != 1 ]; then
    main "$@"
fi
