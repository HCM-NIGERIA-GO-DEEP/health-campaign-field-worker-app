#!/usr/bin/env bash
# Runs tools/release/get_settings.sh against small local git repos.
# Nothing reaches the network.
#   bash tools/test/get_settings_test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="${GET_SETTINGS:-$HERE/../release/get_settings.sh}"
PASS=0
FAIL=0
unset $(git rev-parse --local-env-vars) # set in a git hook: these tests would then write to that repo
unset GITHUB_ACTIONS
ROOT="$(mktemp -d)" || exit 2
trap 'rm -rf "${ROOT:?}"' EXIT

# No setting of the person who runs this; line endings as on our Windows machines.
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.org
git config --global core.autocrlf true
git config --global core.safecrlf false
git config --global init.defaultBranch main

# The config repo on "GitHub": C1 and C2 on main, C3 on side.
WORK="$ROOT/work"
git init -q "$WORK"
commit() { # name value
  mkdir -p "$WORK/json" "$WORK/mdms_out"
  printf '{"v": %s}\n' "$2" >"$WORK/json/A.json"
  echo "$2" | tee "$WORK/mdms_out/notes.txt" >"$WORK/mdms_out/$1.txt"
  git -C "$WORK" add -A
  git -C "$WORK" commit -qm "$1"
  git -C "$WORK" rev-parse HEAD
}
C1="$(commit c1 1)"
C2="$(commit c2 2)"
git -C "$WORK" checkout -q -b side
C3="$(commit c3 3)"
git -C "$WORK" checkout -q main
# Each test copies this one. The groups run side by side and one of them writes to WORK.
GITHUB="$ROOT/github.git"
git clone -q --bare "$WORK" "$GITHUB" || exit 2

# Without its "GitHub", a test would blame the script. This was red on GitHub once, on Windows.
copy_github() {
  local try why
  for try in 1 2 3; do
    why="$(git clone -q --bare "$GITHUB" "$REMOTE" 2>&1)" && return
    echo "$NAME: try $try to copy the repo failed: $why"
    sleep 1
  done
  echo "FAIL: $NAME: the test could not copy its repo: $why"
  exit 1 # ends this group, which counts as failed
}

# A fresh app repo in a folder with a space, and its "GitHub". The app folder is
# a git repo itself, so a git command in a wrong folder would answer for it.
start() { # test name
  NAME="$1"
  T="$(mktemp -d "$ROOT/case.XXXX")"
  REMOTE="$T/remote.git"
  copy_github
  APP="$T/my app"
  D="$APP/apps/health_campaign_field_worker_app/assets/configs"
  mkdir -p "$APP/tools/release" "$(dirname "$D")"
  git init -q "$APP"
  git -C "$APP" commit -q --allow-empty -m app
  cp "$SCRIPT" "$APP/tools/release/get_settings.sh" 2>/dev/null
}

pin() { # commit [branch]
  printf '{\r\n  "repo": "%s",\r\n  "branch": "%s",\r\n  "commit": "%s"\r\n}\r\n' \
    "$REMOTE" "${2:-main}" "$1" >"$APP/tools/release/settings-pin.json"
}

run() { OUT="$(env ${HOOK:+GIT_DIR="$APP/.git"} ${FAKES:+PATH="$FAKES:$PATH"} bash "$APP/tools/release/get_settings.sh" "$@" 2>&1)"; CODE=$?; }
head_is() { [[ "$(git -C "$D" rev-parse HEAD)" == "$1" ]]; }

check() { # what, then the condition as a command
  local what="$1"; shift
  if "$@"; then PASS=$((PASS + 1)); else
    FAIL=$((FAIL + 1)); echo "FAIL: $NAME: $what (exit $CODE: $OUT)"
  fi
}
ok() { check "exit 0" test "$CODE" -eq 0; }
stops() { # part of the message
  check "exit 1" test "$CODE" -eq 1
  check "says '$1'" grep -qF -- "$1" <<<"$OUT"
}

