#!/usr/bin/env bash
# OpsBench installer. One-shot, idempotent, safe to re-run.
# Works on macOS, Linux, and Windows via Git Bash or WSL2.
#
# Walkthrough:
#   1. Detects the container runtime; if none is present, installs Rancher
#      Desktop (preferred: free, open source) or a Docker Desktop fallback,
#      and bootstraps Homebrew on macOS if that's also missing.
#   2. Checks prerequisites: Docker Compose v2, curl, port, disk, RAM.
#   2b. Finds an older OpsBench (its app container through Docker labels, its folder, its data
#      volume) and offers: 1 upgrade and keep everything (the default), 2 clean up and install fresh
#      keeping the progress, 3 remove everything and start over. Before any clean-up it saves a copy
#      of the progress in <install folder>/backups/.
#   3. Asks for the GitHub pull token and logs into ghcr.io.
#   4. Downloads compose.yaml and .env.example into ~/opsbench/ (an older install in ~/devops-labs
#      that is upgraded stays there).
#   5. Asks for your license key, writes .env, picks the port (80 if it can be used).
#   6. Offers to add a friendly name (OPSBENCH_NAME below) to this computer (optional, needs your password once).
#   7. Pulls images and starts the stack.
#   8. Confirms /api/license shows kind=licensed.
#   9. Installs the OpsBench launcher (macOS: ~/Applications/OpsBench.app, Linux: an applications
#      menu entry) and turns on "start at login" for the container runtime where that is safe.
#
# Re-run any time to tweak anything. Values already set in .env survive, the port included.
#
# Remove OpsBench (the launcher, the hosts-file name, the login item this installer turned on):
#   bash install.sh --uninstall
#   curl -fsSL .../install.sh | bash -s -- --uninstall
#
# Non-interactive install (CI, automation):
#   DEVOPS_LABS_RUNTIME=rancher|docker|skip  pick without prompting.
#     skip = fail if no runtime (don't install one).
#   DEVOPS_LABS_AUTO_INSTALL=1  accept all "install this?" prompts as yes. With an older install
#     found, it takes choice 1 (upgrade and keep everything); nothing is ever deleted unattended.
#   DEVOPS_LABS_FRIENDLY_NAME=skip  never offer the hosts-file name.
#
# Paths you can point somewhere else (used by the tests, which never touch the real ones):
#   DEVOPS_LABS_HOME                 install folder (default ~/opsbench; an existing ~/devops-labs
#                                    install is found and kept there when it is upgraded)
#   DEVOPS_LABS_HOSTS_FILE           hosts file (default /etc/hosts). A file named here is only edited
#                                    when you can already write to it: sudo is used for /etc/hosts
#                                    and nothing else, so this can never point the administrator
#                                    step at another system file.
#   DEVOPS_LABS_APPS_DIR             where the launcher goes (default ~/Applications on macOS,
#                                    ~/.local/share/applications on Linux)
#   DEVOPS_LABS_LAUNCH_AGENTS_DIR    macOS login items (default ~/Library/LaunchAgents)
#   DEVOPS_LABS_DOCKER_SETTINGS      Docker Desktop settings file, only ever read
#   DEVOPS_LABS_RAW                  where compose.yaml and the icons are downloaded from
set -euo pipefail

# The name OpsBench offers to add to this computer's hosts file, so one address works in every
# browser, offline. Change it HERE only: the hosts line, .env, the launcher, the uninstaller and the
# messages all follow this variable. .teach is not a real internet ending today (checked: NXDOMAIN),
# so the name works only through the hosts-file line; when that step is skipped the address stays
# opsbench.localhost. Never use .local (slow on macOS) or a real ending such as .app or .dev (browsers
# force HTTPS there). Because .teach is not a known ending, a browser may treat a typed
# "opsbench.teach" as a search, so every address is printed and opened with http:// in front.
OPSBENCH_NAME="opsbench.teach"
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
# The fallback address when the hosts-file name is not set up: http://opsbench.localhost:<port>.
# Names ending in .localhost reach this computer by themselves (no network, no hosts file) in Chrome,
# Edge and Firefox, and http://localhost:<port> keeps working everywhere.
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
say()  { log_line "==> $*"; printf '\033[1;36m==> %s\033[0m\n' "$*"; }
ok()   { log_line "    ok $*"; printf '    \033[1;32m✓\033[0m %s\n' "$*"; }
warn() { log_line "    !  $*"; printf '    \033[1;33m!\033[0m %s\n' "$*" >&2; }
fail() { log_line "!!  $*"; printf '\033[1;31m!!  %s\033[0m\n' "$*" >&2; exit 1; }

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
    [ "$code" = 0 ] && return 0
    log_line "stopped with exit code $code"
    [ -n "$INSTALL_LOG" ] || return 0
    printf '\n    The installer stopped before the end (exit code %s).\n' "$code" >&2
    printf '    What happened is written in this file: %s\n' "$INSTALL_LOG" >&2
    printf '    Need help? Email %s and attach that file (it holds no licence key or token).\n' "$SUPPORT" >&2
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
                warn "Rancher Desktop isn't running. Launching (first boot can take 3-6 minutes)..."
                open -a "Rancher Desktop" >/dev/null 2>&1 || true
            elif [ -d "/Applications/Docker.app" ]; then
                warn "Docker Desktop isn't running. Launching (first start ~60s)..."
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

