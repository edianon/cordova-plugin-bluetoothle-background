#import "BLEBackgroundPlugin.h"
#import "BLEBackgroundGlucose.h"
#import "BLEBackgroundTemperature.h"
#import "BLEBackgroundOximeter.h"
#import "BLEBackgroundBPHistory.h"
#import "BLEBackgroundPOHistory.h"
#import "BLEBackgroundSteps.h"
#import "BLEBackgroundProtocol.h"
#import "BLEBackgroundReporting.h"
#import "BLEBackgroundStore.h"
#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>
#import <os/log.h>
#import <math.h>

typedef NS_ENUM(NSUInteger, BLEBPIdentityStage) {
    BLEBPIdentityIdle,
    BLEBPIdentityService,
    BLEBPIdentityCharacteristic,
    BLEBPIdentityRead
};

typedef NS_OPTIONS(NSUInteger, BLEHistoryKind) {
    BLEHistoryNone = 0,
    BLEHistoryBP = 1 << 0,
    BLEHistoryPO = 1 << 1,
    BLEHistorySteps = 1 << 2,
    BLEHistoryHeartRate = 1 << 3
};

@interface BLEBackgroundJumper : NSObject
@property(nonatomic) BOOL oximeter;
@property(nonatomic) BLEBackgroundStore *store;
@property(nonatomic) NSDictionary *options;
@property(nonatomic) NSUUID *identifier;
@property(nonatomic, copy) NSString *serial;
@property(nonatomic) CBPeripheral *peripheral;
@property(nonatomic) CBCharacteristic *measurement;
@property(nonatomic) BOOL connected;
@property(nonatomic) BOOL discovering;
@property(nonatomic) NSUInteger servicesPending;
@property(nonatomic) BOOL subscribing;
@property(nonatomic) NSUInteger connectionRevision;
@property(nonatomic) NSMutableSet<NSURLSessionTask *> *requests;
@end
@implementation BLEBackgroundJumper
@end

@interface BLEBackgroundPlugin () <NSURLSessionTaskDelegate>
@property(nonatomic) BOOL bgInitialized;
@property(nonatomic) BLEBackgroundStore *bgStore;
@property(nonatomic) BLEBackgroundStore *bgGlucoseStore;
@property(nonatomic) NSDictionary *bgGlucoseOptions;
@property(nonatomic) NSUUID *bgGlucoseID;
@property(nonatomic) CBPeripheral *bgGlucosePeripheral;
@property(nonatomic) CBCharacteristic *bgGlucoseMeasurement;
@property(nonatomic) CBCharacteristic *bgGlucoseIdentity;
@property(nonatomic) CBCharacteristic *bgGlucoseClock;
@property(nonatomic) NSString *bgGlucoseSerial;
@property(nonatomic) BOOL bgGlucoseConnected;
@property(nonatomic) BOOL bgGlucoseDiscovering;
@property(nonatomic) BOOL bgGlucoseClockDiscovered;
@property(nonatomic) BOOL bgGlucoseClockAttempted;
@property(nonatomic) BOOL bgGlucoseClockPending;
@property(nonatomic) NSUInteger bgGlucoseConnectionRevision;
@property(nonatomic) BOOL bgGlucoseReadingSerial;
@property(nonatomic) BOOL bgGlucoseSubscribing;
@property(nonatomic) NSMutableArray<NSData *> *bgGlucosePending;
@property(nonatomic) NSMutableSet<NSURLSessionTask *> *bgGlucoseRequests;
@property(nonatomic) BLEBackgroundJumper *bgThermometer;
@property(nonatomic) BLEBackgroundJumper *bgOximeter;
@property(nonatomic) BOOL bgJumperScanning;
@property(nonatomic) NSDictionary *bgOximeterCandidate;
@property(nonatomic, copy) dispatch_block_t bgOximeterQuietCheck;
@property(nonatomic) BOOL bgOximeterStreamStarted;
@property(nonatomic) UIBackgroundTaskIdentifier bgOximeterTask;
@property(nonatomic) NSUInteger bgOximeterTaskRevision;
@property(nonatomic) BOOL bgWatchFailed;
@property(nonatomic) NSMutableDictionary *bgSaved;
@property(nonatomic) BOOL bgRestored;
@property(nonatomic) NSMutableSet<CBPeripheral *> *bgRestoredToCancel;
@property(nonatomic) BOOL bgRestoredScanToStop;
@property(nonatomic) BOOL bgForegroundScanObserved;
@property(nonatomic) NSUInteger bgDiscoveryStage;
@property(nonatomic) BOOL bgSubscriptionPending;
@property(nonatomic) BOOL bgAccessorySetup;
@property(nonatomic) BOOL bgManagerInitializedInProcess;
@property(nonatomic) NSUInteger bgManagerStateRevision;
@property(nonatomic) NSMutableArray<NSString *> *bgManagerCallbacks;
@property(nonatomic) CDVInvokedUrlCommand *bgInitializeCommand;
@property(nonatomic) BOOL bgLaunchHandled;
@property(nonatomic) BOOL bgRecoveringAtLaunch;
@property(nonatomic) BOOL bgArmed;
@property(nonatomic) BOOL bgRunning;
@property(nonatomic) BOOL bgOwnsBluetooth;
@property(nonatomic) NSUUID *bgDeviceID;
@property(nonatomic) CBPeripheral *bgPeripheral;
@property(nonatomic) CBCharacteristic *bgNotifyCharacteristic;
@property(nonatomic) CBCharacteristic *bgWriteCharacteristic;
@property(nonatomic) NSMutableSet<NSUUID *> *bgDisconnecting;
@property(nonatomic) NSMutableArray<NSString *> *bgStopCallbacks;
@property(nonatomic) NSMutableArray<NSDictionary *> *bgEvents;
@property(nonatomic) BLEBackgroundProtocol *bgProtocol;
@property(nonatomic, copy) void (^bgWriteCompletion)(NSError *);
@property(nonatomic) NSUInteger bgWriteGeneration;
@property(nonatomic) NSUInteger bgConnectionFailures;
@property(nonatomic) NSURLSession *bgSession;
@property(nonatomic) NSMutableSet<NSURLSessionTask *> *bgRequests;
@property(nonatomic) NSURLSessionTask *bgStepRequest;
// A foreground opt-in is saved only after the app enters the background.
@property(nonatomic) BLEBackgroundStore *bgStepsTestStore;
@property(nonatomic) BOOL bgStepsTestArmed;
@property(nonatomic) BOOL bgStepsTestRunning;
@property(nonatomic) BOOL bgStepsTestSaved;
@property(nonatomic) NSUInteger bgStepsTestDelaySeconds;
@property(nonatomic) BOOL bgStepsTestDelayElapsed;
@property(nonatomic) NSUInteger bgStepsTestGeneration;
@property(nonatomic) NSString *bgStepsTestTrigger;
@property(nonatomic) NSTimeInterval bgStepsTestExpiresAt;
@property(nonatomic) NSArray<NSString *> *bgStepsTestBaselineIDs;
@property(nonatomic) UIBackgroundTaskIdentifier bgBackgroundTask;
@property(nonatomic) BLEBackgroundStore *bgHistoryStore;
@property(nonatomic) BLEBackgroundStore *bgPOHistoryStore;
@property(nonatomic) BLEBackgroundStore *bgHeartRateHistoryStore;
@property(nonatomic) NSMutableDictionary *bgAutomaticHistoryAccounts;
@property(nonatomic) NSDate *bgPendingHeartRateDate;
@property(nonatomic) NSDate *bgHeartRateDate;
@property(nonatomic) id<BLEBackgroundHistoryReader> bgHistory;
@property(nonatomic) BLEHistoryKind bgHistoryKind;
@property(nonatomic) BLEBPIdentityStage bgHistoryIdentityStage;
@property(nonatomic) CBCharacteristic *bgHistoryIdentityCharacteristic;
@property(nonatomic) NSString *bgHistorySerial;
@property(nonatomic) BOOL bgWaitingForAdvertisementSerial;
@property(nonatomic) NSCache<NSUUID *, NSString *> *bgObservedWatchSerials;
@property(nonatomic) NSMutableDictionary *bgHistoryCursors;
@property(nonatomic) NSUInteger bgHistoryRevision;
@property(nonatomic) NSUInteger bgHistoryPage;
@property(nonatomic) BOOL bgHistoryStarted;
@property(nonatomic) BLEHistoryKind bgHistoryBlocked;
@property(nonatomic) BLEHistoryKind bgHistoryPending;
@property(nonatomic) BLEHistoryKind bgWatchNotificationPending;
@property(nonatomic) BOOL bgHistoryRequestedByWatch;
@property(nonatomic) BOOL bgHistoryWritePending;
@property(nonatomic) BOOL bgHistoryAcceptingPackets;
@end

static NSString *const BGRestoreIdentifier = @"cordova.bluetoothle-background.central.v1";
static NSString *const BGJumperService = @"FFF0";
static NSString *const BGJumperMeasurement = @"FFF3";
static NSString *const BGJumperLegacyService = @"CDEACB80-5235-4C07-8846-93A37EE6B86D";
static NSString *const BGJumperLegacyMeasurement = @"CDEACB81-5235-4C07-8846-93A37EE6B86D";
static NSString *const BGManufacturerSerialSource = @"manufacturerData";
static BOOL BGUsesManufacturerSerial(NSDictionary *options) {
    return [options[@"iosSerialSource"] isEqual:BGManufacturerSerialSource] ||
        [[NSBundle.mainBundle objectForInfoDictionaryKey:@"BLEBackgroundUrionSerialFromManufacturerData"] isEqual:@YES];
}

static BOOL BGValidAdvertisedSerial(id value) {
    if (![value isKindOfClass:NSString.class]) return NO;
    NSString *serial = value;
    if (serial.length != 15 || ![serial hasPrefix:@"bpw"]) return NO;
    NSString *mac = [serial substringFromIndex:3];
    NSCharacterSet *hexadecimal = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
    return [mac rangeOfCharacterFromSet:hexadecimal.invertedSet].location == NSNotFound &&
        ![mac isEqual:@"000000000000"] && ![mac isEqual:@"ffffffffffff"];
}

static BOOL BGStateRestorationEnabled(void) {
    NSNumber *enabled = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BLEBackgroundStateRestorationEnabled"];
    return ![enabled isKindOfClass:NSNumber.class] || enabled.boolValue;
}
static BLEBackgroundPlugin *BGSharedPlugin;

static BOOL BGValidNotificationMessage(id message) {
    if (![message isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *field in @[@"title", @"body"]) {
        id value = message[field];
        if (![value isKindOfClass:NSString.class] || ![value length]) return NO;
    }
    return YES;
}

static BOOL BGValidUploadNotifications(id messages) {
    if (![messages isKindOfClass:NSDictionary.class]) return NO;
    for (NSString *key in @[@"bloodPressure", @"bloodOxygen", @"steps", @"heartRate"]) {
        if (messages[key] && !BGValidNotificationMessage(messages[key])) return NO;
    }
    return YES;
}

static BOOL BGValidMutedUploads(id values) {
    if (![values isKindOfClass:NSArray.class]) return NO;
    NSArray *keys = @[@"bloodPressure", @"bloodOxygen", @"steps", @"heartRate"];
    for (id value in values) if (![keys containsObject:value]) return NO;
    return YES;
}

static BOOL BGValidHeartRateOptions(id options) {
    if (![options isKindOfClass:NSDictionary.class]) return NO;
    id hourly = options[@"atStartOfHourOnly"];
    id lastMinute = options[@"hourlyWindowLastMinute"];
    if (lastMinute) {
        if (![lastMinute isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)lastMinute) == CFBooleanGetTypeID()) return NO;
        double minute = [lastMinute doubleValue];
        if (!isfinite(minute) || minute < 0 || minute > 59 || floor(minute) != minute) return NO;
    }
    return (!hourly || CFGetTypeID((__bridge CFTypeRef)hourly) == CFBooleanGetTypeID()) &&
        BLEWatchHistoryValidEndpoint(options[@"url"], options[@"headers"]);
}

static BOOL BGHeartRateDuplicate(NSData *data, NSInteger status) {
    if (status != 409 || !data.length || data.length > 65536) return NO;
    id response = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![response isKindOfClass:NSDictionary.class]) return NO;
    id message = response[@"message"];
    return [message isKindOfClass:NSString.class] &&
        [message rangeOfString:@"duplicate" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

@implementation BLEBackgroundPlugin
+ (instancetype)sharedPlugin {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        BGSharedPlugin = [[self alloc] init];
        [BGSharedPlugin pluginInitialize];
    });
    return BGSharedPlugin;
}

// The launch entry point and the Cordova registration must bind the SAME object.
// Otherwise two managers can claim the same restoration identifier and peripheral.
- (instancetype)initWithWebViewEngine:(WKWebView *)webView {
    BLEBackgroundPlugin *plugin = [BLEBackgroundPlugin sharedPlugin];
    plugin.webViewEngine = webView;
    return plugin;
}

+ (void)restoreAtLaunch:(NSDictionary *)launchOptions {
    if (!BGStateRestorationEnabled()) return;
    NSArray *identifiers = launchOptions[UIApplicationLaunchOptionsBluetoothCentralsKey];
    BLEBackgroundPlugin *plugin = [self sharedPlugin];
    if (plugin.bgLaunchHandled) return;
    plugin.bgLaunchHandled = YES;
    BOOL legacyHint = [identifiers containsObject:BGRestoreIdentifier];
    BOOL recover = plugin.bgArmed && plugin.bgProtocol &&
        [BLEBackgroundStore canRestore:plugin.bgSaved now:NSDate.date.timeIntervalSince1970];
    BOOL recoverGlucose = [plugin bgGlucoseValid];
    BOOL recoverThermometer = [plugin bgJumperValid:plugin.bgThermometer];
    BOOL recoverOximeter = [plugin bgJumperValid:plugin.bgOximeter];
    BOOL recoverReading = recoverGlucose || recoverThermometer || recoverOximeter;
    [plugin bgRecord:@"native_startup" details:@{@"legacyBluetoothHint":@(legacyHint),
        @"recoveryEnabled":@(recover), @"glucoseRecoveryEnabled":@(recoverGlucose),
        @"thermometerRecoveryEnabled":@(recoverThermometer), @"oximeterRecoveryEnabled":@(recoverOximeter),
        @"processId":@(NSProcessInfo.processInfo.processIdentifier)}];
    // Scene-based apps receive nil launch options. Recreate the SAME central
    // from valid saved intent on every launch, before any WebView is required.
    // Disarmed/pending accessory migration must not initialize a global manager.
    if (plugin.bgAccessorySetup || (!recover && !recoverReading && !legacyHint)) return;
    plugin.bgRecoveringAtLaunch = (recover || recoverReading) &&
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    if (plugin.bgRecoveringAtLaunch) {
        plugin.bgOwnsBluetooth = YES;
        plugin.bgRunning = YES;
    }
    if (recover) [plugin bgRestoreStepsTest];
    // A legacy hint also permits cancelling orphan restored work when disarmed.
    [plugin bgCreateManager];
    [plugin bgRecord:@"recovery_manager_initialized" details:@{@"recoveryEnabled":@(recover)}];
}

- (void)bgCreateManager {
    if (centralManager) return;
    self.bgManagerInitializedInProcess = YES;
    connections = [NSMutableDictionary dictionary];
    NSMutableDictionary *options = [@{CBCentralManagerOptionShowPowerAlertKey:@NO} mutableCopy];
    if (BGStateRestorationEnabled()) options[CBCentralManagerOptionRestoreIdentifierKey] = BGRestoreIdentifier;
    centralManager = [[CBCentralManager alloc] initWithDelegate:self queue:nil options:options];
}

