# mark-builder

Builds Android APKs in the cloud with GitHub Actions, so the Mark app can hand the user a
finished, installable APK without a local Android SDK.

- Push (or run) `.github/workflows/build-apk.yml`.
- The job compiles `app` and uploads the debug APK as the artifact **mark-debug-apk**.
- The app polls the run, then downloads that artifact and opens the APK.

The checked-in `app` module is a minimal real Android project kept as a smoke test of the
pipeline; the app replaces its contents with the project the user asked for.
