# Android release signing (Google Play)

Vistar Note Approval is distributed through **Google Play** (app id
`com.vistarlogitek.note_approval`). Play takes an **app bundle** (`.aab`) signed
with this app's own **upload key**. The first bundle uploaded to the Play app
fixes its upload key for good, so only ever upload bundles built with the key
below.

## One-time: create the upload key (keep it forever)

`keytool` is not on PATH; it ships with Android Studio. In PowerShell:

```
& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -genkeypair -v -keystore C:\keys\vistar-noteapproval-release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias vistar-noteapproval
```

It asks for a password, and for your name and organisation. Pick a strong
password and **store it in the company password manager**.

Then create `android/key.properties` (git-ignored, never commit it) **in
Notepad** — never with PowerShell (`echo`/`Set-Content` mangle the file and
leave the password in the shell history). Save it as `key.properties`, with
*Save as type: All files*, so Notepad does not add `.txt`:

```
storeFile=C:/keys/vistar-noteapproval-release.jks
storePassword=<the password>
keyAlias=vistar-noteapproval
keyPassword=<the password>
```

Use forward slashes in `storeFile`.

**Back up `vistar-noteapproval-release.jks` and the password** somewhere safe,
outside this PC. If the upload key is lost, Play support can reset it, but
that takes days.

## Every upload

1. Raise `version:` in `pubspec.yaml`. The number after `+` must go up for
   every upload, e.g. `1.0.1+2` → `1.0.2+3`; Play refuses a number it has seen.
2. `flutter build appbundle --release`. The build must print
   `>> Release build signed with the release key`; Play rejects a
   debug-signed bundle. The production API
   (`https://api.vistarlogitek.com/api/v1/note-for-approval`) is the code
   default, so no `--dart-define` is needed.
3. Check the signer:
   `& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -printcert -jarfile build\app\outputs\bundle\release\app-release.aab`
   must show your name, not `CN=Android Debug`.
4. Upload `build/app/outputs/bundle/release/app-release.aab` in Play Console.

On the first upload, accept *Play App Signing*: Google keeps the key that signs
the app phones download.

Without `key.properties` the release build falls back to the debug key, which
is fine for a local test build only.

Phones with a hand-installed APK (any app id or key) should uninstall it once
and install from Play from then on.