- (void)pluginInitialize {
    if (self.bgInitialized) return;
    self.bgInitialized = YES;
    [super pluginInitialize];
    self.bgStore = [BLEBackgroundStore new];
    self.bgGlucoseStore = [[BLEBackgroundStore alloc] initWithRecord:@"empecs-glucose-v1"];
    [self bgPrepareJumpers];
    self.bgGlucosePending = [NSMutableArray array];
    self.bgGlucoseRequests = [NSMutableSet set];
    if (BGStateRestorationEnabled()) {
        NSDictionary *glucose = [self.bgGlucoseStore load:nil][@"configuration"];
        if ([self bgValidReadingOptions:glucose]) [self bgInstallGlucoseOptions:glucose];
        for (BLEBackgroundJumper *jumper in [self bgJumpers]) [self bgRestoreJumper:jumper];
    }
    NSError *recoveryError;
    self.bgSaved = [[self.bgStore load:&recoveryError] mutableCopy] ?: [NSMutableDictionary dictionary];
    self.bgDisconnecting = [NSMutableSet set];
    self.bgRestoredToCancel = [NSMutableSet set];
    self.bgStopCallbacks = [NSMutableArray array];
    self.bgManagerCallbacks = [NSMutableArray array];
    self.bgBackgroundTask = UIBackgroundTaskInvalid;
    NSData *saved = [NSData dataWithContentsOfURL:[self bgLogURL]];
    NSArray *events = saved ? [NSJSONSerialization JSONObjectWithData:saved options:0 error:nil] : nil;
    self.bgEvents = [events isKindOfClass:NSArray.class] ? [events mutableCopy] : [NSMutableArray array];
    while (self.bgEvents.count > 1000) [self.bgEvents removeObjectAtIndex:0];
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    self.bgSession = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:nil];
    self.bgRequests = [NSMutableSet set];
    NSNotificationCenter *notifications = NSNotificationCenter.defaultCenter;
    [notifications addObserver:self selector:@selector(bgEnterBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [notifications addObserver:self selector:@selector(bgEnterForeground) name:UIApplicationWillEnterForegroundNotification object:nil];
    if (@available(iOS 13.0, *)) {
        [notifications addObserver:self selector:@selector(bgEnterBackground) name:UISceneDidEnterBackgroundNotification object:nil];
        [notifications addObserver:self selector:@selector(bgEnterForeground) name:UISceneWillEnterForegroundNotification object:nil];
    }
    // Keep the account-scoped data for foreground configuration, but only
    // restoration-enabled hosts can arm monitoring before their UI starts.
    if (BGStateRestorationEnabled() && [BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970]) {
        NSError *error;
        if ([self bgInstallConfiguration:self.bgSaved[@"configuration"] error:&error]) self.bgArmed = YES;
        else { self.bgSaved[@"armed"] = @NO; [self.bgStore invalidate:nil]; }
    }
    if (recoveryError) [self bgRecord:@"recovery_unavailable" details:@{}];
}

- (NSError *)bgError:(NSString *)message {
    return [NSError errorWithDomain:@"BluetoothLEBackground" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

- (NSURL *)bgLogURL {
    NSURL *directory = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    return [directory URLByAppendingPathComponent:@"bluetoothle-background-events.json"];
}

- (NSString *)bgAppState {
    switch (UIApplication.sharedApplication.applicationState) {
        case UIApplicationStateBackground: return @"background";
        case UIApplicationStateInactive: return @"inactive";
        default: return @"foreground";
    }
}

- (void)bgRecord:(NSString *)event details:(NSDictionary *)details {
    NSMutableDictionary *entry = [details mutableCopy];
    entry[@"event"] = event;
    entry[@"eventAt"] = [NSISO8601DateFormatter.new stringFromDate:NSDate.date];
    entry[@"eventAppState"] = [self bgAppState];
    if (self.bgDeviceID && !entry[@"deviceId"]) entry[@"deviceId"] = self.bgDeviceID.UUIDString;
    // Payload, metadata, device addresses and HTTP headers never go to public OS logs.
    os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT, "[BLEBackground] event=%{public}@ state=%{public}@", event, entry[@"eventAppState"]);
    if ([event isEqual:@"notification_repeated"]) return;
    [self.bgEvents addObject:entry];
    NSUInteger maximum = [self.bgProtocol.configuration[@"maxEvents"] ?: @100 unsignedIntegerValue];
    while (self.bgEvents.count > maximum) [self.bgEvents removeObjectAtIndex:0];
    NSError *error;
    NSData *json = [NSJSONSerialization dataWithJSONObject:self.bgEvents options:0 error:&error];
    if (json) [json writeToURL:[self bgLogURL] options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUntilFirstUserAuthentication error:&error];
    if (error) os_log_error(OS_LOG_DEFAULT, "[BLEBackground] Event persistence failed");
}

- (NSDictionary *)bgStatus {
    return @{@"available":@([self bgAvailable]), @"configured":@(self.bgProtocol != nil), @"armed":@(self.bgArmed),
        @"ownsBluetooth":@(self.bgOwnsBluetooth), @"monitoring":@(self.bgRunning && self.bgNotifyCharacteristic.isNotifying),
        @"restorationSupported":@(BGStateRestorationEnabled()), @"restored":@(self.bgRestored), @"deviceId":self.bgDeviceID.UUIDString ?: @"",
        @"managerInitializedInProcess":@(self.bgManagerInitializedInProcess),
        @"recoveryArmed":@(BGStateRestorationEnabled() && [BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970]),
        @"events":self.bgEvents};
}

- (BOOL)bgAvailable {
#if TARGET_OS_MACCATALYST || TARGET_OS_SIMULATOR
    return NO;
#else
    if (@available(iOS 14.0, *)) {
        if (NSProcessInfo.processInfo.isiOSAppOnMac) return NO;
    }
    return YES;
#endif
}

- (void)bgReply:(CDVInvokedUrlCommand *)command error:(NSString *)error {
    CDVPluginResult *result = error ? [CDVPluginResult resultWithStatus:CDVCommandStatus_ERROR messageAsString:error] :
        [CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsDictionary:[self bgStatus]];
    [self.commandDelegate sendPluginResult:result callbackId:command.callbackId];
}

- (void)backgroundConfigure:(CDVInvokedUrlCommand *)command {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.bgOwnsBluetooth) {
        [self bgReply:command error:@"Configure in the foreground after background ownership has ended."]; return;
    }
    NSError *error;
    if (![self bgInstallConfiguration:command.arguments.firstObject error:&error]) {
        [self bgReply:command error:error.localizedDescription]; return;
    }
    [self bgCancelStepsTestArm];
    self.bgArmed = NO;
    self.bgSaved[@"armed"] = @NO;
    self.bgSaved[@"configuration"] = self.bgProtocol.configuration;
    if (![self.bgSaved[@"urionBPHistory"][@"deviceId"] isEqual:self.bgDeviceID.UUIDString]) {
        [self.bgSaved removeObjectForKey:@"urionBPHistory"];
    }
    if (!self.bgProtocol.configuration[@"restoration"]) [self.bgStore invalidate:nil];
    if (self.bgProtocol.configuration[@"restoration"] && ![self.bgStore save:self.bgSaved error:&error]) {
        self.bgProtocol = nil;
        [self bgReply:command error:error.localizedDescription ?: @"Could not save recovery configuration."]; return;
    }
    [self bgRecord:@"configured" details:@{}];
    [self bgReply:command error:nil];
}

- (BOOL)bgInstallConfiguration:(NSDictionary *)configuration error:(NSError **)error {
    BLEBackgroundProtocol *engine = [[BLEBackgroundProtocol alloc] initWithConfiguration:configuration error:error];
    if (!engine) return NO;
    NSDictionary *scope = configuration[@"restoration"];
    if (scope && (![scope isKindOfClass:NSDictionary.class] ||
        ![scope[@"accountId"] isEqual:self.bgSaved[@"session"][@"accountId"]] ||
        ![scope[@"expiresAt"] isKindOfClass:NSNumber.class] ||
        [scope[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970 ||
        [scope[@"expiresAt"] doubleValue] > [self.bgSaved[@"session"][@"expiresAt"] doubleValue])) {
        if (error) *error = [self bgError:@"Recovery requires a matching signed-in session with an unexpired credential."];
        return NO;
    }
    NSDictionary *previous = self.bgProtocol.configuration ?: self.bgSaved[@"configuration"];
    BOOL sameProtocol = self.bgSaved[@"configuration"] && [previous[@"deviceId"] isEqual:configuration[@"deviceId"]] &&
        [previous[@"rules"] isEqual:configuration[@"rules"]] &&
        [previous[@"serviceUuid"] isEqual:configuration[@"serviceUuid"]] &&
        [previous[@"notifyCharacteristicUuid"] isEqual:configuration[@"notifyCharacteristicUuid"]] &&
        [previous[@"writeCharacteristicUuid"] isEqual:configuration[@"writeCharacteristicUuid"]] &&
        [previous[@"packetLength"] isEqual:configuration[@"packetLength"]] &&
        [previous[@"checksum"] isEqual:configuration[@"checksum"]] &&
        [previous[@"restoration"][@"accountId"] isEqual:scope[@"accountId"]];
    NSDictionary *incidents = sameProtocol ? (self.bgProtocol ? [self.bgProtocol incidentSnapshot] : self.bgSaved[@"incidents"]) : nil;
    if (incidents && ![engine restoreIncidents:incidents afterRelaunch:self.bgProtocol == nil]) {
        if (error) *error = [self bgError:@"Recovery incident ledger is invalid. Disable SOS and configure again."]; return NO;
    }
    self.bgProtocol = engine;
    self.bgDeviceID = [[NSUUID alloc] initWithUUIDString:engine.configuration[@"deviceId"]];
    self.bgSaved[@"incidents"] = [engine incidentSnapshot];
    NSDictionary *reporting = engine.configuration[@"reporting"];
    __weak typeof(self) weakSelf = self;
    __weak BLEBackgroundProtocol *installedEngine = engine;
    engine.recordEvent = ^(NSString *event, NSDictionary *details) { [weakSelf bgRecord:event details:details]; };
    engine.writePacket = ^(NSData *packet, NSUInteger timeoutMs, void (^completion)(NSError *)) {
        [weakSelf bgWrite:packet timeoutMs:timeoutMs completion:completion];
    };
    engine.receiveValidatedPacket = ^(NSData *packet) { [weakSelf bgReceiveHistoryPacket:packet]; };
    engine.receivePacket = ^(NSData *packet) { [weakSelf bgObserveWatchNotification:packet]; };
    engine.deliverIncident = ^(NSDictionary *incident, void (^completion)(NSError *)) {
        [weakSelf bgPost:incident reporting:reporting completion:^(NSError *error, NSInteger status) {
            completion(error);
            BLEBackgroundPlugin *plugin = weakSelf;
            if (installedEngine && plugin.bgProtocol == installedEngine &&
                plugin.bgRunning && plugin.bgOwnsBluetooth && [plugin bgCanPostBackgroundNotification]) {
                NSDictionary *notifications = [plugin bgSessionNotifications];
                NSDictionary *message = nil;
                if (status == 503) message = notifications[@"incidentDeliveryUnavailable"];
                else if (!error && status >= 200 && status < 300) message = notifications[@"incidentDelivery"];
                if (message) [plugin bgPostLocalNotification:message
                    identifier:[@"BluetoothLEBackground.incident." stringByAppendingString:incident[@"incidentId"]]];
            }
        }];
    };
    if (scope) engine.persistIncidents = ^BOOL(NSDictionary *snapshot) {
        BLEBackgroundPlugin *plugin = weakSelf;
        if (!plugin || ![plugin bgRecoveryValid]) return NO;
        plugin.bgSaved[@"incidents"] = snapshot;
        return [plugin.bgStore save:plugin.bgSaved error:nil];
    };
    return YES;
}

- (BOOL)bgRecoveryValid {
    return !self.bgProtocol.configuration[@"restoration"] ||
        [BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970];
}

// Provision history without replacing or re-arming the SOS engine.
- (void)backgroundSetUrionBPHistory:(CDVInvokedUrlCommand *)command {
    NSDictionary *options = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    NSDictionary *session = options[@"session"];
    NSString *device = options[@"deviceId"];
    NSUUID *identifier = [device isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:device] : nil;
    id poReadingType = options[@"poReadingType"];
    id diagnostics = options[@"diagnosticWatchNotifications"];
    id serialSource = options[@"iosSerialSource"];
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.bgOwnsBluetooth ||
        !self.bgArmed || ![BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970] ||
        ![identifier isEqual:self.bgDeviceID] ||
        ![session isKindOfClass:NSDictionary.class] || ![session isEqual:self.bgSaved[@"session"]] ||
        ![BLEBackgroundBPHistory validUploadOptions:options] || ![BLEBackgroundReporting validSerialPrefix:options] ||
        (poReadingType && (![poReadingType isKindOfClass:NSString.class] || ![poReadingType length] ||
            [poReadingType isEqual:options[@"readingType"]])) ||
        (options[@"steps"] && ![BLEBackgroundSteps validOptions:options]) ||
        (options[@"heartRate"] && !BGValidHeartRateOptions(options[@"heartRate"])) ||
        (options[@"uploadNotifications"] && !BGValidUploadNotifications(options[@"uploadNotifications"])) ||
        (diagnostics && CFGetTypeID((__bridge CFTypeRef)diagnostics) != CFBooleanGetTypeID()) ||
        (serialSource && ![serialSource isEqual:BGManufacturerSerialSource]) ||
        ![self.bgProtocol.configuration[@"packetLength"] isEqual:@16] ||
        ![self.bgProtocol.configuration[@"checksum"] isEqual:@"sum8"]) {
        [self bgReply:command error:@"BP history needs a matching armed iOS watch and upload configuration."];
        return;
    }
    NSMutableDictionary *value = [@{@"deviceId":identifier.UUIDString, @"session":session, @"url":options[@"url"],
        @"headers":options[@"headers"], @"device":options[@"device"], @"readingType":options[@"readingType"], @"source":options[@"source"]} mutableCopy];
    value[@"poReadingType"] = poReadingType;
    value[@"serialPrefix"] = options[@"serialPrefix"];
    value[@"steps"] = options[@"steps"];
    value[@"heartRate"] = options[@"heartRate"];
    value[@"uploadNotifications"] = options[@"uploadNotifications"];
    value[@"diagnosticWatchNotifications"] = diagnostics;
    NSDictionary *previous = self.bgSaved[@"urionBPHistory"];
    if (BGUsesManufacturerSerial(options)) {
        value[@"iosSerialSource"] = BGManufacturerSerialSource;
        if ([previous[@"deviceId"] isEqual:identifier.UUIDString] &&
            [previous[@"session"][@"accountId"] isEqual:session[@"accountId"]] &&
            BGValidAdvertisedSerial(previous[@"advertisedSerial"])) {
            value[@"advertisedSerial"] = previous[@"advertisedSerial"];
        } else {
            value[@"advertisedSerial"] = [self.bgObservedWatchSerials objectForKey:identifier];
        }
    }
    if ([value isEqual:self.bgSaved[@"urionBPHistory"]]) { [self bgReply:command error:nil]; return; }
    NSMutableDictionary *updated = [self.bgSaved mutableCopy];
    updated[@"urionBPHistory"] = value;
    NSError *error;
    if (![self.bgStore save:updated error:&error]) {
        [self bgReply:command error:error.localizedDescription ?: @"Could not save BP upload configuration."];
        return;
    }
    self.bgSaved = updated;
    if (value[@"advertisedSerial"] && ![value[@"advertisedSerial"] isEqual:previous[@"advertisedSerial"]]) {
        [self.bgObservedWatchSerials removeObjectForKey:identifier];
        [self bgRecord:@"bp_history_serial_saved" details:@{}];
    }
    [self bgCancelStepsTestArm];
    [self bgReply:command error:nil];
}

- (void)backgroundArmUrionStepsTest:(CDVInvokedUrlCommand *)command {
    NSMutableDictionary *session = [[command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class] mutableCopy];
    NSNumber *delay = session[@"delaySeconds"] ?: @0;
    [session removeObjectForKey:@"delaySeconds"];
    if (![delay isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)delay) == CFBooleanGetTypeID() ||
        !isfinite(delay.doubleValue) || delay.doubleValue < 0 || delay.doubleValue > INT_MAX || floor(delay.doubleValue) != delay.doubleValue) {
        [self bgReply:command error:@"Specify a nonnegative whole-number delay in seconds."];
        return;
    }
    NSDictionary *options = self.bgSaved[@"urionBPHistory"];
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.bgOwnsBluetooth ||
        !self.bgArmed || ![BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970] ||
        ![session isEqual:self.bgSaved[@"session"]] || ![session isEqual:options[@"session"]] ||
        ![options[@"deviceId"] isEqual:self.bgDeviceID.UUIDString] || ![BLEBackgroundSteps validOptions:options]) {
        [self bgReply:command error:@"Prepare background step uploads for the signed-in watch before arming the test."];
        return;
    }
    self.bgStepsTestArmed = YES;
    self.bgStepsTestGeneration++;
    self.bgStepsTestDelaySeconds = delay.unsignedIntegerValue;
    self.bgStepsTestDelayElapsed = self.bgStepsTestDelaySeconds == 0;
    self.bgStepsTestExpiresAt = 0;
    self.bgStepsTestTrigger = self.bgStepsTestDelayElapsed ? @"background_connection_ready_test" : @"background_delay_test";
    [self bgRecord:@"steps_test_armed" details:@{@"trigger":self.bgStepsTestTrigger, @"delaySeconds":delay}];
    [self bgReply:command error:nil];
}

- (void)backgroundSetSession:(CDVInvokedUrlCommand *)command {
    NSDictionary *session = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    NSString *account = session[@"accountId"];
    BOOL valid = [account isKindOfClass:NSString.class] && account.length &&
        [session[@"expiresAt"] isKindOfClass:NSNumber.class] &&
        isfinite([session[@"expiresAt"] doubleValue]) && [session[@"expiresAt"] doubleValue] > NSDate.date.timeIntervalSince1970;
    BOOL sameAccount = valid && [account isEqual:self.bgSaved[@"session"][@"accountId"]];
    id notifications = session[@"localNotifications"];
    if (valid && notifications) {
        if (![notifications isKindOfClass:NSDictionary.class]) {
            [self bgReply:command error:@"Local notifications must be an object."]; return;
        }
        id diagnostic = notifications[@"diagnosticUrionFrames"];
        id stepDiagnostics = notifications[@"stepDiagnostics"];
        id mutedUploads = notifications[@"mutedUploads"];
        id message = notifications[@"incidentDelivery"];
        id unavailableMessage = notifications[@"incidentDeliveryUnavailable"];
        if ((diagnostic && CFGetTypeID((__bridge CFTypeRef)diagnostic) != CFBooleanGetTypeID()) ||
            (stepDiagnostics && CFGetTypeID((__bridge CFTypeRef)stepDiagnostics) != CFBooleanGetTypeID()) ||
            (mutedUploads && !BGValidMutedUploads(mutedUploads)) ||
            (message && !BGValidNotificationMessage(message)) ||
            (unavailableMessage && !BGValidNotificationMessage(unavailableMessage))) {
            [self bgReply:command error:@"Invalid local notification options."]; return;
        }
    }
    NSError *error;
    if (!sameAccount) {
        self.bgArmed = NO;
        [self.bgObservedWatchSerials removeAllObjects];
        for (NSURLSessionTask *task in self.bgRequests.copy) [task cancel];
        [self.bgStore invalidate:&error];
        self.bgSaved = [NSMutableDictionary dictionary];
        [self bgFailWatchConnection];
        self.bgProtocol = nil;
    }
    if (valid) {
        if (![self.bgSaved[@"session"][@"expiresAt"] isEqual:session[@"expiresAt"]]) [self bgCancelStepsTestArm];
        self.bgSaved[@"session"] = @{@"accountId":account, @"expiresAt":session[@"expiresAt"]};
        if (notifications) self.bgSaved[@"localNotifications"] = notifications;
        if (self.bgArmed && self.bgProtocol.configuration[@"restoration"] &&
            ![BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970]) {
            self.bgArmed = NO;
            self.bgSaved[@"armed"] = @NO;
            [self bgFailWatchConnection];
        }
        if (!error) [self.bgStore save:self.bgSaved error:&error];
    }
    [self bgReply:command error:error.localizedDescription];
}

- (void)backgroundStart:(CDVInvokedUrlCommand *)command {
    if (![self bgAvailable]) { [self bgReply:command error:@"Background monitoring requires a physical iOS device; iOS apps on Mac, Catalyst and Simulator are unsupported."]; return; }
    if (!self.bgProtocol) { [self bgReply:command error:@"Configure notification handling first."]; return; }
    if (!centralManager || centralManager.state != CBManagerStatePoweredOn) {
        [self bgReply:command error:@"Initialize and enable Bluetooth through cordova-plugin-bluetoothle first."]; return;
    }
    if (self.bgProtocol.configuration[@"restoration"]) {
        self.bgSaved[@"armed"] = @YES;
        NSError *error;
        if (![BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970] || ![self.bgStore save:self.bgSaved error:&error]) {
            self.bgSaved[@"armed"] = @NO;
            [self bgReply:command error:error.localizedDescription ?: @"Recovery session expired."]; return;
        }
    }
    self.bgArmed = YES;
    [self bgRecord:@"armed" details:@{}];
    [self bgEnterBackground];
    [self bgReply:command error:nil];
}

- (void)backgroundGetStatus:(CDVInvokedUrlCommand *)command { [self bgReply:command error:nil]; }

- (void)backgroundClearEvents:(CDVInvokedUrlCommand *)command {
    [self.bgEvents removeAllObjects];
    [self bgRecord:@"events_cleared" details:@{}];
    [self bgReply:command error:nil];
}

- (void)backgroundPreflight:(CDVInvokedUrlCommand *)command {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !self.bgProtocol.configuration[@"reporting"]) {
        [self bgReply:command error:@"Configure reporting and run preflight in the foreground."]; return;
    }
    [self bgPost:@{@"event":@"preflight"} reporting:self.bgProtocol.configuration[@"reporting"] completion:^(NSError *error, NSInteger status) {
        CDVPluginResult *result = error ? [CDVPluginResult resultWithStatus:CDVCommandStatus_ERROR messageAsString:error.localizedDescription] :
            [CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsDictionary:@{@"statusCode":@(status)}];
        [self.commandDelegate sendPluginResult:result callbackId:command.callbackId];
    }];
}

- (void)backgroundStop:(CDVInvokedUrlCommand *)command {
    NSDictionary *options = command.arguments.firstObject;
    // A cold background launch can construct the WebView while native recovery
    // is already receiving. Its stale startup/resume JS must not suspend SOS.
    // Explicit disable/logout may still disarm from any application state.
    if (![options[@"disarm"] boolValue] && self.bgRunning &&
        (self.bgArmed || [self bgHasLiveReading]) &&
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self bgReply:command error:@"Wait for the foreground before suspending the native background monitor."]; return;
    }
    [self bgCancelStepsTestArm];
    if ([options[@"disarm"] boolValue]) {
        self.bgArmed = NO;
        [self.bgObservedWatchSerials removeAllObjects];
        for (NSURLSessionTask *task in self.bgRequests.copy) [task cancel];
        self.bgSaved[@"armed"] = @NO;
        NSError *error;
        if (![self.bgStore invalidate:&error]) [self bgRecord:@"recovery_clear_failed" details:@{}];
        // Retain the session in memory for a deliberate new configuration, but
        // discard credentials/configuration from durable recovery on disable.
        [self.bgSaved removeObjectForKey:@"configuration"];
        [self.bgSaved removeObjectForKey:@"incidents"];
        [self.bgSaved removeObjectForKey:@"urionBPHistory"];
        [self.bgSaved removeObjectForKey:@"localNotifications"];
    }
    if (self.bgAccessorySetup && !centralManager && self.bgDisconnecting.count == 0) {
        [self backgroundFinishAccessorySetup:command]; return;
    }
    // Explicit teardown after a failed prepare cancels the setup reservation.
    self.bgAccessorySetup = NO;
    if (!self.bgOwnsBluetooth) { [self bgReply:command error:nil]; return; }
    [self bgWaitForStop:command];
}

- (void)bgWaitForStop:(CDVInvokedUrlCommand *)command {
    [self.bgStopCallbacks addObject:command.callbackId];
    [self bgEnterForeground];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (![self.bgStopCallbacks containsObject:command.callbackId]) return;
        // Reconcile an already-disconnected peripheral before timing out. Never
        // release an actually live native connection just to satisfy a JS timeout.
        [self bgEnterForeground];
        if (![self.bgStopCallbacks containsObject:command.callbackId]) return;
        [self.bgStopCallbacks removeObject:command.callbackId];
        [self bgReply:command error:@"Background teardown timed out; ownership is retained. Retry stop or inspect getStatus before restarting foreground BLE."];
    });
}

