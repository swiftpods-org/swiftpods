#!/usr/bin/env python3
"""Verify package build isolation and cleanup without invoking the Swift compiler."""

import contextlib
import io
import json
import os
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch

from scripts import package


class PackageStorageTests(unittest.TestCase):
    def setUp(self):
        owner = tempfile.TemporaryDirectory(prefix="swiftpods-package-test-")
        self.addCleanup(owner.cleanup)
        self.workspace = Path(owner.name)
        self.root = self.workspace / "source"
        self.temporary = self.workspace / "temporary"
        self.temporary.mkdir()
        for relative, contents in {
            "README.md": "SwiftPods\n",
            "LICENSE": "MIT\n",
            "docs/Design.md": "Design\n",
            "Sources/swiftpods/main.swift": 'let version = "0.2.0"\n',
        }.items():
            path = self.root / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(contents)
        self.version = "0.2.0"
        self.build_error = None
        self.smoke_error = False
        self.archive_error = False
        self.build_count = 0
        self.original_run = package.run_checked
        self.enterContext(patch.object(package, "ROOT", self.root))
        self.enterContext(patch.object(package.tempfile, "tempdir", str(self.temporary)))
        self.enterContext(patch.dict(os.environ, TMPDIR=str(self.temporary)))
        self.builder = self.enterContext(patch.object(package, "run_checked", side_effect=self.build))

    def build(self, arguments, **options):
        if arguments == ["/usr/bin/xcrun", "--find", "swift"]:
            return subprocess.CompletedProcess(arguments, 0, "/usr/bin/swift\n")
        if arguments[:2] != ["/usr/bin/swift", "build"]:
            return self.original_run(arguments, **options)
        if "--show-bin-path" in arguments:
            scratch = Path(arguments[arguments.index("--scratch-path") + 1])
            return subprocess.CompletedProcess(arguments, 0, str(scratch / "release") + "\n")
        self.build_count += 1
        self.assertEqual(arguments[-2:], ["-Xswiftc", "-warnings-as-errors"])
        self.assertNotIn("-Xcc", arguments)
        self.assertEqual(arguments[arguments.index("-c") + 1], "release")
        scratch = Path(arguments[arguments.index("--scratch-path") + 1])
        self.assertTrue(scratch.is_relative_to(self.temporary))
        build_temporary = Path(options['env']['TMPDIR'])
        self.assertTrue(build_temporary.is_relative_to(self.temporary))
        self.assertEqual(
            options['env'],
            {
                'HOME': str(build_temporary.parent / 'home'),
                'LANG': 'C',
                'LC_ALL': 'C',
                'PATH': '/usr/bin:/bin:/usr/sbin:/sbin',
                'TMPDIR': str(build_temporary),
            },
        )
        (build_temporary / 'compiler-temporary-file').write_text('temporary\n')
        for option in ('--cache-path', '--config-path', '--security-path'):
            directory = Path(arguments[arguments.index(option) + 1])
            self.assertTrue(directory.is_relative_to(self.temporary))
            directory.mkdir()
            (directory / 'compiler-metadata').write_text('temporary\n')
        binary = scratch / "release/swiftpods"
        binary.parent.mkdir(parents=True)
        # The built tool can leave its own temporary files behind.
        binary.write_text(
            f"#!{sys.executable}\nimport json, os, sys, tempfile\n"
            "tempfile.mkstemp(dir=os.environ['TMPDIR'])\n"
            "arguments = sys.argv[1:]\n"
            f"if arguments == ['version', '--json']:\n    print(json.dumps({{'version': {self.version!r}}}))\n"
            f"elif {self.smoke_error!r}:\n    raise SystemExit(65)\n"
            "elif arguments == ['help']:\n    print('Usage: swiftpods <command> [options]')\n"
            "elif arguments[:2] == ['install', '--project-directory']:\n"
            "    import pathlib, tarfile\n"
            "    root = pathlib.Path(arguments[2])\n"
            "    assert root == pathlib.Path(os.environ['CFFIXED_USER_HOME'])\n"
            "    assert root == pathlib.Path.cwd() and (root / 'App.xcodeproj/project.pbxproj').is_file()\n"
            "    with tarfile.open(root / 'Kit.tar.gz') as archive:\n"
            "        data = archive.extractfile('Kit.xcframework/Info.plist').read()\n"
            "    info = root / 'SwiftPods/SwiftPodsBinaries/Artifacts/Kit/Kit.xcframework/Info.plist'\n"
            "    info.parent.mkdir(parents=True)\n"
            f"    info.write_bytes(b'wrong' if {self.archive_error!r} else data)\n"
            "elif arguments[:3] == ['check', '--offline', '--json']:\n"
            "    project = arguments[arguments.index('--project-directory') + 1]\n"
            "    print(json.dumps({'file': os.path.join(project, 'Podfile'), "
            "'packages': [{'name': 'Smoke'}], 'targets': [{'name': 'App'}]}))\n"
            "else:\n    raise SystemExit(64)\n"
        )
        binary.chmod(0o700)
        if self.build_error:
            raise self.build_error

    def run_package(self, *arguments):
        output = io.StringIO()
        with patch.object(sys, "argv", ["package.py", *map(str, arguments)]):
            with contextlib.redirect_stdout(output):
                package.main()
        return output.getvalue()

    def assert_clean(self):
        self.assertEqual(list(self.temporary.iterdir()), [])
        self.assertFalse((self.root / "dist").exists())
        self.assertFalse((self.root / ".build").exists())
        self.assertEqual(os.environ.get("TMPDIR"), str(self.temporary))

    def test_default_build_verifies_the_package_and_removes_all_output(self):
        output = self.run_package()
        self.assertIn("Package verified", output)
        self.assertEqual(self.build_count, 1)
        self.assert_clean()

    def test_corrupt_archive_output_fails_even_when_install_succeeds(self):
        self.archive_error = True
        with self.assertRaisesRegex(RuntimeError, "binary archive installation"):
            self.run_package()
        self.assert_clean()

    def test_explicit_export_keeps_only_the_requested_package(self):
        destination = self.workspace / "export/SwiftPods"
        self.run_package("--destination", destination)
        self.assertEqual(
            sorted(path.relative_to(destination).as_posix() for path in destination.rglob("*")),
            ["LICENSE", "README.md", "bin", "bin/swiftpods"],
        )
        self.assertTrue(os.access(destination / "bin/swiftpods", os.X_OK))
        self.assertEqual(list(destination.parent.iterdir()), [destination])
        self.assert_clean()

    def test_failed_build_removes_partial_compiler_output(self):
        self.build_error = subprocess.CalledProcessError(1, ["swift", "build"])
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_package()
        self.assert_clean()

    def test_interrupted_build_removes_partial_compiler_output(self):
        self.build_error = SystemExit(143)
        with self.assertRaises(SystemExit):
            self.run_package()
        self.assert_clean()

    def test_version_verification_failure_cleans_staging_without_exporting(self):
        self.version = "9.9.9"
        destination = self.workspace / "export/SwiftPods"
        with self.assertRaisesRegex(RuntimeError, "version differs"):
            self.run_package("--destination", destination)
        self.assertFalse(destination.exists())
        self.assertEqual(list(destination.parent.iterdir()), [])
        self.assert_clean()

    def test_existing_destination_is_preserved_without_building(self):
        destination = self.workspace / "existing"
        destination.mkdir()
        marker = destination / "keep.txt"
        marker.write_text("user data\n")
        with self.assertRaisesRegex(RuntimeError, "Destination exists"):
            self.run_package("--destination", destination)
        self.assertEqual(marker.read_text(), "user data\n")
        self.builder.assert_not_called()
        self.assert_clean()

    def test_skipping_smoke_tests_exports_without_running_runtime_probes(self):
        self.smoke_error = True
        destination = self.workspace / "export/SwiftPods"
        self.run_package("--destination", destination, "--skip-smoke-tests")
        self.assertTrue((destination / "bin/swiftpods").is_file())
        self.assert_clean()

    def test_default_build_rejects_failed_runtime_smoke_tests(self):
        self.smoke_error = True
        with self.assertRaises(subprocess.CalledProcessError):
            self.run_package()
        self.assert_clean()

    def test_skipping_smoke_tests_still_rejects_a_wrong_compiled_version(self):
        self.version = "9.9.9"
        destination = self.workspace / "export/SwiftPods"
        with self.assertRaisesRegex(RuntimeError, "version differs"):
            self.run_package("--destination", destination, "--skip-smoke-tests")
        self.assertFalse(destination.exists())
        self.assert_clean()