moves() {
start "no folder: cloned at the pin, not at the newest commit"
pin "$C1"; run
ok; check "at the pin" head_is "$C1"

start "an empty folder is filled"
pin "$C1"; mkdir "$D"; run
ok; check "at the pin" head_is "$C1"

start "moves forward and back"
pin "$C1"; run; pin "$C2"; run
ok; check "forward" head_is "$C2"
pin "$C1"; run
ok; check "back" head_is "$C1"

# Git sets GIT_DIR for a hook. Every git command then works on that repo.
start "started by a git hook of the app repo"
pin "$C1"; APP_HEAD="$(git -C "$APP" rev-parse HEAD)"; HOOK=yes
run; ok; check "at the pin" head_is "$C1"
pin "$C2"; run; ok; check "moved" head_is "$C2"
run --check; ok; HOOK=""
check "app repo not moved" test "$(git -C "$APP" rev-parse HEAD)" = "$APP_HEAD"

start "a branch that is newer than the clone, and back again"
pin "$C1"; run
git -C "$WORK" push -q "$REMOTE" side:later
git -C "$D" update-ref -d refs/remotes/origin/side
pin "$C3" later; run
ok; check "at the pin" head_is "$C3"
pin "$C2"; run
ok; check "back on main" head_is "$C2"

start "already at the pin: the branch stays checked out"
pin "$C2"; git clone -q "$REMOTE" "$D"; run
ok; check "still on main" test "$(git -C "$D" symbolic-ref --short HEAD)" = main
run --check; ok

start "git will not overwrite a new file outside json"
pin "$C1"; run; echo mine >"$D/mdms_out/c2.txt"; pin "$C2"; run
stops "could not move"; check "file kept" grep -q mine "$D/mdms_out/c2.txt"
check "not moved" head_is "$C1"

start "git will not overwrite a file outside json that it ignores"
pin "$C1"; run; echo c2.txt >"$D/.git/info/exclude"; echo mine >"$D/mdms_out/c2.txt"; pin "$C2"; run
stops "could not move"; check "file kept" grep -q mine "$D/mdms_out/c2.txt"
}

only_look() {
start "--check"
pin "$C1"; run --check
stops "get_settings.sh"; check "made nothing" test ! -e "$D"
run; run --check
ok
mv "$REMOTE" "$REMOTE.off"; run --check
ok; mv "$REMOTE.off" "$REMOTE"
pin "$C2"; run --check
stops "${C1:0:9}"; stops "${C2:0:9}"; stops "get_settings.sh"
check "not moved" head_is "$C1"

}

stops_in() { # mode
  mode="$1"
  start "changed file ${mode:-move}"
  pin "$C1"; run; echo '{"v": 9}' >"$D/json/A.json"
  [[ -n "$mode" ]] || pin "$C2"
  run $mode
  stops "json/A.json"; check "change kept" grep -q 9 "$D/json/A.json"
  check "not moved" head_is "$C1"

  start "changed file outside json ${mode:-move}"
  pin "$C1"; run; echo mine >"$D/mdms_out/notes.txt"; run $mode
  stops "mdms_out/notes.txt"; check "change kept" grep -q mine "$D/mdms_out/notes.txt"

  start "new file in json ${mode:-move}"
  pin "$C1"; run; echo '{}' >"$D/json/my new.json"
  [[ -n "$mode" ]] || pin "$C2"
  run $mode
  stops "my new.json"; check "file kept" test -f "$D/json/my new.json"
  check "not moved" head_is "$C1"

  start "new file in json that git ignores ${mode:-move}"
  pin "$C1"; run; echo '*.bak' >"$D/.git/info/exclude"; echo x >"$D/json/A.bak"; run $mode
  stops "A.bak"; check "file kept" test -f "$D/json/A.bak"

  # On Windows both names are the same file, so git says nothing. But the APK gets the new name.
  start "a file name that changed only in upper and lower case ${mode:-move}"
  pin "$C1"; run; mv "$D/json/A.json" "$D/json/x"; mv "$D/json/x" "$D/json/a.json"
  [[ -n "$mode" ]] || pin "$C2"
  run $mode
  stops "json/a.json"; check "name kept" test "$(ls "$D/json")" = a.json
  check "not moved" head_is "$C1"

  start "the same for the folder ${mode:-move}"
  pin "$C1"; run; mv "$D/json" "$D/x"; mv "$D/x" "$D/JSON"; run $mode
  stops "JSON/A.json"

  start "git cannot read the list of files ${mode:-move}"
  pin "$C1"; run; echo x >"$D/.git/index"; run $mode
  stops "git cannot read"; check "not moved" head_is "$C1"

  start "new file outside json does not reach the APK: no stop ${mode:-move}"
  pin "$C1"; run; echo x >"$D/mdms_out/new.json"; run $mode
  ok; check "file kept" test -f "$D/mdms_out/new.json"

  start "folder is not a git clone ${mode:-move}"
  pin "$C1"; mkdir -p "$D/json"; echo mine >"$D/json/A.json"; run $mode
  stops "not a git clone"; check "file kept" grep -q mine "$D/json/A.json"

  # Git then answers for the app repo around the folder, which would be moved.
  start "a broken .git folder ${mode:-move}"
  pin "$C1"; git -C "$APP" add tools; git -C "$APP" commit -qm tools
  git -C "$APP" update-ref refs/remotes/origin/main HEAD
  APP_HEAD="$(git -C "$APP" rev-parse HEAD)"; mkdir -p "$D/.git"; run $mode
  stops "not a git clone"
  check "app repo not moved" test "$(git -C "$APP" rev-parse HEAD)" = "$APP_HEAD"
  check "app files kept" test -f "$APP/tools/release/get_settings.sh"

  for flag in --skip-worktree --assume-unchanged; do
    start "a change that git was told to hide, $flag ${mode:-move}"
    pin "$C1"; run; git -C "$D" update-index $flag json/A.json; echo '{"v": 9}' >"$D/json/A.json"
    [[ -n "$mode" ]] || pin "$C2"
    run $mode
    stops "json/A.json"; check "change kept" grep -q 9 "$D/json/A.json"
  done

  for bad in "" "${C1:0:9}" "$C1; echo hi" main; do
    start "bad commit '$bad' in the pin file ${mode:-move}"
    pin "$bad"; run $mode
    stops "settings-pin.json"; check "made nothing" test ! -e "$D"
  done

  start "a repo in the pin file that git would read as an option ${mode:-move}"
  pin "$C1"; run; good="$REMOTE"; REMOTE="--upload-pack=touch '$T/ran';"; pin "$C2"; run $mode
  check "exit 1" test "$CODE" -eq 1; check "ran nothing" test ! -e "$T/ran"
  mv "$D" "$T/away"; run $mode
  check "exit 1" test "$CODE" -eq 1; check "ran nothing" test ! -e "$T/ran"

  start "no pin file ${mode:-move}"
  run $mode
  stops "settings-pin.json"; check "made nothing" test ! -e "$D"
}

