#!/usr/bin/env python3
"""Build and stage an unsigned SwiftPods/ directory; never publishes or installs it."""

import argparse
import hashlib
import io
import json
import os
import shutil
import subprocess
import tarfile
import tempfile
from pathlib import Path

from scripts.support.processes import run_checked, termination_signals
from scripts.support.version import ROOT, source_version


def isolated_build_environment(temporary):
    """Return the complete environment used by xcrun, Swift and package smoke tests."""
    home = temporary.parent / "home"
    home.mkdir(exist_ok=True)
    return {
        "HOME": str(home),
        "LANG": "C",
        "LC_ALL": "C",
        "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        "TMPDIR": str(temporary),
    }


def swift_executable(environment):
    """Resolve Swift through Apple's absolute xcrun instead of the caller's PATH."""
    result = run_checked(
        ["/usr/bin/xcrun", "--find", "swift"],
        env=environment,
        stdout=subprocess.PIPE,
        text=True,
    ).stdout
    lines = result.splitlines()
    if len(lines) != 1:
        raise RuntimeError("xcrun returned an invalid Swift executable path")
    executable = Path(lines[0])
    if (
        not executable.is_absolute()
        or not executable.is_file()
        or not os.access(executable, os.X_OK)
    ):
        raise RuntimeError("xcrun did not return an executable absolute Swift path")
    return str(executable)


def verify_archive_install(binary, environment, temporary):
    """Install a checksum-pinned file URL through the same extractor used for SDKs."""
    with tempfile.TemporaryDirectory(prefix="swiftpods-archive-", dir=temporary) as owner:
        root = Path(owner).resolve()
        project = root / "App.xcodeproj"
        project.mkdir()
        (project / "project.pbxproj").write_text(
            """// !$*UTF8*$!
{
    archiveVersion = 1;
    objectVersion = 56;
    objects = {
        ROOT = {isa = PBXProject; mainGroup = GROUP; targets = (APP,); };
        GROUP = {isa = PBXGroup; children = (); sourceTree = "<group>"; };
        APP = {isa = PBXNativeTarget; name = App; productType = "com.apple.product-type.application";
            buildConfigurationList = CONFIGS; buildPhases = (LINK,); };
        LINK = {isa = PBXFrameworksBuildPhase; files = (); };
        CONFIGS = {isa = XCConfigurationList; buildConfigurations = (DEBUG,); };
        DEBUG = {isa = XCBuildConfiguration; name = Debug; buildSettings = {}; };
    };
    rootObject = ROOT;
}
"""
        )
        archive = root / "Kit.tar.gz"
        contents = b'<plist version="1.0"><dict/></plist>'
        info = tarfile.TarInfo("Kit.xcframework/Info.plist")
        info.size = len(contents)
        with tarfile.open(archive, mode="w:gz") as output:
            output.addfile(info, io.BytesIO(contents))
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        (root / "Podfile").write_text(
            "platform :ios, '15.0'\ntarget 'App' do\n"
            f"  binary 'Kit', url: '{archive.as_uri()}', sha256: '{digest}'\n"
            "end\n"
        )
        # Foundation caches must stay inside the fixture. The only URL is a
        # local file. --offline would require the archive to be cached already.
        run_checked(
            [binary, "install", "--project-directory", root],
            cwd=root,
            env={**environment, "CFFIXED_USER_HOME": str(root)},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            timeout=120,
        )
        installed = root / "SwiftPods/SwiftPodsBinaries/Artifacts/Kit/Kit.xcframework/Info.plist"
        if not installed.is_file() or installed.read_bytes() != contents:
            raise RuntimeError("Packaged CLI failed its binary archive installation smoke test")