- (void)backgroundPrepareAccessorySetup:(CDVInvokedUrlCommand *)command {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        [self bgReply:command error:@"Accessory setup requires the foreground."]; return;
    }
    if (self.bgAccessorySetup || self.bgManagerCallbacks.count) {
        [self bgReply:command error:@"Accessory setup or Bluetooth restart is already in progress."]; return;
    }
    self.bgAccessorySetup = YES;
    self.bgOwnsBluetooth = YES;
    self.bgRunning = NO;
    if (centralManager.isScanning) [centralManager stopScan];
    for (NSDictionary *connection in connections.allValues) {
        CBPeripheral *peripheral = connection[@"peripheral"];
        if (peripheral && peripheral.state != CBPeripheralStateDisconnected) [self.bgDisconnecting addObject:peripheral.identifier];
    }
    for (NSDictionary *connection in connections.allValues) {
        CBPeripheral *peripheral = connection[@"peripheral"];
        if ([self.bgDisconnecting containsObject:peripheral.identifier]) [centralManager cancelPeripheralConnection:peripheral];
    }
    // The caller holds its foreground BLE lease until the system picker dismisses.
    [self bgWaitForStop:command];
}

- (void)backgroundFinishAccessorySetup:(CDVInvokedUrlCommand *)command {
    if (self.bgAccessorySetup && (centralManager || self.bgDisconnecting.count)) {
        [self bgReply:command error:@"Accessory setup teardown is incomplete. Use Disable before retrying."]; return;
    }
    if (!self.bgAccessorySetup && self.bgManagerCallbacks.count == 0) {
        [self bgReply:command error:nil]; return;
    }
    self.bgAccessorySetup = NO;
    [self.bgManagerCallbacks addObject:command.callbackId];
    [self bgCreateManager];
    [self bgReplyManagerReady];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (![self.bgManagerCallbacks containsObject:command.callbackId]) return;
        [self.bgManagerCallbacks removeObject:command.callbackId];
        [self bgReply:command error:@"Bluetooth restart timed out after accessory setup. Use Disable to recover before taking measurements."];
    });
}

- (void)bgReplyManagerReady {
    if (self.bgManagerCallbacks.count == 0 || centralManager.state == CBManagerStateUnknown || centralManager.state == CBManagerStateResetting) return;
    self.bgOwnsBluetooth = NO;
    NSString *error = centralManager.state == CBManagerStatePoweredOn ? nil : @"Bluetooth is unavailable after accessory setup. Turn Bluetooth on, then retry Enable.";
    for (NSString *callback in self.bgManagerCallbacks.copy) {
        CDVPluginResult *result = error ? [CDVPluginResult resultWithStatus:CDVCommandStatus_ERROR messageAsString:error] :
            [CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsDictionary:[self bgStatus]];
        [self.commandDelegate sendPluginResult:result callbackId:callback];
    }
    [self.bgManagerCallbacks removeAllObjects];
}

- (BOOL)bgValidReadingOptions:(NSDictionary *)options {
    if (![options isKindOfClass:NSDictionary.class] || ![BLEBackgroundReporting validSerialPrefix:options]) return NO;
    for (NSString *key in @[@"deviceId", @"patientId", @"url", @"device", @"readingType", @"source"]) {
        if (![options[key] isKindOfClass:NSString.class] || ![options[key] length]) return NO;
    }
    NSURL *url = [NSURL URLWithString:options[@"url"]];
    if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password ||
        ![[NSUUID alloc] initWithUUIDString:options[@"deviceId"]]) return NO;
    NSDictionary *session = options[@"session"], *headers = options[@"headers"];
    if (![session isKindOfClass:NSDictionary.class] || ![session[@"accountId"] isKindOfClass:NSString.class] ||
        ![session[@"accountId"] length] || ![session[@"expiresAt"] isKindOfClass:NSNumber.class] ||
        !isfinite([session[@"expiresAt"] doubleValue]) || [session[@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970 ||
        ![headers isKindOfClass:NSDictionary.class]) return NO;
    BOOL authenticated = NO;
    for (NSString *key in headers) {
        if (![headers[key] isKindOfClass:NSString.class] || [headers[key] rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return NO;
        if ([key.lowercaseString isEqual:@"x-auth-token"] && [headers[key] length]) authenticated = YES;
    }
    return authenticated;
}

- (BOOL)bgGlucoseValid {
    return self.bgGlucoseOptions && [self.bgGlucoseOptions[@"session"][@"expiresAt"] doubleValue] > NSDate.date.timeIntervalSince1970;
}

- (void)bgInstallGlucoseOptions:(NSDictionary *)options {
    self.bgGlucoseOptions = options;
    self.bgGlucoseID = [[NSUUID alloc] initWithUUIDString:options[@"deviceId"]];
    NSTimeInterval remaining = [options[@"session"][@"expiresAt"] doubleValue] - NSDate.date.timeIntervalSince1970;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(remaining, 86400) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.bgGlucoseOptions != options) return;
        if ([self bgGlucoseValid]) [self bgInstallGlucoseOptions:options];
        else [self bgClearGlucose];
    });
}

- (void)bgClearGlucose {
    BOOL configured = self.bgGlucoseOptions != nil;
    self.bgGlucoseOptions = nil;
    self.bgGlucoseID = nil;
    for (NSURLSessionTask *task in self.bgGlucoseRequests.copy) [task cancel];
    if (self.bgRunning && (!self.bgArmed || self.bgWatchFailed) && ![self bgHasLiveReading]) [self bgEnterForeground];
    else [self bgDisconnectGlucose];
    if (![self.bgGlucoseStore invalidate:nil]) [self bgRecord:@"glucose_recovery_clear_failed" details:@{}];
    else if (configured) [self bgRecord:@"glucose_configuration_cleared" details:@{}];
}

- (BOOL)bgReadingOptions:(NSDictionary *)options matchToken:(id)token {
    if (![token isKindOfClass:NSString.class] || ![token length]) return NO;
    NSDictionary *headers = options[@"headers"];
    for (NSString *key in headers) {
        if ([key.lowercaseString isEqual:@"x-auth-token"] && [token isEqual:headers[key]]) return YES;
    }
    return NO;
}

- (void)backgroundSyncEmpecsGlucoseCredential:(CDVInvokedUrlCommand *)command {
    NSDictionary *input = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    if (self.bgGlucoseOptions && ![self bgReadingOptions:self.bgGlucoseOptions matchToken:input[@"token"]]) [self bgClearGlucose];
    [self bgReply:command error:nil];
}

- (void)backgroundSetEmpecsGlucose:(CDVInvokedUrlCommand *)command {
    NSDictionary *options = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    if (!options.count) {
        [self bgClearGlucose]; [self bgReply:command error:nil]; return;
    }
    if (![self bgAvailable] || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        self.bgOwnsBluetooth || centralManager.state != CBManagerStatePoweredOn || ![self bgValidReadingOptions:options]) {
        [self bgReply:command error:@"Prepare EMPECS with valid credentials and Bluetooth ready in the foreground."]; return;
    }
    NSUUID *peripheralID = [[NSUUID alloc] initWithUUIDString:options[@"deviceId"]];
    if ([self.bgDeviceID isEqual:peripheralID] || [self bgJumperForIdentifier:peripheralID]) {
        [self bgReply:command error:@"This peripheral already has another background configuration."]; return;
    }
    if ([self.bgGlucoseOptions isEqual:options]) { [self bgReply:command error:nil]; return; }
    [self bgClearGlucose];
    NSError *error;
    if (BGStateRestorationEnabled() && ![self.bgGlucoseStore save:@{@"configuration":options} error:&error]) {
        [self bgReply:command error:error.localizedDescription ?: @"Could not save EMPECS background configuration."]; return;
    }
    [self bgInstallGlucoseOptions:options];
    [self bgRecord:@"glucose_armed" details:@{}];
    [self bgReply:command error:nil];
}

- (void)bgFailWatchConnection {
    if (![self bgHasLiveReading]) { [self bgEnterForeground]; return; }
    self.bgWatchFailed = YES;
    if (self.bgPeripheral) [centralManager cancelPeripheralConnection:self.bgPeripheral];
}

- (void)bgConnectGlucose {
    if (!self.bgRunning || ![self bgGlucoseValid] || self.bgDisconnecting.count || centralManager.state != CBManagerStatePoweredOn) return;
    if (!self.bgGlucosePeripheral) {
        self.bgGlucosePeripheral = [centralManager retrievePeripheralsWithIdentifiers:@[self.bgGlucoseID]].firstObject;
        if (!self.bgGlucosePeripheral) { [self bgRecord:@"glucose_device_not_cached" details:@{}]; return; }
        self.bgGlucosePeripheral.delegate = self;
    }
    if (self.bgGlucosePeripheral.state == CBPeripheralStateConnected) [self bgResumeGlucose:self.bgGlucosePeripheral];
    else if (self.bgGlucosePeripheral.state == CBPeripheralStateDisconnected) [centralManager connectPeripheral:self.bgGlucosePeripheral options:nil];
}

- (void)bgUpdateGlucoseConnection:(BOOL)connected {
    if (self.bgGlucoseConnected == connected) return;
    self.bgGlucoseConnected = connected;
    if (self.bgRunning) [self bgRecord:connected ? @"glucose_connected" : @"glucose_disconnected" details:@{}];
    if (!self.bgRunning || ![self bgGlucoseValid] || [self.bgGlucoseOptions[@"notifyConnection"] isEqual:@NO] ||
        ![self bgCanPostBackgroundNotification]) return;
    NSString *title = connected ? @"Glucose meter connected" : @"Glucose meter disconnected";
    NSString *body = connected ? @"EMPECS is connected over Bluetooth." : @"The EMPECS Bluetooth connection ended.";
    [self bgPostLocalNotification:@{@"title":title, @"body":body} identifier:NSUUID.UUID.UUIDString];
}

- (void)bgResetGlucoseConnection {
    [self bgUpdateGlucoseConnection:NO];
    self.bgGlucoseConnectionRevision++;
    self.bgGlucosePeripheral = nil;
    self.bgGlucoseMeasurement = nil;
    self.bgGlucoseIdentity = nil;
    self.bgGlucoseClock = nil;
    self.bgGlucoseSerial = nil;
    self.bgGlucoseDiscovering = NO;
    self.bgGlucoseClockDiscovered = NO;
    self.bgGlucoseClockAttempted = NO;
    self.bgGlucoseClockPending = NO;
    self.bgGlucoseReadingSerial = NO;
    self.bgGlucoseSubscribing = NO;
    [self.bgGlucosePending removeAllObjects];
}

- (void)bgDisconnectGlucose {
    CBPeripheral *peripheral = self.bgGlucosePeripheral;
    if (!peripheral) return;
    if (peripheral.state == CBPeripheralStateDisconnected) [self bgResetGlucoseConnection];
    else if (centralManager.state == CBManagerStatePoweredOn) [centralManager cancelPeripheralConnection:peripheral];
    else { [self.bgRestoredToCancel addObject:peripheral]; [self bgResetGlucoseConnection]; }
}

- (void)bgGlucoseDisconnected {
    [self bgResetGlucoseConnection];
    if (!self.bgRunning) { if (!self.bgPeripheral && !self.bgDisconnecting.count) [self bgFinishStop]; return; }
    if (![self bgGlucoseValid]) return;
    NSDictionary *options = self.bgGlucoseOptions;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.bgGlucoseOptions == options) [self bgConnectGlucose];
    });
}

- (void)bgBindGlucoseCharacteristics:(CBPeripheral *)peripheral {
    for (CBService *service in peripheral.services) for (CBCharacteristic *characteristic in service.characteristics) {
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"1808"]] && [characteristic.UUID isEqual:[CBUUID UUIDWithString:@"2A18"]])
            self.bgGlucoseMeasurement = characteristic;
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"180A"]] && [characteristic.UUID isEqual:[CBUUID UUIDWithString:@"2A25"]])
            self.bgGlucoseIdentity = characteristic;
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"1808"]] && [characteristic.UUID isEqual:[CBUUID UUIDWithString:@"2A08"]]) {
            self.bgGlucoseClock = characteristic;
            self.bgGlucoseClockDiscovered = YES;
        }
    }
}

- (void)bgResumeGlucose:(CBPeripheral *)peripheral {
    if (!self.bgRunning || ![self bgGlucoseValid]) { [self bgDisconnectGlucose]; return; }
    [self bgUpdateGlucoseConnection:YES];
    [self bgBindGlucoseCharacteristics:peripheral];
    if (!self.bgGlucoseMeasurement || !self.bgGlucoseIdentity || !self.bgGlucoseClockDiscovered) {
        if (!self.bgGlucoseDiscovering) {
            self.bgGlucoseDiscovering = YES;
            [peripheral discoverServices:@[[CBUUID UUIDWithString:@"1808"], [CBUUID UUIDWithString:@"180A"]]];
            NSUInteger revision = self.bgGlucoseConnectionRevision;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (self.bgRunning && self.bgGlucoseConnectionRevision == revision && (!self.bgGlucoseSerial || !self.bgGlucoseMeasurement.isNotifying))
                    [self bgDisconnectGlucose];
            });
        }
        return;
    }
    [self bgStartGlucoseSubscription];
}

- (void)bgDiscoverGlucoseCharacteristics:(CBPeripheral *)peripheral error:(NSError *)error {
    if (!self.bgRunning || ![self bgGlucoseValid]) return;
    CBService *measurement, *identity;
    for (CBService *service in peripheral.services) {
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"1808"]]) measurement = service;
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"180A"]]) identity = service;
    }
    if (error || !measurement || !identity) { [self bgDisconnectGlucose]; return; }
    if (!self.bgGlucoseMeasurement || !self.bgGlucoseClockDiscovered) {
        [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A18"], [CBUUID UUIDWithString:@"2A08"]] forService:measurement];
    }
    if (!self.bgGlucoseIdentity) [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A25"]] forService:identity];
}

- (void)bgGlucoseCharacteristics:(CBService *)service error:(NSError *)error {
    if (!self.bgRunning || ![self bgGlucoseValid]) return;
    [self bgBindGlucoseCharacteristics:self.bgGlucosePeripheral];
    if ([service.UUID isEqual:[CBUUID UUIDWithString:@"1808"]]) self.bgGlucoseClockDiscovered = YES;
    if (([service.UUID isEqual:[CBUUID UUIDWithString:@"1808"]] && !self.bgGlucoseMeasurement) ||
        ([service.UUID isEqual:[CBUUID UUIDWithString:@"180A"]] && !self.bgGlucoseIdentity)) { [self bgDisconnectGlucose]; return; }
    [self bgStartGlucoseSubscription];
}

- (void)bgStartGlucoseSubscription {
    if (!self.bgRunning || ![self bgGlucoseValid] || !self.bgGlucoseClockDiscovered || self.bgGlucoseClockPending) return;
    CBCharacteristic *measurement = self.bgGlucoseMeasurement;
    if (measurement && !(measurement.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))) {
        [self bgDisconnectGlucose]; return;
    }
    if (!self.bgGlucoseClockAttempted) {
        self.bgGlucoseClockAttempted = YES;
        if (self.bgGlucoseClock.properties & CBCharacteristicPropertyWrite) {
            self.bgGlucoseClockPending = YES;
            NSData *clock = BLEGlucoseClockPacket(NSDate.date, NSTimeZone.localTimeZone);
            [self.bgGlucosePeripheral writeValue:clock forCharacteristic:self.bgGlucoseClock type:CBCharacteristicWriteWithResponse];
            NSUInteger revision = self.bgGlucoseConnectionRevision;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                if (self.bgGlucoseConnectionRevision == revision && self.bgGlucoseClockPending) [self bgFinishGlucoseClock:NO];
            });
            return;
        }
        [self bgRecord:@"glucose_clock_not_writable" details:@{}];
    }
    if (measurement && !measurement.isNotifying && !self.bgGlucoseSubscribing) {
        self.bgGlucoseSubscribing = YES;
        [self.bgGlucosePeripheral setNotifyValue:YES forCharacteristic:measurement];
    }
    if (self.bgGlucoseIdentity && !self.bgGlucoseSerial && !self.bgGlucoseReadingSerial) {
        self.bgGlucoseReadingSerial = YES;
        [self.bgGlucosePeripheral readValueForCharacteristic:self.bgGlucoseIdentity];
    }
}

- (void)bgFinishGlucoseClock:(BOOL)success {
    self.bgGlucoseClockPending = NO;
    [self bgRecord:success ? @"glucose_clock_set" : @"glucose_clock_write_failed" details:@{}];
    [self bgStartGlucoseSubscription];
}

- (void)bgGlucoseValue:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (!self.bgRunning || ![self bgGlucoseValid]) return;
    if (characteristic == self.bgGlucoseIdentity && self.bgGlucoseReadingSerial) {
        self.bgGlucoseReadingSerial = NO;
        self.bgGlucoseSerial = error ? nil : BLEGlucoseSerial(characteristic.value);
        if (!self.bgGlucoseSerial) {
            [self bgRecord:@"glucose_serial_unavailable" details:@{}]; [self bgDisconnectGlucose]; return;
        }
        for (NSData *packet in self.bgGlucosePending.copy) [self bgUploadGlucosePacket:packet];
        [self.bgGlucosePending removeAllObjects];
    } else if (characteristic == self.bgGlucoseMeasurement && !error && characteristic.value.length >= 15) {
        if (self.bgGlucoseSerial) [self bgUploadGlucosePacket:characteristic.value];
        else if (self.bgGlucosePending.count < 4) [self.bgGlucosePending addObject:characteristic.value.copy];
    }
}

- (void)bgUploadGlucosePacket:(NSData *)packet {
    NSDictionary *options = self.bgGlucoseOptions;
    NSDictionary *reading = BLEGlucoseReading(packet, self.bgGlucoseSerial, options, NSTimeZone.localTimeZone);
    [self bgUploadLiveReading:reading jumper:nil];
}

- (void)bgUploadLiveReading:(NSDictionary *)reading jumper:(BLEBackgroundJumper *)jumper {
    if (!reading) return;
    NSDictionary *options = jumper ? jumper.options : self.bgGlucoseOptions;
    NSMutableSet<NSURLSessionTask *> *requests = jumper ? jumper.requests : self.bgGlucoseRequests;
    NSString *eventPrefix = [self bgReadingEventPrefix:jumper];
    NSString *measurement = @"Glucose";
    NSString *device = @"EMPECS";
    if (jumper) {
        measurement = jumper.oximeter ? @"Blood oxygen" : @"Temperature";
        device = jumper.oximeter ? @"The pulse oximeter" : @"The thermometer";
    }
    [self bgRecord:[eventPrefix stringByAppendingString:@"received"] details:@{}];
    if ([options[@"notifyReceived"] boolValue] && [self bgCanPostBackgroundNotification]) {
        NSString *title = [measurement stringByAppendingString:@" reading received"];
        NSString *message = [device stringByAppendingString:@" sent a live reading."];
        [self bgPostLocalNotification:@{@"title":title, @"body":message} identifier:NSUUID.UUID.UUIDString];
    }
    if (requests.count >= 4) { [self bgRecord:[eventPrefix stringByAppendingString:@"upload_busy"] details:@{}]; return; }
    NSMutableDictionary *payload = reading.mutableCopy;
    payload[@"serial"] = [BLEBackgroundReporting serialForUpload:reading[@"serial"] options:options];
    NSMutableURLRequest *request = [BLEBackgroundReporting requestForIncident:@{} reporting:@{@"url":options[@"url"],
        @"headers":options[@"headers"], @"body":@{@"readings":@[payload]}} sentAt:@"" appState:@"" error:nil];
    if (!request) return;
    __block UIBackgroundTaskIdentifier allowance = UIBackgroundTaskInvalid;
    __block NSURLSessionDataTask *task;
    task = [self.bgSession dataTaskWithRequest:request completionHandler:^(NSData *body, NSURLResponse *response, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [requests removeObject:task];
            if (allowance != UIBackgroundTaskInvalid) { [UIApplication.sharedApplication endBackgroundTask:allowance]; allowance = UIBackgroundTaskInvalid; }
            if (jumper ? jumper.options != options || ![self bgJumperValid:jumper]
                       : self.bgGlucoseOptions != options || ![self bgGlucoseValid]) return;
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
            BLEGlucoseDelivery result = error ? BLEGlucoseDeliveryFailed : BLEGlucoseUploadResult(status, body);
            if (result == BLEGlucoseDeliveryFailed && (status == 401 || status == 403)) {
                if (jumper) [self bgClearJumper:jumper]; else [self bgClearGlucose];
            }
            if (result == BLEGlucoseDeliveryFailed) {
                [self bgRecord:[eventPrefix stringByAppendingString:@"upload_failed"]
                    details:@{@"status":@(status), @"reason":error ? @"transport" : BLEGlucoseRejectionCode(body)}];
            } else {
                NSString *event = result == BLEGlucoseDeliveryDuplicate ? @"upload_duplicate" : @"uploaded";
                [self bgRecord:[eventPrefix stringByAppendingString:event] details:@{@"status":@(status)}];
            }
            if (result == BLEGlucoseDeliverySaved && [options[@"notifyUpload"] boolValue] && [self bgCanPostBackgroundNotification]) {
                NSString *title = [measurement stringByAppendingString:@" reading uploaded"];
                NSString *message = [NSString stringWithFormat:@"A new %@ reading has been uploaded.", measurement.lowercaseString];
                [self bgPostLocalNotification:@{@"title":title, @"body":message} identifier:NSUUID.UUID.UUIDString];
            }
        });
    }];
    [requests addObject:task];
    allowance = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Background reading upload" expirationHandler:^{
        [task cancel];
        if (allowance != UIBackgroundTaskInvalid) { [UIApplication.sharedApplication endBackgroundTask:allowance]; allowance = UIBackgroundTaskInvalid; }
    }];
    [task resume];
}

