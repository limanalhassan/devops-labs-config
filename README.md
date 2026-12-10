# OpsBench

Hands-on labs you run on your own machine. Each lab is a real environment in a disposable container; progress is yours, offline, forever.

**This repo** is where you install OpsBench. The source code is in a private repo; you don't need it.

## Quick install (one liner)

Make sure you have **Docker Desktop** (Mac/Windows) or **Docker Engine** (Linux), 24.0 or newer (on Mac and Linux the installer can install Rancher Desktop for you instead), and about 10 GB of free disk + 8 GB of RAM. Then run the installer that matches your OS and shell, once:

**macOS, Linux, or Windows via WSL2 / Git Bash:**

```bash
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.sh | bash
```

**Windows PowerShell (native):**

```powershell
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
```

Both installers prompt you for your access code (the pull token, hidden input) as they go. No file to create first. When OpsBench opens in your browser, log in with the email address your invitation was sent to. If you'd rather supply the values non-interactively, see [INSTALL.md](INSTALL.md) for the `.env` approach.

Already have a licence key (a long string starting with `eyJ`)? It still works: on the login page press **Use a licence key instead** and paste it. An older version of OpsBench, from before accounts, asks for the key during the install, as it always did.

Both scripts do the same thing:
1. Check prerequisites (Docker running, Compose v2, free disk, free RAM).
2. Ask for the access code (the pull token, one long string from your welcome email) and log in to ghcr.io.
3. Download `compose.yaml` and `.env.example` into `~/opsbench/` (`%USERPROFILE%\opsbench\` on Windows). An older install in `~/devops-labs` stays where it is when you upgrade it.
4. Write `.env` and pick the port (one that needs no number in the address when it can). No licence key is asked for here (see step 6).
5. Choose the address `http://opsbench.localhost` (with the port unless it is 80). Nothing is added to the hosts file and no computer password or "allow changes" prompt is needed. An older install that has `opsbench.teach` in the hosts file keeps working at that name; its launcher moves to `opsbench.localhost`.
6. Pull the app's image (an upgrade also refreshes the lab images already on the computer), start OpsBench, and check `/api/license`. It reads `licensed`, or `logged-out` until you log in in the browser; only an older version that answers `no-key` makes the installer ask for your licence key. Every start, by the installer or by the OpsBench launcher, passes OpsBench a code made from this computer's own id, so your account is tied to this computer. The code is a one-way scramble of the id: the id itself never leaves the computer, and the code is never saved in a file. The app then prepares the remaining lab images in the background. When Docker keeps its sign-in in a credential store (the default of Docker Desktop), where the app cannot read it, the installer pulls every lab image itself instead.
7. Add **OpsBench** and **Stop OpsBench** to your applications (Mac: `~/Applications`; Windows: Start menu and Desktop; Linux: applications menu) and make your container runtime start when you log in, where that can be done safely. The closing lines give the address; what it turned on and why it chose that address are in the install log.

Total time: about a minute to the first screen when the app prepares the labs in the background; longer when the installer fetches every lab itself (see step 6).

## Using OpsBench every day

**Open OpsBench from your applications** (Launchpad or Spotlight on Mac, the Start menu or Desktop on
Windows, the applications menu on Linux). It starts Docker Desktop or Rancher Desktop if needed, starts
OpsBench, waits until it is ready and opens your browser. If something goes wrong it says what in plain
words and where its log is.

**After a restart**, OpsBench comes back by itself once your container runtime starts at login; if it
is not there, open OpsBench from your applications.

**To stop it**, open **Stop OpsBench**. Your progress and lab files stay.

## What you'll need to have been emailed

1. **An invitation to your OpsBench account**: an email sent to your address with a temporary password. You log in with that email address and password the first time OpsBench opens, then choose your own password.
2. **A container registry token**, one long string starting with `github_pat_...`. Shared across customers, rotated every 90 days.
3. The GitHub username to pair with that token: `limanalhassan`.

If you don't have both the invitation and the token, email support@opsbench.fun. (Were you sent a licence key, a long string starting with `eyJ...`, instead of an invitation? It still works, see above.)

## New here? Prefer step-by-step?

- **[QUICKSTART.md](QUICKSTART.md)**: the easiest path, in plain words.
- **[INSTALL.md](INSTALL.md)**: the advanced, manual walkthrough with every detail, and troubleshooting for every failure mode.

## Updating

Run the installer again. It keeps your login (or your licence key, if you use one), your port and your progress, and pulls the new version.
A new PAT lands in your inbox every 90 days as a reminder to update.

## Already have an older version?

Run the installer again, the same way as the first time. When it finds an older OpsBench (even one
whose folder is gone), it asks what you want:

1. **Upgrade and keep everything.** Press Enter for this one. The new version goes over the old one,
   in the same folder, and nothing is lost.
2. **Clean up and install fresh, keeping your progress.** It removes the old OpsBench app, its old
   shortcuts and the files it put in the old folder, then installs fresh into `~/opsbench`
   (`%USERPROFILE%\opsbench` on Windows). Your progress, your login and your licence key (if you have one) stay.
3. **Remove everything and start over.** The same as 2, and it also deletes your progress. It asks
   you to type `DELETE` first.

Before 2 or 3 removes anything, the installer saves a copy of your progress in the `backups` folder
inside the new OpsBench folder, and tells you where. If that copy cannot be made, it stops and
changes nothing. Your progress is kept inside Docker (in a storage area named `devops-labs_data`), not
in the folder, which is why it survives a clean install. If your old licence key no longer works,
OpsBench asks for a new one when it opens: paste it and press **Activate**. With no one at the
keyboard (an unattended install), the installer always takes 1.

## Removing

```bash
curl -fsSL https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.sh | bash -s -- --uninstall
```

```powershell
$env:DEVOPS_LABS_UNINSTALL = '1'; [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://raw.githubusercontent.com/limanalhassan/devops-labs-config/main/install.ps1 | iex
```

This removes the OpsBench apps or shortcuts, the start-at-login the installer turned on and the
`opsbench.teach` hosts line an older version added, and asks before deleting your progress. Docker Desktop or Rancher Desktop stays installed.

## Troubleshooting

See [INSTALL.md](INSTALL.md#troubleshooting). If you're stuck, email support@opsbench.fun with the
file `launcher.log` from the OpsBench folder (`~/opsbench`, or `~/devops-labs` for an older install;
`%USERPROFILE%\opsbench` on Windows). The installer prints the folder at the end. Support may ask for
the output of these advanced commands, run in that folder:

```bash
docker compose ps
docker compose logs api | tail -40
```

## License

Commercial. See the main project's LICENSE. This repo contains only installation assets (compose file, install script, icons, docs); the platform source is proprietary.
