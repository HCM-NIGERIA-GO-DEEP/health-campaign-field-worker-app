#!/usr/bin/env bash
# Puts the screen settings (assets/configs) at the commit named in
# settings-pin.json. Stops when that could lose somebody's work.
#   bash tools/release/get_settings.sh           clone, or move to the commit
#   bash tools/release/get_settings.sh --check   only look; needs no network
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIN="$HERE/settings-pin.json"
APP="$(cd "$HERE/../../apps/health_campaign_field_worker_app" && pwd)" || exit 1
DIR="$APP/assets/configs"
export GIT_TERMINAL_PROMPT=0

die() { echo "get_settings: $*" >&2; exit 1; }
field() { sed -nE "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"([^\"]*)\".*/\1/p" "$PIN" 2>/dev/null; }
in_dir() { git -C "$DIR" "$@"; }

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
    die "there are no settings in $DIR. Run: bash tools/release/get_settings.sh"
  git clone -q --branch "$branch" "$repo" "$DIR" ||
    die "Could not clone branch '$branch' of the settings repo."
fi

# In a folder with a broken .git, git answers for the app repo around it, and
# the commands below would move that one.
prefix="$(in_dir rev-parse --show-prefix 2>/dev/null)" && [[ -z "$prefix" ]] ||
  die "$DIR is not a git clone that works. Move that folder away, then run this again."

# New and ignored files count only in json/: Flutter packs all files of that folder.
status="$(in_dir status --porcelain --untracked-files=all --ignored)" ||
  die "git cannot read $DIR."
unsaved="$(grep -E '^(\?\?|!!) "?json/|^[^?!]' <<<"$status")"
# Git does not report changes in these (skip-worktree, assume-unchanged).
unsaved+="$(in_dir ls-files -v | grep '^[a-zS]')"
[[ -z "$unsaved" ]] || die "the settings folder has unsaved changes. Commit them or move them away:
$unsaved"
head="$(in_dir rev-parse HEAD)" || die "git cannot read $DIR."

if [[ "$mode" == --check ]]; then
  [[ "$head" == "$commit" ]] ||
    die "the settings are at ${head:0:9}, but settings-pin.json says ${commit:0:9}. Run: bash tools/release/get_settings.sh"
  echo "Settings: ${commit:0:9}, no unsaved changes."
  exit 0
fi

in_dir fetch -q "$repo" "+refs/heads/$branch:refs/remotes/settings-pin/$branch" ||
  die "Could not get branch '$branch' of the settings repo. Is there a network?"
in_dir merge-base --is-ancestor "$commit" "refs/remotes/settings-pin/$branch" 2>/dev/null ||
  die "commit ${commit:0:9} is not on branch '$branch' on GitHub. Push the settings commit, or correct settings-pin.json."

if [[ "$head" != "$commit" ]]; then
  [[ -n "$(in_dir branch -r --contains "$head")" ]] ||
    die "the settings folder is at ${head:0:9}, which is not on GitHub. Push it first, so that it cannot get lost."
  in_dir -c advice.detachedHead=false checkout -q --no-overwrite-ignore --detach "$commit" ||
    die "git could not move the settings to ${commit:0:9}."
fi
echo "Settings: ${commit:0:9} from branch '$branch'."
