# cordova-plugin-bluetoothle-background

A native iOS and Android companion for **`cordova-plugin-bluetoothle` 6.7.4**. It handles configured BLE notifications, acknowledgements and HTTP reporting while the app is backgrounded. Foreground BLE continues through the original plugin. iOS reuses its Bluetooth manager; Android retires the parent's GATT clients before the foreground service opens its exclusive GATT client.

The app supplies the device UUID, GATT UUIDs, packet format, matching rules, acknowledgement bytes, retry limits, and optional HTTP destination. Generic notification handling is configurable. The optional native iOS/Android Urion BP Watch reader supports blood pressure (BP), blood oxygen (PO/SpO₂), and daily steps. Independent opt-in EMPECS glucose, Jumper thermometer, and Jumper pulse oximeter monitors send live readings to host-prepared endpoints. The host supplies API destinations, authentication, and reading metadata.

Current version: **0.8.0 (unpublished)**. Native tests are included; physical device behavior and host app integration still need validation before release.

## iOS native recovery (0.3.0)

Recovery is opt-in. Continue to initialize the existing BluetoothLE plugin, then supply a signed-in session and the same scope in configuration:

```ts
const session = { accountId: signedInAccountId, expiresAt: credentialExpiryUnixSeconds };
await background.setSession(session);
await background.configure({ ...configuration, restoration: session });
await background.start();
// At logout, account invalidation, or a provider/non-patient login:
await background.setSession();
```

The plugin supplies a stable manager restoration identifier even when JavaScript doesn't pass `restoreKey`. It replaces that option intentionally. Add `[BLEBackgroundPlugin restoreAtLaunch:launchOptions]` at the beginning of the native app delegate's `didFinishLaunchingWithOptions`, before webview/JavaScript startup. Swift hosts call `BLEBackgroundPlugin.restore(atLaunch: launchOptions ?? [:])`. Smarthealth's tracked iOS setup script installs this call; other hosts must add it explicitly. Registration is also marked `onload`, but onload alone is not an early launch implementation. Cordova's prepare hook configures registration/background mode; it does not rewrite arbitrary host app delegates.

The launch entry point recreates the **same process-wide plugin instance and superclass-owned manager** used by Cordova whenever secure armed recovery is valid. Scene-based apps receive nil launch options; the deprecated Bluetooth launch key is not required. Missing or invalid recovery creates no early manager unless a legacy explicit restoration hint requires orphan cleanup. Recovery reloads an armed, unexpired account-bound configuration from Keychain, binds restored peripheral delegates and cached GATT objects before notifications arrive, retains pending connections, resumes missing discovery/subscription steps, and cancels unrelated restored work. Duplicate discovery/subscription requests are gated. No Angular initialization, dashboard callbacks or JavaScript packet processing is required. Native recovery retains ownership while backgrounded or initially inactive until foreground lifecycle entry; explicit disable/logout still revokes it. The caller must await native `suspend()` before foreground BLE initialization after a cold restore, as well as on normal resume. Foreground initialization of the early manager waits through unknown/resetting states and transient disabled results before invoking the original parent's callback.

Configuration/headers/body and incident claims are held in one atomic Keychain item using `AfterFirstUnlockThisDeviceOnly`. They are excluded from normal file persistence/backup/synchronization. An installation marker prevents old Keychain state being recovered after reinstall. `stop()` and session invalidation block recovery in defaults before deleting the item, so a deletion failure cannot revive a disabled configuration. Do not log in to another account without synchronizing the native session. Configured credential expiry remains bounded by its original preparation time; session renewal cannot extend stale headers. There is no native login/token refresh. Expired or inaccessible recovery fails closed. Started HTTP tasks are cancelled on disable/account invalidation; cancellation cannot retract a request already accepted by the server.

The protocol engine persists its incident claim and ACK-attempt count before either side effect. Recovery suppresses another POST for that claim even when termination interrupted the first request. It does not retry delivery. This is **at-most-once local submission**, not exactly-once server delivery: death after the claim but before POST can lose delivery, and an interrupted POST has an unknown outcome. A backend idempotency contract is needed to retry that safely; none is invented. Incident persistence failure suppresses both ACK and POST until a retransmission can be claimed.

After process death an unresolved saved incident retains its identity and HTTP claim regardless of downtime. Successful ACK completion is saved separately: when that marker is present and the configured quiet interval has elapsed on the same monotonic uptime, a later matching frame starts a new incident with its own bounded ACK budget and one HTTP claim. Queued repetitions within the quiet interval remain deduplicated. Legacy snapshots without the completion marker, failed completion persistence, and a backward uptime after reboot retain the conservative first-frame policy; without a device-supplied event ID this can merge a new alert with an unresolved older one. No uncertain HTTP is replayed. `delivery_deduplicated` explains first-frame suppression after restoration. Live compatible reconfiguration preserves timing; explicit disable followed by configuration clears the old incident history.

`restorationSupported` describes implementation support, and `recoveryArmed` describes persisted eligibility. Neither means the OS will launch the app. System termination/crash recovery needs a pending Core Bluetooth operation and matching event. User swipe-away requires an accessory set up through AccessorySetupKit on iOS 26+. The reusable sibling AccessorySetupKit plugin owns authorization only; all connections, subscriptions, packet processing, ACK and HTTP stay here. Hosts must follow Apple's migration-before-any-central requirement if they choose migration. Ordinary background operation and older iOS remain available. Powered-off Bluetooth, range loss, locked-before-first-unlock Keychain access, network failure, and OS execution limits still prevent reception/delivery.

ASK changes foreground discovery permissions as well: Core Bluetooth scans return only accessories authorized to that app. Hosts that previously scanned arbitrary nearby measurement devices must plan authorization/migration for those devices too. Disarming this plugin does not expand system Bluetooth permissions. Restored work that should not continue is cancelled only after the central becomes powered on; issuing that command inside an earlier unknown-state restoration callback can leave a rejected cancellation and a connected peripheral that no longer advertises.

