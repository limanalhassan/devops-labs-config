# Quickstart (the easy way)

**Install once, then open OpsBench like any other app.** No files to edit; the installer asks you for
everything it needs. After this, you never need a terminal or a folder to use OpsBench.

## 1. Install Docker Desktop (or let the installer do it)

OpsBench runs its labs in containers, so it needs Docker Desktop or Rancher Desktop. If you have
neither, the macOS and Linux installer offers to install Rancher Desktop for you (free, open source).
On Windows, install Docker Desktop first. To install Docker Desktop yourself:

- Mac: https://www.docker.com/products/docker-desktop/ (pick the Apple Silicon or Intel installer)
- Windows: https://www.docker.com/products/docker-desktop/
- Linux: https://docs.docker.com/engine/install/

## 2. Run the installer (one time)

Open a terminal (Terminal on Mac, PowerShell on Windows, any shell on Linux) and run **one** of these:

**macOS, Linux, or Windows (Git Bash / WSL2):**
```bash
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.sh | bash
```

**Windows (PowerShell, native):**
```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
```

Paste it into **Windows PowerShell** (in the Start menu; every Windows 10 and 11 has it) or PowerShell 7,
as one line. The first part only switches on the secure connection GitHub needs.

The installer will:

1. Check your computer and start Docker Desktop or Rancher Desktop if needed.
2. Ask you for your **access code** (`github_pat_...` in your email). Hidden as you type.
3. Ask you for your **licence key** (`eyJ...`). Visible so you can confirm the paste.
4. Finish setting up the short address `http://opsbench.teach`. On a Mac or Linux you are asked for
   your computer password once ("Enter your computer password to finish setting up OpsBench"; your
   computer checks it, the installer never sees it); on Windows one "allow changes" prompt appears.
   If that cannot be done, the installer carries on and OpsBench opens at `http://opsbench.localhost`
   instead.
5. Get OpsBench ready, start it and open it in your browser. Your labs are then prepared in the
   background while you learn (the lab you open first is prepared first). On some computers the
   installer prepares all your labs itself before it opens OpsBench; that takes longer, and the line
   on screen then reads "Getting OpsBench and all its labs ready (this can take a while)...".
6. Put **OpsBench** and **Stop OpsBench** in your applications, and make OpsBench come back after a
   restart where that can be done safely.

At the end it shows four lines at most: that OpsBench is ready, how to open it, (only when needed)
that OpsBench will ask for your licence key when it opens, and where the install log is. Everything
else it did (the address and why, what it turned on, the folder, how to uninstall) is in that log.

> **Where do the two values come from?** Both are in the welcome email you received. The first (`eyJ...`) is your licence key. The second (`github_pat_...`) is your access code.

If the installer stops, it says why, and names a log file: `install.log` in your OpsBench folder, or
`opsbench-install-<date>.log` in your temporary folder when it stopped early. The window stays open.
Email that file to support@opsbench.fun; it never holds your licence key or access code.

## 3. Open OpsBench

From now on, open OpsBench the way you open any app. **The OpsBench icon is the way in:**

- **Mac:** Launchpad, Spotlight (press Cmd+Space and type OpsBench), or the Applications folder in
  your home folder.
- **Windows:** the Start menu, or the OpsBench icon on your Desktop.
- **Linux:** your applications menu.

OpsBench starts everything it needs (Docker Desktop or Rancher Desktop too) and opens your browser
when it is ready. The first start after turning on the computer can take a few minutes; a message
says "OpsBench is starting" while you wait.

Typing the address yourself also works, as long as you type it with `http://` in front (for example
`http://opsbench.localhost`, with the port the installer showed if it has one). Without `http://`, some
browsers search the web for it instead.

**After a restart** nothing is needed: the container runtime starts when you log in (the installer
turned that on where it safely could, and said so), and OpsBench starts with it. If OpsBench is not
there yet, open it from your applications and it starts itself.

**To stop OpsBench**, open **Stop OpsBench**. Your progress is kept. Open OpsBench again whenever you
want to carry on.

A new licence key later on goes into the app itself: open the licence dialog, paste it and press
**Activate**.

---

## FAQ

**Can I pre-fill the values instead of being prompted?** Yes. Create a file at `~/opsbench/.env` (`%USERPROFILE%\opsbench\.env` on Windows) with these two lines before running the installer:

```ini
DEVOPS_LABS_LICENSE_KEY=<your eyJ... key>
GHCR_TOKEN=<your github_pat_... token>
```

The installer will skip the prompts for any value it finds in that file. Useful for scripted or unattended installs.

**I don't have an email with the two values.** Email support@opsbench.fun.

**Can I run everything inside a company VPN / proxy / firewall?** Yes, as long as Docker can reach `ghcr.io` and the installer can reach `raw.githubusercontent.com`. If your IT blocks either, ask them to allow those two hostnames.

**I want to update to the latest version.** Run the installer again (step 2). It keeps your key, your
port and your progress.

**I already have an older version.** Run the installer again (step 2). It asks you to pick one of
three: **1** upgrade and keep everything (press Enter), **2** clean up the old install and install
fresh while keeping your progress, or **3** remove everything, your progress too, and start over (you
type `DELETE` to confirm). Before 2 or 3 removes anything it saves a copy of your progress in the
`backups` folder inside the OpsBench folder and tells you where. Your progress is kept inside Docker,
not in the folder, so it is found even if the old folder is gone. If your old licence key no longer
works, OpsBench asks for the new one when it opens.

**I want to remove OpsBench.** Run the installer with `--uninstall`. It removes the OpsBench apps or
shortcuts, the friendly name and the start-at-login it turned on, and asks before deleting your
progress:

```bash
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.sh | bash -s -- --uninstall
```

```powershell
$env:DEVOPS_LABS_UNINSTALL = '1'; [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
```

**Something's not working.** OpsBench shows a message in plain words. If it keeps happening, email
support@opsbench.fun and attach the file `launcher.log` from the OpsBench folder (`~/opsbench` on
Mac and Linux, `%USERPROFILE%\opsbench` on Windows, or `devops-labs` instead of `opsbench` for an older
install); the message tells you where it is.
[INSTALL.md](INSTALL.md#troubleshooting) has more help.

## Advanced (only if support asks you to)

These commands do by hand what the OpsBench app does for you. Run them in the OpsBench folder
(`cd ~/opsbench`, or `cd ~/devops-labs` for an older install):

```
docker compose stop      # what Stop OpsBench does
docker compose up -d     # what OpsBench does when it starts
docker compose ps
docker compose logs api | tail -40
```