install_rancher_desktop_linux() {
    say "Installing Rancher Desktop for Linux"
    # Use the openSUSE Build Service repo that Rancher Desktop publishes to.
    # See https://docs.rancherdesktop.io/getting-started/installation/.
    if command -v apt-get >/dev/null 2>&1; then
        sudo mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
        curl -fsSL https://download.opensuse.org/repositories/isv:/Rancher:/stable/deb/Release.key \
            | gpg --dearmor 2>/dev/null \
            | sudo tee /etc/apt/keyrings/isv-rancher-stable-archive-keyring.gpg >/dev/null
        echo 'deb [signed-by=/etc/apt/keyrings/isv-rancher-stable-archive-keyring.gpg] https://download.opensuse.org/repositories/isv:/Rancher:/stable/deb/ ./' \
            | sudo tee /etc/apt/sources.list.d/isv-rancher-stable.list >/dev/null
        sudo apt-get update
        sudo apt-get install -y rancher-desktop \
            || fail "apt-get install rancher-desktop failed. Install from https://rancherdesktop.io/ and re-run."
        ok "Rancher Desktop installed via apt."
    elif command -v dnf >/dev/null 2>&1 || command -v yum >/dev/null 2>&1; then
        local yum_cmd=dnf
        command -v dnf >/dev/null 2>&1 || yum_cmd=yum
        sudo tee /etc/yum.repos.d/isv_Rancher_stable.repo >/dev/null <<EOF
[isv_Rancher_stable]
name=Rancher Desktop (stable)
baseurl=https://download.opensuse.org/repositories/isv:/Rancher:/stable/rpm/
enabled=1
gpgcheck=1
gpgkey=https://download.opensuse.org/repositories/isv:/Rancher:/stable/rpm/repodata/repomd.xml.key
EOF
        sudo "$yum_cmd" install -y rancher-desktop \
            || fail "$yum_cmd install rancher-desktop failed. Install from https://rancherdesktop.io/ and re-run."
        ok "Rancher Desktop installed via $yum_cmd."
    else
        fail "Could not find apt-get, dnf or yum on this Linux. Install Rancher Desktop manually from https://rancherdesktop.io/, then re-run."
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
            ok "Container runtime: Docker ($v)"
            RUNTIME_KIND=docker
            ;;
        rancher-running)
            local v
            v=$(docker version --format '{{.Client.Version}}' 2>/dev/null || echo "unknown")
            ok "Container runtime: Rancher Desktop (docker $v)"
            RUNTIME_KIND=rancher
            ;;
        docker-installed)
            warn "Docker is installed but the daemon isn't running."
            wait_for_runtime_daemon "$os" docker \
                || fail "Docker daemon didn't come up in time. Open Docker Desktop, wait for the whale to steady, and re-run."
            ok "Docker daemon: running"
            RUNTIME_KIND=docker
            ;;
        rancher-installed)
            warn "Rancher Desktop is installed but the daemon isn't running."
            wait_for_runtime_daemon "$os" rancher \
                || fail "Rancher Desktop didn't come up in time. Open it, wait for 'Running', and re-run."
            ok "Rancher Desktop daemon: running"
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
    say "Checking prerequisites"

    # OS
    local os
    os=$(detect_os)
    ok "OS: $os"
    [ "$os" = "unknown" ] && warn "Unknown OS. Carrying on, but ymmv."

    # Container runtime (detects Docker / Rancher Desktop; offers to install
    # Rancher Desktop if nothing's there yet).
    ensure_container_runtime "$os"

    # Compose v2 (shipped with both Docker Desktop and Rancher Desktop)
    docker compose version >/dev/null 2>&1 || fail "Docker Compose v2 is required. Update your runtime (Docker Desktop or Rancher Desktop both bundle it) or install the compose plugin on Linux: https://docs.docker.com/compose/install/"
    local compose_version
    compose_version=$(docker compose version --short)
    ok "Docker Compose: $compose_version"

    # Script dependencies
    command -v curl >/dev/null || fail "curl is required. Install it from your package manager."
    ok "curl: present"

    # Disk space
    local disk_gb
    disk_gb=$(free_disk_gb)
    if [ -n "$disk_gb" ] && [ "$disk_gb" -gt 0 ]; then
        if [ "$disk_gb" -lt "$MIN_DISK_GB" ]; then
            warn "Only ${disk_gb}G free. Recommend at least ${MIN_DISK_GB}G. Install may still fit."
        else
            ok "Disk: ${disk_gb}G free (need ~${MIN_DISK_GB}G)"
        fi
    fi

    # RAM
    local ram_gb
    ram_gb=$(total_ram_gb)
    if [ -n "$ram_gb" ] && [ "$ram_gb" -gt 0 ]; then
        if [ "$ram_gb" -lt "$MIN_RAM_GB" ]; then
            warn "${ram_gb}G total RAM. Recommend at least ${MIN_RAM_GB}G. Labs may feel sluggish."
        else
            ok "RAM: ${ram_gb}G (need ~${MIN_RAM_GB}G)"
        fi
    fi

    # Docker socket (needed because the API spawns lab containers through it)
    local sock="/var/run/docker.sock"
    if [ "$os" = "windows" ]; then
        ok "Docker socket: Docker Desktop handles the socket on Windows."
    elif [ -S "$sock" ] || [ -e "$sock" ]; then
        ok "Docker socket: $sock present"
    else
        warn "No $sock. If labs can't start later, check your Docker Desktop setting 'Allow default Docker socket to be used'."
    fi
}

