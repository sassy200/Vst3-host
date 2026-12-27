#!/usr/bin/env python3
"""Puts the simulated iPad's pictures under the commit they came from, as a comment.

A comment cannot hold uploaded files from here, so the pictures go on a branch of their own,
"screenshots", one folder per run, and the comment shows them from there."""
import json, os, shutil, subprocess, sys
from pathlib import Path

OUT = Path("build/ipadtest")
REPO, SHA = os.environ["GITHUB_REPOSITORY"], os.environ["TESTED_SHA"]
RUN = f"{os.environ['GITHUB_RUN_ID']}-{os.environ.get('GITHUB_RUN_ATTEMPT', '1')}"
BRANCH = "screenshots"

def run(*args, **kw):
    return subprocess.run(args, check=True, capture_output=True, text=True, timeout=600, **kw).stdout

def publish(pictures):
    work = Path(".build/screenshots")
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    url = f"https://x-access-token:{os.environ['GH_TOKEN']}@github.com/{REPO}.git"
    git = ["git", "-C", str(work)]
    run(*git, "init", "-q")
    if subprocess.run(["git", "ls-remote", "--exit-code", "--heads", url, BRANCH], capture_output=True).returncode == 0:
        run(*git, "fetch", "-q", "--depth", "1", url, BRANCH)
        run(*git, "checkout", "-q", "-b", BRANCH, "FETCH_HEAD")
    else:
        run(*git, "checkout", "-q", "--orphan", BRANCH)
    (work / RUN).mkdir()
    for p in pictures:
        run("sips", "-Z", "900", "-s", "formatOptions", "55", str(p), "--out", str(work / RUN / p.name))
    run(*git, "add", RUN)
    run(*git, "-c", "user.name=github-actions[bot]", "-c",
        "user.email=41898282+github-actions[bot]@users.noreply.github.com", "commit", "-qm", f"Pictures of {SHA[:7]}")
    run(*git, "push", "-q", url, BRANCH)

def comment(results):
    good = [r for r in results if r["status"].startswith("OK")]
    bad = [r for r in results if not r["status"].startswith("OK")]
    lines = [f"### Simulated iPad: {len(good)} of {len(results)} open", ""]
    if bad:
        lines += ["| Problem | What happened |", "|---|---|"] + [f"| {r['title']} | {r['status']} |" for r in bad] + [""]
    shown = [r for r in results if (OUT / f"{r['name']}.jpg").exists()]
    if shown:
        base = f"https://github.com/{REPO}/blob/{BRANCH}/{RUN}"  # also works if the repo is private
        lines += ["| | |", "|---|---|"]
        for i in range(0, len(shown), 2):
            pair = shown[i:i + 2]
            cells = [f"**{r['title']}**<br><img src=\"{base}/{r['name']}.jpg?raw=true\" width=\"420\">" for r in pair]
            lines.append("| " + " | ".join(cells + [""] * (2 - len(pair))) + " |")
    lines += ["", "A picture here means the window opened. It does not test touch, mouse, or a real iPad's memory."]
    return "\n".join(lines)[:65000]

results = json.loads((OUT / "results.json").read_text())
pictures = sorted(OUT.glob("VST_*.jpg"))
if pictures:
    publish(pictures)
body = OUT / "comment.md"
body.write_text(comment(results))
print(run("gh", "api", f"repos/{REPO}/commits/{SHA}/comments", "-F", f"body=@{body}", "--jq", ".html_url"))
