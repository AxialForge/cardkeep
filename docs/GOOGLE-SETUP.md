# Google Drive sign-in: setup (roadmap S18 phase 6)

The Google Drive sync and automatic Drive backups are built (`lib/core/sync/cloud/google_drive.dart`,
`lib/features/sync/cloud_sync.dart`) but switched off: CardKeep has no Google Cloud project yet, so Settings >
Cloud sync shows "Google Drive: not set up in this build". Nothing calls Google until these steps are done and
the owner signs in.

What works without any of this: Wi-Fi sync, iCloud Drive and iCloud fast sync, "Save to…" / the share sheet (pick
Google Drive), and on Windows a Google Drive for desktop folder (sync and backup copies).

## Steps

1. Google Cloud console: new project "CardKeep". Enable the **Google Drive API**.
2. OAuth consent screen: External, app name CardKeep, scope `.../auth/drive.file` only (CardKeep sees only the files
   it made). Add the privacy policy URL. Submit for verification before release (drive.file is a "recommended"
   non-sensitive scope, so review is light).
3. Credentials > OAuth client ID:
   - **iOS**, bundle id `com.axialforge.cardkeep`. Note the client id and its reversed form
     (`com.googleusercontent.apps.<id>`).
   - **Android**, package `com.axialforge.cardkeep`, SHA-1 of the release key (and the debug key for testing).
     Under Advanced settings, turn on **Custom URI scheme**.
4. Redirect scheme into the apps:
   - iOS: add the reversed client id as a second entry in `CFBundleURLTypes` (ios/Runner/Info.plist). `AppLinks`
     passes it to `oauthRedirects` (lib/app/app_links.dart).
   - Android: an intent filter for the reversed Android client id on `MainActivity`, handing the URL to the
     `cardkeep/links` channel the same way.
5. Build with the ids:
   `flutter build ios --dart-define=CARDKEEP_GOOGLE_IOS_CLIENT=<id>.apps.googleusercontent.com`
   `flutter build apk --dart-define=CARDKEEP_GOOGLE_ANDROID_CLIENT=<id>.apps.googleusercontent.com`
   (and the same in CI).

The flow is OAuth 2.0 authorization code with PKCE in the system browser: no client secret in the app, no Google
SDK, the password is typed only on Google's page. The refresh token stays in the app's database on the device.
