I’ll consolidate the existing audit and roadmap evidence, then cross-check the implementation gaps against the mobile source.

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-app-current-situation.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-ai-audit.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\GoviSense-UI-Roadmap.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-m06-network-security.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\README.md"
}

Requested chat rename
Completed with input: {
  "title": "Mobile production readiness audit",
  "automatic": true
}

Find files matching `mobile/lib/**/*.dart`

Find files matching `mobile/test/**/*.dart`

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-m01-auth.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-m02-officer.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-m03-farmer-receipts.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\docs\\mobile-m05-localization.md"
}

Search for `TODO|FIXME|placeholder|Stub|fake|mock|demo|pending`

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\pubspec.yaml"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\lib\\core\\router\\app_router.dart"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\lib\\features\\auth\\presentation\\auth_page.dart"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\lib\\main.dart"
}

Search for `forgot|reset|password|change password|otp|email|phone`

The app is beyond scaffolding now, so I’m separating already implemented features from true release blockers and important-but-not-yet-complete items.

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\lib\\features\\auth\\data\\auth_repository.dart"
}

Search for `forgot|reset password|password reset|change.password|/auth`

Search for `@router|@app`

Search for `shared_preferences|secure_storage|Hive|Sqflite|offline|cache|sync`

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\TODO.md"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\MANUAL_ACTIONS.md"
}

Search for `uses-permission|networkSecurityConfig|cleartextTrafficPermitted|application`

Find files matching `*.yml`

Find files matching `mobile/test/*.dart`

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\android\\app\\build.gradle.kts"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\ios\\Runner\\Info.plist"
}

Search for `firebase|crashlytics|sentry|analytics|deeplink|notification|workmanager|conne...`

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\mobile\\android\\app\\src\\main\\AndroidManifest.xml"
}

Read 
Completed with input: {
  "path": "D:\\programming\\Govisense\\GoviSense\\.github\\workflows\\ci.yml"
}

Search for `refresh|logout|forgot|reset|change_password|password`

Search for `password|forgot|reset`

Search for `M-07|M-08|M-09|release|play store|app store|crash|analytics`

## Production Launch Status

The mobile app is **not currently production-ready**. The existing audits explicitly state that no live backend, release APK, or production verification has been completed (`mobile-app-current-situation.md`, `mobile-ai-audit.md`).

## P0: Mandatory launch blockers

### 1. Authentication and account management

- Forgot password / reset password flow.
- Change password from profile.
- Email or phone verification.
- Password reset link expiry and invalid-link handling.
- Account lockout or throttling after repeated login attempts.
- Refresh-token renewal implementation in the mobile app.
- Secure logout, including refresh-token revocation.
- Account deactivation or deletion.
- Terms of use and privacy consent acceptance.
- Officer account approval and stronger officer verification.
- Session expiry recovery without losing unsaved forms.

Evidence: the login page has only sign-in and sign-up controls (`auth_page.dart`); no forgot-password operation exists in the authentication repository (`auth_repository.dart`).

### 2. Backend deployment

- Deploy FastAPI to a public production server.
- Confirm `api.govisense.lk` ownership and DNS.
- Configure valid TLS certificates.
- Configure production database, migrations and backups.
- Configure production secrets outside source code.
- Change default/seed credentials.
- Configure production CORS, rate limits and request limits.
- Deploy health checks and uptime monitoring.
- Verify all mobile API calls against the live deployment.

The network configuration is prepared but the production domain and backend availability remain unconfirmed (`mobile-m06-network-security.md`).

### 3. Release signing and store packaging

- Replace Android debug signing with a production keystore.
- Configure Play Store application ID and release signing.
- Configure iOS Bundle ID, signing certificates and provisioning profiles.
- Generate and test Android App Bundle.
- Generate and test iOS IPA.
- Configure app name, launcher icon, splash screen and store screenshots.
- Set store privacy policy and data safety disclosures.
- Define supported Android and iOS versions.
- Create Play Store and App Store listings.

The Android release build currently explicitly uses debug signing (`build.gradle.kts`).

### 4. Durable offline and synchronization support

- Store pending planting reports in a local database, not only memory.
- Persist unsent alerts, acknowledgements and officer questions.
- Reconcile reports after app restart.
- Add retry scheduling and network-state detection.
- Resolve duplicate submissions after uncertain network responses.
- Give each report a permanent client ID and server reconciliation status.
- Handle partial sync, conflicts and server failures.
- Show exact “saved locally,” “sending,” “verified,” and “failed” states.

This is explicitly documented as deferred for planting receipts (`mobile-m03-farmer-receipts.md`).

### 5. Push notifications and alert delivery

