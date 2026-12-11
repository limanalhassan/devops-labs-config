# Installing OpsBench

For most people the one-liner in [README.md](README.md) (or the plain-words [QUICKSTART.md](QUICKSTART.md))
is all there is: run the installer once, then **open OpsBench from your applications**. The first three
sections below explain what the installer sets up. Everything from "Advanced: manual install" on is for
people who want to do each step by hand.

## Opening OpsBench, restarts and stopping

The installer adds two apps:

| | Mac | Windows | Linux |
|---|---|---|---|
| **OpsBench** | `~/Applications/OpsBench.app` (Launchpad, Spotlight) | Start menu and Desktop | applications menu |
| **Stop OpsBench** | `~/Applications/Stop OpsBench.app` | Start menu | applications menu |

Opening **OpsBench** starts Docker Desktop or Rancher Desktop if it is not running (with an "OpsBench is
starting" message), starts the OpsBench container, waits until it answers and opens your browser. Every
wait has a time limit; if something fails you get a message in plain words with support@opsbench.fun and
the place of its log, `launcher.log` in the OpsBench folder.

**After a restart:** the installer turns on "start at login" for your container runtime where that can be
done safely, and tells you what it did:

- Rancher Desktop: its own setting (`rdctl set --application.auto-start=true`), turned off again by the
  uninstaller if the installer turned it on.
- Docker Desktop on Mac and Windows: its settings file is only read, never changed. If start at login is
  off, the installer adds its own login item that opens Docker Desktop (Mac: a LaunchAgent named
  `fun.opsbench.runtime-at-login`; Windows: a shortcut named `OpsBench runtime` in your Startup folder).
- Docker Desktop on Linux: `systemctl --user enable docker-desktop`. Docker Engine on Linux usually starts
  with the computer already; turning that on needs administrator rights, so the installer only says so.

The OpsBench container restarts with the runtime by itself. After **Stop OpsBench** it stays stopped until
you open OpsBench again.

## The address: name and port

OpsBench is published on this computer only (`127.0.0.1`), never on your network.

- **Name.** OpsBench opens at `http://opsbench.localhost`, with the port after it when the port is
  not 80. Names ending in `.localhost` reach your own computer by themselves in Chrome, Edge and
  Firefox, so the installer changes nothing on your computer for the name, and the name needs no
  computer password and no administrator rights. Safari and the other browsers built on Apple's
  WebKit do not open `.localhost` names: when one of them is your Mac's default browser, the installer
  and the OpsBench app open `http://localhost` (with the port) instead. `http://localhost` with your
  port works in every browser.
- **An older install at `http://opsbench.teach`.** Older versions added the name `opsbench.teach` to
  the hosts file (a line ending in `# OpsBench`). Upgrading leaves that line in place and OpsBench
  keeps answering at that name, but only while the line is there: if you delete it, the next run of
  the installer stops OpsBench answering at `opsbench.teach`. The OpsBench app and the installer's
  closing lines move to `http://opsbench.localhost`. Removing OpsBench removes the line (see below).
- **Port.** A new install tries port 80 first, so the address needs no port number. If something else
  uses port 80, or your container runtime does not allow it, it uses 8224, or the next free port after
  it. It never stops or changes whatever already uses port 80. An existing install keeps the port in its
  `.env` (for example 8090).
- Always type the address with `http://` in front (for example `http://opsbench.localhost:8224`).
  Without `http://` a browser may search for it instead. The OpsBench app always opens the right
  address.

## Removing OpsBench

```bash
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.sh | bash -s -- --uninstall
```

```powershell
$env:DEVOPS_LABS_UNINSTALL = '1'; [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
```

It stops OpsBench, removes the OpsBench apps or shortcuts and the start at login it turned on (only
what it turned on), and asks before deleting your progress. If you say yes, the saved copies of your
progress in the `backups` folder are still kept, unless you also say yes when it asks about them.
When an older version added the
`# OpsBench` line to the hosts file, it removes that line too; that one step asks for your computer
password (or shows one Windows "allow changes" prompt) when the system needs it, and you can skip
it. Docker Desktop or Rancher Desktop stays installed.

## Already have an older version?

Run the installer again, the same way as the first time. When it finds an older OpsBench (even one
whose folder is gone), it asks what you want:

1. **Upgrade and keep everything.** Press Enter for this one. The new version goes over the old one,
   in the same folder, and nothing is lost.
2. **Clean up and install fresh, keeping your progress.** It removes the old OpsBench app, its old
   shortcuts and the files it put in the old folder, then installs fresh into `~/opsbench`
   (`%USERPROFILE%\opsbench` on Windows). Your progress and licence stay, and so do a port or names
   you set yourself in the old `.env`.
3. **Remove everything and start over.** The same as 2, and it also deletes your progress. It asks
   you to type `DELETE` first.

Before 2 or 3 removes anything, the installer saves a copy of your progress in the `backups` folder
inside the new OpsBench folder, and tells you where. If that copy cannot be made, it stops and
changes nothing. The old app is only stopped while the copy is made; it is removed after the new
version has been downloaded, and if the installer stops before that, the old app is started again. Your progress is kept inside Docker (in a storage area named `devops-labs_data`), not
in the folder, which is why it survives a clean install. If your old licence key no longer works,
OpsBench asks for a new one when it opens: paste it and press **Activate**. With no one at the
keyboard (an unattended install), the installer always takes 1.

The installer finds the old app through Docker's own labels (the Docker project `devops-labs`), so it
works whatever folder the old install was made from. A clean-up only ever touches OpsBench's own
things: the app container, the lab containers that this OpsBench started (they carry its own id, so
the labs of a second OpsBench on the same computer stay), older copies of the images the new version
uses (only the `ghcr.io/limanalhassan/devops-labs-*` names listed in the new `compose.yaml`, never by
force, so an image in use stays), the OpsBench apps or shortcuts and login item, and the files an
OpsBench installer put in the old folder. If the old folder holds anything else, the folder and those
other files stay. Your other containers, images and volumes are never touched. The old port is kept
when the old app showed one. If the saved pull token (the "access code") has expired, the installer
asks for the newest one. The copy of your progress is a `.tgz` file only you can read; the section
[Putting a saved copy of your progress back](#putting-a-saved-copy-of-your-progress-back-advanced)
shows how to use it, or email support@opsbench.fun and we will help.

# Advanced: manual install

The rest of this file does by hand what the installer does. You do not need it if you used the installer.

## Prerequisites

- A Mac, Linux box or Windows machine with **at least 16 GB of RAM** and 20 GB of free disk.
- **Docker Desktop** (Mac/Windows) or **Docker Engine** (Linux), 24.0 or newer:
  ```bash
  docker --version
  docker compose version
  ```
- The **Docker** and **Kubernetes** labs give each learner their own Docker engine or one-node
  Kubernetes cluster, which runs as a **privileged** container inside that lab. It is separate from
  your own Docker and clusters: it cannot see your containers, images or kubeconfig, and it is removed
  when the lab ends. The lesson page says when a lab runs privileged containers.

## What you've been emailed

| Item | Looks like | Purpose |
|---|---|---|
| **Invitation** | an email to your address with a temporary password | Your OpsBench account. You log in with that email address in the browser, then choose your own password. The account works on one computer. |
| **Pull token** (PAT) | `github_pat_11A...` (one long string) | Lets your machine `docker pull` the private container images. |
| **GHCR username** | `limanalhassan` | Paired with the pull token for `docker login`. |
| **License key** (older, optional) | `eyJjdXN0b21lciI6IkFjbWUi...` (one long base64 string) | Sent before accounts existed. It still works until its own end date; you do not need one if you have an invitation. |

Keep the password and the token in a password manager. Don't paste them in Slack, email replies, or screenshots.

## Step 1: sign in to the image registry

```bash
docker login ghcr.io -u limanalhassan
```

When prompted for a password, paste the **pull token** (`github_pat_...`). Expect:

```
Login Succeeded
```

If you get `denied`: your token is wrong, expired, or doesn't have `read:packages`. Email support@opsbench.fun to double-check.

## Step 2: get the stack definition

Create an install folder and drop in the two files:

```bash
mkdir -p ~/opsbench && cd ~/opsbench
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/compose.yaml  -o compose.yaml
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/.env.example  -o .env.example
```

## Step 3: configure your `.env`

```bash
cp .env.example .env
```

Open `.env` in your editor and add the port:

```ini
DEVOPS_LABS_PORT=8090
```

With an OpsBench account, that is all: you log in in the browser (step 5). If you use a **license
key** instead (the `eyJ...` string), paste it after `DEVOPS_LABS_LICENSE_KEY=`:

```ini
DEVOPS_LABS_LICENSE_KEY=eyJjdXN0b21lciI6...<the_full_string_no_quotes>
```

Two notes:

- **One line**, no quotes around the key, no line breaks in the middle. If your email client wrapped the key across two lines, un-wrap it.
- The `DEVOPS_LABS_PORT` line is yours to add (the installer picks a port by itself; by hand you
  choose one). Use another number if 8090 is already in use on your machine. OpsBench is published on
  this computer only (`127.0.0.1`), whatever the port.

Lock the file so other users on this machine can't read it:

```bash
chmod 600 .env
```

## Step 4: pull and start

An OpsBench account is tied to one computer, so OpsBench needs this computer's id each time it
starts, in the variable `OPSBENCH_MACHINE_ID`. The installer and the OpsBench app set it for you; by
hand, set it in the same terminal before `docker compose up -d`, every time. It is a one-way scramble
(SHA-256) of the computer's own id, so the id itself never leaves the computer. Never put it in
`.env`. With a license key instead of an account you can skip it.

macOS:

```bash
export OPSBENCH_MACHINE_ID=$(printf 'opsbench:%s' "$(ioreg -rd1 -c IOPlatformExpertDevice | awk -F'"' '/IOPlatformUUID/{print $4}')" | shasum -a 256 | cut -d' ' -f1)
```

Linux:

```bash
export OPSBENCH_MACHINE_ID=$(printf 'opsbench:%s' "$(cat /etc/machine-id)" | sha256sum | cut -d' ' -f1)
```

Windows PowerShell:

```powershell
$raw = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid.Trim()
$env:OPSBENCH_MACHINE_ID = -join ([Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes("opsbench:$raw")) | ForEach-Object { $_.ToString('x2') })
```

Then:

```bash
docker compose pull
docker compose up -d
docker compose ps
```

The first pull downloads about 500 MB. When `ps` shows the api container as `Up`, open your browser at:

```
http://opsbench.localhost:8090
```

(or whatever port you set; with port 80, leave the port out). `http://localhost:8090` opens the same app.
Names ending in `.localhost` reach your own computer by themselves, with no network and no setup, in
Chrome, Edge and Firefox. Safari does not open `.localhost` names: in Safari use `http://localhost:8090`
(the installer and the OpsBench app open that address for you when Safari is your default browser).

**A licence key that arrives later** (a renewal, or another track): open the licence dialog in the app
(the licence button at the bottom of the sidebar), paste the key and press **Activate**. No file editing
and no restart. A key pasted in the app is used instead of the one in `.env`.

## Step 5: log in, and confirm it took effect

With an account, the page asks you to log in: use the email address your invitation was sent to and
the temporary password in that email, then choose your own password. With a license key instead,
press **Use a licence key instead** on that page (or put the key in `.env`, step 3).

```bash
curl -s http://localhost:8090/api/license
```

Before you log in, `kind` is `logged-out`. After you log in (or with a license key), the expected shape is:

```json
{
  "kind": "licensed",
  "customer": "Your Organisation",
  "expires_on": "2027-12-31",
  "features": ["labs", "api"],
  "seats": null,
  "warning": null
}
```

If `kind` is something other than `licensed`, see Troubleshooting below.

## Updating

OpsBench looks for a newer version once a day when there is internet (and when you press **Check for
updates** in Settings). It never updates by itself: a line at the top of the page says "Update
available", shows what is new, and offers an **Update** button. Press it when it suits you; any open
lab ends first and your progress is kept. When the button cannot update your copy (a pinned version,
or a release that needs the installer), the line shows the installer command instead.

The other way: run the installer again. It keeps your login (or your key), port and progress.

A new PAT lands in your inbox roughly every 90 days. When it does, replace your Docker login by hand:

```bash
docker login ghcr.io -u limanalhassan
# paste the new PAT when prompted
docker compose pull
docker compose up -d
```

With an account, set `OPSBENCH_MACHINE_ID` first (step 4), or open OpsBench from its app afterwards.
That's it. Your login, or your license key, keeps working across updates (a key until its own expiry date).

## Pinning a specific version

By default `compose.yaml` floats to `:0` (any `0.x` release). To pin to an exact version, add to `.env`:

```ini
DEVOPS_LABS_VERSION=0.1.3
```

Then `docker compose up -d`. You'll stay on `0.1.3` until you change the pin.

## Stopping and resuming (advanced)

**Stop OpsBench** and **OpsBench** in your applications do this for you. By hand, in the OpsBench folder
(`~/opsbench`, or `~/devops-labs` for an older install):

```bash
docker compose stop     # pauses, keeps your data
docker compose start    # resumes
docker compose down     # removes containers, keeps data in volumes
docker compose down -v  # wipes everything, including your lab progress
```

## Putting a saved copy of your progress back (advanced)

A clean reinstall (choice 2 or 3 above) saves a copy of your progress first, in the `backups` folder
inside the OpsBench folder, named `opsbench-data-<date>.tgz`. You only need this section if you want
that copy back, for example after choice 3. Putting it back replaces the progress OpsBench has now
with the progress in the copy, so read all the steps first. If you are unsure, email
support@opsbench.fun.

Mac and Linux, in the OpsBench folder (replace the file name with yours):

```bash
cd ~/opsbench
tar -tzf backups/opsbench-data-<date>.tgz    # the copy can be read: it lists progress.db and more
docker compose stop                          # stop OpsBench first

# 1. Empty what OpsBench has now. This deletes the current progress.
docker run --rm --pull never --network none --user 0:0 \
  -v devops-labs_data:/data \
  --entrypoint find ghcr.io/limanalhassan/devops-labs-api:0 /data -mindepth 1 -delete

# 2. Put the copy back.
docker run --rm --pull never --network none --user 0:0 \
  -v devops-labs_data:/data -v "$PWD/backups:/backup:ro" \
  --entrypoint tar ghcr.io/limanalhassan/devops-labs-api:0 -xzf /backup/opsbench-data-<date>.tgz -C /data

docker compose up -d                         # start OpsBench again
```

Windows (PowerShell), in `%USERPROFILE%\opsbench`: the same commands, each on one line, with
`"${PWD}\backups:/backup:ro"` in place of `"$PWD/backups:/backup:ro"`.

Both `docker run` lines use the OpsBench image already on your computer (`--pull never`), with no
network, and touch nothing but OpsBench's own storage area `devops-labs_data` and, read-only, the
`backups` folder. If you pinned a version, use that tag instead of `:0`. If step 2 fails, run it
again; your copy in `backups` is never changed.

## Troubleshooting

### The installer stopped

It says why in plain words and names a log file of the run: `install.log` in the install folder
(`~/opsbench`, `%USERPROFILE%\opsbench` on Windows), or `opsbench-install-<date>.log` in the temporary
folder (`%TEMP%` on Windows) when it stopped before that folder was made. Email that file to
support@opsbench.fun; it holds the installer's messages only, never the licence key or the pull token.
On Windows the window stays open until you press Enter. "Your access code was not accepted" means the
pull token is wrong, cut short or expired (they are replaced every 90 days): paste the newest one
from your email when the installer asks, or put it in `.env` as `GHCR_TOKEN=`.

### What the installer shows, and what it fetches

The screen shows a few plain lines; every detail (versions, the address and why, ports, the login
item, the folder, the engine's own output) is in the install log. A new install fetches only the
OpsBench app; the app then prepares the lab images in the background, the lab you open first. An
upgrade also brings the lab images that are already on the computer up to the new version before
the new app starts, so a lab never runs on an old image (the app's own update check, a minute after
it starts and then daily, catches anything that could not be fetched then).

The app can fetch lab images only when Docker keeps its sign-in in `~/.docker/config.json`, the one
file the app can read. Docker Desktop and Rancher Desktop usually keep it in the system's keychain
or credential store instead (`"credsStore"` in that file). The installer looks at the file, and when
the app could not sign in it fetches every lab image itself during the install, as older versions
did: the install takes longer ("Getting OpsBench and all its labs ready..."), and every lab is there
when it ends. `DEVOPS_LABS_PRELOAD_LABS=1` in front of the command asks for the same on any computer.

### OpsBench says Docker Desktop or Rancher Desktop did not start

Open Docker Desktop or Rancher Desktop yourself, wait until it says it is running, then open OpsBench
again. The first start after installing a runtime can ask you questions (accept the defaults). On Linux
with Docker Engine, start Docker (`sudo systemctl start docker`) or restart the computer.

### OpsBench did not answer in time

Open OpsBench again: a cold start after an update can be slow. If it happens again, email
support@opsbench.fun and attach `launcher.log` from the OpsBench folder.

### The address opens a search page, or nothing

Type the address with `http://` in front, or open OpsBench from your applications. In Safari, use
`http://localhost` with your port: Safari does not open `.localhost` names.

### `kind: logged-out`: not logged in yet

Normal on a new install. Open OpsBench and log in with the email address your invitation was sent to.
After `Your sign-in has run out`, log in again with your email and password.

### `kind: no-computer-id`: OpsBench was started without this computer's id

The page says "Start OpsBench from the OpsBench app". OpsBench was started some other way (for
example `docker compose up -d` by hand), so it does not know which computer it is on. Open OpsBench
from its app (the launcher, Start menu or Desktop) once; by hand, set `OPSBENCH_MACHINE_ID` first
(step 4). If the installer or the app also said "This computer's id could not be read", email
support@opsbench.fun with `launcher.log` or the install log.

### `kind: on-another-computer`: your account is used on another computer

An account works on one computer. The page offers **Move my account to this computer** (once); after that, email
support@opsbench.fun to move it again.

### `kind: activation-pending`: waiting for the internet

You logged in while offline. Connect to the internet; the page carries on by itself.

### `kind: no-key`: no license key was read

This version of OpsBench has no account login, or logging in is not possible here. It shows a screen
asking for a key. Paste your key there and press **Activate**: that is all it needs. If you prefer the
`.env` file:

- Your `.env` is not in the OpsBench folder (`~/opsbench/`, where `compose.yaml` lives).
- You set the key *after* the container started. Fix: `docker compose down && docker compose up -d`.

### `kind: refused`: the key was read but cannot be used

- The key is pasted with hidden line breaks (common from email). Open the key in a plain text editor and confirm it's one line.
- The key was issued for an older version of OpsBench. Keys from before this version no longer work: email support@opsbench.fun for a new one.

### `kind: expired-blocked`: the licence has ended

There are no grace days: the day after the expiry date the licence stops.
Every page returns 503 and the app shows the licence screen. Email support@opsbench.fun for a renewed license key, paste it on that screen and press **Activate** (no restart needed).

### I changed the key in `.env` but the app still shows the old one

A key pasted in the app is saved and is used instead of the one in `.env`, also after a restart. Paste
the new key in the app (the licence screen, or the licence button at the bottom of the sidebar). To go
back to the key in `.env`, delete the saved one; the app notices within a minute:

```bash
cd ~/opsbench && docker compose exec api rm /data/license.key
```

### The browser shows `unknown host name`

OpsBench answers only at `opsbench.localhost`, `localhost` and `127.0.0.1` (with your port), plus
`opsbench.teach` on an older install that has it. If you reach it under another name (a name you
added to your hosts file yourself, an SSH tunnel under another name), add that name to `.env` and
restart:

```
DEVOPS_LABS_ALLOWED_HOSTS=my-name.example
```

### `denied: denied` when pulling images

```bash
docker logout ghcr.io
docker login ghcr.io -u limanalhassan
# paste the current PAT
```

If `denied` persists, your PAT is either wrong, expired, or doesn't have `read:packages` on the OpsBench packages. Email support@opsbench.fun.

### Port already in use

```
Error response from daemon: Ports are not available: bind for 127.0.0.1:8090 failed
```

Pick a free port by editing `DEVOPS_LABS_PORT` in `.env`, then open OpsBench again (or, by hand,
`docker compose up -d`).

### I need to move the install to a different machine

An OpsBench account is tied to one computer: install OpsBench on the new machine, log in there, and
press **Move my account to this computer** (you can do this once; after that, email support@opsbench.fun). A
license key is not machine-bound: copy `~/opsbench/` (its `compose.yaml`, `.env`, and Docker volumes) to the new machine and `docker compose up -d`. For the volumes, use `docker volume ls` + `docker volume export` or just let the new machine start from scratch; your progress currently lives in the local database inside the data volume.

## Support

Issues, renewals, feature requests: email **support@opsbench.fun**.

Please attach `launcher.log` from the OpsBench folder, and if you can, include:

```bash
docker compose ps
curl -s http://localhost:8090/api/license
docker compose logs api | tail -40
```

in your message. That's enough for a first-pass diagnosis.
