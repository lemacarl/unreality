#!/usr/bin/env python3
"""Compiler-based backstop for the UnrealityCore import allow-lists.

The SwiftLint rule `core_no_os_imports` is a regex and can be fooled (for
example by `import /* c */ AppKit`). This check asks the Swift compiler
instead, so it sees exactly what the build sees:

1. Direct imports: `swiftc -scan-dependencies` over Sources/UnrealityCore
   lists the module's direct dependencies (Swift and Clang modules, after
   `#if` evaluation, comments ignored). Every one must also be a direct
   dependency of a probe file that imports only the allow-listed modules
   (so the compiler's implicit imports such as Swift and _Concurrency are
   accepted without hard-coding them).
2. Loaded modules: the `-emit-loaded-module-trace` of the core must be a
   subset of the probe's trace.

Both run for the debug (-DDEBUG -Onone) and release (-O) compilation
conditions SwiftPM uses. The allow-list is read from the
`core_no_os_imports` rule in .swiftlint.yml, so there is one list.

The core's tests (Tests/UnrealityCoreTests) get check 1 (direct imports)
against the `core_tests_no_os_imports` allow-list, which adds UnrealityCore
and Testing. UnrealityCore is resolved from SwiftPM's built modules and
Testing from the macOS platform's developer frameworks. Check 2 is skipped
for the tests: Swift Testing itself loads far more than Foundation, so the
loaded-module closure says nothing about what the tests import.

Package dependencies on the allow-list (GRDB) are resolved from the
modules SwiftPM built, so run `swift build` first. The module directory is
`$(swift build --show-bin-path)/Modules` unless --modules-dir is given.
Clang module maps of package dependencies (GRDB's GRDBSQLite shim) are
taken from the checkouts SwiftPM resolved next to that bin path.

Usage: python3 scripts/ci/check-core-imports.py [--modules-dir DIR]
       [--checkouts-dir DIR] [REPO_ROOT]
"""

import json
import os
import platform
import re
import subprocess
import sys
import tempfile

# Each checked module: its sources, the SwiftLint rule holding its
# allow-list, whether the loaded-module trace is compared too, and the hint
# printed on a violation.
TARGETS = [
    {
        "module": "UnrealityCore",
        "dir": os.path.join("Sources", "UnrealityCore"),
        "rule": "core_no_os_imports",
        "loaded": True,
        "hint": "Put OS integrations behind a protocol in UnrealityPlatform (ADR 0001).",
    },
    {
        "module": "UnrealityCoreTests",
        "dir": os.path.join("Tests", "UnrealityCoreTests"),
        "rule": "core_tests_no_os_imports",
        "loaded": False,
        "hint": "Core tests use fakes and the core's API, not OS frameworks or GRDB.",
    },
]
# SwiftPM passes -package-name (the root package identity) so `package`
# access level declarations type-check; any fixed value works here because
# all core files are compiled together.
PACKAGE_NAME = "unreality"
# Hard-coded mirror of the compilation conditions SwiftPM uses. If
# Package.swift gives UnrealityCore swiftSettings (.define, unsafeFlags,
# enableUpcomingFeature, ...), mirror them here too, or `#if` blocks guarded
# by them are not checked.
CONFIGS = {
    "debug": ["-Onone", "-DSWIFT_PACKAGE", "-DDEBUG"],
    "release": ["-O", "-DSWIFT_PACKAGE"],
}


def error(message):
    print(f"::error::{message}")


def allow_list(root, rule):
    """Module names from the negative lookahead of a SwiftLint rule."""
    with open(os.path.join(root, ".swiftlint.yml"), encoding="utf-8") as handle:
        text = handle.read()
    block = re.search(
        r"^  " + rule + r":\n((?:    .*\n|\s*\n)+)", text, re.MULTILINE
    )
    if not block:
        raise SystemExit(f"::error::Rule {rule} not found in .swiftlint.yml")
    lookahead = re.search(r"\(\?!\(\?:([A-Za-z0-9_|]+)\)", block.group(1))
    if not lookahead:
        raise SystemExit(f"::error::Could not read the allow-list of {rule}")
    return lookahead.group(1).split("|")


def deployment_target(root):
    with open(os.path.join(root, "Package.swift"), encoding="utf-8") as handle:
        match = re.search(r"\.macOS\(\.v(\d+)(?:_(\d+))?\)", handle.read())
    if not match:
        raise SystemExit("::error::No .macOS(.vN) platform in Package.swift")
    return f"{match.group(1)}.{match.group(2) or 0}"


def swiftc(args):
    result = subprocess.run(
        ["xcrun", "swiftc", *args], capture_output=True, text=True, check=False
    )
    if result.returncode != 0:
        sys.stderr.write(result.stdout + result.stderr)
        raise SystemExit(f"::error::swiftc failed: {' '.join(args[:3])} ... "
                         "(package modules such as GRDB need `swift build` first)")


def direct_dependencies(base, module, sources, out):
    swiftc(["-scan-dependencies", "-whole-module-optimization", "-module-name", module,
            *base, *sources, "-o", out])
    with open(out, encoding="utf-8") as handle:
        graph = json.load(handle)
    modules = graph["modules"]
    for index in range(0, len(modules), 2):
        if modules[index].get("swift") == module:
            deps = modules[index + 1].get("directDependencies", [])
            return {name for dep in deps for name in dep.values()}
    raise SystemExit(f"::error::{module} missing from the dependency scan")