github() {
start "a commit that is not on GitHub is not left behind"
pin "$C1"; run
echo '{"v": 7}' >"$D/json/A.json"; git -C "$D" commit -qam mine; MINE="$(git -C "$D" rev-parse HEAD)"
pin "$C2"; run
stops "not on GitHub"; check "not moved" head_is "$MINE"

start "the pin is only on this machine"
pin "$C1"; run
echo '{"v": 7}' >"$D/json/A.json"; git -C "$D" commit -qam mine; MINE="$(git -C "$D" rev-parse HEAD)"
pin "$MINE"; run
stops "Push the config commit"
run --check
stops "Push the config commit"

start "the pin is not known anywhere"
pin "$C1"; run; pin 1234567890123456789012345678901234567890; run
stops "Push the config commit"; check "not moved" head_is "$C1"

start "the pin is on another branch than the file says"
pin "$C1"; run; pin "$C3" main; run
stops "Push the config commit"; check "not moved" head_is "$C1"
pin "$C3" side; run; ok; run --check; ok
pin "$C3" main; run --check
stops "Push the config commit"

start "a branch whose name only ends the same"
git -C "$WORK" push -q "$REMOTE" side:feat/main
pin "$C3" feat/main; run; ok; run --check; ok
pin "$C3" main; run --check
stops "Push the config commit"

start "GitHub does not answer"
pin "$C1"; run; pin "$C2"; mv "$REMOTE" "$REMOTE.off"; run
stops "Could not get"; check "not moved" head_is "$C1"

start "GitHub does not answer, no folder yet"
pin "$C1"; mv "$REMOTE" "$REMOTE.off"; run
stops "Could not"

start "a wrong option moves nothing"
pin "$C1"; run; pin "$C2"; run --chek
stops "--chek"; check "not moved" head_is "$C1"
run --check extra
stops "option"

}