ghcr_login() {
    say "Signing in to ghcr.io (so Docker can pull private images)"
    local tok saved=0
    if [ -n "${GHCR_TOKEN:-}" ]; then
        tok="$GHCR_TOKEN"
        saved=1
        echo "    (using GHCR_TOKEN from $INSTALL_DIR/.env or the environment)"
    elif can_prompt; then
        prompt hidden tok "    Paste the pull token you were emailed (github_pat_...): "
    else
        fail "GHCR_TOKEN is not set and no interactive terminal is available (not a TTY and no /dev/tty). Create $INSTALL_DIR/.env with GHCR_TOKEN=... and re-run."
    fi
    [ -n "$tok" ] || fail "Token is empty. Re-run and paste the token when prompted, or add it to $INSTALL_DIR/.env."
    if ! echo "$tok" | docker login ghcr.io -u "$GHCR_USER" --password-stdin >/dev/null; then
        # A saved token (pull tokens are replaced every 90 days, and a reinstall copies the old one
        # over) must not lock the learner out: ask for the new one, and keep it where the old one was.
        if [ "$saved" = 1 ] && can_prompt; then
            warn "The saved pull token was not accepted; it has probably expired."
            prompt hidden tok "    Paste the newest pull token you were emailed (github_pat_...): "
            [ -n "$tok" ] || fail "Token is empty. Re-run and paste the token when prompted, or put it after GHCR_TOKEN= in $INSTALL_DIR/.env."
            echo "$tok" | docker login ghcr.io -u "$GHCR_USER" --password-stdin >/dev/null \
                || fail "Login failed. The token may be wrong, expired, or missing read:packages. Email $SUPPORT."
            if [ -n "$(env_get GHCR_TOKEN)" ]; then
                env_set GHCR_TOKEN "$tok"
            fi
        else
            fail "Login failed. The token may be wrong, expired, or missing read:packages. If $INSTALL_DIR/.env has an old GHCR_TOKEN= line, put the newest token there. Email $SUPPORT."
        fi
    fi
    ok "Signed in to ghcr.io as $GHCR_USER"
}

fetch_files() {
    say "Setting up $INSTALL_DIR"
    mkdir -p "$INSTALL_DIR"
    move_install_log
    curl -fsSL "$RAW/compose.yaml"    -o "$INSTALL_DIR/compose.yaml" \
        || fail "Could not download $RAW/compose.yaml. Check the internet connection and run the installer again."
    curl -fsSL "$RAW/.env.example"    -o "$INSTALL_DIR/.env.example" \
        || fail "Could not download $RAW/.env.example. Check the internet connection and run the installer again."
    ok "compose.yaml and .env.example in place"
    ok "This install's log: $INSTALL_LOG"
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
    # A new .env is private from its first byte: it holds the licence key.
    [ -f "$file" ] || (umask 077; : > "$file")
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
CARRY_KEY=""
CARRY_TOKEN=""
CARRY_STATE=""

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
                warn "A container in the Docker project $COMPOSE_PROJECT runs another image ($config_image), so it is not OpsBench's; it is left alone."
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
    warn "Choice 3 deletes, for good, your progress in every lesson and the licence state saved in the app (everything OpsBench keeps in Docker's volume $DATA_VOLUME). A copy is saved first in $(clean_target)/backups."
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
    [ "$HAS_VOLUME" = 1 ] && echo "    Your progress is saved inside Docker (the volume $DATA_VOLUME), not in a folder."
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
    return 0
}

# Put what read_carry_over remembered into the new install folder, where it has none of its own.
write_carry_over() {
    local kv
    if [ -n "$CARRY_KEY" ] && [ -z "$(env_get DEVOPS_LABS_LICENSE_KEY)" ]; then
        env_set DEVOPS_LABS_LICENSE_KEY "$CARRY_KEY"
        ok "Copied your licence key from the old install's settings (if it is an old key, OpsBench asks for a new one when it opens)."
    fi
    if [ -n "$CARRY_TOKEN" ] && [ -z "$(env_get GHCR_TOKEN)" ] && [ -z "${GHCR_TOKEN:-}" ]; then
        env_set GHCR_TOKEN "$CARRY_TOKEN"
        ok "Copied your pull token from the old install's settings."
    fi
    [ -f "$INSTALL_DIR/.env" ] && chmod 600 "$INSTALL_DIR/.env" 2>/dev/null
    for kv in $CARRY_STATE; do
        state_add "${kv%%=*}" "${kv#*=}"
    done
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
    local target="$1" image dir file err made_target=0 made_dir=0
    if [ "$HAS_VOLUME" != 1 ]; then
        ok "There is no saved progress to copy (no volume $DATA_VOLUME)."
        return 0
    fi
    say "Saving a copy of your progress before anything is removed"
    if ! image=$(backup_image); then
        warn "No OpsBench image is on this computer to make the copy with."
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
    [ -s "$err" ] && tail -n 5 "$err" | sed 's/^/        /' >&2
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
    for a in "$agent" "$LAUNCH_AGENTS_DIR/$LOGIN_AGENT_LABEL.plist"; do
        [ -n "$a" ] || continue
        case "$a" in
            */"$LOGIN_AGENT_LABEL.plist") ;;
            *) continue ;;
        esac
        if [ -f "$a" ] && grep -q "$LOGIN_AGENT_LABEL" "$a" 2>/dev/null; then
            rm -f "$a"
            ok "Removed the old login item $a."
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
# of any other OpsBench on this computer carry another id and are never listed. $1 = networks also
# removes this install's lab networks (needed only when the progress is deleted too: the new app
# then has a new id and would never clean them up; otherwise the app does it when it starts, with
# the lab's scratch volumes).
remove_own_labs() {
    local ids nets net
    [ -n "$OLD_INSTALL_ID" ] || return 0
    ids=$(docker_quiet 30 ps -aq --filter "label=$LAB_LABEL" --filter "label=$INSTALL_LABEL=$OLD_INSTALL_ID")
    if [ -n "$ids" ]; then
        # shellcheck disable=SC2086 # one id per word, on purpose
        with_timeout 300 docker rm -f $ids >/dev/null 2>&1 || true
        ok "Removed $(printf '%s\n' "$ids" | wc -l | tr -d ' ') old lab container(s)."
    fi
    [ "${1:-}" = networks ] || return 0
    nets=$(docker_quiet 30 network ls -q --filter "label=$LAB_LABEL" --filter "label=$INSTALL_LABEL=$OLD_INSTALL_ID")
    for net in $nets; do
        with_timeout 30 docker network rm "$net" >/dev/null 2>&1 || true
    done
}