References: [Apple restoration guide](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html), [TN3115](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules), [AccessorySetupKit setup/migration](https://developer.apple.com/documentation/accessorysetupkit/discovering-and-configuring-accessories).

### AccessorySetupKit handoff

Before the host shows the system picker, acquire its foreground BLE lease, then await `prepareAccessorySetup()`. This stops scanning, waits for all foreground/native disconnections, detaches delegates and releases this plugin's central manager. It retains native ownership so late JavaScript calls cannot recreate a manager while the picker is active. A scan stop or disconnect alone is insufficient: an alive global-permission CBManager causes iOS error 550, `CBManagers active with global permissions`.

In a `finally` block after the picker succeeds, fails or is cancelled, await `finishAccessorySetup()`. It recreates one shared manager using the stable restoration identifier and waits for a usable Bluetooth state before releasing ownership. A failure retains the host's lease; use explicit Disable/recovery before restarting measurements. No second active manager is introduced, and pending ACK/HTTP work is not mistaken for picker success.

The host must also coordinate any other Bluetooth plugins. Smarthealth changes only the generated iOS BluetoothSerial registration to lazy loading; legacy Serial features remain registered and initialize when called. If another feature has already created a separate global manager in the current process, restart the app before authorization. This companion cannot safely destroy an unrelated plugin's live manager or use its private fields.

Apple's ASK authorization changes discovery to an accessory-specific permission model. Other previously used peripherals may require migration/authorization too. The fixed handoff does not establish compatibility with every legacy measurement device, and new-device discovery/foreground measurements must be physically checked after authorization. The plugin does not silently authorize or migrate other accessories.

## iOS behavior

1. Discover/connect to the chosen peripheral through the existing BluetoothLE plugin in the foreground. Initialize Bluetooth before arming this companion.
2. Call `configure(...)`, then `start()`. `start()` arms the next background session; it does not immediately take the foreground connection.
3. On entering the background, native code stops the parent's central scan and cancels **all** its existing central connections. It waits for disconnection callbacks, then connects the configured cached peripheral through that same central manager.
4. Native code discovers the configured service/characteristics and enables notifications. There is a reception gap during this handoff. `armed: true` does not mean notifications are ready; `monitoring: true` means they have been enabled.
5. Matching packets create incidents. Acknowledgement and optional reporting start independently. No JavaScript timer or network completion is needed to acknowledge the device.
6. Returning to the foreground automatically suspends native monitoring and cancels its connection. The app must **await `suspend()`** before restarting normal foreground BLE operations. Arming is retained for the next background transition. `stop()` also disarms.

Late foreground commands are rejected during native ownership. Takeover disconnects pending foreground requests rather than passing matched notifications into their response callbacks. The app should cancel its own pending transactions and reconnect loops on pause, and restart them only after `suspend()` resolves. A failed `suspend()` means ownership may still be retained; inspect status or retry before restarting foreground BLE.

Only one configured peripheral is monitored. This companion does not coexist with another custom subclass registered as `BluetoothLePlugin`, another background owner, or another BLE plugin trying to control the same peripheral. The original plugin source is not patched, forked or copied. Version 6.7.4 is deliberately pinned because the subclass uses its protected native connection state.

### Reconnecting after range loss

If the configured peripheral disconnects during active background monitoring, the plugin requests a connection using its cached iOS UUID. Core Bluetooth can keep the request pending while the app is suspended and complete it when the peripheral returns within range and accepts connections. After reconnecting, the plugin discovers the configured characteristics as needed and restores the notification subscription. The existing ASK authorization applies to the same peripheral. [Apple's Core Bluetooth restoration guide](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html)

`maxConnectionFailures` defaults to three. The counter advances when Core Bluetooth reports a connection failure through `didFailToConnectPeripheral`. It resets when notifications are enabled or a new background session starts. At the limit, the plugin records `connection_retry_limit` and ends active monitoring. A later foreground-to-background transition can start a fresh attempt if the plugin remains armed and its configuration is valid.

After process termination, reconnection can relaunch the app if iOS preserved the pending connection and allows restoration. Relaunch after a user swipe-away requires an ASK-authorized accessory on iOS 26 or later. Bluetooth must be powered on, the peripheral must be available to connect, and the saved recovery configuration must still be valid. Increasing `maxConnectionFailures` only changes how many failures the plugin tolerates. [Apple's relaunch rules](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules)

## Install in Cordova

From your app directory, with this repository alongside it:

```sh
cordova plugin add cordova-plugin-bluetoothle@6.7.4
cordova plugin add ../cordova-plugin-bluetoothle-background
cordova prepare ios
```

The iOS `after_prepare` hook changes only the generated `BluetoothLePlugin` registration to `BLEBackgroundPlugin` and ensures `UIBackgroundModes` includes `bluetooth-central`. Source files are installed by `plugin.xml`. Other background modes are preserved. The hook refuses to overwrite an existing custom native class.

Ensure the host app has an appropriate `NSBluetoothAlwaysUsageDescription` in its Info.plist. This package does not invent permission wording on the app's behalf. Rebuild the native app after installation; a web reload is insufficient.

## iOS and Android Urion BP Watch history

After arming the existing Urion watch session in the foreground, prepare authenticated history delivery:

```ts
await background.setUrionBPHistory({
    deviceId: selectedWatch.address,
    iosSerialSource: 'manufacturerData', // Optional on iOS.
    androidSerialSource: 'deviceAddress', // Optional on Android.
    session, // Same accountId and expiresAt as the armed recovery session.
    url: preparedUploadURL,
    headers: preparedPlainHeaders, // Includes x-auth-token.
    device: apiDeviceId,
    readingType: bpReadingTypeId,
    poReadingType: poReadingTypeId, // Optional; omit to keep BP-only behavior.
    steps: { // Optional and independent of poReadingType.
        readingType: stepsReadingTypeId,
        historyUrl: preparedHistoryURL,
        historyHeaders: preparedHistoryHeaders
    },
    source: apiSourceId
});
```

On iOS this API requires a matching armed recovery session, a foreground caller with native Bluetooth ownership released, HTTPS, a nonempty `x-auth-token`, and the Urion 16-byte `sum8` frame configuration. `poReadingType` must differ from the BP reading type. It provisions the upload configuration in device-only Keychain without starting a connection or sending a request. It reuses the armed session's connection and serialized command queue; SOS acknowledgements take priority over queued history commands. Android implements the same upload contract with its native storage and lifecycle described below.

On background connection/restoration, after notification subscription is ready, native code schedules BP and then PO history when configured. Checksum-valid `73 02` BP and `73 03` PO data-change notifications schedule another read of their respective type. Response matching, pending work and upload progress are kept separate by type. A failed or timed-out GATT exchange blocks that type until a new connection, preventing late responses from being consumed by a new request. Identity failures prevent history reads. Notifications report that data changed; they do not contain an exact-time PO measurement.

On iOS, set `iosSerialSource: 'manufacturerData'` to use the selected Urion watch's advertised MAC for history uploads. The plugin reads six bytes starting at offset 4 and adds the lowercase `bpw` prefix. While an account is signed in, the native scan can capture the advertisement before arming. The plugin saves the observed serial for the matching account and peripheral in device-only Keychain once the host opts in. Future background connections and relaunches reuse it. A first-time setup or an upgrade needs one complete manufacturer advertisement from the selected watch. While waiting for it, the plugin records `bp_history_serial_missing` and continues handling SOS. The plugin keeps a valid observation in memory if Keychain saving fails and can retry persistence when history starts. The serial is omitted from diagnostic events.

To apply this policy at native startup to previously saved history configuration, set the boolean `BLEBackgroundUrionSerialFromManufacturerData` in the host's Info.plist to `true`. Hosts that omit both opt-ins use System ID (`180A` / `2A23`).

BP uses command `0x14`, requesting pages of 50 records with a maximum of ten pages per attempt. PO uses command `0x2D` for each Manila calendar day, initially covering today and the previous 29 days, then starting at the last uploaded day within that window. The PO index declares the sample interval and the observed watch interval is 60 minutes. Slots therefore have hourly timestamps even when a spot measurement was taken between hours. Zero samples are ignored. An exact spot-measurement time cannot be recovered from this history format.

Both types preserve the existing Smartcare date adjustment: read the raw watch timestamp's clock components in `Asia/Manila`, interpret those components in the phone's current time zone, then convert to UTC for the payload's `date`. The payload's `timezone` is the phone time-zone identifier. Paging and saved upload progress use the raw watch timestamp, independently of this adjustment.

Uploads POST `{ readings: [...] }` with the native serial, supplied `device`, `readingType` and `source`, `manual: "false"`, adjusted date/time zone, and these values:

| Type | `readingValue` | `value` |
| --- | --- | --- |
| BP | `{ systolic, diastolic, pulseRate }` | `[systolic, diastolic, pulseRate]` |
| PO | `{ spo2, pulseRate: 0 }` | `[spo2, 0]` |

For BP and PO, the oldest eligible reading is sent first. After confirmed delivery, all remaining eligible readings are sent in one batch. Native code checks the HTTP status and the server's per-reading results before saving progress. Confirmed duplicates count as delivered, including HTTP 409. A non-duplicate rejection in a batch leaves progress at the last confirmed upload, even on HTTP 2xx. A failed attempt ends without a UI error or automatic HTTP retry. A later history read may fetch the remaining readings again.

### Opt-in iOS heart-rate uploads

To handle Urion `73 01`, pass `heartRate: { url, headers, hourlyWindowLastMinute }` to `setUrionBPHistory()`. Supply the HTTPS heart-rate endpoint and its authenticated headers. Set `hourlyWindowLastMinute: 3` to accept triggers during minutes `00` through `03`, inclusive, on the phone clock at receipt. The option accepts integers from 0 through 59 and takes precedence over `atStartOfHourOnly`. Without a window, `atStartOfHourOnly: true` accepts minute `00` and omitting both options accepts triggers throughout the hour. Android currently handles the other configured reading types.

The native reader runs `0x15` for the Manila calendar day of the notification and waits for the full response. It posts the newest nonzero slot as a single JSON object with `serial`, `device`, the adjusted UTC `date`, the phone `timezone`, and numeric `heartRate` in bpm. The account/watch cursor advances after HTTP 2xx or an HTTP 409 with a duplicate message in the response. An unchanged slot is skipped after confirmation.

### Opt-in background upload notifications

To show a local confirmation, add `uploadNotifications` to the options passed to `setUrionBPHistory()`. Each reading type can be enabled independently by supplying its title and body:

```ts
await background.setUrionBPHistory({
    ...historyOptions,
    uploadNotifications: {
        bloodPressure: { title: 'Watch data uploaded', body: 'New blood pressure data from your watch was uploaded.' },
        bloodOxygen: { title: 'Watch data uploaded', body: 'New blood oxygen data from your watch was uploaded.' },
        steps: { title: 'Watch data uploaded', body: 'New step data from your watch was uploaded.' },
        heartRate: { title: 'Watch data uploaded', body: 'New heart rate data from your watch was uploaded.' }
    }
});
```

Omitting `uploadNotifications` keeps the feature off. Each confirmation follows a complete, successful upload triggered by `73 01` (iOS), `73 02`, `73 03`, or `73 04` while native background monitoring owns the watch. For heart rate, a recognized duplicate also counts as success. Routine connection history, empty reads, failed uploads, and callbacks invalidated by handoff produce no confirmation. Steps also require the optional step replacement configuration below.

Request the app's notification permission in the foreground. Hosts can use their existing permission flow, including Capacitor Local Notifications. iOS posts through `UNUserNotificationCenter`; Android posts through the separate **Watch data uploads** channel (`bluetoothle_background_uploads`), which requires `POST_NOTIFICATIONS` permission on Android 13 and later. Uploads proceed according to the existing rules when notifications are disabled. The plugin posts locally using the supplied text and does not add reading values to that text.

To update alert preferences after arming, pass the current recovery session and its notification options to `setSession()`. Its optional `mutedUploads` array suppresses confirmations for the listed keys (`bloodPressure`, `bloodOxygen`, `steps`, or `heartRate`). An empty array enables all configured confirmations. Reads and uploads continue when their confirmations are muted.

### Temporary watch reception diagnostics

Pass `{ diagnosticUrionFrames: true }` as the second argument to `setSession()` to opt in. Native background monitoring posts a **Watch notification received (test)** local notification with the complete hexadecimal frame. This displays watch-initiated `73 xx`, `37`, and empty-payload `51` frames, including frames with invalid checksums. Reading responses and command acknowledgements are excluded. The normal BLE processing still validates the checksum.

This diagnostic uses the app's notification permission and the Android **Watch diagnostics** channel (`bluetoothle_background_watch_diagnostics`). It is available without history configuration. Hosts that already set `diagnosticWatchNotifications` in `setUrionBPHistory()` retain that behavior until they pass session notification options. To turn diagnostics off, pass `diagnosticUrionFrames: false` or omit that field from the session notification options.

For checksum-valid `73 04` triggers, the same opt-in records the step replacement stages. If the workflow stops, a **Watch steps upload (test)** alert identifies the stage and includes the HTTP status when available. These stage diagnostics exclude reading values, server response bodies and credentials.

Use `stepDiagnostics` in `setSession()` to control step diagnostic alerts separately from the raw frame alerts. On iOS this also controls test-start and replacement-verification alerts for explicitly armed step tests. Omitting the option keeps the existing diagnostic behavior.

### Opt-in background incident delivery notifications

Pass an `incidentDelivery` message with a `title` and `body` in the second argument to `setSession()` to show a local alert after an HTTP 2xx response to a native background incident POST. This works with any configured incident rule, including Urion SOS, and requires no history configuration. It uses the app's notification permission and the Android **Watch data uploads** channel. BLE acknowledgement and HTTP delivery retain their existing behavior when alerts are disabled.

Pass an optional `incidentDeliveryUnavailable` message with a `title` and `body` to show a local alert when the server returns HTTP 503. The incident is still recorded as a failed delivery. Other response statuses and network failures follow the existing delivery behavior.

The session notification options replace previous values for the same recovery session. Omitting the second argument keeps that session's previously stored options. Pass an empty object to turn the session alerts off. Account revocation clears the options.

### Opt-in daily step replacement

Omit `steps` to keep existing BP, PO, and SOS behavior. With `steps` configured, a checksum-valid `73 04` received on the native watch connection queues a read. The reader requests the current watch day with `0x07` and day offset `0`. It waits for both same-day frames before extracting steps, calories, and walking distance in meters. Repeated notifications coalesce while work is queued. SOS acknowledgement still takes priority on the native BLE write queue. A host can also explicitly arm the iOS one-shot described below.

Use distinct BP, PO (if present), and step reading-type IDs. Supply HTTPS upload and history URLs with no query string, credentials in the URL, or fragment. Both header objects require the current session's `x-auth-token`. Include any additional history API headers in `historyHeaders`. The configuration is stored and revoked with the armed recovery session on each platform. Hosts continue to own foreground handling.

The parser uses the reported watch calendar date at midnight in the phone's time zone. The plugin skips zero-step totals. It queries `historyUrl` with `metric=Activity Steps`, the same adjusted UTC timestamp for `start_date` and `end_date`, `per_page=50`, and `sort=-date`. The service must return `{ data: [{ date, deviceSerial, readingId }] }` with timezone-aware ISO dates and string reading IDs. The plugin matches the exact timestamp and native watch serial, then deletes matching IDs at `{url}/{readingId}` with the upload headers. Each DELETE that receives an HTTP status from 100 through 599 allows the next operation, including HTTP 400, 404 and 503. After the last response the plugin posts one reading to `url` with the shared fields above and the following step values.

```json
{
  "readingValue": { "steps": 4280, "calories": 168, "distance": 3120 },
  "value": [4280, 168, 3120]
}
```

A failed lookup or a DELETE without an HTTP response stops the attempt. The step POST accepts an explicit `duplicate_reading` acknowledgement, including in an HTTP error response. A nonempty `rawResponse.errorFound` or `errorFound` array succeeds only when every entry has `error: "duplicate_reading"`. Other responses follow HTTP success status. Diagnostics record the DELETE status and the accepted POST outcome. Previous deletions remain effective if a later operation fails.

On iOS, a foreground host can call `armUrionStepsTest(session, 60)` to schedule one test a minute after the app enters the background, or omit the delay to test as soon as the watch subscription is ready. Both timings require native ownership and an active notification subscription. iOS may defer the timer while suspended. A real `73 04` during the wait consumes the same one-shot. The test reads the final history back to verify the matching row count and total. Each test requires an explicit call.

Only successful requests advance the device-only Keychain cursor, scoped to the account and native watch serial. BP accepts timestamps strictly newer than its cursor. PO saves both raw timestamp and SpO2 and accepts a newer timestamp **or the same latest timestamp with a different SpO2**. A legacy timestamp-only PO cursor permits that slot once to learn its value. If the oldest probe succeeds and the remaining batch fails, only the probe's successful progress is retained. BP and PO cursors are independent. Disable/logout revokes recovery and upload credentials; successful-upload cursors remain scoped for later use by the same account and watch.

The user confirmed BP history uploads on a physical iPhone both when minimized and after swipe-away. The user also observed background `po_notification_received` and an hourly latest-PO diagnostic. These observations do not establish every PO upload/relaunch case; complete physical testing remains with the host integrator. See [VALIDATION.md](VALIDATION.md) for earlier recovery validation.

## Install in Ionic/Capacitor

```sh
npm install --save-exact cordova-plugin-bluetoothle@6.7.4
npm install ../cordova-plugin-bluetoothle-background
npx cap sync ios
npx bluetoothle-background-configure
```

Capacitor includes Cordova sources in its generated native plugin target, but [does not run Cordova configuration hooks](https://capacitorjs.com/docs/plugins/cordova#variables-and-hooks). Keep the registration applied after **both copy and sync**, because each can regenerate `config.xml`. Add to the host app's `package.json`, preserving existing hook commands with `&&`:

```json
{
  "scripts": {
    "capacitor:copy:after": "bluetoothle-background-configure",
    "capacitor:sync:after": "bluetoothle-background-configure"
  }
}
```

The script skips other platforms when run as a Capacitor hook. Defaults are `ios/App/App/config.xml` and `ios/App/App/Info.plist`. For a renamed target or different layout:

```sh
npx bluetoothle-background-configure --config ios/Example/Example/config.xml --plist ios/Example/Example/Info.plist
```

Pass `--root path/to/app` when invoking outside the app directory. The script requires XML Info.plist format and validates both files before editing. It never edits Xcode project identifiers, networking exceptions, entitlements, or unrelated app source. Verify the final app target has Background Modes → Uses Bluetooth LE accessories enabled and Bluetooth permission wording.

The installer intentionally rejects an app already using a custom Bluetooth subclass. Migrate that integration first rather than running two background owners. Installation instructions assume Capacitor's CocoaPods integration; Swift Package Manager integration has not been verified.

## Android setup and behavior

Uses standard Android APIs across phone brands/models; there are no manufacturer checks or private device APIs. Requires Android API 26+ and a host compiling against SDK 34+ (the integration host uses min 26 and compile/target 36). All Java and Android resources live in this plugin. No host-owned Java/Kotlin or edits to the installed parent plugin are needed.

For Capacitor, install this package and run `npx cap sync android`. Add `bluetoothle-background-configure-android` to **both** `capacitor:copy:after` and `capacitor:sync:after`, preserving existing commands. Run it once after sync if hooks were not yet installed. It replaces only the generated `BluetoothLePlugin` android-package registration with `com.hme.bluetoothle.background.BLEBackgroundPlugin`; it rejects another custom subclass and parent versions other than 6.7.4. It skips iOS when `CAPACITOR_PLATFORM_NAME=ios`. Cordova's `after_prepare` applies the same registration automatically.

The plugin manifest supplies a non-exported `connectedDevice` foreground service, a non-exported `BOOT_COMPLETED` receiver, `RECEIVE_BOOT_COMPLETED`, Bluetooth connection/foreground-service/notification/Internet permissions, a bounded partial wake lock, and its notification icon. It adds no location permission, battery exemption, companion association, scan, alarm or scheduled restart loop. Native code connects to the selected Android Bluetooth address.

1. Initialize the existing parent Bluetooth plugin while visible. For recovery, call `setSession({ accountId, expiresAt })` and supply the same credential scope as `configuration.restoration`. `configure()` alone never enables monitoring. Generic configurations without `restoration` retain ordinary process-local behavior.
2. Await `start()` while visible. It checks parent initialization/Bluetooth, requests connection/notification permissions, starts the foreground service and durably arms recovery only after preparation succeeds. A low-importance ongoing notification remains present while armed. `android.notificationTitle` / `notificationText` customize it. Denying notification permission does not grant Bluetooth permission or prohibit the service; Android still exposes the foreground service through Active apps.
3. On pause, the existing ownership gate retires foreground callbacks and uses the parent's public stopScan/disconnect/close actions before native GATT connects. Failed retirement keeps foreground BLE blocked. Only the current configured GATT subscription enters the packet engine. SOS acknowledgements use Write with response and take priority over queued history operations; an in-flight ATT operation completes first.
4. On resume or cold foreground entry, await `suspend()` before ordinary BLE initialization. A recovered service is adopted by the new plugin instance, keeping the gate closed until GATT teardown succeeds. `suspend()` keeps saved arming for the next pause. Disconnect is awaited, with close after five seconds; close failures retain ownership for retry. Navigation/settings leases remain host-owned.
5. Native process recovery reloads encrypted configuration/session/history settings and SOS submission claims, opens a new GATT client, discovers services and subscribes without constructing a WebView. `START_STICKY` requests OS restart only after durable arming; it is not a restart guarantee. WebView reset/destruction detaches an enabled recovery session instead of disarming it. Recents removal uses `stopWithTask=false` and does not deliberately stop the service. An OS-delivered `BOOT_COMPLETED`, normally after first unlock, can start the connectedDevice service when the saved account/session is still eligible. No direct-boot credential access is used.
6. Disable, logout, account or credential-scope replacement, expiration, and native HTTP 401/403 revoke recovery. Revocation precedes teardown and cancels outstanding requests; a durable tombstone prevents failed state deletion from restoring an old account. The credential expiry is checked at recovery, BLE handling and HTTP execution, with a bounded native expiry timer. `setSession()` never arms monitoring. Tokens/configuration and account/watch/type cursors use Android Keystore AES-GCM and credential-protected `noBackupFilesDir`; they do not enter event logs or backup. Cursors persist independently of enabled state. There is no token refresh or persisted failed-upload queue.

Connection attempts use the existing 15-second setup deadline and `maxConnectionFailures` burst (default three, two seconds apart). An enabled service waits 60 seconds after an exhausted burst before another burst; Bluetooth re-enable can retry. This is native GATT reconnection while the service exists, not periodic process-waking scanning. ACK attempts remain bounded and retransmission-driven. Acknowledgement success and HTTP success are separate; a watch alert may be dismissed even if reporting fails.

### Android BP and PO history

Call `setUrionBPHistory()` with the armed device/session and the host-prepared HTTPS URL, plain headers and reading metadata, using the same API as iOS. Set `androidSerialSource: 'deviceAddress'` to derive the `bpw…` serial from the connected device's Android Bluetooth address. The plugin verifies that the address matches the armed watch, removes the colons, and lowercases it. Set the host Android boolean resource `ble_background_urion_serial_from_device_address` to `true` to apply this policy at native startup, including recovery of previously saved history configuration. Hosts using the default System ID mode read `180A` / `2A23` over the serialized ATT queue. Both modes skip history when the identity is unavailable, with SOS still active.

The native readers mirror iOS: BP `0x14`, 50 records/page, at most ten pages; PO `0x2D` per Manila calendar day, initially today plus 29 previous days. PO's index supplies the interval (observed 60 minutes), zero slots are missing, and slots do not reveal an exact between-hour spot-measurement timestamp. Checksum-valid 16-byte `73 02` / `73 03` notifications request BP / PO refresh independently. A timed-out/invalid history exchange blocks that type until a new connection because late packets lack request IDs; another type and SOS can continue. Failed System ID ATT timeouts retire the client before any further ATT operation.

Per type, native code sends the oldest eligible reading first and, on success, all remaining readings in one batch. Android checks the HTTP status and the reading endpoint's response before saving raw progress. A confirmed duplicate counts as delivered, including a duplicate returned with HTTP 409. A batch containing a non-duplicate per-reading error leaves progress at the last confirmed upload, even when the server returns HTTP 2xx. A failed attempt discards its in-memory readings. BP requires a strictly newer raw timestamp; PO also accepts a different SpO2 at the latest timestamp and persists both. Account, native serial and reading type each scope progress. Upload dates reinterpret the raw timestamp's Manila clock components in the phone's current time zone, then convert to UTC; paging/cursors retain the raw timestamp. HTTP redirects are disabled. No credentials or measurement values are added to production logs.

### Android mechanism choice and limits

The protocol reference documents FEE7 advertising and a manufacturer-data signature `34 12 FE E7` followed by six identity bytes. Workspace evidence confirms connectable advertising for the observed firmware. Neither establishes Android bonding, the over-air address type or address stability across reboot. This implementation uses the saved address and does **not** claim verified CompanionDeviceManager compatibility.

- **CompanionDeviceManager / CompanionDeviceService / device presence:** evaluated but not enabled. They require a user-approved association; rotating BLE addresses require appropriate bonding/address resolution. No association is silently created and no exemption is assumed. A separately validated association/presence workflow could provide an additional OS wake path.
- **BLE PendingIntent scans:** evaluated but not registered. They require advertising and scanning permissions; alone they do not authorize a long-running foreground-service start on Android 12+. Android recommends short worker/job communication for that path. This implementation does not disguise an otherwise restricted service start as a scan callback.
- **Boot receiver + saved state + OS sticky restart:** implemented. Android currently permits the connectedDevice type from the boot exemption when prerequisites are met. Missing permission, restricted battery state, OEM policy, inaccessible storage or service-start denial may prevent recovery. The service retains its visible notification and Bluetooth permission requirement; there is no bypass or alarm retry.

**Settings Force stop is unsupported for automatic recovery.** A stopped package requires user interaction to reactivate; Android 15 also cancels its PendingIntents. **Android 13+ Active apps → Stop is a separate action:** Android removes the entire app without callbacks, and ordinary jobs/alarms can remain scheduled. This plugin adds none to immediately resurrect the app and promises no restart after that action. Swiping Recents, OS memory reclamation, Active apps Stop and Force stop must be tested separately. Reboot recovery waits for unlock and a still-valid credential; it is never an immediate/emergency delivery guarantee. Doze/network delays and vendor battery management remain platform limits.

Official references checked 2026-11-17: [background BLE and companion/address requirements](https://developer.android.com/develop/connectivity/bluetooth/ble/background), [background FGS exemptions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start), [connectedDevice requirements](https://developer.android.com/develop/background-work/services/fgs/service-types#connected-device), [sticky service semantics](https://developer.android.com/reference/android/app/Service#START_STICKY), [credential-protected boot storage](https://developer.android.com/privacy-and-security/direct-boot), [Active apps Stop](https://developer.android.com/develop/background-work/services/fgs/handle-user-stopping), [Force stop / Android 15](https://developer.android.com/about/versions/15/behavior-changes-all#stopped-state).

**Physical Android validation is pending.** Mocked JVM effects and APK compilation do not prove OS/OEM restart behavior, watch address stability, bonding, actual BLE notifications, API acceptance or foreground measurement behavior on a phone. See [VALIDATION.md](VALIDATION.md) for the separated matrix. No app installation/launch, real SOS or live POST was performed for this implementation.

## EMPECS background glucose monitoring

Configure the meter while the app is visible and foreground Bluetooth ownership is released. The `deviceId` is the selected meter's Core Bluetooth UUID on iOS and Bluetooth address on Android. Supply the current account session, patient and reading metadata, a host-prepared HTTPS endpoint, and authenticated headers containing `x-auth-token`:

```ts
await background.setEmpecsGlucose({
    deviceId: selectedMeter.id, // iOS: peripheral UUID; Android: Bluetooth address
    session, // accountId and expiresAt for the signed-in user
    patientId,
    url: preparedGlucoseURL,
    headers: preparedHeaders, // Includes x-auth-token
    device: apiDeviceId,
    readingType: glucoseReadingTypeId,
    source: apiSourceId,
    notifyUpload: true,
    notifyReceived: false,
    notifyConnection: true // Optional; defaults to true
});
```

The plugin connects to the selected meter's standard Glucose Service (`1808`), subscribes to glucose measurements (`2A18`), and reads the device serial (`2A25`). If the meter exposes a writable Date Time characteristic (`2A08`), the plugin attempts to set it to the phone's local time before subscribing; monitoring can continue if the clock is unavailable. Valid live readings are decoded with the meter serial, local-time timestamp, glucose value, and event (`No Event`, `After Meal`, `Before Meal`, or `Control Solution`), then POSTed as `{ readings: [reading] }` using the supplied metadata and headers. This handles live notifications; it does not request glucose history.

`notifyReceived` shows an alert when a valid measurement arrives. `notifyUpload` shows one after a successful new upload; duplicate responses are recorded as duplicates and do not trigger that alert. `notifyConnection` controls connection and disconnection alerts and defaults to `true`. Request the app's notification permission in its foreground permission flow. Missing notification permission does not authorize Bluetooth or guarantee background execution.

The configuration is opt-in and scoped to the supplied session. On Android it is encrypted with the other background credentials; on iOS it is stored in device-only Keychain when Core Bluetooth restoration is enabled. Call `syncEmpecsGlucoseCredential(currentToken)` after sign-in to retain the saved configuration only when its `x-auth-token` matches the current account. Omit the options to `setEmpecsGlucose()` to clear it. Expiry and HTTP 401/403 revoke the configuration. Transport failures have no durable retry queue, and OS scheduling, Bluetooth availability, meter range and network access still affect delivery.

## Jumper background temperature monitoring

Configure it while the app is visible and foreground Bluetooth ownership is released. It uses the same HTTPS endpoint, session, headers, patient and reading metadata, and notification options as `setEmpecsGlucose()`:

```ts
await background.setJumperThermometer({
    deviceId: selectedThermometer.id, // iOS: peripheral UUID; Android: Bluetooth address
    session,
    patientId,
    url: preparedTemperatureURL,
    headers: preparedHeaders, // Includes x-auth-token
    device: apiDeviceId,
    readingType: temperatureReadingTypeId,
    source: apiSourceId,
    notifyUpload: true,
    notifyReceived: false,
    notifyConnection: true // Optional; defaults to true
});
```

On iOS the native monitor scans for the configured peripheral using the Jumper service UUIDs and derives the `jtm` serial from six manufacturer-data bytes; it caches that serial for later connections. On Android the serial is `jtm` plus the configured Bluetooth address without colons. The monitor subscribes to `FFF0/FFF3` or the legacy Jumper service/characteristic. It accepts valid five-byte ear and forehead packets with the expected checksum and uploads Celsius values with the phone's receipt time and time zone. Object-mode readings and invalid packets are skipped. There are no thermometer history commands.

Use `syncJumperThermometerCredential(currentToken)` on login/credential refresh and `setJumperThermometer()` to clear the configuration. Connection, receipt, and upload alerts use the same options as EMPECS and are configured independently. The thermometer uses the same BLE owner and has its own session configuration and GATT connection.

## Jumper background pulse oximetry

Configure it while the app is visible and foreground Bluetooth ownership is released. It accepts the same HTTPS endpoint, session, headers, patient and reading metadata, and common notification settings as `setJumperThermometer()`:

```ts
await background.setJumperOximeter({
    deviceId: selectedOximeter.id, // iOS: peripheral UUID; Android: Bluetooth address
    session,
    patientId,
    url: preparedOximeterURL,
    headers: preparedHeaders, // Includes x-auth-token
    device: apiDeviceId,
    readingType: oxygenReadingTypeId,
    source: apiSourceId,
    notifyUpload: true,
    notifyReceived: false,
    notifyStarted: true // Optional; defaults to true
});
```

The authorized iOS peripheral's manufacturer data or the selected Android Bluetooth address supplies the `jpo` serial. The monitor uses the Jumper service `CDEACB80-5235-4C07-8846-93A37EE6B86D` and characteristic `CDEACB81-5235-4C07-8846-93A37EE6B86D`.

The monitor retains the latest valid SpO₂/pulse-rate pair. After the first valid sample, each `0x81` measurement packet resets the two-second quiet period, including packets with out-of-range values. A disconnect during that quiet period discards the pending reading. The payload uses `readingValue: { spo2, pulseRate }` and `value: [spo2, pulseRate]`, timestamped at receipt with the phone's time zone. There is no oximeter history reader.

`notifyStarted` controls the finger-removal prompt on the first valid sample and defaults to `true`. `notifyReceived` controls the alert for the finalized reading; `notifyUpload` controls the alert after a successful upload. `syncJumperOximeterCredential(currentToken)` validates restored credentials; `setJumperOximeter()` clears the configuration.

## Test upload serial prefix

Use the optional `serialPrefix` field in the native reading configuration for a test build. EMPECS, Jumper, and the Urion watch add it before the serial sent to the server. The watch uses the same upload serial for history cursors and step replacement. Use the native reading upload path for future devices so the prefix is applied once at the upload boundary.

## Simple TypeScript usage

After the platform/device-ready event and the existing plugin's Bluetooth initialization:

```ts
import * as background from 'cordova-plugin-bluetoothle-background';

await background.configure({
    deviceId: selectedDevice.address, // iOS: cached UUID; Android: Bluetooth address
    serviceUuid: 'AB00',
    notifyCharacteristicUuid: 'AB01',
    writeCharacteristicUuid: 'AB02',
    packetLength: 8,
    checksum: 'sum8',
    rules: [{
        id: 'example-notification',
        match: { offset: 0, bytes: [0x42] },
        quietPeriodMs: 5000,
        acknowledgement: { mode: 'echo', maxAttempts: 3, timeoutMs: 3000 }
    }]
});
await background.start();

// In the existing foreground/resume handler:
const status = await background.suspend();
console.log(status.events.map(event => JSON.stringify(event)).join('\n\n'));
// Restart existing foreground connection/communication here.

// When the user disables monitoring:
await background.stop();
```

The UUIDs and eight-byte command above are **synthetic examples**, not a supported device protocol. Replace them using your peripheral's specification. A complete shallow example is in [examples/background-session.ts](examples/background-session.ts). Plain Cordova JavaScript can use `window.bluetoothleBackground` after `deviceready`; existing BLE methods remain on `window.bluetoothle`.

No external request occurs without explicit `reporting` configuration. UI presentation and decisions about whom to contact belong in the host app. Native events can be read through `getStatus()` when JavaScript is running; there is no promise that the WebView will execute callbacks while suspended.

## Configuration

See [types/index.d.ts](types/index.d.ts) for the complete API.

| Setting | Meaning |
| --- | --- |
| `deviceId` | iOS: cached UUID. Android: Bluetooth address. Obtain it through the existing plugin; no name-based selection or scanning is performed here. |
| `serviceUuid`, `notifyCharacteristicUuid`, `writeCharacteristicUuid` | One GATT service and notification/command characteristics. Accepts 16-, 32-, or 128-bit Bluetooth UUID strings. |
| `packetLength` | Fixed frame length, 1–512 bytes. |
| `checksum` | `sum8`: final byte must equal the sum of all preceding bytes, masked to 8 bits. `none`: explicitly disables checksum validation. |
| `rules` | 1–16 rules. First matching rule owns the frame. Put specific matches first. |
| `rules[].match` | Byte `offset`, expected `bytes`, optional same-length `mask`. Matching uses `(actual & mask) == (expected & mask)`. |
| `rules[].quietPeriodMs` | Sliding silence boundary per rule, default 5000; range 100–300000 ms. |
| `rules[].acknowledgement` | `echo` sends the received frame unchanged; `fixed` sends configured `bytes`; `none` does not write. Fixed bytes include any checksum required by the device. |
| Acknowledgement `maxAttempts`, `timeoutMs` | Default 3 attempts (1–10), 3000 ms per write (100–30000). Retries require another matching notification. |
| `metadata` | Optional JSON object copied into incident events/reports. |
| `includePayload` | Default false. Opts into storing/reporting received packet bytes. |
| `maxEvents` | Persisted event ring limit, default 100; range 10–1000. |
| `maxConnectionFailures` | Default 3, range 1–10. On iOS, counts Core Bluetooth connection failure callbacks. See [reconnecting after range loss](#reconnecting-after-range-loss) and [Android behavior](#android-setup-and-behavior) for platform details. |

The first version requires the configured notification characteristic to support **Notify** and the command characteristic to support **Write with response**, even for configurations with no acknowledgement. It does not support indication-only characteristics or write-without-response acknowledgement. The OS's successful write callback records BLE acceptance; it cannot prove the peripheral acted on the packet.

The stream assembler accepts fragmented or concatenated frames. It starts on the first notification byte after connection and consumes fixed-length frames; bad checksums discard that frame. It cannot recover alignment after missing/extra bytes without a new connection and does not implement variable-length framing, a start delimiter, CRC algorithms, or JavaScript-defined background parsers. Packets that do not match generic notification rules can also reach the opt-in native Urion history reader. Other ordinary foreground measurement workflows do not run in the background.

All native state runs on the existing manager's main queue. Do not call the packet engine directly from another queue.

## Incidents and acknowledgements

Each rule gets a locally generated `incidentId`. Repeated matching packets within its sliding quiet period belong to the same incident, even if payload bytes change. They do not repeat delivery. A rule has one pending acknowledgement at a time, and all rules share one serialized physical write queue.

A repeat may request another acknowledgement after the previous write finishes, whether that write failed or succeeded, up to `maxAttempts`. This covers retransmissions when the peripheral did not act on an apparently successful write. No immediate timer-based retransmission is sent. After a timeout, the native connection is retired before another write can use it.

After at least `quietPeriodMs` without that rule's packets and no pending acknowledgement, the next match creates a new incident and a fresh attempt budget. Stream resets preserve deduplication state. Opt-in iOS/Android recovery also preserves it across compatible reconfiguration and process death; configurations without recovery remain process-local.

**This is a heuristic, not a protocol event ID.** A disconnect or radio gap longer than the quiet period can cause one physical incident to be treated as two; separate incidents close together can be merged. Choose a boundary appropriate to the actual peripheral. The host backend may use the local `incidentId` for idempotency when suitable. Native recovery keeps the claimed local identity, but it cannot establish a unique physical event identity without peripheral support. There is no durable delivery queue or automatic delivery retry in this version.

## Optional HTTP reporting

Only configure a destination you own and have explicitly selected:

```ts
reporting: {
    url: 'https://your-service.example/events',
    headers: { Authorization: 'Bearer APP_SUPPLIED_TOKEN' },
    timeoutMs: 8000
}
```

This adds one native JSON POST per new incident, independently of acknowledgement. The body contains `event: "notification_received"`, local `incidentId`, `ruleId`, `deviceId`, `receivedAt`, `receivedAppState`, `sentAt`, `sentAppState`, and optional configured metadata/payload. `preflight()` sends a separate `event: "preflight"` request from the foreground without arming Bluetooth. Use an endpoint that treats preflight as a test.

### Custom request body (0.1.1)

If an existing endpoint expects its own JSON fields, prepare its URL, plain headers and body while the app is in the foreground:

```ts
const reporting = {
    url: 'https://your-service.example/actions',
    headers: {
        'Content-Type': 'application/json',
        'x-auth-token': 'APP_SUPPLIED_TOKEN'
    },
    body: {
        subject: 'Device notification',
        description: 'A configured device event was received.',
        attachment: null
    },
    timeoutMs: 8000
};

await background.configure({ ...deviceConfiguration, reporting });
// Skip preflight() when reporting.body is supplied.
await background.start();
```

Here `background` is the plugin import and `deviceConfiguration` contains the usual device, GATT, framing and rule settings. Configuring or arming does not send this request. The native handler sends it once per new incident, independently of acknowledgement, without needing JavaScript to execute at notification time.

`reporting.body` must be a JSON object, including an empty object if desired. Nested objects, arrays, booleans and null values are supported; the entire configuration still has the 64 KiB limit. Do not pass `JSON.stringify(payload)` or an Angular `HttpHeaders` instance. Convert headers to a plain `Record<string, string>` first. The plugin serializes the body once and sends only those fields: it does not wrap the body, append timestamps or IDs, or substitute event data. With no `body`, the existing incident envelope remains unchanged.

**With a custom body, `preflight()` rejects without sending any request.** A POST to an action endpoint could perform the action just by testing connectivity. Skip that call in the host app; check connectivity separately only through a backend-defined safe mechanism. Default-envelope preflight behavior is unchanged.

The complete configuration is a deep snapshot taken by `configure()`. Request headers and custom body are not added to status events, event history or public OS logs. They stay in memory unless opt-in native recovery stores them in iOS device-only Keychain or Android encrypted install-local storage. Changes to the original JavaScript object do not update native configuration; configure again from the foreground after background ownership has ended. The plugin sends the supplied authentication as-is and does not run the app's login/token refresh workflow. No service-specific endpoint or recipient is built into this plugin. The opt-in Urion reader constructs the history payload described above using host-supplied API metadata.

`delivery_started` means the request was initiated. `delivery_succeeded` means an HTTP **2xx response** was received. It does not mean a caregiver received an alert or an emergency service was contacted. An HTTP failure, timeout, cancellation, or expiration records `delivery_failed`. With no destination, `delivery_skipped` is recorded. HTTP redirects are rejected so configured headers cannot be forwarded to another destination. On iOS, requests use an ephemeral session and a bounded background execution assertion. Android uses the foreground service and a bounded HTTP executor. Neither is a guaranteed delivery queue.

HTTPS is required by default. A local diagnostic HTTP endpoint also needs `allowInsecureHttp: true` and app-owned ATS/local-network configuration on iOS or domain-specific network-security settings on Android. This package does not weaken ATS or choose a diagnostic hostname automatically. Configuration and authentication headers stay in memory or opt-in protected native recovery storage; they are not written to the event file. Do not put secrets into metadata, payloads, or URL query strings.

## Status and logs

`getStatus()` returns `available`, `configured`, `armed`, `ownsBluetooth`, `monitoring`, `restorationSupported` (native recovery capability on iOS and supported Android hosts, not guaranteed relaunch), and persisted `events`. Important event names distinguish the stages:

- `armed`, `background_handoff_started`, `device_connecting`, `device_connected`, `device_disconnected`, `notifications_enabled`
- `notification_received`
- `acknowledgement_queued`, `acknowledgement_started`, `acknowledgement_written`, `acknowledgement_failed`
- `delivery_started`, `delivery_succeeded`, `delivery_failed`, `delivery_skipped`
- `packet_rejected`, `gatt_failed`, `bluetooth_unavailable`, `connection_retry_limit`, `background_monitor_stopped`
- iOS Urion BP: `bp_history_read_started`, `bp_history_read_completed`, `bp_history_read_failed`, `bp_history_upload_completed`, `bp_history_upload_failed`
- iOS Urion PO: `po_notification_received` records a checksum-valid data-change notification, even if upload scheduling is currently blocked; it does not confirm extraction or upload success.

In Debug builds only, a completed background PO history read logs `po_history_latest` with the latest returned sample's adjusted UTC `date`, phone `timezone` and `spo2`, or `po_history_no_data`. This diagnostic can include a sample already uploaded; it is outside the persisted event ring and is omitted from non-Debug builds. Credentials and upload bodies are not logged. PO has no separate persisted read/upload-completion event in this implementation.

Repeated-notification diagnostics are emitted to the OS log but omitted from the persisted ring so they cannot evict important outcomes. Xcode/device Console logs use `[BLEBackground]` and include event name and app state; read the full details through `getStatus()`. The ring persists across launches in private Application Support on iOS (protected until first unlock) or private app files on Android. Android flushes the ring asynchronously. `clearEvents()` clears the ring and records `events_cleared`. Review metadata/payload sensitivity in the host UI and backend.

## iOS execution limits

With `bluetooth-central` enabled, iOS can wake the app for Bluetooth events. The plugin handles notifications, acknowledgements, and optional HTTP reporting in native code while the WebView is suspended. Reception requires an active connection and notification subscription. See [reconnecting after range loss](#reconnecting-after-range-loss) for how the connection resumes. [Apple's Core Bluetooth background guide](https://developer.apple.com/library/archive/documentation/NetworkingInternetWeb/Conceptual/CoreBluetooth_concepts/CoreBluetoothBackgroundProcessingForIOSApps/PerformingTasksWhileYourAppIsInTheBackground.html)

The same native path can handle other notifications that fit the configured packet format and rules. The Smartcare host configures SOS plus the optional native BP/PO history reader described above. History delivery uses prepared foreground authentication and saved successful-upload cursors; failed readings are not retained for retry. ASK supplies accessory authorization, while native code owns the connection, commands and uploads.

iOS 0.3.0 implements opt-in Core Bluetooth recovery as described above. Authorization is provided by the separate AccessorySetupKit plugin. Relaunch and reception depend on Apple's rules and physical validation; they are never guaranteed. Android recovery and its distinct OS limitations are described above. After expiry, revocation, inaccessible/corrupt recovery, or unrecoverable connection failure, reopen/sign in and prepare a fresh configuration.

Use a physical iPhone/iPad for background testing. Simulator, Mac Catalyst, and iOS apps running on a Mac report `available: false`. Android is implemented separately above; web monitoring is unavailable.

## Testing and removal

From this repository:

```sh
npm install
npm test
npm run test:native
npm run test:android
npm run check:types
npm pack --dry-run
```

Native iOS tests require macOS and Xcode/Command Line Tools. Android JVM tests require JDK 17+ and an `org.json:json` JVM jar; `scripts/test-android.cjs` accepts `BLE_BACKGROUND_JSON_JAR` or finds an existing Gradle-cache copy. Tests use synthetic packets and mocked delivery; they do not use Bluetooth hardware or contact any endpoint. They cover checksums, fragmented/concatenated frames, matching, deduplication boundaries, echo/fixed/no acknowledgements, serialized writes, bounded retries, delivery outcomes, config validation, bridge routing, and installer conflicts/idempotence. Request-construction tests cover the default envelope, exact custom JSON bodies, headers, timeout, snapshot behavior and rejection of custom-body preflight. Mocked native iOS/Android history tests cover native identity, BP paging, PO day/interval parsing, time-zone adjustment, independent response matching, oldest-first/batch delivery, HTTP 2xx acceptance, failure cleanup and account/watch cursor isolation including equal-timestamp PO value changes. Host lifecycle and physical BLE behavior need separate device testing.

For a device test, first configure **without reporting**. Initialize the existing BLE plugin, select/cache the peripheral, arm, background the app, trigger the configured device event, and inspect `[BLEBackground]` logs. Confirm acknowledgement behavior with the peripheral manufacturer; it may dismiss a device alert. Return to foreground, await `suspend()`, inspect event history and resume ordinary communication. Only then test an explicitly selected diagnostic server. Also test Bluetooth off/on, disconnect/reconnect and foreground transitions without Xcode attached.

For Capacitor removal, disarm and restore registration **before** removing the package. Remove the two package hook commands before running sync:

```sh
npx bluetoothle-background-configure --restore
# Remove the package's copy/sync hook commands from the app's package.json here.
npm uninstall cordova-plugin-bluetoothle-background
npx cap sync ios
```

Remove the native `restoreAtLaunch` call/import when uninstalling this package. `--restore` preserves background modes because other features may use them; remove `bluetooth-central` manually only if no longer needed. For Cordova, remove the plugin and run `cordova prepare ios` to regenerate the parent registration. Rebuild after either removal.

To publish on GitHub, put this directory's contents in your chosen repository, including tests and examples. No remote URL or account name is embedded. The package is MIT licensed; review the license and version before making a public release.


## Versions

### v0.8.0 — Upload serial prefixes and history delivery (unpublished)

- Add an optional `serialPrefix` for EMPECS, Jumper and Urion reading uploads on iOS and Android. Urion history cursors and step replacement use the prefixed serial.
- Check per-reading BP/PO upload results before advancing progress. Confirmed duplicates count as delivered, while non-duplicate rejections leave progress at the last confirmed upload.
- Extend the Jumper pulse oximeter quiet period when additional measurement packets arrive, keeping the latest valid sample.
- Add native regression coverage for serial prefixes, delivery outcomes and oximeter timing. No npm publication has been performed.

### v0.7.0 — Jumper pulse oximetry (unpublished)

- Add opt-in iOS and Android background monitoring for the Jumper pulse oximeter's live SpO₂ and pulse-rate stream.
- Identify the sensor from iOS manufacturer data or the configured Android Bluetooth address, then upload the latest valid sample after a two-second quiet period.
- Add independent secure configuration, credential synchronization, restoration and configurable start/receipt/upload notifications.
- Add native decoder and service/recovery coverage. No npm publication has been performed.

### v0.6.0 — Jumper thermometer monitoring (unpublished)

- Add opt-in iOS and Android live temperature monitoring for selected Jumper thermometers, including the current and legacy GATT service profiles.
- Derive the thermometer serial from iOS manufacturer data or the configured Android Bluetooth address; decode valid ear/forehead packets into Celsius readings with receipt timestamps.
- Add independent account-scoped configuration, restoration, credential synchronization and optional connection/receipt/upload alerts.
- Add native thermometer decoder and Android service/recovery coverage. No npm publication has been performed.

### v0.5.0 — EMPECS glucose monitoring (unpublished)

- Add opt-in iOS and Android live glucose monitoring for a configured EMPECS meter using the standard Glucose Service and authenticated reading uploads.
- Decode meter serials, glucose values, timestamps and meal/control-solution events; set the meter clock when its Date Time characteristic is writable.
- Add configurable local alerts for readings received, successful uploads, and meter connection changes.
- Persist the account-scoped configuration securely and restore it while the session remains eligible. `syncEmpecsGlucoseCredential(currentToken)` clears it on token mismatch; expiry and HTTP 401/403 also revoke it.
- Add native iOS and Android decoder and upload-result tests. No npm publication has been performed.

### v0.4.0 — Android recovery and native BP/PO history (unpublished)

- Add Android encrypted account/session recovery, OS-requested service restart, post-unlock boot recovery and WebView-independent ownership, with disable/logout/credential-expiry revocation.
- Preserve native SOS submission claims and bounded ACK attempts across restart; adopt recovered GATT ownership before foreground measurements.
- Add Android System ID serial discovery, BP/PO readers, SOS-priority ATT operations, oldest-first/batch uploads and independent account/watch/type success cursors, matching the existing iOS upload contract.
- Add optional native `73 04` daily step replacement on iOS and Android using host-supplied history and upload configuration.
- Add opt-in native iOS heart-rate uploads on `73 01` with an optional phone-clock hour filter and duplicate-response handling.
- Add per-reading-type, opt-in native local notifications after successful background uploads triggered by the watch.
- Allow changing upload confirmation and step diagnostic alert preferences through the active recovery session.
- Add optional test notifications that show raw watch-initiated frames on receipt.
- Add opt-in local alerts for successful background incident POSTs and HTTP 503 responses, and support raw Urion test alerts without a history upload configuration.
- Document companion/presence/scan alternatives, Force stop and Active apps Stop distinctions, mocked/compile validation and pending physical Android tests.
- Retain the BluetoothLE 6.7.4 parent dependency. No npm publication has been performed.

### v0.3.0 — iOS native recovery and BP/PO history (unpublished)

- Add opt-in native Urion BP/PO history extraction and authenticated uploads on the existing armed connection, including System ID serial discovery and shared serialized commands with SOS priority.
- Preserve the Smartcare watch-clock adjustment and independent account/watch upload cursors; permit updated PO values at the latest saved timestamp.
- Send the oldest eligible reading first, then the remainder in one batch; accept all HTTP 2xx responses and discard failed in-memory readings.
- Add PO notification diagnostics, a Debug-only latest-sample log, and mocked history parsing, upload and recovery regression tests.
- Restore pending connections and notification subscriptions at native launch using a stable Core Bluetooth restoration identifier.
- Save account-scoped recovery configuration and incident state in the device-only Keychain, with credential expiry and revocation on disable or logout.
- Coordinate the shared Bluetooth manager with AccessorySetupKit authorization and the handoff back to foreground scanning.
- Preserve incident deduplication, acknowledgement attempt counts, and HTTP submission claims across relaunch.
- Add native tests for restoration, Bluetooth ownership, and recovery policy.

### v0.2.0

feat(android): add native background BLE monitoring and SOS support

- Add connected-device foreground service with exclusive BLE handoff
- Handle configurable packets, bounded acknowledgements and HTTP delivery
- Add Android setup helpers, tests and documentation
- Preserve existing iOS behavior
- Bump version to 0.2.0

See [CHANGELOG.md](CHANGELOG.md) for earlier release history.
