#!/usr/bin/env bash
# The logic of p6m-actions/python-uv-cut-tag, one phase per invocation:
#
#   cut-tag.sh install | bump
#
# action.yml runs each phase as its own step, after p6m-actions/token-exchange has set up the git
# credentials. Inputs arrive as INPUT_* environment variables, never interpolated into the script,
# so an input containing a quote or `$(...)` is data, not code:
#
#   INPUT_VERSION_LEVEL   patch | minor | major (default "patch")
#   INPUT_PYPROJECT_PATH  path to pyproject.toml (default "pyproject.toml")
#
# Outputs (GITHUB_OUTPUT): version, tag. The specification is docs/design/cut-tag.md.
set -eo pipefail

level="${INPUT_VERSION_LEVEL-patch}"
pyproject="${INPUT_PYPROJECT_PATH-pyproject.toml}"
phase="${1:-}"

case "$phase" in
  install)
    # Install UV if not already available
    if ! command -v uv &> /dev/null; then
      curl -LsSf https://astral.sh/uv/install.sh | sh
      export PATH="$HOME/.local/bin:$PATH"
      echo "$HOME/.local/bin" >> "$GITHUB_PATH"
    fi

    # Verify UV is available
    uv --version
    ;;

  bump)
    # Ensure UV is in PATH
    export PATH="$HOME/.local/bin:$PATH"

    # Check if pyproject.toml exists in the specified path
    if [ "$pyproject" != "pyproject.toml" ]; then
      if [ ! -f "$pyproject" ]; then
        echo "Error: pyproject.toml not found at $pyproject"
        exit 1
      fi
      # For non-standard paths, we need to work in that directory
      cd "$(dirname "$pyproject")"
    fi

    # Get current version using uv (extract just the version number)
    current_version=$(uv version | awk '{print $NF}')
    echo "Current version: $current_version"

    # Bump version using uv
    case "$level" in
      "major"|"minor"|"patch")
        uv version --bump "$level"
        ;;
      *)
        echo "Error: Invalid version-level. Must be 'patch', 'minor', or 'major'"
        exit 1
        ;;
    esac

    # Get the new version (extract just the version number)
    new_version=$(uv version | awk '{print $NF}')
    echo "New version: $new_version"

    echo "version=$new_version" >> "$GITHUB_OUTPUT"

    # Create tag with v prefix
    TAG="v$new_version"
    echo "tag=$TAG" >> "$GITHUB_OUTPUT"

    # Commit the version bump (uv version automatically modifies pyproject.toml)
    git add "$pyproject"
    git commit -m "Bump version to $new_version"

    # Create and push the tag
    git tag -a "$TAG" -m "Release $TAG"
    git push origin "$TAG"
    git push
    ;;

  *)
    echo "usage: cut-tag.sh install | bump" >&2
    exit 2
    ;;
esac