def verify_distribution(binary, environment, temporary, *, smoke_tests=True):
    actual = json.loads(
        run_checked(
            [binary, "version", "--json"],
            env=environment,
            stdout=subprocess.PIPE,
        ).stdout
    )
    if actual != {"version": source_version(ROOT)}:
        raise RuntimeError("Compiled CLI version differs from its source version")

    if not smoke_tests:
        return

    help_text = run_checked(
        [binary, "help"],
        env=environment,
        stdout=subprocess.PIPE,
        text=True,
    ).stdout
    if "Usage: swiftpods <command> [options]" not in help_text:
        raise RuntimeError("Compiled CLI did not produce its expected help output")

    verify_archive_install(binary, environment, temporary)

    # Exercise the staged release executable through its CLI, ManifestReader and linked
    # libraries without consulting the network or modifying a real user project.
    with tempfile.TemporaryDirectory(prefix="swiftpods-smoke-", dir=temporary) as owner:
        project = Path(owner) / "Project"
        project.mkdir()
        podfile = project / "Podfile"
        podfile.write_text(
            "platform :ios, '15.0'\n"
            "target 'App' do\n"
            "  spm 'https://example.com/Smoke.git', exact: '1.2.3', products: ['Smoke']\n"
            "end\n"
        )
        manifest = json.loads(
            run_checked(
                [binary, "check", "--offline", "--json", "--project-directory", project],
                env=environment,
                stdout=subprocess.PIPE,
            ).stdout
        )
        if (
            manifest.get("file") != str(podfile)
            or [item.get("name") for item in manifest.get("packages", [])] != ["Smoke"]
            or [item.get("name") for item in manifest.get("targets", [])] != ["App"]
        ):
            raise RuntimeError("Compiled CLI failed its offline Podfile smoke test")


def assemble(destination, scratch, *, smoke_tests=True):
    if destination.exists():
        raise RuntimeError(
            "Destination exists; choose a new destination: " + str(destination)
        )
    build_temporary = scratch.parent / "temporary"
    build_temporary.mkdir(exist_ok=True)
    build_environment = isolated_build_environment(build_temporary)
    swift = swift_executable(build_environment)
    build_command = [
        swift, "build",
        "--scratch-path", str(scratch),
        "--cache-path", str(scratch.parent / "cache"),
        "--config-path", str(scratch.parent / "configuration"),
        "--security-path", str(scratch.parent / "security"),
        "-c", "release",
    ]
    run_checked(
        build_command + ["-Xswiftc", "-warnings-as-errors"],
        cwd=ROOT,
        env=build_environment,
    )
    destination.parent.mkdir(parents=True, exist_ok=True)
    binary_directory = Path(
        run_checked(
            build_command + ["--show-bin-path"],
            cwd=ROOT,
            env=build_environment,
            stdout=subprocess.PIPE,
            text=True,
        ).stdout.strip()
    )
    with tempfile.TemporaryDirectory(
        prefix=".swiftpods-package-", dir=destination.parent
    ) as staging_directory:
        staging = Path(staging_directory) / "SwiftPods"
        (staging / "bin").mkdir(parents=True)
        shutil.copy2(binary_directory / "swiftpods", staging / "bin/swiftpods")
        shutil.copy2(ROOT / "LICENSE", staging / "LICENSE")
        shutil.copy2(ROOT / "README.md", staging / "README.md")
        verify_distribution(
            staging / "bin/swiftpods", build_environment, build_temporary, smoke_tests=smoke_tests
        )
        staging.rename(destination)


@termination_signals()
def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--destination",
        type=Path,
        help="Export the package to this path; otherwise verify it in a temporary directory",
    )
    parser.add_argument(
        "--skip-smoke-tests", action="store_true",
        help="Build and check the version without running runtime smoke tests",
    )
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="swiftpods-package-") as temporary:
        workspace = Path(temporary)
        subprocess_temporary = workspace / "temporary"
        subprocess_temporary.mkdir()
        previous_temporary = os.environ.get("TMPDIR")
        destination = (
            args.destination.resolve() if args.destination else workspace / "SwiftPods"
        )
        try:
            os.environ["TMPDIR"] = str(subprocess_temporary)
            assemble(destination, workspace / "build", smoke_tests=not args.skip_smoke_tests)
        finally:
            if previous_temporary is None:
                os.environ.pop("TMPDIR", None)
            else:
                os.environ["TMPDIR"] = previous_temporary
    if args.destination:
        print(destination / "bin/swiftpods")
    else:
        print("Package verified; temporary build files removed")


if __name__ == "__main__":
    main()
