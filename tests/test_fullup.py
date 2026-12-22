"""fullup end to end, with every command that could change a system replaced.

PATH holds only stubs and a short list of harmless tools, HOME is a temporary
directory, and the sudo stub never runs anything. So a run cannot update,
notify or prompt on the machine it is tested on.
"""
import json
import os
import shutil
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TOOLS = """bash env cat cp mv rm mkdir mktemp date dirname basename readlink realpath sort comm sed awk grep head
tail tee tr cut wc ls stat sleep timeout flock find id uname true false""".split()
STUBS = {
    "sudo": 'echo "$*" >>"$CASE/sudo"; [[ $* == "-n true" ]] && exit "$(cat "$CASE/sudo-ready" 2>/dev/null || echo 0)"\n'
            '[[ $1 == -v ]] && exit "$(cat "$CASE/sudo-prompt" 2>/dev/null || echo 0)"; exit 0',
    "systemd-inhibit": 'while [[ $1 != -- ]]; do shift; done; shift; exec "$@"',
    "systemd-run": 'echo "$*" >>"$CASE/systemd-run"',
    "systemctl": 'case $* in *show-environment*) echo WAYLAND_DISPLAY=wayland-test ;; esac',
    "loginctl": 'case $* in list-sessions*) echo 1 ;; *Class*) echo user ;; *Type*) echo wayland ;; *Active*) echo yes ;;'
                ' *IdleHint*) cat "$CASE/idle" ;; esac',
    "notify-send": 'echo "$*" >>"$CASE/notify"',
    "mountpoint": "exit 0",
    "df": 'echo header; echo "disk 100 1 ${FREE_KB:-9999999} 1% /"',
    "ping": "exit 0",
    "getent": 'echo "192.0.2.1 STREAM host"',
    "pgrep": "exit 1",
    "pacman": 'case $1 in -Qkk) echo "bash: 10 total files, 0 altered files"; exit 0 ;;'
              ' --config) [[ " $INSTALLED " == *" $4 "* ]] ;; *) exit 0 ;; esac',
    "pacman-conf": "exit 0",
    "paru": 'cat "$CASE/news"; exit 1',
    "gum": "exit 0",
    "xdg-mime": "echo app.desktop",
    "coredumpctl": "echo '[]'",
    "jq": "exit 0",
    "nice": 'shift 2; exec "$@"',
    "ionice": 'shift; exec "$@"',
    "xdg-terminal-exec": "exit 0",
    "clean-system": 'echo "clean-system $*" >>"$CASE/order"',
    "omarchy": 'echo "omarchy $*" >>"$CASE/order"; cat "$CASE/omarchy-says"; exit "$(cat "$CASE/omarchy-rc")"',
}


