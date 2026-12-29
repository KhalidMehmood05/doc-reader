# DocReader — setup

## Requirements

- Flutter 3.47.x (developed and verified with Flutter 3.47.8, Dart 3.13.7)
- Java 21
- Android phone or emulator, Android 8.0 (API 26) or newer

## Run on your phone

From the project zip:

```powershell
cd D:\DocReader
flutter pub get
flutter run
```

From a Git clone, run this once first to regenerate the Gradle
wrapper jar and launcher PNGs (they are binary, so they are not kept
in the repository; this does not overwrite the app code or the pinned
Gradle configuration):

```powershell
cd D:\DocReader
flutter create --platforms=android --org com.khalid --project-name doc_reader .
flutter pub get
flutter run
```

If several devices are connected, pick yours explicitly:

```powershell
flutter devices
flutter run -d <device-id>
```

## Build an installable APK

```powershell
flutter build apk --release
```

The APK is written to `build\app\outputs\flutter-apk\app-release.apk`.
It is signed with the debug key so it installs directly for testing;
create your own keystore before publishing anywhere.

## Windows notes (important)

Two things from the Camera Pro setup apply here too:

1. **Keep the pub cache off the apostrophe path.** Some transitive
   packages (via `path_provider`) run native-assets hooks that break
   when the pub cache lives under a path containing an apostrophe or
   spaces, e.g. `C:\Users\Khalid's Laptop\...`. Set these environment
   variables once, then restart VS Code / your terminal:

   ```powershell
   setx GRADLE_USER_HOME D:\GradleCache
   setx PUB_CACHE D:\PubCache
   ```

   This also stops Gradle/pub caches from filling the C: drive.

2. **Extract the project to a path without spaces**, e.g. `D:\DocReader`
   (not `D:\My Apps\DocReader`).

## Toolchain versions (pinned on purpose)

| Piece | Version |
| --- | --- |
| Gradle | 8.14.3 |
| Android Gradle Plugin | 8.13.2 (stable 8.x, not AGP 9) |
| Kotlin | 2.3.20 |
| compileSdk | Flutter's (`flutter.compileSdkVersion`) |
| minSdk | 26 (Android 8.0) |
| targetSdk | 35 |

Kotlin incremental compilation is disabled in
`android/gradle.properties` because it crashes when the project and the
pub cache are on different Windows drives.

## First test checklist

1. App opens to "Your offline library".
2. Open each of the four samples (PDF, Word, PowerPoint, Excel) —
   all should render with the phone in airplane mode.
3. In the PDF sample, search for `offline` — hits should highlight.
4. Move to page 3, go back, reopen the PDF — it should continue
   from page 3.
5. Tap **Open document** and pick a real PDF/DOCX/PPTX from the phone.
6. In WhatsApp, open a document and choose **DocReader** — it should
   open in the app and appear in recents.