- (void)bgPrepareJumpers {
    self.bgThermometer = BLEBackgroundJumper.new;
    self.bgThermometer.store = [[BLEBackgroundStore alloc] initWithRecord:@"jumper-thermometer-v1"];
    self.bgThermometer.requests = NSMutableSet.set;
    self.bgOximeter = BLEBackgroundJumper.new;
    self.bgOximeter.oximeter = YES;
    self.bgOximeter.store = [[BLEBackgroundStore alloc] initWithRecord:@"jumper-oximeter-v1"];
    self.bgOximeter.requests = NSMutableSet.set;
    self.bgOximeterTask = UIBackgroundTaskInvalid;
}

- (NSArray<BLEBackgroundJumper *> *)bgJumpers {
    return self.bgThermometer ? @[self.bgThermometer, self.bgOximeter] : @[];
}

- (BLEBackgroundJumper *)bgJumperForPeripheral:(CBPeripheral *)peripheral {
    for (BLEBackgroundJumper *jumper in [self bgJumpers]) {
        if (jumper.peripheral == peripheral) return jumper;
    }
    return nil;
}

- (BLEBackgroundJumper *)bgJumperForIdentifier:(NSUUID *)identifier {
    for (BLEBackgroundJumper *jumper in [self bgJumpers]) {
        if ([jumper.identifier isEqual:identifier]) return jumper;
    }
    return nil;
}

- (BOOL)bgJumperValid:(BLEBackgroundJumper *)jumper {
    return jumper.options && [jumper.options[@"session"][@"expiresAt"] doubleValue] > NSDate.date.timeIntervalSince1970;
}

- (BOOL)bgHasLiveReading {
    return [self bgGlucoseValid] || [self bgJumperValid:self.bgThermometer] || [self bgJumperValid:self.bgOximeter];
}

- (NSString *)bgReadingEventPrefix:(BLEBackgroundJumper *)jumper {
    if (!jumper) return @"glucose_";
    return jumper.oximeter ? @"oximeter_" : @"temperature_";
}

- (void)bgInstallJumperOptions:(NSDictionary *)options jumper:(BLEBackgroundJumper *)jumper {
    jumper.options = options;
    jumper.identifier = [[NSUUID alloc] initWithUUIDString:options[@"deviceId"]];
    NSTimeInterval remaining = [options[@"session"][@"expiresAt"] doubleValue] - NSDate.date.timeIntervalSince1970;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(MIN(remaining, 86400) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (jumper.options != options) return;
        if ([self bgJumperValid:jumper]) [self bgInstallJumperOptions:options jumper:jumper];
        else [self bgClearJumper:jumper];
    });
}

- (void)bgRestoreJumper:(BLEBackgroundJumper *)jumper {
    NSDictionary *record = [jumper.store load:nil];
    if (![self bgValidReadingOptions:record[@"configuration"]]) return;
    [self bgInstallJumperOptions:record[@"configuration"] jumper:jumper];
    NSString *serial = record[@"serial"];
    NSString *pattern = jumper.oximeter ? @"^jpo[0-9a-f]{12}$" : @"^jtm[0-9a-f]{12}$";
    if ([serial isKindOfClass:NSString.class] && serial.length == 15 &&
        [serial rangeOfString:pattern options:NSRegularExpressionSearch].location != NSNotFound) jumper.serial = serial;
}

- (void)bgClearJumper:(BLEBackgroundJumper *)jumper {
    jumper.options = nil;
    jumper.identifier = nil;
    jumper.serial = nil;
    if (jumper.oximeter) {
        [self bgDiscardOximeterCandidate];
        self.bgOximeterStreamStarted = NO;
    }
    for (NSURLSessionTask *task in jumper.requests.copy) [task cancel];
    if (self.bgRunning && (!self.bgArmed || self.bgWatchFailed) && ![self bgHasLiveReading]) [self bgEnterForeground];
    else {
        [self bgDisconnectJumper:jumper];
        [self bgUpdateJumperScan];
    }
    if (![jumper.store invalidate:nil]) [self bgRecord:[[self bgReadingEventPrefix:jumper] stringByAppendingString:@"recovery_clear_failed"] details:@{}];
}

- (void)backgroundSyncJumperThermometerCredential:(CDVInvokedUrlCommand *)command {
    [self bgSyncJumperCredential:command jumper:self.bgThermometer];
}

- (void)backgroundSyncJumperOximeterCredential:(CDVInvokedUrlCommand *)command {
    [self bgSyncJumperCredential:command jumper:self.bgOximeter];
}

- (void)bgSyncJumperCredential:(CDVInvokedUrlCommand *)command jumper:(BLEBackgroundJumper *)jumper {
    NSDictionary *input = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    if (jumper.options && ![self bgReadingOptions:jumper.options matchToken:input[@"token"]]) [self bgClearJumper:jumper];
    [self bgReply:command error:nil];
}

- (void)backgroundSetJumperThermometer:(CDVInvokedUrlCommand *)command {
    [self bgSetJumper:command jumper:self.bgThermometer];
}

- (void)backgroundSetJumperOximeter:(CDVInvokedUrlCommand *)command {
    [self bgSetJumper:command jumper:self.bgOximeter];
}

- (void)bgSetJumper:(CDVInvokedUrlCommand *)command jumper:(BLEBackgroundJumper *)jumper {
    NSDictionary *options = [command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class];
    if (!options.count) { [self bgClearJumper:jumper]; [self bgReply:command error:nil]; return; }
    if (![self bgAvailable] || UIApplication.sharedApplication.applicationState != UIApplicationStateActive ||
        self.bgOwnsBluetooth || centralManager.state != CBManagerStatePoweredOn || ![self bgValidReadingOptions:options]) {
        [self bgReply:command error:@"Prepare the accessory with valid credentials and Bluetooth ready in the foreground."]; return;
    }
    NSUUID *peripheralID = [[NSUUID alloc] initWithUUIDString:options[@"deviceId"]];
    BLEBackgroundJumper *existing = [self bgJumperForIdentifier:peripheralID];
    if ([self.bgDeviceID isEqual:peripheralID] || [self.bgGlucoseID isEqual:peripheralID] || (existing && existing != jumper)) {
        [self bgReply:command error:@"This peripheral already has another background configuration."]; return;
    }
    if ([jumper.options isEqual:options]) { [self bgReply:command error:nil]; return; }
    NSString *serial = nil;
    if ([jumper.identifier isEqual:peripheralID] && [jumper.options[@"session"][@"accountId"] isEqual:options[@"session"][@"accountId"]]) {
        serial = jumper.serial;
    }
    [self bgClearJumper:jumper];
    NSError *error;
    if (![self bgSaveJumper:jumper options:options serial:serial error:&error]) {
        [self bgReply:command error:error.localizedDescription ?: @"Could not save the Jumper background configuration."]; return;
    }
    [self bgInstallJumperOptions:options jumper:jumper];
    jumper.serial = serial;
    [self bgRecord:[[self bgReadingEventPrefix:jumper] stringByAppendingString:@"armed"] details:@{}];
    [self bgReply:command error:nil];
}

- (BOOL)bgSaveJumper:(BLEBackgroundJumper *)jumper options:(NSDictionary *)options serial:(NSString *)serial error:(NSError **)error {
    if (!BGStateRestorationEnabled()) return YES;
    NSMutableDictionary *record = [@{@"configuration":options} mutableCopy];
    record[@"serial"] = serial;
    return [jumper.store save:record error:error];
}

- (void)bgStopJumperScan {
    if (!self.bgJumperScanning) return;
    self.bgJumperScanning = NO;
    if (centralManager.state == CBManagerStatePoweredOn && centralManager.isScanning) [centralManager stopScan];
}

- (void)bgUpdateJumperScan {
    if (!self.bgRunning || self.bgDisconnecting.count || centralManager.state != CBManagerStatePoweredOn) return;
    BOOL waitingForAdvertisement = NO;
    for (BLEBackgroundJumper *jumper in [self bgJumpers]) {
        if ([self bgJumperValid:jumper] && !jumper.peripheral) {
            waitingForAdvertisement = YES;
            break;
        }
    }
    if (!waitingForAdvertisement) { [self bgStopJumperScan]; return; }
    if (self.bgJumperScanning) return;
    NSMutableArray *services = [NSMutableArray arrayWithObject:[CBUUID UUIDWithString:BGJumperLegacyService]];
    if ([self bgJumperValid:self.bgThermometer]) [services addObject:[CBUUID UUIDWithString:BGJumperService]];
    self.bgJumperScanning = YES;
    [centralManager scanForPeripheralsWithServices:services options:nil];
}

- (void)bgDiscoverJumper:(CBPeripheral *)peripheral advertisement:(NSDictionary *)advertisement {
    if (!self.bgJumperScanning || !self.bgRunning) return;
    BLEBackgroundJumper *jumper = [self bgJumperForIdentifier:peripheral.identifier];
    if (![self bgJumperValid:jumper] || jumper.peripheral) return;
    if (!jumper.serial.length) {
        NSData *manufacturerData = advertisement[CBAdvertisementDataManufacturerDataKey];
        NSString *serial = jumper.oximeter ? BLEOximeterSerial(manufacturerData) : BLETemperatureSerial(manufacturerData);
        if (!serial) return;
        jumper.serial = serial;
        NSString *eventPrefix = [self bgReadingEventPrefix:jumper];
        if (![self bgSaveJumper:jumper options:jumper.options serial:serial error:nil])
            [self bgRecord:[eventPrefix stringByAppendingString:@"identity_save_failed"] details:@{}];
        [self bgRecord:[eventPrefix stringByAppendingString:@"identity_observed"] details:@{}];
    }
    jumper.peripheral = peripheral;
    peripheral.delegate = self;
    [self bgConnectJumpers];
}

- (void)bgUpdateJumperConnection:(BLEBackgroundJumper *)jumper connected:(BOOL)connected {
    if (jumper.connected == connected) return;
    jumper.connected = connected;
    if (!self.bgRunning || ![self bgJumperValid:jumper]) return;
    [self bgRecord:[[self bgReadingEventPrefix:jumper] stringByAppendingString:connected ? @"connected" : @"disconnected"] details:@{}];
    if ([jumper.options[@"notifyConnection"] isEqual:@NO] || ![self bgCanPostBackgroundNotification]) return;
    NSString *device = jumper.oximeter ? @"Pulse oximeter" : @"Thermometer";
    NSString *title = [device stringByAppendingString:connected ? @" connected" : @" disconnected"];
    NSString *action = connected ? @"is connected over Bluetooth." : @"disconnected from Bluetooth.";
    NSString *body = [NSString stringWithFormat:@"The %@ %@", device.lowercaseString, action];
    [self bgPostLocalNotification:@{@"title":title, @"body":body} identifier:NSUUID.UUID.UUIDString];
}

- (void)bgResetJumperConnection:(BLEBackgroundJumper *)jumper {
    [self bgUpdateJumperConnection:jumper connected:NO];
    jumper.connectionRevision++;
    jumper.peripheral = nil;
    jumper.measurement = nil;
    jumper.discovering = NO;
    jumper.servicesPending = 0;
    jumper.subscribing = NO;
    if (jumper.oximeter) {
        [self bgDiscardOximeterCandidate];
        self.bgOximeterStreamStarted = NO;
    }
}

- (void)bgDisconnectJumper:(BLEBackgroundJumper *)jumper {
    CBPeripheral *peripheral = jumper.peripheral;
    if (!peripheral) return;
    if (peripheral.state == CBPeripheralStateDisconnected) [self bgResetJumperConnection:jumper];
    else if (centralManager.state == CBManagerStatePoweredOn) [centralManager cancelPeripheralConnection:peripheral];
    else { [self.bgRestoredToCancel addObject:peripheral]; [self bgResetJumperConnection:jumper]; }
}

- (void)bgJumperDisconnected:(BLEBackgroundJumper *)jumper {
    [self bgResetJumperConnection:jumper];
    if (!self.bgRunning) { [self bgFinishStop]; return; }
    if (![self bgJumperValid:jumper]) return;
    NSDictionary *options = jumper.options;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (jumper.options == options) [self bgConnectJumpers];
    });
}

- (CBUUID *)bgJumperMeasurementUUID:(CBService *)service jumper:(BLEBackgroundJumper *)jumper {
    if (!jumper.oximeter && [service.UUID isEqual:[CBUUID UUIDWithString:BGJumperService]]) return [CBUUID UUIDWithString:BGJumperMeasurement];
    if ([service.UUID isEqual:[CBUUID UUIDWithString:BGJumperLegacyService]]) return [CBUUID UUIDWithString:BGJumperLegacyMeasurement];
    return nil;
}

- (void)bgBindJumperMeasurement:(BLEBackgroundJumper *)jumper {
    for (CBService *service in jumper.peripheral.services) {
        CBUUID *measurement = [self bgJumperMeasurementUUID:service jumper:jumper];
        for (CBCharacteristic *characteristic in service.characteristics) {
            if ([characteristic.UUID isEqual:measurement] &&
                (characteristic.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))) {
                jumper.measurement = characteristic; return;
            }
        }
    }
}

- (void)bgEnableJumperNotifications:(BLEBackgroundJumper *)jumper {
    CBCharacteristic *characteristic = jumper.measurement;
    if (!characteristic.isNotifying && !jumper.subscribing) {
        jumper.subscribing = YES;
        [jumper.peripheral setNotifyValue:YES forCharacteristic:characteristic];
    }
}

- (void)bgResumeJumper:(BLEBackgroundJumper *)jumper {
    if (!self.bgRunning || ![self bgJumperValid:jumper]) { [self bgDisconnectJumper:jumper]; return; }
    [self bgUpdateJumperConnection:jumper connected:YES];
    if (jumper.discovering) return;
    jumper.discovering = YES;
    [self bgBindJumperMeasurement:jumper];
    if (jumper.measurement) [self bgEnableJumperNotifications:jumper];
    else {
        NSMutableArray *services = [NSMutableArray arrayWithObject:[CBUUID UUIDWithString:BGJumperLegacyService]];
        if (!jumper.oximeter) [services addObject:[CBUUID UUIDWithString:BGJumperService]];
        [jumper.peripheral discoverServices:services];
    }
    NSUInteger revision = jumper.connectionRevision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (self.bgRunning && jumper.connectionRevision == revision && !jumper.measurement.isNotifying)
            [self bgDisconnectJumper:jumper];
    });
}

- (void)bgConnectJumpers {
    if (!self.bgRunning || self.bgDisconnecting.count || centralManager.state != CBManagerStatePoweredOn) return;
    for (BLEBackgroundJumper *jumper in [self bgJumpers]) {
        if (![self bgJumperValid:jumper] || !jumper.serial.length) continue;
        if (!jumper.peripheral) {
            jumper.peripheral = [centralManager retrievePeripheralsWithIdentifiers:@[jumper.identifier]].firstObject;
            jumper.peripheral.delegate = self;
        }
        if (jumper.peripheral.state == CBPeripheralStateConnected) [self bgResumeJumper:jumper];
        else if (jumper.peripheral && jumper.peripheral.state == CBPeripheralStateDisconnected)
            [centralManager connectPeripheral:jumper.peripheral options:nil];
    }
    [self bgUpdateJumperScan];
}

- (void)bgDiscoverJumperCharacteristics:(BLEBackgroundJumper *)jumper error:(NSError *)error {
    if (!self.bgRunning || ![self bgJumperValid:jumper]) return;
    NSMutableArray<CBService *> *supported = NSMutableArray.array;
    if (!error) for (CBService *service in jumper.peripheral.services) {
        if ([self bgJumperMeasurementUUID:service jumper:jumper]) [supported addObject:service];
    }
    jumper.servicesPending = supported.count;
    if (supported.count == 0) { [self bgDisconnectJumper:jumper]; return; }
    for (CBService *service in supported) {
        [jumper.peripheral discoverCharacteristics:@[[self bgJumperMeasurementUUID:service jumper:jumper]] forService:service];
    }
}

- (void)bgScheduleOximeterQuietPeriod:(dispatch_block_t)completion {
    if (self.bgOximeterQuietCheck) dispatch_block_cancel(self.bgOximeterQuietCheck);
    self.bgOximeterQuietCheck = dispatch_block_create(0, completion);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), self.bgOximeterQuietCheck);
}

- (void)bgDiscardOximeterCandidate {
    self.bgOximeterCandidate = nil;
    if (self.bgOximeterQuietCheck) dispatch_block_cancel(self.bgOximeterQuietCheck);
    self.bgOximeterQuietCheck = nil;
    self.bgOximeterTaskRevision++;
    if (self.bgOximeter && self.bgOximeterTask != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:self.bgOximeterTask];
        self.bgOximeterTask = UIBackgroundTaskInvalid;
    }
}

- (void)bgOximeterSample:(NSData *)packet {
    if (packet.length < 3 || ((const uint8_t *)packet.bytes)[0] != 0x81) return;
    BLEBackgroundJumper *jumper = self.bgOximeter;
    NSDictionary *reading = BLEOximeterReading(packet, jumper.serial, jumper.options, NSDate.date, NSTimeZone.localTimeZone);
    if (!reading && !self.bgOximeterCandidate) return;
    if (reading) self.bgOximeterCandidate = reading;
    if (self.bgOximeterTask == UIBackgroundTaskInvalid) {
        NSUInteger revision = ++self.bgOximeterTaskRevision;
        self.bgOximeterTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Finish pulse oximeter reading" expirationHandler:^{
            if (revision != self.bgOximeterTaskRevision) return;
            [self bgRecord:@"oximeter_quiet_period_expired" details:@{}];
            [self bgDiscardOximeterCandidate];
        }];
    }
    if (!self.bgOximeterStreamStarted) {
        self.bgOximeterStreamStarted = YES;
        [self bgRecord:@"oximeter_reading_started" details:@{}];
        if (![jumper.options[@"notifyStarted"] isEqual:@NO] && [self bgCanPostBackgroundNotification]) {
            [self bgPostLocalNotification:@{@"title":@"Pulse oximeter reading started",
                @"body":@"Your reading will be uploaded after you remove your finger from the pulse oximeter."}
                identifier:NSUUID.UUID.UUIDString];
        }
    }
    NSUInteger revision = self.bgOximeterTaskRevision;
    [self bgScheduleOximeterQuietPeriod:^{
        if (revision != self.bgOximeterTaskRevision) return;
        NSDictionary *candidate = self.bgOximeterCandidate;
        if (self.bgRunning && [self bgJumperValid:jumper]) [self bgUploadLiveReading:candidate jumper:jumper];
        [self bgDiscardOximeterCandidate];
        self.bgOximeterStreamStarted = NO;
    }];
}

