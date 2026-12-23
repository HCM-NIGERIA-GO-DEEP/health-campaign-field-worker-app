# Set up a machine and build an APK

Follow the steps in order. All commands run in bash (on Windows: Git Bash), from the top folder of the repo.
If a step stops with a message that you cannot solve, tell the team, so that we can correct this page.

## 1. Tools

| Tool | Version |
| --- | --- |
| Flutter | The one in [.fvmrc](../../.fvmrc). Another version changes `pubspec.lock` and can change test results |
| Java | 17, not newer: Gradle 7.4 cannot run on a newer one. Flutter takes the Java of Android Studio first, and a new Android Studio has a newer one. If `flutter doctor -v` does not show 17, install JDK 17 and run `flutter config --jdk-dir <its folder>` |
| Android SDK | Platform 34 and the command line tools. Accept the licences with `flutter doctor --android-licenses` |
| Git | Any recent version. Windows: 2.40 or newer |
| Bash | 5. Windows: it comes with Git. Mac: `brew install bash` |

`flutter doctor` must show no problem for Flutter and for the Android toolchain.

## 2. Code and config

```bash
git clone https://github.com/HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app.git
cd health-campaign-field-worker-app
git checkout smc-mc-base-push-apk-updates-ci-dev
bash tools/release/get_settings.sh
```

That is the branch of the Bauchi UAT test release. For another release, ask the person who makes the releases.

The config (the JSON files that say what each screen shows) is in a repo of its own. The last command puts it in
`apps/health_campaign_field_worker_app/assets/configs`, at the commit in
[settings-pin.json](../../tools/release/settings-pin.json). It stops when that folder has unsaved work.

**Did you have this repo already?**

- Delete `apps/health_campaign_field_worker_app/pubspec_overrides.yaml` on this branch. The local packages are now in
  `pubspec.yaml`, and an old private file wins over it. Keep a copy: other branches still need it.
- Do you use FVM? This branch has a `.fvmrc` in the top folder, which replaces your own one there. Git removes it again
  when you go to a branch without it: run `fvm use` there.
- Windows: the scripts can still have old line endings (`$'\r': command not found`). This writes them again. It would
  also undo your changes in them, so look at `git status` first:

  ```bash
  git ls-files -z '*.sh' | xargs -0 rm && git ls-files -z '*.sh' | xargs -0 git checkout --
  ```

## 3. Private files

Get these from the person who makes the releases. Do not send them by chat or email, and never commit them.
Git ignores them.

| File, in `apps/health_campaign_field_worker_app/` | What it is |
| --- | --- |
| `.env` | The server and the app options of one state |
| `android/key.properties` | The name and the passwords of the signing key |
| The key file, `.jks` | Put it where `storeFile` in `key.properties` says. A short path starts in `android/app/` |

Phones accept an update only when it has the same key as the installed app. A wrong key builds without an error.

## 4. Install and build

```bash
cd apps/health_campaign_field_worker_app
flutter pub get --enforce-lockfile
flutter build apk --release --build-name 2.2.130 --build-number 130
```

- Does the install say `Unable to satisfy pubspec.yaml using pubspec.lock`? Do not leave out `--enforce-lockfile`, as the
  message suggests: the APK would get other package versions than the tested ones. Look for an old
  `pubspec_overrides.yaml` and check your Flutter version.
- Give the version in the command. Do not change it in `pubspec.yaml`. The number must be higher than the one of the
  live app, or phones refuse the update.
- The APK is `build/app/outputs/flutter-apk/app-release.apk`.

## 5. Check your machine

In the top folder of the repo again:

```bash
cd ../..
bash tools/release/clean_checkout_test.sh --tests --build
```

This clones the current commit into a new folder, and installs, tests and builds it there. Each line must start with
`PASS`. It takes about 20 minutes, and longer the first time. It does not test changes that you did not commit.

## Check your APK

An APK does not show what it was made from. This command reads the finished APK and says it. Use it before you send an
APK to other people:

```bash
bash tools/release/check_apk.sh bauchi-uat 2.2.130+130
```

Give the state and the version of your build command. Without a file name it takes the APK of the last release build.
For another file, add its name at the end. Do not change files or the branch while a build runs, because the APK gets
the commit before the build ends.

It checks the package, version, signing key, server, Firebase project, app commit and config, and if GitHub shows the
commit as green. It takes less than a minute. The report is next to the APK and has no private values, so you can send
it with the APK.

