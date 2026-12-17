#!/usr/bin/env python3
"""Writes THIRD-PARTY.txt: what the bridge is built from, and the licences it comes under."""
import json, pathlib, subprocess, collections
here = pathlib.Path(__file__).parent
def run(*a): return subprocess.run(a, cwd=here, capture_output=True, text=True, check=True).stdout
used = set()
for target in ("aarch64-linux-android", "aarch64-apple-darwin", "x86_64-apple-darwin", "x86_64-pc-windows-msvc"):
    for line in run("cargo", "tree", "--locked", "-e", "normal", "--prefix", "none", "--target", target, "--format", "{p}").splitlines():
        name, version = line.split()[:2]
        used.add((name, version.lstrip("v")))
packages = [p for p in json.loads(run("cargo", "metadata", "--locked", "--format-version", "1"))["packages"]
            if (p["name"], p["version"]) in used and p["source"]]
texts = collections.OrderedDict()
out = ["The part of Shoooot that reaches other networks is built from these open source libraries.\n"]
for p in sorted(packages, key=lambda p: (p["name"], p["version"])):
    out.append(f'{p["name"]} {p["version"]}: {p["license"] or "see its licence below"}. {p["repository"] or ""}'.rstrip())
    folder = pathlib.Path(p["manifest_path"]).parent
    for f in sorted(folder.iterdir()):
        if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "COPYRIGHT", "UNLICENSE")):
            text = "\n".join(l.rstrip() for l in f.read_text(errors="replace").strip().splitlines())
            texts.setdefault(text, []).append(p["name"])
for text, names in texts.items():
    out.append("\n" + "=" * 100 + "\n" + ", ".join(sorted(set(names))) + "\n" + "-" * 100 + "\n" + text)
(here / "THIRD-PARTY.txt").write_text("\n".join(out) + "\n")
print(len(packages), "libraries;", collections.Counter(p["license"] for p in packages).most_common())