- (void)bgEnterBackground {
    BOOL reading = [self bgHasLiveReading];
    if ((!self.bgArmed && !reading) || UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) return;
    if (self.bgOwnsBluetooth) {
        // A restored subscription may have arrived while the app was inactive.
        [self bgQueueArmedStepsTest];
        if (self.bgStepsTestRunning) [self bgRunPendingHistory];
        return;
    }
    if (self.bgArmed && ![self bgRecoveryValid]) {
        self.bgArmed = NO; [self bgRecord:@"recovery_expired" details:@{}];
        if (!reading) return;
    }
    self.bgOwnsBluetooth = YES;
    self.bgRunning = YES;
    self.bgConnectionFailures = 0;
    self.bgWatchFailed = NO;
    [self bgRecord:@"background_handoff_started" details:@{}];
    if (self.bgStepsTestArmed) [self bgSaveStepsTestForRelaunch];
    self.bgBackgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Configured BLE background handoff" expirationHandler:^{
        [self bgRecord:@"handoff_expired" details:@{}];
        [self bgEnterForeground];
    }];
    if (centralManager.isScanning) [centralManager stopScan];
    // Reuse the superclass's manager. Wait for EVERY existing connection to end.
    // No JavaScript callback, timer, or second central manager is needed for takeover.
    for (NSDictionary *connection in connections.allValues) {
        CBPeripheral *peripheral = connection[@"peripheral"];
        if (peripheral && peripheral.state != CBPeripheralStateDisconnected) [self.bgDisconnecting addObject:peripheral.identifier];
    }
    for (NSDictionary *connection in connections.allValues) {
        CBPeripheral *peripheral = connection[@"peripheral"];
        if (peripheral && [self.bgDisconnecting containsObject:peripheral.identifier]) [centralManager cancelPeripheralConnection:peripheral];
    }
    if (self.bgDisconnecting.count == 0) [self bgConnect];
}

- (void)bgEndHandoffTime {
    if (self.bgBackgroundTask != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:self.bgBackgroundTask];
        self.bgBackgroundTask = UIBackgroundTaskInvalid;
    }
}

- (void)bgConnect {
    BOOL watch = self.bgArmed && !self.bgWatchFailed && [self bgRecoveryValid];
    if (!self.bgRunning || (!watch && ![self bgHasLiveReading]) ||
        (UIApplication.sharedApplication.applicationState != UIApplicationStateBackground && !self.bgRecoveringAtLaunch)) {
        [self bgEnterForeground]; return;
    }
    if (centralManager.state != CBManagerStatePoweredOn) {
        [self bgRecord:@"bluetooth_unavailable" details:@{}]; [self bgEndHandoffTime]; return;
    }
    [self bgConnectGlucose];
    [self bgConnectJumpers];
    if (!watch || self.bgPeripheral) { [self bgEndHandoffTime]; return; }
    NSArray *peripherals = [centralManager retrievePeripheralsWithIdentifiers:@[self.bgDeviceID]];
    if (peripherals.count == 0) {
        [self bgEndHandoffTime];
        [self bgRecord:@"device_not_cached" details:@{}]; [self bgFailWatchConnection]; return;
    }
    self.bgPeripheral = peripherals.firstObject;
    self.bgPeripheral.delegate = self;
    writeQIsRunning = NO;
    [self.bgProtocol resetStream];
    [self bgRecord:@"device_connecting" details:@{}];
    [centralManager connectPeripheral:self.bgPeripheral options:nil];
    // Core Bluetooth maintains the pending connection while the app is suspended.
    [self bgEndHandoffTime];
}

- (void)bgEnterForeground {
    self.bgRecoveringAtLaunch = NO;
    self.bgRunning = NO;
    [self bgStopJumperScan];
    [self bgDiscardOximeterCandidate];
    self.bgOximeterStreamStarted = NO;
    [self bgDisconnectGlucose];
    for (BLEBackgroundJumper *jumper in [self bgJumpers]) [self bgDisconnectJumper:jumper];
    self.bgDiscoveryStage = 0;
    self.bgSubscriptionPending = NO;
    self.bgNotifyCharacteristic = nil;
    self.bgWriteCharacteristic = nil;
    [self bgResetHistoryConnection];
    [self bgCompleteWrite:[self bgError:@"Background connection ended before acknowledgement completed."]];
    // A Bluetooth power change can leave no cancellation callback to wait for.
    for (NSUUID *identifier in self.bgDisconnecting.copy) {
        CBPeripheral *peripheral = connections[identifier][@"peripheral"];
        if (!peripheral || peripheral.state == CBPeripheralStateDisconnected) [self.bgDisconnecting removeObject:identifier];
    }
    if (self.bgPeripheral && self.bgPeripheral.state != CBPeripheralStateDisconnected) {
        if (centralManager.state == CBManagerStatePoweredOn) [centralManager cancelPeripheralConnection:self.bgPeripheral];
        else {
            [self.bgRestoredToCancel addObject:self.bgPeripheral];
            self.bgPeripheral = nil;
            if (self.bgDisconnecting.count == 0) [self bgFinishStop];
        }
    } else if (self.bgDisconnecting.count == 0) [self bgFinishStop];
}

- (void)bgFinishStop {
    if (self.bgGlucosePeripheral || self.bgThermometer.peripheral || self.bgOximeter.peripheral ||
        (self.bgPeripheral && self.bgPeripheral.state != CBPeripheralStateDisconnected) || self.bgDisconnecting.count) return;
    BOOL wasOwner = self.bgOwnsBluetooth;
    self.bgOwnsBluetooth = self.bgAccessorySetup;
    self.bgRunning = NO;
    self.bgPeripheral = nil;
    [self bgResetHistoryConnection];
    [self.bgProtocol resetStream];
    [self bgEndHandoffTime];
    if (self.bgAccessorySetup) {
        // Stopping scans/connections is insufficient for AccessorySetupKit:
        // no manager with global permission may remain alive during the picker.
        for (NSDictionary *connection in connections.allValues) {
            CBPeripheral *peripheral = connection[@"peripheral"];
            peripheral.delegate = nil;
        }
        centralManager.delegate = nil;
        centralManager = nil;
        [connections removeAllObjects];
        writeQIsRunning = NO;
        [self bgRecord:@"accessory_setup_manager_released" details:@{}];
    }
    if (wasOwner) [self bgRecord:@"background_monitor_stopped" details:@{}];
    for (NSString *callback in self.bgStopCallbacks) {
        CDVPluginResult *result = [CDVPluginResult resultWithStatus:CDVCommandStatus_OK messageAsDictionary:[self bgStatus]];
        [self.commandDelegate sendPluginResult:result callbackId:callback];
    }
    [self.bgStopCallbacks removeAllObjects];
}

- (void)bgWrite:(NSData *)packet timeoutMs:(NSUInteger)timeoutMs completion:(void (^)(NSError *))completion {
    if (!self.bgRunning || !self.bgWriteCharacteristic || self.bgPeripheral.state != CBPeripheralStateConnected) {
        completion([self bgError:@"Configured command characteristic is unavailable."]); return;
    }
    if (packet.length > [self.bgPeripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse]) {
        completion([self bgError:@"Command exceeds this connection's maximum write length."]); return;
    }
    self.bgWriteCompletion = completion;
    NSUInteger generation = ++self.bgWriteGeneration;
    [self.bgPeripheral writeValue:packet forCharacteristic:self.bgWriteCharacteristic type:CBCharacteristicWriteWithResponse];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)timeoutMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (generation != self.bgWriteGeneration || !self.bgWriteCompletion) return;
        // Retire this connection before another write can start after a timeout.
        self.bgDiscoveryStage = 0;
        self.bgSubscriptionPending = NO;
        self.bgNotifyCharacteristic = nil;
        self.bgWriteCharacteristic = nil;
        [self bgCompleteWrite:[self bgError:@"BLE command timed out."]];
        [self->centralManager cancelPeripheralConnection:self.bgPeripheral];
    });
}

- (void)bgCompleteWrite:(NSError *)error {
    void (^completion)(NSError *) = self.bgWriteCompletion;
    self.bgWriteCompletion = nil;
    if (completion) completion(error);
}

- (NSDictionary *)bgHistoryOptionsForKind:(BLEHistoryKind)kind {
    NSDictionary *options = self.bgSaved[@"urionBPHistory"];
    if (!self.bgRunning || !self.bgArmed || ![options isKindOfClass:NSDictionary.class] || ![self bgRecoveryValid] ||
        ![options[@"deviceId"] isEqual:self.bgDeviceID.UUIDString] ||
        ![options[@"session"] isEqual:self.bgSaved[@"session"]]) return nil;
    if (kind == BLEHistoryPO) {
        NSString *readingType = options[@"poReadingType"];
        if (![readingType isKindOfClass:NSString.class] || !readingType.length || [readingType isEqual:options[@"readingType"]]) return nil;
        NSMutableDictionary *poOptions = options.mutableCopy;
        poOptions[@"readingType"] = readingType;
        return poOptions;
    }
    if (kind == BLEHistorySteps) {
        if (![BLEBackgroundSteps validOptions:options]) return nil;
        NSMutableDictionary *stepOptions = options.mutableCopy;
        stepOptions[@"readingType"] = options[@"steps"][@"readingType"];
        return stepOptions;
    }
    if (kind == BLEHistoryHeartRate && !BGValidHeartRateOptions(options[@"heartRate"])) return nil;
    return options;
}

- (NSDictionary *)bgHistoryOptions {
    return [self bgHistoryOptionsForKind:self.bgHistoryKind];
}

- (void)bgFinishHistory:(BOOL)success {
    if (self.bgHistoryKind == BLEHistorySteps) {
        if (!success && self.bgStepsTestRunning && ![self bgHistoryOptions]) {
            [self bgStepsDiagnostic:@"session" reason:@"The configured step upload session is no longer available." status:0];
        }
        if (self.bgStepsTestRunning) [self bgCancelStepsTestArm];
        self.bgStepsTestRunning = NO;
        self.bgStepsTestBaselineIDs = nil;
    }
    if (!success) {
        self.bgHistoryPending &= ~self.bgHistoryKind;
        self.bgWatchNotificationPending &= ~self.bgHistoryKind;
    }
    self.bgHistoryRevision++;
    self.bgHistoryKind = BLEHistoryNone;
    self.bgHeartRateDate = nil;
    if (!(self.bgHistoryPending & BLEHistoryHeartRate)) self.bgPendingHeartRateDate = nil;
    self.bgHistoryRequestedByWatch = NO;
    self.bgHistory = nil;
    self.bgHistoryCursors = nil;
    self.bgAutomaticHistoryAccounts = nil;
    self.bgHistoryIdentityStage = BLEBPIdentityIdle;
    self.bgHistoryIdentityCharacteristic = nil;
    self.bgHistoryWritePending = NO;
    self.bgHistoryAcceptingPackets = NO;
    if (self.bgHistoryPending) {
        NSUInteger revision = self.bgHistoryRevision;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (revision == self.bgHistoryRevision) [self bgRunPendingHistory];
        });
    }
}

- (void)bgResetHistoryConnection {
    if (self.bgStepsTestArmed || self.bgStepsTestRunning) {
        [self bgRecord:@"steps_history_stopped" details:@{@"trigger":self.bgStepsTestTrigger,
            @"stage":@"connection", @"reason":@"Test ended when the native connection or ownership changed."}];
    }
    [self bgCancelStepsTestArm];
    self.bgStepsTestRunning = NO;
    self.bgStepsTestBaselineIDs = nil;
    self.bgHistoryPending = BLEHistoryNone;
    self.bgWatchNotificationPending = BLEHistoryNone;
    [self bgFinishHistory:NO];
    [self.bgStepRequest cancel];
    self.bgStepRequest = nil;
    self.bgHistoryStarted = NO;
    self.bgHistoryBlocked = BLEHistoryNone;
    self.bgHistorySerial = nil;
    self.bgWaitingForAdvertisementSerial = NO;
}

- (void)bgHistoryGATTFailed {
    // A late response has no request identifier. Wait for a new connection
    // before issuing another request after a failed or timed-out GATT phase.
    self.bgHistoryBlocked |= self.bgHistoryIdentityStage == BLEBPIdentityIdle ? self.bgHistoryKind :
        (BLEHistoryBP | BLEHistoryPO | BLEHistorySteps | BLEHistoryHeartRate);
    self.bgHistoryPending &= ~self.bgHistoryBlocked;
    self.bgWatchNotificationPending &= ~self.bgHistoryBlocked;
    if (self.bgHistoryKind == BLEHistoryBP) [self bgRecord:@"bp_history_read_failed" details:@{}];
    if (self.bgHistoryKind == BLEHistoryHeartRate) [self bgRecord:@"heart_rate_history_read_failed" details:@{}];
    if (self.bgHistoryIdentityStage != BLEBPIdentityIdle && self.bgStepsTestRunning) {
        [self bgStepsDiagnostic:@"identity" reason:@"Could not read the watch identity for the step test." status:0];
        [self bgCancelStepsTestArm];
        self.bgStepsTestRunning = NO;
    } else if (self.bgHistoryKind == BLEHistorySteps) {
        NSString *reason = self.bgHistory.result == BLEHistoryFailed ?
            @"The watch returned an invalid activity summary." : @"The watch activity read did not complete.";
        [self bgStepsDiagnostic:@"read" reason:reason status:0];
    }
    [self bgFinishHistory:NO];
}

- (void)bgStartInitialHistory {
    if (self.bgHistoryStarted || ![self bgHistoryOptionsForKind:BLEHistoryBP]) return;
    self.bgHistoryStarted = YES;
    self.bgHistoryPending |= BLEHistoryBP;
    if ([self bgHistoryOptionsForKind:BLEHistoryPO]) self.bgHistoryPending |= BLEHistoryPO;
    [self bgQueueArmedStepsTest];
    [self bgRunPendingHistory];
}

- (void)bgAfterStepsTestDelay:(NSUInteger)seconds completion:(dispatch_block_t)completion {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)seconds * NSEC_PER_SEC), dispatch_get_main_queue(), completion);
}

- (BLEBackgroundStore *)bgStepsTestRecoveryStore {
    if (!self.bgStepsTestStore) self.bgStepsTestStore = [[BLEBackgroundStore alloc] initWithRecord:@"steps-test-v1"];
    return self.bgStepsTestStore;
}

- (void)bgSaveStepsTestForRelaunch {
    NSTimeInterval due = NSDate.date.timeIntervalSince1970 + self.bgStepsTestDelaySeconds;
    self.bgStepsTestExpiresAt = due + 300;
    NSDictionary *request = @{@"deviceId":self.bgDeviceID.UUIDString, @"session":self.bgSaved[@"session"],
        @"due":@(due), @"expiresAt":@(self.bgStepsTestExpiresAt), @"delaySeconds":@(self.bgStepsTestDelaySeconds)};
    self.bgStepsTestSaved = [[self bgStepsTestRecoveryStore] save:request error:nil];
    if (!self.bgStepsTestSaved) [self bgRecord:@"steps_test_save_failed" details:@{@"trigger":self.bgStepsTestTrigger}];
    [self bgScheduleStepsTestAfter:self.bgStepsTestDelaySeconds];
}

- (void)bgRestoreStepsTest {
    NSDictionary *request = [[self bgStepsTestRecoveryStore] load:nil];
    if (!request) return;
    self.bgStepsTestSaved = YES;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    NSDictionary *options = [self bgHistoryOptionsForKind:BLEHistorySteps];
    if (!self.bgRecoveringAtLaunch || !options || ![request[@"deviceId"] isEqual:options[@"deviceId"]] ||
        ![request[@"session"] isEqual:options[@"session"]] ||
        ![request[@"due"] isKindOfClass:NSNumber.class] || ![request[@"expiresAt"] isKindOfClass:NSNumber.class] ||
        ![request[@"delaySeconds"] isKindOfClass:NSNumber.class]) {
        [self bgCancelStepsTestArm];
        return;
    }
    NSTimeInterval due = [request[@"due"] doubleValue], expiresAt = [request[@"expiresAt"] doubleValue];
    double delay = [request[@"delaySeconds"] doubleValue];
    if (!isfinite(due) || !isfinite(expiresAt) || expiresAt <= now || !isfinite(delay) || delay < 0 || delay > INT_MAX ||
        due - now > INT_MAX) {
        [self bgCancelStepsTestArm];
        return;
    }
    self.bgStepsTestArmed = YES;
    self.bgStepsTestGeneration++;
    self.bgStepsTestDelaySeconds = [request[@"delaySeconds"] unsignedIntegerValue];
    self.bgStepsTestTrigger = self.bgStepsTestDelaySeconds ? @"background_delay_test" : @"background_connection_ready_test";
    self.bgStepsTestExpiresAt = expiresAt;
    NSTimeInterval remaining = MAX(0, ceil(due - now));
    [self bgRecord:@"steps_test_restored" details:@{@"trigger":self.bgStepsTestTrigger, @"remainingSeconds":@(remaining)}];
    [self bgScheduleStepsTestAfter:(NSUInteger)remaining];
}

- (void)bgScheduleStepsTestAfter:(NSUInteger)seconds {
    self.bgStepsTestDelayElapsed = seconds == 0;
    if (self.bgStepsTestDelayElapsed) return;
    NSUInteger generation = self.bgStepsTestGeneration;
    [self bgAfterStepsTestDelay:seconds completion:^{
        if (!self.bgStepsTestArmed || self.bgStepsTestGeneration != generation) return;
        self.bgStepsTestDelayElapsed = YES;
        [self bgQueueArmedStepsTest];
        if (self.bgStepsTestRunning) [self bgRunPendingHistory];
    }];
}

- (void)bgCancelStepsTestArm {
    self.bgStepsTestArmed = NO;
    if (!self.bgStepsTestSaved) return;
    self.bgStepsTestSaved = NO;
    // invalidate writes its revocation marker before deleting from the Keychain.
    if (![[self bgStepsTestRecoveryStore] invalidate:nil]) [self bgRecord:@"steps_test_clear_failed" details:@{}];
}

- (void)bgQueueArmedStepsTest {
    if (!self.bgStepsTestArmed || !self.bgStepsTestDelayElapsed || !self.bgRunning || !self.bgOwnsBluetooth ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateBackground ||
        self.bgPeripheral.state != CBPeripheralStateConnected || !self.bgWriteCharacteristic || !self.bgNotifyCharacteristic.isNotifying) return;
    self.bgStepsTestArmed = NO;
    self.bgStepsTestRunning = YES;
    if (self.bgStepsTestExpiresAt > 0 && self.bgStepsTestExpiresAt <= NSDate.date.timeIntervalSince1970) {
        [self bgStepsDiagnostic:@"queue" reason:@"The background step test expired." status:0];
        [self bgCancelStepsTestArm];
        self.bgStepsTestRunning = NO;
        return;
    }
    if (![self bgHistoryOptionsForKind:BLEHistorySteps] || (self.bgHistoryBlocked & BLEHistorySteps)) {
        [self bgStepsDiagnostic:@"queue" reason:@"The background step reader is unavailable for this connection." status:0];
        [self bgCancelStepsTestArm];
        self.bgStepsTestRunning = NO;
        return;
    }
    self.bgHistoryPending |= BLEHistorySteps;
    [self bgStepsDiagnostic:@"queue" reason:nil status:0];
}