newer() { # number, of commits on the branch that the pin does not have
  check "exit 0" test "$CODE" -eq 0
  check "says $1" grep -qE "^Newer commits on branch 'main': $1\\.( The app does not get them until|$)" <<<"$OUT"
}
newer_commits() {
start "the branch has newer commits than the pin"
git -C "$WORK" push -q "$REMOTE" side:main
pin "$C1"; run; newer 2; check "at the pin" head_is "$C1"
check "no warning for GitHub" test "$(grep -c '^::' <<<"$OUT")" -eq 0
run --check; newer 2
export GITHUB_ACTIONS=true
run; newer 2; check "warning" grep -q "^::warning::Newer commits on branch 'main': 2" <<<"$OUT"
run --check; newer 2; check "warning" grep -q "^::warning::Newer commits on branch 'main': 2" <<<"$OUT"
pin "$C3"; run; newer 0; check "no warning" test "$(grep -c '^::' <<<"$OUT")" -eq 0
unset GITHUB_ACTIONS

start "--check asks GitHub, and changes nothing"
pin "$C2"; run; newer 0
git -C "$WORK" push -q "$REMOTE" side:main
branches() { git -C "$D" show-ref | grep -v ' refs/settings-check/'; }
BEFORE="$(branches)"
run --check; newer 1
check "same refs" test "$(branches)" = "$BEFORE"; check "not moved" head_is "$C2"

start "another git fetch runs in the config folder"
pin "$C2"; run
rm -f "$D/.git/FETCH_HEAD"; mkdir "$D/.git/FETCH_HEAD" # nobody can use this file now
run --check; newer 0
rmdir "$D/.git/FETCH_HEAD"

start "--check without a network"
pin "$C1"; run; mv "$REMOTE" "$REMOTE.off"; run --check
ok; check "says it" grep -q "^GitHub did not answer, so newer commits on branch 'main' are not known" <<<"$OUT"

start "a network that never answers"
FAKES="$T/fakes"; mkdir "$FAKES"
printf '#!/usr/bin/env bash\necho "$*" >>"%s/timeout"\nexit 124\n' "$T" >"$FAKES/timeout" # as when the time is over
printf '#!/usr/bin/env bash\necho "$*" >>"%s/git"\nexec "%s" "$@"\n' "$T" "$(type -P git)" >"$FAKES/git"
chmod +x "$FAKES"/*
pin "$C1"; run; ok
rm "$T/git"; run --check; ok
check "says it" grep -q "^GitHub did not answer, so newer commits on branch 'main' are not known" <<<"$OUT"
check "30 seconds" grep -qE '^30 git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=120 .* fetch ' "$T/timeout"
rm -r "$D" "$T/git"; run; ok; pin "$C2"; run; ok; FAKES=""
# A Mac has no timeout, and the first download can take longer than 30 seconds. So git stops by itself.
check "clone and fetch end by themselves" test \
  "$(grep -cE 'http.lowSpeedLimit=1000 -c http.lowSpeedTime=120 .*(clone|fetch) ' "$T/git")" -eq 3
check "no other clone or fetch" test "$(grep -cE ' (clone|fetch) |^(clone|fetch) ' "$T/git")" -eq 3

start "a rename to another case between two commits"
git -C "$WORK" checkout -q -b names; git -C "$WORK" mv json/A.json json/x; git -C "$WORK" mv json/x json/a.json
git -C "$WORK" commit -qm names; NAMES="$(git -C "$WORK" rev-parse HEAD)"; git -C "$WORK" checkout -q main
git -C "$WORK" push -q "$REMOTE" names
pin "$C2" ; run; ok; pin "$NAMES" names; run; ok; check "new name" test "$(ls "$D/json")" = a.json; run --check; ok
pin "$C2"; run; ok; check "old name" test "$(ls "$D/json")" = A.json; run --check; ok

start "the pin is not on its branch any more"
pin "$C2"; run; git -C "$REMOTE" update-ref refs/heads/main "$C1"; run --check
ok; check "says it" grep -q "^Commit ${C2:0:9} is not on branch 'main' on GitHub any more" <<<"$OUT"
run --check; ok # the first one did not change what the next one says
run; stops "is not on branch 'main' on GitHub"; check "not moved" head_is "$C2"
}

# Each group in its own process: about three times faster.
i=0
for group in moves only_look "stops_in ''" "stops_in --check" github newer_commits; do
  i=$((i + 1))
  ( eval "$group"; echo "$PASS $FAIL" >"$ROOT/result.$i" ) &
done
wait
for n in 1 2 3 4 5 6; do
  read -r p f 2>/dev/null <"$ROOT/result.$n" || { echo "FAIL: group $n did not finish"; p=0 f=1; }
  PASS=$((PASS + p)) FAIL=$((FAIL + f))
done
echo "$PASS passed, $FAIL failed"
[[ "$FAIL" -eq 0 ]]
