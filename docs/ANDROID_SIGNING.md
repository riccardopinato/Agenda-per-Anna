# Android stable release signing

Anna's Diary uses one persistent Android signing identity for installable release APKs and Play Store AABs.

## One-time Windows bootstrap

Prerequisites:
- JDK with keytool
- GitHub CLI (gh) authenticated with access to riccardopinato/Agenda-per-Anna

From the repository root run:

    powershell -ExecutionPolicy Bypass -File .\tool\setup_release_signing_windows.ps1

The script creates one RSA-4096 JKS locally, generates random store/key passwords, writes the recovery bundle only under %USERPROFILE%\.annas-diary-signing, registers the four required GitHub Actions Secrets, runs Android signing doctor, and triggers the lightweight ARM64 sideload build.

The secret values are never committed to the repository.

The bootstrap is idempotent: if the local signing backup already exists, rerunning the same command reuses that exact keystore and restores the GitHub secrets instead of rotating the Android signing identity.
Before generating a new key, the bootstrap tries to recover the historical sideload JKS from the old GitHub Actions cache. The cached JKS is encrypted in CI with a temporary migration passphrase created on the local PC, downloaded through authenticated GitHub CLI, decrypted locally, and verified against the known historical certificate fingerprint. The temporary migration secret is deleted immediately afterwards.

If the historical cache is no longer available, the script creates the first permanent replacement key and clearly warns that older test APKs signed with the historical key may require one uninstall/reinstall. From that point onward the new key is stable.

## Required repository secrets

- ANDROID_KEYSTORE_BASE64
- ANDROID_KEYSTORE_PASSWORD
- ANDROID_KEY_ALIAS
- ANDROID_KEY_PASSWORD

## Recovery rule

The folder %USERPROFILE%\.annas-diary-signing is release-critical. Keep at least two secure backups, including one offline copy.

Do not create a new keystore for ordinary releases. A different signing key changes the Android application signing identity and can prevent in-place updates of previously installed APKs.

## Verification

Run Android signing doctor manually whenever signing configuration is changed. It validates secret presence, Base64 decoding, keystore password and alias without printing secret values.

## Verify certificate continuity before updating an installed APK

Run **Android signing doctor** from GitHub Actions on `main`. Its optional
`expected_certificate_sha256` input is the SHA-256 fingerprint of the
**signing certificate of the APK currently installed on the device**, not the
APK file checksum, not a Play Console upload key, and not the temporary key
used by the size audit.

If you have the exact currently installed APK file, obtain its certificate
fingerprint locally with Android SDK's `apksigner verify --print-certs
/path/to/installed.apk`. Supply the reported signer certificate SHA-256
fingerprint as the doctor input. The workflow compares it against the stable
GitHub release keystore certificate, and fails if they differ.

Without the reference fingerprint, the doctor only verifies the stable
keystore and displays its public certificate SHA-256. It does **not** certify
in-place upgrade compatibility. Never upload keystores, passwords, private
keys, personal app data or the diary's contents into a PR or issue.

Only after a matching signer, a higher versionCode, a real-device backup and
a verified in-place installation should an APK be considered an eligible
update. A successful CI audit using disposable signing is not an update APK.
