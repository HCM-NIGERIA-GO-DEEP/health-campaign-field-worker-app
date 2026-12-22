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

`flutter doctor` must show no problem for Flutter and for the Android toolchain.

## 2. Code and screen settings

```bash
git clone https://github.com/HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app.git
cd health-campaign-field-worker-app
git checkout smc-mc-base-push-apk-updates-ci-dev
bash tools/release/get_settings.sh
```

That is the branch of the Bauchi UAT test release. For another release, ask the person who makes the releases.

The screen settings (what each screen shows) are in a repo of their own. The last command puts them in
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

## Change the screen settings

`get_settings.sh` puts the settings at a commit, not on a branch. So go to the branch first:

1. In `apps/health_campaign_field_worker_app/assets/configs`: `git checkout <branch in settings-pin.json> && git pull`.
2. Make the change, commit it and push it.
3. Put the new commit (`git rev-parse HEAD` in that folder) in `tools/release/settings-pin.json`, and commit that file in
   the app repo.
4. Run `flutter test test/config_lint` in the app folder.