| Result | What to do |
| --- | --- |
| `Passed.` | Nothing. The last line of the report says what was not checked |
| `Not passed.` | Do not publish this APK. Look at the lines with `FAIL`, correct the problem and build again. If the only problem is `not on GitHub, push it`, you do not need a new build: push the commit to this branch or to `ci-demo/<name>`, wait for the green run, and run the command again |
| `Not passed yet.` | A check could not run. Look at the lines with `NOT RUN`, do what they say, and run the command again. You do not need a new build |

- `COMMIT` passes only when all your changes in `apps/` and `packages/` are committed and pushed. An old
  `pubspec_overrides.yaml` in the app folder counts as a change too. Does it say that your folder is at another commit?
  Then this can be an older APK, because a build that fails leaves the old file there.
- `SERVER` fails when the app folder has more files like `.env-prod`. The build packs them all, and everybody who has the
  APK can read them. Move them out of the app folder and build again.
- `CONFIG` needs the config commit in your config folder. Is it missing? Run `git fetch` there.
- `SOURCE` needs a finished green run on GitHub, see "Check before you push".
- The command needs Java. If it does not find it, set `JAVA_HOME` to your JDK folder. `flutter doctor -v` shows that folder.
- It does not look at the other lines of `.env`, at the Flutter version, and at the config on the server. Phones use that
  config first.

**The first time**, the command needs to know the right values of the state. Take them from an APK that phones already
run, not from the APK that you want to check:

```bash
bash tools/release/check_apk.sh --save bauchi-uat <APK that phones already run>
```

This writes them to `tools/apk-values.env`. That file is private: do not send it by chat or email. Git ignores it. It has
one part for each state and environment, and you can change a value there by hand. Does the command say
`Not in this APK: UPDATE_RELEASE_REPO`? Then that APK has no updates inside the app. If your new APKs have them, write the
repo into that line.

## Check before you push

```bash
bash tools/ci/check.sh
```

This checks the config, the install, the code and all tests in your folder, with the changes that you did not commit.
It takes 5 to 15 minutes. It goes on after a failure where it can, so that you see more than one problem at once. Push when it ends with
`All checks passed.`

GitHub runs the same command after each push to this branch, and also the tests of our scripts. So after a change in
`tools/`, run its test too, for example `bash tools/test/ci_check_test.sh`. The result is on the
[Actions page](https://github.com/HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app/actions) and next to the commit:
green is good, red shows the check that failed. GitHub does not stop a push with a problem.

## Fixes of other branches

```bash
bash tools/ci/missing_fixes.sh
```

This shows the changes of `azm-develop`, `smc-nmep-develop`, `smc-mc-develop` and `smc-mc-base` (in the config
`feat/smc-mc-base`) that this branch does not have, in the app and in the config. It needs the network, and it changes no
branch and no file of yours. Run it before you repair something, because another branch can have the fix already, and run
it before a release. GitHub does not show this report yet. That comes when the first decisions are in the list.

Decide on each line below "New" once, for the whole team. `git show <number>` shows the change. For a line that starts
with "Config", run it in `apps/health_campaign_field_worker_app/assets/configs`.

1. Copy the line to the end of [decisions.md](../../tools/fix_ledger/decisions.md). Do not type it.
2. Write the decision in it. "later": we want it, or it is not decided yet. "not needed": we have it in another form, or
   it is not for us.
3. Write a short reason, and commit the file.

The list is public: no names of people, no addresses, no passwords, and nothing about an open security problem. Is the
change a security fix? Then take it now. A line with "later" would tell everybody that the problem is still open.

To take a change, use `git cherry-pick <number>`. For the config, also follow "Change the config" below: a change counts
only when `settings-pin.json` names a commit that has it. Most lines with "later" then leave the report by themselves. A
line stays when you changed the cherry-pick or wrote the repair yourself, or when the lines next to the change are
different here. Then change it to "not needed", with the reason "already here as <number of our commit>".

`NOT CHECKED` means that a branch was not compared, so it can have new fixes. The report says why. The command does not
look at campaign branches and ITN branches.

## Change the config

`get_settings.sh` puts the config at a commit, not on a branch. So go to the branch first:

1. In `apps/health_campaign_field_worker_app/assets/configs`: `git fetch && git checkout <branch in settings-pin.json> && git pull`.
2. Make the change, commit it and push it.
3. Put the new commit (`git rev-parse HEAD` in that folder) in `tools/release/settings-pin.json`, and commit that file in
   the app repo.
4. Check before you push, as above.