# Stop and remove the old app container and its own lab containers, the old launcher, login item
# and folder files. The data volume is not touched here.
clean_old_install() {
    local target="$1" nets net
    say "Cleaning up the old install"
    find_old_install_id
    if [ -n "$OLD_CONTAINERS" ]; then
        # shellcheck disable=SC2086 # one id per word, on purpose
        if with_timeout 180 docker rm -f $OLD_CONTAINERS >/dev/null 2>&1; then
            ok "Stopped and removed the old OpsBench app container."
        else
            warn "The old OpsBench app container could not be removed; the new install replaces it."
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
    [ -n "$OLD_DIR" ] && remove_old_folder_files "$OLD_DIR" "$target"
    return 0
}

delete_data_volume() {
    # Never without the safety copy: when the volume was not seen (so no copy was made), it is not
    # deleted either, even if Docker would answer now.
    if [ "$HAS_VOLUME" != 1 ]; then
        return 0
    fi
    if [ -z "$BACKUP_FILE" ] || [ ! -s "$BACKUP_FILE" ]; then
        warn "There is no safety copy of your progress, so the volume $DATA_VOLUME was not deleted."
        return 0
    fi
    if with_timeout 120 docker volume rm "$DATA_VOLUME" >/dev/null 2>&1; then
        ok "Deleted your old progress (the volume $DATA_VOLUME).${BACKUP_FILE:+ A copy is in $BACKUP_FILE.}"
    else
        warn "The volume $DATA_VOLUME could not be deleted (a container still uses it), so your old progress stays."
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
            ok "Upgrading OpsBench in $INSTALL_DIR. Your progress is kept."
            ;;
        clean|wipe)
            target=$(clean_target)
            read_carry_over "$OLD_DIR"
            backup_progress "$target" \
                || fail "The copy of your progress could not be made, so nothing was changed. Run the installer again and choose 1 (upgrade and keep everything), or email $SUPPORT."
            clean_old_install "$target"
            [ "$REINSTALL_MODE" = wipe ] && delete_data_volume
            use_install_dir "$target" reset
            write_carry_over
            if [ "$REINSTALL_MODE" = wipe ]; then
                ok "Installing fresh in $INSTALL_DIR."
            else
                ok "Installing fresh in $INSTALL_DIR. Your progress is kept (it is in Docker's volume $DATA_VOLUME)."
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
        warn "Could not tell which images the new version uses, so no old image was removed."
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
    [ "$removed" -gt 0 ] && ok "Removed $removed old OpsBench image(s) the new version does not use."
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
            ok "Keeping port $port from .env."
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
        ok "Keeping port $port, which OpsBench already runs on."
        return 0
    fi
    if port_in_use 80; then
        port=$(next_free_port "$FALLBACK_PORT") \
            || fail "No free port from $FALLBACK_PORT on. Set DEVOPS_LABS_PORT=<free port> in $INSTALL_DIR/.env and re-run."
        PORT_PLAN=fallback
        PORT_REASON="port 80 is used by another program on this computer, so OpsBench uses port $port"
        ok "Port 80 is used by another program (left alone). OpsBench will use port $port."
    else
        port=80
        PORT_PLAN=try80
        ok "Port 80 looks free. OpsBench will try it first, so the address needs no port number."
    fi
    env_set DEVOPS_LABS_PORT "$port"
}

write_env() {
    local env_file="$INSTALL_DIR/.env"
    say "Writing $env_file"
    mkdir -p "$INSTALL_DIR"
    if [ -f "$env_file" ] && grep -q "^DEVOPS_LABS_LICENSE_KEY=.." "$env_file"; then
        ok "An existing .env already has a license key; keeping it. Delete it to redo."
    else
        local key
        if [ -n "${DEVOPS_LABS_LICENSE_KEY:-}" ]; then
            key="$DEVOPS_LABS_LICENSE_KEY"
        elif can_prompt; then
            prompt visible key "    License key you were emailed (eyJ...): "
        else
            fail "DEVOPS_LABS_LICENSE_KEY is not set and no interactive terminal is available. Add it to $INSTALL_DIR/.env and re-run."
        fi
        env_set DEVOPS_LABS_LICENSE_KEY "$key"
        ok "License key saved in .env."
    fi
    chmod 600 "$env_file" 2>/dev/null || true  # chmod no-op on Windows FS; ignore.
    choose_port
}

# ---- the friendly name (hosts file) ------------------------------------------------------------

hosts_line() { printf '127.0.0.1 %s %s' "$OPSBENCH_NAME" "$HOSTS_MARKER"; }

# The script that edits the hosts file. It runs through ONE sudo call (or directly when the file is
# writable, as in the tests). It adds or removes only lines that end with the marker, keeps every
# other line byte for byte (a CR at the end included, so CRLF files stay CRLF), and writes the file
# in place, so its owner, permissions and security labels stay as they were.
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

# $1 = add|remove, $2 = 1 to go through sudo, $3 = 1 for sudo without asking (fails if it would ask).
hosts_edit() {
    local mode="$1" use_sudo="$2" nonint="${3:-0}"
    # Administrator rights are for the system hosts file only, never for a path from the environment.
    if [ "$use_sudo" = 1 ] && [ "$HOSTS_FILE" != "$SYSTEM_HOSTS_FILE" ]; then
        return 1
    fi
    if [ "$use_sudo" = 1 ]; then
        if [ "$nonint" = 1 ]; then
            sudo -n /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$mode" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER"
        else
            sudo -p "    Your password for this computer (it is not shown as you type): " \
                /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$mode" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER"
        fi
    else
        /bin/sh -c "$HOSTS_EDIT_SCRIPT" opsbench-hosts "$mode" "$HOSTS_FILE" "$(hosts_line)" "$HOSTS_MARKER"
    fi
}