- (void)bgRunPendingHistory {
    if (self.bgHistoryKind != BLEHistoryNone || !self.bgNotifyCharacteristic.isNotifying) return;
    BLEHistoryKind available = self.bgHistoryPending & ~self.bgHistoryBlocked;
    if (!available) return;
    NSDictionary *bpOptions = [self bgHistoryOptionsForKind:BLEHistoryBP];
    if (bpOptions && BGUsesManufacturerSerial(bpOptions) && !self.bgHistorySerial) {
        if (BGValidAdvertisedSerial(bpOptions[@"advertisedSerial"])) {
            self.bgHistorySerial = bpOptions[@"advertisedSerial"];
        } else {
            self.bgHistorySerial = [self.bgObservedWatchSerials objectForKey:self.bgDeviceID];
            if (self.bgHistorySerial) [self bgSaveAdvertisedHistorySerial:self.bgHistorySerial options:bpOptions];
        }
        if (!self.bgHistorySerial) {
            if (!self.bgWaitingForAdvertisementSerial) {
                self.bgWaitingForAdvertisementSerial = YES;
                [self bgRecord:@"bp_history_serial_missing" details:@{}];
            }
            return;
        }
    }
    if (available & BLEHistoryBP) self.bgHistoryKind = BLEHistoryBP;
    else if (available & BLEHistoryPO) self.bgHistoryKind = BLEHistoryPO;
    else if (available & BLEHistorySteps) self.bgHistoryKind = BLEHistorySteps;
    else {
        self.bgHistoryKind = BLEHistoryHeartRate;
        self.bgHeartRateDate = self.bgPendingHeartRateDate;
        self.bgPendingHeartRateDate = nil;
    }
    self.bgHistoryPending &= ~self.bgHistoryKind;
    self.bgHistoryRequestedByWatch = (self.bgWatchNotificationPending & self.bgHistoryKind) != 0;
    self.bgWatchNotificationPending &= ~self.bgHistoryKind;
    if (![self bgHistoryOptions]) { [self bgFinishHistory:NO]; return; }
    if (self.bgHistorySerial) {
        [self bgBeginHistoryRead];
        return;
    }
    self.bgHistoryIdentityStage = BLEBPIdentityService;
    NSUInteger revision = self.bgHistoryRevision;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (revision == self.bgHistoryRevision && self.bgHistoryIdentityStage != BLEBPIdentityIdle) [self bgHistoryGATTFailed];
    });
    CBService *service = [self bgHistoryIdentityService];
    if (service) [self bgDiscoverHistoryIdentity:service];
    else [self.bgPeripheral discoverServices:@[[CBUUID UUIDWithString:@"180A"]]];
}

- (CBService *)bgHistoryIdentityService {
    for (CBService *service in self.bgPeripheral.services) {
        if ([service.UUID isEqual:[CBUUID UUIDWithString:@"180A"]]) return service;
    }
    return nil;
}

- (void)bgDiscoverHistoryIdentity:(CBService *)service {
    self.bgHistoryIdentityStage = BLEBPIdentityCharacteristic;
    if (![self bgReadHistoryIdentity:service]) {
        [self.bgPeripheral discoverCharacteristics:@[[CBUUID UUIDWithString:@"2A23"]] forService:service];
    }
}

- (BOOL)bgReadHistoryIdentity:(CBService *)service {
    for (CBCharacteristic *characteristic in service.characteristics) {
        if (![characteristic.UUID isEqual:[CBUUID UUIDWithString:@"2A23"]]) continue;
        if (!(characteristic.properties & CBCharacteristicPropertyRead)) break;
        self.bgHistoryIdentityStage = BLEBPIdentityRead;
        self.bgHistoryIdentityCharacteristic = characteristic;
        [self.bgPeripheral readValueForCharacteristic:characteristic];
        return YES;
    }
    return NO;
}

- (void)bgBeginHistoryRead {
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) { [self bgFinishHistory:NO]; return; }
    NSString *uploadSerial = [BLEBackgroundReporting serialForUpload:self.bgHistorySerial options:options];
    if (self.bgHistoryKind == BLEHistorySteps) {
        [self bgStepsDiagnostic:@"read" reason:nil status:0];
        self.bgHistory = [[BLEBackgroundSteps alloc] initWithSerial:uploadSerial];
        [self bgRequestHistoryPage];
        return;
    }
    BOOL isPO = self.bgHistoryKind == BLEHistoryPO;
    BOOL isHeartRate = self.bgHistoryKind == BLEHistoryHeartRate;
    BLEBackgroundStore *store;
    if (isPO) {
        if (!self.bgPOHistoryStore) self.bgPOHistoryStore = [[BLEBackgroundStore alloc] initWithRecord:@"po-history-v1"];
        store = self.bgPOHistoryStore;
    } else if (isHeartRate) {
        if (!self.bgHeartRateDate) { [self bgFinishHistory:NO]; return; }
        if (!self.bgHeartRateHistoryStore) self.bgHeartRateHistoryStore = [[BLEBackgroundStore alloc] initWithRecord:@"heart-rate-history-v1"];
        store = self.bgHeartRateHistoryStore;
    } else {
        if (!self.bgHistoryStore) self.bgHistoryStore = [[BLEBackgroundStore alloc] initWithRecord:@"bp-history-v1"];
        store = self.bgHistoryStore;
    }
    NSError *error;
    NSDictionary *saved = [store load:&error];
    if (error) { [self bgFinishHistory:NO]; return; }
    NSString *account = options[@"session"][@"accountId"];
    NSDictionary *cursors = [saved[@"accountId"] isEqual:account] ? saved[@"timestamps"] : nil;
    if (isPO || isHeartRate) {
        NSDictionary *accounts = saved[@"accounts"];
        self.bgAutomaticHistoryAccounts = [accounts isKindOfClass:NSDictionary.class] ? accounts.mutableCopy : [NSMutableDictionary dictionary];
        cursors = self.bgAutomaticHistoryAccounts[account];
    }
    self.bgHistoryCursors = [cursors isKindOfClass:NSDictionary.class] ? [cursors mutableCopy] : [NSMutableDictionary dictionary];
    id cursor = self.bgHistoryCursors[uploadSerial];
    NSDictionary *poCursor = isPO && [cursor isKindOfClass:NSDictionary.class] ? cursor : nil;
    NSNumber *timestamp = poCursor ? poCursor[@"timestamp"] : cursor;
    uint32_t cutoff = [timestamp isKindOfClass:NSNumber.class] ? timestamp.unsignedIntValue : 0;
    if (isPO) {
        // A timestamp-only cursor has no known SpO2. Allow its slot once and
        // learn the value only after a successful upload. Zero is not a sample.
        NSNumber *spo2 = poCursor[@"spo2"];
        uint8_t uploadedSpO2 = [spo2 isKindOfClass:NSNumber.class] ? spo2.unsignedCharValue : 0;
        self.bgHistory = [[BLEBackgroundPOHistory alloc] initWithSerial:uploadSerial
            lastUploadedTimestamp:cutoff spo2:uploadedSpO2 now:NSDate.date];
    } else if (isHeartRate) {
        self.bgHistory = [[BLEBackgroundHeartRateHistory alloc] initWithSerial:uploadSerial notificationDate:self.bgHeartRateDate];
        [self bgRecord:@"heart_rate_history_read_started" details:@{}];
    } else {
        self.bgHistory = [[BLEBackgroundBPHistory alloc] initWithSerial:uploadSerial afterTimestamp:cutoff];
        [self bgRecord:@"bp_history_read_started" details:@{}];
    }
    [self bgRequestHistoryPage];
}

- (void)bgRequestHistoryPage {
    NSUInteger revision = self.bgHistoryRevision;
    NSUInteger page = ++self.bgHistoryPage;
    NSData *request = [self.bgHistory beginPage];
    self.bgHistoryWritePending = YES;
    __weak typeof(self) weakSelf = self;
    [self.bgProtocol enqueueCommand:request timeoutMs:3000 shouldWrite:^BOOL{
        BLEBackgroundPlugin *plugin = weakSelf;
        if (!plugin || revision != plugin.bgHistoryRevision || ![plugin bgHistoryOptions]) return NO;
        if (plugin.bgHistoryKind == BLEHistorySteps && plugin.bgStepsTestRunning) {
            // Keep the pending intent through earlier BP/PO work. Consume it
            // before authorizing this write so a relaunch cannot repeat it.
            [plugin bgCancelStepsTestArm];
            if (plugin.bgStepsTestExpiresAt <= NSDate.date.timeIntervalSince1970) {
                [plugin bgStepsDiagnostic:@"read" reason:@"The background step test expired before the read." status:0];
                if (!plugin.bgHistoryRequestedByWatch) { [plugin bgFinishHistory:NO]; return NO; }
                plugin.bgStepsTestRunning = NO;
            } else [plugin bgNotifyStepsTestStarting];
        }
        plugin.bgHistoryAcceptingPackets = YES;
        return YES;
    } completion:^(NSError *error) {
        BLEBackgroundPlugin *plugin = weakSelf;
        if (!plugin || revision != plugin.bgHistoryRevision) return;
        plugin.bgHistoryWritePending = NO;
        if (error) [plugin bgHistoryGATTFailed];
        else [plugin bgAdvanceHistory];
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (revision == self.bgHistoryRevision && page == self.bgHistoryPage && self.bgHistory &&
            (self.bgHistoryWritePending || self.bgHistory.result == BLEHistoryReceiving)) [self bgHistoryGATTFailed];
    });
}

- (NSDate *)bgHeartRateNotificationTime { return NSDate.date; }
- (NSTimeZone *)bgHeartRatePhoneTimeZone { return NSTimeZone.localTimeZone; }

- (void)bgReceiveHistoryPacket:(NSData *)packet {
    if (packet.length != 16) return;
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] == 0x73 && bytes[1] == 0x01) {
        NSDictionary *options = [self bgHistoryOptionsForKind:BLEHistoryHeartRate][@"heartRate"];
        if (!options || (self.bgHistoryBlocked & BLEHistoryHeartRate) || ![self bgCanPostBackgroundNotification]) return;
        NSDate *receivedAt = [self bgHeartRateNotificationTime];
        NSNumber *lastMinute = options[@"hourlyWindowLastMinute"];
        if (!lastMinute && [options[@"atStartOfHourOnly"] isEqual:@YES]) lastMinute = @0;
        if (lastMinute) {
            NSCalendar *phoneCalendar = NSCalendar.currentCalendar;
            phoneCalendar.timeZone = [self bgHeartRatePhoneTimeZone];
            if ([phoneCalendar component:NSCalendarUnitMinute fromDate:receivedAt] > lastMinute.integerValue) return;
        }
        self.bgPendingHeartRateDate = receivedAt;
        self.bgHistoryPending |= BLEHistoryHeartRate;
        self.bgWatchNotificationPending |= BLEHistoryHeartRate;
        [self bgRunPendingHistory];
    } else if (bytes[0] == 0x73 && bytes[1] >= 0x02 && bytes[1] <= 0x04) {
        BLEHistoryKind kind = BLEHistorySteps;
        if (bytes[1] == 0x02) kind = BLEHistoryBP;
        else if (bytes[1] == 0x03) kind = BLEHistoryPO;
        if (kind == BLEHistoryPO) [self bgRecord:@"po_notification_received" details:@{}];
        if (self.bgHistoryBlocked & kind) {
            if (kind == BLEHistorySteps)
                [self bgStepsDiagnostic:@"queue" reason:@"The previous watch read failed. Steps can be read after a new connection." status:0];
        } else if ([self bgHistoryOptionsForKind:kind]) {
            if (kind == BLEHistorySteps) {
                if (self.bgStepsTestArmed && self.bgStepsTestDelaySeconds > 0) {
                    self.bgStepsTestTrigger = @"watch_73_04";
                    self.bgStepsTestDelayElapsed = YES;
                }
                [self bgQueueArmedStepsTest];
                if (self.bgStepsTestRunning && self.bgHistoryKind == BLEHistorySteps) {
                    self.bgHistoryRequestedByWatch = YES;
                    return; // The real notification shares the in-flight test read.
                }
            }
            self.bgHistoryPending |= kind;
            self.bgWatchNotificationPending |= kind;
            if (kind == BLEHistorySteps && !self.bgStepsTestRunning) [self bgStepsDiagnostic:@"queue" reason:nil status:0];
            if (self.bgHistoryKind == kind && self.bgHistoryIdentityStage != BLEBPIdentityIdle) {
                self.bgHistoryRequestedByWatch = YES;
            }
            [self bgRunPendingHistory];
        } else if (kind == BLEHistorySteps) {
            [self bgStepsDiagnostic:@"queue" reason:@"Background step upload is not configured." status:0];
        }
    } else if (self.bgHistoryAcceptingPackets && [self bgHistoryOptions]) {
        [self.bgHistory receivePacket:packet];
        [self bgAdvanceHistory];
    }
}

- (void)bgAdvanceHistory {
    if (self.bgHistoryWritePending || !self.bgHistoryAcceptingPackets || self.bgHistory.result == BLEHistoryReceiving) return;
    self.bgHistoryAcceptingPackets = NO;
    if (self.bgHistory.result == BLEHistoryFailed) {
        [self bgHistoryGATTFailed];
    } else if (self.bgHistory.result == BLEHistoryNextPage) {
        NSUInteger revision = self.bgHistoryRevision;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (revision == self.bgHistoryRevision && [self bgHistoryOptions]) [self bgRequestHistoryPage];
        });
    } else {
        NSDictionary *options = [self bgHistoryOptions];
        if (!options) { [self bgFinishHistory:NO]; return; }
        NSTimeZone *phoneTimeZone = self.bgHistoryKind == BLEHistoryHeartRate ?
            [self bgHeartRatePhoneTimeZone] : NSTimeZone.localTimeZone;
#if DEBUG
        if (self.bgHistoryKind == BLEHistoryPO && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
            BLEBackgroundPOHistory *history = (BLEBackgroundPOHistory *)self.bgHistory;
            NSDictionary *latest = [history latestReadingWithMetadata:options phoneTimeZone:phoneTimeZone];
            // Show only the requested sample in Debug, outside the persisted event log.
            if (latest) {
                os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT,
                    "[BLEBackground] event=po_history_latest state=background date=%{public}@ timezone=%{public}@ spo2=%{public}u",
                    latest[@"date"], latest[@"timezone"], [latest[@"readingValue"][@"spo2"] unsignedIntValue]);
            } else {
                os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT, "[BLEBackground] event=po_history_no_data state=background");
            }
        }
#endif
        NSArray *readings = [self.bgHistory readingsWithMetadata:options phoneTimeZone:phoneTimeZone];
        if (self.bgHistoryKind == BLEHistoryBP) [self bgRecord:@"bp_history_read_completed" details:@{@"count":@(readings.count)}];
        if (!readings.count) {
            if (self.bgHistoryKind == BLEHistorySteps)
                [self bgStepsDiagnostic:@"read" reason:@"The watch returned zero steps." status:0];
            [self bgFinishHistory:YES];
            return;
        }
        if (self.bgHistoryKind == BLEHistorySteps) {
            [self bgReplaceDailySteps:readings.firstObject options:options];
            return;
        }
        if (self.bgHistoryKind == BLEHistoryHeartRate) {
            [self bgUploadHeartRate:readings.firstObject options:options];
            return;
        }
        [self bgUploadHistory:readings];
    }
}

- (BOOL)bgSaveHistoryCursorForReading:(NSDictionary *)reading {
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) return NO;
    NSString *uploadSerial = [BLEBackgroundReporting serialForUpload:self.bgHistorySerial options:options];
    NSNumber *timestamp = reading[@"timestamp"];
    NSString *account = options[@"session"][@"accountId"];
    if (self.bgHistoryKind == BLEHistoryPO) {
        self.bgHistoryCursors[uploadSerial] = @{@"timestamp":timestamp, @"spo2":reading[@"payload"][@"readingValue"][@"spo2"]};
        self.bgAutomaticHistoryAccounts[account] = self.bgHistoryCursors;
        return [self.bgPOHistoryStore save:@{@"accounts":self.bgAutomaticHistoryAccounts} error:nil];
    }
    if (self.bgHistoryKind == BLEHistoryHeartRate) {
        self.bgHistoryCursors[uploadSerial] = @{@"timestamp":timestamp, @"heartRate":reading[@"payload"][@"heartRate"]};
        self.bgAutomaticHistoryAccounts[account] = self.bgHistoryCursors;
        return [self.bgHeartRateHistoryStore save:@{@"accounts":self.bgAutomaticHistoryAccounts} error:nil];
    }
    self.bgHistoryCursors[uploadSerial] = timestamp;
    return [self.bgHistoryStore save:@{@"accountId":account, @"timestamps":self.bgHistoryCursors} error:nil];
}

- (void)bgUploadHeartRate:(NSDictionary *)reading options:(NSDictionary *)options {
    NSString *uploadSerial = [BLEBackgroundReporting serialForUpload:self.bgHistorySerial options:options];
    id saved = self.bgHistoryCursors[uploadSerial];
    NSDictionary *cursor = [saved isKindOfClass:NSDictionary.class] ? saved : nil;
    NSNumber *timestamp = reading[@"timestamp"];
    NSDictionary *payload = reading[@"payload"];
    if ([timestamp unsignedIntValue] < [cursor[@"timestamp"] unsignedIntValue] ||
        ([timestamp isEqual:cursor[@"timestamp"]] && [payload[@"heartRate"] isEqual:cursor[@"heartRate"]])) {
        [self bgFinishHistory:YES];
        return;
    }

    NSDictionary *heartRate = options[@"heartRate"];
    NSDictionary *reporting = @{@"url":heartRate[@"url"], @"headers":heartRate[@"headers"], @"body":payload};
    NSUInteger revision = self.bgHistoryRevision;
    [self bgPostPayload:@{} reporting:reporting stepReplacement:NO completion:^(NSData *data, NSError *error, NSInteger status) {
        if (revision != self.bgHistoryRevision || ![self bgHistoryOptions]) return;
        BOOL duplicate = BGHeartRateDuplicate(data, status);
        BOOL success = (!error && status >= 200 && status < 300) || duplicate;
        [self bgRecord:success ? @"heart_rate_history_upload_completed" : @"heart_rate_history_upload_failed"
            details:@{@"status":@(status), @"duplicate":@(duplicate)}];
        if (success && [self bgSaveHistoryCursorForReading:reading]) [self bgFinishHistoryUpload];
        else [self bgFinishHistory:NO];
    }];
}

- (void)bgUploadHistory:(NSArray<NSDictionary *> *)readings {
    NSUInteger revision = self.bgHistoryRevision;
    NSDictionary *first = readings.firstObject;
    [self bgPostHistoryReadings:@[first] completion:^(BOOL success) {
        if (revision != self.bgHistoryRevision) return;
        if (!success) { [self bgFinishHistory:NO]; return; }
        // The probe is oldest. If the next reading has the same second, only
        // advance after the whole second has been accepted.
        if ((readings.count == 1 || ![first[@"timestamp"] isEqual:readings[1][@"timestamp"]]) &&
            ![self bgSaveHistoryCursorForReading:first]) { [self bgFinishHistory:NO]; return; }
        if (readings.count == 1) { [self bgFinishHistoryUpload]; return; }
        NSArray *remaining = [readings subarrayWithRange:NSMakeRange(1, readings.count - 1)];
        [self bgPostHistoryReadings:remaining completion:^(BOOL batchSuccess) {
            if (revision != self.bgHistoryRevision) return;
            if (batchSuccess && [self bgSaveHistoryCursorForReading:readings.lastObject]) [self bgFinishHistoryUpload];
            else [self bgFinishHistory:NO];
        }];
    }];
}

- (void)bgFinishHistoryUpload {
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) { [self bgFinishHistory:NO]; return; }
    [self bgNotifyHistoryUpload:options];
    [self bgFinishHistory:YES];
}

- (void)bgNotifyHistoryUpload:(NSDictionary *)options {
    NSDictionary *messages = options[@"uploadNotifications"];
    BOOL testUpload = self.bgHistoryKind == BLEHistorySteps && self.bgStepsTestRunning;
    if ((self.bgHistoryRequestedByWatch || testUpload) && [self bgCanPostBackgroundNotification] && [messages isKindOfClass:NSDictionary.class]) {
        NSString *key = @"steps";
        if (self.bgHistoryKind == BLEHistoryBP) key = @"bloodPressure";
        else if (self.bgHistoryKind == BLEHistoryPO) key = @"bloodOxygen";
        else if (self.bgHistoryKind == BLEHistoryHeartRate) key = @"heartRate";
        NSDictionary *message = messages[key];
        NSArray *mutedUploads = [self bgSessionNotifications][@"mutedUploads"];
        if (message && ![mutedUploads containsObject:key]) [self bgPostUploadNotification:message type:key];
    }
}

- (BOOL)bgCanPostBackgroundNotification {
    UIApplicationState appState = UIApplication.sharedApplication.applicationState;
    return appState == UIApplicationStateBackground || (appState == UIApplicationStateInactive && self.bgRecoveringAtLaunch);
}

- (NSDictionary *)bgSessionNotifications {
    return [BLEBackgroundStore canRestore:self.bgSaved now:NSDate.date.timeIntervalSince1970] ?
        self.bgSaved[@"localNotifications"] : nil;
}

