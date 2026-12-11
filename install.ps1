# OpsBench installer for Windows (PowerShell 5.1+ or PowerShell 7+).
# Equivalent to install.sh, same semantics, same output file layout.
#
# Walkthrough:
#   1. Checks prerequisites: Docker, Docker Compose v2, port, disk, RAM.
#   2. Asks for the GitHub pull token and logs into ghcr.io.
#   2b. Finds an older OpsBench (its app container through Docker labels, its folder, its data
#      volume) and offers: 1 upgrade and keep everything (the default), 2 clean up and install fresh
#      keeping the progress, 3 remove everything and start over. Before any clean-up it saves a copy
#      of the progress in <install folder>\backups\ (with the old app stopped). The old app is only
#      removed once the new one is downloaded (step 6); if the installer stops before that, the old
#      app is started again. The learner's own port and names in the old .env are kept. The
#      uninstall keeps the backups folder unless the learner also chooses to delete it.
#   3. Downloads compose.yaml and .env.example into %USERPROFILE%\opsbench\ (an older install in
#      %USERPROFILE%\devops-labs that is upgraded stays there).
#   4. Asks for your license key, writes .env, picks the port (80 if it can be used).
#   5. Chooses the address: http://opsbench.localhost (with :<port> unless the port is 80). Names
#      ending in .localhost reach this computer by themselves, so nothing is added to the hosts file
#      and Windows asks for nothing. An older install that has the hosts-file name ($OldHostsName
#      below) keeps answering at it; its shortcuts move to opsbench.localhost.
#   6. Pulls the app's image and starts it. The app prepares the lab images itself, in the background
#      (since v0.13.0); lab images already on this computer (an upgrade) are refreshed here, so the
#      new app never runs old labs. The app signs in with the access code, which is kept in .env and
#      handed to it by compose.yaml. Every lab image is pulled up front instead when the app could not
#      sign in for them (no access code in .env, and the engine keeps its sign-in in a credential
#      store) or with DEVOPS_LABS_PRELOAD_LABS=1 below.
#   7. Confirms /api/license shows kind=licensed.
#   8. Adds OpsBench and Stop OpsBench to the Start menu (and OpsBench to the Desktop), and turns
#      on "start at login" for the container runtime where that is safe.
#
# Re-run any time. Existing .env values survive, the port included.
#
# Remove OpsBench (the shortcuts, the login item this installer turned on, and the hosts-file name an
# older version added; removing that one may show the Windows "allow changes" prompt):
#   $env:DEVOPS_LABS_UNINSTALL = '1'; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
#
# Paths you can point somewhere else (used for testing, so the real ones are never touched):
#   DEVOPS_LABS_HOME, DEVOPS_LABS_HOSTS_FILE, DEVOPS_LABS_START_MENU_DIR, DEVOPS_LABS_DESKTOP_DIR,
#   DEVOPS_LABS_STARTUP_DIR, DEVOPS_LABS_DOCKER_SETTINGS (only ever read), DEVOPS_LABS_RAW.
# DEVOPS_LABS_HOSTS_FILE is read to find an older install's name and edited only by the uninstall.
# DEVOPS_LABS_PRELOAD_LABS=1 also pulls every lab image during the install (support, or a slow line
# you want done in one go). Without it the app is pulled, plus the lab images that are already here
# (an upgrade); the app fetches the rest itself.
# What the learner sees is kept short and plain (no tool names); the details of every step, the
# engine's raw output included, go to the install log (install.log in the install folder).
# DEVOPS_LABS_AUTO_INSTALL=1 with an older install found takes choice 1 (upgrade and keep
# everything); nothing is ever deleted unattended.
# OPSBENCH_SELFTEST=1 installs nothing: it runs the installer's own checks on this computer (files
# only in the temporary folder) and prints PASS or FAIL for each. See docs/WINDOWS_INSTALL_TEST.md.
#
# Windows PowerShell 5.1 (the one every Windows has) and PowerShell 7 must both run this file, most
# often as `irm <url> | iex`. Rules that keep it that way:
#   - Pure ASCII, no byte order mark: 5.1 decodes a downloaded script without a BOM as the ANSI code
#     page, so any other character would turn into something else.
#   - None of the newer syntax: no ??, ?., ternary a ? b : c, && or || between commands, `e or `u{}.
#   - Native programs (docker, icacls) run with $ErrorActionPreference = 'Continue': 5.1 turns any
#     line a redirected native program writes to stderr into a terminating error under 'Stop'.
#   - Files are written with [IO.File] and an explicit encoding (5.1's Set-Content, Add-Content and
#     Out-File write ANSI or UTF-16, and -Encoding UTF8 adds a BOM).
#   - Never `exit` from the installer itself: under `irm | iex` it would close the window before the
#     learner can read the message. Fail throws; the main block shows the message and waits.
# The line below is enforced only when the file is run with -File; under `iex` PowerShell ignores it,
# so the version is also checked when the script starts.
#Requires -Version 5.1

# The caller's setting is put back at the end: under `irm | iex` this script runs in the learner's
# own PowerShell session.
$script:CallerErrorAction = $ErrorActionPreference
$ErrorActionPreference = 'Stop'
# Windows PowerShell 5.1 may offer only TLS 1.0 by default; GitHub and ghcr.io need TLS 1.2. Adding it
# keeps whatever the system already allows. (PowerShell 7 ignores this setting for its own downloads.)
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
# Windows or not (a test run on macOS). $IsWindows does not exist in Windows PowerShell 5.1.
$script:OnWindows = ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT)

# The name older versions of this installer added to the hosts file, in the line
# "127.0.0.1 opsbench.teach # OpsBench". New installs no longer add it: plain http://opsbench.teach
# shows "Not Secure" in browsers, and it needed the Windows "allow changes" prompt. It returns with a
# certificate in the packaged installer (issue #50). It is kept here so an upgrade keeps answering at
# it where the line exists (never removed on upgrade), and so the uninstall removes the line.
$OldHostsName = "opsbench.teach"
# Every hosts line this installer writes ends with this marker; it is how the line is found again.
$HostsMarker = "# OpsBench"

# Internal names stay as they were (design section 7): the Docker project, the data volume that
# holds progress and licence state, the image names and the lab label. The progress is found by the
# volume's name, whatever folder an install was made from.
$ComposeProject = "devops-labs"
$DataVolume = "devops-labs_data"
$ImagePrefix = "ghcr.io/limanalhassan/devops-labs-"
$LabLabel = "devops-labs.lab"
# The app stamps every lab container and lab network it starts with its own install id (kept in
# install.json in the data volume). A clean-up removes lab containers by that id only, so another
# OpsBench on the same computer (a second copy, a development copy) keeps its labs.
$InstallLabel = "devops-labs.install"
# New installs go to %USERPROFILE%\opsbench. Installs made by older versions live in
# %USERPROFILE%\devops-labs; an upgrade leaves them there.
$NewDefaultDir = Join-Path $env:USERPROFILE "opsbench"
$LegacyDir = Join-Path $env:USERPROFILE "devops-labs"
$HomeOverride = $env:DEVOPS_LABS_HOME
function Test-InstallFiles ($d) {
    return ([bool]$d -and ((Test-Path (Join-Path $d "compose.yaml")) -or (Test-Path (Join-Path $d ".env"))))
}
if ($HomeOverride) { $InstallDir = $HomeOverride }
elseif (Test-InstallFiles $NewDefaultDir) { $InstallDir = $NewDefaultDir }
elseif (Test-InstallFiles $LegacyDir) { $InstallDir = $LegacyDir }
else { $InstallDir = $NewDefaultDir }
$Raw = if ($env:DEVOPS_LABS_RAW) { $env:DEVOPS_LABS_RAW } else { "https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main" }
$SystemHostsFile = if ($env:SystemRoot) { Join-Path $env:SystemRoot "System32\drivers\etc\hosts" } else { "" }
# A file named in DEVOPS_LABS_HOSTS_FILE is only edited when it can already be written: the Windows
# "allow changes" step is used for the system hosts file and nothing else.
$HostsFile = if ($env:DEVOPS_LABS_HOSTS_FILE) { $env:DEVOPS_LABS_HOSTS_FILE } else { $SystemHostsFile }
$StartMenuDir = if ($env:DEVOPS_LABS_START_MENU_DIR) { $env:DEVOPS_LABS_START_MENU_DIR } else { [Environment]::GetFolderPath('Programs') }
$DesktopDir = if ($env:DEVOPS_LABS_DESKTOP_DIR) { $env:DEVOPS_LABS_DESKTOP_DIR } else { [Environment]::GetFolderPath('Desktop') }
$StartupDir = if ($env:DEVOPS_LABS_STARTUP_DIR) { $env:DEVOPS_LABS_STARTUP_DIR } else { [Environment]::GetFolderPath('Startup') }
$DockerSettingsOverride = $env:DEVOPS_LABS_DOCKER_SETTINGS
$GhcrUser = "limanalhassan"
# Where every message sends people for help, keys and renewals.
$Support = "support@opsbench.fun"
$MinDiskGb = 10
$MinRamGb = 8
# Port order for a NEW install: 80 (the address needs no port) if it really works, else 8224, else
# the next free port after it. An existing install keeps the port already in its .env.
$FallbackPort = 8224
# The address OpsBench opens at: http://opsbench.localhost, with :<port> unless the port is 80.
# Names ending in .localhost reach this computer in Chrome, Edge and Firefox by themselves (no hosts
# file), and http://localhost:<port> keeps working everywhere. The installer's own checks always use
# 127.0.0.1, never this name.
$DefaultPublicHost = "opsbench.localhost"
# Records what this installer turned on, so the uninstaller undoes exactly that.
$StateFileName = ".opsbench-installed"
# Put in front of every `irm ... | iex` this installer prints: Windows PowerShell 5.1 may not offer
# TLS 1.2 by itself, and GitHub needs it (3072 is TLS 1.2; the name Tls12 is missing on some systems).
$TlsPrefix = '[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; '

$LauncherName = "OpsBench.ps1"
$StartupShortcutName = "OpsBench runtime.lnk"

$script:PortPlan = "keep"
$script:PortReason = ""
$script:NameReason = ""
$script:LoginReport = ""
$script:FinalUrl = ""
$script:RuntimeKind = "docker"
# What to do in the browser when OpsBench uses accounts (logging in, moving the account): one line for
# the final message, set from the kind /api/license answers.
$script:AccountNote = ""
# $true when the install has no licence key yet: Start-Stack asks for one only if the app wants it.
$script:NeedKey = $false

# Drop any inherited DEVOPS_LABS_* process env vars. Docker compose checks the
# process env BEFORE the .env file, so a stale empty value from a prior shell
# session would silently override the real key in .env. Unsetting here forces
# .env to be the single source of truth. DEVOPS_LABS_HOME was already captured
# into $InstallDir above.
$env:DEVOPS_LABS_LICENSE_KEY = $null
$env:DEVOPS_LABS_PORT = $null
$env:DEVOPS_LABS_HOME = $null
$env:DEVOPS_LABS_VERSION = $null
$env:DEVOPS_LABS_PUBLIC_HOST = $null
$env:DEVOPS_LABS_ALLOWED_HOSTS = $null
# The computer id is read from the computer itself (Set-MachineIdEnv), never taken from the environment.
$env:OPSBENCH_MACHINE_ID = $null
# A project name or compose file left in the environment would win over compose.yaml's own
# `name: devops-labs`, and the app would start with a new, empty data volume next to the one that
# holds the progress.
$env:COMPOSE_PROJECT_NAME = $null
$env:COMPOSE_FILE = $null

# If a pre-filled .env exists in the install dir, pick up every value from it
# so a low-friction customer can edit two blanks and run the installer unattended.
# Existing process env vars still win (letting a scripted install override).
# The names it set are kept in $script:LoadedEnvKeys, so a switch to another install folder can drop them.
$script:LoadedEnvKeys = @()
function Import-EnvFile ($envFile) {
    if (-not (Test-Path $envFile)) { return }
    foreach ($line in (Get-Content $envFile -Encoding UTF8)) {
        if ($line -match '^\s*([A-Z_][A-Z0-9_]*)\s*=\s*(.*)$') {
            $k = $Matches[1]; $v = $Matches[2]
            # Strip one layer of surrounding single or double quotes.
            if ($v -match "^'(.*)'$" -or $v -match '^"(.*)"$') {
                $v = $Matches[1]
            }
            if (-not [Environment]::GetEnvironmentVariable($k, 'Process')) {
                [Environment]::SetEnvironmentVariable($k, $v, 'Process')
                $script:LoadedEnvKeys += $k
            }
        }
    }
}
# A .env that cannot be read must not end the script here, before the part that shows a failure with
# its log and the support address: the error is kept and shown there.
$script:EarlyError = $null
try { Import-EnvFile (Join-Path $InstallDir ".env") } catch { $script:EarlyError = $_ }

# ---- messages and the run log ------------------------------------------------------------------

# Every message is also written to a log the learner can send. It starts in the temporary folder
# (%TEMP%) and moves into the install folder once that exists (install.log). Only the installer's own
# messages go in, never what is typed at a question, so the licence key and the pull token are never
# in it; as a second guard, every value in $script:Secrets is replaced by [hidden] before a line is
# written. Start-Transcript is not used: it can record what is typed at Read-Host.
$script:Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:RunLog = Join-Path ([IO.Path]::GetTempPath()) ("opsbench-install-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + ".log")
$script:Secrets = @()
$script:FailMessage = ""

function Add-Secret ($s) { if ("$s".Length -ge 4) { $script:Secrets += "$s" } }

function Write-RunLog ($m) {
    if (-not $script:RunLog) { return }
    $line = "$m"
    foreach ($s in @($script:Secrets + @("$env:GHCR_TOKEN", "$env:DEVOPS_LABS_LICENSE_KEY", "$script:CarryKey", "$script:CarryToken"))) {
        if ($s.Length -ge 4) { $line = $line.Replace($s, '[hidden]') }
    }
    try {
        [IO.File]::AppendAllText($script:RunLog, (Get-Date -Format 'HH:mm:ss') + " " + $line + [Environment]::NewLine, $script:Utf8NoBom)
    } catch { }
}

# From now on the log lives in the install folder: what was written so far is copied in, the copy in
# the temporary folder is removed. An earlier run's log is kept as install.log.previous.
function Move-RunLog {
    $target = Join-Path $InstallDir "install.log"
    if (-not $script:RunLog -or $script:RunLog -eq $target -or -not (Test-Path $InstallDir)) { return }
    try {
        # A link (or a folder) in the log's place is never written through: the log then stays where it is.
        foreach ($t in @($target, "$target.previous")) {
            $it = Get-Item -LiteralPath $t -Force -ErrorAction SilentlyContinue
            if ($it -and ($it.PSIsContainer -or ($it.Attributes -band [IO.FileAttributes]::ReparsePoint))) { return }
        }
        if (Test-Path -LiteralPath $target) { Move-Item -LiteralPath $target -Destination "$target.previous" -Force }
        $text = ""
        if (Test-Path -LiteralPath $script:RunLog) { $text = [IO.File]::ReadAllText($script:RunLog, $script:Utf8NoBom) }
        [IO.File]::WriteAllText($target, $text, $script:Utf8NoBom)
        Remove-Item -LiteralPath $script:RunLog -Force -ErrorAction SilentlyContinue
        $script:RunLog = $target
    } catch { }
}

# One plain line with a small spinner while a long step runs: the spinner moves on with each line the
# engine writes (those lines go to the log only). Any other message ends the line first.
$script:BusyText = ""
$script:BusyFrame = 0
function Start-Busy ($m) {
    Stop-Busy ""
    Write-RunLog "==> $m"
    Write-Host -NoNewline "==> $m  " -ForegroundColor Cyan
    $script:BusyText = "$m"
    $script:BusyFrame = 0
}
function Step-Busy {
    if (-not $script:BusyText) { return }
    $c = '|/-\'[$script:BusyFrame % 4]
    $script:BusyFrame++
    Write-Host -NoNewline "`b$c"
}
function Stop-Busy ($mark) {
    if (-not $script:BusyText) { return }
    $script:BusyText = ""
    if ($mark) { Write-Host "`b$mark" -ForegroundColor Green } else { Write-Host "`b " }
}
# Runs a native command with all its output in the log only (never on screen), and returns its exit
# code. Used for the engine's own output, which names images and counts megabytes. Never given a secret.
function Invoke-ToLog ([scriptblock]$cmd) {
    $ErrorActionPreference = 'Continue'
    Write-RunLog "    $ $cmd"
    & $cmd 2>&1 | ForEach-Object { Write-RunLog "    $_"; Step-Busy }
    return $LASTEXITCODE
}

function Say  ($m) { Stop-Busy ""; Write-RunLog "==> $m"; Write-Host "==> $m" -ForegroundColor Cyan }
function Ok   ($m) { Stop-Busy ""; Write-RunLog "    [OK] $m"; Write-Host "    [OK] $m" -ForegroundColor Green }
function Warn ($m) { Stop-Busy ""; Write-RunLog "    [!!] $m"; Write-Host "    [!!] $m" -ForegroundColor Yellow }
# A plain line of text, logged too.
function Show-Line ($m) { Stop-Busy ""; Write-RunLog "$m"; Write-Host "$m" }
# For the log only: the details a learner does not need on screen (versions, paths, ports, tool
# names), kept for support.
function Note ($m) { Write-RunLog "    $m" }
# Stops the install. It never calls exit (under `irm | iex` that would close the window): it throws,
# and the main block at the end shows the message, the log and the support address, and waits.
function Fail ($m) {
    Stop-Busy ""
    $script:FailMessage = "$m"
    Write-RunLog "!!  $m"
    Write-Host "!!  $m" -ForegroundColor Red
    throw "OpsBench install stopped: $m"
}

# Runs a step OpsBench works without (a shortcut, start at login, the address, tidying up). If
# it goes wrong, the reason is shown and logged with its line, and the install carries on.
function Invoke-Optional ($what, [scriptblock]$body) {
    try { & $body }
    catch {
        # One of the installer's own stops (Fail) is never swallowed here.
        if ($script:FailMessage) { throw }
        Warn "$what did not work, so it was skipped ($($_.Exception.Message)). OpsBench itself is not affected."
        Write-RunLog "$($_.InvocationInfo.PositionMessage)"
        Write-RunLog "$($_.ScriptStackTrace)"
    }
}

# A PowerShell single-quoted string literal.
function Quote-Ps ($s) { "'" + ($s -replace "'", "''") + "'" }

function Test-Command ($name) {
    $null -ne (Get-Command $name -ErrorAction SilentlyContinue)
}

# True when someone can answer a question here (not a redirected or unattended run).
function Test-CanPrompt {
    try { return ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected) } catch { return $false }
}

function Test-PortInUse ($port) {
    $listening = $false
    try {
        $conn = Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue
        $listening = [bool]$conn
    } catch {
        # Fallback where Get-NetTCPConnection is missing. The connect test below still runs if
        # netstat cannot be run either.
        try {
            $out = netstat -an | Select-String "LISTENING" | Select-String ":$port\s"
            $listening = [bool]$out
        } catch { }
    }
    if ($listening) { return $true }
    # Also try to connect, over IPv4 and IPv6 (a browser may try ::1 first for a localhost name).
    foreach ($addr in @('127.0.0.1', '::1')) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $task = $client.ConnectAsync($addr, [int]$port)
            if ($task.Wait(2000) -and $client.Connected) { return $true }
        } catch { } finally { $client.Close() }
    }
    return $false
}

function Get-FreeDiskGb {
    $drive = (Get-Item $env:USERPROFILE).PSDrive
    [int]([math]::Floor($drive.Free / 1GB))
}

function Get-TotalRamGb {
    $bytes = 0
    try { $bytes = (Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue).TotalPhysicalMemory } catch { }
    if (-not $bytes) { return 0 }
    [int]([math]::Floor($bytes / 1GB))
}

