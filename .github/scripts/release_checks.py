"""Reuse Flutter checks only for the exact devel tree merged into main."""

import json
import os
import subprocess


def read(*command):
    return subprocess.check_output(command, text=True, timeout=15).strip()


def api(path):
    return json.loads(read("gh", "api", path))


def matching_run(repo, sha):
    parents = read("git", "show", "-s", "--format=%P", sha).split()
    if len(parents) != 2:
        return None
    source = parents[1]
    # Tree IDs cover file contents, modes and the pinned submodule commits.
    trees = read("git", "rev-parse", sha + "^{tree}", source + "^{tree}").split()
    if len(trees) != 2 or trees[0] != trees[1]:
        return None

    base = f"repos/{repo}/actions"
    # Do not filter by success. A newer failed or pending run must force testing.
    runs = api(f"{base}/workflows/devel.yml/runs?branch=devel&event=push"
               f"&head_sha={source}&per_page=1")["workflow_runs"]
    if not runs:
        return None
    run = runs[0]
    if (run["head_sha"] != source or run["head_repository"]["full_name"] != repo
            or run["head_branch"] != "devel" or run["event"] != "push"
            or run["path"] != ".github/workflows/devel.yml"
            or run["status"] != "completed" or run["conclusion"] != "success"):
        return None

    run_id = int(run["id"])
    jobs = api(f"{base}/runs/{run_id}/jobs?filter=latest")["jobs"]
    for job in jobs:
        if job["name"] != "Desktop and mobile tests" or job["conclusion"] != "success":
            continue
        passed = {s["name"] for s in job["steps"] if s["conclusion"] == "success"}
        if {"Test desktop", "Analyze and test mobile"} <= passed:
            return run_id
    return None


def main():
    try:
        run_id = matching_run(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"])
    except (OSError, subprocess.SubprocessError, KeyError, ValueError, TypeError) as error:
        print(f"Could not verify devel checks ({type(error).__name__}).")
        run_id = None
    if run_id:
        print(f"Reusing desktop and mobile checks from devel run {run_id}.")
    else:
        print("Running full desktop and mobile checks in the release jobs.")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"reuse_flutter={'true' if run_id else 'false'}", file=output)


if __name__ == "__main__":
    main()