- (BOOL)bgWatchDiagnosticsEnabled {
    NSDictionary *notifications = [self bgSessionNotifications];
    if (notifications) return [notifications[@"diagnosticUrionFrames"] isEqual:@YES];
    return [[self bgHistoryOptionsForKind:BLEHistoryBP][@"diagnosticWatchNotifications"] isEqual:@YES];
}

- (BOOL)bgStepDiagnosticNotificationsEnabled {
    NSNumber *enabled = [self bgSessionNotifications][@"stepDiagnostics"];
    if (enabled) return enabled.boolValue;
    return self.bgStepsTestRunning || [self bgWatchDiagnosticsEnabled];
}

- (void)bgStepsDiagnostic:(NSString *)stage reason:(NSString *)reason status:(NSInteger)status {
    [self bgStepsDiagnostic:stage reason:reason status:status evidence:nil];
}

- (void)bgStepsDiagnostic:(NSString *)stage reason:(NSString *)reason status:(NSInteger)status evidence:(NSDictionary *)evidence {
    BOOL showAlerts = [self bgStepDiagnosticNotificationsEnabled];
    if (!self.bgStepsTestRunning && !showAlerts) return;
    NSMutableDictionary *details = [NSMutableDictionary dictionaryWithDictionary:evidence ?: @{}];
    details[@"stage"] = stage;
    details[@"trigger"] = self.bgStepsTestRunning ? self.bgStepsTestTrigger : @"watch_73_04";
    if (status) details[@"status"] = @(status);
    if (reason) details[@"reason"] = reason;
    [self bgRecord:reason ? @"steps_history_stopped" : @"steps_history_progress" details:details];
    if (!reason || !showAlerts || !self.bgOwnsBluetooth || ![self bgCanPostBackgroundNotification]) return;
    NSString *body = status ? [reason stringByAppendingFormat:@" HTTP %ld.", (long)status] : reason;
    if (self.bgStepsTestRunning) body = [NSString stringWithFormat:@"Step test (%@). %@", stage, body];
    NSString *identifier = [@"BluetoothLEBackground.stepsDiagnostic." stringByAppendingString:NSUUID.UUID.UUIDString];
    [self bgPostLocalNotification:@{@"title":@"Watch steps upload (test)", @"body":body} identifier:identifier];
}

- (void)bgNotifyStepsTestStarting {
    if (![self bgStepDiagnosticNotificationsEnabled] || !self.bgOwnsBluetooth || ![self bgCanPostBackgroundNotification]) return;
    NSString *body = @"The connection-ready test triggered the step read.";
    if ([self.bgStepsTestTrigger isEqual:@"background_delay_test"]) {
        body = [NSString stringWithFormat:@"The %lu-second timer triggered the step read.", (unsigned long)self.bgStepsTestDelaySeconds];
    } else if ([self.bgStepsTestTrigger isEqual:@"watch_73_04"]) {
        body = @"A watch notification (73 04) triggered the step read.";
    }
    NSString *identifier = [@"BluetoothLEBackground.stepsTest.starting." stringByAppendingString:NSUUID.UUID.UUIDString];
    [self bgPostLocalNotification:@{@"title":@"Watch step test starting", @"body":body} identifier:identifier];
}

- (void)bgObserveWatchNotification:(NSData *)packet {
    if (packet.length != 16) return;
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] == 0x51) {
        for (NSUInteger index = 1; index < 15; index++) if (bytes[index] != 0) return;
    } else if (bytes[0] != 0x73 && bytes[0] != 0x37) return;
    if (![self bgWatchDiagnosticsEnabled]) return;

    CBPeripheral *watch = self.bgPeripheral;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.bgPeripheral != watch || !self.bgOwnsBluetooth || ![self bgCanPostBackgroundNotification] ||
            ![self bgWatchDiagnosticsEnabled]) return;
        NSMutableString *hex = [NSMutableString stringWithCapacity:47];
        const uint8_t *frame = packet.bytes;
        for (NSUInteger index = 0; index < packet.length; index++) {
            if (index) [hex appendString:@" "];
            [hex appendFormat:@"%02X", (unsigned)frame[index]];
        }
        NSString *identifier = [@"BluetoothLEBackground.watchDiagnostic." stringByAppendingString:NSUUID.UUID.UUIDString];
        [self bgPostLocalNotification:@{@"title":@"Watch notification received (test)", @"body":hex} identifier:identifier];
    });
}

- (void)bgPostUploadNotification:(NSDictionary *)message type:(NSString *)type {
    NSString *identifier = [@"BluetoothLEBackground.upload." stringByAppendingString:type];
    [self bgPostLocalNotification:message identifier:identifier];
}

- (void)bgPostLocalNotification:(NSDictionary *)message identifier:(NSString *)identifier {
    UNMutableNotificationContent *content = UNMutableNotificationContent.new;
    content.title = message[@"title"];
    content.body = message[@"body"];
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:request withCompletionHandler:nil];
}

- (void)bgPostHistoryReadings:(NSArray<NSDictionary *> *)readings completion:(void (^)(BOOL))completion {
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) { completion(NO); return; }
    NSDictionary *body = @{@"readings":[readings valueForKey:@"payload"]};
    NSDictionary *reporting = @{@"url":options[@"url"], @"headers":options[@"headers"], @"body":body};
    if (self.bgHistoryKind == BLEHistorySteps) {
        NSUInteger revision = self.bgHistoryRevision;
        [self bgPostPayload:@{} reporting:reporting stepReplacement:YES completion:^(NSData *data, NSError *error, NSInteger status) {
            if (revision != self.bgHistoryRevision) { completion(NO); return; }
            NSString *outcome = error ? nil : [BLEBackgroundSteps uploadOutcomeForStatus:status data:data];
            [self bgStepsDiagnostic:@"upload" reason:outcome ? nil : @"Could not upload the step total." status:status
                evidence:outcome ? @{@"outcome":outcome} : nil];
            completion(outcome != nil);
        }];
        return;
    }
    BOOL isBP = self.bgHistoryKind == BLEHistoryBP;
    [self bgPostPayload:@{} reporting:reporting stepReplacement:NO completion:^(NSData *data, NSError *error, NSInteger status) {
        BOOL success = !error && status > 0 && status != 401 && status != 403 &&
            BLEGlucoseUploadResult(status, data) != BLEGlucoseDeliveryFailed;
        if (isBP) [self bgRecord:success ? @"bp_history_upload_completed" : @"bp_history_upload_failed" details:@{@"count":@(readings.count), @"status":@(status)}];
        completion(success);
    }];
}

- (void)bgPost:(NSDictionary *)payload reporting:(NSDictionary *)reporting completion:(void (^)(NSError *, NSInteger))completion {
    [self bgPostPayload:payload reporting:reporting stepReplacement:NO completion:^(NSData *data, NSError *error, NSInteger status) {
        if (!error && (status < 200 || status >= 300)) error = [self bgError:[NSString stringWithFormat:@"HTTP %ld", (long)status]];
        completion(error, status);
    }];
}

- (void)bgPostPayload:(NSDictionary *)payload reporting:(NSDictionary *)reporting
    stepReplacement:(BOOL)stepReplacement completion:(void (^)(NSData *, NSError *, NSInteger))completion {
    if (![self bgRecoveryValid]) { completion(nil, [self bgError:@"Recovery session expired or disabled."], 0); return; }
    NSError *requestError;
    NSMutableURLRequest *request = [BLEBackgroundReporting requestForIncident:payload reporting:reporting
        sentAt:[NSISO8601DateFormatter.new stringFromDate:NSDate.date] appState:[self bgAppState] error:&requestError];
    if (!request) { completion(nil, requestError, 0); return; }
    [self bgSendRequest:request stepReplacement:stepReplacement completion:completion];
}

- (void)bgReplaceDailySteps:(NSDictionary *)reading options:(NSDictionary *)options {
    NSUInteger revision = self.bgHistoryRevision;
    NSDictionary *payload = reading[@"payload"];
    NSURLRequest *request = [BLEBackgroundSteps lookupForReading:payload options:options];
    [self bgStepsDiagnostic:@"lookup" reason:nil status:0];
    [self bgSendRequest:request stepReplacement:YES completion:^(NSData *data, NSError *error, NSInteger status) {
        if (revision != self.bgHistoryRevision) return;
        BOOL lookupFailed = error || status < 200 || status >= 300;
        NSArray *matches = lookupFailed ? nil : [BLEBackgroundSteps matchingRowsFromData:data reading:payload requireCompletePage:self.bgStepsTestRunning];
        if (!matches) {
            NSString *reason = lookupFailed ? @"Could not look up the existing step total." : @"The step history response was invalid or incomplete.";
            [self bgStepsDiagnostic:@"lookup" reason:reason status:status];
            [self bgFinishHistory:NO];
            return;
        }
        NSArray *readingIDs = [NSOrderedSet orderedSetWithArray:[matches valueForKey:@"readingId"]].array;
        if (self.bgStepsTestRunning) {
            self.bgStepsTestBaselineIDs = readingIDs;
            NSString *reason = readingIDs.count ? nil : @"No existing reading matched this watch at midnight.";
            [self bgStepsDiagnostic:@"lookup" reason:reason status:status evidence:@{@"matchedReadings":@(readingIDs.count)}];
            if (!readingIDs.count) {
                if (!self.bgHistoryRequestedByWatch) { [self bgFinishHistory:NO]; return; }
                // A coincident real notification still gets its ordinary first upload.
                self.bgStepsTestRunning = NO;
            }
        }
        [self bgDeleteDailySteps:readingIDs.objectEnumerator reading:reading revision:revision];
    }];
}

- (void)bgDeleteDailySteps:(NSEnumerator<NSString *> *)readingIDs reading:(NSDictionary *)reading revision:(NSUInteger)revision {
    if (revision != self.bgHistoryRevision) return;
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) { [self bgFinishHistory:NO]; return; }
    NSString *readingID = readingIDs.nextObject;
    if (!readingID) {
        [self bgPostHistoryReadings:@[reading] completion:^(BOOL success) {
            if (revision != self.bgHistoryRevision) return;
            if (!success || ![self bgHistoryOptions]) { [self bgFinishHistory:NO]; return; }
            if (self.bgStepsTestRunning) {
                [self bgNotifyHistoryUpload:options];
                [self bgVerifyStepsTest:reading[@"payload"] revision:revision];
            } else [self bgFinishHistoryUpload];
        }];
        return;
    }
    NSURLRequest *request = [BLEBackgroundSteps deleteReadingID:readingID options:options];
    [self bgSendRequest:request stepReplacement:YES completion:^(NSData *data, NSError *error, NSInteger status) {
        if (revision != self.bgHistoryRevision) return;
        BOOL failed = status < 100 || status > 599;
        // Keep the matched reading ID private. Record the HTTP status even when
        // the server declined the DELETE and replacement continues.
        NSUInteger index = [self.bgStepsTestBaselineIDs indexOfObject:request.URL.lastPathComponent];
        NSDictionary *target = self.bgStepsTestRunning && index != NSNotFound ? @{@"matchedIndex":@(index + 1)} : nil;
        [self bgStepsDiagnostic:@"delete" reason:failed ? @"No HTTP response to the step deletion." : nil status:status evidence:target];
        if (failed) {
            [self bgFinishHistory:NO];
            return;
        }
        [self bgDeleteDailySteps:readingIDs reading:reading revision:revision];
    }];
}

- (void)bgVerifyStepsTest:(NSDictionary *)payload revision:(NSUInteger)revision {
    NSDictionary *options = [self bgHistoryOptions];
    if (!options) { [self bgFinishHistory:NO]; return; }
    NSURLRequest *request = [BLEBackgroundSteps lookupForReading:payload options:options];
    [self bgSendRequest:request stepReplacement:YES completion:^(NSData *data, NSError *error, NSInteger status) {
        if (revision != self.bgHistoryRevision) return;
        if (![self bgHistoryOptions]) { [self bgFinishHistory:NO]; return; }
        NSArray *matches = error || status < 200 || status >= 300 ? nil : [BLEBackgroundSteps matchingRowsFromData:data reading:payload requireCompletePage:YES];
        NSDictionary *row = matches.firstObject;
        NSString *reason = nil;
        if (!matches) reason = @"Could not read back the complete step history.";
        else if (matches.count != 1) reason = @"Expected exactly one reading for this watch at midnight.";
        else if (![row[@"value"] isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)row[@"value"]) == CFBooleanGetTypeID() ||
            ![row[@"value"] isEqual:payload[@"readingValue"][@"steps"]]) reason = @"The saved step total differs from the watch total.";
        [self bgStepsDiagnostic:@"verify" reason:reason status:status evidence:matches ? @{@"matchedRows":@(matches.count)} : nil];
        if (!reason && [self bgStepDiagnosticNotificationsEnabled] && self.bgOwnsBluetooth && [self bgCanPostBackgroundNotification]) {
            [self bgPostLocalNotification:@{@"title":@"Step replacement verified",
                @"body":@"History returned one daily reading matching the watch total."}
                identifier:@"BluetoothLEBackground.stepsTest.verified"];
        }
        [self bgFinishHistory:reason == nil];
    }];
}

- (void)bgSendRequest:(NSURLRequest *)request stepReplacement:(BOOL)stepReplacement
    completion:(void (^)(NSData *, NSError *, NSInteger))completion {
    if (!request || ![self bgRecoveryValid]) { completion(nil, [self bgError:@"Request unavailable or recovery disabled."], 0); return; }
    __block UIBackgroundTaskIdentifier backgroundTask = UIBackgroundTaskInvalid;
    __block NSURLSessionDataTask *task;
    task = [self.bgSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self.bgRequests removeObject:task];
            if (self.bgStepRequest == task) self.bgStepRequest = nil;
            completion(data, error, status);
            if (backgroundTask != UIBackgroundTaskInvalid) {
                [UIApplication.sharedApplication endBackgroundTask:backgroundTask];
                backgroundTask = UIBackgroundTaskInvalid;
            }
        });
    }];
    [self.bgRequests addObject:task];
    if (stepReplacement) self.bgStepRequest = task;
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        backgroundTask = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"Bluetooth background request" expirationHandler:^{
            [task cancel];
            if (backgroundTask != UIBackgroundTaskInvalid) {
                [UIApplication.sharedApplication endBackgroundTask:backgroundTask];
                backgroundTask = UIBackgroundTaskInvalid;
            }
        }];
    }
    [task resume];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))completionHandler {
    // Never redirect app-supplied reporting headers to another destination.
    completionHandler(nil);
}

// All foreground operations remain the installed plugin's implementation.
// Reject late JS operations during native ownership instead of silently hanging.
- (BOOL)bgBlockCommand:(CDVInvokedUrlCommand *)command {
    BOOL armed = self.bgArmed || [self bgHasLiveReading];
    if (!self.bgOwnsBluetooth && !(armed && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground)) return NO;
    [self bgReply:command error:@"Bluetooth is owned by the native background monitor."];
    return YES;
}
#define BG_GUARD(method) - (void)method:(CDVInvokedUrlCommand *)command { if (![self bgBlockCommand:command]) [super method:command]; }
- (void)initialize:(CDVInvokedUrlCommand *)command {
    if ([self bgBlockCommand:command]) return;
    self.bgManagerInitializedInProcess = YES;
    NSMutableDictionary *options = [[command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class] mutableCopy];
    if (BGStateRestorationEnabled()) options[@"restoreKey"] = BGRestoreIdentifier;
    else [options removeObjectForKey:@"restoreKey"];
    statusReceiver = options[@"statusReceiver"] ?: @YES;
    CDVInvokedUrlCommand *initialization = [[CDVInvokedUrlCommand alloc] initWithArguments:@[options]
        callbackId:command.callbackId className:command.className methodName:command.methodName];
    // The launch bootstrap can create this manager before JavaScript arrives.
    // The parent immediately rejects initialize() for an existing unknown or
    // resetting manager, so register its callback only once state has settled.
    if (centralManager && centralManager.state != CBManagerStatePoweredOn) {
        self.bgInitializeCommand = initialization;
        if (centralManager.state != CBManagerStateUnknown && centralManager.state != CBManagerStateResetting) {
            CBCentralManager *manager = centralManager;
            NSUInteger revision = self.bgManagerStateRevision;
            [self bgAfterManagerStateSettles:^{
                if (self.bgInitializeCommand && manager == self->centralManager && revision == self.bgManagerStateRevision)
                    [self bgReportManagerState:manager];
            }];
        }
        return;
    }
    self.bgInitializeCommand = nil;
    [super initialize:initialization];
}
- (void)initializePeripheral:(CDVInvokedUrlCommand *)command {
    if (BGStateRestorationEnabled()) {
        [super initializePeripheral:command];
        return;
    }
    NSMutableDictionary *options = [[command argumentAtIndex:0 withDefault:@{} andClass:NSDictionary.class] mutableCopy];
    [options removeObjectForKey:@"restoreKey"];
    CDVInvokedUrlCommand *initialization = [[CDVInvokedUrlCommand alloc] initWithArguments:@[options]
        callbackId:command.callbackId className:command.className methodName:command.methodName];
    [super initializePeripheral:initialization];
}
- (void)startScan:(CDVInvokedUrlCommand *)command {
    if ([self bgBlockCommand:command]) return;
    self.bgForegroundScanObserved = NO;
    [super startScan:command];
    [self bgRecord:@"foreground_scan_state" details:@{@"scanning":@(centralManager.isScanning),
        @"state":@(centralManager.state), @"delegateAttached":@(centralManager.delegate == self),
        @"restoredCancellationsPending":@(self.bgRestoredToCancel.count)}];
}
BG_GUARD(stopScan)
BG_GUARD(connect)
BG_GUARD(reconnect)
BG_GUARD(disconnect)
BG_GUARD(close)
BG_GUARD(discover)
BG_GUARD(services)
BG_GUARD(characteristics)
BG_GUARD(descriptors)
BG_GUARD(read)
BG_GUARD(subscribe)
BG_GUARD(unsubscribe)
BG_GUARD(write)
BG_GUARD(writeQ)
BG_GUARD(readDescriptor)
BG_GUARD(writeDescriptor)
BG_GUARD(rssi)
#undef BG_GUARD

- (void)centralManager:(CBCentralManager *)central willRestoreState:(NSDictionary *)state {
    self.bgRestored = YES;
    self.bgRestoredScanToStop = YES;
    BOOL recover = self.bgArmed && self.bgProtocol && [self bgRecoveryValid] &&
        (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground ||
            self.bgRecoveringAtLaunch || self.bgOwnsBluetooth);
    BOOL background = self.bgRecoveringAtLaunch || UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    BOOL recoverGlucose = background && [self bgGlucoseValid];
    for (CBPeripheral *peripheral in state[CBCentralManagerRestoredStatePeripheralsKey]) {
        peripheral.delegate = self;
        BLEBackgroundJumper *jumper = [self bgJumperForIdentifier:peripheral.identifier];
        if (recover && [peripheral.identifier isEqual:self.bgDeviceID] && !self.bgPeripheral) {
            self.bgPeripheral = peripheral;
            self.bgOwnsBluetooth = YES;
            self.bgRunning = YES;
            // Bind cached characteristic objects before returning: value callbacks
            // may arrive before the next powered-on callback or JavaScript startup.
            [self bgBindCharacteristics];
        } else if (recoverGlucose && [peripheral.identifier isEqual:self.bgGlucoseID] && !self.bgGlucosePeripheral) {
            self.bgGlucosePeripheral = peripheral;
            self.bgOwnsBluetooth = YES;
            self.bgRunning = YES;
            [self bgBindGlucoseCharacteristics:peripheral];
        } else if (background && [self bgJumperValid:jumper] && jumper.serial.length && !jumper.peripheral) {
            jumper.peripheral = peripheral;
            self.bgOwnsBluetooth = YES;
            self.bgRunning = YES;
            [self bgBindJumperMeasurement:jumper];
        } else if (peripheral.state != CBPeripheralStateDisconnected) [self.bgRestoredToCancel addObject:peripheral];
    }
    [self bgCancelRestoredWork:central];
    [self bgRecord:@"state_restored" details:@{@"matchedAccessory":@(self.bgPeripheral != nil),
        @"matchedGlucose":@(self.bgGlucosePeripheral != nil), @"matchedThermometer":@(self.bgThermometer.peripheral != nil),
        @"matchedOximeter":@(self.bgOximeter.peripheral != nil)}];
    if (recover || (background && [self bgHasLiveReading])) {
        self.bgOwnsBluetooth = YES; self.bgRunning = YES;
        if (central.state == CBManagerStatePoweredOn) {
            if (self.bgPeripheral) { [self bgConnectGlucose]; [self bgConnectJumpers]; [self bgResumePeripheral]; }
            else [self bgConnect];
        }
    }
}

