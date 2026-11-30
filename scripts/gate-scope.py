#!/usr/bin/env python3 -I
"""What the commit gate has to build and test for a change (the-apps SIBLINGS.md 60820e0, Anders 2026-11-30: the gate
before a commit is targeted; the whole suite runs once when a block merges into main, and before every release).

    scripts/gate-scope.py <path> [<path> …]     prints shell assignments for scripts/precommit.sh
    scripts/gate-scope.py --self-test

    app=1|0          build the app (and what checks the built app)
    guide=1|0        export the agents guide (it is made from the package's code, the features and the site)
    tests='…'        `swift test --filter` patterns, one per word; empty: no package tests; `all`: the whole suite

The tests chosen: for a package target whose sources changed, the test targets that depend on it or on a target that
depends directly on it ("the target and what directly depends on it"); a test target whose own files changed; the
tests that read the repository's own files (App, site, docs, scripts, Config: JammerAgentTests and
JammerControlsTests) when those change; and ProviderTests, which reads every package source, when any of them
change. Anything the rules don't know (Package.swift, a vendored library, a path outside these) runs everything.
The fast checks of scripts/precommit.sh run on every commit whatever this says.
"""
import json, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PKG = os.path.join(ROOT, "Packages", "JammerKit")
REPO_READERS = ["JammerAgentTests", "JammerControlsTests"]
SOURCE_READER = r"JammerAssistantTests\.ProviderTests"


def graph():
    """{target: (type, [dependencies])} from the package's own description."""
    out = subprocess.run(["swift", "package", "dump-package"], cwd=PKG, capture_output=True, text=True, check=True).stdout
    g = {}
    for t in json.loads(out)["targets"]:
        deps = []
        for d in t.get("dependencies", []):
            for k in ("byName", "target", "product"):
                if k in d: deps.append(d[k][0])
        g[t["name"]] = (t["type"], deps, t.get("path"))
    return g


def scope(paths, g):
    tests, app, guide, everything = set(), False, False, False
    sources = {n: (p or f"Sources/{n}") for n, (ty, _, p) in g.items() if ty != "test"}
    test_dirs = {n: (p or f"Tests/{n}") for n, (ty, _, p) in g.items() if ty == "test"}
    changed_targets = set()
    for path in paths:
        path = path.rstrip("/")
        if path.startswith("Packages/JammerKit/"):
            rel = path[len("Packages/JammerKit/"):]
            hit = [n for n, d in sources.items() if rel == d or rel.startswith(d + "/") or d.startswith(rel + "/")]
            hit_t = [n for n, d in test_dirs.items() if rel == d or rel.startswith(d + "/") or d.startswith(rel + "/")]
            if hit: changed_targets.update(hit); app = True; guide = True
            if hit_t: tests.update(hit_t)
            if not hit and not hit_t: everything = True
        elif path.startswith("App/") or path == "App" or path == "project.yml" or path.startswith("Config/"):
            app = True; tests.update(REPO_READERS)
            if path.startswith("Config/"): guide = True
        elif path.startswith(("site/", "docs/", "scripts/")) or path in ("site", "docs", "scripts"):
            tests.update(REPO_READERS)
            if path.startswith("site"): guide = True
        elif path in ("CLAUDE.md", "README.md", ".gitignore", "LICENSE"):
            pass
        else:
            everything = True
    if everything:
        return True, True, ["all"]
    # The changed targets and the regular targets that depend directly on them.
    affected = set(changed_targets)
    for n, (ty, deps, _) in g.items():
        if ty != "test" and changed_targets & set(deps): affected.add(n)
    for n, (ty, deps, _) in g.items():
        if ty == "test" and affected & set(deps): tests.add(n)
    patterns = sorted(f"^{t}\\." for t in tests)
    if changed_targets and "JammerAssistantTests" not in tests: patterns.append(SOURCE_READER)
    return app, guide, patterns


def main():
    if sys.argv[1:2] == ["--self-test"]:
        g = {"JammerEngine": ("regular", [], None), "JammerCore": ("regular", ["JammerEngine"], None),
             "JammerSuno": ("regular", ["JammerCore"], None), "JammerAgent": ("regular", ["JammerCore"], None),
             "JammerAssistant": ("regular", ["JammerAgent", "JammerCore"], None),
             "JammerSunoTests": ("test", ["JammerSuno", "JammerCore"], None), "JammerAgentTests": ("test", ["JammerAgent"], None),
             "JammerAssistantTests": ("test", ["JammerAssistant"], None), "JammerCoreTests": ("test", ["JammerCore"], None),
             "JammerControlsTests": ("test", [], None), "JammerEngineTests": ("test", ["JammerEngine"], None)}
        cases = [
            (["Packages/JammerKit/Sources/JammerSuno/SunoService.swift"], (True, True, [r"^JammerSunoTests\.", SOURCE_READER])),
            (["Packages/JammerKit/Tests/JammerSunoTests"], (False, False, [r"^JammerSunoTests\."])),
            (["Packages/JammerKit/Sources/JammerAgent/Operations.swift"],
             (True, True, [r"^JammerAgentTests\.", r"^JammerAssistantTests\."])),
            (["docs/CHANGES.md"], (False, False, [r"^JammerAgentTests\.", r"^JammerControlsTests\."])),
            (["App/Suno.swift"], (True, False, [r"^JammerAgentTests\.", r"^JammerControlsTests\."])),
            (["Packages/JammerKit/Package.swift"], (True, True, ["all"])),
            (["CLAUDE.md"], (False, False, [])),
        ]
        bad = 0
        for paths, want in cases:
            got = scope(paths, g)
            if got != want: print(f"gate-scope self-test: {paths}: {got}, wanted {want}"); bad = 1
        # JammerEngine changed: its tests, and those of what depends on it directly (JammerCore: every test target
        # that tests JammerCore); not JammerAgentTests, which tests JammerAgent, two steps away.
        got = scope(["Packages/JammerKit/Sources/JammerEngine/x.cpp"], g)[2]
        if got != [r"^JammerCoreTests\.", r"^JammerEngineTests\.", r"^JammerSunoTests\.", SOURCE_READER]: print(f"gate-scope self-test: engine: {got}"); bad = 1
        if not bad: print("gate-scope self-test: each change gets its own tests and those of what depends on it directly")
        sys.exit(bad)
    if len(sys.argv) < 2:
        print("usage: scripts/gate-scope.py <path> [<path> …]", file=sys.stderr); sys.exit(2)
    app, guide, patterns = scope(sys.argv[1:], graph())
    print(f"app={int(app)}")
    print(f"guide={int(guide)}")
    print("tests='" + " ".join(patterns) + "'")


main()