# Lines ending in the marker, CR and trailing spaces taken off.
hosts_marked_lines() {
    [ -f "$HOSTS_FILE" ] || return 0
    awk -v m="$HOSTS_MARKER" '{ l = $0; sub(/\r$/, "", l); sub(/[ \t]+$/, "", l)
        n = length(l) - length(m); if (n > 0 && substr(l, n + 1) == m) print l }' "$HOSTS_FILE"
}
hosts_has_line() { [ "$(hosts_marked_lines)" = "$(hosts_line)" ]; }

# Does this computer find the name (from the hosts file)? Tries for a few seconds: macOS may take a
# moment to notice the change.
name_resolves() {
    local i
    for i in 1 2 3 4 5; do
        case "$(detect_os)" in
            macos)
                dscacheutil -q host -a name "$OPSBENCH_NAME" 2>/dev/null | grep -q '^ip_address: 127\.0\.0\.1$' && return 0
                ;;
            linux)
                getent ahostsv4 "$OPSBENCH_NAME" 2>/dev/null | grep -q '^127\.0\.0\.1[[:space:]]' && return 0
                ;;
            *)
                return 1
                ;;
        esac
        [ "$i" -lt 5 ] && sleep 1
    done
    return 1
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

use_friendly_name() {
    [ "$(env_get DEVOPS_LABS_PUBLIC_HOST)" = "$OPSBENCH_NAME" ] || env_set DEVOPS_LABS_PUBLIC_HOST "$OPSBENCH_NAME"
    state_add PUBLIC_HOST "$OPSBENCH_NAME"
    NAME_REASON="$1"
    ok "OpsBench opens at the name $OPSBENCH_NAME ($1)."
}

