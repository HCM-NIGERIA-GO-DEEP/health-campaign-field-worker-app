# Publish an update

One command offers a new APK to phones. Three small ones take back a Home lock, stop a bad release, and check a server.
All of them run in bash (on Windows: Git Bash), from the top folder of the repo.

You need:

- Flutter and the Android tools, see [Set up a machine](SETUP.md).
- A publisher account of your own on the server.
- A server that is ready, see "First setup of a server".

One person publishes at a time. Publish on UAT first. When phones have the update there, do the same steps on PROD, with
an APK that was built for PROD: an APK names its server and tenant, and the command publishes it only there.

## Before you publish

1. **Build** with a number that is higher than every number that was ever published on that server, also of a release that
   was stopped.
2. **Check** the APK with `check_apk.sh`, see [Check your APK](SETUP.md#check-your-apk). The result must be `Passed.` The
   report, `<APK>.report.md`, must stay next to the APK. The command publishes only the file that was checked, and no
   setting changes that.
3. **Tell the release chat** what you publish and when.
4. **Must older apps take this update?** Then do not publish in working hours. Every phone downloads the whole APK, and
   the workers must sync their records first.
5. **Does it lock Home?** Then you need the yes of the person who is named for that. Say in the chat that a phone needs
   free space for the APK. Before the first release that locks Home, try on one phone what "The server is down while Home
   is locked" says.

## Publish

```bash
bash tools/release/filestore_publish.sh publish apps/health_campaign_field_worker_app/build/app/outputs/flutter-apk/app-release.apk
```

It does not build. It asks these questions, one after the other:

| It asks | Your answer |
| --- | --- |
| `Publisher account:` | The name of your account |
| `Password for … on … (not shown):` | First compare the name of the server in this line. Then type the password |
| `Is this release required for every older build? [y/N/clear]` | `y`: all older apps must take this update. Enter: nothing changes, and an earlier requirement stays. `clear`: an earlier requirement ends too |
| `Lock Home on older builds until they update? [y/N]` | It asks this only if an update is required. `y`: older apps cannot start work from Home before the update. Enter: no lock. An earlier lock never stays by itself: each release decides again |
| `Release notes in one line (empty: none):` | The text that phones show with the update. It does not ask this for an APK that is live already: its notes stay. Only when `sha256` in the record is broken it asks again. Then type the notes once more, because Enter takes them away |
| `Type … to go on:` | First read the lines above the question: server, tenant, version, required and lock. Look at the size too: is the APK much bigger than the live one? Then type the name of the server and the tenant as the question shows them. With another answer it changes nothing |

Then it works alone:

1. It uploads the APK.
2. It downloads the APK again as a phone does, and compares it.
3. It changes the release record: the entry on the server that tells phones about the release.
4. It reads the record as phones do, until they see the change. This takes about a minute, at most 5.

It is done only when it prints its last line, for example:

```text
2026-12-24 10:15 UTC | published | <package> 2.2.131 (131) | <server>/<tenant> | required below 131 | Home locked | by <account>
```

Copy this line into the release chat, and add the report of the check. The report names the commit, so that everybody can
find the code of this release later. The line names your account, so do not put it in a public place. Did nothing have to
change? Then the last line starts with `Nothing to change`, and that is fine too.

Phones that show no update find the release at their next check: in the background (about every 10 minutes), when Home
opens, or at "Check for updates" in the menu. A phone that shows an update already, and has no lock, looks again when
somebody taps the update, taps "Check for updates" in the menu, or starts the app.

**Is the APK live already?** You can publish the same file again, to change "required", the lock or the notes, to undo a
stop, or when the server lost the file. It must be the same file with its report. A new build is another file, and needs a
higher number. So keep the APK and the report of each release.

**Two settings for special cases.** Write them in front of the command, for example
`FIRST_RELEASE=yes bash tools/release/filestore_publish.sh publish <APK>`:

- `FIRST_RELEASE=yes`: only for the first release of an app on a server.
- `REPAIR=yes`: only when somebody changed the release record by hand and broke it.

### When it stops

A stop starts with `STOP:` and the reason. The next line says what is true on the server now. Is there no next line? Then
nothing was sent. Only after `the tool ended with code`, run `check` first.

| It says | What to do |
| --- | --- |
| `Nothing was changed on the server.` | Correct the problem, and run it again |
| `The APK was uploaded, but the release record was not changed. Phones see what they saw before.` | The same. The file that nobody uses does no harm |
| `The change was sent. It may still arrive.` | Wait a few minutes and run `check`, see "Check a server". Does it show your change? Then you are done. If not, run the command again |
| `No change was sent: the record is like this already. It may still arrive.` | The same. An earlier change is perhaps on its way |
| `It is not known what this run changed on the server.` | The same. Do this also when the run ended without any last line, for example because the window was closed |

The reasons. The first row that fits counts, and `…` stands for a text that changes:

| It stops with | What to do |
| --- | --- |
| `Nobody checked this APK.`, `The check of this APK did not pass.`, `This APK is not the one that was checked.` | Run `check_apk.sh` with this file. Did you copy the APK to another place? Then copy its report too |
| `The APK is not there, or it changed` | A new build replaced the file. Check it again, then publish it |
| `in the APK's .env is not clear.` | In the `.env` of the app, write this value in single quotes with nothing behind it: `NAME='value'`. Then build and check again |
| `MDMS_API_PATH has no value in the APK's .env.` | Give it a value there, or take the line out. Then build and check again |
| `Set BUILD_TOOLS, or ANDROID_HOME to the Android SDK.`, `apksigner does not start.` | Set the folder that it names, see "Settings" |
| `there is no 'dart' here.`, `could not get the packages of the tool.` | Look at your Flutter and your network |
| `is not set, and nobody typed` | A run without a person needs a value for each question, see "Settings" |
| `CONFIRM is not …`, `Not confirmed.` | You named another server or tenant than the APK. Find out which one you want |
| `wrong user or password, or the account is locked` | Compare the account and the password. After too many wrong passwords, wait one hour |
| `this account has no right to do this` | The account needs the rights in "First setup of a server", number 5 |
| `There is no release record for … on this server.` | Is it the first release of this app there? Then use `FIRST_RELEASE=yes`. If not, compare the package and the server |
| `is not above …, the highest that was published here.` | Build with a higher number, and check again |
| `The live release is signed with another key` | Phones could not install this APK over their app. Build with the key of the live release. `REPAIR` does not help here |
| `The live record is broken:`, `The live record is of another app, server, tenant or signing key:` | Somebody changed the record by hand. Talk to that person. Then use `REPAIR=yes` |
| `The live release requires builds below` | Somebody changed the record by hand. Answer `y` or `clear` to the question about "required" |
| `A release can lock Home only when it is required.` | Use `REQUIRED=yes`, or take `LOCK_HOME` out |
| `Somebody changed the release record during this run.`, `Phones now see a record that is not the old one and not this one:` | Two people publish at the same time. Talk to each other, then run `check` |
| `Phones do not see the change yet.` | The server is slow. Wait a few minutes and run `check` |
| `There is no release record for this server, tenant and package.` | Only for `unlock` and `retire`: compare what you typed |
| `Phones cannot read the live record:`, `The live record names another server, tenant or package, so phones ignore it.` | Only for `unlock` and `retire`: somebody broke the record by hand. Publish the live APK again with `REPAIR=yes` |
| `too many requests. Try again in a few minutes` | Do that. The command already tried 3 times |
| `Could not upload the APK: the server answered 400` | The file service does not take `.apk` files. DevOps, "First setup of a server", number 1 |
| `Could not upload the APK: the server answered 5…` | The file service has not enough memory, or the upload took too long for the server. DevOps, "First setup of a server", numbers 2 and 3 |
| `the server answered 400 (SCHEMA_DEFINITION_NOT_FOUND_ERR)` | The server does not know the release record yet. DevOps, "First setup of a server", number 4 |
| `Could not read the release record as a phone: the server answered 4…`, `Could not get a download link: the server answered 4…` | Phones read without a login, and the server refuses that. While it does, no phone can update, and a phone with Home locked cannot get out. Does this server need `MDMS_API_PATH`, see "Settings"? If not, tell DevOps at once: "First setup of a server", number 6 |
| `the APK is larger than the server allows`, `The server may not accept files of this size.` | DevOps, "First setup of a server", numbers 2 and 3. Is only your line slow? Then use `UPLOAD_MINUTES` |
| `no answer within … seconds.`, `no connection, or it ended early.`, `the answer of the server is not readable.` | Look at your network. Does the server work? If not, ask DevOps |
| `Could not read the first byte of the APK: the server answered 4…`, `Could not download the APK: the server answered 4…`, `Phones do not accept the address of the APK`, `The file service does not know this file`, `The storage does not send parts of a file`, `The APK on the server has another size.`, `The APK on the server has another checksum.`, `The storage sends the APK as a web page`, `The storage sends the APK packed` | Phones could not use the file, so it was not offered. Try once more, then ask DevOps. Did `check` say this? Then it is the file of the live release: publish the live APK again |
| `phones find no release record.` | Only for `check`. Compare the tenant and the package. Are they right? Then nothing was published there yet, or somebody switched it off by hand: publish the live APK again |
| `phones cannot read the record: …`, `the record is for another server or tenant.` | Only for `check`: somebody changed the record by hand. Publish the live APK again with `REPAIR=yes` |
| `the server answered …`, and no row above fits | The server has a fault, or it is not a server for this app. Compare its address, and try again in a few minutes. Does it stay? Then give DevOps the whole line |

Is a text not in this table? Then it says itself what to do, or it is a fault: tell the team.

Was the live release stopped because it is bad? Then never publish its APK again, because phones would take it. Publish the
corrected APK instead, also when a row says `REPAIR=yes`.

## Take back a Home lock

```bash
bash tools/release/filestore_publish.sh unlock <server> <tenant> <package>
```

You do not need the APK. `<server>` is the address with `https://…`, as `BASE_URL` in the `.env` of the app.
`<tenant>` is `TENANT_ID` there. `<package>` is in the report of "Check your APK", in the line `PACKAGE`.

The release stays on offer, and stays required. A locked phone that is online unlocks at its next check: in the background
(about every 10 minutes), when Home opens, or at "Check for updates".

It sends the change also when phones get no answer from the server at that moment. Then it can end with
`The change was sent. It may still arrive.` Run `check` a few minutes later.

## Stop a bad release

```bash
bash tools/release/filestore_publish.sh retire <server> <tenant> <package>
```

| Phone | What happens |
| --- | --- |
| Did not show the release yet | It is not offered any more |
| Shows it, with Home locked | Home unlocks at the next check, as after `unlock` |
| Shows it, without a lock | The update goes away when somebody taps "Check for updates" in the menu, taps the update, or starts the app again. Tell the workers to do the first |
| Downloads it now | The download ends, but the app does not install it |
| Has the install screen of Android open | This cannot be stopped |
| Has the bad version already | It keeps it |

Was the stopped release required? Then the last line, and `check`, still say `required below 131`. The stop worked all the
same: nothing is offered now, so no phone has to update. The next release takes this requirement over when you press Enter
at "required". `clear` ends it. Must phones with the bad version update too? Then answer `y`.

Did you stop a release by mistake? Publish the same APK again. It asks again if Home is locked.

### Then repair it

Phones cannot go back to an older version. So the repair is always a new release with a higher number.

1. **Choose the code.** Correct the fault on the branch. Or go back: the report of the last good release names its commit.
   Use `git checkout <that commit>` and then `bash tools/release/get_settings.sh`. Phones use the config on the server
   first, and that one does not go back by itself, see
   [Compare the config on the server](SETUP.md#compare-the-config-on-the-server).
   Did the bad release change `schemaVersion` in
   `packages/digit_data_model/lib/data/local_store/sql_store/sql_store.dart`? Then do not go back, because phones that have
   it already changed their database.
2. **Build, check and publish** as above.
3. Answer `y` at "required" if the bad version can damage data.

Does the bad version not even start? Then it cannot offer the update. Send the new APK to these phones and install it over
the app. Do not remove the app first: that deletes the records that are not on the server yet.

## Phones ask too often

Has the server too much work? Then let phones check less often. Publish the live APK again with the minutes between two
checks in the background, from 10 to 120:

```bash
CHECK_INTERVAL=60 bash tools/release/filestore_publish.sh publish <APK>
```

Phones learn this at their next check. Phones with Home locked still check every 10 minutes.

It asks its questions again. Press Enter at "required": then nothing changes there. Does the live release lock Home, and
should it stay so? Then answer `y` to that question, because Enter takes the lock away.

## Check a server

```bash
bash tools/release/filestore_publish.sh check <server> <tenant> <package>
```

This asks the server as a phone does, if an update would work. It needs no account, and it changes nothing. With `--full`
at the end it also downloads the whole APK and compares it. It prints one line:

| Line | What it means |
| --- | --- |
| `OK <package> 2.2.131 (131), required below 110, Home locked, file 1bc2ffcfc3f6` | Phones can take this release. The last word is the start of the SHA-256 in the report of "Check your APK" |
| `OK <package> retired (highest published: 131), not required, Home not locked, file 1bc2ffcfc3f6` | The release was stopped. This is healthy too |
| `OK <package> 2.2.131 (131), requirement not readable, …` | Somebody changed the record by hand, and phones read it as "not required". Publish the APK again |
| `NOT OK <package>: <reason>` | Phones cannot take an update now. They keep what they show, and a lock stays. Only with `signingCertSha256` in the reason, a phone refuses the APK after the download, and its Home opens. The reasons are in "When it stops" |

- Run it from outside of the server's own network, because phones are outside too.
- The computer needs `dart`, which comes with Flutter, and this repo. It does not need the Android tools.
- For an alert, run it every 15 minutes, and once a day with `--full`. Tell somebody when it does not end with 0, or when
  its line is not the one of the last run.
- Did `MDMS_API_PATH` in the `.env` of the app change since the last release? Then phones with an older app still read at
  the old path. Check that one too:
  `MDMS_API_PATH=<old path> bash tools/release/filestore_publish.sh check <server> <tenant> <package>`.

## The server is down while Home is locked

The lock stays, and no download can start.

1. Ask DevOps how long it takes.
2. Is it too long? Get the APK of the release from the person who published it, and pass it from phone to phone.
3. Install it **over** the old app. **Never uninstall the old app first: records that are not synced would be lost.**
4. The lock should end when the new version starts. Try this on one phone before the first release that locks Home.

Will a server be switched off, or get another address? Run `unlock` first, and wait until phones had time to read it. A
phone follows only the server that its app was built for. For another address, every phone needs a new app by hand.

## First setup of a server

For DevOps, one time for each server. Do all of it on UAT first.

| | What | Value | How to see that it is done |
| --- | --- | --- | --- |
| 1 | File types that the file service accepts | Add `apk`, with the content types `application/vnd.android.package-archive`, `application/zip` and `application/java-archive` | The upload of a small `.apk` returns a file id |
| 2 | Memory of the file service | 1,536 MB heap, or what the first test shows, and a pod limit that fits. For always, not only for a release | The upload of the largest APK works, and the pod does not restart |
| 3 | Upload limits of the ingress and the gateway | 150 MB and 30 minutes | The same upload from outside works |
| 4 | The schema of the release record | See below. One time for each tenant | The schema search returns it |
| 5 | Accounts of the people who publish, one for each person | May create, change and search MDMS records, and upload files. Nothing else | The first test with `publish` works |
| 6 | Two reads that need no login | `/mdms-v2/v1/_search` and `/filestore/v1/files/url`. They stay open for as long as any phone has an app with this updater. Talk to the app team before you change this: phones could not update any more | `check` works from outside |
| 7 | Writing | Writing records and files needs a login | DevOps confirms it |
| 8 | Storage | No rule deletes the files below `<tenant>/hcm-app-release/` | The list of the rules |
| 9 | An alert | Runs `check`, see "Check a server" | A test alert arrives |

The first upload on a server is a planned test at a quiet hour, not a release.

**The schema** is in [latest-release.schema.json](../../tools/release/latest-release.schema.json). **It cannot be changed
later.** Send it like this:

```text
POST <server>/mdms-v2/schema/v1/_create

{
  "RequestInfo": {"authToken": "<token>"},
  "SchemaDefinition": <the file, and in it one more line: "tenantId": "<tenant>">
}
```

The answer 202 does not mean that it is stored. This search must return it:

```text
POST <server>/mdms-v2/schema/v1/_search

{
  "RequestInfo": {"authToken": "<token>"},
  "SchemaDefCriteria": {"tenantId": "<tenant>", "codes": ["HCM-APP-RELEASE.LatestRelease"]}
}
```

## Settings

The command reads these from the environment. You do not need them for a normal release.

| Setting | For | Values |
| --- | --- | --- |
| `PUBLISHER_USER` | `publish`, `unlock`, `retire` | The account, for a run without a person |
| `PUBLISHER_PASSWORD` | `publish`, `unlock`, `retire` | Its password, for a run without a person. Never write it into a command or a file. The command then prints `Login of <account> on <server>` instead of the question |
| `REQUIRED` | `publish` | `yes`, `no` or `clear` |
| `LOCK_HOME` | `publish` | `yes` or `no`. `yes` only when an update is required |
| `RELEASE_NOTES_FILE` | `publish` | A text file (UTF-8). It can have more than one line |
| `CONFIRM` | `publish`, `unlock`, `retire` | `<name of the server>/<tenant>`, with the port if the address has one. It is compared before the login |
| `FIRST_RELEASE` | `publish` | `yes`: there is no release of this app on the server yet |
| `REPAIR` | `publish` | `yes`: somebody broke the release record by hand |
| `CHECK_INTERVAL` | `publish` | `10` to `120` minutes between two checks in the background. Without it, the value of the live release stays |
| `DOWNLOAD_URL` | `publish` | `https://…`: the APK is there already, so nothing is uploaded. Only when uploads or links do not work on a server. The address must work for years: no user, no `?` and no `#` in it |
| `UPLOAD_BASE_URL` | `publish` | `https://…`: only for a server that has another address for uploads. The summary shows it as `Upload to` |
| `UPLOAD_MINUTES` | `publish` | `1` to `240`: how long the upload may take. Without it: 30 |
| `MDMS_API_PATH` | `unlock`, `retire`, `check` | Only for a server with another path: the value in the `.env` of the apps there. `publish` takes it from the APK, and its summary shows it as `Phones read` |
| `BUILD_TOOLS` | `publish` | Only when it does not find the Android tools: the folder of one version in `build-tools` |
| `ANDROID_HOME` | `publish` | Only when it does not find the Android tools: the folder of the Android SDK |
| `JAVA_HOME` | `publish` | Only when it does not find Java: the folder of the JDK |

A run without a person needs a value for each question. If one is missing, the command stops. It never takes "no" by
itself.

`GITHUB_TOKEN`, `SKIP_BUILD`, `FLUTTER` and the old setting for the confirmation are gone. The command never builds.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Done, nothing to change, or healthy |
| 1 | Stopped, or not healthy. The change can still arrive: read the last line, and run `check` |
| 2 | Used in a wrong way. Nothing was sent |
