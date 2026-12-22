# fullup

[![CI](https://github.com/tziz0/fullup/actions/workflows/ci.yml/badge.svg)](https://github.com/tziz0/fullup/actions/workflows/ci.yml)

One command that updates everything on an [Omarchy](https://omarchy.org) (Arch Linux)
machine: you type your password once and walk away. It never reboots by itself.

## What a run does

| Step | |
|---|---|
| Preflight | Stops on low disk space, low battery, no network, or a package manager already running |
| Arch news | Shows news you have not seen, and points out posts about packages you have |
| Omarchy update | Omarchy's own update: snapshot, packages, AUR, migrations |
| Flatpak, topgrade, firmware | Everything pacman does not cover |
| DKMS repair | Rebuilds kernel modules that did not survive a kernel update |
| Cleanup | Old package caches, unused runtimes and logs, with limits (`clean-system`) |
| Health checks | Failed services, changed package files, stale kernel modules, and more |
| Sentinel | Checks that your past fixes are still in place |

It ends with a summary, a notification, and advice on whether to reboot and why.

The **sentinel** is the part I would miss most. After fixing something, you add one line to
`sentinel.tsv`: what to check, and how to repair it. Every later run tells you if an
update quietly undid it.

## Options

```bash
fullup                      # update now
fullup --dry-run            # check and say what would happen
fullup --status             # last run, next run
fullup --install-schedule   # ask every two weeks
```

`fullup --help` lists the rest.

A scheduled run opens a terminal and waits for your password. It does this only if you are
at the machine, and asks again later if you do not answer. It adds no passwordless sudo
rule: a rule that lets a script in your home directory run as root would give root to
anything that can edit that script.

## Install

Needs Omarchy. topgrade, fwupd and flatpak are used if they are there.

```bash
./install.sh
fullup --doctor
```

Settings are in `~/.config/fullup/config.env`. Scripts in
`~/.config/fullup/hooks/post-success.d/` run after a good update.

## Limits

- It answers questions for you with safe defaults, so optional migrations are declined and
  package conflicts make the step fail. Read the summary.
- It is only as unattended as pacman. If the Arch news asks for a manual step, do that
  first.
- `shims/` holds stand-ins for `gum`, `pacman` and `yay` that apply only inside a run.
  They depend on how Omarchy's scripts call those programs, so an Omarchy change can break
  them.

## Tests

```bash
python -m unittest discover -s tests -v
```

Every command that would change the system is replaced by a stand-in. This version has not
yet done a real update from start to finish: it is a cleaned-up copy of the script I use,
and only that one has.

---

Taken from my own machine, with settings specific to it removed. Built with the help of
AI coding assistants. MIT license.
