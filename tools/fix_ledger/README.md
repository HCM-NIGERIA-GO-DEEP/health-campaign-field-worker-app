# fix_ledger

A small command-line tool that keeps campaign branches and the fix ledger
branch in sync. It compares two branches and tells you, commit by commit:

- **check** — which fixes from the ledger are MISSING on your branch
- **pending** — which fixes on your branch never made it BACK to the ledger

It is cherry-pick aware: a fix already cherry-picked to your branch (different
commit id, same change) counts as present — it will never ask you to apply
anything twice. Nothing is automatic: the tool prints a list and a ready-made
`git cherry-pick` command; you decide what to run.

A third command, **report**, compares our branch with several other branches at
once and remembers decisions. See the next section. The steps after it are about
`check` and `pending`.

**For `check` and `pending`, this folder is the whole package.** To give the tool
to someone, copy or zip `tools/fix_ledger/` — code, this doc, and `ignored.txt`
are all inside. `report` works only in this repo: it also needs
`tools/ci/missing_fixes.sh`, `tools/release/settings-pin.json` and the config
folder.

---

## report — what do the other branches have that we do not?

```
bash tools/ci/missing_fixes.sh
```

It compares `HEAD`, and the config commit in `tools/release/settings-pin.json`,
with these branches of `origin`:

| Repo | Branches |
|------|----------|
| App | `azm-develop`, `smc-nmep-develop`, `smc-mc-develop`, `smc-mc-base` |
| Config | `azm-develop`, `smc-nmep-develop`, `smc-mc-develop`, `feat/smc-mc-base` |

It fetches them itself, into its own refs (`refs/fix-ledger/...`). Your
branches, files, tags and `origin/*` stay as they are. It shows every change,
not only those with `fix:` or `feat:` in the title. Work that is in no commit
does not count.

**When a change is new:** copy its line from the report to `decisions.md`. Write
one of these decisions, and a reason. Then commit the file.

| Decision | Meaning | In the next report |
|----------|---------|--------------------|
| `later` | We want it, or nobody decided yet | Listed under "Later", no warning |
| `not needed` | We have it in another form, or it is not for us | Only counted |

- `decisions.md` is public. No names of people, no address, no password.
- In a title, the report puts `(address)` in place of a web address, an e-mail or
  a login like `user@host`. It does not see a bare server name, an IP address, a
  folder path or a password in plain words: do not copy such a title to the list
  (the change then stays new), and write nothing private in the title of a commit.
- A line also covers an equal copy of the commit on another branch. A copy with
  other content, or on the same branch, is new.
- After a merge into our branch the line is done. You can leave it in the file.
- After `git cherry-pick` the line is done only when the changed lines and the
  lines next to them are the same in ours. If not, the report shows
  `like our <number>`. Look at both, then change the line to `not needed`, with
  the reason "already here as `<number>`".
- After a repair that you wrote yourself, change the line in the same way. Until
  then it stays in the report, also when the text is equal: git ignores spaces,
  and does not compare the place in the file.
- A change of the config leaves the report only when
  `tools/release/settings-pin.json` names a config commit that has it, and that
  file is committed.
- Git keeps the lines of both when two people change the list at the same time
  (`merge=union` in `.gitattributes`). So when both change the same line, or one
  changes the last line and the other adds one, both versions stay. If their
  decisions differ, the report names both as wrong: delete one.
- **NOT CHECKED** means that the branch was not compared. The reason is next to
  it. It does not mean "nothing new".
- **Not seen:** campaign and ITN branches, a fix that we had and lost by a
  revert or in a merge, a fix that was made inside a merge, and a change of only
  `pubspec.yaml`. For a merge or a change of only `pubspec.yaml` you can write a
  line by hand. With `later` it stays in the report until we have that commit
  itself: after a pick, change the line.

Exit code: `0` = a report was written, `2` = wrong use, or `decisions.md` is
missing, `1` = anything else.

---

## Step 0 — prerequisites

1. Flutter SDK installed (the tool runs on the Dart that ships with Flutter):

   ```
   dart --version
   ```

2. The app repo cloned (and the config repo too, if you'll check config
   branches).

## Step 1 — get the tool

If `tools/fix_ledger/` exists in your clone, you have it. Otherwise copy this
folder from another clone to `tools/fix_ledger/` in your repo
(any location works — the repo path is passed with `--repo` if you keep it
elsewhere).

## Step 2 — one-time setup

```
cd tools/fix_ledger
dart pub get
```

## Step 3 — fetch, so the comparison sees the latest state

```
git fetch origin
```

Do this every time before using the tool. Stale refs = wrong answers. If your
local copy of a branch is behind origin, the tool prints a note — prefer the
`origin/...` name when you see it.

## Step 4 — check your branch: "what am I missing?"

Run from `tools/fix_ledger`:

```
dart run fix_ledger check <your-branch>
```

Examples:

```
dart run fix_ledger check feat/smc-mc-oyo
dart run fix_ledger check                      # defaults to the checked-out branch
dart run fix_ledger check origin/feat/smc-mc-borno
```

