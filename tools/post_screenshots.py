#!/usr/bin/env python3
"""Test branch sim/melda: puts the simulated iPad's pictures, results and logs on the "screenshots"
branch, one folder per run."""
import os, shutil, subprocess
from pathlib import Path

OUT = Path("build/ipadtest")
REPO, SHA = os.environ["GITHUB_REPOSITORY"], os.environ["TESTED_SHA"]
RUN = f"melda-{os.environ['GITHUB_RUN_ID']}-{os.environ.get('GITHUB_RUN_ATTEMPT', '1')}"
BRANCH = "screenshots"

def run(*args, **kw):
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=600, **kw).stdout

work = Path(".build/screenshots")
shutil.rmtree(work, ignore_errors=True)
work.mkdir(parents=True)
url = f"https://x-access-token:{os.environ['GH_TOKEN']}@github.com/{REPO}.git"
git = ["git", "-C", str(work)]
run(*git, "init", "-q")
run(*git, "fetch", "-q", "--depth", "1", url, BRANCH)
run(*git, "checkout", "-q", "-b", BRANCH, "FETCH_HEAD")
(work / RUN).mkdir()
for p in [*OUT.glob("*.log"), *OUT.glob("results.*")]:
    shutil.copy(p, work / RUN / p.name)
for p in OUT.glob("VST_*.jpg"):
    run("sips", "-Z", "900", "-s", "formatOptions", "55", str(p), "--out", str(work / RUN / p.name))
run(*git, "add", RUN)
run(*git, "-c", "user.name=github-actions[bot]", "-c",
    "user.email=41898282+github-actions[bot]@users.noreply.github.com", "commit", "-qm", f"Melda test of {SHA[:7]}")
run(*git, "push", "-q", url, BRANCH)