# Section 15 A of the design: offer the hosts-file name; any "no" falls back to opsbench.localhost.
setup_friendly_name() {
    say "Choosing the address OpsBench opens at"
    local current os why="" need_sudo=0 nonint=0
    os=$(detect_os)
    current=$(env_get DEVOPS_LABS_PUBLIC_HOST)
    # A name the learner set up themselves wins; OpsBench does not offer its own on top of it.
    if [ -n "$current" ] && [ "$current" != "$OPSBENCH_NAME" ] && [ "$current" != "$DEFAULT_PUBLIC_HOST" ] \
        && [ "$current" != "$(state_get PUBLIC_HOST)" ]; then
        NAME_REASON="you set the name $current in .env"
        ok "Keeping your own name $current from .env."
        return 0
    fi
    if hosts_has_line && name_resolves; then
        use_friendly_name "the name $OPSBENCH_NAME is already set up on this computer"
        return 0
    fi
    if [ "$os" != macos ] && [ "$os" != linux ]; then
        why="this installer cannot add names on this system (on Windows, install.ps1 can)"
    elif [ "${DEVOPS_LABS_FRIENDLY_NAME:-}" = skip ]; then
        why="DEVOPS_LABS_FRIENDLY_NAME=skip was set"
    elif [ ! -f "$HOSTS_FILE" ]; then
        why="there is no hosts file at $HOSTS_FILE"
    elif [ -w "$HOSTS_FILE" ]; then
        need_sudo=0
    elif [ "$HOSTS_FILE" != "$SYSTEM_HOSTS_FILE" ]; then
        why="the hosts file $HOSTS_FILE (set with DEVOPS_LABS_HOSTS_FILE) cannot be written, and administrator rights are used for $SYSTEM_HOSTS_FILE only"
    elif command -v sudo >/dev/null 2>&1; then
        need_sudo=1
    else
        why="this computer has no sudo to make the change"
    fi
    if [ -z "$why" ]; then
        if [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" = "1" ]; then
            # Unattended: no question, and sudo only if it would not ask for a password.
            nonint=1
        elif ! can_prompt; then
            why="there was no terminal to ask you (run the installer again in a terminal to add it)"
        elif ! ask_enter_or_skip "OpsBench would like to add the name $OPSBENCH_NAME to this computer so it opens at a friendly address. This needs your password once. Press Enter to continue or S to skip."; then
            why="you chose to skip it"
        fi
    fi
    if [ -z "$why" ]; then
        if hosts_edit add "$need_sudo" "$nonint"; then
            state_add HOSTS_LINE 1
            if hosts_has_line && name_resolves; then
                use_friendly_name "the name $OPSBENCH_NAME was added to this computer"
                return 0
            fi
            why="it was added, but this computer does not find it yet"
        else
            why="the change was not allowed (no administrator rights, or no password given)"
        fi
    fi
    if [ "$current" = "$OPSBENCH_NAME" ]; then
        env_unset DEVOPS_LABS_PUBLIC_HOST
    fi
    NAME_REASON="the name $OPSBENCH_NAME was not added: $why"
    ok "Not adding $OPSBENCH_NAME ($why). OpsBench opens at $DEFAULT_PUBLIC_HOST instead; that is fine."
}

# ---- start ------------------------------------------------------------------------------------

# Start the api on $1 and wait up to $2 seconds for /healthz on this computer. Fails early when the
# app answers inside its container but not on the port: the runtime is not passing the port through
# (rootless engines and some VMs refuse ports below 1024 even when nothing else uses them).
start_api_and_wait() {
    local port="$1" budget="$2" start inside_ok=0
    (cd "$INSTALL_DIR" && docker compose up -d --force-recreate api) || return 1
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

start_stack() {
    # Lab containers this install's app started are removed BEFORE the pull+recreate, so no running
    # lesson keeps a stale image alive (a learner upgrading would otherwise see the new API talking
    # to an old Gitea sidecar or workspace-terraform until they "End lab"). Only labs stamped with
    # this install's id (label devops-labs.install) are touched: the labs of another OpsBench on
    # the same computer stay. When the id cannot be told (the old app is not running), nothing is
    # removed here; the app removes its own left-over labs and their networks when it starts.
    say "Stopping any running lab containers (so the upgrade actually takes effect)"
    [ -n "$OLD_INSTALL_ID" ] || find_old_install_id
    remove_own_labs

    # Pull BOTH the api image AND the lab images. Without `--profile images`,
    # `docker compose pull` only pulls the api; the per-lesson images stay on
    # whatever the user had cached from last time, which is exactly the "stuck
    # on stale containers" bug this installer is trying to avoid. One pull up
    # front is slower, but the next lab start is instant and uses the fix.
    say "Pulling images (first time: about two minutes; upgrades: seconds)"
    (cd "$INSTALL_DIR" && docker compose --profile images pull) \
        || fail "Pull failed. Usually a token problem; re-run the installer to re-login."

    say "Starting the stack"
    # --force-recreate: if a previous install left an api container around with
    # a stale port mapping OR an older image id, docker compose up alone would
    # just start it again with the old binding. Force-recreate ensures the
    # current .env + freshly-pulled image win.
    if [ "$PORT_PLAN" = try80 ]; then
        if start_api_and_wait 80 90; then
            PORT_REASON="port 80 was free, so the address needs no port number"
            ok "OpsBench answers on port 80."
        else
            local fallback
            warn "Port 80 cannot be used on this computer (another program has it, or the container runtime does not allow it). Nothing else was changed."
            (cd "$INSTALL_DIR" && docker compose down) >/dev/null 2>&1 || true
            fallback=$(next_free_port "$FALLBACK_PORT") \
                || fail "No free port from $FALLBACK_PORT on. Set DEVOPS_LABS_PORT=<free port> in $INSTALL_DIR/.env and re-run."
            env_set DEVOPS_LABS_PORT "$fallback"
            PORT_REASON="port 80 could not be used on this computer, so OpsBench uses port $fallback"
            ok "Using port $fallback instead."
            (cd "$INSTALL_DIR" && docker compose up -d --force-recreate api) \
                || fail "OpsBench's container did not start on port $fallback. Email $SUPPORT with the output above."
        fi
    else
        (cd "$INSTALL_DIR" && docker compose up -d --force-recreate api)
    fi

    # Reclaim disk from the previous version's now-untagged image layers. `docker
    # compose pull` replaces tags like `devops-labs-api:0` in place, which leaves
    # the OLD layers dangling (no tag, no running container). After enough
    # upgrades a single customer accumulates 10-20 GB of these; one real user
    # reclaimed 16.75 GB with `docker system prune -a` after running the labs
    # for a few weeks. `image prune -f` only touches dangling images; it never
    # removes a tagged image or anything a container is using, so it's safe to
    # run every install. Build cache follows the same lifecycle on local dev,
    # but customers using prebuilt images never touch it.
    local reclaimed
    reclaimed=$(docker image prune -f 2>&1 | sed -n 's/.*Total reclaimed space: \(.*\)/\1/p')
    if [ -n "$reclaimed" ] && [ "$reclaimed" != "0B" ]; then
        ok "Reclaimed $reclaimed of disk from old image layers."
    fi
    say "Confirming the license took effect"
    local port
    # env_get strips CR, whitespace and quotes. Without this, a Windows-style line
    # ending in .env would leave an invisible \r in $port and every curl below
    # would silently fail against a malformed URL.
    port=$(env_get DEVOPS_LABS_PORT)
    # Belt-and-suspenders: port must be a reasonable positive integer.
    case "$port" in
        ''|*[!0-9]*)
            fail "DEVOPS_LABS_PORT in $INSTALL_DIR/.env is not a valid number (got '$port'). Fix it and re-run."
            ;;
    esac
    echo "    (polling http://localhost:$port/api/license)"
    # Poll /api/license for up to 60s. Each attempt caps at 2s so a slow or
    # hung API doesn't blow the whole budget on one call. First-start boots
    # can take a while after a cold image pull.
    local tries=0 status=""
    while [ $tries -lt 30 ]; do
        status=$(curl -fsS --max-time 2 "http://localhost:$port/api/license" 2>/dev/null | tr -d ' \n' || true)
        [ -n "$status" ] && break
        sleep 2
        tries=$((tries + 1))
    done
    local kind
    kind=$(printf '%s' "$status" | sed -n 's/.*"kind":"\([^"]*\)".*/\1/p')
    # Teardown helper: a bad license state should leave nothing half-running.
    # Dumps the last 40 lines of the api log first so the user sees what
    # actually went wrong (an expired key, a crash, a port conflict etc.).
    stop_and_fail() {
        warn "Container port mapping (so you can see where traffic should land):"
        (docker port devops-labs-api-1 2>&1) | sed 's/^/        /' >&2 || true
        warn "Last 40 lines of the api container log (for diagnosis):"
        (cd "$INSTALL_DIR" && docker compose logs api --tail 40 2>&1) | sed 's/^/        /' >&2 || true
        warn "Tearing down the half-started stack so it doesn't sit in a broken state..."
        (cd "$INSTALL_DIR" && docker compose down) >/dev/null 2>&1 || true
        fail "$1"
    }
    case "$kind" in
        licensed)
            ok "License is active."
            ;;
        no-key|refused)
            # The app has its own enter-a-key screen (design section 14), so it keeps running: this
            # is how a reinstall that carried over an older key ends, and the progress is safe.
            if [ "$kind" = no-key ]; then
                LICENSE_NOTE="OpsBench needs your licence key: it asks for it when it opens. Paste the key you were emailed and press Activate. No key yet? Email $SUPPORT."
            else
                LICENSE_NOTE="Your licence key was not accepted (keys from before this version no longer work). OpsBench asks for a key when it opens: paste the new key you were emailed and press Activate. No new key yet? Email $SUPPORT."
            fi
            warn "$LICENSE_NOTE"
            ;;
        expired-grace)
            warn "License is in the 3-day grace period. The app works, but please renew soon."
            ;;
        expired-blocked)
            stop_and_fail "License is expired past its 3-day grace period. The API will return 503 on every request. Email $SUPPORT for a renewal, then update $INSTALL_DIR/.env with the new key and re-run."
            ;;
        "")
            stop_and_fail "The API never responded on http://localhost:$port/api/license after 60s. Likely a boot issue; check 'docker compose -p devops-labs logs api' for the real error."
            ;;
        *)
            stop_and_fail "Unexpected license state '$kind'. Run 'curl -s http://localhost:$port/api/license' for the full response."
            ;;
    esac
    compute_final_url "$port"
}