def loaded_modules(base, module, sources, out):
    swiftc(
        [
            "-typecheck",
            "-parse-as-library",
            "-whole-module-optimization",
            "-module-name",
            module,
            *base,
            *sources,
            "-emit-loaded-module-trace",
            "-emit-loaded-module-trace-path",
            out,
        ]
    )
    with open(out, encoding="utf-8") as handle:
        trace = json.load(handle)
    names = {entry["name"] for entry in trace.get("swiftmodulesDetailedInfo", [])}
    if not names:
        names = {
            os.path.basename(path).split(".")[0] for path in trace["swiftmodules"]
        }
    return names


def package_search_flags(root, modules_dir, checkouts_dir):
    """-I for SwiftPM's built modules, -fmodule-map-file for dependency shims."""
    if modules_dir is None or checkouts_dir is None:
        bin_path = subprocess.run(
            ["swift", "build", "--show-bin-path"],
            cwd=root, capture_output=True, text=True, check=True,
        ).stdout.strip()
        modules_dir = modules_dir or os.path.join(bin_path, "Modules")
        scratch = os.path.dirname(os.path.dirname(bin_path))
        checkouts_dir = checkouts_dir or os.path.join(scratch, "checkouts")
    flags = []
    if os.path.isdir(modules_dir):
        flags += ["-I", modules_dir]
    if os.path.isdir(checkouts_dir):
        for directory, _, names in sorted(os.walk(checkouts_dir)):
            if "module.modulemap" in names and f"{os.sep}Sources{os.sep}" in directory:
                flags += ["-Xcc", "-fmodule-map-file=" + os.path.join(directory, "module.modulemap")]
    return flags, modules_dir


def main():
    args = sys.argv[1:]
    modules_dir = checkouts_dir = None
    while args and args[0] in ("--modules-dir", "--checkouts-dir"):
        if len(args) < 2:
            raise SystemExit(f"::error::{args[0]} needs a directory")
        if args[0] == "--modules-dir":
            modules_dir = os.path.abspath(args[1])
        else:
            checkouts_dir = os.path.abspath(args[1])
        args = args[2:]
    root = os.path.abspath(args[0] if args else os.path.join(
        os.path.dirname(__file__), "..", ".."))
    sdk = subprocess.run(
        ["xcrun", "--sdk", "macosx", "--show-sdk-path"],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    platform_dir = subprocess.run(
        ["xcrun", "--sdk", "macosx", "--show-sdk-platform-path"],
        capture_output=True, text=True, check=True,
    ).stdout.strip()
    # Where SwiftPM finds Swift Testing for test targets.
    testing_search = [
        "-F", os.path.join(platform_dir, "Developer", "Library", "Frameworks"),
        "-I", os.path.join(platform_dir, "Developer", "usr", "lib"),
    ]
    target = f"{platform.machine()}-apple-macos{deployment_target(root)}"
    search, modules_dir = package_search_flags(root, modules_dir, checkouts_dir)
    print(f"Target {target}; package modules from {modules_dir}")

    failures = 0
    with tempfile.TemporaryDirectory() as tmp:
        for spec in TARGETS:
            failures += check_target(root, spec, tmp, sdk, target, search + testing_search)

    if failures:
        sys.exit(1)
    print("UnrealityCore and UnrealityCoreTests imports OK.")


def check_target(root, spec, tmp, sdk, target, search):
    module, rule = spec["module"], spec["rule"]
    probe_module = module + "AllowListProbe"
    source_dir = os.path.join(root, spec["dir"])
    sources = sorted(
        os.path.join(directory, name)
        for directory, _, names in os.walk(source_dir)
        for name in names
        if name.endswith(".swift")
    )
    if not sources:
        raise SystemExit(f"::error::No Swift sources under {source_dir}")
    allowed = allow_list(root, rule)
    print(f"{module}: allow-list ({rule}): {', '.join(allowed)}")

    failures = 0
    probe = os.path.join(tmp, probe_module + ".swift")
    with open(probe, "w", encoding="utf-8") as handle:
        handle.writelines(f"import {name}\n" for name in allowed)

    for config, flags in CONFIGS.items():
        base = ["-sdk", sdk, "-target", target, "-swift-version", "6",
                "-package-name", PACKAGE_NAME, *search, *flags]
        out = os.path.join(tmp, f"{module}-{config}")

        allowed_direct = direct_dependencies(base, probe_module, [probe], out + "-probe.json")
        own_direct = direct_dependencies(base, module, sources, out + ".json")
        extra = sorted(own_direct - allowed_direct - {module})
        if extra:
            failures += 1
            error(f"{module} ({config}) imports modules outside the allow-list: "
                  f"{', '.join(extra)}. {spec['hint']}")
        summary = f"{module} {config}: direct imports {sorted(own_direct)}"

        if spec["loaded"]:
            allowed_loaded = loaded_modules(base, probe_module, [probe], out + "-probe.trace.json")
            own_loaded = loaded_modules(base, module, sources, out + ".trace.json")
            extra = sorted(own_loaded - allowed_loaded - {module})
            if extra:
                failures += 1
                error(f"{module} ({config}) loads modules outside the allow-list's "
                      f"closure: {', '.join(extra)}.")
            summary += f"; {len(own_loaded)} loaded Swift modules"
        print(summary)
    return failures

if __name__ == "__main__":
    main()
