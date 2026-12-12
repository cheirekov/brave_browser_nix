from __future__ import annotations

import pathlib
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
VERIFY = ROOT / "scripts/verify.sh"
REQUIRED_FLAGS = (
    "is_debug=false",
    "dcheck_always_on=false",
    "enable_expensive_dchecks=false",
)


class RecordedReleaseFlagTests(unittest.TestCase):
    def make_result(self, root: pathlib.Path, flags: tuple[str, ...]) -> None:
        (root / "bin").mkdir(parents=True)
        (root / "share/br").mkdir(parents=True)
        (root / "share/applications").mkdir(parents=True)
        executable = root / "bin/br"
        executable.write_text(
            "#!/usr/bin/env bash\n"
            '# verifier fixture: user-data-dir="$profile_root/br"\n'
            "exit 0\n"
        )
        executable.chmod(0o755)
        (root / "share/br/build-args.gn").write_text(
            "enable_tor=false\n"
            "is_official_build=false\n"
            + "".join(f"{flag}\n" for flag in flags)
            + "use_mold=false\ncc_wrapper=\"/stub/compiler\"\n"
        )
        (root / "share/applications/br.desktop").write_text(
            "[Desktop Entry]\n"
            "Type=Application\n"
            "Name=BR\n"
            "Exec=br %U\n"
        )

    def verify(self, root: pathlib.Path) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", VERIFY, root],
            cwd=ROOT,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_accepts_recorded_release_flags(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = pathlib.Path(temporary) / "result"
            self.make_result(root, REQUIRED_FLAGS)
            result = self.verify(root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("package verification: ok", result.stdout)

    def test_rejects_each_missing_or_enabled_release_flag(self) -> None:
        for flag in REQUIRED_FLAGS:
            for recorded in (
                tuple(item for item in REQUIRED_FLAGS if item != flag),
                tuple(
                    f"{item.split('=')[0]}=true" if item == flag else item
                    for item in REQUIRED_FLAGS
                ),
            ):
                with (
                    self.subTest(flag=flag, recorded=recorded),
                    tempfile.TemporaryDirectory() as temporary,
                ):
                    root = pathlib.Path(temporary) / "result"
                    self.make_result(root, recorded)
                    result = self.verify(root)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("recorded GN arguments", result.stderr)


if __name__ == "__main__":
    unittest.main()
