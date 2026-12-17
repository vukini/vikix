#!/usr/bin/env bash
# tests/ci.sh TEST [ARGS] — run tests/TEST.sh the way the GitHub workflow
# does: output as usual, and when it fails, its last lines also become an
# error annotation on the run.
#
# Annotations are public; job logs need a signed-in GitHub account. So a
# failure can be read from the run page, or from the API without a token:
#   https://api.github.com/repos/vukini/vikix/check-runs/<job id>/annotations

set -uo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
# The tests make up a home folder, and Vikix follows the XDG variables
# where they are set; GitHub's runners set XDG_CONFIG_HOME, which would
# send a test's files into the runner's real config instead.
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME
# No key or agent setting of the runner's reaches a test (tests/run.sh says why).
for v in $(compgen -e); do case $v in *_API_KEY|*_KEY|*_TOKEN|*_SECRET|CLAUDE_CODE_*|CLAUDECODE|OLLAMA_HOST|ANTHROPIC_BASE_URL) unset "$v" ;; esac; done
cd "$(dirname "$0")" || exit 1
name=$1; shift
out=$(mktemp)
trap 'rm -f "$out"' EXIT

# A signal sent to the whole group by something a test started would end this
# script too, with no word of why (tests/dictate.sh on GitHub, 2026-11-16 on).
trap 'echo "tests/ci.sh: got INT while $name ran"' INT
trap 'echo "tests/ci.sh: got TERM while $name ran"' TERM
trap 'echo "tests/ci.sh: got HUP while $name ran"' HUP
./"$name".sh "$@" 2>&1 | tee "$out"
status=${PIPESTATUS[0]}

if [ "$status" != 0 ] && [ "${GITHUB_ACTIONS:-}" = true ]; then
  # One annotation; its lines joined with %0A, which GitHub shows as newlines.
  msg=$(tail -40 "$out" | sed -e 's/%/%25/g' -e 's/\r//g' | awk '{printf "%s%%0A", $0}')
  echo "::error title=tests/$name.sh failed (exit $status)::$msg"
fi
# A step that skipped, whole or in part, isn't green: the swank step passed
# for months having run nothing (no Quicklisp on the runner; found
# 2026-12-17). The ones known to skip there are named in the workflow
# (VIKIX_TEST_MAY_SKIP), and say so on the run's page.
if [ "$status" = 0 ] && skips=$(grep '^SKIP: ' "$out"); then
  msg=$(sed -e 's/%/%25/g' <<<"$skips" | awk '{printf "%s%%0A", $0}')
  if [[ " ${VIKIX_TEST_MAY_SKIP:-} " == *" $name "* ]]; then
    [ "${GITHUB_ACTIONS:-}" != true ] || echo "::notice title=tests/$name.sh skipped a part::$msg"
  else
    echo "tests/ci.sh: $name skipped something, and the workflow doesn't say it may (VIKIX_TEST_MAY_SKIP): not a pass"
    [ "${GITHUB_ACTIONS:-}" != true ] || echo "::error title=tests/$name.sh wasn't all run::$msg"
    status=3
  fi
fi
exit "$status"
