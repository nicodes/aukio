#!/usr/bin/env bash
# usage: run_unix.sh <label> <probe> [<probe>...]   (run from anywhere; GITHUB_WORKSPACE must be set)
set -u
LABEL=$1; shift
G=$GITHUB_WORKSPACE/goose-build/goose
cd "$GITHUB_WORKSPACE/spike/platform"
echo "##### $LABEL: $(uname -srm)"
"$G" --version || true
"$G" toolchain || true
for p in "$@"; do
  echo "##### $LABEL BUILD native $p"
  time "$G" build -o "${p}_native" "$p.goose" 2>&1 | grep -v -e 'warning' -e '^ ' || true
  ls -l "${p}_native" || echo "NO NATIVE BINARY for $p"
done
for p in "$@"; do
  echo "##### $LABEL $(uname -m) BACKEND=run (in-process TinyCC) $p"
  time perl -e 'alarm 240; exec @ARGV' "$G" run "$p.goose" 2>&1 | grep -v -e 'warning' -e '^ ' -e '^\(print between'
  echo "##### exit status ${PIPESTATUS[0]} (142 = alarm)"
  echo "##### $LABEL $(uname -m) BACKEND=native $p"
  time perl -e 'alarm 240; exec @ARGV' "./${p}_native" 2>&1 | grep -v -e '^\(print between'
  echo "##### exit status ${PIPESTATUS[0]} (142 = alarm)"
done
