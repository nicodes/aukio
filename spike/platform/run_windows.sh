#!/usr/bin/env bash
# Windows runner script (Git Bash). GITHUB_WORKSPACE must be set.
set -u
G="$(cygpath -u "$GITHUB_WORKSPACE")/goose-build/Release/goose.exe"
GW="$(cygpath -w "$G")"
cd "$GITHUB_WORKSPACE/spike/platform"
echo "##### windows: $(cmd.exe /c ver 2>/dev/null | tr -d '\r')"
"$G" --version || true
"$G" toolchain || true
python --version
for p in windows win_console win_net; do
  echo "##### BUILD native $p"
  time "$G" build -o "${p}_native.exe" "$p.goose" 2>&1 | grep -v -e 'warning' -e '^ ' || true
  ls -l "${p}_native.exe" || echo "NO NATIVE BINARY for $p"
done
echo "##### windows.goose BACKEND=run"
time timeout 240 "$G" run windows.goose 2>&1 | grep -v -e 'warning' -e '^ '
echo "##### windows.goose BACKEND=native"
time timeout 240 ./windows_native.exe 2>&1
for p in win_console win_net; do
  scen=console; [ "$p" = win_net ] && scen=net
  echo "##### $p BACKEND=run (ConPTY)"
  time python -I conpty_harness.py $scen 200 -- "$GW" run $p.goose
  echo "##### $p BACKEND=native (ConPTY)"
  time python -I conpty_harness.py $scen 200 -- "$(pwd -W)/${p}_native.exe"
done
