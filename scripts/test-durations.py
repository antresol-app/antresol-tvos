#!/usr/bin/env python3
"""Says where the time of a UI test run went, from the `xcodebuild test` logs of the CI job.

Usage: test-durations.py <xcodebuild-log>...

Prints (as a Markdown table, for the job log and the job summary) the tests that were run, per class and the
slowest ones, the tests that were skipped (they take no time) and, when a log ends in the middle of a test,
the test the job was in when it was cut off (the timeout, a cancel). A log that is missing is skipped; the exit
status is always 0, as this runs after a failed or cancelled job.
"""
import collections
import pathlib
import re
import sys

RESULT = re.compile(r"Test Case '-\[(?P<cls>[\w.]+) (?P<test>\w+)\]' (?P<state>passed|failed|skipped) \((?P<sec>[\d.]+) seconds\)")
STARTED = re.compile(r"Test Case '-\[(?P<cls>[\w.]+) (?P<test>\w+)\]' started")
SLOWEST = 15


def parse(path):
    """([(class, test, state, seconds)], the test that had started and not finished (or None))."""
    results, running = [], None
    for line in path.read_text(errors="replace").splitlines():
        if m := RESULT.search(line):
            results.append((m["cls"].split(".")[-1], m["test"], m["state"], float(m["sec"])))
            running = None
        elif m := STARTED.search(line):
            running = f'{m["cls"].split(".")[-1]}.{m["test"]}'
    return results, running


def main(paths):
    for path in map(pathlib.Path, paths):
        if not path.is_file():
            continue
        results, running = parse(path)
        ran = [r for r in results if r[2] != "skipped"]
        skipped = len(results) - len(ran)
        print(f"### {path.name}: {len(ran)} tests run in {sum(r[3] for r in ran) / 60:.1f} min, {skipped} skipped")
        print()
        if ran:
            per_class = collections.defaultdict(lambda: [0, 0.0])
            for cls, _, _, sec in ran:
                per_class[cls][0] += 1
                per_class[cls][1] += sec
            print("| class | tests | seconds |")
            print("| --- | ---: | ---: |")
            for cls, (count, sec) in sorted(per_class.items(), key=lambda item: -item[1][1]):
                print(f"| {cls} | {count} | {sec:.0f} |")
            print()
            print(f"The {min(SLOWEST, len(ran))} slowest:")
            print()
            print("| test | result | seconds |")
            print("| --- | --- | ---: |")
            for cls, test, state, sec in sorted(ran, key=lambda r: -r[3])[:SLOWEST]:
                print(f"| {cls}.{test} | {state} | {sec:.0f} |")
            print()
        if running:
            print(f"The log ends inside `{running}`: the job was cut off there.")
            print()


if __name__ == "__main__":
    main(sys.argv[1:])