# The address to print and open: the name in .env (the friendly name when it was set up), else
# opsbench.localhost, with the port unless it is 80.
compute_final_url() {
    local port="$1" host
    host=$(env_get DEVOPS_LABS_PUBLIC_HOST)
    case "$host" in
        ''|*[!A-Za-z0-9.-]*) host="$DEFAULT_PUBLIC_HOST" ;;
    esac
    FINAL_URL=$(public_url "$host" "$port")
    # Safari does not resolve *.localhost names (Apple's networking refuses them), and neither do the
    # other browsers built on Apple's WebKit (DuckDuckGo, Orion). A Mac whose default browser is one of
    # them opens the plain localhost address instead.
    if [ "$(detect_os)" = "macos" ] && [ "$host" != "${host%.localhost}" ]; then
        case "$(mac_default_browser)" in
            ''|com.apple.safari*|com.duckduckgo.*|com.kagi.*)
                FINAL_URL=$(public_url localhost "$port")
                NAME_REASON="$NAME_REASON; your default browser (Safari or another WebKit browser) does not open .localhost names, so the plain localhost address is used"
                ;;
        esac
    fi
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
            open "$url" >/dev/null 2>&1 || true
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
unset DEVOPS_LABS_LICENSE_KEY DEVOPS_LABS_PORT DEVOPS_LABS_PUBLIC_HOST DEVOPS_LABS_ALLOWED_HOSTS DEVOPS_LABS_VERSION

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
    # Safari and the other WebKit browsers do not open *.localhost names.
    if [ "$OS" = Darwin ] && [ "$host" != "${host%.localhost}" ]; then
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
        Darwin) with_timeout 30 open "$1" >>"$LOG" 2>&1 ;;
        Linux) with_timeout 30 xdg-open "$1" >>"$LOG" 2>&1 ;;
        *) return 1 ;;
    esac
}

do_start() {
    local port url
    [ -f "$OPSBENCH_HOME/compose.yaml" ] \
        || fail_with "OpsBench's files are missing from $OPSBENCH_HOME. Run the OpsBench installer again to put them back."
    port=$(port_of_env)
    if runtime_ready && healthy "$port"; then
        log "already running"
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
    ok "$app"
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
    ok "$dir/$file"
}

install_launcher() {
    local os
    os=$(detect_os)
    say "Installing the OpsBench launcher"
    case "$os" in
        macos)
            curl -fsSL "$RAW/OpsBench.icns" -o "$INSTALL_DIR/OpsBench.icns" 2>/dev/null || rm -f "$INSTALL_DIR/OpsBench.icns"
            write_launcher_script
            write_mac_app "OpsBench" start fun.opsbench.launcher || true
            write_mac_app "Stop OpsBench" stop fun.opsbench.stop || true
            LAUNCHER_HOW="open OpsBench from Launchpad, Spotlight or your Applications folder"
            ;;
        linux)
            curl -fsSL "$RAW/opsbench.png" -o "$INSTALL_DIR/opsbench.png" 2>/dev/null || rm -f "$INSTALL_DIR/opsbench.png"
            write_launcher_script
            write_desktop_entry opsbench.desktop "OpsBench" start "Start OpsBench and open it in your browser"
            write_desktop_entry opsbench-stop.desktop "Stop OpsBench" stop "Stop OpsBench (your progress is kept)"
            if command -v update-desktop-database >/dev/null 2>&1; then
                update-desktop-database "$(apps_dir)" >/dev/null 2>&1 || true
            fi
            LAUNCHER_HOW="open OpsBench from your applications menu"
            ;;
        *)
            LAUNCHER_HOW="on Windows, run install.ps1 in PowerShell to get the Start menu and Desktop shortcuts"
            warn "No launcher here: $LAUNCHER_HOW."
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
    say "Making OpsBench come back after a restart"
    case "$(detect_os)/${RUNTIME_KIND:-docker}" in
        macos/rancher|linux/rancher) rancher_start_at_login ;;
        macos/docker) docker_desktop_start_at_login_mac ;;
        linux/docker) docker_start_at_login_linux ;;
        *) LOGIN_REPORT="Not changed on this system. Open OpsBench after a restart." ;;
    esac
    ok "$LOGIN_REPORT"
}