function Get-RancherExe {
    @(
        (Join-Path $env:ProgramFiles "Rancher Desktop\Rancher Desktop.exe"),
        (Join-Path $env:LOCALAPPDATA "Programs\Rancher Desktop\Rancher Desktop.exe")
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
}

function Get-DockerDesktopExe {
    @(
        "C:\Program Files\Docker\Docker\Docker Desktop.exe",
        (Join-Path $env:LOCALAPPDATA "Docker\Docker Desktop.exe")
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
}

# rancher when the docker CLI talks to Rancher Desktop (or only Rancher Desktop is installed).
function Get-RuntimeKind {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    $ctx = ""
    try { $ctx = (docker context show 2>$null | Out-String).Trim() } catch { }
    if ($ctx -eq 'rancher-desktop') { return 'rancher' }
    if ((Get-RancherExe) -and -not (Get-DockerDesktopExe)) { return 'rancher' }
    return 'docker'
}

function Wait-ForDockerDaemon {
    # Try to start Docker Desktop and poll `docker info` for up to 90s.
    # Returns $true if the daemon comes up, $false otherwise.
    # `docker info` writes to stderr while the daemon is down; under 'Stop' Windows PowerShell 5.1
    # would end the installer on the first such line.
    $ErrorActionPreference = 'Continue'
    $dockerDesktop = Get-DockerDesktopExe
    if (-not $dockerDesktop) {
        Warn "Docker Desktop isn't installed. Install it from https://www.docker.com/products/docker-desktop/ and re-run."
        return $false
    }
    Warn "Starting Docker Desktop, which OpsBench runs on (the first start takes about a minute)..."
    Start-Process -FilePath $dockerDesktop -WindowStyle Hidden -ErrorAction SilentlyContinue | Out-Null
    for ($i = 0; $i -lt 45; $i++) {
        docker info 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

function Check-Prereqs {
    # docker writes to stderr when its daemon is not running yet (`docker version` prints the client
    # and an error for the server). Windows PowerShell 5.1 turns such a line into a terminating error
    # under 'Stop', which ended the installer here before Docker Desktop could be started.
    $ErrorActionPreference = 'Continue'
    Say "Checking this computer"

    Note "OS: Windows ($([System.Environment]::OSVersion.VersionString))"

    if (-not (Test-Command 'docker')) {
        Fail "Docker is not installed. Install Docker Desktop: https://docs.docker.com/get-docker/"
    }
    $dockerVersion = ((docker version --format '{{.Client.Version}}' 2>$null) | Out-String).Trim()
    Note "Docker CLI: $dockerVersion"

    docker info 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        if (-not (Wait-ForDockerDaemon)) {
            Fail "Docker is installed but the daemon isn't up after 90s. Open Docker Desktop manually, wait for 'Engine running', and re-run."
        }
    }
    Note "Docker daemon: running"
    $script:RuntimeKind = Get-RuntimeKind
    if ($script:RuntimeKind -eq 'rancher') { Note "Container runtime: Rancher Desktop" } else { Note "Container runtime: Docker Desktop" }

    docker compose version 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Fail "OpsBench cannot start here: the engine it runs on is too old (Docker Compose v2 is missing). Update Docker Desktop (it includes it) and run the installer again."
    }
    $composeVersion = ((docker compose version --short 2>$null) | Out-String).Trim()
    Note "Docker Compose: $composeVersion"

    $diskGb = Get-FreeDiskGb
    if ($diskGb -lt $MinDiskGb) {
        Warn "Only ${diskGb} GB of free space on $($env:USERPROFILE.Substring(0,2)). OpsBench needs about ${MinDiskGb} GB; it may still fit."
    } else {
        Note "Disk: ${diskGb}G free (need ~${MinDiskGb}G)"
    }

    $ramGb = Get-TotalRamGb
    if ($ramGb -gt 0 -and $ramGb -lt $MinRamGb) {
        Warn "This computer has ${ramGb} GB of memory. OpsBench works best with ${MinRamGb} GB or more; labs may feel slow."
    } elseif ($ramGb -gt 0) {
        Note "RAM: ${ramGb}G (need ~${MinRamGb}G)"
    }

    Note "Docker socket: Docker Desktop handles the socket on Windows."
    Ok "Ready"
}

# What a registry error means, in a word: refused (the token was not accepted), network (ghcr.io
# could not be reached) or other.
function Get-RegistryProblem ($text) {
    $t = "$text"
    # "permission denied" on Docker's own pipe or socket is not about the token.
    if ($t -match '(?i)docker daemon|docker_engine|dockerDesktop|docker\.sock|\\\\\.\\pipe') { return 'other' }
    if ($t -match '(?i)unauthorized|denied|forbidden|\b401\b|\b403\b|incorrect username or password|bad credentials|authentication required') { return 'refused' }
    if ($t -match '(?i)no such host|dial tcp|i/o timeout|timed out|timeout|connection refused|connection reset|tls handshake|proxyconnect|network is unreachable|could not resolve|lookup ') { return 'network' }
    return 'other'
}

# Plain words for a refused download token, with what to do about it.
function Get-TokenRefusedText {
    return "Your access code was not accepted: it is mistyped, copied only in part, or expired (access codes are replaced every 90 days). Copy the newest access code from your OpsBench email, run the installer again and paste it when asked. If $InstallDir\.env has a GHCR_TOKEN= line, the installer uses that one: put the newest code there. No new code? Email $Support."
}

# One `docker login`; the token goes in through stdin, never on the command line. Returns docker's
# own words (it never repeats the token) and leaves its exit code in $script:LoginCode.
function Invoke-GhcrLogin ($tok) {
    $ErrorActionPreference = 'Continue'
    $out = ($tok | docker login ghcr.io -u $GhcrUser --password-stdin 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
    $script:LoginCode = $LASTEXITCODE
    Write-RunLog "    docker login exit code $($script:LoginCode): $out"
    return $out
}

function Read-SecretLine ($prompt) {
    $secure = Read-Host -AsSecureString $prompt
    if (-not $secure) { return "" }
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
}

# Signs in to ghcr.io before anything is downloaded, and says plainly when the token is refused.
function Login-Ghcr {
    $ErrorActionPreference = 'Continue'
    Say "Setting up OpsBench"
    $tok = "$env:GHCR_TOKEN".Trim()
    $saved = [bool]$tok
    if (-not $tok) {
        $tok = (Read-SecretLine "    Paste the access code you were emailed (it is not shown as you type)").Trim()
    } else {
        Note "(using the pull token saved in .env or set in GHCR_TOKEN)"
    }
    if (-not $tok) {
        Fail "No access code was pasted. Run the installer again and paste the access code from your OpsBench email when asked. No code? Email $Support."
    }
    Note "Signing in to ghcr.io as $GhcrUser"
    Add-Secret $tok
    $out = Invoke-GhcrLogin $tok
    if ($script:LoginCode -ne 0 -and $saved -and (Get-RegistryProblem $out) -ne 'network' -and (Test-CanPrompt)) {
        # A saved token (pull tokens are replaced every 90 days, and a reinstall copies the old one
        # over) must not lock the learner out: ask for the new one, and keep it where the old one was.
        Warn "The saved access code was not accepted; it has probably expired."
        $tok = (Read-SecretLine "    Paste the newest access code you were emailed").Trim()
        if (-not $tok) { Fail "No access code was pasted. Run the installer again and paste the newest access code from your OpsBench email. No code? Email $Support." }
        Add-Secret $tok
        $out = Invoke-GhcrLogin $tok
        if ($script:LoginCode -eq 0 -and (Get-EnvValue 'GHCR_TOKEN')) { Set-EnvValue 'GHCR_TOKEN' $tok }
    }
    if ($script:LoginCode -ne 0) {
        switch (Get-RegistryProblem $out) {
            'refused' { Fail (Get-TokenRefusedText) }
            'network' { Fail "OpsBench's servers could not be reached: there is no internet connection, or a firewall, proxy or VPN blocks them. Check the connection and run the installer again. (For support: ghcr.io said: $out)" }
            default { Fail "Signing in did not work. Check that Docker Desktop is running, then run the installer again. If it keeps happening, email $Support with the log file named below. (For support: docker login said: $out)" }
        }
    }
    Note "Signed in to ghcr.io as $GhcrUser"
    $script:AcceptedToken = $tok
    if (-not $saved) { Ok "Access code accepted" }
}

# Before the big download: can this token read OpsBench's images? Reads one image's manifest (a few
# kilobytes). A refusal stops here, with plain words, instead of after a long download. Any other
# problem (an older docker without `manifest`) is only noted, and the download goes ahead.
function Test-PullAccess {
    $ErrorActionPreference = 'Continue'
    $ref = ""
    foreach ($r in @(docker compose --profile images config --images 2>$null)) {
        if ("$r".Trim().StartsWith("${ImagePrefix}api", [StringComparison]::Ordinal)) { $ref = "$r".Trim(); break }
    }
    if (-not $ref) { return }
    $out = (docker manifest inspect $ref 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
    if ($LASTEXITCODE -eq 0) { Note "The download token can read $ref."; return }
    $short = $out
    if ($short.Length -gt 300) { $short = $short.Substring(0, 300) }
    Write-RunLog "    docker manifest inspect $ref exit code ${LASTEXITCODE}: $short"
    # Only a clear refusal by the registry stops here. A problem of the check itself (no `manifest`
    # command, Docker's credential store not answering, a network hiccup) is noted and the download
    # goes ahead; if it is real, the download says so.
    $kind = Get-RegistryProblem $out
    if ($out -match '(?i)credential|experimental|is not a docker command|unknown command') { $kind = 'other' }
    if ($kind -eq 'refused') { Fail (Get-TokenRefusedText) }
    Note "Could not check the download token before downloading ($short); downloading anyway."
}

function Save-Download ($url, $file) {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $file -TimeoutSec 60
    } catch {
        Note "Could not download $url ($($_.Exception.Message))"
        Fail "OpsBench's setup files could not be fetched. Check the internet connection and run the installer again."
    }
}

function Fetch-Files {
    Note "Setting up $InstallDir"
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    Move-RunLog
    Save-Download "$Raw/compose.yaml" (Join-Path $InstallDir "compose.yaml")
    Save-Download "$Raw/.env.example" (Join-Path $InstallDir ".env.example")
    Note "compose.yaml and .env.example in place"
    Note "This install's log: $($script:RunLog)"
}

# ---- .env and state helpers --------------------------------------------------------------------

# ---- the computer id ---------------------------------------------------------------------------
# The id an OpsBench account is tied to (docs/ACCOUNTS_DESIGN.md 3.4). The same recipe in install.sh,
# install.ps1 and the OpsBench app: the computer's own id, trimmed of spaces and line ends, then
# SHA-256 of the UTF-8 text "opsbench:" + id, as 64 lower case hex. The raw id never leaves the
# computer. Read on every start, never saved (not in .env, not in the data folder).
# Windows: MachineGuid in HKLM\SOFTWARE\Microsoft\Cryptography, as stored. Read through the 64-bit
# view of the registry, so a 32-bit PowerShell on 64-bit Windows reads the same value (its own view
# has no MachineGuid); on 32-bit Windows that view is the only one. Windows PowerShell 5.1 syntax
# only. Returns $null when the id cannot be read. This function is copied into the launcher as it is
# (Write-LauncherScript), so it uses nothing else from this file.
function Get-OpsBenchMachineId {
    $raw = $null
    try {
        $hklm = [Microsoft.Win32.RegistryKey]::OpenBaseKey([Microsoft.Win32.RegistryHive]::LocalMachine, [Microsoft.Win32.RegistryView]::Registry64)
        try {
            $crypto = $hklm.OpenSubKey('SOFTWARE\Microsoft\Cryptography')
            if ($crypto) {
                try { $raw = $crypto.GetValue('MachineGuid') } finally { $crypto.Close() }
            }
        } finally { $hklm.Close() }
    } catch { $raw = $null }
    if ($null -eq $raw) { return $null }
    $raw = "$raw".Trim()
    if (-not $raw) { return $null }
    # A computer where SHA-256 cannot be made (a policy that blocks it) counts as "cannot be read".
    try {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        try { $hash = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes('opsbench:' + $raw)) } finally { $sha.Dispose() }
        return (-join ($hash | ForEach-Object { $_.ToString('x2') }))
    } catch { return $null }
}

# Put the computer id in this process's environment, where every `docker compose` the installer runs
# reads it (compose.yaml hands OPSBENCH_MACHINE_ID to the app). Never written to .env.
function Set-MachineIdEnv {
    $id = Get-OpsBenchMachineId
    if ($id) {
        $env:OPSBENCH_MACHINE_ID = $id
        Note "Computer id read (it is passed to OpsBench on every start, never saved)."
    } else {
        $env:OPSBENCH_MACHINE_ID = $null
        Warn "This computer's id could not be read, so OpsBench starts without it (logging in to an OpsBench account will not work until it can be read)."
    }
}

function Get-EnvValue ($key) {
    $file = Join-Path $InstallDir ".env"
    if (-not (Test-Path $file)) { return "" }
    $line = Get-Content $file -Encoding UTF8 | Where-Object { $_ -match "^$key=" } | Select-Object -Last 1
    if (-not $line) { return "" }
    return ($line -replace "^$key=", '' -replace '[\s\r\n"'']', '')
}

# Writes .env as UTF-8 WITHOUT a byte order mark: docker compose would read a BOM as part of the
# first key's name.
function Write-EnvLines ($lines) {
    $file = Join-Path $InstallDir ".env"
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    [IO.File]::WriteAllLines($file, [string[]]$lines, (New-Object System.Text.UTF8Encoding($false)))
}

# Set KEY=VALUE in .env (replace the first KEY= line, drop later ones, or add a line) and in this
# process, because docker compose reads the process environment before .env.
function Set-EnvValue ($key, $value) {
    $file = Join-Path $InstallDir ".env"
    $out = New-Object System.Collections.Generic.List[string]
    $done = $false
    if (Test-Path $file) {
        foreach ($l in (Get-Content $file -Encoding UTF8)) {
            if ($l.StartsWith("$key=", [StringComparison]::Ordinal)) {
                if (-not $done) { $out.Add("$key=$value"); $done = $true }
            } else { $out.Add($l) }
        }
    }
    if (-not $done) { $out.Add("$key=$value") }
    Write-EnvLines $out
    [Environment]::SetEnvironmentVariable($key, "$value", 'Process')
}

function Remove-EnvValue ($key) {
    [Environment]::SetEnvironmentVariable($key, $null, 'Process')
    $file = Join-Path $InstallDir ".env"
    if (-not (Test-Path $file)) { return }
    $out = @(Get-Content $file -Encoding UTF8 | Where-Object { -not $_.StartsWith("$key=", [StringComparison]::Ordinal) })
    Write-EnvLines $out
}

function Get-State ($key) {
    $file = Join-Path $InstallDir $StateFileName
    if (-not (Test-Path $file)) { return "" }
    $line = Get-Content $file -Encoding UTF8 | Where-Object { $_.StartsWith("$key=", [StringComparison]::Ordinal) } | Select-Object -Last 1
    if (-not $line) { return "" }
    return $line.Substring($key.Length + 1)
}

# Lines are only added: a re-run that finds a setting already on must not forget that an earlier
# run turned it on.
function Add-State ($key, $value) {
    if (Get-State $key) { return }
    New-Item -ItemType Directory -Force -Path $InstallDir | Out-Null
    # UTF-8 without a BOM (5.1's Add-Content would write the ANSI code page, and a path with a letter
    # outside it, such as a user name in another script, would come back as "?").
    [IO.File]::AppendAllText((Join-Path $InstallDir $StateFileName), "$key=$value" + [Environment]::NewLine, $script:Utf8NoBom)
}

# Forget $key: only for a setting that is no longer on (the old name once its hosts line is gone).
function Remove-State ($key) {
    $file = Join-Path $InstallDir $StateFileName
    if (-not (Test-Path $file)) { return }
    $keep = @(Get-Content $file -Encoding UTF8 | Where-Object { -not $_.StartsWith("$key=", [StringComparison]::Ordinal) })
    $text = ""
    foreach ($l in $keep) { $text += $l + [Environment]::NewLine }
    [IO.File]::WriteAllText($file, $text, $script:Utf8NoBom)
}

# http://<name> when the port is 80, otherwise http://<name>:<port>. Always with http:// in front: a
# name with an ending browsers do not know would otherwise be sent to a search engine.
function Get-PublicUrl ($name, $port) {
    if ("$port" -eq "80") { return "http://$name" }
    return "http://${name}:$port"
}

# ---- an older install: upgrade, clean reinstall, or start over (design section 15 C) ---------

$script:ExistingFound = $false
$script:OldContainers = @()   # OpsBench's app containers: Docker project devops-labs, running an OpsBench image
$script:OldState = ""
$script:OldImageId = ""
$script:OldAppContainer = ""  # the app container those were read from
$script:OldInstallId = ""     # the id the old app stamped on its lab containers (label devops-labs.install)
$script:OldPort = ""
$script:OldDir = ""           # the old install folder, when it still holds OpsBench's files
$script:OldDirGone = ""       # the folder the app container was started from, when that is gone
$script:HasVolume = $false
$script:ReinstallMode = "new" # new | upgrade | clean | wipe
$script:BackupFile = ""
$script:StoppedForCopy = @()  # the old app containers stopped for the safety copy (started again if it fails)
# True from the safety copy of a clean reinstall until the old app is removed (Complete-OldCleanUp).
# The old app stays stopped, not removed, until the new one is downloaded; if the installer stops
# before that, the main block starts it again (OPSB-63).
$script:CleanUpPending = $false
$script:OldAppBack = ""       # after a stop: 'yes' when the old app was started again, 'no' when that failed
$script:CarryKey = ""
$script:CarryToken = ""
# Settings the learner may have set by hand in the old .env, kept by a clean reinstall (OPSB-63).
# Never printed or logged.
$script:CarryPort = ""
$script:CarryPublicHost = ""
$script:CarryAllowedHosts = ""
$script:OldStartupShortcut = "" # the Startup shortcut the old state file named (read before its files go)
# The access code docker login accepted in this run; Write-Env saves it in .env (issue #92).
$script:AcceptedToken = ""
$script:CarryState = @()
$script:LicenseNote = ""

# The files an OpsBench installer (this one or an older one) puts in its folder. A clean-up removes
# these and nothing else.
$OpsBenchFiles = @('compose.yaml', '.env', '.env.example', 'opsbench-launcher.sh', 'OpsBench.ps1', 'OpsBench.icns', 'OpsBench.ico', 'opsbench.png', 'launcher.log', 'launcher.log.previous', 'install.log', 'install.log.previous', '.opsbench-installed')
# What a reinstall copies over from the old state file, so the uninstaller can still undo it. The
# Startup shortcut is removed and made again, so it is not copied.
$CarryStateKeys = @('RANCHER_AUTOSTART', 'HOSTS_LINE')

function Get-EnvValueFrom ($file, $key) {
    if (-not $file -or -not (Test-Path $file)) { return "" }
    $line = Get-Content $file -Encoding UTF8 | Where-Object { $_ -match "^$key=" } | Select-Object -Last 1
    if (-not $line) { return "" }
    return ($line -replace "^$key=", '' -replace '[\s\r\n"'']', '')
}

function Get-StateFrom ($file, $key) {
    if (-not $file -or -not (Test-Path $file)) { return "" }
    $line = Get-Content $file -Encoding UTF8 | Where-Object { $_.StartsWith("$key=", [StringComparison]::Ordinal) } | Select-Object -Last 1
    if (-not $line) { return "" }
    return $line.Substring($key.Length + 1)
}

# OpsBench's images on this computer, as objects with Repo, Tag, Id. Only repositories named
# ghcr.io/limanalhassan/devops-labs-*; every other image is left out.
function Get-OpsBenchImages {
    $ErrorActionPreference = 'Continue'
    $out = @()
    foreach ($l in @(docker image ls --no-trunc --format '{{.Repository}}|{{.Tag}}|{{.ID}}' 2>$null)) {
        $p = "$l".Split('|')
        if ($p.Count -eq 3 -and $p[0].StartsWith($ImagePrefix, [StringComparison]::Ordinal)) {
            $out += [pscustomobject]@{ Repo = $p[0]; Tag = $p[1]; Id = $p[2] }
        }
    }
    return $out
}

# After the downloads: remove the old copy of each OpsBench image that a download replaced (OPSB-21).
# $before is Get-OpsBenchImages from before the downloads. A copy is removed only when the same
# repository and tag now point at a different id, the old id has no name left (nobody kept it as a
# backup), and no container uses it (docker refuses then; force is never used). Never a `docker image
# prune`: that would also clear the learner's own unused images. Offline, quiet on screen, counted
# in the log. Same rule as remove_replaced_copies in install.sh.
function Remove-ReplacedCopies ($before) {
    $ErrorActionPreference = 'Continue'
    $after = @(Get-OpsBenchImages)
    $removed = 0
    $kept = 0
    foreach ($img in @($before)) {
        # A row with no tag is already an old copy: only a tag a download moved counts.
        if (-not $img -or -not $img.Id -or $img.Tag -eq '<none>') { continue }
        $now = $after | Where-Object { $_.Repo -ceq $img.Repo -and $_.Tag -ceq $img.Tag } | Select-Object -First 1
        if (-not $now -or -not $now.Id -or $now.Id -eq $img.Id) { continue }
        $names = (docker image inspect --format '{{len .RepoTags}}' $img.Id 2>$null | Out-String).Trim()
        if ($names -ne '0') { continue }
        docker image rm $img.Id 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $removed++ } else { $kept++ }
    }
    Note "Old lab copies: $removed removed, $kept kept (in use, or docker did not remove them)"
}

# Finds an older OpsBench however it was started: its app container through Docker's own labels
# (running or stopped, with or without its folder), its folder, and the data volume.
function Find-ExistingInstall {
    $ErrorActionPreference = 'Continue'
    # Backquoted strings in the template: Windows PowerShell 5.1 drops double quotes inside native arguments.
    $fmt = '{{index .Config.Labels `com.docker.compose.service`}}|{{.State.Status}}|{{.Image}}|{{.Config.Image}}|{{index .Config.Labels `com.docker.compose.project.working_dir`}}|{{json .HostConfig.PortBindings}}'
    $gotApi = $false
    foreach ($id in @(docker ps -aq --filter "label=com.docker.compose.project=$ComposeProject" 2>$null | Where-Object { $_ })) {
        $line = (docker inspect --format $fmt $id 2>$null | Out-String).Trim()
        if (-not $line) { continue }
        $p = $line.Split('|')
        if ($p.Count -lt 6) { continue }
        if (-not $p[3].StartsWith($ImagePrefix, [StringComparison]::Ordinal)) {
            Note "A container in the Docker project $ComposeProject runs another image ($($p[3])): left alone."
            Warn "Something on this computer uses OpsBench's name but is not OpsBench's; it is left alone."
            continue
        }
        $script:OldContainers += $id
        if (-not $gotApi -and ($p[0] -eq 'api' -or -not $script:OldState)) {
            if ($p[0] -eq 'api') { $gotApi = $true }
            $script:OldState = $p[1]
            $script:OldImageId = $p[2]
            $script:OldAppContainer = $id
            $wdir = $p[4]
            if ($wdir -eq '<no value>') { $wdir = "" }
            $script:OldPort = if ($p[5] -match '"HostPort":"(\d+)"') { $Matches[1] } else { "" }
            if ($wdir) {
                if ((Test-Path $wdir) -and (Test-InstallFiles $wdir)) { $script:OldDir = $wdir } else { $script:OldDirGone = $wdir }
            }
        }
    }
    if (-not $script:OldDir) {
        if (Test-InstallFiles $InstallDir) { $script:OldDir = $InstallDir }
        elseif (Test-InstallFiles $LegacyDir) { $script:OldDir = $LegacyDir }
    }
    docker volume inspect $DataVolume 2>&1 | Out-Null
    $script:HasVolume = ($LASTEXITCODE -eq 0)
    $script:ExistingFound = ($script:OldContainers.Count -gt 0) -or [bool]$script:OldDir -or $script:HasVolume
}

function Get-CleanTarget { if ($HomeOverride) { return $HomeOverride } else { return $NewDefaultDir } }

# How long the reinstall questions wait for an answer before the safe default is taken (design
# section 15 C: 10 minutes, as in install.sh).
$AnswerWait = 600
if ($env:DEVOPS_LABS_ANSWER_WAIT -match '^\d+$') { $AnswerWait = [int]$env:DEVOPS_LABS_ANSWER_WAIT }

# One typed line, or $null when nobody pressed Enter within $seconds (each key typed starts the time
# again). Read-Host has no time limit, so the console is read key by key. Where keys cannot be read
# that way (the PowerShell ISE, a redirected input), it falls back to Read-Host, with no time limit.
function Read-AnswerTimed ($prompt, [int]$seconds) {
    $canPoll = $false
    try { $null = [Console]::KeyAvailable; $canPoll = -not [Console]::IsInputRedirected } catch { $canPoll = $false }
    if (-not $canPoll) { return (Read-Host $prompt) }
    Write-Host -NoNewline "${prompt}: "
    $buf = New-Object System.Text.StringBuilder
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $seconds) {
        if (-not [Console]::KeyAvailable) { Start-Sleep -Milliseconds 100; continue }
        $k = [Console]::ReadKey($true)
        $sw.Reset(); $sw.Start()
        if ($k.Key -eq [ConsoleKey]::Enter) { Write-Host ""; return $buf.ToString() }
        if ($k.Key -eq [ConsoleKey]::Backspace) {
            if ($buf.Length -gt 0) { [void]$buf.Remove($buf.Length - 1, 1); Write-Host -NoNewline "`b `b" }
            continue
        }
        if ([int]$k.KeyChar -ge 32) { [void]$buf.Append($k.KeyChar); Write-Host -NoNewline "$($k.KeyChar)" }
    }
    Write-Host ""
    return $null
}

