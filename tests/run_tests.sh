#!/bin/sh
set -eu

REPO_ROOT="$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)"

sh "$REPO_ROOT/tests/test_wrapper.sh"
sh "$REPO_ROOT/tests/test_entrypoint.sh"