- (void)bgCancelRestoredWork:(CBCentralManager *)central {
    // willRestoreState precedes the powered-on callback. Commands issued while
    // state is unknown are rejected, leaving an orphan connection alive and
    // its watch unavailable to foreground advertisement scanning.
    if (central.state != CBManagerStatePoweredOn) return;
    BOOL stoppedScan = self.bgRestoredScanToStop && central.isScanning;
    self.bgRestoredScanToStop = NO;
    if (stoppedScan) [central stopScan];
    NSArray<CBPeripheral *> *peripherals = self.bgRestoredToCancel.allObjects;
    [self.bgRestoredToCancel removeAllObjects];
    for (CBPeripheral *peripheral in peripherals) {
        if (peripheral.state != CBPeripheralStateDisconnected) [central cancelPeripheralConnection:peripheral];
    }
    if (stoppedScan || peripherals.count) [self bgRecord:@"restored_work_cancellation_requested" details:@{
        @"peripheralCount":@(peripherals.count), @"stoppedScan":@(stoppedScan)}];
}

- (void)bgSaveAdvertisedHistorySerial:(NSString *)serial options:(NSDictionary *)options {
    NSMutableDictionary *history = options.mutableCopy;
    history[@"iosSerialSource"] = BGManufacturerSerialSource;
    history[@"advertisedSerial"] = serial;
    NSMutableDictionary *updated = self.bgSaved.mutableCopy;
    updated[@"urionBPHistory"] = history;
    if (![self.bgStore save:updated error:nil]) {
        [self bgRecord:@"bp_history_serial_save_failed" details:@{}];
        return;
    }
    self.bgSaved = updated;
    [self.bgObservedWatchSerials removeObjectForKey:self.bgDeviceID];
    [self bgRecord:@"bp_history_serial_saved" details:@{}];
}

- (void)bgCaptureAdvertisedHistorySerial:(NSDictionary *)advertisement forPeripheral:(CBPeripheral *)peripheral {
    NSData *manufacturerData = advertisement[CBAdvertisementDataManufacturerDataKey];
    NSString *account = self.bgSaved[@"session"][@"accountId"];
    NSUUID *identifier = peripheral.identifier;
    if (!account.length || !identifier || [self.bgSaved[@"session"][@"expiresAt"] doubleValue] <= NSDate.date.timeIntervalSince1970 ||
        ![manufacturerData isKindOfClass:NSData.class] || manufacturerData.length < 10) return;
    BOOL selected = [identifier isEqual:self.bgDeviceID];
    const uint8_t *bytes = manufacturerData.bytes;
    NSString *name = advertisement[CBAdvertisementDataLocalNameKey];
    BOOL knownFormat = bytes[0] == 0x34 && bytes[1] == 0x12 && bytes[2] == 0xfe && bytes[3] == 0xe7;
    if (!selected && !knownFormat && ![name hasPrefix:@"U19M_ZX"]) return;

    NSDictionary *options = self.bgSaved[@"urionBPHistory"];
    BOOL canPersist = selected && self.bgArmed && BGUsesManufacturerSerial(options) && [self bgRecoveryValid] &&
        [options[@"deviceId"] isEqual:identifier.UUIDString] && [options[@"session"][@"accountId"] isEqual:account];
    if (canPersist && BGValidAdvertisedSerial(options[@"advertisedSerial"])) return;

    // Match the Urion BP watch's foreground advertisement parser.
    const uint8_t *mac = bytes + 4;
    NSString *serial = [NSString stringWithFormat:@"bpw%02x%02x%02x%02x%02x%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
    if (!BGValidAdvertisedSerial(serial)) return;
    if (!self.bgObservedWatchSerials) {
        self.bgObservedWatchSerials = NSCache.new;
        self.bgObservedWatchSerials.countLimit = 16;
    }
    [self.bgObservedWatchSerials setObject:serial forKey:identifier];
    if (canPersist) {
        [self bgSaveAdvertisedHistorySerial:serial options:options];
        if (self.bgRunning) [self bgRunPendingHistory];
    }
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral advertisementData:(NSDictionary *)advertisementData RSSI:(NSNumber *)RSSI {
    if (central == centralManager && self.bgOwnsBluetooth) {
        [self bgDiscoverJumper:peripheral advertisement:advertisementData];
        return;
    }
    if (!self.bgForegroundScanObserved) {
        self.bgForegroundScanObserved = YES;
        [self bgRecord:@"foreground_scan_result" details:@{}];
    }
    if (central == centralManager) [self bgCaptureAdvertisedHistorySerial:advertisementData forPeripheral:peripheral];
    [super centralManager:central didDiscoverPeripheral:peripheral advertisementData:advertisementData RSSI:RSSI];
}

- (void)bgBindCharacteristics {
    for (CBService *service in self.bgPeripheral.services) {
        if (![service.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"serviceUuid"]]]) continue;
        for (CBCharacteristic *characteristic in service.characteristics) {
            if ([characteristic.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"notifyCharacteristicUuid"]]]) self.bgNotifyCharacteristic = characteristic;
            if ([characteristic.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"writeCharacteristicUuid"]]]) self.bgWriteCharacteristic = characteristic;
        }
    }
}

- (void)bgResumePeripheral {
    if (!self.bgRunning || ![self bgRecoveryValid]) { [self bgFailWatchConnection]; return; }
    CBPeripheral *peripheral = self.bgPeripheral;
    peripheral.delegate = self;
    if (peripheral.state == CBPeripheralStateDisconnected) { [centralManager connectPeripheral:peripheral options:nil]; return; }
    if (peripheral.state != CBPeripheralStateConnected) return; // Pending connection remains owned by Core Bluetooth.
    [self bgBindCharacteristics];
    if (!self.bgNotifyCharacteristic || !self.bgWriteCharacteristic) {
        if (self.bgDiscoveryStage) return;
        self.bgDiscoveryStage = 1;
        [peripheral discoverServices:@[[CBUUID UUIDWithString:self.bgProtocol.configuration[@"serviceUuid"]]]]; return;
    }
    if (!(self.bgNotifyCharacteristic.properties & CBCharacteristicPropertyNotify) || !(self.bgWriteCharacteristic.properties & CBCharacteristicPropertyWrite)) {
        [self bgRecord:@"gatt_failed" details:@{}]; [self bgFailWatchConnection]; return;
    }
    [self bgEnableNotifications];
}

- (void)bgEnableNotifications {
    if (self.bgNotifyCharacteristic.isNotifying) {
        self.bgConnectionFailures = 0;
        [self bgRecord:@"notifications_restored" details:@{}];
        [self bgStartInitialHistory];
    } else if (!self.bgSubscriptionPending) {
        self.bgSubscriptionPending = YES;
        [self.bgPeripheral setNotifyValue:YES forCharacteristic:self.bgNotifyCharacteristic];
    }
}

- (void)bgReportManagerState:(CBCentralManager *)central {
    if (self.bgInitializeCommand) {
        CDVInvokedUrlCommand *command = self.bgInitializeCommand;
        self.bgInitializeCommand = nil;
        [super initialize:command];
    } else [super centralManagerDidUpdateState:central];
    [self bgReplyManagerReady];
}

- (void)bgAfterManagerStateSettles:(void (^)(void))completion {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), completion);
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    [self bgRecord:@"bluetooth_state_changed" details:@{@"state":@(central.state)}];
    NSUInteger revision = ++self.bgManagerStateRevision;
    if (central.state == CBManagerStatePoweredOn) {
        [self bgCancelRestoredWork:central];
        [self bgReportManagerState:central];
    }
    else if (central.state != CBManagerStateUnknown && central.state != CBManagerStateResetting) {
        // A newly created manager can report powered-off immediately before
        // powered-on. Do not fail the foreground promise on that stale state.
        [self bgAfterManagerStateSettles:^{
            if (revision == self.bgManagerStateRevision && central == self->centralManager)
                [self bgReportManagerState:central];
        }];
    }
    if (self.bgRunning && central.state == CBManagerStatePoweredOn && self.bgDisconnecting.count == 0) {
        [self bgConnectGlucose];
        [self bgConnectJumpers];
        if (!self.bgPeripheral) [self bgConnect];
        else if (!self.bgWatchFailed && self.bgPeripheral.state == CBPeripheralStateConnected) [self bgResumePeripheral];
        else if (!self.bgWatchFailed && self.bgPeripheral.state == CBPeripheralStateDisconnected) [central connectPeripheral:self.bgPeripheral options:nil];
    }
    if (self.bgOwnsBluetooth && central.state != CBManagerStatePoweredOn) {
        [self bgRecord:@"bluetooth_unavailable" details:@{}];
        self.bgDiscoveryStage = 0;
        self.bgSubscriptionPending = NO;
        self.bgNotifyCharacteristic = nil;
        self.bgWriteCharacteristic = nil;
        [self bgResetHistoryConnection];
        [self bgCompleteWrite:[self bgError:@"Bluetooth became unavailable."]];
        // Powered-off/reset managers can omit individual disconnect callbacks.
        // Retain ownership while armed, but do not retain a stale peripheral
        // that would prevent reconnection on the next powered-on callback.
        if (central.state == CBManagerStatePoweredOff || central.state == CBManagerStateResetting ||
            central.state == CBManagerStateUnauthorized || central.state == CBManagerStateUnsupported) {
            self.bgPeripheral = nil;
            self.bgJumperScanning = NO;
            [self bgResetGlucoseConnection];
            for (BLEBackgroundJumper *jumper in [self bgJumpers]) [self bgResetJumperConnection:jumper];
            [self.bgDisconnecting removeAllObjects];
            [self bgEndHandoffTime];
            if (!self.bgRunning) [self bgFinishStop];
        }
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (peripheral == self.bgGlucosePeripheral) { [self bgResumeGlucose:peripheral]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) { [self bgResumeJumper:jumper]; return; }
    if (peripheral == self.bgPeripheral && self.bgOwnsBluetooth) {
        if (!self.bgRunning || self.bgWatchFailed) { [central cancelPeripheralConnection:peripheral]; return; }
        [self bgRecord:@"device_connected" details:@{}];
        [self bgResumePeripheral];
        return;
    }
    [super centralManager:central didConnectPeripheral:peripheral];
    if ([self.bgDisconnecting containsObject:peripheral.identifier]) [central cancelPeripheralConnection:peripheral];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) { [self bgGlucoseDisconnected]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) { [self bgJumperDisconnected:jumper]; return; }
    if (peripheral == self.bgPeripheral && self.bgOwnsBluetooth) {
        self.bgConnectionFailures++;
        if (self.bgConnectionFailures >= [self.bgProtocol.configuration[@"maxConnectionFailures"] ?: @3 unsignedIntegerValue]) {
            self.bgWatchFailed = YES;
            if (![self bgHasLiveReading]) self.bgRunning = NO;
            [self bgRecord:@"connection_retry_limit" details:@{}];
        }
    }
    if ((peripheral == self.bgPeripheral && self.bgOwnsBluetooth) || [self.bgDisconnecting containsObject:peripheral.identifier])
        [self centralManager:central didDisconnectPeripheral:peripheral error:error];
    else [super centralManager:central didFailToConnectPeripheral:peripheral error:error];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) { [self bgGlucoseDisconnected]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) { [self bgJumperDisconnected:jumper]; return; }
    if (peripheral == self.bgPeripheral && self.bgOwnsBluetooth) {
        [self bgRecord:@"device_disconnected" details:error ? @{@"error":error.localizedDescription} : @{}];
        self.bgDiscoveryStage = 0;
        self.bgSubscriptionPending = NO;
        self.bgNotifyCharacteristic = nil;
        self.bgWriteCharacteristic = nil;
        [self bgResetHistoryConnection];
        [self bgCompleteWrite:[self bgError:@"Device disconnected."]];
        self.bgPeripheral = nil;
        if (self.bgRunning && (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground || self.bgRecoveringAtLaunch)) [self bgConnect];
        else [self bgFinishStop];
        return;
    }
    [super centralManager:central didDisconnectPeripheral:peripheral error:error];
    if ([self.bgDisconnecting containsObject:peripheral.identifier]) {
        [self.bgDisconnecting removeObject:peripheral.identifier];
        if (self.bgDisconnecting.count == 0) {
            if (self.bgRunning) [self bgConnect]; else [self bgFinishStop];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) { [self bgDiscoverGlucoseCharacteristics:peripheral error:error]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) { [self bgDiscoverJumperCharacteristics:jumper error:error]; return; }
    if (peripheral != self.bgPeripheral || !self.bgOwnsBluetooth) { [super peripheral:peripheral didDiscoverServices:error]; return; }
    if (!self.bgRunning || self.bgWatchFailed) return;
    if (self.bgHistoryIdentityStage == BLEBPIdentityService) {
        CBService *service = [self bgHistoryIdentityService];
        if (!error && service) [self bgDiscoverHistoryIdentity:service];
        else [self bgHistoryGATTFailed];
        return;
    }
    if (self.bgDiscoveryStage != 1) return;
    for (CBService *service in peripheral.services) {
        if ([service.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"serviceUuid"]]] && !error) {
            if (self.bgDiscoveryStage == 2) return;
            self.bgDiscoveryStage = 2;
            [peripheral discoverCharacteristics:@[[CBUUID UUIDWithString:self.bgProtocol.configuration[@"notifyCharacteristicUuid"]], [CBUUID UUIDWithString:self.bgProtocol.configuration[@"writeCharacteristicUuid"]]] forService:service]; return;
        }
    }
    [self bgRecord:@"gatt_failed" details:@{@"error":error.localizedDescription ?: @"Configured service missing"}];
    [self bgFailWatchConnection];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) { [self bgGlucoseCharacteristics:service error:error]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) {
        if (!self.bgRunning || ![self bgJumperValid:jumper] || jumper.measurement ||
            !jumper.servicesPending || ![self bgJumperMeasurementUUID:service jumper:jumper]) return;
        jumper.servicesPending--;
        if (!error) [self bgBindJumperMeasurement:jumper];
        if (jumper.measurement) [self bgEnableJumperNotifications:jumper];
        else if (!jumper.servicesPending) [self bgDisconnectJumper:jumper];
        return;
    }
    if (peripheral != self.bgPeripheral || !self.bgOwnsBluetooth) { [super peripheral:peripheral didDiscoverCharacteristicsForService:service error:error]; return; }
    if (!self.bgRunning || self.bgWatchFailed) return;
    if (self.bgHistoryIdentityStage == BLEBPIdentityCharacteristic && [service.UUID isEqual:[CBUUID UUIDWithString:@"180A"]]) {
        if (error || ![self bgReadHistoryIdentity:service]) [self bgHistoryGATTFailed];
        return;
    }
    if (![service.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"serviceUuid"]]]) return;
    for (CBCharacteristic *characteristic in service.characteristics) {
        if ([characteristic.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"notifyCharacteristicUuid"]]]) self.bgNotifyCharacteristic = characteristic;
        if ([characteristic.UUID isEqual:[CBUUID UUIDWithString:self.bgProtocol.configuration[@"writeCharacteristicUuid"]]]) self.bgWriteCharacteristic = characteristic;
    }
    if (error || !(self.bgNotifyCharacteristic.properties & CBCharacteristicPropertyNotify) || !(self.bgWriteCharacteristic.properties & CBCharacteristicPropertyWrite)) {
        [self bgRecord:@"gatt_failed" details:@{@"error":error.localizedDescription ?: @"Configured notify/write characteristics missing"}];
        [self bgFailWatchConnection]; return;
    }
    self.bgDiscoveryStage = 0;
    [self bgEnableNotifications];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) {
        self.bgGlucoseSubscribing = NO;
        if (error || !characteristic.isNotifying) [self bgDisconnectGlucose];
        else [self bgRecord:@"glucose_notifications_enabled" details:@{}];
        return;
    }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) {
        if (!self.bgRunning || ![self bgJumperValid:jumper] || characteristic != jumper.measurement) return;
        jumper.subscribing = NO;
        if (error || !characteristic.isNotifying) [self bgDisconnectJumper:jumper];
        else [self bgRecord:[[self bgReadingEventPrefix:jumper] stringByAppendingString:@"notifications_enabled"] details:@{}];
        return;
    }
    if (peripheral != self.bgPeripheral || !self.bgOwnsBluetooth) { [super peripheral:peripheral didUpdateNotificationStateForCharacteristic:characteristic error:error]; return; }
    if (!self.bgRunning || self.bgWatchFailed || characteristic != self.bgNotifyCharacteristic) return;
    self.bgSubscriptionPending = NO;
    [self bgRecord:(!error && characteristic.isNotifying) ? @"notifications_enabled" : @"notifications_failed" details:error ? @{@"error":error.localizedDescription} : @{}];
    if (!error && characteristic.isNotifying) {
        self.bgConnectionFailures = 0;
        [self bgStartInitialHistory];
    } else [self bgFailWatchConnection];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) { [self bgGlucoseValue:characteristic error:error]; return; }
    BLEBackgroundJumper *jumper = [self bgJumperForPeripheral:peripheral];
    if (jumper) {
        if (!error && self.bgRunning && [self bgJumperValid:jumper] && characteristic == jumper.measurement) {
            if (jumper.oximeter) [self bgOximeterSample:characteristic.value];
            else [self bgUploadLiveReading:BLETemperatureReading(characteristic.value, jumper.serial,
                jumper.options, NSDate.date, NSTimeZone.localTimeZone) jumper:jumper];
        }
        return;
    }
    if (peripheral != self.bgPeripheral || !self.bgOwnsBluetooth) { [super peripheral:peripheral didUpdateValueForCharacteristic:characteristic error:error]; return; }
    if (!self.bgRunning || self.bgWatchFailed) return;
    if (self.bgHistoryIdentityStage == BLEBPIdentityRead && characteristic == self.bgHistoryIdentityCharacteristic) {
        self.bgHistorySerial = error ? nil : [BLEBackgroundBPHistory serialFromSystemID:characteristic.value];
        if (!self.bgHistorySerial) { [self bgHistoryGATTFailed]; return; }
        self.bgHistoryIdentityStage = BLEBPIdentityIdle;
        self.bgHistoryIdentityCharacteristic = nil;
        [self bgBeginHistoryRead];
        return;
    }
    if (error || characteristic != self.bgNotifyCharacteristic || !characteristic.isNotifying) return;
    if (![self bgRecoveryValid]) {
        self.bgArmed = NO; [self.bgStore invalidate:nil];
        [self bgRecord:@"recovery_expired" details:@{}]; [self bgFailWatchConnection]; return;
    }
    NSDictionary *context = @{@"receivedAt":[NSISO8601DateFormatter.new stringFromDate:NSDate.date], @"receivedAppState":[self bgAppState], @"deviceId":self.bgDeviceID.UUIDString};
    [self.bgProtocol receiveData:characteristic.value atTime:NSProcessInfo.processInfo.systemUptime context:context];
}

- (void)peripheral:(CBPeripheral *)peripheral didWriteValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (peripheral == self.bgGlucosePeripheral) {
        if (self.bgRunning && self.bgGlucoseClockPending && characteristic == self.bgGlucoseClock) [self bgFinishGlucoseClock:error == nil];
        return;
    }
    if ([self bgJumperForPeripheral:peripheral]) return;
    if (peripheral != self.bgPeripheral || !self.bgOwnsBluetooth) { [super peripheral:peripheral didWriteValueForCharacteristic:characteristic error:error]; return; }
    if (characteristic == self.bgWriteCharacteristic) [self bgCompleteWrite:error];
}

- (void)onReset {
    if (!self.bgOwnsBluetooth) [super onReset];
}

- (void)dispose {
    // The process-wide native owner survives webview teardown. A deliberate stop
    // or account invalidation, not WebView lifecycle, disarms recovery.
    self.commandDelegate = nil;
    self.webView = nil;
    self.viewController = nil;
}
@end
