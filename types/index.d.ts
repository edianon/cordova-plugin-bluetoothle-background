export interface Configuration {
    /** iOS: cached Core Bluetooth UUID. Android: Bluetooth address obtained through the existing plugin. */
    deviceId: string;
    serviceUuid: string;
    notifyCharacteristicUuid: string;
    writeCharacteristicUuid: string;
    packetLength: number;
    /** sum8 validates the last byte against the sum of every preceding byte. */
    checksum: 'sum8' | 'none';
    rules: NotificationRule[];
    /** Optional JSON metadata copied into received incidents. */
    metadata?: Record<string, unknown>;
    /** Default false. Received packet bytes can contain private device data. */
    includePayload?: boolean;
    /** Android foreground-service notification. Does not change iOS behavior. */
    android?: {
        notificationTitle?: string;
        notificationText?: string;
    };
    reporting?: {
        url: string;
        headers?: Record<string, string>;
        /** Optional complete JSON object sent unchanged instead of the incident envelope.
         * Prepared in the foreground; no interpolation or added event fields.
         * preflight() rejects without sending when this is supplied. */
        body?: Record<string, unknown>;
        /** Default false. The host must separately allow local HTTP in ATS / Android network security settings. */
        allowInsecureHttp?: boolean;
        /** Default 8000; 100–30000. One POST per incident, no automatic retries. */
        timeoutMs?: number;
    };
    /** Default 100; 10–1000. Event files exclude configuration/HTTP headers; opt-in recovery stores them in platform-protected storage. */
    maxEvents?: number;
    /** Default 3; 1–10. Consecutive failures reset when notifications are enabled. */
    maxConnectionFailures?: number;
    /** Opt-in native recovery: iOS device-only Keychain; Android encrypted install-local storage. Must match setSession().
     * expiresAt is the prepared credential expiry in Unix seconds. */
    restoration?: Session;
}

export interface Session { accountId: string; expiresAt: number; }

export interface SessionNotifications {
    /** Testing only. Show raw watch-initiated Urion frames before validation. */
    diagnosticUrionFrames?: boolean;
    /** Show step troubleshooting and explicitly armed step-test alerts. */
    stepDiagnostics?: boolean;
    /** Suppress these configured upload confirmations for the current session. */
    mutedUploads?: Array<keyof UrionUploadNotifications>;
    /** Show after a successful incident POST made by native background monitoring. */
    incidentDelivery?: UrionUploadNotification;
    /** Show when a native background incident POST receives HTTP 503. */
    incidentDeliveryUnavailable?: UrionUploadNotification;
}

export interface UrionStepHistoryReplacement {
    readingType: string;
    /** HTTPS Activity Steps history endpoint. The plugin adds the date and metric query. */
    historyUrl: string;
    /** Authenticated headers for history lookup, separate from the upload/delete headers. */
    historyHeaders: Record<string, string>;
}

export interface UrionUploadNotification {
    title: string;
    body: string;
}

export interface UrionUploadNotifications {
    bloodPressure?: UrionUploadNotification;
    bloodOxygen?: UrionUploadNotification;
    steps?: UrionUploadNotification;
    /** iOS only. */
    heartRate?: UrionUploadNotification;
}

export interface UrionHeartRateUpload {
    url: string;
    headers: Record<string, string>;
    /** When true, accept a trigger only during minute 00 in the phone's time zone. */
    atStartOfHourOnly?: boolean;
    /** Last eligible minute on the phone clock (0–59 inclusive). Takes precedence over atStartOfHourOnly. */
    hourlyWindowLastMinute?: number;
}

export interface ReadingSerialOptions {
    /** Optional test prefix for the serial sent to the server. Defaults to empty. */
    serialPrefix?: string;
}

export interface UrionBPHistoryUpload extends ReadingSerialOptions {
    /** The armed iOS peripheral UUID or Android Bluetooth address. */
    deviceId: string;
    /** iOS opt-in to derive the Urion serial from advertisement manufacturer data. Omit to use System ID. */
    iosSerialSource?: 'manufacturerData';
    /** Android opt-in to derive the Urion serial from the Bluetooth device address. Omit to use System ID. */
    androidSerialSource?: 'deviceAddress';
    session: Session;
    url: string;
    headers: Record<string, string>;
    device: string;
    readingType: string;
    /** Optional reading type for automatic Urion blood oxygen history. */
    poReadingType?: string;
    /** Omit to leave native 0x73 0x04 handling disabled. */
    steps?: UrionStepHistoryReplacement;
    /** Optional iOS heart-rate upload triggered by 0x73 0x01. */
    heartRate?: UrionHeartRateUpload;
    /** Opt-in messages after a successful background upload triggered by the watch. */
    uploadNotifications?: UrionUploadNotifications;
    /** Testing only. Post the hex of watch-initiated frames as they arrive in the background. */
    diagnosticWatchNotifications?: boolean;
    source: string;
}

