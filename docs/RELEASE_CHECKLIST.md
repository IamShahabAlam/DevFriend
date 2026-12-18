# DevFriend: release checklist

What has to be in place before the first store upload. Items marked **Owner** need an account, a key or a decision that cannot live in the repository.

## Identity

| Platform | Identifier | Where it is set |
|---|---|---|
| Android | `com.devcatstudios.devfriend` (application id and namespace) | `android/app/build.gradle.kts`; Kotlin sources under `android/app/src/{main,debug}/kotlin/com/devcatstudios/devfriend/` |
| iOS | `com.devcatstudios.devfriend` (tests: `com.devcatstudios.devfriend.RunnerTests`) | `PRODUCT_BUNDLE_IDENTIFIER` in `ios/Runner.xcodeproj/project.pbxproj` |

The identifier also appears in places that must stay in step with it:

- **JNI class path:** `PKGNAME=com/devcatstudios/devfriend/network` in `android/app/src/main/jni/CMakeLists.txt`. It must match the package of `HevTunnel.kt`, or the VPN engine fails to load at runtime. The build does not catch this.
- **R8 keep rule:** `-keep class com.devcatstudios.devfriend.network.HevTunnel` in `android/app/proguard-rules.pro`.
- **OAuth redirect scheme:** `McpOAuth.callbackScheme` in `lib/data/providers/api_lab/mcp_oauth.dart` and the `AuthRedirectActivity` intent filter in `AndroidManifest.xml`. Postman sign-in registers its client dynamically, so changing the scheme needs no change on Postman's side. A user who signed in under the old scheme just signs in again.
- **App self-exclusion:** `devFriendPackage` in `lib/presentation/network_lab/views/scope_view.dart` (DevFriend keeps itself out of its own VPN).
- **Map tile user agent:** `userAgentPackageName` in `lib/presentation/location_lab/widgets/loc_map.dart`.

Changing the identifier makes a new app as far as the OS is concerned. A build with the old `com.example.devfriend` id installs side by side and keeps its own data.

## Android signing

1. **Owner:** create an upload keystore once, outside the repository:
   ```
   keytool -genkeypair -v -keystore C:/keys/devfriend-upload.jks -storetype JKS -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
2. Copy `android/key.properties.example` to `android/key.properties` and fill in the passwords and path. `key.properties`, `*.jks` and `*.keystore` are gitignored. Never commit them.
3. Back up the keystore and its passwords somewhere other than this machine.
4. Enrol in **Play App Signing** when creating the app in Play Console. Google then holds the app signing key, and the keystore above is only the upload key, which can be reset if it is lost.
5. Build: `flutter build appbundle --release`. Without `key.properties` the release build falls back to the debug key and Gradle prints a warning. Play rejects debug-signed uploads.

## iOS signing

1. **Owner:** register the App ID `com.devcatstudios.devfriend` in the Apple Developer portal. No extra capabilities are needed: the app uses no push, App Groups or associated domains, and browser sign-in uses `ASWebAuthenticationSession`, which needs no URL type.
2. On a Mac, open `ios/Runner.xcworkspace`, select the Runner target, then Signing & Capabilities, and choose the team. That writes `DEVELOPMENT_TEAM` into the project. Signing style is already Automatic.
3. Build: `flutter build ipa --release`. Not yet done: iOS has never been compiled (`KNOWN_LIMITATIONS.md`).

## Google Play declarations

Draft answers. Play reviews these by hand and usually asks for a short video showing the feature.

| Declaration | Applies to | Draft justification |
|---|---|---|
| **VpnService** | `network/DfVpnService` | DevFriend is a developer testing tool. When the user starts a simulation, it routes only the apps the user selects through a local, on-device VPN, to apply bandwidth caps, latency, packet loss, offline/intermittent modes and DNS failure. No traffic leaves the device through a DevFriend server, nothing is logged or collected, traffic is not decrypted, and the VPN stops when the user taps Stop. Always-on VPN is not supported. Play's permitted-use category: network tools. |
| **Foreground service: special use** | VPN service; UI Inspector overlay | The subtypes are in the manifest (`PROPERTY_SPECIAL_USE_FGS_SUBTYPE`): "Local network condition simulation for app testing, started and stopped by the user" and "User-started floating measurement toolbox (ruler, grid) drawn over other apps until the user taps Stop". |
| **Foreground service: location** | `location/MockLocationService` | Feeds the user-chosen mock location or route into the system mock-location provider while the user tests another app. It runs only after the user taps Start, and shows an ongoing notification with Stop. It does not use background location (`ACCESS_BACKGROUND_LOCATION` is not requested). |
| **Foreground service: media projection** | `inspector/OverlayService` | Live colour picker and magnifier over other apps. The system screen-capture consent is shown every session, and frames are processed on the device and never stored or uploaded. |
| **Data safety** | Whole app | No data is collected by the developer: there is no backend, analytics or crash reporting. Data goes to third parties only when the user asks: requests they send in API Lab, the speed-test provider they pick, the Postman account they connect, and DNS, TLS and ping targets they enter. Data is encrypted at rest. |

These need no Play declaration but are reviewed against policy: `SYSTEM_ALERT_WINDOW` (overlay; the user grants it in Settings), `ACCESS_MOCK_LOCATION` (only takes effect when the user picks DevFriend as the mock-location app in Developer options), camera and microphone (hardware tests, QR and OCR only).

## Still open (product owner)

- Speed-test default provider (ADR-10) and map tile / geocoding provider (ADR-09).
- Remove the `permission_handler_android` 13.0.1 pin after upgrading to Android Gradle Plugin 9.
- Store listing: name, short and full description, screenshots, privacy policy URL (Play needs one for apps with VpnService and camera access, even when no data is collected).