# Choice 3 deletes the data volume, so it needs a second, explicit yes that names what is lost.
function Confirm-Wipe {
    Show-Line ""
    Warn "Choice 3 deletes, for good, your progress in every lesson and the licence state saved in the app. A copy is saved first in $(Join-Path (Get-CleanTarget) 'backups')."
    $ans = Read-AnswerTimed "    To delete them, type DELETE. To keep them, press Enter" $AnswerWait
    if ($null -eq $ans) { Ok "No answer within $([math]::Ceiling($AnswerWait / 60)) minutes, so nothing is deleted." }
    return ("$ans".Trim() -ceq 'DELETE')
}

function Select-ReinstallMode {
    Find-ExistingInstall
    if (-not $script:ExistingFound) { $script:ReinstallMode = 'new'; return }
    Say "An older OpsBench is on this computer"
    if ($script:OldContainers.Count -gt 0) {
        $how = if ($script:OldState -eq 'running') { 'running' } else { 'stopped' }
        $onPort = if ($script:OldPort) { ", on port $($script:OldPort)" } else { "" }
        Show-Line "    The OpsBench app is installed ($how$onPort)."
    }
    if ($script:OldDir) { Show-Line "    Its folder: $($script:OldDir)" }
    if ($script:OldDirGone) { Show-Line "    It was installed from $($script:OldDirGone), which is no longer there. That is fine." }
    if ($script:HasVolume) { Note "The volume $DataVolume is there."; Show-Line "    Your progress is kept by OpsBench itself, not in a folder." }
    Show-Line ""
    Show-Line "    What would you like to do?"
    Show-Line "      1) Upgrade and keep everything (recommended)"
    Show-Line "      2) Clean up the old install and install fresh, keeping your progress"
    Show-Line "      3) Remove everything, your progress too, and start over"
    if ($env:DEVOPS_LABS_AUTO_INSTALL -eq '1' -or -not (Test-CanPrompt)) {
        $script:ReinstallMode = 'upgrade'
        Ok "There is nobody to ask here, so OpsBench takes 1: upgrade and keep everything."
        return
    }
    $n = Read-AnswerTimed "    Choice [1]" $AnswerWait
    if ($null -eq $n) {
        $script:ReinstallMode = 'upgrade'
        Ok "No answer within $([math]::Ceiling($AnswerWait / 60)) minutes, so OpsBench takes 1: upgrade and keep everything."
        return
    }
    $n = "$n".Trim()
    Write-RunLog "    Choice: $n"
    switch ($n) {
        '' { $script:ReinstallMode = 'upgrade' }
        '1' { $script:ReinstallMode = 'upgrade' }
        '2' { $script:ReinstallMode = 'clean' }
        '3' {
            if (Confirm-Wipe) { $script:ReinstallMode = 'wipe' }
            else { $script:ReinstallMode = 'upgrade'; Ok "Nothing will be deleted. OpsBench takes 1: upgrade and keep everything." }
        }
        default { $script:ReinstallMode = 'upgrade'; Ok "That is not one of the choices, so OpsBench takes 1: upgrade and keep everything." }
    }
}

# Make $dir the install folder. Values an earlier .env put in this process are dropped first, and
# the folder's own .env (if any) is read. -Reset also does it when the folder stays the same.
function Use-InstallDir ($dir, [switch]$Reset) {
    if (-not $Reset -and $dir -eq $script:InstallDir) { return }
    foreach ($k in $script:LoadedEnvKeys) { [Environment]::SetEnvironmentVariable($k, $null, 'Process') }
    $script:LoadedEnvKeys = @()
    $script:InstallDir = $dir
    Import-EnvFile (Join-Path $dir ".env")
}

# Remember the licence key, the pull token and what the old installer turned on. Never printed.
function Read-CarryOver ($dir) {
    if (-not $dir) { return }
    $script:CarryKey = Get-EnvValueFrom (Join-Path $dir ".env") 'DEVOPS_LABS_LICENSE_KEY'
    $script:CarryToken = Get-EnvValueFrom (Join-Path $dir ".env") 'GHCR_TOKEN'
    $script:CarryState = @()
    foreach ($k in $CarryStateKeys) {
        $v = Get-StateFrom (Join-Path $dir $StateFileName) $k
        if ($v) { $script:CarryState += "$k=$v" }
    }
    $script:OldStartupShortcut = Get-StateFrom (Join-Path $dir $StateFileName) 'STARTUP_SHORTCUT'
    Read-CarrySettings $dir
}

# The port, the name and the extra allowed names in the old .env (OPSB-63). What the old installer
# put there itself (its state file names it) is left out, so only the learner's own settings move;
# Setup-FriendlyName adds the installer's names again where they are still needed.
function Read-CarrySettings ($dir) {
    $envFile = Join-Path $dir ".env"
    $stateFile = Join-Path $dir $StateFileName
    $v = Get-EnvValueFrom $envFile 'DEVOPS_LABS_PORT'
    $script:CarryPort = if ($v -match '^\d+$') { $v } else { "" }
    $v = Get-EnvValueFrom $envFile 'DEVOPS_LABS_PUBLIC_HOST'
    $recorded = Get-StateFrom $stateFile 'PUBLIC_HOST'
    $script:CarryPublicHost = ""
    if ($v -and $v -ne $recorded -and $v -ne $OldHostsName -and $v -ne $DefaultPublicHost) { $script:CarryPublicHost = $v }
    $v = Get-EnvValueFrom $envFile 'DEVOPS_LABS_ALLOWED_HOSTS'
    $recorded = Get-StateFrom $stateFile 'ALLOWED_HOST'
    $kept = @("$v".Split(',') | Where-Object { $_ -and $_ -ne $recorded })
    $script:CarryAllowedHosts = $kept -join ','
}

function Write-CarryOver {
    if ($script:CarryKey -and -not (Get-EnvValue 'DEVOPS_LABS_LICENSE_KEY')) {
        Set-EnvValue 'DEVOPS_LABS_LICENSE_KEY' $script:CarryKey
        Note "Copied the licence key from the old install's .env."
    }
    if ($script:CarryToken -and -not (Get-EnvValue 'GHCR_TOKEN') -and -not $env:GHCR_TOKEN) {
        Set-EnvValue 'GHCR_TOKEN' $script:CarryToken
        Note "Copied GHCR_TOKEN from the old install's .env."
    }
    foreach ($kv in $script:CarryState) {
        $i = $kv.IndexOf('=')
        Add-State $kv.Substring(0, $i) $kv.Substring($i + 1)
    }
    # The learner's own port, name and allowed names from the old .env (the values are never logged).
    if ($script:CarryPort -and -not (Get-EnvValue 'DEVOPS_LABS_PORT') -and -not $env:DEVOPS_LABS_PORT) {
        Set-EnvValue 'DEVOPS_LABS_PORT' $script:CarryPort
        Note "Copied DEVOPS_LABS_PORT from the old install's .env."
    }
    if ($script:CarryPublicHost -and -not (Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST')) {
        Set-EnvValue 'DEVOPS_LABS_PUBLIC_HOST' $script:CarryPublicHost
        Note "Copied DEVOPS_LABS_PUBLIC_HOST from the old install's .env."
    }
    if ($script:CarryAllowedHosts -and -not (Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS')) {
        Set-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS' $script:CarryAllowedHosts
        Note "Copied DEVOPS_LABS_ALLOWED_HOSTS from the old install's .env."
    }
    # The port the old app was published on, when the new folder does not name one.
    if ($script:OldPort -and -not $env:DEVOPS_LABS_PORT) {
        [Environment]::SetEnvironmentVariable('DEVOPS_LABS_PORT', $script:OldPort, 'Process')
    }
}

# Keep the install id found in install.json's text, only when it is a plain id (a UUID): nothing
# else is ever put into a Docker filter.
function Set-OldInstallId ($json) {
    if ("$json" -match '"install_id"\s*:\s*"([0-9a-fA-F-]{36})"') { $script:OldInstallId = $Matches[1] }
}

# The install id of the old app, when the safety copy did not give it: read from the old app
# container while it runs. When it cannot be told, no lab container is removed by the installer
# (the app removes its own left-over labs when it starts).
function Find-OldInstallId {
    $ErrorActionPreference = 'Continue'
    if ($script:OldInstallId) { return }
    if ($script:OldAppContainer -and $script:OldState -eq 'running') {
        Set-OldInstallId (docker exec $script:OldAppContainer cat /data/install.json 2>$null | Out-String)
    }
}

# Remove the lab containers the old app started: label devops-labs.lab AND this install's id. Labs
# of any other OpsBench on this computer carry another id and are never listed. -v takes the
# containers' unnamed volumes with them, as the app does when a lab ends. -Networks also removes
# this install's lab networks and the labs' scratch volumes (needed only when the progress is
# deleted too: the new app then has a new id and would never clean them up; otherwise the app does
# it when it starts). A scratch volume carries the same two labels; the data volume carries neither,
# and a volume rm without force is refused while anything still uses it.
function Remove-OwnLabs ([switch]$Networks) {
    $ErrorActionPreference = 'Continue'
    if (-not $script:OldInstallId) { return }
    $own = "label=$InstallLabel=$($script:OldInstallId)"
    $labs = @(docker ps -aq --filter "label=$LabLabel" --filter $own 2>$null | Where-Object { $_ })
    if ($labs.Count -gt 0) {
        docker rm -f -v @($labs) 2>&1 | Out-Null
        Note "Removed $($labs.Count) old lab container(s)."
    }
    if (-not $Networks) { return }
    foreach ($n in @(docker network ls -q --filter "label=$LabLabel" --filter $own 2>$null | Where-Object { $_ })) {
        docker network rm $n 2>&1 | Out-Null
    }
    $vols = 0
    foreach ($v in @(docker volume ls -q --filter "label=$LabLabel" --filter $own 2>$null | Where-Object { $_ })) {
        if ("$v" -eq $DataVolume) { continue }
        docker volume rm $v 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $vols++ }
    }
    if ($vols -gt 0) { Note "Removed $vols old lab scratch volume(s)." }
}

# The safety copy is made with the old app stopped, so nothing writes to the progress while it is
# read. Only the old app containers that were running are stopped (not removed), and Start-OldApp
# starts them again when the copy fails, so a failed copy still changes nothing.
function Stop-OldApp {
    $ErrorActionPreference = 'Continue'
    $script:StoppedForCopy = @()
    if ($script:OldContainers.Count -eq 0) { return }
    $running = @(docker ps -q --filter "label=com.docker.compose.project=$ComposeProject" 2>$null | Where-Object { $_ })
    foreach ($id in $script:OldContainers) { if ($running -contains $id) { $script:StoppedForCopy += $id } }
    if ($script:StoppedForCopy.Count -eq 0) { return }
    docker stop @($script:StoppedForCopy) 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Note "Stopped the old app for the copy of the progress." }
    else { Note "docker stop of the old app failed; the copy is made while it runs." }
}

function Start-OldApp {
    $ErrorActionPreference = 'Continue'
    if ($script:StoppedForCopy.Count -eq 0) { return }
    docker start @($script:StoppedForCopy) 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) { Note "Started the old app again."; $script:OldAppBack = 'yes' }
    else { Note "docker start of the old app failed."; $script:OldAppBack = 'no' }
    $script:StoppedForCopy = @()
}

# A clean reinstall into the old folder (OPSB-63): the old settings files are copied to a private
# folder before the new .env is written, and put back if the installer stops before the new app is
# here, so the old app and its shortcuts work as before. The copy is never printed.
$OldSettingsFiles = @('.env', 'compose.yaml', $StateFileName)
$script:SavedOldSettings = ""
function Save-OldSettings ($dir) {
    $keep = Join-Path $dir '.opsbench-before-reinstall'
    Remove-TreeNoFollow $keep
    try {
        New-Item -ItemType Directory -Force -Path $keep | Out-Null
        foreach ($f in $OldSettingsFiles) {
            $item = Get-Item -LiteralPath (Join-Path $dir $f) -Force -ErrorAction SilentlyContinue
            if ($item -and -not $item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                [IO.File]::Copy($item.FullName, (Join-Path $keep $f), $true)
            }
        }
    } catch {
        # A copy that could not be finished is not left behind (it may hold the old .env).
        Remove-TreeNoFollow $keep
        return $false
    }
    $script:SavedOldSettings = $keep
    Note "Kept a private copy of the old settings in $keep until the new version is in place."
    return $true
}

# Only what must not be read by the new install: the settings (.env, .env.example) and the state
# file. A .env holding a licence key that could not be carried over stays (as Remove-OldFolderFiles).
function Remove-OldSettingsFiles ($dir) {
    foreach ($f in @('.env', '.env.example', $StateFileName)) {
        $p = Join-Path $dir $f
        if ($f -eq '.env' -and -not $script:CarryKey -and (Test-Path $p) -and (Select-String -Path $p -Pattern 'DEVOPS_LABS_LICENSE_KEY\s*=\s*\S' -Quiet -ErrorAction SilentlyContinue)) { continue }
        $item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        if ($item -and -not $item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-OpsBenchFile $p $f)) {
            Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
        }
    }
}

# The installer stopped before the new app was here: the old settings go back where they were.
function Restore-OldSettings {
    $keep = $script:SavedOldSettings
    if (-not $keep -or -not (Test-Path -LiteralPath $keep)) { return }
    $dir = Split-Path $keep -Parent
    foreach ($f in $OldSettingsFiles) {
        $src = Join-Path $keep $f
        if (-not (Test-Path -LiteralPath $src)) { continue }
        # Never written through a link.
        $dest = Get-Item -LiteralPath (Join-Path $dir $f) -Force -ErrorAction SilentlyContinue
        if ($dest -and ($dest.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
        try { [IO.File]::Copy($src, (Join-Path $dir $f), $true) } catch { }
    }
    Remove-TreeNoFollow $keep
    $script:SavedOldSettings = ""
    Note "Put the old settings back."
}

# The destructive half of a clean reinstall, run by Start-Stack only once the new app has been
# downloaded (OPSB-63): until then the old app is only stopped, and a failure starts it again.
function Complete-OldCleanUp {
    if (-not $script:CleanUpPending) { return }
    Clear-OldInstall $script:InstallDir
    if ($script:ReinstallMode -eq 'wipe') { Remove-DataVolume }
    # The new app is here: the copy of the old settings is no longer needed.
    if ($script:SavedOldSettings) { Remove-TreeNoFollow $script:SavedOldSettings; $script:SavedOldSettings = "" }
    $script:CleanUpPending = $false
    # The old app containers are gone now: nothing to start again.
    $script:StoppedForCopy = @()
}

# The installer stopped (a failure) while the old app was stopped for a clean reinstall: start it
# again, so OpsBench is not left stopped until the installer runs again (OPSB-63).
function Restore-OldApp {
    if ($script:CleanUpPending) { try { Restore-OldSettings } catch { } }
    if ($script:StoppedForCopy.Count -eq 0) { return }
    try { Start-OldApp } catch { $script:OldAppBack = 'no' }
    if ($script:OldAppBack -eq 'yes') {
        Show-Line "    Your old OpsBench is running again, with your progress. You can keep using it and run the installer again later."
    } else {
        Show-Line "    Your old OpsBench could not be started again. Open it with the OpsBench shortcut, or run the installer again."
    }
}

# An image already on this computer to make the safety copy with: the old app's own image, else any
# OpsBench image. Nothing is downloaded for this.
function Get-BackupImage {
    $ErrorActionPreference = 'Continue'
    if ($script:OldImageId) {
        docker image inspect $script:OldImageId 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { return $script:OldImageId }
    }
    $imgs = @(Get-OpsBenchImages)
    $api = $imgs | Where-Object { $_.Repo -eq "${ImagePrefix}api" } | Select-Object -First 1
    if ($api) { return $api.Id }
    if ($imgs.Count -gt 0) { return $imgs[0].Id }
    return ""
}

# A copy of everything in the data volume, in <target>\backups\opsbench-data-<date>.tgz, made by a
# throwaway container that mounts the volume read-only and has no network, then read back to prove it
# is complete. Returns $false (leaving nothing behind) when it fails.
function Backup-Progress ($target) {
    $ErrorActionPreference = 'Continue'
    if (-not $script:HasVolume) { Note "No volume $DataVolume, so no copy to make."; Ok "There is no saved progress to copy."; return $true }
    Say "Saving a copy of your progress before anything is removed"
    $image = Get-BackupImage
    if (-not $image) { Note "No OpsBench image is on this computer to make the copy with (the copy never fetches one)."; Warn "OpsBench has nothing on this computer to make the copy with."; return $false }
    $madeTarget = -not (Test-Path $target)
    $dir = Join-Path $target "backups"
    $madeDir = -not (Test-Path $dir)
    try { New-Item -ItemType Directory -Force -Path $dir | Out-Null } catch { return $false }
    $name = "opsbench-data-$(Get-Date -Format 'yyyy-MM-dd-HHmmss').tgz"
    $file = Join-Path $dir $name
    # The archive is written through a folder shared with the container: PowerShell would change the
    # bytes of a binary stream sent through a pipe.
    docker run --rm --pull never --network none --user 0:0 -v "${DataVolume}:/data:ro" -v "${dir}:/backup" --entrypoint tar $image -czf "/backup/$name" -C /data . 2>&1 | Out-Null
    $made = ($LASTEXITCODE -eq 0) -and (Test-Path $file) -and ((Get-Item $file).Length -gt 0)
    if ($made) {
        docker run --rm --pull never --network none -v "${dir}:/backup:ro" --entrypoint tar $image -tzf "/backup/$name" 2>&1 | Out-Null
        $made = ($LASTEXITCODE -eq 0)
    }
    if ($made) {
        # Only this user may read it (the Windows form of mode 600): first grant this user, then drop
        # the inherited rights.
        try {
            $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
            icacls $file /grant:r "${who}:(F)" 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { icacls $file /inheritance:r 2>&1 | Out-Null }
        } catch { }
        $script:BackupFile = $file
        Ok "Saved a copy of your progress: $file (only you can read it)."
        # The old app's install id, from the copy just made (see Remove-OwnLabs).
        $json = (docker run --rm --pull never --network none -v "${dir}:/backup:ro" --entrypoint tar $image -xzOf "/backup/$name" ./install.json 2>$null | Out-String)
        Set-OldInstallId $json
        return $true
    }
    Remove-Item -Force -ErrorAction SilentlyContinue $file
    # Only empty folders this call made; Directory.Delete refuses a folder with anything in it.
    if ($madeDir) { try { [IO.Directory]::Delete($dir) } catch { } }
    if ($madeTarget) { try { [IO.Directory]::Delete($target) } catch { } }
    return $false
}

# Deletes a file or a folder with everything in it, never following a link: a junction or symbolic
# link inside is removed as a link, and what it points to is left alone. (Windows PowerShell 5.1's
# Remove-Item -Recurse goes into junctions and deletes the files they point to.)
function Remove-TreeNoFollow ($path) {
    $item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    try {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($item.PSIsContainer) { [IO.Directory]::Delete($item.FullName) } else { [IO.File]::Delete($item.FullName) }
            return
        }
        # Windows refuses to delete a file or folder marked read-only.
        if ($item.Attributes -band [IO.FileAttributes]::ReadOnly) { $item.Attributes = ($item.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly)) }
        if ($item.PSIsContainer) {
            foreach ($c in @(Get-ChildItem -LiteralPath $item.FullName -Force -ErrorAction SilentlyContinue)) { Remove-TreeNoFollow $c.FullName }
            [IO.Directory]::Delete($item.FullName)
        } else {
            [IO.File]::Delete($item.FullName)
        }
    } catch { }
}