class Fullup(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.case = Path(tmp.name)
        self.path = self.case / "path"
        self.home = self.case / "home"
        self.path.mkdir()
        for tool in TOOLS:
            (self.path / tool).symlink_to(shutil.which(tool))
        for name, body in STUBS.items():
            self.stub(name, body)
        self.root = self.case / "root"
        self.root.mkdir()
        for part in ("lib", "shims"):
            (self.root / part).symlink_to(REPO / part)
        # bin/ is copied so the clean-system next to it stays off PATH.
        (self.case / "bin").mkdir()
        self.script = Path(shutil.copy(REPO / "bin/fullup", self.case / "bin/fullup"))
        self.state = self.home / ".local/state/fullup"
        self.config = self.home / ".config/fullup"
        self.config.mkdir(parents=True)
        (self.config / "config.env").write_text("RETRY_PAUSE_SECS=0\nOMARCHY_RETRY_PAUSE_SECS=0\n")
        self.power = self.case / "power"
        self.power.mkdir()
        self.put(**{"idle": "no", "news": "", "omarchy-says": "all good", "omarchy-rc": "0"})

    def stub(self, name, body):
        path = self.path / name
        path.write_text(f"#!/bin/bash\n{body}\n")
        path.chmod(0o755)

    def put(self, **files):
        for name, text in files.items():
            (self.case / name).write_text(text + "\n")

    def lines(self, name):
        path = self.case / name
        return path.read_text().splitlines() if path.exists() else []

    def battery(self, percent):
        for name, files in {"BAT0": {"capacity": percent, "type": "Battery"}, "AC": {"online": 0, "type": "Mains"}}.items():
            (self.power / name).mkdir()
            for key, value in files.items():
                (self.power / name / key).write_text(f"{value}\n")

    def env(self, **extra):
        return {"HOME": str(self.home), "CASE": str(self.case), "PATH": str(self.path), "USER": "user",
                "FULLUP_ROOT": str(self.root), "FULLUP_POWER_DIR": str(self.power),
                "OMARCHY_LOG": str(self.case / "omarchy.log"), "XDG_RUNTIME_DIR": str(self.case), **extra}

    def run_it(self, *args, **extra):
        return subprocess.run([self.script, *args], env=self.env(**extra), text=True, timeout=50,
                              stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def status(self):
        return json.loads((self.state / "last.json").read_text())

    def attempt(self):
        return (self.state / "last-attempt").read_text().split("result=")[1].strip()

    def test_full_run(self):
        result = self.run_it()
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.lines("order"), ["omarchy update -y", "clean-system --unattended"])
        self.assertIn(self.status()["status"], ("ok", "ok-with-warnings", "ok+reboot", "ok-with-warnings+reboot"))
        self.assertEqual(self.status()["failures"], [])
        self.assertEqual(self.attempt(), "success")
        self.assertTrue((self.state / "last-pipeline-success").exists())
        self.assertFalse((self.state / "running.pid").exists())

    def test_never_writes_a_sudoers_rule(self):
        self.run_it()
        self.assertTrue(self.lines("sudo"))
        self.assertFalse([line for line in self.lines("sudo") if "sudoers" in line or "NOPASSWD" in line])

    def test_failure_that_exits_zero_is_caught(self):
        self.put(**{"omarchy-says": "Something went wrong during the update"})
        result = self.run_it()
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("failed", self.status()["status"])
        self.assertEqual(self.attempt(), "failed")
        self.assertFalse((self.state / "last-success").exists())
        # A failed core step does not skip the rest.
        self.assertIn("clean-system --unattended", self.lines("order"))

    def test_only_an_aborted_download_is_retried(self):
        self.put(**{"omarchy-rc": "1"})
        self.run_it()
        self.assertEqual(self.lines("order").count("omarchy update -y"), 1)
        self.put(order="", **{"omarchy-says": "failed to retrieve some files\nno packages were upgraded"})
        self.run_it()
        self.assertEqual(self.lines("order").count("omarchy update -y"), 3)

    def test_arch_news_blocks_only_for_installed_packages(self):
        self.put(news="foo >= 2.0 requires manual intervention")
        self.stub("paru", 'cat "$CASE/news"')
        self.assertEqual(self.run_it(INSTALLED="bar").returncode, 0)
        self.put(order="")
        result = self.run_it(INSTALLED="foo")
        self.assertEqual(result.returncode, 1)
        self.assertIn("'foo' needs manual intervention", result.stdout)
        self.assertEqual(self.lines("order"), [""])

    def test_full_disk_stops_before_updating(self):
        self.assertEqual(self.run_it(FREE_KB="1000").returncode, 1)
        self.assertEqual(self.lines("order"), [])

    def test_wrong_password_changes_nothing(self):
        self.put(**{"sudo-ready": "1", "sudo-prompt": "1"})
        self.assertEqual(self.run_it().returncode, 1)
        self.assertEqual(self.run_it("--scheduled").returncode, 0)
        self.assertEqual(self.attempt(), "deferred-no-password")
        self.assertEqual(self.lines("order"), [])

    def test_second_instance_refuses(self):
        self.state.mkdir(parents=True)
        lock = self.state / "fullup.lock"
        holder = subprocess.Popen(["flock", lock, "sleep", "20"])
        self.addCleanup(holder.wait)
        self.addCleanup(holder.kill)
        while subprocess.run(["flock", "-n", lock, "true"]).returncode == 0:
            time.sleep(0.02)
        result = self.run_it()
        self.assertEqual(result.returncode, 1)
        self.assertIn("already running", result.stdout)

    def test_timer_opens_a_terminal_only_when_due_and_present(self):
        self.run_it("--auto")
        self.assertEqual(len(self.lines("systemd-run")), 1)
        self.assertRegex(self.lines("systemd-run")[0], r"-- xdg-terminal-exec \S+/fullup --scheduled$")
        self.assertEqual(self.attempt(), "prompted")
        self.assertEqual(self.lines("order"), [])

        self.put(idle="yes")
        self.run_it("--auto")
        self.assertEqual(self.attempt(), "deferred-idle")

        self.put(idle="no")
        self.battery(20)
        self.run_it("--auto")
        self.assertEqual(self.attempt(), "deferred-battery")

        (self.state / "last-success").write_text(f"{int(time.time())}\n")
        self.run_it("--auto")
        self.assertEqual(self.attempt(), "skipped-not-due")
        self.assertEqual(len(self.lines("systemd-run")), 1)

    def test_sentinel(self):
        watched = self.home / "setting.conf"
        watched.write_text("fixed = yes\n")
        rows = [("holds", "always", f"file_has {watched} 'fixed = yes'"), ("gated", "cmd:no-such-command", "false")]
        table = self.config / "sentinel.tsv"
        table.write_text("# comment\n" + "".join(f"{i}\tref\t{gate}\t{check}\tput it back\n" for i, gate, check in rows))
        result = self.run_it("--sentinel")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("1 hold, 1 skipped, 0 regressed", result.stdout)
        watched.write_text("fixed = no\n")
        result = self.run_it("--sentinel")
        self.assertEqual(result.returncode, 1)
        self.assertIn("regression holds (ref)", result.stdout)
        self.assertIn("put it back", result.stdout)

    def test_package_drift_warns_until_accepted(self):
        def report(*files):
            text = "".join(f"echo 'warning: pkg: {f} (Permissions mismatch)' >&2; " for f in files)
            self.stub("pacman", f"[[ $1 == -Qkk ]] || exit 0; {text} echo 'pkg: 9 total files, {len(files)} altered files'")
            self.stub("sudo", '[[ $1 == -n ]] && shift; case $1 in pacman) exec "$@" ;; esac; exit 0')
        report("/etc/a")
        self.assertIn("recorded 1 entries as the baseline", self.run_it("--health").stdout)
        report("/etc/a", "/etc/b")
        for _ in range(2):
            self.assertIn("1 package file(s) have unaccepted drift", self.run_it("--health").stdout)
        self.assertEqual(self.run_it("--accept-drift").returncode, 0)
        self.assertIn("no unaccepted package-file drift", self.run_it("--health").stdout)

    def test_dry_run_updates_nothing(self):
        result = self.run_it("--dry-run")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.lines("order"), ["clean-system --unattended --dry-run"])
        self.assertEqual(self.lines("sudo"), [])


class GumShim(unittest.TestCase):
    def answer(self, prompt):
        with tempfile.TemporaryDirectory() as home:
            return subprocess.run([REPO / "shims/gum", "confirm", prompt], env={**os.environ, "HOME": home, "XDG_STATE_HOME": home},
                                  capture_output=True).returncode

    def test_answers(self):
        self.assertEqual(self.answer("Migration 12 failed. Skip and continue?"), 0)
        self.assertEqual(self.answer("Linux kernel has been updated. Reboot?"), 1)
        self.assertEqual(self.answer("Replace your config with the new default?"), 1)


class Install(unittest.TestCase):
    def test_keeps_existing_config(self):
        with tempfile.TemporaryDirectory() as home:
            env = {"HOME": home, "PATH": os.environ["PATH"]}
            config = Path(home, ".config/fullup/config.env")
            config.parent.mkdir(parents=True)
            config.write_text("INTERVAL_DAYS=7\n")
            subprocess.run([REPO / "install.sh"], env=env, check=True, capture_output=True)
            self.assertEqual(config.read_text(), "INTERVAL_DAYS=7\n")
            result = subprocess.run([Path(home, ".local/bin/fullup"), "--help"], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
