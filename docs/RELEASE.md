# First beta release gates

- [ ] Generate/review Android, iOS, macOS, Windows and Linux runners.
- [ ] Resolve dependencies; commit the genuine lockfile and exact SDK version.
- [ ] Format, analyze and run all Dart/widget tests with `tool/check.py`.
- [ ] Run real PDFium integration on each advertised target.
- [ ] Review all resolved and native licenses/notices, hashes and advisories.
- [ ] Test clean install, upgrade/restart, low storage and corrupt metadata recovery.
- [ ] Open text, scanned, rotated, large, encrypted and malformed PDFs.
- [ ] Test cancelled picker, wrong password, repeated import and missing files.
- [ ] Verify multiline RTL highlights, search, page restoration and note export/import.
- [ ] Check small screens, 200% text, keyboard, screen reader and light/dark mode.
- [ ] Verify originals remain byte-identical after every reader operation.
- [ ] Capture no-network behavior of the actual packaged app.
- [ ] Verify file removal, backup/restore and privacy copy against actual behavior.
- [ ] Choose app icon, public display name and store identifier before distribution.
- [ ] Produce packages, SHA256 manifests, source commit and explicit known limits.

The owner approved GitHub Actions on 2026-12-21. `.github/workflows/checks.yml`
runs the checks and builds every platform for each pull request and for main. It
has read-only access and does not sign, upload or release anything.
No binary release, deployment or store publication is authorized by this task.

## Android signing

Release builds are signed only when `android/key.properties` exists. Without it
the build is unsigned, so it cannot be installed or distributed by mistake.
Create the key once and keep it and its passwords backed up outside this
repository; losing them can prevent updates to an installed app.

```bash
keytool -genkey -v -keystore ~/cave-paper.jks -keyalg RSA -keysize 4096 \
  -validity 10000 -alias cave-paper
```

Then create `android/key.properties`, which Git ignores:

```properties
storeFile=/absolute/path/to/cave-paper.jks
storePassword=...
keyAlias=cave-paper
keyPassword=...
```

To run a release build on your own device without the key, use
`flutter run --profile` instead.

## Public source handoff

The new source itself is intended to be public. Before publishing, inspect the
staged file list and exclude app-data directories, personal PDFs, credentials,
signing files, test logs and machine paths. Only the synthetic sample and
unmodified licensed fonts belong in this initial commit.

When GitHub creation access is available, create the new public repository under
the verified owner (`Shmaisanymostafa` in the current connector), upload main
without force-pushing, then verify commit and visibility via the connector. Do
not change or overwrite an existing repository with a similar name.
