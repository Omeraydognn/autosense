# ADR 0006: Android release APK signing via git-ignored `key.properties`

## Context
P2 requires our first signed Android release APK while keeping CI green on `main` and strictly forbidding committing secrets or keystores (`key.properties`, `*.jks`, `firebase_options.dart`, `google-services.json`, `.env`). Previously, `app/android/app/build.gradle.kts` signed `release` builds with the debug key.

## AI Prompt
> "Configure `app/android/app/build.gradle.kts` to sign Android release APKs with a local RSA-2048 keystore referenced by `app/android/key.properties` without committing any keystore or password, and ensure CI and contributor builds without `key.properties` still succeed."

## AI Result & Resulting Diff
The assistant updated `app/android/app/build.gradle.kts` to load `app/android/key.properties` conditionally when present, configure a `release` signingConfig from `keyAlias`, `keyPassword`, `storeFile`, and `storePassword`, and fall back to `debug` only when `key.properties` is absent (e.g., on contributor machines or non-release CI checks). Both `key.properties` and `*.jks` remain git-ignored in `app/android/.gitignore`.

Key diff summary (see commit on `main` tagged `p2`):
```diff
~ app/android/app/build.gradle.kts
+ val keystoreProperties = Properties()
+ val keystorePropertiesFile = rootProject.file("key.properties")
+ val hasReleaseKeystore = keystorePropertiesFile.exists()
+ signingConfigs {
+   if (hasReleaseKeystore) { create("release") { ... } }
+ }
+ buildTypes {
+   release {
+     signingConfig = if (hasReleaseKeystore) signingConfigs.getByName("release") else signingConfigs.getByName("debug")
+   }
+ }
```

## Rejected AI Suggestion
- **Suggestion:** Fail the Gradle configuration immediately (`error("Missing key.properties")`) when `key.properties` is not found, and commit a base64-encoded keystore or default password in `gradle.properties` so CI can always sign releases.
- **Reason for rejection:** Committing any signing key or password into the repository violates course security policy and exposes the app's release identity. Failing hard when `key.properties` is absent would also break local debug/test builds for teammates who do not hold the release keystore. Conditional loading keeps secrets strictly local and git-ignored while producing properly signed release APKs when `key.properties` is provided.

## Decision
- Keep `autosense-release.jks` and `key.properties` strictly local and git-ignored (`app/android/.gitignore`).
- Load `key.properties` conditionally in `app/android/app/build.gradle.kts` for signed release APK builds (`flutter build apk --release`).
- Distribute the signed release APK via a GitHub Release attached to the `p2` tag (never committed to git).

## Verification
- Verified `git status` shows neither `key.properties` nor `*.jks`.
- Built signed release APK with `flutter build apk --release` using the RSA-2048 release keystore (`CN=AutoSense Team 20`).
