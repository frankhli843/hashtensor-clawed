import os
import pathlib
import subprocess
import tempfile
import unittest

SOURCE = pathlib.Path(__file__).resolve().parents[1] / "scripts/ccli.sh"


class ClaudeHostPolicyTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = pathlib.Path(self.tmp.name)
        self.home = self.root / "home"
        self.bin = self.root / "bin"
        self.bin.mkdir()
        (self.bin / "bash").symlink_to("/bin/bash")
        (self.home / ".local/bin").mkdir(parents=True)
        (self.home / ".nvm").mkdir()
        (self.home / ".nvm/nvm.sh").write_text(":\n")
        # Broken original executable is the production failure trigger.
        (self.home / ".local/bin/claude").symlink_to("/missing/claude")
        self.log = self.root / "calls"
        self.stub("id", "printf '1000\\n'")
        self.stub("openclaw", "exit 0")
        # Every production writer reachable from ccli.sh is intercepted.
        for name in ("npm", "nvm", "ln", "useradd", "mkdir", "cp", "chown",
                     "setfacl", "chmod", "su", "pkill", "sleep", "systemctl"):
            self.stub(name, "printf '%s\\n' " + name + " >> \"$CALLS\"; exit 99")
        self.stub("curl", "printf 'curl\\n' >> \"$CALLS\"; printf 'exit 0\\n'")

    def stub(self, name, body):
        p = self.bin / name
        p.write_text("#!/bin/bash\n" + body + "\n")
        p.chmod(0o700)

    def run_source(self, interactive=True, suffix="", source=None):
        env = {"HOME": str(self.home), "PATH": str(self.bin),
               "CALLS": str(self.log), "TERM": "dumb"}
        cmd = 'source "$1"; ' + (suffix or ":")
        return subprocess.run(["/bin/bash", "--noprofile", "--norc",
                               "-ic" if interactive else "-c", cmd,
                               "test", str(source or SOURCE)], env=env,
                              text=True, capture_output=True, timeout=5)

    def disable(self):
        marker = self.home / ".config/clawed/disable-claude"
        marker.parent.mkdir(parents=True)
        marker.touch(mode=0o600)

    def calls(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def test_original_interactive_failure_control_reaches_installer(self):
        original = subprocess.check_output(
            ["git", "show", "7c60139:scripts/ccli.sh"], cwd=SOURCE.parents[1], text=True)
        p = self.root / "original.sh"
        p.write_text(original)
        self.disable()
        self.assertEqual(self.run_source(source=p).returncode, 0)
        self.assertEqual(self.calls(), ["curl"])

    def test_policy_blocks_missing_executable_and_repeated_source(self):
        self.disable()
        result = self.run_source(suffix='source "$1"; install_claude_code')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls(), [])

    def test_policy_blocks_ccli_before_credential_or_permission_writers(self):
        self.disable()
        result = self.run_source(suffix="ccli --version")
        self.assertEqual(result.returncode, 126, result.stderr)
        self.assertIn("disabled by host policy", result.stderr)
        self.assertEqual(self.calls(), [])

    def test_noninteractive_still_never_installs(self):
        self.assertEqual(self.run_source(interactive=False).returncode, 0)
        self.assertEqual(self.calls(), [])

    def test_enabled_interactive_retains_install_behavior(self):
        self.assertEqual(self.run_source().returncode, 0)
        self.assertEqual(self.calls(), ["curl"])


if __name__ == "__main__":
    unittest.main()
