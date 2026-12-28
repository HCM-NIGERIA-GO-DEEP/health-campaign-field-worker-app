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

Phones accept an update only when it has the same key as the installed app. A wrong key builds without an error. If the key
is lost, nobody can update these phones any more. So keep a second copy of the key file and its passwords in a safe place
outside of this repo, and let a second person know where it is.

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
  live app, or phones refuse the update. The live number is `versionCode` in this file:
  `https://github.com/<update repo>/releases/latest/download/manifest.json`. The update repo is `UPDATE_RELEASE_REPO` in
  `.env`.
- The APK is `build/app/outputs/flutter-apk/app-release.apk`.

## 5. Check your machine

In the top folder of the repo again:

```bash
cd ../..
bash tools/release/clean_checkout_test.sh --tests --build
```

This clones the current commit into a new folder, and installs, tests and builds it there. It must end with
`All steps passed.` It takes about 20 minutes, and longer the first time. It does not test changes that you did not commit.

## Check your APK

An APK does not show what it was made from. This command reads the finished APK and says it. Use it before you send an
APK to other people:

```bash
bash tools/release/check_apk.sh bauchi-uat 2.2.130+130
```

Give the state and the version of your build command. Without a file name it takes the APK of the last release build.
For another file, add its name at the end. Do not change files or the branch while a build runs, because the APK gets
the commit before the build ends.

It checks the package, version, signing key, server, Firebase project, app commit, permissions and config, and if the
source checks on GitHub are green. It takes less than a minute. The report is next to the APK and has no private values,
so you can send it with the APK.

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
- `CONTENTS` compares the permissions, the Android versions and the processor types with
  [apk_contents.txt](../../tools/release/apk_contents.txt). A new plugin can add a permission, and our own code does not
  show that. Is the change wanted? Then change the list, commit and push it, and build again. An app commit from before
  this list cannot pass.
- `CONFIG` needs the config commit in your config folder. Is it missing? Run `git fetch` there.
- `SOURCE` needs a finished green run on GitHub, see "Check before you push". A cancelled run does not count.
- The command needs Java. If it does not find it, set `JAVA_HOME` to your JDK folder. `flutter doctor -v` shows that folder.
- It does not look at the other lines of `.env`, at the Flutter version, and at the config on the server. Phones use that
  config first, see "Compare the config on the server".

**The first time**, the command needs to know the right values of the state. Take them from an APK that phones already
run, not from the APK that you want to check:

```bash
bash tools/release/check_apk.sh --save bauchi-uat <APK that phones already run>
```

This writes them to `tools/apk-values.env`. That file is private: do not send it by chat or email. Git ignores it. It has
one part for each state and environment, and you can change a value there by hand. Does the command say
`Not in this APK: UPDATE_RELEASE_REPO`? Then that APK has no updates inside the app. If your new APKs have them, write the
repo into that line.

**No phone has an APK of this state yet?** Then use `--save` with the new APK. Before the first check, the person who
makes the releases compares each value in `tools/apk-values.env` with its source: the key with the signing key, the
server and tenant with the owner of the server, and the Firebase values with the Firebase project. Without this, the
command compares the APK with itself, and a wrong value passes.

## Release

1. **Build** the APK with the command in section 4, and a new version. Before that, commit and push all changes, and wait
   until the source checks on GitHub are green.
2. **Check** it, see "Check your APK". The result must be `Passed.`
3. **Publish** it. Phones of this state then offer the update:

```bash
bash tools/github_publish.sh
```

The last command does not build. It takes the APK of the last release build, and it stops if this file was not checked or
did not pass. So after a new build, check again.

It needs the file `tools/secrets.env` with the line `GITHUB_TOKEN=...`. That file is private: do not send it by chat or
email. It also needs `ANDROID_HOME`, the folder of your Android SDK, and Java. If it does not find Java, set `JAVA_HOME`
to your JDK folder. `flutter doctor -v` shows that folder.

| It asks | Your answer |
| --- | --- |
| `Is this release required for every older build?` | `y`: all older apps must take this update. Enter: nothing changes, and an earlier requirement stays |
| `Lock Home on older builds until they update?` | It asks this only if an update is required. `y`: older apps cannot start work from Home before the update. Enter: no lock |
| `Type the repo name to publish:` | First compare the version, server and tenant above the question, and look at the size: is the APK much bigger than the live one? Then type the name after `Repo`. With another answer it publishes nothing |

Is this the first release in the update repo? Then the repo needs at least one commit, for example a README. Use
`FIRST_RELEASE=yes bash tools/github_publish.sh`. All went well when it ends with `Live: phones now get v2.2.130.`

## After a bad release

Phones cannot go back to an older version. So the repair is always a new release with a higher number.

1. **Stop it.** Delete the bad release on the releases page of the update repo. Then open
   `https://github.com/<update repo>/releases/latest`. It must show the last good version. If not, edit that release and
   select "Set as the latest release". Phones that have not downloaded the bad version yet do not get it any more.
2. **Choose the code.** Correct the fault on the branch. Or go back: the text of the last good release names its commit. Use
   `git checkout <that commit>` and then `bash tools/release/get_settings.sh`. Phones use the config on the server first,
   and that one does not go back by itself: see "Compare the config on the server".
   Did the bad release change `schemaVersion` in `packages/digit_data_model/lib/data/local_store/sql_store/sql_store.dart`?
   Then do not go back, because phones that have it already changed their database.
3. **Build, check and publish** as above. The number must be higher than the one of the **bad** release. The publish command
   compares it only with the release that is live now.
4. Answer `y` to `Is this release required for every older build?` if the bad version can damage data.