- Firebase Cloud Messaging or equivalent push support.
- Device token registration and removal.
- Notification permissions and opt-out controls.
- Officer-to-farmer notification delivery.
- Alert categories and priority levels.
- Background notification handling.
- Silent synchronization after notification receipt.
- Deep links from notifications to alert details.

The app currently fetches alerts interactively but does not provide push infrastructure.

### 6. Data integrity and model trust

- Replace demonstration, synthetic or outdated values with verified production data.
- Display model cutoff and last-updated timestamps.
- Add source and licence details to every recommendation.
- Verify forecast and profit calculations using real historical records.
- Remove fabricated crop metadata and name fallbacks.
- Define and show the exact SPI formula and demand basis.
- Ensure “no data” is clearly different from “low value.”
- Stop recommendations when the model or required data is unavailable.
- Complete farmer, crop and district registry validation.
- Add independent audit or sign-off for agronomic recommendations.

The audit identifies synthetic supply inputs, missing provenance and incorrect defaulted values (`mobile-ai-audit.md`).

### 7. Harvest and post-cultivation workflow

- Implement the separate harvest report described in M-03.
- Capture harvest yield, marketing channel and sale price.
- Link harvest telemetry to the original planting report.
- Support editing or correcting rejected reports.
- Show planting-versus-harvest history.
- Use actual telemetry to update supply and adoption calculations.

### 8. Production security

- Store secrets and signing credentials outside the repository.
- Implement certificate pinning only if operationally supportable.
- Protect against device-rooted environments where required.
- Add jailbreak/root detection if this is required by policy.
- Add secure screen capture prevention for sensitive receipts.
- Add API abuse protection and account abuse monitoring.
- Perform an independent security review.
- Implement data retention and deletion policies.
- Ensure QR receipts do not expose unnecessary personal information.

### 9. Monitoring and incident response

- Add crash reporting.
- Add mobile analytics with farmer consent.
- Add performance monitoring.
- Collect API error, latency and sync-failure metrics.
- Add non-sensitive structured logging.
- Add release health dashboards.
- Define support, escalation and incident-response procedures.
- Configure alerting for backend failures and database problems.

## P1: Required for a credible pilot launch

- Native-Sinhala/Tamil proofreading.
- Real-device testing on low-end Android devices.
- Real-device testing on older iPhones.
- Text scaling, keyboard, screen rotation and accessibility testing.
- Screen-reader labels for all charts and buttons.
- Contrast and minimum 48-pixel touch-target verification.
- Better loading, skeleton, timeout, retry and empty states.
- Global connectivity banner.
- App update and forced-update mechanism.
- Server maintenance and incident banners.
- Customer/support contact from inside the app.
- Version, build number and diagnostic information in Profile/Settings.
- Privacy, terms and data-use screens.
- Consent withdrawal.
- User survey or in-app feedback.
- Officer decision history loading from the server.
- Officer adoption telemetry from real farmer reports.
- Replace illustrative timeline and static adoption values.
- Add an officer data-sources screen.
- Add officer configurable assumptions, where authorized.
- Retrieve the farmer’s saved profile rather than using fixed defaults.
- Add profile editing for district, language and consent.
- Allow farmers to view complete planting-report history.
- Display server-confirmed/failed/ambiguous report states accurately.
- QR receipt verification without exposing all farmer information.
- Gracefully handle server QR URLs from scanning devices.
- Remove or verify all old placeholder/dead dashboard, forecast and alert pages.
- Add mobile job in CI for lint, tests, build and artifact verification.
- Add test signing, Play/App Store deployment automation and staged releases.
- Add release smoke tests against a real backend.

## P2: Required for later scaling

- Multi-factor authentication for officers and administrators.
- Optional biometric login.
- Admin mobile management tools.
- District and cooperative-level analytics.
- Configurable notification preferences.
- In-app chat and support.
- Exportable report and decision history.
- Backup and restore for offline records.
- Advanced accessibility shortcuts.
- Tablet and landscape layouts.
- Remote feature flags.
- Staged rollout and kill switch.
- National farmer registry integration.
- Government identity or licence verification.
- Multi-district production data expansion.
- Historical report corrections and audit workflow.
- Formal terms for data ownership and AI recommendations.

## Minimum recommended release sequence

1. Finish P0 authentication and password recovery.
2. Deploy and verify the backend at a real HTTPS domain.
3. Complete durable offline report synchronization.
4. Replace production demo/synthetic data claims with verified source data.
5. Add crash monitoring and alert notifications.
6. Complete Android/iOS signing and store submissions.
7. Run real-device, accessibility and native-language validation.
8. Run a supervised pilot with farmers and agricultural officers.
9. Fix pilot issues, then launch a staged production rollout.

At the current repository state, I would not approve a public launch; this is suitable for a controlled internal pilot only after the P0 items are resolved.