class PackageCancellationTests(unittest.TestCase):
    def test_sigterm_stops_compiler_descendants_before_removing_temporary_files(self):
        with tempfile.TemporaryDirectory(prefix="swiftpods-package-cancel-") as owner:
            root = Path(owner)
            tools = root / "tools"
            tools.mkdir()
            state = root / "descendant.json"
            compiler = tools / "swift"
            child = (
                "import json, os, signal, time; "
                "signal.signal(signal.SIGINT, signal.SIG_IGN); "
                "signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                f"state = {str(state)!r}; "
                "open(state + '.pending', 'w').write(json.dumps("
                "{'pid': os.getpid(), 'temporary': os.environ['TMPDIR']})); "
                "os.replace(state + '.pending', state); "
                "time.sleep(60)"
            )
            compiler.write_text(
                f"#!{sys.executable}\nimport subprocess, sys\n"
                f"subprocess.Popen([sys.executable, '-c', {child!r}]).wait()\n"
            )
            compiler.chmod(0o700)
            env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1')
            driver = (
                "from scripts import package; "
                f"package.swift_executable = lambda environment: {str(compiler)!r}; "
                "package.main()"
            )
            descendant = None
            with (root / "package.log").open("wb") as log:
                process = subprocess.Popen(
                    [sys.executable, "-c", driver], cwd=package.ROOT,
                    env=env, stdout=log, stderr=log, start_new_session=True,
                )
                try:
                    deadline = time.monotonic() + 15
                    while not state.exists() and time.monotonic() < deadline:
                        if process.poll() is not None:
                            self.fail((root / "package.log").read_text())
                        time.sleep(0.02)
                    self.assertTrue(state.exists(), "Compiler did not spawn its descendant")
                    descendant = json.loads(state.read_text())
                    process.send_signal(signal.SIGTERM)
                    self.assertEqual(process.wait(timeout=10), 143)
                    status = subprocess.run(
                        ['ps', '-o', 'stat=', '-p', str(descendant['pid'])],
                        capture_output=True, text=True, check=False,
                    ).stdout.strip()
                    self.assertTrue(not status or status.startswith('Z'), status)
                    self.assertFalse(Path(descendant['temporary']).exists())
                finally:
                    if process.poll() is None:
                        process.terminate()
                        try:
                            process.wait(timeout=10)
                        except subprocess.TimeoutExpired:
                            process.kill()
                            process.wait()
                    if descendant:
                        try:
                            os.kill(descendant['pid'], signal.SIGKILL)
                        except ProcessLookupError:
                            pass


if __name__ == "__main__":
    unittest.main()