# Is $dir part of a source checkout (a .git in it or a folder above it, below the profile folder)?
function Test-InSourceCheckout ($dir) {
    try { $d = (Resolve-Path $dir -ErrorAction Stop).Path } catch { return $false }
    $stop = "$env:USERPROFILE".TrimEnd('\', '/')
    while ($d -and $d.TrimEnd('\', '/') -ne $stop -and $d -notmatch '^[A-Za-z]:\\?$') {
        if (Test-Path (Join-Path $d '.git')) { return $true }
        $d = Split-Path $d -Parent
    }
    return $false
}

function Test-OpsBenchFile ($path, $name) {
    switch ($name) {
        'compose.yaml' { return [bool](Select-String -Path $path -SimpleMatch 'ghcr.io/limanalhassan/devops-labs-api' -Quiet -ErrorAction SilentlyContinue) }
        { $_ -in '.env', '.env.example' } { return [bool](Select-String -Path $path -Pattern '^#? ?(DEVOPS_LABS_[A-Z_]*|GHCR_TOKEN)=' -Quiet -ErrorAction SilentlyContinue) }
        { $_ -in 'opsbench-launcher.sh', 'OpsBench.ps1' } { return [bool](Select-String -Path $path -SimpleMatch 'OpsBench launcher, written by the OpsBench installer' -Quiet -ErrorAction SilentlyContinue) }
        default { return $true }
    }
}

# Remove the files an OpsBench installer made in the old folder, then the folder itself when nothing
# else is left in it. $target (the new install folder) is never removed.
function Remove-OldFolderFiles ($dir, $target) {
    if (-not (Test-Path $dir)) { return }
    $d = $dir.TrimEnd('\', '/')
    if ($d -eq "$env:USERPROFILE".TrimEnd('\', '/') -or $d -match '^[A-Za-z]:$') {
        Warn "The old install was made straight into $dir, which is not a folder of its own, so nothing there was removed."
        return
    }
    if (Test-InSourceCheckout $dir) {
        Warn "The old install folder $dir is part of a source checkout, so nothing there was removed."
        return
    }
    foreach ($f in $OpsBenchFiles) {
        $p = Join-Path $dir $f
        if ($f -eq '.env' -and -not $script:CarryKey -and (Test-Path $p) -and (Select-String -Path $p -Pattern 'DEVOPS_LABS_LICENSE_KEY\s*=\s*\S' -Quiet -ErrorAction SilentlyContinue)) {
            # It names a licence key this installer could not read and carry over: never delete it.
            Warn "Kept ${p}: it holds a licence key that could not be copied over."
            continue
        }
        $item = Get-Item -Force -ErrorAction SilentlyContinue $p
        if ($item -and -not $item.PSIsContainer -and -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and (Test-OpsBenchFile $p $f)) {
            Remove-Item -Force -ErrorAction SilentlyContinue $p
        }
    }
    $lock = Get-Item -Force -ErrorAction SilentlyContinue (Join-Path $dir '.launcher.lock')
    if ($lock -and $lock.PSIsContainer -and -not ($lock.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Remove-TreeNoFollow $lock.FullName
    }
    if ((Test-Path $target) -and ((Resolve-Path $dir).Path.TrimEnd('\') -eq (Resolve-Path $target).Path.TrimEnd('\'))) {
        Ok "Removed the old OpsBench files from $dir."
        return
    }
    $left = @(Get-ChildItem -Force $dir -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })
    if ($left.Count -eq 0) {
        # Windows' own folder-view file is not anyone's work. The folder is removed only when it is
        # empty: Directory.Delete refuses a folder with anything in it (never a recursive delete).
        Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $dir 'desktop.ini')
        try { [IO.Directory]::Delete((Resolve-Path $dir).Path); Ok "Removed the old folder $dir." }
        catch { Warn "Removed the old OpsBench files from $dir, but the folder itself could not be removed." }
    } else {
        Warn "Removed the old OpsBench files from $dir, but kept the folder: it holds other things OpsBench did not put there ($((($left | Select-Object -First 5).Name) -join ' '))."
    }
}

# Stop and remove the old app container and its own lab containers, the old shortcuts, Startup
# shortcut and folder files. The data volume is not touched here.
function Clear-OldInstall ($target) {
    $ErrorActionPreference = 'Continue'
    Say "Cleaning up the old install"
    Find-OldInstallId
    if ($script:OldContainers.Count -gt 0) {
        docker rm -f @($script:OldContainers) 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            Note "Removed the old app container(s)."
            # Gone for good: nothing for Restore-OldApp to start again if the installer stops now.
            $script:StoppedForCopy = @()
            Ok "Stopped the old OpsBench."
        }
        else { Note "docker rm -f of the old app container failed"; Warn "The old OpsBench could not be stopped; the new one replaces it." }
    }
    if ($script:ReinstallMode -eq 'wipe') { Remove-OwnLabs -Networks } else { Remove-OwnLabs }
    # The app's own network (devops-labs_default); Docker refuses to remove one still in use.
    $nets = @(docker network ls -q --filter "label=com.docker.compose.project=$ComposeProject" 2>$null)
    foreach ($n in ($nets | Where-Object { $_ })) { docker network rm $n 2>&1 | Out-Null }
    # Each of these is tidying up: if one goes wrong it is noted and the reinstall carries on.
    Invoke-Optional "Removing the old shortcuts" {
        foreach ($p in (Get-ShortcutPaths)) {
            if (Test-OurShortcut $p) { Remove-Item -Force -ErrorAction SilentlyContinue $p; Ok "Removed $p" }
        }
    }
    Invoke-Optional "Removing the old Startup shortcut" {
        $startup = ""
        if ($script:OldDir) { $startup = Get-StateFrom (Join-Path $script:OldDir $StateFileName) 'STARTUP_SHORTCUT' }
        # Read by Read-CarryOver, for when the old state file is already gone (a clean reinstall into
        # the old folder empties it before the download).
        if (-not $startup) { $startup = $script:OldStartupShortcut }
        $mine = ""
        if ($StartupDir) { $mine = Join-Path $StartupDir $StartupShortcutName }
        foreach ($s in @($startup, $mine)) {
            if (-not $s -or (Split-Path $s -Leaf) -ne $StartupShortcutName -or -not (Test-Path $s)) { continue }
            # Ours only: the installer wrote this description into it.
            $desc = ""
            try { $desc = (New-Object -ComObject WScript.Shell).CreateShortcut($s).Description } catch { }
            if ($desc -like '*OpsBench installer*') {
                Remove-Item -Force -ErrorAction SilentlyContinue $s
                Note "Removed the old Startup shortcut $s."
            }
        }
    }
    # The old folder's files, unless it is the new install folder (emptied before the download).
    if ($script:OldDir -and -not (Test-SameFolder $script:OldDir $target)) { Invoke-Optional "Removing the old folder's files" { Remove-OldFolderFiles $script:OldDir $target } }
}

# Do two paths name the same existing folder?
function Test-SameFolder ($a, $b) {
    if (-not $a -or -not $b -or -not (Test-Path $a) -or -not (Test-Path $b)) { return $false }
    try { return ((Resolve-Path $a).Path.TrimEnd('\', '/') -eq (Resolve-Path $b).Path.TrimEnd('\', '/')) } catch { return $false }
}

function Remove-DataVolume {
    $ErrorActionPreference = 'Continue'
    # Never without the safety copy: when the volume was not seen (so no copy was made), it is not
    # deleted either, even if Docker would answer now.
    if (-not $script:HasVolume) { return }
    if (-not $script:BackupFile -or -not (Test-Path $script:BackupFile) -or (Get-Item $script:BackupFile).Length -le 0) {
        Note "No safety copy: the volume $DataVolume was not deleted."
        Warn "There is no safety copy of your progress, so your old progress was not deleted."
        return
    }
    docker volume rm $DataVolume 2>&1 | Out-Null
    if ($LASTEXITCODE -eq 0) {
        $copy = if ($script:BackupFile) { " A copy is in $($script:BackupFile)." } else { "" }
        Note "Deleted the volume $DataVolume."
        Ok "Deleted your old progress.$copy"
    } else {
        Note "docker volume rm $DataVolume failed (a container still uses it)."
        Warn "Your old progress could not be deleted (it is still in use), so it stays."
    }
}

# Act on the choice. Runs before anything is downloaded or written.
function Invoke-ReinstallMode {
    switch ($script:ReinstallMode) {
        'upgrade' {
            $target = if ($HomeOverride) { $HomeOverride } elseif ($script:OldDir) { $script:OldDir } else { $InstallDir }
            if ($script:OldDir -and $script:OldDir -ne $target) { Read-CarryOver $script:OldDir }
            Use-InstallDir $target
            Write-CarryOver
            Note "Upgrading in $($script:InstallDir)"
            Ok "Upgrading OpsBench. Your progress is kept."
        }
        { $_ -in 'clean', 'wipe' } {
            $target = Get-CleanTarget
            Read-CarryOver $script:OldDir
            # The install id is read from inside the old app while it still runs; then it is stopped
            # so the copy is complete (OPSB-63).
            Find-OldInstallId
            Stop-OldApp
            if (-not (Backup-Progress $target)) {
                Start-OldApp
                Fail "The copy of your progress could not be made, so nothing was changed. Run the installer again and choose 1 (upgrade and keep everything), or email $Support."
            }
            # The old app stays stopped but is not removed yet: signing in and downloading come first,
            # and if one of them fails the old app is started again (Restore-OldApp, main block).
            # Complete-OldCleanUp removes it, and in choice 3 the progress, once the new app is here.
            $script:CleanUpPending = $true
            # Installing fresh into the old folder: only its settings go now (a fresh .env is written
            # below), after a private copy is kept. compose.yaml, the launcher and the icons stay until
            # the new install writes over them, so the old app, if it is started again, still has
            # everything it uses (Restore-OldSettings puts the copy back).
            # Never in the profile folder itself, a whole drive or a source checkout: nothing is removed
            # from those (as Remove-OldFolderFiles).
            $oldTrim = "$($script:OldDir)".TrimEnd('\', '/')
            $ownFolder = ($oldTrim -ne "$env:USERPROFILE".TrimEnd('\', '/')) -and ($oldTrim -notmatch '^[A-Za-z]:$')
            if ($script:OldDir -and $ownFolder -and (Test-SameFolder $script:OldDir $target) -and -not (Test-InSourceCheckout $script:OldDir)) {
                if (-not (Save-OldSettings $script:OldDir)) {
                    Start-OldApp
                    $script:CleanUpPending = $false
                    Fail "OpsBench could not keep a copy of its old settings, so nothing was changed. Run the installer again and choose 1 (upgrade and keep everything), or email $Support."
                }
                Remove-OldSettingsFiles $script:OldDir
            }
            Use-InstallDir $target -Reset
            Write-CarryOver
            Note "Installing fresh in $($script:InstallDir)"
            if ($script:ReinstallMode -eq 'wipe') { Ok "Installing fresh." }
            else { Ok "Installing fresh. Your progress is kept." }
        }
    }
}

# After a clean reinstall: remove the superseded copies of the images the new version uses. An
# image is removed only when its repository is, name for name, one that the new compose.yaml lists
# (and starts with ghcr.io/limanalhassan/devops-labs-), and it is not the copy the new version runs.
# A repository the new compose.yaml does not list is left alone, whatever its name looks like (a lab
# image the app downloads on first use, your own build under a similar name). Never with force, so
# an image a container still uses stays.
function Remove-UnusedOpsBenchImages {
    $ErrorActionPreference = 'Continue'
    $keep = @()
    $repos = @()
    Push-Location $InstallDir
    try {
        foreach ($ref in @(docker compose --profile images config --images 2>$null | Where-Object { $_ })) {
            $ref = "$ref".Trim()
            if (-not $ref.StartsWith($ImagePrefix, [StringComparison]::Ordinal)) { continue }
            $id = (docker image inspect --format '{{.Id}}' $ref 2>$null | Out-String).Trim()
            if ($id) { $keep += $id }
            # The repository is the reference without its @digest or :tag (these names have no port).
            $repos += (($ref -split '@')[0] -replace ':[^:/]*$', '')
        }
    } finally { Pop-Location }
    if ($keep.Count -eq 0) { Note "Could not tell which images the new version uses, so no old image was removed."; return }
    $removed = 0
    foreach ($img in @(Get-OpsBenchImages)) {
        if ($repos -cnotcontains $img.Repo) { continue }
        if ($keep -contains $img.Id) { continue }
        $ref = if ($img.Tag -eq '<none>') { $img.Id } else { "$($img.Repo):$($img.Tag)" }
        docker rmi $ref 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) { $removed++ }
    }
    if ($removed -gt 0) { Note "Removed $removed old OpsBench image(s) the new version does not use." }
}

# ---- the port ----------------------------------------------------------------------------------

function Get-NextFreePort ($from) {
    for ($p = [int]$from; $p -le ([int]$from + 200); $p++) {
        if (-not (Test-PortInUse $p)) { return $p }
    }
    return $null
}

# The port this install's OpsBench container is published on right now; empty when it is not running.
function Get-RunningPort {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    if (-not (Test-Path (Join-Path $InstallDir "compose.yaml"))) { return "" }
    $found = ""
    Push-Location $InstallDir
    try {
        $out = (docker compose port api 8080 2>$null | Out-String).Trim()
        if ($out -match ':(\d+)$' -and [int]$Matches[1] -gt 0) { $found = $Matches[1] }
    } catch { } finally { Pop-Location }
    return $found
}

# An existing install keeps the port in its .env. A new one tries 80 when nothing listens there
# (proved for real in Start-Stack), else 8224, else the next free port. Whatever holds port 80 is
# never stopped or changed.
function Choose-Port {
    $port = "$env:DEVOPS_LABS_PORT" -replace '[\s"'']', ''
    if ($port -match '^\d+$') {
        if ((Get-EnvValue 'DEVOPS_LABS_PORT') -ne $port) { Set-EnvValue 'DEVOPS_LABS_PORT' $port }
        $script:PortPlan = 'keep'
        $script:PortReason = "port $port is the one this install already uses"
        Note "Keeping port $port from .env."
        return
    }
    # An older install whose .env has no port line still runs on the port compose gave it (8090):
    # that is an existing install too, and it keeps its port.
    $port = Get-RunningPort
    if ($port) {
        Set-EnvValue 'DEVOPS_LABS_PORT' $port
        $script:PortPlan = 'keep'
        $script:PortReason = "port $port is the one this install already uses"
        Note "Keeping port $port, which OpsBench already runs on."
        return
    }
    if (Test-PortInUse 80) {
        $port = Get-NextFreePort $FallbackPort
        if (-not $port) { Fail "No free port from $FallbackPort on. Set DEVOPS_LABS_PORT=<free port> in $InstallDir\.env and re-run." }
        $script:PortPlan = 'fallback'
        $script:PortReason = "port 80 is used by another program on this computer, so OpsBench uses port $port"
        Note "Port 80 is used by another program (left alone). OpsBench will use port $port."
    } else {
        $port = 80
        $script:PortPlan = 'try80'
        Note "Port 80 looks free. OpsBench will try it first, so the address needs no port number."
    }
    Set-EnvValue 'DEVOPS_LABS_PORT' $port
}

# Save a licence key in .env, as the installer always has.
function Save-LicenseKey ($key) {
    Set-EnvValue 'DEVOPS_LABS_LICENSE_KEY' $key
    Note "License key saved in .env."
    if ("$key".Trim()) { Ok "Licence key saved" }
}

function Write-Env {
    $envFile = Join-Path $InstallDir ".env"
    Note "Writing $envFile"
    $hasKey = $false
    if (Test-Path $envFile) {
        if (Get-Content $envFile -Encoding UTF8 | Select-String -Pattern '^DEVOPS_LABS_LICENSE_KEY=..') { $hasKey = $true }
    }
    if ($hasKey) {
        Note "An existing .env already has a license key; keeping it. Delete it to redo."
    } elseif ($env:DEVOPS_LABS_LICENSE_KEY) {
        Save-LicenseKey $env:DEVOPS_LABS_LICENSE_KEY
    } else {
        # No key yet. An app with OpsBench accounts needs none (the learner logs in in the browser),
        # an older app asks for one: Start-Stack starts it first, reads /api/license, and asks for the
        # key only when the app says `no-key`.
        $script:NeedKey = $true
        Note "No licence key yet: OpsBench starts first, then the installer asks for a key only if this version of OpsBench needs one."
    }
    # The access code that was just accepted is kept in .env too (issue #92): compose.yaml hands it to
    # the app, which signs in with it to prepare the labs itself, whatever the engine keeps its own
    # sign-in in. A pasted code used to be kept by the engine only, so the app could not use it.
    if ($script:AcceptedToken -and ((Get-EnvValue 'GHCR_TOKEN') -cne $script:AcceptedToken)) {
        Set-EnvValue 'GHCR_TOKEN' $script:AcceptedToken
        Note "Access code saved in .env."
    }
    Choose-Port
}

# ---- the address, and the hosts-file name of older installs ------------------------------------

function Get-HostsLine { "127.0.0.1 $OldHostsName $HostsMarker" }

# The hosts-file edit. The install never runs it; the uninstall runs it to remove the line an older
# version added (and the packaged installer, issue #50, may use it to add a name). It runs in an
# elevated PowerShell (one Windows "allow changes" prompt), or directly when the file is writable (an
# administrator console, or a test copy). It adds or removes
# only lines that end with the marker, keeps every other line byte for byte (each line keeps its own
# line ending), and rewrites the same file, so its permissions stay as they were.
$HostsEditScript = @'
param($Mode, $File, $Line, $Marker)
$ErrorActionPreference = 'Stop'
# Bytes in, bytes out (one character per byte): nothing is decoded or re-encoded, so a byte order
# mark or text in any language stays exactly as it was.
$latin1 = [Text.Encoding]::GetEncoding(28591)
$original = [IO.File]::ReadAllBytes($File)
# A file with zero bytes in it (saved as UTF-16) is not a hosts file this script understands: leave it.
if ([Array]::IndexOf($original, [byte]0) -ge 0) { exit 5 }
$text = $latin1.GetString($original)
$eol = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
$ours = @()
$keep = New-Object System.Text.StringBuilder
foreach ($l in [regex]::Split($text, '(?<=\n)')) {
    if ($l -eq '') { continue }
    $t = $l.TrimEnd([char[]]"`r`n `t")
    if ($t.Length -gt $Marker.Length -and $t.EndsWith($Marker, [StringComparison]::Ordinal)) { $ours += $t } else { [void]$keep.Append($l) }
}
if ($Mode -eq 'add' -and $ours.Count -eq 1 -and $ours[0] -eq $Line) { exit 0 }
if ($Mode -eq 'remove' -and $ours.Count -eq 0) { exit 0 }
$out = $keep.ToString()
if ($Mode -eq 'add') {
    if ($out.Length -gt 0 -and -not $out.EndsWith("`n", [StringComparison]::Ordinal)) { $out += $eol }
    $out += $Line + $eol
}
try {
    [IO.File]::WriteAllBytes($File, $latin1.GetBytes($out))
} catch {
    # The write went wrong half way (a full disk, another program holding the file): put the old
    # content back.
    try { [IO.File]::WriteAllBytes($File, $original) } catch { }
    exit 4
}
exit 0
'@

function Test-IsAdmin {
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        return (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Test-CanWriteFile ($path) {
    try {
        $fs = [IO.File]::Open($path, 'Open', 'ReadWrite', 'ReadWrite')
        $fs.Close()
        return $true
    } catch { return $false }
}

# The PowerShell the hosts edit runs in: Windows' own powershell.exe by its full path (never one found
# through PATH, since it may run with administrator rights). Off Windows (tests only) this PowerShell.
function Get-SystemPowerShell {
    if ($script:OnWindows -and $env:SystemRoot) { return (Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe") }
    return [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
}

# $mode = add|remove. $allowElevation = $false for unattended runs (no prompt can be answered).
# Returns $true when the edit ran and succeeded. The edit always runs in a child PowerShell, so the
# script's own `exit` cannot end this installer.
# The command line that runs the hosts-file edit script in a separate PowerShell (the script ends with
# `exit <code>`, which must not end the installer).
function Get-HostsEditArgs ($mode) {
    $cmd = "& { $HostsEditScript } -Mode $(Quote-Ps $mode) -File $(Quote-Ps $HostsFile) -Line $(Quote-Ps (Get-HostsLine)) -Marker $(Quote-Ps $HostsMarker)"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
    return @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-EncodedCommand', $encoded)
}

# Waits for the edit's PowerShell and says whether it worked.
function Wait-HostsEdit ($p) {
    $null = $p.Handle
    if (-not $p.WaitForExit(120000)) { try { $p.Kill() } catch { }; return $false }
    return ($p.ExitCode -eq 0)
}

# The hosts-file edit itself, for a caller that already has the rights to write the file (an elevated
# session, a packaged installer that runs as administrator, or a test file that can be written). It
# never asks for anything. $mode = add|remove.
function Invoke-HostsEditWithRights ($mode) {
    # -WindowStyle exists only on Windows (a test run elsewhere leaves it out).
    $hidden = @{}
    if ($script:OnWindows) { $hidden = @{ WindowStyle = 'Hidden' } }
    try {
        $p = Start-Process -FilePath (Get-SystemPowerShell) @hidden -PassThru -ArgumentList (Get-HostsEditArgs $mode)
        return (Wait-HostsEdit $p)
    } catch {
        Write-RunLog "    hosts edit failed: $($_.Exception.Message)"
        return $false
    }
}

# Gets the rights and runs the same edit: directly when this session may already write the file,
# else (only for the system hosts file, and only when $allowElevation) through the Windows "allow
# changes" prompt.
function Invoke-HostsEdit ($mode, $allowElevation) {
    if ((Test-IsAdmin) -or (Test-CanWriteFile $HostsFile)) { return (Invoke-HostsEditWithRights $mode) }
    if (-not ($allowElevation -and $HostsFile -eq $SystemHostsFile)) { return $false }
    $hidden = @{}
    if ($script:OnWindows) { $hidden = @{ WindowStyle = 'Hidden' } }
    try {
        # -Verb RunAs shows the Windows "allow changes" prompt. Saying No throws.
        $p = Start-Process -FilePath (Get-SystemPowerShell) -Verb RunAs @hidden -PassThru -ArgumentList (Get-HostsEditArgs $mode)
        return (Wait-HostsEdit $p)
    } catch {
        Write-RunLog "    hosts edit (elevated) failed: $($_.Exception.Message)"
        return $false
    }
}

function Get-HostsMarkedLines {
    if (-not (Test-Path $HostsFile)) { return @() }
    @(Get-Content $HostsFile | ForEach-Object { $_.TrimEnd() } | Where-Object { $_.Length -gt $HostsMarker.Length -and $_.EndsWith($HostsMarker, [StringComparison]::Ordinal) })
}

function Test-HostsHasLine {
    # @() keeps a single line an array (PowerShell unrolls a one-item array on return).
    $lines = @(Get-HostsMarkedLines)
    return ($lines.Count -eq 1 -and $lines[0] -eq (Get-HostsLine))
}

# Does a line in the hosts file send $OldHostsName to this computer? Any line that is not commented
# out, whose address is 127.0.0.1 and whose names include the name, so a line whose spacing or
# comment was edited by hand counts too. Without such a line the name would be looked up on the
# internet, so the app must not answer to it.
function Test-HostsMapsOldName {
    if (-not (Test-Path $HostsFile)) { return $false }
    foreach ($l in (Get-Content $HostsFile)) {
        $t = $l
        $i = $t.IndexOf('#')
        if ($i -ge 0) { $t = $t.Substring(0, $i) }
        $f = @($t.Trim() -split '\s+' | Where-Object { $_ })
        if ($f.Count -ge 2 -and $f[0] -eq '127.0.0.1') {
            for ($k = 1; $k -lt $f.Count; $k++) { if ($f[$k] -eq $OldHostsName) { return $true } }
        }
    }
    return $false
}

# Adds $name to DEVOPS_LABS_ALLOWED_HOSTS in .env (a comma-separated list), keeping the names already
# there. The app answers to every name in it.
function Add-AllowedHost ($name) {
    $list = @((Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS') -split ',' | Where-Object { $_ })
    if ($list -contains $name) { return }
    Set-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS' ((@($list) + $name) -join ',')
}

# Takes $name out of DEVOPS_LABS_ALLOWED_HOSTS in .env; the other names stay.
function Remove-AllowedHost ($name) {
    $list = @((Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS') -split ',' | Where-Object { $_ })
    if (-not ($list -contains $name)) { return }
    $kept = @($list | Where-Object { $_ -ne $name })
    if ($kept.Count -gt 0) { Set-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS' ($kept -join ',') } else { Remove-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS' }
}

# The address is http://opsbench.localhost (issue #96): nothing is added to the hosts file and
# nothing is asked. Two cases are kept as they were:
#   - a name the learner set in .env themselves (DEVOPS_LABS_PUBLIC_HOST) wins;
#   - an older install whose hosts file still sends $OldHostsName to 127.0.0.1 keeps answering at
#     it: the name moves from DEVOPS_LABS_PUBLIC_HOST to DEVOPS_LABS_ALLOWED_HOSTS, so the app still
#     accepts it while the shortcuts and the printed address move to opsbench.localhost. The hosts
#     line is never removed on upgrade. Only while that line is there: once it is gone, a later run
#     takes the name back out (names the learner added stay).
function Setup-FriendlyName {
    Note "Choosing the address OpsBench opens at"
    $current = Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST'
    if ($current -and $current -ne $OldHostsName -and $current -ne $DefaultPublicHost -and $current -ne (Get-State 'PUBLIC_HOST')) {
        $script:NameReason = "you set the name $current in .env"
        Note "Keeping your own name $current from .env."
        return
    }
    if (Test-HostsMapsOldName) {
        Add-AllowedHost $OldHostsName
        Add-State 'ALLOWED_HOST' $OldHostsName
        Note "The name $OldHostsName an older version set up keeps working; the hosts file is left as it is."
    } elseif (Get-State 'ALLOWED_HOST') {
        # The line is gone (removed by hand): the name now means a computer on the internet.
        Remove-AllowedHost (Get-State 'ALLOWED_HOST')
        Remove-State 'ALLOWED_HOST'
        Note "The hosts-file line for $OldHostsName is gone, so OpsBench no longer answers at that name."
    }
    if ($current) { Remove-EnvValue 'DEVOPS_LABS_PUBLIC_HOST' }
    $script:NameReason = "names ending in .localhost reach this computer by themselves"
    Note "OpsBench opens at $DefaultPublicHost; nothing is added to the hosts file."
}

# ---- start -------------------------------------------------------------------------------------

function Test-Healthy ($port) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/healthz" -TimeoutSec 3
        return ($r.Content -match '"ok"')
    } catch { return $false }
}

# Start the api on $port and wait up to $budget seconds for /healthz on this computer. Gives up early
# when the app answers inside its container but not on the port (the runtime is not passing it).
function Start-ApiAndWait ($port, $budget) {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    $upCode = Invoke-ToLog { docker compose up -d --force-recreate api }
    if ($upCode -ne 0) { return $false }
    $insideOk = 0
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $budget) {
        if (Test-Healthy $port) { return $true }
        # Single quotes inside: Windows PowerShell 5.1 drops double quotes inside native arguments.
        docker compose exec -T api python3 -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/healthz', timeout=2)" 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0) {
            $insideOk++
            if ($insideOk -ge 6) { return $false }
        }
        Start-Sleep -Seconds 2
    }
    return $false
}

# An upgrade: the lab images already on this computer are brought up to the new version too, before
# the new app starts. The app and its lab images are released together and nothing checks one against
# the other, so a new app would otherwise run its lessons in old lab images until its own update
# check has fetched them (a minute after it starts, when "Prepare labs in the background" is on; never
# when it is off or paused). Only images that are here already, with the tag the new app uses, are
# fetched: a new install has none, so it fetches nothing here. A failure is not fatal (the app's
# update check tries again); the engine's output goes to the log. Run from the install folder.
function Update-PresentLabs {
    $ErrorActionPreference = 'Continue'
    $app = ""
    foreach ($ref in @(docker compose --profile images config --images 2>$null | Where-Object { $_ })) {
        $ref = "$ref".Trim()
        if ($ref.StartsWith($ImagePrefix + 'api:', [StringComparison]::Ordinal)) { $app = $ref }
    }
    if (-not $app) {
        Note "Could not tell which version the new app is, so no lab image was refreshed (the app's update check does it)."
        return
    }
    $tag = $app.Substring($app.LastIndexOf(':') + 1)
    $n = 0
    $failed = 0
    foreach ($img in @(Get-OpsBenchImages)) {
        if (-not [string]::Equals("$($img.Tag)", $tag, [StringComparison]::Ordinal)) { continue }
        $ref = "$($img.Repo):$($img.Tag)"
        if ([string]::Equals($ref, $app, [StringComparison]::Ordinal)) { continue }
        $n++
        Note "Refreshing $ref"
        $code = Invoke-ToLog { docker pull $ref }
        if ($code -ne 0) { $failed++ }
    }
    if ($n -gt 0) {
        Note "Refreshed the $n lab image(s) already on this computer ($failed could not be fetched; the app's update check tries those again)."
    }
}

# Can the app fetch lab images by itself? Since issue #92 it signs in with the access code from .env,
# which compose.yaml passes to it (GHCR_TOKEN): then it can, whatever the engine keeps its own sign-in
# in. Without the code in .env (or with a compose.yaml that does not pass it on) the app falls back to
# the engine's saved sign-in, which it can only read from .docker\config.json in the user's folder
# (compose.yaml mounts that one file), and only when the engine keeps it there. Docker Desktop and
# Rancher Desktop usually keep it in the Windows credential store instead ("credsStore" in that file),
# which the app cannot reach: its downloads would then never start, and a new install would have no
# lab at all. So in that case, unless the file holds a sign-in for ghcr.io and names no credential
# store, the installer fetches every lab image itself, as it always did. Only the shape of the file
# is looked at; nothing of it is kept or logged.
function Test-ComposePassesCode {
    $file = Join-Path $InstallDir "compose.yaml"
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
    return [bool](Select-String -LiteralPath $file -Pattern '^\s*-\s*GHCR_TOKEN=\$\{GHCR_TOKEN' -CaseSensitive -Quiet -ErrorAction SilentlyContinue)
}

# An install pinned to one app version (DEVOPS_LABS_VERSION in .env, anything but the moving "0" or
# "latest") may run an app from before issue #92, which ignores the code it is handed: it is not
# counted on, and the answer comes from the shape of config.json as before.
function Test-AppVersionPinned {
    $pin = Get-EnvValue 'DEVOPS_LABS_VERSION'
    return [bool]($pin -and ($pin -cne '0') -and ($pin -cne 'latest'))
}

function Test-AppCanFetchLabs {
    try {
        if ((Get-EnvValue 'GHCR_TOKEN') -and (Test-ComposePassesCode) -and -not (Test-AppVersionPinned)) { return $true }
        $file = Join-Path (Join-Path $env:USERPROFILE '.docker') 'config.json'
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $false }
        $cfg = [IO.File]::ReadAllText($file, $script:Utf8NoBom) | ConvertFrom-Json
        if ("$($cfg.credsStore)") { return $false }
        if ($cfg.credHelpers) {
            foreach ($h in $cfg.credHelpers.PSObject.Properties) { if ($h.Name -like '*ghcr.io*') { return $false } }
        }
        if (-not $cfg.auths) { return $false }
        foreach ($a in $cfg.auths.PSObject.Properties) {
            if ($a.Name -like '*ghcr.io*' -and $a.Value -and "$($a.Value.auth)") { return $true }
        }
    } catch { }
    return $false
}

# GET /api/license on $port, trying for up to 60 seconds (the first start after a fresh download can
# be slow). Returns the answer, or $null when it never answered.
function Get-LicenseStatus ($port) {
    Note "(polling http://127.0.0.1:$port/api/license)"
    $status = $null
    for ($i = 0; $i -lt 30; $i++) {
        try {
            $status = Invoke-RestMethod -UseBasicParsing -Uri "http://127.0.0.1:$port/api/license" -TimeoutSec 5
            if ($status) { break }
        } catch { }
        Step-Busy
        Start-Sleep -Seconds 2
    }
    return $status
}

# What the installer does with the /api/license answer ($status) on $port. Sets LicenseNote (the app
# asks for a key) or AccountNote (the learner finishes in the browser: logging in, moving the account).
# A kind it does not know stops OpsBench (Stop-AndFail, defined in Start-Stack, which calls this).
function Use-LicenseKind ($status, $port) {
    if (-not $status) {
        Note "The API never responded on http://127.0.0.1:$port/api/license after 60s."
        Stop-AndFail "OpsBench started but did not answer within a minute. Run the installer again; if it keeps happening, email $Support with the log file named below."
        return
    }
    switch ($status.kind) {
        "licensed"        { Note "License is active." }
        # The app has its own enter-a-key screen (design section 14), so it keeps running: this
        # is how a reinstall that carried over an older key ends, and the progress is safe.
        "no-key"          { $script:LicenseNote = "OpsBench needs your licence key: it asks for it when it opens. Paste the key you were emailed and press Activate. No key yet? Email $Support."; Note $script:LicenseNote }
        "refused"         { $script:LicenseNote = "Your licence key was not accepted (keys from before this version no longer work). OpsBench asks for a key when it opens: paste the new key you were emailed and press Activate. No new key yet? Email $Support."; Note $script:LicenseNote }
        "expired-grace"   { Warn "Your licence has expired. Email $Support to renew." }  # older apps only: no grace days now
        "expired-blocked" { Stop-AndFail "Your licence has expired. Email $Support to renew it, then paste the new key into OpsBench (or put it in $InstallDir\.env) and run the installer again." }
        # OpsBench accounts (docs/ACCOUNTS_DESIGN.md 4): OpsBench is ready, the page in the browser
        # explains the rest. None of these stops OpsBench.
        "logged-out" {
            $script:AccountNote = "OpsBench opens in your browser. Log in with the email address your invitation was sent to and the temporary password in that email."
            Note "Not logged in yet. $($script:AccountNote)"
        }
        "no-computer-id" {
            $script:AccountNote = "This computer's id could not be read, so OpsBench cannot check your account. Open OpsBench from the Start menu; if the page still says so, email $Support with the log file named below."
            Note "Logged in, but OpsBench has no computer id. $($script:AccountNote)"
        }
        "on-another-computer" {
            $script:AccountNote = "Your account is in use on another computer. The page in your browser offers to move it to this computer, or says how to contact $Support."
            Note $script:AccountNote
        }
        "activation-pending" {
            if ($status.source -eq 'account') {
                $script:AccountNote = "You are logged in. OpsBench needs the internet once to finish setting up your account: connect to the internet and the page in your browser carries on by itself."
                Note "Logged in, waiting for the internet. $($script:AccountNote)"
            } else {
                Note "Unexpected license state '$($status.kind)' (source '$($status.source)') from http://127.0.0.1:$port/api/license"
                Stop-AndFail "OpsBench answered in a way this installer does not know. Email $Support with the log file named below."
            }
        }
        default           { Note "Unexpected license state '$($status.kind)' from http://127.0.0.1:$port/api/license"; Stop-AndFail "OpsBench answered in a way this installer does not know. Email $Support with the log file named below." }
    }
}

function Start-Stack {
    # Lab containers this install's app started are removed BEFORE the pull+recreate. Otherwise a
    # running lesson keeps a stale sidecar image (e.g. the old Gitea) alive while the api gets
    # replaced, and the learner sees the bug the upgrade was supposed to fix until they End lab.
    # Only labs stamped with this install's id (label devops-labs.install) are touched: the labs of
    # another OpsBench on the same computer stay. When the id cannot be told (the old app is not
    # running), nothing is removed here; the app removes its own left-over labs and their networks
    # when it starts.
    Note "Stopping any running lab containers (so the upgrade actually takes effect)"
    Find-OldInstallId
    Remove-OwnLabs

    # Only the app's image by default: since v0.13.0 the app prepares the lab images itself, in the
    # background (api/devops_labs/downloads.py), the lab the learner opens first. Lab images that are
    # already here (an upgrade) are refreshed too, see Update-PresentLabs. The app signs in with the
    # access code from .env. When it cannot sign in for them (Test-AppCanFetchLabs: no code in .env and
    # no sign-in it can read), or with DEVOPS_LABS_PRELOAD_LABS=1, every lab image is pulled
    # here, as before. The engine's raw output (image names, megabytes) goes to the log; the screen
    # shows one line.
    $preload = ($env:DEVOPS_LABS_PRELOAD_LABS -eq '1')
    # What is here before the downloads, so the copies they replace can be removed afterwards (OPSB-21).
    $imagesBefore = @(Get-OpsBenchImages)
    if (-not $preload -and -not (Test-AppCanFetchLabs)) {
        $preload = $true
        Note "The app cannot be counted on to sign in with the access code (none in .env, compose.yaml does not pass it on, or .env pins an app version), and the engine keeps its ghcr.io sign-in where the app cannot read it (a credential store, or no entry in .docker\config.json), so the installer fetches every lab image itself."
    }
    if ($preload) { Start-Busy "Getting OpsBench and all its labs ready (this can take a while)..." }
    else { Start-Busy "Getting OpsBench ready..." }
    Push-Location $InstallDir
    try {
        # Docker Compose writes progress to stderr. Under $ErrorActionPreference='Stop'
        # (set at the top of this script), PowerShell 5.1 treats ANY native-command
        # stderr line as a terminating NativeCommandError and kills the script, even
        # when docker's own exit code is 0. We can't change compose's behaviour, so
        # we temporarily downgrade to 'Continue' around compose calls and judge
        # success from the exit code instead.
        $savedPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            Test-PullAccess
            if ($preload) { $pullCode = Invoke-ToLog { docker compose --profile images pull } }
            else { $pullCode = Invoke-ToLog { docker compose pull api } }
            Write-RunLog "    docker compose pull exit code $pullCode"
            if ($pullCode -ne 0) {
                Fail "OpsBench could not be fetched. Check the internet connection and the free space on this computer, then run the installer again (what was already fetched is kept). If the install log says 'unauthorized' or 'denied', the access code was refused: put the newest one from your email in $InstallDir\.env as GHCR_TOKEN=, or delete that line and run the installer again to paste it."
            }
            if (-not $preload) { Update-PresentLabs }
            # A clean reinstall removes the old app (stopped since the safety copy) only now that the
            # new one is here (OPSB-63).
            Complete-OldCleanUp
            Note "Starting the stack"
            # --force-recreate: a previous install may have left an api container
            # around with a stale port mapping OR an older image id. Without
            # --force-recreate, 'up' just starts it again with the old binding.
            # Force-recreate ensures the current .env + freshly-pulled image win.
            if ($script:PortPlan -eq 'try80') {
                if (Start-ApiAndWait 80 90) {
                    $script:PortReason = "port 80 was free, so the address needs no port number"
                    Note "OpsBench answers on port 80."
                } else {
                    Note "Port 80 cannot be used on this computer (another program has it, or the container runtime does not allow it). Nothing else was changed."
                    $null = Invoke-ToLog { docker compose down }
                    $fallback = Get-NextFreePort $FallbackPort
                    if (-not $fallback) { Fail "OpsBench found no free port on this computer (tried $FallbackPort and the ports after it). Set DEVOPS_LABS_PORT=<free port> in $InstallDir\.env and run the installer again." }
                    Set-EnvValue 'DEVOPS_LABS_PORT' $fallback
                    $script:PortReason = "port 80 could not be used on this computer, so OpsBench uses port $fallback"
                    Note "Using port $fallback instead."
                    $upCode = Invoke-ToLog { docker compose up -d --force-recreate api }
                    if ($upCode -ne 0) { Fail "OpsBench did not start. Run the installer again; if it keeps happening, email $Support with the log file named below." }
                }
            } else {
                $upCode = Invoke-ToLog { docker compose up -d --force-recreate api }
                if ($upCode -ne 0) {
                    Fail "OpsBench did not start. Run the installer again; if it keeps happening, email $Support with the log file named below."
                }
            }

            # Free the disk the replaced versions used (OPSB-21): only OpsBench's own old copies.
            Remove-ReplacedCopies $imagesBefore
        } finally {
            $ErrorActionPreference = $savedPreference
        }
    } finally {
        Pop-Location
    }

    Note "Confirming the license took effect"
    # Get-EnvValue strips CR, whitespace and quotes. Without this, a Windows-style line ending or
    # surrounding quotes in .env would leave junk in $port and Invoke-RestMethod would silently
    # fail against a malformed URL.
    $port = Get-EnvValue 'DEVOPS_LABS_PORT'
    if ($port -notmatch '^\d+$') {
        Fail "The port in OpsBench's settings is not a number (DEVOPS_LABS_PORT='$port' in $InstallDir\.env). Fix it and run the installer again."
    }
    # The diagnosis (port mapping, the app's last 40 log lines) goes to the install log.
    function Stop-AndFail ($msg) {
        Note "Container port mapping:"
        $savedPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { $null = Invoke-ToLog { docker port devops-labs-api-1 } } catch { }
        Note "Last 40 lines of the api container log:"
        Push-Location $InstallDir
        try { $null = Invoke-ToLog { docker compose logs api --tail 40 } } catch { }
        Note "Tearing down the half-started stack so it doesn't sit in a broken state."
        try { $null = Invoke-ToLog { docker compose down } } catch { }
        $ErrorActionPreference = $savedPreference
        Pop-Location
        Fail $msg
    }

    $asked = $false
    while ($true) {
        $status = Get-LicenseStatus $port
        # No key yet, and this app is one from before OpsBench accounts: ask for the key now, as the
        # installer did before it started OpsBench, and start OpsBench again with it. An app with
        # accounts answers `logged-out` instead, and no key is asked for.
        if ($status -and $status.kind -eq 'no-key' -and $script:NeedKey -and -not $asked) {
            $asked = $true
            Stop-Busy ""
            # A new app answers `no-key` instead of `logged-out` when it has no computer id: say why an
            # account cannot be used, so a learner with an invitation is not left guessing.
            if ($status.accounts -eq $true) {
                Warn "This computer's id could not be read, so logging in to an OpsBench account does not work here yet. If you have a licence key, paste it below; if not, press Enter and email $Support."
            }
            # Where no question can be asked (PowerShell started with -NonInteractive), Read-Host throws.
            # OpsBench then keeps running: it asks for the key itself when it opens, and a key pasted
            # there is kept with the progress (OPSB-63). Use-LicenseKind below says so.
            $key = $null
            $canAsk = $true
            try { $key = Read-Host "    Paste the licence key you were emailed (it starts with eyJ)" } catch { $canAsk = $false }
            if (-not $canAsk) {
                Note "No window to ask for the licence key in: OpsBench asks for it when it opens."
                break
            }
            Save-LicenseKey $key
            if ("$key".Trim()) {
                Start-Busy "Starting OpsBench with your licence key..."
                $savedPreference = $ErrorActionPreference
                $ErrorActionPreference = 'Continue'
                Push-Location $InstallDir
                try { $upCode = Invoke-ToLog { docker compose up -d --force-recreate api } }
                finally { Pop-Location; $ErrorActionPreference = $savedPreference }
                if ($upCode -ne 0) { Stop-AndFail "OpsBench did not start. Run the installer again; if it keeps happening, email $Support with the log file named below." }
                continue
            }
        }
        break
    }
    Use-LicenseKind $status $port
    $publicHost = Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST'
    if ($publicHost -notmatch '^[A-Za-z0-9.-]+$') { $publicHost = $DefaultPublicHost }
    $script:FinalUrl = Get-PublicUrl $publicHost $port
    Stop-Busy "[OK]"
}

# ---- the launcher ------------------------------------------------------------------------------

# The launcher's logic, written into the install folder after a few lines that set $OpsBenchHome,
# $Runtime, $Support and $FallbackHost. It reads the port and the name from .env every time.
$LauncherBody = @'
# Opens OpsBench: starts the container runtime when it is not running, starts the OpsBench container,
# waits until it answers, and opens the browser. "stop" stops the OpsBench container (progress kept).
# Every wait has a time limit; on any failure the learner sees a message in plain words.
$ErrorActionPreference = 'Continue'
if ($Runtime -eq 'rancher') { $RuntimeName = 'Rancher Desktop'; $RuntimeWait = 360 } else { $RuntimeName = 'Docker Desktop'; $RuntimeWait = 240 }
if ($env:DEVOPS_LABS_RUNTIME_WAIT) { $RuntimeWait = [int]$env:DEVOPS_LABS_RUNTIME_WAIT }
$HealthWait = if ($env:DEVOPS_LABS_HEALTH_WAIT) { [int]$env:DEVOPS_LABS_HEALTH_WAIT } else { 180 }
$ComposeWait = 900
$Log = Join-Path $OpsBenchHome 'launcher.log'
# Any unexpected error is written to the log (with the line it happened on) and the launcher carries
# on, so it still ends with a message to the learner and never vanishes without a word.
# Until this run's log is started (after the lock check), such lines are kept and written then.
$script:LogReady = $false
$script:EarlyErrors = New-Object System.Collections.Generic.List[string]
trap {
    $line = "{0} UNEXPECTED: {1} {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_, $_.InvocationInfo.PositionMessage
    if ($script:LogReady) { try { [IO.File]::AppendAllText($Log, $line + [Environment]::NewLine) } catch { } }
    else { $script:EarlyErrors.Add($line) }
    continue
}
# docker compose reads the environment before .env; .env must be the only source.
foreach ($n in @('DEVOPS_LABS_LICENSE_KEY', 'DEVOPS_LABS_PORT', 'DEVOPS_LABS_PUBLIC_HOST', 'DEVOPS_LABS_ALLOWED_HOSTS', 'DEVOPS_LABS_VERSION', 'GHCR_TOKEN', 'GHCR_USER', 'OPSBENCH_MACHINE_ID')) {
    [Environment]::SetEnvironmentVariable($n, $null, 'Process')
}
# Opened from a shortcut, PATH may not include the runtimes' tools yet (just after installing).
$env:Path = "$env:Path;$env:ProgramFiles\Docker\Docker\resources\bin;$env:LOCALAPPDATA\Programs\Rancher Desktop\resources\resources\win32\bin;$env:ProgramFiles\Rancher Desktop\resources\resources\win32\bin"
Add-Type -AssemblyName System.Windows.Forms, System.Drawing

# UTF-8 without a BOM, the same in Windows PowerShell 5.1 and PowerShell 7.
function Write-Log ($m) {
    try { [IO.File]::AppendAllText($Log, ("{0} {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false))) } catch { }
}

$script:Tray = $null
function Show-Starting ($text) {
    Write-Log "message (starting): $text"
    try {
        $script:Tray = New-Object System.Windows.Forms.NotifyIcon
        $ico = Join-Path $OpsBenchHome 'OpsBench.ico'
        # An icon file Windows cannot read must not cost the learner the "starting" message.
        if (Test-Path $ico) { try { $script:Tray.Icon = New-Object System.Drawing.Icon($ico) } catch { } }
        if (-not $script:Tray.Icon) { $script:Tray.Icon = [System.Drawing.SystemIcons]::Information }
        $script:Tray.Text = 'OpsBench is starting'
        $script:Tray.Visible = $true
        $script:Tray.ShowBalloonTip(30000, 'OpsBench', $text, [System.Windows.Forms.ToolTipIcon]::Info)
    } catch { }
}
function Hide-Starting {
    if ($script:Tray) { try { $script:Tray.Visible = $false; $script:Tray.Dispose() } catch { }; $script:Tray = $null }
}
# A message window that closes by itself after 10 minutes (WScript.Shell Popup has a time limit).
function Show-Message ($text, $isError) {
    Write-Log "message: $text"
    $flags = if ($isError) { 0x10 } else { 0x40 }
    try { (New-Object -ComObject WScript.Shell).Popup($text, 600, 'OpsBench', $flags) | Out-Null } catch { }
}
function Fail-With ($text) {
    Hide-Starting
    Write-Log "FAILED: $text"
    Show-Message "$text`n`nTry opening OpsBench again. If it still does not work, email $Support and attach this file:`n$Log" $true
    Release-Lock
    exit 1
}

# Run a program for at most $Seconds; its output goes to the log. Returns its exit code, 124 on timeout.
function Invoke-Timed ([int]$Seconds, [string]$Exe, [string[]]$ArgList) {
    $cmd = Get-Command $Exe -ErrorAction SilentlyContinue
    if (-not $cmd) { Write-Log "not found: $Exe"; return 127 }
    $out = [IO.Path]::GetTempFileName(); $err = [IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $cmd.Path -ArgumentList $ArgList -NoNewWindow -PassThru `
            -RedirectStandardOutput $out -RedirectStandardError $err -WorkingDirectory $OpsBenchHome
        $null = $p.Handle
        if (-not $p.WaitForExit($Seconds * 1000)) {
            try { $p.Kill() } catch { }
            Write-Log "gave up after ${Seconds}s: $Exe $($ArgList -join ' ')"
            return 124
        }
        $p.WaitForExit()
        Get-Content $out, $err -ErrorAction SilentlyContinue | ForEach-Object { Write-Log "  $_" }
        return $p.ExitCode
    } catch {
        Write-Log "could not run ${Exe}: $_"
        return 127
    } finally {
        Remove-Item $out, $err -ErrorAction SilentlyContinue
    }
}

function Get-EnvValue ($key) {
    $file = Join-Path $OpsBenchHome '.env'
    if (-not (Test-Path $file)) { return '' }
    $line = Get-Content $file -Encoding UTF8 | Where-Object { $_ -match "^$key=" } | Select-Object -Last 1
    if (-not $line) { return '' }
    return ($line -replace "^$key=", '' -replace '[\s\r\n"'']', '')
}
function Get-Port {
    $p = Get-EnvValue 'DEVOPS_LABS_PORT'
    if ($p -notmatch '^\d+$') { $p = '8090' }
    return $p
}
function Test-RuntimeReady { return ((Invoke-Timed 20 'docker' @('info')) -eq 0) }
function Test-Healthy ($port) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/healthz" -TimeoutSec 3
        return ($r.Content -match '"ok"')
    } catch { return $false }
}
function Start-Runtime {
    $rancher = @((Join-Path $env:ProgramFiles 'Rancher Desktop\Rancher Desktop.exe'), (Join-Path $env:LOCALAPPDATA 'Programs\Rancher Desktop\Rancher Desktop.exe'))
    $docker = @((Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'), (Join-Path $env:LOCALAPPDATA 'Docker\Docker Desktop.exe'))
    $order = if ($Runtime -eq 'rancher') { $rancher + $docker } else { $docker + $rancher }
    $exe = $order | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $exe) { return $false }
    Write-Log "starting $exe"
    try { Start-Process -FilePath $exe -WindowStyle Minimized | Out-Null; return $true } catch { return $false }
}
function Wait-Until ($seconds, [scriptblock]$test) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $seconds) {
        if (& $test) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}
function Get-Address {
    $port = Get-Port
    $name = Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST'
    if ($name -notmatch '^[A-Za-z0-9.-]+$') { $name = $FallbackHost }
    if ($name -ne 'localhost' -and -not $name.EndsWith('.localhost', [StringComparison]::Ordinal)) {
        # A hosts-file name that is gone (removed by hand) would open a broken page: use the fallback.
        $found = $false
        try { $found = [bool]([System.Net.Dns]::GetHostAddresses($name) | Where-Object { $_.ToString() -eq '127.0.0.1' }) } catch { }
        if (-not $found) { $name = $FallbackHost }
    }
    if ($port -eq '80') { return "http://$name" }
    return "http://${name}:$port"
}

$Lock = Join-Path $OpsBenchHome '.launcher.lock'
# The lock is a folder holding one file. A lock that is a link is removed as a link only (Windows
# PowerShell 5.1's Remove-Item -Recurse would go into it).
function Release-Lock {
    $item = Get-Item -LiteralPath $Lock -Force -ErrorAction SilentlyContinue
    if (-not $item) { return }
    try {
        if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -and $item.PSIsContainer) {
            Remove-Item -LiteralPath (Join-Path $Lock 'pid') -Force -ErrorAction SilentlyContinue
            [IO.Directory]::Delete($Lock)
        } elseif ($item.PSIsContainer) { [IO.Directory]::Delete($Lock) } else { [IO.File]::Delete($Lock) }
    } catch { }
}

if (-not (Test-Path $OpsBenchHome)) {
    $Log = Join-Path $env:TEMP 'opsbench-launcher.log'
    Fail-With "OpsBench's folder $OpsBenchHome is missing. Run the OpsBench installer again."
}
if (Test-Path $Lock) {
    # The lock is stale when it is old, or when the launcher that made it is gone (the computer was
    # restarted or the launcher was ended half way): then this click simply takes over.
    $other = 0
    try { $other = [int](Get-Content (Join-Path $Lock 'pid') -ErrorAction Stop | Select-Object -First 1) } catch { }
    $alive = $true
    if ($other -gt 0) { $alive = [bool](Get-Process -Id $other -ErrorAction SilentlyContinue) }
    if ($alive -and (Get-Item $Lock -Force).LastWriteTime -gt (Get-Date).AddMinutes(-20)) {
        Show-Message 'OpsBench is already starting or stopping. Please wait a moment.' $false
        exit 0
    }
    Release-Lock
}
New-Item -ItemType Directory -Path $Lock -Force | Out-Null
try { [IO.File]::WriteAllText((Join-Path $Lock 'pid'), "$PID") } catch { }
if (Test-Path $Log) { Move-Item -Force $Log "$Log.previous" -ErrorAction SilentlyContinue }
$script:LogReady = $true
Write-Log "OpsBench launcher: $Action (PowerShell $($PSVersionTable.PSVersion) $($PSVersionTable.PSEdition))"
foreach ($e in $script:EarlyErrors) { try { [IO.File]::AppendAllText($Log, $e + [Environment]::NewLine) } catch { } }
Set-Location $OpsBenchHome

if ($Action -eq 'stop') {
    if (-not (Test-RuntimeReady)) { Show-Message 'OpsBench is not running.' $false; Release-Lock; exit 0 }
    if ((Invoke-Timed 180 'docker' @('compose', 'stop', '-t', '60')) -ne 0) { Fail-With 'OpsBench could not be stopped.' }
    Show-Message 'OpsBench has stopped. Your progress is saved. Open OpsBench again whenever you want to carry on.' $false
    Release-Lock
    exit 0
}
if ($Action -ne 'start') { Fail-With "Unknown launcher action '$Action'." }

if (-not (Test-Path (Join-Path $OpsBenchHome 'compose.yaml'))) {
    Fail-With "OpsBench's files are missing from $OpsBenchHome. Run the OpsBench installer again to put them back."
}
$port = Get-Port
# The computer id an OpsBench account is tied to, read on every start and never saved
# (Get-OpsBenchMachineId, above). compose.yaml hands it to the app; docker inherits it.
$machineId = Get-OpsBenchMachineId
if ($machineId) {
    $env:OPSBENCH_MACHINE_ID = $machineId
    Write-Log 'computer id read'
} else {
    $env:OPSBENCH_MACHINE_ID = $null
    Write-Log "This computer's id could not be read, so OpsBench starts without it (logging in to an OpsBench account will not work)."
}
if ((Test-RuntimeReady) -and (Test-Healthy $port)) {
    Write-Log 'already running'
    # OpsBench may have been started another way (by hand, or by an older installer) without this
    # computer's id. `docker compose up -d` changes nothing when the running container already has it,
    # and starts it again with the id when not. Never done when the id could not be read: that would
    # take the id away from a container that has it.
    # OpsBench is already answering here, so a `docker compose up -d` that goes wrong must not cost the
    # learner the page: it is logged, and the browser still opens as long as OpsBench still answers.
    if ($machineId) {
        if ((Invoke-Timed $ComposeWait 'docker' @('compose', 'up', '-d')) -eq 0) {
            if (-not (Wait-Until $HealthWait { Test-Healthy $port })) {
                Fail-With "OpsBench did not answer within $([math]::Ceiling($HealthWait / 60)) minutes."
            }
        } else {
            Write-Log 'docker compose up -d (to pass the computer id on) did not work; OpsBench was already running'
            if (-not (Test-Healthy $port)) { Fail-With "OpsBench's container did not start." }
        }
    }
} else {
    Show-Starting 'OpsBench is starting. This can take a few minutes, most of all just after the computer starts. Your browser opens by itself when OpsBench is ready.'
    if (-not (Test-RuntimeReady)) {
        if (-not (Start-Runtime)) {
            Fail-With "OpsBench needs $RuntimeName to run, and it could not be started on this computer. Open $RuntimeName yourself, wait until it says it is running, then open OpsBench again."
        }
        if (-not (Wait-Until $RuntimeWait { Test-RuntimeReady })) {
            Fail-With "$RuntimeName did not finish starting within $([math]::Ceiling($RuntimeWait / 60)) minutes."
        }
    }
    Write-Log 'runtime is ready; starting the OpsBench container'
    if ((Invoke-Timed $ComposeWait 'docker' @('compose', 'up', '-d')) -ne 0) { Fail-With "OpsBench's container did not start." }
    if (-not (Wait-Until $HealthWait { Test-Healthy $port })) {
        Fail-With "OpsBench did not answer within $([math]::Ceiling($HealthWait / 60)) minutes."
    }
}
Hide-Starting
$url = Get-Address
Write-Log "opening $url"
try { Start-Process $url | Out-Null } catch { Fail-With "OpsBench is running, but the browser could not be opened. Open this address in your browser: $url" }
Release-Lock
exit 0
'@

function Write-LauncherScript {
    $target = Join-Path $InstallDir $LauncherName
    $header = @(
        '# OpsBench launcher, written by the OpsBench installer (running the installer again rewrites it).',
        '# Usage: powershell -File OpsBench.ps1 [start|stop]',
        "param([string]`$Action = 'start')",
        "`$OpsBenchHome = $(Quote-Ps $InstallDir)",
        "`$Runtime = $(Quote-Ps $script:RuntimeKind)",
        "`$Support = $(Quote-Ps $Support)",
        "`$FallbackHost = $(Quote-Ps $DefaultPublicHost)",
        '',
        '# The computer id (the same recipe as the installer and the OpsBench app).',
        ('function Get-OpsBenchMachineId {' + ${function:Get-OpsBenchMachineId}.ToString() + '}'),
        ''
    ) -join "`r`n"
    # UTF-8 with a byte order mark: Windows PowerShell 5.1 reads a BOM-less file as the ANSI code page.
    [IO.File]::WriteAllText($target, ($header -replace "`r?`n", "`r`n") + "`r`n" + ($LauncherBody -replace "`r?`n", "`r`n"), (New-Object System.Text.UTF8Encoding($true)))
}

# A shortcut that runs the launcher with no console window. $action = start|stop.
function New-OpsBenchShortcut ($path, $action, $description) {
    $shell = New-Object -ComObject WScript.Shell
    $lnk = $shell.CreateShortcut($path)
    $lnk.TargetPath = Join-Path $env:SystemRoot "System32\WindowsPowerShell\v1.0\powershell.exe"
    $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $InstallDir $LauncherName)`" $action"
    $lnk.WorkingDirectory = $InstallDir
    $lnk.WindowStyle = 7
    $lnk.Description = $description
    $ico = Join-Path $InstallDir "OpsBench.ico"
    if (Test-Path $ico) { $lnk.IconLocation = "$ico,0" }
    $lnk.Save()
    Note "Shortcut: $path"
}

# The three shortcuts this installer makes. A folder Windows could not name (an empty path) is left out.
function Get-ShortcutPaths {
    $out = @()
    if ($StartMenuDir) { $out += (Join-Path $StartMenuDir "OpsBench.lnk"); $out += (Join-Path $StartMenuDir "Stop OpsBench.lnk") }
    if ($DesktopDir) { $out += (Join-Path $DesktopDir "OpsBench.lnk") }
    return $out
}

# Is this shortcut one of ours (it runs our launcher)?
function Test-OurShortcut ($path) {
    if (-not (Test-Path $path)) { return $false }
    try {
        $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
        return ($lnk.Arguments -like "*$LauncherName*")
    } catch { return $false }
}

function Install-Launcher {
    Note "Adding OpsBench to the Start menu and the Desktop"
    try { Invoke-WebRequest -UseBasicParsing -Uri "$Raw/OpsBench.ico" -OutFile (Join-Path $InstallDir "OpsBench.ico") } catch { }
    Write-LauncherScript
    # Each shortcut on its own: Windows may refuse one folder (the Desktop under "controlled folder
    # access", for example) and still allow the others.
    if ($StartMenuDir) {
        Invoke-Optional "Adding OpsBench to the Start menu" {
            New-Item -ItemType Directory -Force -Path $StartMenuDir | Out-Null
            New-OpsBenchShortcut (Join-Path $StartMenuDir "OpsBench.lnk") 'start' 'Start OpsBench and open it in your browser'
        }
        Invoke-Optional "Adding Stop OpsBench to the Start menu" {
            New-OpsBenchShortcut (Join-Path $StartMenuDir "Stop OpsBench.lnk") 'stop' 'Stop OpsBench (your progress is kept)'
        }
    } else {
        Warn "Windows did not say where the Start menu folder is, so no shortcut was added there. OpsBench itself is not affected."
    }
    if ($DesktopDir -and (Test-Path $DesktopDir)) {
        Invoke-Optional "Adding OpsBench to the Desktop" {
            New-OpsBenchShortcut (Join-Path $DesktopDir "OpsBench.lnk") 'start' 'Start OpsBench and open it in your browser'
        }
    }
}

# ---- start at login ----------------------------------------------------------------------------

function Find-Rdctl {
    $c = Get-Command rdctl -ErrorAction SilentlyContinue
    if ($c) { return $c.Path }
    @(
        (Join-Path $env:LOCALAPPDATA "Programs\Rancher Desktop\resources\resources\win32\bin\rdctl.exe"),
        (Join-Path $env:ProgramFiles "Rancher Desktop\resources\resources\win32\bin\rdctl.exe")
    ) | Where-Object { Test-Path $_ } | Select-Object -First 1
}

function Get-RancherAutoStart ($rd) {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    try {
        $json = (& $rd list-settings 2>$null | Out-String)
        $v = ($json | ConvertFrom-Json).application.autoStart
        if ($v -eq $true) { return 'true' }
        if ($v -eq $false) { return 'false' }
    } catch { }
    return ''
}

function Enable-RancherStartAtLogin {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    $rd = Find-Rdctl
    if (-not $rd) {
        $script:LoginReport = "Not changed: Rancher Desktop's rdctl tool was not found. To have OpsBench come back by itself after a restart, turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login."
        return
    }
    switch (Get-RancherAutoStart $rd) {
        'true' { $script:LoginReport = "Rancher Desktop already starts when you log in, and OpsBench starts with it." }
        'false' {
            & $rd set --application.auto-start=true 2>&1 | Out-Null
            if ((Get-RancherAutoStart $rd) -eq 'true') {
                Add-State 'RANCHER_AUTOSTART' '1'
                $script:LoginReport = "Turned on: Rancher Desktop now starts when you log in, and OpsBench starts with it (change it in Rancher Desktop, Preferences, Application, Behavior)."
            } else {
                $script:LoginReport = "Not changed: Rancher Desktop did not accept the setting. Turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login, or open OpsBench after a restart."
            }
        }
        default { $script:LoginReport = "Not changed: Rancher Desktop's settings could not be read. Turn on Rancher Desktop, Preferences, Application, Behavior, Automatically start at login, or open OpsBench after a restart." }
    }
}

# Docker Desktop keeps "Start Docker Desktop when you sign in" in its own settings file, which has no
# documented way to be changed from outside, so the file is only READ. When the setting is not on,
# OpsBench adds its own shortcut to Docker Desktop in your Startup folder, which the uninstaller removes.
function Enable-DockerDesktopStartAtLogin {
    $settings = $DockerSettingsOverride
    if (-not $settings) {
        $settings = @((Join-Path $env:APPDATA "Docker\settings-store.json"), (Join-Path $env:APPDATA "Docker\settings.json")) |
            Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if ($settings -and (Test-Path $settings)) {
        try {
            $s = Get-Content $settings -Raw | ConvertFrom-Json
            if ($s.AutoStart -eq $true -or $s.autoStart -eq $true) {
                $script:LoginReport = "Docker Desktop already starts when you sign in, and OpsBench starts with it."
                return
            }
        } catch { }
    }
    $exe = Get-DockerDesktopExe
    if (-not $exe) {
        $script:LoginReport = "Not changed: Docker Desktop was not found. Open OpsBench after a restart."
        return
    }
    New-Item -ItemType Directory -Force -Path $StartupDir | Out-Null
    $path = Join-Path $StartupDir $StartupShortcutName
    $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
    $lnk.TargetPath = $exe
    $lnk.WindowStyle = 7
    $lnk.Description = "Starts Docker Desktop for OpsBench (added by the OpsBench installer)"
    $lnk.Save()
    Add-State 'STARTUP_SHORTCUT' $path
    $script:LoginReport = "Turned on: Docker Desktop now starts when you sign in (a shortcut named '$StartupShortcutName' in your Startup folder), and OpsBench starts with it."
}

function Enable-StartAtLogin {
    Note "Making OpsBench come back after a restart"
    if ($script:RuntimeKind -eq 'rancher') { Enable-RancherStartAtLogin } else { Enable-DockerDesktopStartAtLogin }
    Note "After a restart: $($script:LoginReport)"
}

# The closing summary: at most four short lines. Everything else (why this address, the login item,
# the folder, the copy of the progress, how to uninstall) goes to the install log.
function Finish {
    Note "Address chosen: $($script:FinalUrl) ($($script:NameReason); $($script:PortReason))."
    if ($script:FinalUrl -like '*opsbench.localhost*') {
        Note "($($script:FinalUrl -replace 'opsbench\.localhost', 'localhost') works too.)"
    }
    Note "From now on: open OpsBench from the Start menu or the Desktop. It starts everything and opens your browser. 'Stop OpsBench' in the Start menu stops it; your progress is kept."
    if (-not $script:LoginReport) { $script:LoginReport = "Not changed. Open OpsBench from the Start menu after a restart." }
    Note "After a restart: $($script:LoginReport)"
    Note "OpsBench's folder: $InstallDir"
    if ($script:BackupFile) { Note "A copy of your progress from before the clean-up: $($script:BackupFile)" }
    if ($script:LicenseNote) { Note "Licence: $($script:LicenseNote)" }
    if ($script:AccountNote) { Note "Account: $($script:AccountNote)" }
    if ($InstallDir -eq $NewDefaultDir -or $InstallDir -eq $LegacyDir) {
        Note ("To remove OpsBench later, run in PowerShell: " + $TlsPrefix + "`$env:DEVOPS_LABS_UNINSTALL = '1'; irm $Raw/install.ps1 | iex")
    } else {
        Note ("To remove OpsBench later, run in PowerShell: " + $TlsPrefix + "`$env:DEVOPS_LABS_HOME = $(Quote-Ps $InstallDir); `$env:DEVOPS_LABS_UNINSTALL = '1'; irm $Raw/install.ps1 | iex")
    }
    Show-Line ""
    Say "OpsBench is ready."
    Show-Line "    Open it from the Start menu or the Desktop, or go to $($script:FinalUrl)"
    if ($script:LicenseNote) { Show-Line "    OpsBench will ask for your licence key when it opens." }
    if ($script:AccountNote) { Show-Line "    $($script:AccountNote)" }
    Show-Line "    Install log: $($script:RunLog)"
    # Auto-open the URL unless the user opted out. On Windows, Start-Process
    # with a URL hands off to the default browser via the shell.
    if (-not $env:DEVOPS_LABS_NO_BROWSER) {
        try { Start-Process $script:FinalUrl | Out-Null } catch { }
    }
}

# ---- uninstall ---------------------------------------------------------------------------------

# Does <dir>\backups (a real folder, not a link) hold any saved copy of the progress?
function Test-HasBackups ($dir) {
    $b = Get-Item -LiteralPath (Join-Path $dir 'backups') -Force -ErrorAction SilentlyContinue
    if (-not $b -or -not $b.PSIsContainer -or ($b.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    return (@(Get-ChildItem -LiteralPath $b.FullName -Force -ErrorAction SilentlyContinue).Count -gt 0)
}

function Uninstall-OpsBench {
    # Native tools may write to stderr; under 'Stop' Windows PowerShell 5.1 would end the installer.
    $ErrorActionPreference = 'Continue'
    Say "Removing OpsBench from this computer"
    $auto = ($env:DEVOPS_LABS_AUTO_INSTALL -eq '1')
    if (-not $auto) {
        if (-not (Test-CanPrompt)) { Show-Line "    Nothing was changed (no window to ask you)."; return }
        $ans = Read-Host "    Remove OpsBench (the shortcuts and the login item it turned on)? Your progress is kept unless you also choose to delete it. [y/N]"
        if ($ans -notmatch '^(y|yes)$') { Show-Line "    Nothing was changed."; return }
    }
    $wipe = $false
    $keepBackups = $false
    $savedPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        docker info 2>&1 | Out-Null
        if ($LASTEXITCODE -eq 0 -and (Test-Path (Join-Path $InstallDir "compose.yaml"))) {
            Push-Location $InstallDir
            try {
                if ($env:DEVOPS_LABS_UNINSTALL_DELETE_DATA -eq '1' -or (-not $auto -and (Read-Host "    Also delete your progress and lab files? This cannot be undone. [y/N]") -match '^(y|yes)$')) {
                    $wipe = $true
                    # The saved copies of the progress a clean reinstall made are kept unless the
                    # learner also says to delete them (OPSB-63).
                    if (Test-HasBackups $InstallDir) {
                        $keepBackups = $true
                        if ($env:DEVOPS_LABS_UNINSTALL_DELETE_BACKUPS -eq '1' -or (-not $auto -and (Test-CanPrompt) -and (Read-Host "    Also delete the saved copies of your progress in $(Join-Path $InstallDir 'backups')? [y/N]") -match '^(y|yes)$')) {
                            $keepBackups = $false
                        }
                    }
                    docker compose down -v 2>&1 | Out-Null
                    Ok "Stopped OpsBench and deleted its data."
                } else {
                    docker compose down 2>&1 | Out-Null
                    Note "The progress stays in the volume $DataVolume."; Ok "Stopped OpsBench. Your progress is kept."
                }
            } finally { Pop-Location }
        } elseif (Test-Path (Join-Path $InstallDir "compose.yaml")) {
            # With the runtime down nothing can be stopped, and the container would come back with it.
            Warn "Docker Desktop or Rancher Desktop, which OpsBench runs on, is not running, so OpsBench itself could not be stopped and removed. Start it and run this uninstall again to finish; nothing of your progress was deleted."
        }
    } finally { $ErrorActionPreference = $savedPreference }

    foreach ($p in (Get-ShortcutPaths)) {
        if (Test-OurShortcut $p) { Remove-Item -Force -ErrorAction SilentlyContinue $p; Ok "Removed $p" }
    }
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $InstallDir $LauncherName), (Join-Path $InstallDir "OpsBench.ico")
    Remove-TreeNoFollow (Join-Path $InstallDir ".launcher.lock")

    if (@(Get-HostsMarkedLines).Count -gt 0) {
        $direct = (Test-IsAdmin) -or (Test-CanWriteFile $HostsFile)
        $allow = $false
        if (-not $direct -and -not $auto -and (Test-CanPrompt)) {
            Show-Line "    An older OpsBench added the name $OldHostsName to this computer. Windows will ask you to allow removing it. Press Enter to continue or S to skip."
            $allow = -not ((Read-Host "    ") -match '^(s|skip|n|no)$')
        }
        # The screen says it in plain words; the details (the file and the line) go to the install log.
        if (($direct -or $allow) -and (Invoke-HostsEdit 'remove' $allow)) {
            Note "Removed the OpsBench line from $HostsFile"
            Ok "Removed the name $OldHostsName that an older OpsBench added to this computer."
        } else {
            Note "The OpsBench line in $HostsFile was left. To remove it by hand, delete the line ending in '$HostsMarker'."
            Warn "The name $OldHostsName that an older OpsBench added to this computer was left in place. It does no harm."
        }
    }

    if ((Get-State 'RANCHER_AUTOSTART') -eq '1') {
        $rd = Find-Rdctl
        if ($rd) { & $rd set --application.auto-start=false 2>&1 | Out-Null }
        if ($rd -and (Get-RancherAutoStart $rd) -eq 'false') { Ok "Rancher Desktop no longer starts at login (OpsBench had turned that on)." }
        else { Warn "Could not turn off Rancher Desktop's start at login (Rancher Desktop must be running). Turn it off in Rancher Desktop, Preferences, Application, Behavior." }
    }
    $startup = Get-State 'STARTUP_SHORTCUT'
    if ($startup -and (Test-Path $startup)) { Remove-Item -Force -ErrorAction SilentlyContinue $startup; Ok "Removed the Startup shortcut $startup" }

    $recorded = Get-State 'PUBLIC_HOST'
    if ($recorded -and (Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST') -eq $recorded) { Remove-EnvValue 'DEVOPS_LABS_PUBLIC_HOST' }
    $recorded = Get-State 'ALLOWED_HOST'
    if ($recorded -and -not (Test-HostsMapsOldName)) { Remove-AllowedHost $recorded }
    Remove-Item -Force -ErrorAction SilentlyContinue (Join-Path $InstallDir $StateFileName), (Join-Path $InstallDir "launcher.log"), (Join-Path $InstallDir "launcher.log.previous")
    $own = ($InstallDir.TrimEnd('\', '/') -ne "$env:USERPROFILE".TrimEnd('\', '/')) -and ($InstallDir.TrimEnd('\', '/') -notmatch '^[A-Za-z]:$')
    if ($wipe -and -not $own) {
        # DEVOPS_LABS_HOME pointed at the profile folder or a whole drive: never delete that.
        Warn "$InstallDir is not a folder of its own, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    } elseif ($wipe -and (Test-InSourceCheckout $InstallDir)) {
        # A folder inside a source checkout is someone's project: never delete it.
        Warn "$InstallDir is part of a source checkout, so it was not deleted. Remove OpsBench's files there by hand (compose.yaml, .env, .env.example)."
    } elseif ($wipe -and $keepBackups) {
        # Everything but the backups folder; Remove-TreeNoFollow never follows a link.
        foreach ($c in @(Get-ChildItem -LiteralPath $InstallDir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'backups' })) {
            Remove-TreeNoFollow $c.FullName
        }
        Ok "Removed OpsBench's files from $InstallDir. The saved copies of your progress are kept in $(Join-Path $InstallDir 'backups')."
    } elseif ($wipe) {
        Remove-TreeNoFollow $InstallDir
        Ok "Removed $InstallDir"
    } elseif (Test-Path $InstallDir) {
        Ok "Kept $InstallDir (your licence key and settings), so installing again picks up where you left off."
    }
    Say "OpsBench is removed. Docker Desktop or Rancher Desktop, which it ran on, was left installed."
}


# ---- self-test ---------------------------------------------------------------------------------

# $env:OPSBENCH_SELFTEST = '1' runs the installer's own building blocks on this computer and prints
# PASS or FAIL for each, without installing anything: every file it makes is in a new folder in the
# temporary folder (%TEMP%), which it removes at the end. It reads from GitHub once (to prove the
# download works) and asks docker for its version; it starts, stops and deletes nothing in Docker,
# and never touches the real hosts file, the Start menu or the install folder.
function Invoke-SelfTest {
    $script:StCounts = @{ pass = 0; fail = 0; skip = 0 }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $script:RunLog = Join-Path ([IO.Path]::GetTempPath()) "opsbench-selftest-$stamp.log"
    $work = Join-Path ([IO.Path]::GetTempPath()) "opsbench-selftest-$stamp"
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $savedInstallDir = $script:InstallDir
    $savedHostsFile = $script:HostsFile
    $savedRuntime = $script:RuntimeKind

    function Step ($name, [scriptblock]$body) {
        $r = $null
        try { $r = & $body | Select-Object -Last 1 } catch { $r = "error: $($_.Exception.Message) $($_.InvocationInfo.PositionMessage)" }
        if ($r -eq $true) { $script:StCounts.pass++; Write-RunLog "PASS $name"; Write-Host "PASS  $name" -ForegroundColor Green }
        elseif ("$r".StartsWith('SKIP', [StringComparison]::Ordinal)) { $script:StCounts.skip++; Write-RunLog "SKIP $name ($r)"; Write-Host "SKIP  $name ($r)" -ForegroundColor Yellow }
        else { $script:StCounts.fail++; Write-RunLog "FAIL $name : $r"; Write-Host "FAIL  $name : $r" -ForegroundColor Red }
    }
    function Info ($name, $value) { Write-RunLog "INFO $name : $value"; Write-Host "INFO  ${name}: $value" }

    Show-Line "OpsBench installer self-test (nothing is installed)"
    Info 'powershell' "$($PSVersionTable.PSVersion) $($PSVersionTable.PSEdition)"
    Info 'dotnet' "$([Environment]::Version)"
    Info 'windows' "$([Environment]::OSVersion.VersionString)"
    Info 'tls' "$([Net.ServicePointManager]::SecurityProtocol)"
    Info 'can-ask-questions' "$(Test-CanPrompt)"
    $keys = 'no'
    try { $null = [Console]::KeyAvailable; $keys = 'yes' } catch { }
    Info 'timed-questions-possible' $keys
    Info 'administrator' "$(Test-IsAdmin)"
    try { Info 'execution-policy' "$(Get-ExecutionPolicy)" } catch { }
    Info 'temp-folder' ([IO.Path]::GetTempPath())

    Step 'powershell-is-5.1-or-newer' { $v = $PSVersionTable.PSVersion; ($v.Major -gt 5) -or ($v.Major -eq 5 -and $v.Minor -ge 1) }
    Step 'whole-installer-parsed' { $true }
    Step 'tls-1.2-enabled' { ([int][Net.ServicePointManager]::SecurityProtocol -eq 0) -or (([Net.ServicePointManager]::SecurityProtocol -band [Net.SecurityProtocolType]::Tls12) -ne 0) }

    # The suspected Windows PowerShell 5.1 failure: a native program's stderr under 'Stop'.
    $unguarded = 'no'
    try {
        $ErrorActionPreference = 'Stop'
        if ($script:OnWindows) { cmd.exe /c "echo opsbench-selftest 1>&2" 2>&1 | Out-Null } else { sh -c 'echo opsbench-selftest >&2' 2>&1 | Out-Null }
    } catch { $unguarded = 'yes' }
    Info 'stderr-stops-script-under-Stop' $unguarded
    Step 'native-stderr-guarded' {
        $ErrorActionPreference = 'Stop'
        function Test-Guarded {
            $ErrorActionPreference = 'Continue'
            if ($script:OnWindows) { cmd.exe /c "echo opsbench-selftest 1>&2" 2>&1 | Out-Null } else { sh -c 'echo opsbench-selftest >&2' 2>&1 | Out-Null }
            return $true
        }
        Test-Guarded
    }

    Step 'fail-does-not-exit' {
        $caught = $false
        try { Fail "self-test: this red line is expected" } catch { $caught = $true }
        $ok = $caught -and ($script:FailMessage -eq "self-test: this red line is expected")
        $script:FailMessage = ""
        $ok
    }

    Step 'log-hides-secrets' {
        Add-Secret 'selftest-secret-value-123'
        Write-RunLog "before selftest-secret-value-123 after"
        $t = [IO.File]::ReadAllText($script:RunLog)
        (-not $t.Contains('selftest-secret-value-123')) -and $t.Contains('before [hidden] after')
    }

    Step 'quote-ps' { (Quote-Ps "it's") -eq "'it''s'" }
    Step 'public-url' { ((Get-PublicUrl 'opsbench.localhost' 80) -eq 'http://opsbench.localhost') -and ((Get-PublicUrl 'opsbench.localhost' 8224) -eq 'http://opsbench.localhost:8224') }

    $script:InstallDir = Join-Path $work 'install'
    Step 'env-file-utf8-no-bom' {
        Set-EnvValue 'OPSBENCH_SELFTEST_A' 'one'
        Set-EnvValue 'OPSBENCH_SELFTEST_B' 'two'
        Set-EnvValue 'OPSBENCH_SELFTEST_A' 'three'
        $bytes = [IO.File]::ReadAllBytes((Join-Path $script:InstallDir '.env'))
        $noBom = -not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        $lines = @(Get-Content (Join-Path $script:InstallDir '.env') -Encoding UTF8)
        foreach ($k in 'OPSBENCH_SELFTEST_A', 'OPSBENCH_SELFTEST_B') { [Environment]::SetEnvironmentVariable($k, $null, 'Process') }
        if (-not $noBom) { return "the file starts with a byte order mark" }
        if ($lines.Count -ne 2) { return "expected 2 lines, got $($lines.Count): $($lines -join ' | ')" }
        if ((Get-EnvValue 'OPSBENCH_SELFTEST_A') -ne 'three') { return "read back '$(Get-EnvValue 'OPSBENCH_SELFTEST_A')'" }
        $true
    }
    Step 'env-file-quotes-and-crlf' {
        [IO.File]::WriteAllText((Join-Path $script:InstallDir '.env'), "OPSBENCH_SELFTEST_Q=`"opsbench.localhost`"`r`nOPSBENCH_SELFTEST_P='8224'`r`n")
        ((Get-EnvValue 'OPSBENCH_SELFTEST_Q') -eq 'opsbench.localhost') -and ((Get-EnvValue 'OPSBENCH_SELFTEST_P') -eq '8224')
    }
    Step 'allowed-hosts-add-and-remove' {
        Set-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS' 'my.name'
        Add-AllowedHost 'opsbench.teach'
        Add-AllowedHost 'opsbench.teach'
        $added = Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS'
        Remove-AllowedHost 'opsbench.teach'
        $left = Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS'
        Remove-AllowedHost 'my.name'
        $gone = Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS'
        [Environment]::SetEnvironmentVariable('DEVOPS_LABS_ALLOWED_HOSTS', $null, 'Process')
        if ($added -ne 'my.name,opsbench.teach') { return "after adding twice: '$added'" }
        if ($left -ne 'my.name') { return "after removing: '$left'" }
        if ($gone) { return "after removing the last name: '$gone'" }
        $true
    }
    Step 'hosts-maps-old-name' {
        $saved = $script:HostsFile
        $file = Join-Path $work 'hosts-map'
        $script:HostsFile = $file
        $cases = @(
            @("127.0.0.1 opsbench.teach # OpsBench`r`n", $true),
            @("127.0.0.1`topsbench.teach   # mine`n", $true),
            @("  127.0.0.1 a.test opsbench.teach`n", $true),
            @("# 127.0.0.1 opsbench.teach`n", $false),
            @("10.0.0.1 opsbench.teach`n", $false),
            @("127.0.0.1 xopsbench.teach opsbench.teach.example`n", $false),
            @("127.0.0.1 localhost`n", $false)
        )
        $bad = ""
        foreach ($c in $cases) {
            [IO.File]::WriteAllText($file, $c[0])
            if ((Test-HostsMapsOldName) -ne $c[1]) { $bad = "wrong answer for: $($c[0].Trim())" }
        }
        $script:HostsFile = $saved
        if ($bad) { return $bad }
        $true
    }
    Step 'state-file-keeps-any-letter' {
        $v = "C:\Users\Jos" + [char]0x00E9 + [char]0x4E2D + "\Startup\x.lnk"
        Add-State 'SELFTEST_PATH' $v
        $bytes = [IO.File]::ReadAllBytes((Join-Path $script:InstallDir $StateFileName))
        $noBom = -not ($bytes[0] -eq 0xEF)
        ((Get-State 'SELFTEST_PATH') -eq $v) -and $noBom
    }

    Step 'hosts-edit-add-and-remove' {
        $latin1 = [Text.Encoding]::GetEncoding(28591)
        $orig = [byte[]](@(0xEF, 0xBB, 0xBF) + [byte[]]$latin1.GetBytes("# a comment`r`n127.0.0.1 localhost`r`n10.0.0.9 caf" + [char]0xE9 + " # someone's note`r`n::1 localhost"))
        $file = Join-Path $work 'hosts'
        [IO.File]::WriteAllBytes($file, $orig)
        $script:HostsFile = $file
        if (-not (Invoke-HostsEdit 'add' $false)) { return "the add step did not run or failed (child PowerShell: $(Get-SystemPowerShell))" }
        $after = [IO.File]::ReadAllBytes($file)
        $want = [byte[]]($orig + [byte[]]$latin1.GetBytes("`r`n" + (Get-HostsLine) + "`r`n"))
        if ([Convert]::ToBase64String($after) -ne [Convert]::ToBase64String($want)) { return "after add the file is not the original plus one line" }
        if (-not (Test-HostsHasLine)) { return "the line is not found after add" }
        if (-not (Invoke-HostsEdit 'add' $false)) { return "a second add failed" }
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -ne [Convert]::ToBase64String($want)) { return "a second add changed the file" }
        if (-not (Invoke-HostsEdit 'remove' $false)) { return "the remove step failed" }
        $want2 = [byte[]]($orig + [byte[]]$latin1.GetBytes("`r`n"))
        if ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -ne [Convert]::ToBase64String($want2)) { return "after remove the other lines are not byte for byte as before" }
        $true
    }
    Step 'hosts-edit-command-fits' {
        $cmd = "& { $HostsEditScript } -Mode 'remove' -File $(Quote-Ps $SystemHostsFile) -Line $(Quote-Ps (Get-HostsLine)) -Marker $(Quote-Ps $HostsMarker)"
        $len = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd)).Length
        if ($len -lt 30000) { $true } else { "encoded command is $len characters" }
    }
    $script:HostsFile = $savedHostsFile

    Step 'launcher-written-and-parses' {
        $script:RuntimeKind = 'docker'
        Write-LauncherScript
        $path = Join-Path $script:InstallDir $LauncherName
        $bytes = [IO.File]::ReadAllBytes($path)
        if (-not ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) { return "the launcher has no byte order mark" }
        for ($i = 3; $i -lt $bytes.Length; $i++) { if ($bytes[$i] -gt 127) { return "the launcher has a non-ASCII byte at $i" } }
        $tokens = $null; $errors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$tokens, [ref]$errors)
        if ($errors.Count -gt 0) { return "parse errors: $(($errors | ForEach-Object { "line $($_.Extent.StartLineNumber): $($_.Message)" }) -join '; ')" }
        $true
    }
    Step 'delete-does-not-follow-links' {
        $keep = Join-Path $work 'keep'; $tree = Join-Path $work 'tree'
        New-Item -ItemType Directory -Force -Path $keep, (Join-Path $tree 'sub') | Out-Null
        [IO.File]::WriteAllText((Join-Path $keep 'precious.txt'), 'keep me')
        [IO.File]::WriteAllText((Join-Path $tree 'sub\a.txt'), 'a')
        $link = Join-Path $tree 'link'
        if ($script:OnWindows) { New-Item -ItemType Junction -Path $link -Value $keep | Out-Null } else { New-Item -ItemType SymbolicLink -Path $link -Value $keep | Out-Null }
        if (-not (Test-Path (Join-Path $link 'precious.txt'))) { return "SKIP: the link could not be made" }
        Remove-TreeNoFollow $tree
        if (Test-Path $tree) { return "the folder was not removed" }
        if (-not (Test-Path (Join-Path $keep 'precious.txt'))) { return "the file behind the link was deleted" }
        $true
    }
    Step 'computer-id' {
        if (-not $script:OnWindows) { return "SKIP: not Windows" }
        $a = Get-OpsBenchMachineId
        if (-not $a) { return "the computer id could not be read (MachineGuid)" }
        if ($a -cnotmatch '^[0-9a-f]{64}$') { return "the computer id is not 64 lower case hex characters" }
        if ((Get-OpsBenchMachineId) -cne $a) { return "the computer id changed between two reads" }
        $true
    }
    Step 'json-read' {
        $j = '{"AutoStart": true, "a": {"b": {"c": {"d": [1, 2, {"e": 3}]}}}}' | ConvertFrom-Json
        ($j.AutoStart -eq $true) -and ($j.a.b.c.d[2].e -eq 3)
    }
    # The image clean-up after a download (OPSB-21), against a stand-in for docker defined in this
    # step only (PowerShell finds a function before a program of the same name): nothing in Docker
    # is read or changed.
    Step 'replaced-copies-only' {
        $p = $ImagePrefix
        $script:StubLs = @(
            "${p}api|0|sha256:a1", "${p}workspace-python|1|sha256:b1", "${p}gitea|1|sha256:c1",
            "${p}k3s|1|sha256:f1", "${p}nginx|1|sha256:g1", "${p}old|<none>|sha256:d1",
            "myapp|old|sha256:e1", "myapp|<none>|sha256:e2"
        )
        # Names left on each id after the download; in use: docker refuses to remove it.
        $script:StubNames = @{ 'sha256:a1' = '0'; 'sha256:b1' = '1'; 'sha256:f1' = '0'; 'sha256:d1' = '0'; 'sha256:e1' = '0'; 'sha256:e2' = '0' }
        $script:StubInUse = @('sha256:f1')
        $script:StubCalls = @()
        function docker {
            $a = @($args | ForEach-Object { "$_" })
            $script:StubCalls += ($a -join ' ')
            $global:LASTEXITCODE = 0
            if ($a[0] -eq 'image' -and $a[1] -eq 'ls') { $script:StubLs; return }
            if ($a[0] -eq 'image' -and $a[1] -eq 'inspect') { $script:StubNames[$a[-1]]; return }
            if ($a[0] -eq 'image' -and $a[1] -eq 'rm') { if ($script:StubInUse -contains $a[-1]) { $global:LASTEXITCODE = 1 }; return }
            $global:LASTEXITCODE = 1
        }
        $before = @(Get-OpsBenchImages)
        if ($before.Count -ne 6) { return "Get-OpsBenchImages listed $($before.Count) images, not the 6 OpsBench ones" }
        # The download: api:0, workspace-python:1 and k3s:1 now point at new ids; gitea:1 is unchanged;
        # nginx:1 is gone from the list (its old id is not touched).
        $script:StubLs = @(
            "${p}api|0|sha256:a2", "${p}api|<none>|sha256:a1", "${p}workspace-python|1|sha256:b2",
            "${p}workspace-python|backup|sha256:b1", "${p}gitea|1|sha256:c1", "${p}k3s|1|sha256:f2",
            "${p}k3s|<none>|sha256:f1", "${p}old|<none>|sha256:d1", "myapp|old|sha256:e1", "myapp|<none>|sha256:e2"
        )
        $script:StubCalls = @()
        Remove-ReplacedCopies $before
        $rm = @($script:StubCalls | Where-Object { $_ -like 'image rm *' })
        $want = @('image rm sha256:a1', 'image rm sha256:f1')
        $calls = $script:StubCalls -join ' / '
        Remove-Variable -Scope Script -Name StubLs, StubNames, StubInUse, StubCalls -ErrorAction SilentlyContinue
        if (($rm -join ',') -ne ($want -join ',')) { return "removed '$($rm -join ', ')', expected '$($want -join ', ')'" }
        if ($calls -match '(^|\s)(-f|--force)(\s|$)|prune') { return "force or prune was used: $calls" }
        if ($calls -match 'sha256:e') { return "the learner's own image was looked at: $calls" }
        $t = [IO.File]::ReadAllText($script:RunLog)
        if (-not $t.Contains('Old lab copies: 1 removed, 1 kept')) { return "the log does not count 1 removed, 1 kept" }
        $true
    }
    Step 'choice-3-removes-own-lab-volumes' {
        $savedId = $script:OldInstallId
        $script:OldInstallId = '11111111-2222-3333-4444-555555555555'
        $script:StubCalls = @()
        function docker {
            $a = @($args | ForEach-Object { "$_" })
            $script:StubCalls += ($a -join ' ')
            $global:LASTEXITCODE = 0
            if ($a[0] -eq 'ps') { 'lab1'; return }
            if ($a[0] -eq 'network' -and $a[1] -eq 'ls') { 'net1'; return }
            if ($a[0] -eq 'volume' -and $a[1] -eq 'ls') { 'lab-abc-home'; $DataVolume; return }
        }
        Remove-OwnLabs
        $plain = @($script:StubCalls)
        $script:StubCalls = @()
        Remove-OwnLabs -Networks
        $wipe = @($script:StubCalls)
        Remove-Variable -Scope Script -Name StubCalls -ErrorAction SilentlyContinue
        $script:OldInstallId = $savedId
        $own = "label=$InstallLabel=11111111-2222-3333-4444-555555555555"
        if (@($plain | Where-Object { $_ -like 'volume*' -or $_ -like 'network*' }).Count -gt 0) { return "without -Networks it touched networks or volumes: $($plain -join ' / ')" }
        if (-not ($plain -contains 'rm -f -v lab1')) { return "the lab container was not removed with its unnamed volumes: $($plain -join ' / ')" }
        $ls = @($wipe | Where-Object { $_ -like 'volume ls *' })
        if ($ls.Count -ne 1 -or -not $ls[0].Contains("label=$LabLabel") -or -not $ls[0].Contains($own)) { return "volumes not listed by both labels: $($ls -join ' / ')" }
        $vrm = @($wipe | Where-Object { $_ -like 'volume rm *' })
        if (($vrm -join ',') -ne 'volume rm lab-abc-home') { return "volume removals: '$($vrm -join ', ')'" }
        $true
    }
    Step 'old-app-stopped-for-the-copy' {
        $saved = $script:OldContainers
        $script:OldContainers = @('app1', 'app2')
        $script:StubCalls = @()
        function docker {
            $a = @($args | ForEach-Object { "$_" })
            $script:StubCalls += ($a -join ' ')
            $global:LASTEXITCODE = 0
            if ($a[0] -eq 'ps') { 'app1'; 'other'; return }
        }
        Stop-OldApp
        $stopped = @($script:StoppedForCopy)
        Start-OldApp
        $calls = @($script:StubCalls)
        Remove-Variable -Scope Script -Name StubCalls -ErrorAction SilentlyContinue
        $script:OldContainers = $saved
        if (($stopped -join ',') -ne 'app1') { return "stopped '$($stopped -join ', ')', expected only the running app1" }
        if (-not ($calls -contains 'stop app1') -or -not ($calls -contains 'start app1')) { return "calls: $($calls -join ' / ')" }
        if (@($calls | Where-Object { $_ -like 'rm*' -or $_ -like '*other*' }).Count -gt 0) { return "removed something or touched another container: $($calls -join ' / ')" }
        $true
    }
    # A clean reinstall that stops before the new app is downloaded starts the old app again; once
    # the new app is here, the old one is removed and nothing is started again (OPSB-63). Clear-OldInstall
    # and Remove-DataVolume are stand-ins here, so no shortcut, folder or volume is touched.
    Step 'old-app-back-after-a-failure' {
        $saved = $script:OldContainers; $savedMode = $script:ReinstallMode
        $script:StubCalls = @()
        function docker {
            $a = @($args | ForEach-Object { "$_" })
            $script:StubCalls += ($a -join ' ')
            $global:LASTEXITCODE = 0
        }
        function Clear-OldInstall ($target) { $script:StubCalls += "clear $target" }
        function Remove-DataVolume { $script:StubCalls += 'volume gone' }
        # 1. stopped for the copy, then a failure before the download: started again.
        $script:StoppedForCopy = @('app1'); $script:CleanUpPending = $true; $script:OldAppBack = ''
        Restore-OldApp
        $first = @($script:StubCalls); $back = $script:OldAppBack
        # 2. the download worked: the old app is removed (choice 3: the progress too), and a failure
        # after that starts nothing.
        $script:StubCalls = @()
        $script:StoppedForCopy = @('app1'); $script:CleanUpPending = $true; $script:ReinstallMode = 'wipe'
        Complete-OldCleanUp
        Restore-OldApp
        $second = @($script:StubCalls)
        # 3. an upgrade (nothing pending, nothing stopped): no call at all.
        $script:StubCalls = @()
        $script:CleanUpPending = $false
        Complete-OldCleanUp
        Restore-OldApp
        $third = @($script:StubCalls)
        Remove-Variable -Scope Script -Name StubCalls -ErrorAction SilentlyContinue
        $script:OldContainers = $saved; $script:ReinstallMode = $savedMode
        $script:StoppedForCopy = @(); $script:CleanUpPending = $false; $script:OldAppBack = ''
        if (($first -join ',') -ne 'start app1' -or $back -ne 'yes') { return "after a failure: calls '$($first -join ' / ')', back '$back'" }
        if (($second -join ',') -ne "clear $($script:InstallDir),volume gone") { return "after the download: calls '$($second -join ' / ')'" }
        if ($third.Count -ne 0) { return "an upgrade made calls: $($third -join ' / ')" }
        $true
    }
    # A clean reinstall keeps the port and names the learner set in the old .env, and leaves out the
    # name the old installer added itself (OPSB-63).
    Step 'clean-reinstall-keeps-own-settings' {
        $names = 'DEVOPS_LABS_PORT', 'DEVOPS_LABS_PUBLIC_HOST', 'DEVOPS_LABS_ALLOWED_HOSTS', 'DEVOPS_LABS_LICENSE_KEY', 'GHCR_TOKEN'
        $savedEnv = @{}
        foreach ($n in $names) { $savedEnv[$n] = [Environment]::GetEnvironmentVariable($n, 'Process'); [Environment]::SetEnvironmentVariable($n, $null, 'Process') }
        $savedDir = $script:InstallDir; $savedPort = $script:OldPort; $savedLoaded = $script:LoadedEnvKeys
        $old = Join-Path $work 'carry-old'; $new = Join-Path $work 'carry-new'
        New-Item -ItemType Directory -Force -Path $old, $new | Out-Null
        [IO.File]::WriteAllText((Join-Path $old '.env'), "DEVOPS_LABS_PORT=9123`r`nDEVOPS_LABS_PUBLIC_HOST=mybox.example`r`nDEVOPS_LABS_ALLOWED_HOSTS=a.example,opsbench.teach`r`n")
        [IO.File]::WriteAllText((Join-Path $old $StateFileName), "ALLOWED_HOST=opsbench.teach`n")
        $script:OldPort = ''
        $script:LoadedEnvKeys = @()
        Read-CarryOver $old
        $script:InstallDir = $new
        Write-CarryOver
        $port = Get-EnvValue 'DEVOPS_LABS_PORT'; $pub = Get-EnvValue 'DEVOPS_LABS_PUBLIC_HOST'; $allowed = Get-EnvValue 'DEVOPS_LABS_ALLOWED_HOSTS'
        $logText = [IO.File]::ReadAllText($script:RunLog)
        $script:InstallDir = $savedDir; $script:OldPort = $savedPort; $script:LoadedEnvKeys = $savedLoaded
        $script:CarryPort = ''; $script:CarryPublicHost = ''; $script:CarryAllowedHosts = ''; $script:CarryState = @(); $script:CarryKey = ''; $script:CarryToken = ''
        foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $savedEnv[$n], 'Process') }
        if ($port -ne '9123') { return "port '$port', expected 9123" }
        if ($pub -ne 'mybox.example') { return "name '$pub', expected mybox.example" }
        if ($allowed -ne 'a.example') { return "allowed names '$allowed', expected a.example (opsbench.teach is the old installer's own)" }
        if ($logText.Contains('9123') -or $logText.Contains('mybox.example')) { return "a carried value was written to the log" }
        $true
    }
    # A clean reinstall into the old folder removes only the settings before sign-in, and puts them
    # back when the installer stops before the new app is here; the shortcut target and compose.yaml
    # are never touched (OPSB-63).
    Step 'old-settings-back-after-a-failure' {
        $d = Join-Path $work 'same-folder'
        New-Item -ItemType Directory -Force -Path $d | Out-Null
        $envText = "DEVOPS_LABS_PORT=39123`r`nGHCR_TOKEN=tok-old`r`n"
        [IO.File]::WriteAllText((Join-Path $d '.env'), $envText)
        [IO.File]::WriteAllText((Join-Path $d '.env.example'), "# DEVOPS_LABS_PORT=`r`n")
        [IO.File]::WriteAllText((Join-Path $d 'compose.yaml'), "image: ghcr.io/limanalhassan/devops-labs-api:0 # OLD`n")
        [IO.File]::WriteAllText((Join-Path $d 'OpsBench.ps1'), "# OpsBench launcher, written by the OpsBench installer`n")
        [IO.File]::WriteAllText((Join-Path $d $StateFileName), "PUBLIC_HOST=opsbench.teach`n")
        $savedCarry = $script:CarryKey; $script:CarryKey = ''
        $saved = Save-OldSettings $d
        Remove-OldSettingsFiles $d
        $afterRemove = @(Get-ChildItem -LiteralPath $d -Force | ForEach-Object { $_.Name })
        # The new .env the install writes next, then the failure.
        [IO.File]::WriteAllText((Join-Path $d '.env'), "DEVOPS_LABS_PORT=39999`r`n")
        $script:CleanUpPending = $true; $script:StoppedForCopy = @()
        Restore-OldApp
        $envBack = [IO.File]::ReadAllText((Join-Path $d '.env'))
        $stateBack = Test-Path (Join-Path $d $StateFileName)
        $copyGone = -not (Test-Path (Join-Path $d '.opsbench-before-reinstall'))
        $script:CleanUpPending = $false; $script:CarryKey = $savedCarry; $script:SavedOldSettings = ''
        if (-not $saved) { return "the copy of the old settings could not be made" }
        if ($afterRemove -contains '.env' -or $afterRemove -contains $StateFileName -or $afterRemove -contains '.env.example') { return "settings left before sign-in: $($afterRemove -join ' ')" }
        if (-not ($afterRemove -contains 'compose.yaml') -or -not ($afterRemove -contains 'OpsBench.ps1')) { return "compose.yaml or the launcher was removed before sign-in: $($afterRemove -join ' ')" }
        if ($envBack -ne $envText -or -not $stateBack) { return "the old .env or state file was not put back" }
        if (-not $copyGone) { return "the copy of the old settings was left behind" }
        $true
    }
    Step 'backups-folder-found' {
        $d = Join-Path $work 'with-backups'
        New-Item -ItemType Directory -Force -Path (Join-Path $d 'backups') | Out-Null
        $empty = Test-HasBackups $d
        [IO.File]::WriteAllText((Join-Path (Join-Path $d 'backups') 'opsbench-data-test.tgz'), 'x')
        $full = Test-HasBackups $d
        $none = Test-HasBackups (Join-Path $work 'no-such-folder')
        if ($empty -or -not $full -or $none) { return "empty '$empty', with a copy '$full', missing folder '$none'" }
        $true
    }
    Step 'port-probe' {
        $free = Get-NextFreePort 39200
        if (-not $free) { return "no free port found from 39200" }
        $l = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, [int]$free)
        $l.Start()
        try { $used = Test-PortInUse $free } finally { $l.Stop() }
        if (-not $used) { return "a port in use (127.0.0.1:$free) was reported free" }
        $true
    }
    Step 'health-check-on-closed-port' {
        $free = Get-NextFreePort 39300
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $h = Test-Healthy $free
        if ($h) { return "a closed port answered" }
        if ($sw.Elapsed.TotalSeconds -gt 15) { return "took $([int]$sw.Elapsed.TotalSeconds) s" }
        $true
    }
    Step 'download-from-github' {
        $f = Join-Path $work 'compose.yaml'
        Invoke-WebRequest -UseBasicParsing -Uri "$Raw/compose.yaml" -OutFile $f -TimeoutSec 60
        if ((Get-Item $f).Length -gt 0) { $true } else { "the downloaded file is empty" }
    }
    Step 'shortcut' {
        if (-not $script:OnWindows) { return "SKIP: not Windows" }
        $p = Join-Path $work 'OpsBench test.lnk'
        New-OpsBenchShortcut $p 'start' 'OpsBench self-test shortcut' | Out-Null
        if (-not ((Test-Path $p) -and (Test-OurShortcut $p))) { return "the shortcut was not made or is not recognised" }
        # The folder names must come back letter for letter (a user name with letters outside this
        # Windows' own code page is the case to catch).
        $lnk = (New-Object -ComObject WScript.Shell).CreateShortcut($p)
        $wantPath = Join-Path $script:InstallDir $LauncherName
        if (-not $lnk.Arguments.Contains("`"$wantPath`"")) { return "the launcher path did not survive in the shortcut: $($lnk.Arguments)" }
        if ($lnk.WorkingDirectory -ne $script:InstallDir) { return "the folder did not survive in the shortcut: $($lnk.WorkingDirectory)" }
        $true
    }
    Step 'only-you-can-read-a-file' {
        if (-not $script:OnWindows) { return "SKIP: not Windows" }
        $ErrorActionPreference = 'Continue'
        $f = Join-Path $work 'private.txt'
        [IO.File]::WriteAllText($f, 'x')
        $who = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        icacls $f /grant:r "${who}:(F)" 2>&1 | Out-Null
        $a = $LASTEXITCODE
        icacls $f /inheritance:r 2>&1 | Out-Null
        $b = $LASTEXITCODE
        if ($a -ne 0 -or $b -ne 0) { return "icacls exit codes $a and $b" }
        [IO.File]::ReadAllText($f) -eq 'x'
    }
    Step 'disk-and-memory' {
        if (-not $script:OnWindows) { return "SKIP: not Windows" }
        $d = Get-FreeDiskGb; $m = Get-TotalRamGb
        Info 'free-disk-gb' $d; Info 'memory-gb' $m
        ($d -gt 0) -and ($m -gt 0)
    }
    Step 'docker-answers' {
        $ErrorActionPreference = 'Continue'
        if (-not (Test-Command 'docker')) { return "SKIP: docker is not installed" }
        $v = ((docker version --format '{{.Client.Version}} / {{.Server.Version}}' 2>&1) | ForEach-Object { "$_" } | Out-String).Trim()
        Info 'docker-version' "$v (exit code $LASTEXITCODE)"
        # Does docker write to stderr on this PC? (`docker info` only reads.) Any such line ended the
        # old installer in Windows PowerShell 5.1; a number above 0 here means it happens on this PC.
        $recs = @(docker info 2>&1)
        $code = $LASTEXITCODE
        $errLines = @($recs | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
        Info 'docker-info-exit-code' $code
        Info 'docker-info-stderr-lines' $errLines.Count
        if ($errLines.Count -gt 0) { Info 'docker-info-first-stderr-line' "$($errLines[0])" }
        $true
    }

    $script:InstallDir = $savedInstallDir
    $script:RuntimeKind = $savedRuntime
    Remove-TreeNoFollow $work
    Show-Line ""
    Show-Line "SELF-TEST RESULT: $($script:StCounts.pass) passed, $($script:StCounts.fail) failed, $($script:StCounts.skip) skipped"
    Show-Line "The same lines are in $($script:RunLog). Please send that file (it holds no licence key or access code)."
}

# ---- main --------------------------------------------------------------------------------------

function Invoke-OpsBenchInstall {
    $v = $PSVersionTable.PSVersion
    if ($v.Major -lt 5 -or ($v.Major -eq 5 -and $v.Minor -lt 1)) {
        Fail "This PowerShell is version $v; OpsBench needs Windows PowerShell 5.1 or PowerShell 7. Windows 10 and 11 have 5.1: open 'Windows PowerShell' from the Start menu and run the command there."
    }
    if ($script:EarlyError) { throw $script:EarlyError }
    if ($env:DEVOPS_LABS_UNINSTALL -eq '1') {
        # Cleared first: the switch must not stay set in this PowerShell window and turn a later
        # install into another uninstall.
        $env:DEVOPS_LABS_UNINSTALL = $null
        Uninstall-OpsBench
        return
    }
    Check-Prereqs
    # Before anything starts OpsBench: every `docker compose` below passes the computer id on.
    Set-MachineIdEnv
    Select-ReinstallMode
    Invoke-ReinstallMode
    Login-Ghcr
    Fetch-Files
    Write-Env
    # From here on, a step OpsBench works without never stops the install (Invoke-Optional): the
    # address, tidying old images, the shortcuts, start at login.
    Invoke-Optional "Choosing the address" { Setup-FriendlyName }
    Start-Stack
    if ($script:ReinstallMode -in 'clean', 'wipe') { Invoke-Optional "Removing old OpsBench images" { Remove-UnusedOpsBenchImages } }
    Invoke-Optional "Adding the OpsBench shortcuts" { Install-Launcher }
    Invoke-Optional "Turning on start at login" { Enable-StartAtLogin }
    Finish
}

# Shown on any failure: what went wrong, where the log is, where to get help.
function Show-Failure ($err) {
    Stop-Busy ""
    if (-not $script:FailMessage) {
        # Not one of the installer's own checks but a PowerShell error: the line it happened on is
        # what we need to fix it, so it is shown and logged.
        $msg = "$($err.Exception.Message)"
        Write-RunLog "!!  Unexpected error: $msg"
        Write-RunLog "$($err.InvocationInfo.PositionMessage)"
        Write-RunLog "$($err.ScriptStackTrace)"
        Write-Host ""
        Write-Host "!!  Something went wrong that the installer did not expect: $msg" -ForegroundColor Red
        Write-Host "$($err.InvocationInfo.PositionMessage)"
    }
    Write-Host ""
    Show-Line "    The installer stopped before the end. A stop like this does not delete your saved progress."
    Show-Line "    What happened is written in this file: $($script:RunLog)"
    Show-Line "    Need help? Email $Support and attach that file (it holds no licence key or access code)."
}

$script:RunFailed = $false
if ($env:OPSBENCH_SELFTEST -eq '1') {
    # Cleared first, like the uninstall switch: the next run in this window installs.
    $env:OPSBENCH_SELFTEST = $null
    try { Invoke-SelfTest } finally { $ErrorActionPreference = $script:CallerErrorAction }
} else {
    try {
        Show-Line "OpsBench installer, in PowerShell $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition)) on $([Environment]::OSVersion.VersionString)"
        Show-Line "    This run is logged in $($script:RunLog)"
        Invoke-OpsBenchInstall
    } catch {
        $script:RunFailed = $true
        Show-Failure $_
    } finally {
        # Also after Ctrl+C, which runs this block but not the one above. A no-op after a good install.
        try { Restore-OldApp } catch { }
        $ErrorActionPreference = $script:CallerErrorAction
    }
    if ($script:RunFailed) {
        # Under `irm | iex` the window stays open by itself; when the script was started as a file
        # (or from `powershell -Command`), it would close at once. Either way, wait for Enter.
        if (Test-CanPrompt) { try { [void](Read-Host "    Press Enter to finish") } catch { } }
        # exit (with a failure code) only when this is a script file run by itself (-File, or .\install.ps1):
        # under `iex` it would close the window.
        if ($MyInvocation.MyCommand.CommandType -eq 'ExternalScript') { exit 1 }
    }
}
