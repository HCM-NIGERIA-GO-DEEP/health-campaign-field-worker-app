#!/usr/bin/env bash
# Puts the config (assets/configs) at the commit named in
# settings-pin.json. Stops when that could lose somebody's work.
#   bash tools/release/get_settings.sh           clone, or move to the commit
#   bash tools/release/get_settings.sh --check   only look; also works without a network
# Both say how many newer commits the branch has. The app does not get those.
set -uo pipefail
unset $(git rev-parse --local-env-vars) # set in a git hook: git would then change the app repo

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIN="$HERE/settings-pin.json"
APP="$(cd "$HERE/../../apps/health_campaign_field_worker_app" && pwd)" || exit 1
DIR="$APP/assets/configs"
export GIT_TERMINAL_PROMPT=0
# A network that hangs: git gives up after 2 minutes with almost no data.
GIVE_UP=(-c http.lowSpeedLimit=1000 -c http.lowSpeedTime=120)

die() { echo "get_settings: $*" >&2; exit 1; }
field() { sed -nE "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"([^\"]*)\".*/\1/p" "$PIN" 2>/dev/null; }
in_dir() { git -C "$DIR" "$@"; }
not_known() { notice "GitHub did not answer, so newer commits on branch '$branch' are not known."; }
notice() { echo "$1"; [[ -z "${GITHUB_ACTIONS:-}" ]] || echo "::warning::$1"; }

# Compares the pin with the branch on GitHub. Only informs.
tell_newer() { # the ref that git fetch just wrote. Not FETCH_HEAD: another fetch can empty that
  local number
  in_dir merge-base --is-ancestor "$commit" "$1" 2>/dev/null
  if [[ $? -eq 1 ]]; then # with another number, git could not compare
    notice "Commit ${commit:0:9} is not on branch '$branch' on GitHub any more. Correct settings-pin.json."
    return
  fi
  number="$(in_dir rev-list --count "$commit..$1" 2>/dev/null)"
  if [[ -z "$number" ]]; then
    not_known
  elif [[ "$number" == 0 ]]; then
    echo "Newer commits on branch '$branch': 0."
  else
    notice "Newer commits on branch '$branch': $number. The app does not get them until somebody moves the pin: see 'Change the config' in docs/release/SETUP.md."
  fi
}

[[ $# -eq 0 || ( $# -eq 1 && "$1" == --check ) ]] ||
  die "unknown option in '$*'. Use no option, or only --check."
mode="${1:-move}"

repo="$(field repo)" branch="$(field branch)" commit="$(field commit)"
[[ -n "$repo" && -n "$branch" && "$commit" =~ ^[0-9a-f]{40}$ ]] ||
  die "$PIN needs a repo, a branch and a commit of 40 characters."

if [[ ! -e "$DIR/.git" ]]; then
  [[ -z "$(ls -A "$DIR" 2>/dev/null)" ]] ||
    die "$DIR is not a git clone. Move that folder away, then run this again."
  [[ "$mode" == move ]] ||
    die "there is no config in $DIR. Run: bash tools/release/get_settings.sh"
  git "${GIVE_UP[@]}" clone -q --branch "$branch" -- "$repo" "$DIR" ||
    die "Could not clone branch '$branch' of the config repo."
fi

# In a folder with a broken .git, git answers for the app repo around it, and
# the commands below would move that one.
prefix="$(in_dir rev-parse --show-prefix 2>/dev/null)" && [[ -z "$prefix" ]] ||
  die "$DIR is not a git clone that works. Move that folder away, then run this again."

# New and ignored files count only in json/: Flutter packs all files of that folder.
# On Windows, git says nothing about a.json that was A.json, but the APK gets the new name.
status="$(in_dir -c core.ignorecase=false status --porcelain --untracked-files=all --ignored)" ||
  die "git cannot read $DIR."
unsaved="$(grep -iE '^(\?\?|!!) "?json/|^[^?!]' <<<"$status")"
# Git does not report changes in these (skip-worktree, assume-unchanged).
unsaved+="$(in_dir ls-files -v | grep '^[a-zS]')"
[[ -z "$unsaved" ]] || die "the config folder has unsaved changes. Commit them or move them away:
$unsaved"
head="$(in_dir rev-parse HEAD)" || die "git cannot read $DIR."

if [[ "$mode" == --check ]]; then
  [[ "$head" == "$commit" ]] ||
    die "the config is at ${head:0:9}, but settings-pin.json says ${commit:0:9}. Run: bash tools/release/get_settings.sh"
  [[ -n "$(in_dir for-each-ref --contains "$commit" "refs/remotes/*/$branch")" ]] ||
    die "as far as this machine knows, commit ${commit:0:9} is not on branch '$branch' on GitHub. Push the config commit, or correct settings-pin.json. Already done? Run: bash tools/release/get_settings.sh"
  echo "Config: ${commit:0:9}, no unsaved changes."
  # A ref of its own: a check must not change the branches that this clone knows.
  seen="refs/settings-check/$branch"
  limit=() # a Mac has no timeout
  ! command -v timeout >/dev/null || limit=(timeout 30)
  if "${limit[@]}" git "${GIVE_UP[@]}" -C "$DIR" fetch -q --no-write-fetch-head -- "$repo" "+refs/heads/$branch:$seen" 2>/dev/null; then
    tell_newer "$seen"
  else
    not_known
  fi
  exit 0
fi

in_dir "${GIVE_UP[@]}" fetch -q -- "$repo" "+refs/heads/$branch:refs/remotes/settings-pin/$branch" ||
  die "Could not get branch '$branch' of the config repo. Is there a network?"
in_dir merge-base --is-ancestor "$commit" "refs/remotes/settings-pin/$branch" 2>/dev/null ||
  die "commit ${commit:0:9} is not on branch '$branch' on GitHub. Push the config commit, or correct settings-pin.json."

if [[ "$head" != "$commit" ]]; then
  [[ -n "$(in_dir branch -r --contains "$head")" ]] ||
    die "the config folder is at ${head:0:9}, which is not on GitHub. Push it first, so that it cannot get lost."
  in_dir -c advice.detachedHead=false checkout -q --no-overwrite-ignore --detach "$commit" ||
    die "git could not move the config to ${commit:0:9}."
fi
echo "Config: ${commit:0:9} from branch '$branch'."
tell_newer "refs/remotes/settings-pin/$branch"