> **`--base` note:** the default ledger branch is `smc-mc-base`. To compare
> against a different ledger branch, pass it explicitly:
> `dart run fix_ledger check <your-branch> --base <ledger-branch>`

## Step 5 — read the output

```
Fixes on smc-mc-base missing from feat/smc-mc-oyo: 20             <- fixes to review

  ca3ee4703d6a  2026-08-04  fix: refine task status checks ...     <- one line per missing fix
  ...

Already present (patch-equivalent cherry-picks): 1                 <- already on your branch
Ignored (ignored.txt): 4                                           <- identity commits, never propagate
Non-fix commits skipped: 7 (use --all to include)                  <- chore/docs etc., hidden by default

To apply (run on feat/smc-mc-oyo, oldest first):
  git cherry-pick de2c47212855 03c74355585 ...                     <- copy-paste, already ordered
```

Exit code: `0` = nothing missing, `1` = missing fixes found, `2` = error.

In a terminal the output is colored: `fix:` prefixes yellow, `feat:` prefixes
cyan, the missing count red (or green when 0). Colors turn off automatically
when output is piped to a file.

## Step 6 — apply the missing fixes

1. Be ON your branch with a clean tree: `git checkout <your-branch>` and
   `git status`.
2. Copy the `git cherry-pick ...` line from the output and run it.
3. On conflict: resolve, `git add <files>`, `git cherry-pick --continue`
   (or `--abort` and ask the fix author).

## Step 7 — re-run until clean

```
dart run fix_ledger check <your-branch>
```

Expected: `... : 0` and `Nothing to do.`

**Heads-up:** a cherry-pick you hand-modified during conflict resolution has a
different patch-id, so it may still be listed (the tool over-reports rather
than hides). Verify by hand; don't re-pick.

## Step 8 — reverse direction: "did I forget to move fixes back?"

```
dart run fix_ledger pending <your-branch>
```

Lists your branch's commits that are not in the ledger. To move them:

```
git checkout smc-mc-base
git cherry-pick <shas from the output, oldest first>
```

## Step 9 — config repo (same two questions, config branches)

```
dart run fix_ledger check <config-branch> --base feat/smc-mc-base --repo <path-to-hcm-solution-config>
```

Example (config repo cloned next to the app repo):

```
dart run fix_ledger check feat/taraba-base-configs --base feat/smc-mc-base --repo ../../../hcm-solution-config
```

- First run on the config repo can take a couple of minutes (partial clone);
  later runs are fast. `--since 2026-07-01` bounds it.
- This proves the fix is on the config **branch**. Uploading to MDMS per
  environment is still a manual step the tool cannot see.

## Options

| Flag | Meaning |
|------|---------|
| `--base <ref>` | Ledger branch to compare against (default `smc-mc-base`) |
| `--repo <path>` | Run against another repo (e.g. the config repo) |
| `--all` | Also list non-`fix:`/`feat:` commits (chore, docs, ...) |
| `--since <date>` | Only consider commits after this date, e.g. `2026-07-01` (faster on big comparisons; fixes cherry-picked before the date won't be matched) |
| `--ignore-file <path>` | Alternate ignore list (default: `ignored.txt` in this folder) |
| `--no-color` | Disable colored output (color is auto-disabled anyway when piped to a file) |
| `-h`, `--help` | Usage help |

## ignored.txt — commits that must NEVER propagate

Some commits belong to exactly one campaign: package name, application
id/label, firebase id, hardcoded tenant campaign ids. Add their sha (7+ chars)
to `ignored.txt` in this folder — one per line, `#` for comments — instead of
cherry-picking them. Takes effect immediately.

## How it decides (and when it is wrong)

A commit counts as present on the other branch if it is reachable there
(merge) or patch-equivalent (clean cherry-pick, via `git patch-id`). Blind
spots:

1. A cherry-pick **adjusted during conflict resolution** shows as "missing" —
   verify by hand (safe direction: over-reports, never hides).
2. Git state only — a config fix on the branch can still be missing from MDMS.

## Troubleshooting

| Symptom | Cause / fix |
|---------|-------------|
| `Base branch '...' not found` | The base branch isn't in your clone — `git fetch origin`, or pass an existing one via `--base` |
| `Branch 'x' not found` | Typo, or branch only on origin — `git fetch origin` |
| `note: local '...' differs from 'origin/...'` | Local branch is stale; fetch, or use the `origin/...` name |
| Config repo run very slow | First run on a partial clone downloads file data; wait once, or add `--since <date>` |
| An applied fix is still listed | It was modified during conflict resolution (different patch-id). Verify by hand; don't re-pick |
| `git error: ...` | Underlying git command failed; message is git's own — usually a bad ref or path |

## Development

Pure logic lives in `lib/src/core/` (fully unit-tested), git calls in
`lib/src/git/git_cli.dart`, wiring in `lib/src/cli.dart` and `lib/src/report.dart`.
`test/report_test.dart` tries the rules of `report` on small real git repos. Run
checks with:

```
dart analyze && dart test
```
