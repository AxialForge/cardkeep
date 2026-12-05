# Build and run the Android app on a new Windows PC

Goal: from a clean Windows 11 PC to CardKeep running on an Android phone or the emulator.
About 1 to 2 hours, most of it downloads and the first OpenCV build.

## 1. Install the tools

Run in PowerShell (as yourself, not admin, unless winget asks):

```powershell
winget install Git.Git
winget install GitHub.cli
winget install Google.AndroidStudio
winget install Kitware.CMake
winget install Ninja-build.Ninja
```

Flutter **3.47** (match the project): download the Windows zip from flutter.dev, unzip to `C:\src\flutter`,
add `C:\src\flutter\bin` to your user PATH, then open a new terminal.

Optional, for the Windows app too: Visual Studio 2022 with *Desktop development with C++* and the
**C++ ATL for latest v143 build tools** component (see the README).

## 2. Android SDK and NDK

1. Open Android Studio → More Actions → **SDK Manager**.
2. SDK location: `C:\Android\sdk` (short path, no spaces: avoids JDK and CMake path bugs).
3. SDK Platforms: **Android API 37**.
4. SDK Tools: Android SDK Build-Tools, Command-line Tools (latest), Platform-Tools, Emulator,
   **NDK (Side by side) 28.2.13676358**, CMake.
5. Install the Flutter and Dart plugins (Settings → Plugins).

## 3. Environment variables (user)

```powershell
setx ANDROID_HOME "C:\Android\sdk"
setx ANDROID_NDK_HOME "C:\Android\sdk\ndk\28.2.13676358"
setx JAVA_TOOL_OPTIONS "-Djdk.net.unixdomain.tmpdir=C:/tmpj"
mkdir C:\tmpj
setx PATH "$env:PATH;C:\Android\sdk\platform-tools"
```

- `ANDROID_NDK_HOME` is needed because OpenCV builds from source.
- `JAVA_TOOL_OPTIONS` works around the JDK 25 "Unable to establish loopback connection" Gradle error.

Open a **new** terminal, then:

```powershell
flutter config --android-sdk C:\Android\sdk
flutter doctor --android-licenses
flutter doctor
```

`flutter doctor` should show Flutter, Android toolchain and Android Studio all green.

## 4. Get the code

```powershell
gh auth login
gh repo clone AxialForge/cardkeep C:\src\cardkeep
cd C:\src\cardkeep
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter test
```

## 5. Run it

**Emulator:** Android Studio → Device Manager → create a Pixel (API 37, x86_64 image), start it, then

```powershell
flutter run
```

**Real phone:** Settings → About phone → tap Build number 7 times → Developer options → USB debugging on.
Plug in, accept the prompt on the phone, check `adb devices`, then `flutter run`.

**Release APK:** `flutter build apk --release` → `build\app\outputs\flutter-apk\app-release.apk`.
Release signing uses the keystore described in `docs/RELEASE-SIGNING.md`. Copy that keystore and
`android/key.properties` across **privately** (never commit them).

`tool/emu.ps1` builds, installs, loads demo data and takes screenshots on the emulator.

## Troubleshooting

| Error | Fix |
| --- | --- |
| `NDK not found` / OpenCV CMake errors | Check `ANDROID_NDK_HOME` points at the 28.2 folder; reopen the terminal |
| `Unable to establish loopback connection` | `JAVA_TOOL_OPTIONS` above, and `C:\tmpj` exists |
| First build very slow | OpenCV compiles once (5 to 10 min); later builds are cached |
| `adb` not recognised | Add `C:\Android\sdk\platform-tools` to PATH |
| `atlbase.h` (Windows app only) | Add the ATL component in Visual Studio Installer |
