#!/usr/bin/env python3
"""Turns the attachments exported from the UI test result bundles into a screenshot gallery.

Usage: build-gallery.py part <export-dir> <part-dir> <test-outcome>
       build-gallery.py publish <gallery-dir> <commit-sha> <part-dir>...

The full run tests on several machines. Each makes its part: <export-dir> is the output of
`xcrun xcresulttool export attachments` (PNG files plus manifest.json); a second run's export in a
folder inside it (the Reduce Motion run) is taken too. Every screenshot is saved as `<name>.png` (the
attachment name given in ScreenshotTests, scaled to at most 1920 pt wide with `sips`, so `part` is
macOS only), and part.json says which test took which. `publish` puts the parts into one gallery, whose
README.md lists the screenshots per test.
"""
import json
import pathlib
import re
import shutil
import subprocess
import sys


def part(export_dir, part_dir, outcome):
    part_dir.mkdir(parents=True, exist_ok=True)
    tests = {}
    for manifest in [export_dir / "manifest.json"] + sorted(export_dir.glob("*/manifest.json")):
        for test in json.loads(manifest.read_text()):
            # "ScreenshotTests/test02OnboardingAndHome()" -> "test02OnboardingAndHome"
            test_name = re.sub(r"\(\)$", "", test["testIdentifier"].split("/")[-1])
            for item in test["attachments"]:
                if not item["exportedFileName"].endswith(".png"):
                    continue
                # Attachment names come back as "<name>_<index>_<UUID>.png".
                name = item["suggestedHumanReadableName"].split("_")[0]
                subprocess.run(
                    ["sips", "-Z", "1920", str(manifest.parent / item["exportedFileName"]),
                     "--out", str(part_dir / f"{name}.png")],
                    check=True, capture_output=True,
                )
                tests.setdefault(test_name, []).append(name)
    (part_dir / "part.json").write_text(json.dumps({"outcome": outcome, "tests": tests}))
    print(f"{sum(map(len, tests.values()))} screenshots from {len(tests)} tests")


def publish(gallery_dir, sha, part_dirs):
    gallery_dir.mkdir(parents=True, exist_ok=True)
    tests, outcome = {}, "success"
    for part_dir in part_dirs:
        data = json.loads((part_dir / "part.json").read_text())
        if data["outcome"] != "success":
            outcome = "failure"
        for test_name, names in data["tests"].items():
            tests.setdefault(test_name, []).extend(names)
        for picture in part_dir.glob("*.png"):
            shutil.copy(picture, gallery_dir / picture.name)

    if not tests:
        sys.exit("no screenshots in the result bundles")

    lines = [
        "# Antresol for Apple TV: UI screenshots",
        "",
        f"Taken by the `full` CI run (AntresolTVUITests against `scripts/mock-server.py`) "
        f"for commit {sha} on main. UI tests of the plain run: **{outcome}**.",
        "",
        "This branch is rewritten by every full run on main; it always holds the latest set.",
        "",
    ]
    for test_name in sorted(tests):
        lines += [f"## {test_name}", ""]
        for name in sorted(tests[test_name]):
            lines += [f"### {name}", "", f"![{name}]({name}.png)", ""]
    (gallery_dir / "README.md").write_text("\n".join(lines))
    print(f"{sum(map(len, tests.values()))} screenshots from {len(tests)} tests")


if __name__ == "__main__":
    command, *args = sys.argv[1:]
    if command == "part":
        part(pathlib.Path(args[0]), pathlib.Path(args[1]), args[2])
    elif command == "publish":
        publish(pathlib.Path(args[0]), args[1], [pathlib.Path(a) for a in args[2:]])
    else:
        sys.exit(__doc__)
