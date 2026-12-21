# Releasing ZashFi

Releases are built and published by GitHub Actions (`.github/workflows/release.yml`).
Every push and pull request is also checked by `.github/workflows/ci.yml` (analyze, tests and a
debug APK you can download from the run's page).

## One-time setup: the signing key

Android only installs an update over an existing app when both are signed with the same key,
so every release must use one key that you keep forever. The release workflow refuses to run
without it.

If you still have the keystore that signed an earlier beta, use that one, so people can update
in place. Otherwise create one (keep the file and both passwords somewhere safe, such as a
password manager; losing them means users must uninstall to update):

```sh
keytool -genkeypair -v -keystore zashfi-release.jks -alias zashfi \
  -keyalg RSA -keysize 4096 -validity 10000
```

Then add four repository secrets under GitHub > Settings > Secrets and variables > Actions:

| Secret | Value |
|---|---|
| `ZASHFI_KEYSTORE_BASE64` | the keystore file as base64: `base64 -w0 zashfi-release.jks` (macOS: `base64 -i zashfi-release.jks`) |
| `ZASHFI_KEYSTORE_PASSWORD` | the keystore password |
| `ZASHFI_KEY_ALIAS` | `zashfi` (or the alias you chose) |
| `ZASHFI_KEY_PASSWORD` | the key password |

Never commit the keystore. `*.jks` and `android/key.properties` are already ignored.

## Cutting a release

1. Raise `version:` in `pubspec.yaml`, for example `2.0.0-beta.3+4`. The part after `+` is the
   Android version code and must go up every release.
2. Optionally write the release notes to `docs/releases/2.0.0-beta.3.md`. Without that file
   GitHub writes the notes from the commits since the last release.
3. Commit and push, then either
   - push a tag: `git tag v2.0.0-beta.3 && git push origin v2.0.0-beta.3`, or
   - open Actions > Release > Run workflow, pick the branch and type `2.0.0-beta.3`.

The workflow checks the version matches `pubspec.yaml` and has not been released before, runs the
tests, builds the signed APK, prints its signing certificate in the log, and publishes
`ZashFi-v2.0.0-beta.3.apk` with a `.sha256` checksum on the Releases page. Versions with a hyphen
(`-beta.3`) are marked as pre-releases; plain versions (`2.0.0`) become the latest release.

## Signed builds on your own computer

Create `android/key.properties` (ignored by git):

```properties
storeFile=/absolute/path/to/zashfi-release.jks
storePassword=...
keyAlias=zashfi
keyPassword=...
```

`flutter build apk --release` then signs with that key. Without the file, release builds are
signed with the debug key, which is fine for testing but cannot update a published install.

## Preview builds (for testing on a phone)

Every push to a branch, once CI passes, replaces one pre-release called **Preview build** on the
Releases page with a fresh `ZashFi-Preview.apk`. Open it on the phone and tap the APK to install.

- It installs as a separate app, **ZashFi Preview** (`com.shaazifi.app.v2.preview`), so it never
  replaces the normal app.
- It is signed with `android/app/preview.keystore`, a throwaway key kept in the repo on purpose so
  every preview installs over the last one. It is not the release key and signs nothing else.
