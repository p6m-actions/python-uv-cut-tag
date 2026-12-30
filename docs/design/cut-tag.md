# Cut tag

This document specifies what `python-uv-cut-tag` does: how it finds uv, how it bumps the version in
`pyproject.toml`, and what it commits, tags and pushes. The logic is `scripts/cut-tag.sh`, one
phase per bash step of `action.yml`.

Each normative statement carries a `<!-- claim: id -->` anchor, proven by the proofs in
`proofs/cut_tag.prova.lua`. The proofs build a bare `origin` repository and a clone of it (the
workflow's checkout), run the script in the clone with a fake `uv` first on `PATH`, and read the
outcome from `origin`: the tags and commits it holds are what the action's callers see. The fake
`uv` reads and bumps the `version` in `pyproject.toml` as `uv version` does, and a fake `curl`
serves an installer that puts a fake `uv` in `~/.local/bin`, so nothing is downloaded.

One step is delegated and not proven here: `p6m-actions/token-exchange` sets up the credentials the
push uses.

## The steps

<!-- claim: steps-wired -->
`action.yml` exchanges the token, installs uv, then bumps, commits, tags and pushes, in that order.
The bump step hands `version-level` and `pyproject-path` to `scripts/cut-tag.sh` through
`INPUT_VERSION_LEVEL` and `INPUT_PYPROJECT_PATH`; no input is interpolated into a `run` line. The
`version` and `tag` outputs are the bump step's.

## Installing uv

<!-- claim: uv-installed-when-absent -->
When `uv` is not on `PATH`, the action runs the installer from `https://astral.sh/uv/install.sh`,
piping it to `sh`, and adds `~/.local/bin` to `PATH` for the steps after it. When `uv` is already on
`PATH`, it installs nothing. Either way it then runs `uv --version`, so a uv that can't run fails
the step.

## The bump

<!-- claim: bump-level -->
The action runs `uv version --bump LEVEL`, where `LEVEL` is `version-level`: `patch` (the default),
`minor` or `major`. It reads the version before and after with `uv version`, printing both.

<!-- claim: invalid-level-refused -->
Any other `version-level` fails the step with
`Error: Invalid version-level. Must be 'patch', 'minor', or 'major'`, before anything is bumped,
committed, tagged or pushed.

<!-- claim: missing-pyproject-refused -->
When `pyproject-path` is not the default `pyproject.toml` and names no file, the step fails with
`Error: pyproject.toml not found at PATH`, and nothing is bumped or pushed.

## What it commits, tags and pushes

<!-- claim: outputs -->
The `version` output is the bumped version, such as `1.2.4`, and the `tag` output is that version
with a `v` prefix, such as `v1.2.4`.

<!-- claim: commit-tag-push -->
The action commits `pyproject.toml` with the message `Bump version to VERSION`, creates the
annotated tag `vVERSION` with the message `Release vVERSION` on that commit, then pushes the tag to
`origin`, then pushes the branch.

<!-- claim: inputs-are-data -->
`version-level` and `pyproject-path` are data: a value holding quotes, spaces or `$(...)` is never
run as shell code.

## Known gaps

These describe the action as it is today; they are not guarantees, and changing them is a change of
behaviour for its own pull request.

- A relative `pyproject-path` in a subdirectory, such as `pkg/pyproject.toml`, fails at the commit:
  the action changes into `pkg/` to run uv, then runs `git add pkg/pyproject.toml` from there, a
  path that doesn't exist. The version has been bumped in the working tree by then, but nothing is
  committed, tagged or pushed.
- The tag is pushed before the branch. If the branch push is rejected (another merge landed during
  the run), `origin` holds a tag for a commit that is on no branch, and the push isn't retried.