Does the bad version not even start? Then it cannot offer the update. Send the new APK to these phones and install it over
the app. Do not remove the app first: that deletes the records that are not on the server yet.

## Check before you push

```bash
bash tools/ci/check.sh
```

This checks the config, the install, the code and all tests in your folder, with the changes that you did not commit.
It takes 5 to 15 minutes. It goes on after a failure where it can, so that you see more than one problem at once. Push when it ends with
`All checks passed.`

A check with tests is also red when fewer tests ran than [lowest_tests.txt](../../tools/ci/lowest_tests.txt) says, because
a merge can lose test files. Did you add tests? Then raise the number there by as many, in the same commit.

GitHub runs the same command after each push to this branch. It also runs these two, which `check.sh` does not:

- `bash tools/ci/android.sh` compiles the Kotlin and Java code, looks for new permissions and runs the Kotlin tests. Run it
  after a change in Kotlin, Gradle, a manifest or the plugins. It needs no `.env` and no key, and it makes no APK.
- The tests of our scripts. After a change in `tools/`, run its test, for example `bash tools/test/ci_check_test.sh`.

The result is on the [Actions page](https://github.com/HCM-NIGERIA-GO-DEEP/health-campaign-field-worker-app/actions) and next
to the commit: green is good, red shows the check that failed. GitHub does not stop a push with a problem. Is it red? The person who
pushed repairs it, or takes the push back with `git revert`. GitHub tells only that person, so look at the page also before
you start new work.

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

`get_settings.sh` puts the config at a commit, not on a branch. It also says how many newer commits the branch has. The app
does not get those until you do step 3. To change the config, go to the branch first:

1. In `apps/health_campaign_field_worker_app/assets/configs`: `git fetch && git checkout <branch in settings-pin.json> && git pull`.
2. Make the change, commit it and push it.
3. Put the new commit (`git rev-parse HEAD` in that folder) in `tools/release/settings-pin.json`, and commit that file in
   the app repo.
4. Check before you push, as above.
5. When phones have an app with this commit, compare the config on the server as described below. If the module has no
   line in part 2 and 3, put it on the server. Then save the answer of the server again and compare once more. Until then
   phones keep the config that is on the server.

## Compare the config on the server

Phones use the config on the server first. They use the copy in the APK only for a module that they never got from the
server. This command shows where the server is different from the config of one app:

```bash
dart tools/server_config/check.dart --app <app commit> <saved answer>
```

- **App commit:** the one that phones run now. The report of "Check your APK" names it. An app from before 22 December 2026
  does not name its config. Then use `--app HEAD` on this branch, and see "Older apps" below. An app of another branch does
  not name it either: this command cannot check that app, also not with `--app HEAD`.
- **Saved answer:** the answer of the server of the app to the search below. Save the search as `search.json` in a folder
  outside of the repo:

```json
{
  "RequestInfo": {"authToken": "<token>"},
  "MdmsCriteria": {
    "tenantId": "<tenant>",
    "schemaCode": "HCM-ADMIN-CONSOLE.FormConfig",
    "filters": {"project": "<campaign ID>"},
    "limit": 100
  }
}
```

Then run this command in that folder:

```bash
curl -sS --fail-with-body -H 'Content-Type: application/json' --data-binary @search.json -o answer.json https://<server>/mdms-v2/v2/_search
```

If it prints an error, correct that first. Then go back to the top folder of the repo and run the comparison with the full
path of `answer.json`. Both files are private: do not send them by chat or email, and delete them after the comparison. Do
not save the answer with `ConvertTo-Json` of PowerShell, because that cuts the deeper parts.

Without `limit` the server gives only 10 records. Without `filters` it gives the records of all campaigns: then the command
lists them, and you add `--project <campaign ID>`.

It takes less than a minute, and it changes nothing on the server and none of your files. The report has no private
values, so you can send it. It is in `apps/health_campaign_field_worker_app/build/server-config/report.md`. Send this
file, not the text on the screen: the screen also shows the campaign ID and the tenant.

| Part of the report | What it means | What to do |
| --- | --- | --- |
| 1. Not on the server yet | The server has an older version. The report names the commits that are missing there | Put the module on the server, but only if it has no line in part 2 and 3: a paste replaces all screens of a module |
| 2. Only on the server | Somebody changed it on the server. It is in no commit | Take the change into our config first, or decide to drop it. Only then paste our file |
| 3. Same as another commit | The server has the version of another branch, or one that is newer than this app | Find out which one is right |
| 4. Does not fit the app | The server asks for something that this app does not have, or has a screen twice | Correct the config, or wait until phones have an app with it. If the screen is also in part 1, our file repairs it |

More words in the report:

- `(partly there)`: some places of this screen are as in our config, some are older. The report shows them below "Partly
  there". Look at them before you paste: somebody can also have removed something on the server.
- `(see part 2)`: this screen is older, and somebody also changed it on the server.
- `NOT RUN`: this module was not compared, for example because it is not in the saved file, or because the app reads no
  module with this name. Then phones never use it: correct the `name` at the top of the file, and paste it again.
- `This answer may be cut off`: the file has exactly 10 or 100 records. Search again with a higher `limit`, if yours was
  not higher already.

**Older apps:** with `--app HEAD` the report is about our newest app, not about the app on the phones:

- "Older" in part 1 can be right for these phones. Do not put our config on the server because of this report. First give
  the phones a new app.
- An empty part 4 does not mean that the config fits the older app. But a screen that is there twice, or a link to a screen
  that is not there, is wrong for the older app too.

In a script: the command ends with 0 if there is nothing to look at, with 1 if there is something, and with 2 if it could
not compare.

Our config repo is public. So never take names of people, phone numbers or other private texts from the server into it.