export interface NotificationRule {
    id: string;
    match: { offset: number; bytes: number[]; mask?: number[] };
    /** Sliding silence boundary per rule. Default 5000; 100–300000. */
    quietPeriodMs?: number;
    acknowledgement:
        | { mode: 'none' }
        | { mode: 'echo'; maxAttempts?: number; timeoutMs?: number }
        | { mode: 'fixed'; bytes: number[]; maxAttempts?: number; timeoutMs?: number };
}

export interface BackgroundEvent {
    event: string;
    eventAt: string;
    eventAppState: 'foreground' | 'inactive' | 'background';
    incidentId?: string;
    ruleId?: string;
    deviceId?: string;
    receivedAt?: string;
    receivedAppState?: string;
    attempt?: number;
    error?: string;
    payload?: number[];
    metadata?: Record<string, unknown>;
}

export interface Status {
    /** iOS: remains true even after releasing the manager; migration must precede first initialization. */
    managerInitializedInProcess?: boolean;
    available: boolean;
    configured: boolean;
    armed: boolean;
    ownsBluetooth: boolean;
    monitoring: boolean;
    events: BackgroundEvent[];
    /** Native recovery eligibility and actual relaunch remain OS/device dependent. Android Force stop requires user interaction. */
    restorationSupported: boolean;
    recoveryArmed?: boolean;
    restored?: boolean;
    /** Configured peripheral identifier; no credentials or request body. */
    deviceId?: string;
}

export function configure(configuration: Configuration): Promise<Status>;
export function start(): Promise<Status>;
export function stop(): Promise<Status>;
/** Release native background ownership, keeping start() armed for the next background transition. */
export function suspend(): Promise<Status>;
export function getStatus(): Promise<Status>;
export function clearEvents(): Promise<Status>;
/** Clear on logout/account invalidation on iOS and Android. Does not arm monitoring. */
export function setSession(session?: Session, notifications?: SessionNotifications): Promise<Status>;
/** Prepare authenticated BP and optional PO/steps delivery for the armed Urion watch on iOS/Android. */
export function setUrionBPHistory(options: UrionBPHistoryUpload): Promise<Status>;
export interface EmpecsGlucoseConfiguration extends ReadingSerialOptions {
    deviceId: string;
    session: Session;
    patientId: string;
    url: string;
    headers: Record<string, string>;
    device: string;
    readingType: string;
    source: string;
    notifyUpload: boolean;
    notifyReceived: boolean;
    /** Notify when the background meter connects or disconnects. Defaults to true. */
    notifyConnection?: boolean;
}
/** Prepare EMPECS monitoring while visible. Omit options to revoke that configuration. */
export function setEmpecsGlucose(options?: EmpecsGlucoseConfiguration): Promise<Status>;
/** Retain a restored configuration only if its prepared authorization matches the signed-in credential. */
export function syncEmpecsGlucoseCredential(token: string): Promise<Status>;
/** The native monitor derives the serial for the selected Jumper from Bluetooth. */
export type JumperThermometerConfiguration = EmpecsGlucoseConfiguration;
/** Prepare the authorized Jumper while visible, or omit options to revoke its configuration. */
export function setJumperThermometer(options?: JumperThermometerConfiguration): Promise<Status>;
export function syncJumperThermometerCredential(token: string): Promise<Status>;
export interface JumperOximeterConfiguration extends EmpecsGlucoseConfiguration {
    /** Show the finger-removal prompt when the first valid sample arrives. Defaults to true. */
    notifyStarted?: boolean;
}
/** Prepare the authorized Jumper oximeter while visible, or omit options to revoke its configuration. */
export function setJumperOximeter(options?: JumperOximeterConfiguration): Promise<Status>;
export function syncJumperOximeterCredential(token: string): Promise<Status>;
/** iOS only. Test replacement once with the current session and configured steps.
 * delaySeconds counts from background entry. Zero or omitted runs at connection readiness.
 * iOS suspension can postpone the timer. A pending test can survive a background BLE relaunch. */
export function armUrionStepsTest(session: Session, delaySeconds?: number): Promise<Status>;
/** iOS only. Disconnect and release the shared manager before accessory setup.
 * Host must hold its BLE lease and call finishAccessorySetup() after success or cancellation. */
export function prepareAccessorySetup(): Promise<Status>;
/** iOS only. Recreate the shared manager after the picker ends; waits for Bluetooth state. */
export function finishAccessorySetup(): Promise<Status>;
/** Optional foreground POST check for the default incident envelope.
 * Rejects without sending if reporting.body is configured. Does not start BLE. */
export function preflight(): Promise<{ statusCode: number }>;

declare global {
    interface Window { bluetoothleBackground: typeof import('./index'); }
}
