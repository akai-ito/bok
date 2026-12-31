"""Check the entire candidate tree against a verified main push, including PR merges."""

import subprocess


def needs_build(paths: list[bytes]) -> bool:
    # visual-lab generates Swift components and answer samples. Build on unknown paths.
    independent = (b"server/src/", b"server/tests/", b"docs/", b"deploy/")
    independent_files = {
        b"AGENTS.md",
        b"README.md",
        b"server/pyproject.toml",
        b"server/uv.lock",
    }
    return any(
        path not in independent_files and not path.startswith(independent)
        for path in paths
    )


def plan(baseline: str) -> bool:
    if not baseline:
        return True
    # No rename detection: moving a Swift file out of ios/ must count as a deletion.
    diff = subprocess.run(
        ["git", "diff", "--no-renames", "--name-only", "-z", baseline, "HEAD", "--"],
        stdout=subprocess.PIPE,
        check=False,
    )
    if diff.returncode:
        return True
    return needs_build(diff.stdout.split(b"\0")[:-1])


if __name__ == "__main__":
    import sys

    print("true" if plan(sys.argv[1]) else "false")