finish() {
    echo
    say "Done. OpsBench is running at $FINAL_URL"
    echo "    Address chosen: $FINAL_URL ($NAME_REASON; $PORT_REASON)."
    case "$FINAL_URL" in
        *opsbench.localhost*) echo "    (http://localhost${FINAL_URL##*.localhost} works too.)" ;;
    esac
    echo "    From now on: ${LAUNCHER_HOW:-open OpsBench from your applications}. It starts everything"
    echo "    and opens your browser. 'Stop OpsBench' stops it; your progress is kept."
    echo "    After a restart: $LOGIN_REPORT"
    echo "    OpsBench's folder: $INSTALL_DIR"
    if [ -n "$BACKUP_FILE" ]; then
        echo "    A copy of your progress from before the clean-up: $BACKUP_FILE"
    fi
    if [ -n "$LICENSE_NOTE" ]; then
        echo "    Licence: $LICENSE_NOTE"
    fi
    if [ "$INSTALL_DIR" = "$NEW_DEFAULT_DIR" ] || [ "$INSTALL_DIR" = "$LEGACY_DIR" ]; then
        echo "    To remove OpsBench later: curl -fsSL $RAW/install.sh | bash -s -- --uninstall"
    else
        echo "    To remove OpsBench later: curl -fsSL $RAW/install.sh | DEVOPS_LABS_HOME=$(printf '%q' "$INSTALL_DIR") bash -s -- --uninstall"
    fi
    open_browser "$FINAL_URL"
}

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

remove_hosts_line() {
    [ -n "$(hosts_marked_lines)" ] || return 0
    local manual="To remove it yourself, delete the line ending in '$HOSTS_MARKER' from $HOSTS_FILE."
    if [ -w "$HOSTS_FILE" ]; then
        hosts_edit remove 0 && { ok "Removed the OpsBench line from $HOSTS_FILE"; return 0; }
    elif [ "$HOSTS_FILE" != "$SYSTEM_HOSTS_FILE" ]; then
        warn "The OpsBench line in $HOSTS_FILE was left: that file cannot be written, and administrator rights are used for $SYSTEM_HOSTS_FILE only. $manual"
        return 0
    elif ! command -v sudo >/dev/null 2>&1; then
        warn "The OpsBench line in $HOSTS_FILE was left: this computer has no sudo. $manual"
        return 0
    elif [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" = "1" ]; then
        hosts_edit remove 1 1 && { ok "Removed the OpsBench line from $HOSTS_FILE"; return 0; }
    elif can_prompt && ask_enter_or_skip "OpsBench added the name $OPSBENCH_NAME to this computer. Removing it needs your password once. Press Enter to continue or S to skip."; then
        hosts_edit remove 1 && { ok "Removed the OpsBench line from $HOSTS_FILE"; return 0; }
    fi
    warn "The OpsBench line in $HOSTS_FILE was left in place. $manual"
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

uninstall_main() {
    say "Removing OpsBench from this computer"
    if ! confirm "Remove OpsBench (the app, its shortcuts, the name it added and the login item it turned on)? Your progress is kept unless you also choose to delete it. [y/N]:" N; then
        echo "    Nothing was changed."
        return 0
    fi
    local wipe=0
    if [ -f "$INSTALL_DIR/compose.yaml" ] && command -v docker >/dev/null 2>&1 \
        && with_timeout 20 docker info >/dev/null 2>&1; then
        if [ "${DEVOPS_LABS_UNINSTALL_DELETE_DATA:-0}" = 1 ] \
            || { can_prompt && [ "${DEVOPS_LABS_AUTO_INSTALL:-0}" != 1 ] \
                && confirm "Also delete your progress and lab files? This cannot be undone. [y/N]:" N; }; then
            wipe=1
            (cd "$INSTALL_DIR" && docker compose down -v) >/dev/null 2>&1 || true
            ok "Stopped OpsBench and deleted its data."
        else
            (cd "$INSTALL_DIR" && docker compose down) >/dev/null 2>&1 || true
            ok "Stopped OpsBench (your progress is kept in Docker's volume devops-labs_data)."
        fi
    elif [ -f "$INSTALL_DIR/compose.yaml" ]; then
        # With the runtime down nothing can be stopped, and the container would come back with it.
        warn "Your container runtime (Docker Desktop or Rancher Desktop) is not running, so OpsBench's container could not be stopped and removed. Start the runtime and run this uninstall again to finish; nothing of your progress was deleted."
    fi
    remove_launcher
    remove_hosts_line
    undo_start_at_login
    local recorded
    recorded=$(state_get PUBLIC_HOST)
    if [ -n "$recorded" ] && [ "$(env_get DEVOPS_LABS_PUBLIC_HOST)" = "$recorded" ]; then
        env_unset DEVOPS_LABS_PUBLIC_HOST
    fi
    rm -f "$(state_file)" "$INSTALL_DIR/launcher.log" "$INSTALL_DIR/launcher.log.previous"
    if [ "$wipe" = 1 ] && { [ "$INSTALL_DIR" -ef "$HOME" ] || [ "$INSTALL_DIR" -ef / ]; }; then
        # DEVOPS_LABS_HOME pointed at the home folder itself: never delete that.
        warn "$INSTALL_DIR is not a folder of its own, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    elif [ "$wipe" = 1 ] && in_source_checkout "$INSTALL_DIR"; then
        # A folder inside a source checkout is someone's project: never delete it.
        warn "$INSTALL_DIR is part of a source checkout, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    elif [ "$wipe" = 1 ]; then
        rm -rf "$INSTALL_DIR"
        ok "Removed $INSTALL_DIR"
    elif [ -d "$INSTALL_DIR" ]; then
        ok "Kept $INSTALL_DIR (your licence key and settings), so installing again picks up where you left off."
    fi
    say "OpsBench is removed. Your container runtime (Docker Desktop or Rancher Desktop) was left installed."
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
