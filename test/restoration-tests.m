#import "BLEBackgroundPlugin.h"
#import "BLEBackgroundBPHistory.h"
#import "BLEBackgroundPOHistory.h"
#import "BLEBackgroundStore.h"
#import <objc/runtime.h>

static NSUInteger checks;
extern NSUInteger MockForegroundStateCallbacks;
extern NSUInteger MockForegroundInitializeCalls;
extern CBManagerState MockForegroundInitializeState;
extern NSUInteger MockForegroundDiscoveries;
extern NSDictionary *MockForegroundInitializeOptions;
extern NSDictionary *MockPeripheralInitializeOptions;
static void check(BOOL condition, NSString *message) { checks++; if (!condition) { NSLog(@"FAIL: %@", message); exit(1); } }
@class BLEBackgroundJumper;
@interface BLEBackgroundPlugin (Testing)
+ (instancetype)sharedPlugin;
- (BOOL)bgInstallConfiguration:(NSDictionary *)configuration error:(NSError **)error;
- (NSDictionary *)bgStatus;
- (void)bgEnterForeground;
- (void)bgEnterBackground;
- (void)bgCreateManager;
- (void)bgRecord:(NSString *)event details:(NSDictionary *)details;
- (void)bgPost:(NSDictionary *)incident reporting:(NSDictionary *)reporting completion:(void (^)(NSError *, NSInteger))completion;
- (void)bgSendRequest:(NSURLRequest *)request stepReplacement:(BOOL)stepReplacement
    completion:(void (^)(NSData *, NSError *, NSInteger))completion;
- (void)bgPrepareJumpers;
- (void)bgUploadLiveReading:(NSDictionary *)reading jumper:(BLEBackgroundJumper *)jumper;
- (void)bgScheduleOximeterQuietPeriod:(dispatch_block_t)completion;
@end
@interface MemoryStore : BLEBackgroundStore
@property(nonatomic) NSDictionary *state;
@property(nonatomic) BOOL fail;
@end
@implementation MemoryStore
- (NSDictionary *)load:(NSError **)error { return self.state; }
- (BOOL)save:(NSDictionary *)state error:(NSError **)error { if (self.fail) return NO; self.state = [NSJSONSerialization JSONObjectWithData:[NSJSONSerialization dataWithJSONObject:state options:0 error:nil] options:0 error:nil]; return YES; }
- (BOOL)invalidate:(NSError **)error { self.state = nil; return YES; }
@end
@interface FakeCharacteristic : NSObject
@property(nonatomic) CBUUID *UUID;
@property(nonatomic) CBCharacteristicProperties properties;
@property(nonatomic, getter=isNotifying) BOOL notifying;
@property(nonatomic) NSData *value;
@end
@implementation FakeCharacteristic @end
@interface FakeService : NSObject
@property(nonatomic) CBUUID *UUID;
@property(nonatomic) NSArray *characteristics;
@end
@implementation FakeService @end
@interface FakePeripheral : NSObject
@property(nonatomic) NSUUID *identifier;
@property(nonatomic) CBPeripheralState state;
@property(nonatomic) id delegate;
@property(nonatomic) NSArray *services;
@property(nonatomic) NSUInteger discoveries;
@property(nonatomic) NSUInteger characteristicDiscoveries;
@property(nonatomic) NSUInteger subscriptions;
@property(nonatomic) NSMutableArray *writes;
@property(nonatomic) FakeCharacteristic *lastRead;
@property(nonatomic) CBCharacteristic *lastWritten;
@end
@implementation FakePeripheral
- (void)discoverServices:(NSArray *)services { self.discoveries++; }
- (void)discoverCharacteristics:(NSArray *)characteristics forService:(CBService *)service { self.characteristicDiscoveries++; }
- (void)setNotifyValue:(BOOL)value forCharacteristic:(FakeCharacteristic *)characteristic { self.subscriptions++; }
- (NSUInteger)maximumWriteValueLengthForType:(CBCharacteristicWriteType)type { return 512; }
- (void)writeValue:(NSData *)value forCharacteristic:(CBCharacteristic *)characteristic type:(CBCharacteristicWriteType)type { self.lastWritten = characteristic; [self.writes addObject:value]; }
- (void)readValueForCharacteristic:(FakeCharacteristic *)characteristic { self.lastRead = characteristic; }
@end
@interface FakeCentral : NSObject
@property(nonatomic) id delegate;
@property(nonatomic) BOOL deferDisconnect;
@property(nonatomic) CBManagerState state;
@property(nonatomic, getter=isScanning) BOOL scanning;
@property(nonatomic) NSUInteger cancellations;
@property(nonatomic) NSUInteger prematureCommands;
@property(nonatomic) NSUInteger connects;
@property(nonatomic) NSArray *cached;
@property(nonatomic) NSArray<CBUUID *> *scanServices;
@end
@implementation FakeCentral
- (void)scanForPeripheralsWithServices:(NSArray<CBUUID *> *)services options:(NSDictionary *)options {
    self.scanning = YES;
    self.scanServices = services;
}
- (void)stopScan { if (self.state != CBManagerStatePoweredOn) { self.prematureCommands++; return; } self.scanning = NO; }
- (void)cancelPeripheralConnection:(FakePeripheral *)peripheral {
    if (self.state != CBManagerStatePoweredOn) { self.prematureCommands++; return; }
    self.cancellations++; peripheral.state = self.deferDisconnect ? CBPeripheralStateDisconnecting : CBPeripheralStateDisconnected;
}
- (void)connectPeripheral:(FakePeripheral *)peripheral options:(NSDictionary *)options { self.connects++; peripheral.state = CBPeripheralStateConnecting; }
- (NSArray *)retrievePeripheralsWithIdentifiers:(NSArray *)identifiers { return self.cached ?: @[]; }
@end
@interface FakeLiveUploadTask : NSObject
- (void)resume;
@end
@implementation FakeLiveUploadTask
- (void)resume {}
@end

@interface FakeLiveUploadSession : NSObject
@property(nonatomic) NSURLRequest *request;
@property(nonatomic, copy) void (^reply)(NSData *, NSURLResponse *, NSError *);
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completion;
@end
@implementation FakeLiveUploadSession
- (id)dataTaskWithRequest:(NSURLRequest *)request completionHandler:(void (^)(NSData *, NSURLResponse *, NSError *))completion {
    self.request = request;
    self.reply = completion;
    return FakeLiveUploadTask.new;
}
@end

@interface TestPlugin : BLEBackgroundPlugin
@property(nonatomic) NSMutableArray *testEvents;
@property(nonatomic) NSMutableArray *posts;
@property(nonatomic) BOOL httpFailure;
@property(nonatomic) BOOL deferIncidentReply;
@property(nonatomic, copy) void (^incidentReply)(NSError *, NSInteger);
@property(nonatomic) NSMutableArray *historyPosts;
@property(nonatomic) NSMutableArray<NSNumber *> *historyStatuses;
@property(nonatomic, copy) void (^historyReply)(NSData *, NSError *, NSInteger);
@property(nonatomic) BOOL deferHistoryReply;
@property(nonatomic) FakeLiveUploadSession *historySession;
@property(nonatomic) NSMutableArray<NSURLRequest *> *stepRequests;
@property(nonatomic) NSMutableArray<NSURLRequest *> *heartRateRequests;
@property(nonatomic) NSDate *heartRateNotificationTime;
@property(nonatomic) NSTimeZone *heartRatePhoneTimeZone;
@property(nonatomic, copy) void (^heartRateReply)(NSData *, NSError *, NSInteger);
@property(nonatomic) NSMutableArray<NSDictionary *> *stepRows;
@property(nonatomic) BOOL failStepLookup;
@property(nonatomic) BOOL failStepDelete;
@property(nonatomic) BOOL failStepPost;
@property(nonatomic) NSNumber *secondDeleteStatus;
@property(nonatomic) NSInteger stepPostStatus;
@property(nonatomic) NSString *stepPostBody;
@property(nonatomic, copy) dispatch_block_t stepTimer;
@property(nonatomic) NSUInteger stepTimerSeconds;
@property(nonatomic) BOOL deferStepLookup;
@property(nonatomic) BOOL deferStepVerification;
@property(nonatomic, copy) void (^stepLookupReply)(NSData *, NSError *, NSInteger);
@property(nonatomic) NSMutableArray<NSDictionary *> *uploadNotifications;
@property(nonatomic) NSMutableArray<NSDictionary *> *watchDiagnostics;
@property(nonatomic) NSMutableArray<NSDictionary *> *temperatureReadings;
@property(nonatomic) NSMutableArray<NSDictionary *> *oximeterReadings;
@property(nonatomic, copy) dispatch_block_t oximeterQuietCompletion;
@property(nonatomic) FakeCentral *recreatedManager;
@property(nonatomic) NSUInteger managerCreations;
@property(nonatomic, copy) void (^settledState)(void);
- (void)prepare:(NSDictionary *)saved store:(MemoryStore *)store central:(FakeCentral *)central;
- (BOOL)hasManager;
- (void)addForegroundPeripheral:(FakePeripheral *)peripheral;
@end
static TestPlugin *launchPlugin;
@implementation TestPlugin
+ (instancetype)sharedPlugin { return launchPlugin; }
- (void)prepare:(NSDictionary *)saved store:(MemoryStore *)store central:(FakeCentral *)central {
    [self bgPrepareJumpers];
    self.testEvents = [NSMutableArray array]; self.posts = [NSMutableArray array];
    self.historyPosts = [NSMutableArray array]; self.historyStatuses = [NSMutableArray array];
    self.stepRequests = [NSMutableArray array];
    self.heartRateRequests = [NSMutableArray array];
    self.uploadNotifications = [NSMutableArray array];
    self.watchDiagnostics = [NSMutableArray array];
    [self setValue:store forKey:@"bgStore"];
    [self setValue:MemoryStore.new forKey:@"bgStepsTestStore"];
    [self setValue:saved.mutableCopy forKey:@"bgSaved"];
    [self setValue:[NSMutableSet set] forKey:@"bgDisconnecting"];
    [self setValue:[NSMutableSet set] forKey:@"bgRestoredToCancel"];
    [self setValue:[NSMutableArray array] forKey:@"bgStopCallbacks"];
    [self setValue:[NSMutableArray array] forKey:@"bgManagerCallbacks"];
    [self setValue:[NSMutableArray array] forKey:@"bgEvents"];
    [self setValue:@(UIBackgroundTaskInvalid) forKey:@"bgBackgroundTask"];
    centralManager = (id)central; connections = [NSMutableDictionary dictionary];
    NSError *error;
    BOOL valid = [BLEBackgroundStore canRestore:saved now:NSDate.date.timeIntervalSince1970];
    if (valid) check([self bgInstallConfiguration:saved[@"configuration"] error:&error], @"valid recovered engine");
    [self setValue:@(valid) forKey:@"bgArmed"];
}
- (BOOL)hasManager { return centralManager != nil; }
- (void)addForegroundPeripheral:(FakePeripheral *)peripheral { connections[peripheral.identifier] = @{@"peripheral":peripheral}; }
- (void)bgCreateManager {
    if (centralManager) return;
    self.managerCreations++;
    self.recreatedManager = [FakeCentral new];
    self.recreatedManager.state = CBManagerStateUnknown;
    centralManager = (id)self.recreatedManager;
}
- (void)bgRecord:(NSString *)event details:(NSDictionary *)details { [self.testEvents addObject:@{@"event":event, @"details":details}]; }
- (void)bgUploadLiveReading:(NSDictionary *)reading jumper:(BLEBackgroundJumper *)jumper {
    if ((id)jumper == [self valueForKey:@"bgOximeter"] && self.oximeterReadings) {
        if (reading) [self.oximeterReadings addObject:reading];
    } else if ((id)jumper == [self valueForKey:@"bgThermometer"] && self.temperatureReadings) {
        if (reading) [self.temperatureReadings addObject:reading];
    } else [super bgUploadLiveReading:reading jumper:jumper];
}
- (void)bgScheduleOximeterQuietPeriod:(dispatch_block_t)completion {
    if (self.oximeterReadings) self.oximeterQuietCompletion = completion;
    else [super bgScheduleOximeterQuietPeriod:completion];
}
- (void)bgAfterManagerStateSettles:(void (^)(void))completion { self.settledState = completion; }
- (NSDate *)bgHeartRateNotificationTime { return self.heartRateNotificationTime ?: NSDate.date; }
- (NSTimeZone *)bgHeartRatePhoneTimeZone { return self.heartRatePhoneTimeZone ?: NSTimeZone.localTimeZone; }
- (void)bgAfterStepsTestDelay:(NSUInteger)seconds completion:(dispatch_block_t)completion {
    self.stepTimerSeconds = seconds;
    self.stepTimer = completion;
}
- (void)bgPost:(NSDictionary *)incident reporting:(NSDictionary *)reporting completion:(void (^)(NSError *, NSInteger))completion {
    [self.posts addObject:incident];
    if (self.deferIncidentReply) { self.incidentReply = completion; return; }
    completion(self.httpFailure ? [NSError errorWithDomain:@"MockHTTP" code:503 userInfo:nil] : nil, self.httpFailure ? 503 : 200);
}
- (void)bgSendRequest:(NSURLRequest *)request stepReplacement:(BOOL)stepReplacement
    completion:(void (^)(NSData *, NSError *, NSInteger))completion {
    if (!stepReplacement && [request.URL.path isEqual:@"/reading"]) {
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
        [self.historyPosts addObject:body];
        if (self.historySession) {
            [super bgSendRequest:request stepReplacement:NO completion:completion];
            return;
        }
        if (self.deferHistoryReply) { self.historyReply = completion; return; }
        NSInteger status = self.historyStatuses.count ? self.historyStatuses.firstObject.integerValue : 200;
        if (self.historyStatuses.count) [self.historyStatuses removeObjectAtIndex:0];
        completion(nil, nil, status);
        return;
    }
    if ([request.URL.path isEqual:@"/heart-rate"]) {
        check(!stepReplacement, @"heart-rate upload uses the standard request transport");
        [self.heartRateRequests addObject:request];
        self.heartRateReply = completion;
        return;
    }
    check(stepReplacement, @"step REST calls stay in the optional workflow");
    [self.stepRequests addObject:request];
    if ([request.HTTPMethod isEqual:@"GET"]) {
        BOOL verifying = [[self.stepRequests valueForKey:@"HTTPMethod"] containsObject:@"POST"];
        if (self.deferStepLookup || (verifying && self.deferStepVerification)) { self.stepLookupReply = completion; return; }
        if (self.failStepLookup) {
            completion(nil, [NSError errorWithDomain:@"MockHTTP" code:503 userInfo:nil], 503);
            return;
        }
        NSURLComponents *url = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
        NSString *date = nil;
        for (NSURLQueryItem *item in url.queryItems) {
            if ([item.name isEqual:@"start_date"]) date = item.value;
        }
        check(date.length > 0, @"step lookup uses the upload midnight");
        if (!self.stepRows) self.stepRows = [@[
            @{@"date":date, @"deviceSerial":@"bpwcbbf612f15f3", @"readingId":@"matching", @"value":@124},
            @{@"date":date, @"deviceSerial":@"other-serial", @"readingId":@"other-device"},
            @{@"date":@"2000-01-01T00:00:00Z", @"deviceSerial":@"bpwcbbf612f15f3", @"readingId":@"other-day"}
        ] mutableCopy];
        if (self.secondDeleteStatus && !verifying)
            [self.stepRows addObject:@{@"date":date, @"deviceSerial":@"bpwcbbf612f15f3", @"readingId":@"second"}];
        NSDictionary *response = @{@"data":self.stepRows};
        completion([NSJSONSerialization dataWithJSONObject:response options:0 error:NULL], nil, 200);
    } else if ([request.HTTPMethod isEqual:@"DELETE"]) {
        NSInteger status = [request.URL.lastPathComponent isEqual:@"second"] ? self.secondDeleteStatus.integerValue : 204;
        if (self.failStepDelete) status = 0;
        NSError *error = status == 0 ? [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil] : nil;
        if (status == 204) {
            for (NSDictionary *row in self.stepRows.copy)
                if ([row[@"readingId"] isEqual:request.URL.lastPathComponent]) [self.stepRows removeObject:row];
        }
        completion(nil, error, status);
    } else {
        if (!self.failStepPost && !self.stepPostBody) {
            NSDictionary *body = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:NULL];
            NSDictionary *reading = [body[@"readings"] firstObject];
            [self.stepRows addObject:@{@"date":reading[@"date"], @"deviceSerial":reading[@"serial"],
                @"readingId":@"new-reading", @"value":reading[@"readingValue"][@"steps"]}];
        }
        NSInteger status = self.stepPostStatus ?: 204;
        completion([self.stepPostBody dataUsingEncoding:NSUTF8StringEncoding], nil, self.failStepPost ? 503 : status);
    }
}
- (void)bgPostUploadNotification:(NSDictionary *)message type:(NSString *)type {
    [self.uploadNotifications addObject:@{@"type":type, @"message":message}];
}
- (void)bgPostLocalNotification:(NSDictionary *)message identifier:(NSString *)identifier {
    FakePeripheral *watch = [self valueForKey:@"bgPeripheral"];
    [self.watchDiagnostics addObject:@{@"identifier":identifier, @"message":message, @"writesAtAlert":@(watch.writes.count)}];
}
@end
static NSDictionary *savedState(void) {
    NSDictionary *scope = @{@"accountId":@"synthetic-patient", @"expiresAt":@4000000000};
    NSDictionary *config = @{@"deviceId":@"00000000-0000-4000-8000-000000000001", @"serviceUuid":@"AB00",
        @"notifyCharacteristicUuid":@"AB01", @"writeCharacteristicUuid":@"AB02", @"packetLength":@8, @"checksum":@"sum8",
        @"rules":@[@{@"id":@"event", @"match":@{@"offset":@0, @"bytes":@[@0x42]}, @"acknowledgement":@{@"mode":@"echo", @"maxAttempts":@3}}],
        @"reporting":@{@"url":@"https://example.invalid/test"}, @"restoration":scope};
    return @{@"armed":@YES, @"session":scope, @"configuration":config};
}
static FakePeripheral *peripheral(BOOL subscribed) {
    FakeCharacteristic *notify = [FakeCharacteristic new]; notify.UUID = [CBUUID UUIDWithString:@"AB01"]; notify.properties = CBCharacteristicPropertyNotify; notify.notifying = subscribed;
    uint8_t bytes[] = {0x42, 0, 0, 0, 0, 0, 0, 0x42}; notify.value = [NSData dataWithBytes:bytes length:8];
    FakeCharacteristic *write = [FakeCharacteristic new]; write.UUID = [CBUUID UUIDWithString:@"AB02"]; write.properties = CBCharacteristicPropertyWrite;
    FakeService *service = [FakeService new]; service.UUID = [CBUUID UUIDWithString:@"AB00"]; service.characteristics = @[notify, write];
    FakePeripheral *device = [FakePeripheral new]; device.identifier = [[NSUUID alloc] initWithUUIDString:savedState()[@"configuration"][@"deviceId"]];
    device.state = CBPeripheralStateConnected; device.services = @[service]; device.writes = [NSMutableArray array]; return device;
}
static FakeCentral *central(void) { FakeCentral *central = [FakeCentral new]; central.state = CBManagerStatePoweredOn; central.scanning = YES; return central; }
static void restore(TestPlugin *plugin, FakeCentral *central, FakePeripheral *peripheral) {
    [plugin centralManager:(id)central willRestoreState:@{CBCentralManagerRestoredStatePeripheralsKey:@[peripheral]}];
}
static void receive(TestPlugin *plugin, FakePeripheral *device) {
    [plugin peripheral:(id)device didUpdateValueForCharacteristic:((FakeService *)device.services[0]).characteristics[0] error:nil];
}

static NSData *bpPacket(uint8_t command, uint32_t timestamp, uint8_t systolic) {
    uint8_t bytes[16] = {command, timestamp & 0xff, (timestamp >> 8) & 0xff, (timestamp >> 16) & 0xff, timestamp >> 24,
        systolic ? 75 : 0, systolic, systolic ? 81 : 0};
    for (NSUInteger i = 0; i < 15; i++) bytes[15] += bytes[i];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static NSDictionary *historyState(void) {
    NSMutableDictionary *state = savedState().mutableCopy;
    NSMutableDictionary *configuration = [state[@"configuration"] mutableCopy];
    configuration[@"packetLength"] = @16;
    state[@"configuration"] = configuration;
    state[@"urionBPHistory"] = @{@"deviceId":configuration[@"deviceId"], @"session":state[@"session"],
        @"url":@"https://example.invalid/reading", @"headers":@{@"X-Auth-Token":@"mock-token"},
        @"device":@"bp-device", @"readingType":@"bp-reading", @"source":@"app-source"};
    return state;
}

static void notifyHistory(TestPlugin *plugin, FakePeripheral *device, NSData *data) {
    FakeCharacteristic *notify = ((FakeService *)device.services[0]).characteristics[0];
    notify.value = data;
    receive(plugin, device);
}

static void testWatchDiagnostics(void) {
    for (NSNumber *enabled in @[@NO, @YES]) {
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        NSMutableDictionary *state = historyState().mutableCopy;
        NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
        options[@"diagnosticWatchNotifications"] = enabled;
        state[@"urionBPHistory"] = options;
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        TestPlugin *plugin = [TestPlugin new];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        restore(plugin, manager, device);

        NSMutableData *changed = [bpPacket(0x73, 4, 0) mutableCopy];
        ((uint8_t *)changed.mutableBytes)[15] = 0;
        notifyHistory(plugin, device, [changed subdataWithRange:NSMakeRange(0, 8)]);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(plugin.watchDiagnostics.count == 0, @"partial characteristic value does not alert");
        NSMutableData *bundle = [changed subdataWithRange:NSMakeRange(8, 8)].mutableCopy;
        [bundle appendData:bpPacket(0x14, 102, 115)];
        [bundle appendData:bpPacket(0x51, 0, 0)];
        [bundle appendData:bpPacket(0x51, 1, 0)];
        notifyHistory(plugin, device, bundle);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(plugin.historyPosts.count == 0 && plugin.watchDiagnostics.count == (enabled.boolValue ? 2 : 0),
            @"opt-in alerts display only watch frames without requiring a read or upload");
        if (enabled.boolValue) {
            NSDictionary *diagnostic = plugin.watchDiagnostics.firstObject;
            check([diagnostic[@"message"][@"title"] isEqual:@"Watch notification received (test)"] &&
                [diagnostic[@"message"][@"body"] isEqual:@"73 04 00 00 00 00 00 00 00 00 00 00 00 00 00 00"],
                @"the iOS diagnostic shows the whole frame including the invalid checksum");
            check(![diagnostic[@"identifier"] isEqual:plugin.watchDiagnostics.lastObject[@"identifier"]] &&
                [plugin.watchDiagnostics.lastObject[@"message"][@"body"] hasPrefix:@"51 00 "],
                @"the bundled empty SOS gets its own notification");
        }
        notifyHistory(plugin, device, bpPacket(0x37, 0, 0));
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(plugin.watchDiagnostics.count == (enabled.boolValue ? 2 : 0), @"queued diagnostics are suppressed after foregrounding");
    }
}

static void testBackgroundSOSAlerts(void) {
    for (NSNumber *status in @[@201, @503, @500, @0]) {
        NSMutableDictionary *state = savedState().mutableCopy;
        NSMutableDictionary *configuration = [state[@"configuration"] mutableCopy];
        configuration[@"packetLength"] = @16;
        configuration[@"rules"] = @[@{@"id":@"sos", @"match":@{@"offset":@0, @"bytes":@[@0x51]},
            @"acknowledgement":@{@"mode":@"echo"}}];
        state[@"configuration"] = configuration;
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        TestPlugin *plugin = [TestPlugin new];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        NSMutableDictionary *session = [state[@"session"] mutableCopy];
        NSDictionary *unavailable = @{@"title":@"Watch SOS", @"body":@"SOS alert sent but service is not yet available"};
        session[@"localNotifications"] = @{@"diagnosticUrionFrames":@YES,
            @"incidentDelivery":@{@"title":@"Watch SOS sent", @"body":@"The server received the SOS report from your watch."},
            @"incidentDeliveryUnavailable":unavailable};
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        CDVInvokedUrlCommand *setSession = [[CDVInvokedUrlCommand alloc] initWithArguments:@[session]
            callbackId:@"setSession" className:@"BluetoothLePlugin" methodName:@"backgroundSetSession"];
        [plugin backgroundSetSession:setSession];
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        restore(plugin, manager, device);
        plugin.deferIncidentReply = YES;
        notifyHistory(plugin, device, bpPacket(0x51, 0, 0));
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(device.writes.count == 1 && [device.writes.firstObject isEqualToData:bpPacket(0x51, 0, 0)] &&
            plugin.posts.count == 1, @"SOS ACK and POST still work without configured history");
        check(plugin.watchDiagnostics.count == 1 && [plugin.watchDiagnostics.firstObject[@"message"][@"body"] hasPrefix:@"51 00 "],
            @"raw SOS receipt appears before HTTP completion");
        void (^reply)(NSError *, NSInteger) = plugin.incidentReply;
        plugin.incidentReply = nil;
        NSError *error = status.integerValue == 201 ? nil : [NSError errorWithDomain:@"MockHTTP" code:status.integerValue userInfo:nil];
        reply(error, status.integerValue);
        BOOL showDeliveryAlert = status.integerValue == 201 || status.integerValue == 503;
        check(plugin.watchDiagnostics.count == (showDeliveryAlert ? 2 : 1), @"only 2xx and 503 produce a delivery alert");
        if (!error) check([plugin.watchDiagnostics.lastObject[@"message"][@"title"] isEqual:@"Watch SOS sent"],
            @"SOS success alert uses the configured message");
        if (status.integerValue == 503) check([plugin.watchDiagnostics.lastObject[@"message"] isEqual:unavailable] &&
            [plugin.testEvents.lastObject[@"event"] isEqual:@"delivery_failed"],
            @"HTTP 503 shows the unavailable message and is still recorded as a failed delivery");
    }
}

static NSData *stepPacket(uint8_t index) {
    uint8_t bytes[16] = {7, index, 0, 0x26, 0x12, 0x02, 0, 0x10, 0xb8, 0, 168, 0, 0, 0x0c, 0x30, 0};
    if (index == 1) bytes[14] = 1;
    for (NSUInteger offset = 0; offset < 15; offset++) bytes[15] += bytes[offset];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static CDVInvokedUrlCommand *stepsCommand(NSDictionary *argument) {
    return [[CDVInvokedUrlCommand alloc] initWithArguments:@[argument] callbackId:@"test" className:@"BluetoothLePlugin" methodName:@"test"];
}

static FakeCharacteristic *addWatchIdentity(FakePeripheral *device) {
    FakeCharacteristic *systemID = [FakeCharacteristic new];
    systemID.UUID = [CBUUID UUIDWithString:@"2A23"]; systemID.properties = CBCharacteristicPropertyRead;
    uint8_t identity[] = {0xf3, 0x15, 0x2f, 0, 0, 0x61, 0xbf, 0xcb};
    systemID.value = [NSData dataWithBytes:identity length:sizeof(identity)];
    FakeService *information = [FakeService new];
    information.UUID = [CBUUID UUIDWithString:@"180A"]; information.characteristics = @[systemID];
    device.services = [device.services arrayByAddingObject:information];
    return systemID;
}

static void testConnectionReadySteps(void) {
    NSTimeZone *previousZone = NSTimeZone.defaultTimeZone;
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"Asia/Manila"]];
    for (NSString *mode in @[@"success", @"overlap", @"off", @"wrongAccount", @"suspend", @"disconnect", @"logout",
        @"noBaseline", @"overlapNoBaseline", @"deleteFailure", @"verifyFailure", @"staleValue", @"duplicate", @"partialPage", @"handoff",
        @"delay", @"delayBeforeReady", @"delayWatch", @"delayCancel",
        @"relaunched", @"delayRelaunched", @"relaunchedInactive", @"relaunchedExpired", @"relaunchedForeground", @"relaunchedWrongSession"]) {
        NSMutableDictionary *state = historyState().mutableCopy;
        NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
        options[@"steps"] = @{@"readingType":@"step-reading", @"historyUrl":@"https://example.invalid/history",
            @"historyHeaders":@{@"X-Auth-Token":@"lookup-token"}};
        options[@"uploadNotifications"] = @{@"steps":@{@"title":@"Uploaded", @"body":@"Steps uploaded"}};
        state[@"urionBPHistory"] = options;
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(NO);
        FakeCharacteristic *systemID = addWatchIdentity(device);
        manager.cached = @[device];
        MemoryStore *store = MemoryStore.new;
        MemoryStore *testStore = MemoryStore.new;
        TestPlugin *plugin = TestPlugin.new;
        [plugin prepare:state store:store central:manager];
        [plugin setValue:testStore forKey:@"bgStepsTestStore"];
        [plugin setValue:MemoryStore.new forKey:@"bgHistoryStore"];
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        if (![mode isEqual:@"off"]) {
            NSDictionary *session = [mode isEqual:@"wrongAccount"] ? @{@"accountId":@"other"} : state[@"session"];
            NSMutableDictionary *arm = session.mutableCopy;
            if ([mode hasPrefix:@"delay"]) arm[@"delaySeconds"] = @60;
            [plugin backgroundArmUrionStepsTest:stepsCommand(arm)];
            check(store.state == nil && testStore.state == nil && device.writes.count == 0 && manager.connects == 0,
                @"arming alone does not persist anything or use Bluetooth");
        }
        if ([mode isEqual:@"suspend"]) [plugin backgroundStop:stepsCommand(@{@"disarm":@NO})];
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        [plugin bgEnterBackground];
        if ([mode hasPrefix:@"delay"]) check(plugin.stepTimer && plugin.stepTimerSeconds == 60, @"one-minute timer is scheduled on background entry");
        if ([[mode lowercaseString] containsString:@"relaunched"]) {
            check(testStore.state != nil && device.state == CBPeripheralStateConnecting,
                @"the one-shot is saved before Core Bluetooth can relaunch the app");
            NSMutableDictionary *savedTest = testStore.state.mutableCopy;
            NSTimeInterval now = NSDate.date.timeIntervalSince1970;
            if ([mode isEqual:@"delayRelaunched"]) savedTest[@"due"] = @(now + 20);
            if ([mode isEqual:@"relaunchedExpired"]) savedTest[@"expiresAt"] = @(now - 1);
            if ([mode isEqual:@"relaunchedWrongSession"]) savedTest[@"session"] = @{@"accountId":@"other"};
            testStore.state = savedTest;
            plugin.stepTimer = nil;
            plugin = TestPlugin.new;
            [plugin prepare:state store:store central:manager];
            [plugin setValue:MemoryStore.new forKey:@"bgHistoryStore"];
            [plugin setValue:testStore forKey:@"bgStepsTestStore"];
            launchPlugin = plugin;
            if ([mode isEqual:@"relaunchedForeground"]) UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
            if ([mode isEqual:@"relaunchedInactive"]) UIApplication.sharedApplication.applicationState = UIApplicationStateInactive;
            [TestPlugin restoreAtLaunch:nil];
            launchPlugin = nil;
            if ([mode isEqual:@"relaunchedForeground"]) {
                check(!testStore.state && device.writes.count == 0, @"a direct foreground launch clears the pending one-shot");
                continue;
            }
            restore(plugin, manager, device);
            if ([mode isEqual:@"delayRelaunched"]) check(plugin.stepTimer && plugin.stepTimerSeconds == 20,
                @"the background relaunch waits the remainder of the original minute");
        }
        if ([mode isEqual:@"delayBeforeReady"]) plugin.stepTimer();
        device.state = CBPeripheralStateConnected;
        [plugin centralManager:(id)manager didConnectPeripheral:(id)device];
        check(device.writes.count == 0 && device.subscriptions == 1, @"test waits for native subscription");
        FakeCharacteristic *notify = ((FakeService *)device.services[0]).characteristics[0];
        FakeCharacteristic *write = ((FakeService *)device.services[0]).characteristics[1];
        notify.notifying = YES;
        NSString *serial = @"bpwcbbf612f15f3";
        [plugin peripheral:(id)device didUpdateNotificationStateForCharacteristic:(id)notify error:nil];
        [plugin peripheral:(id)device didUpdateNotificationStateForCharacteristic:(id)notify error:nil];
        check(device.lastRead == systemID, @"native reader requests the watch System ID");
        [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
        check(plugin.watchDiagnostics.count == 0, @"arming and starting BP do not announce a step read");
        if ([mode isEqual:@"relaunched"]) check(testStore.state != nil, @"the request stays recoverable while BP uses the queue");
        if ([mode isEqual:@"disconnect"] || [mode isEqual:@"logout"]) {
            if ([mode isEqual:@"disconnect"]) {
                device.state = CBPeripheralStateDisconnected;
                [plugin centralManager:(id)manager didDisconnectPeripheral:(id)device error:nil];
                device.state = CBPeripheralStateConnected;
                [plugin centralManager:(id)manager didConnectPeripheral:(id)device];
                [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
            } else [plugin backgroundSetSession:stepsCommand(@{})];
        }
        BOOL overlap = [mode isEqual:@"overlap"] || [mode isEqual:@"overlapNoBaseline"] || [mode isEqual:@"delayWatch"];
        if (overlap) notifyHistory(plugin, device, bpPacket(0x73, 4, 0));
        notifyHistory(plugin, device, bpPacket(0x14, UINT32_MAX, 0));
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        if ([mode isEqual:@"delayCancel"]) {
            [plugin bgEnterForeground];
            plugin.stepTimer();
            check(device.writes.count == 1 && !plugin.stepRequests.count && plugin.watchDiagnostics.count == 0,
                @"foreground handoff invalidates a waiting timer without a start alert");
            continue;
        }
        if ([mode isEqual:@"delay"] || [mode isEqual:@"delayRelaunched"]) {
            check(device.writes.count == 1 && !plugin.stepRequests.count && plugin.watchDiagnostics.count == 0,
                @"ready watch waits for timer before announcing or requesting steps");
            plugin.stepTimer();
        }
        if ([mode isEqual:@"relaunchedInactive"]) {
            check(device.writes.count == 1 && plugin.watchDiagnostics.count == 0, @"an inactive launch waits to enter the background");
            UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
            [plugin bgEnterBackground];
        }
        if ([mode isEqual:@"delayWatch"]) plugin.stepTimer();
        if ([@[@"off", @"wrongAccount", @"suspend", @"disconnect", @"logout", @"relaunchedExpired", @"relaunchedWrongSession"] containsObject:mode]) {
            check(![device.writes containsObject:bpPacket(7, 0, 0)] && !plugin.stepRequests.count &&
                plugin.watchDiagnostics.count == 0 && !testStore.state,
                @"no step read or start alert after cancellation or without valid opt-in");
            continue;
        }
        check(device.writes.count == 2 && [device.writes.lastObject isEqual:bpPacket(7, 0, 0)], @"test uses one serialized day-zero read behind BP");
        NSString *startBody = @"The connection-ready test triggered the step read.";
        if ([mode hasPrefix:@"delay"]) startBody = @"The 60-second timer triggered the step read.";
        if ([mode isEqual:@"delayWatch"]) startBody = @"A watch notification (73 04) triggered the step read.";
        NSDictionary *startAlert = plugin.watchDiagnostics.firstObject;
        check(plugin.watchDiagnostics.count == 1 && [startAlert[@"writesAtAlert"] isEqual:@1] &&
            [startAlert[@"message"] isEqual:@{@"title":@"Watch step test starting", @"body":startBody}],
            @"one trigger-specific notification is submitted immediately before the 0x07 write");
        check(!testStore.state, @"consumption removes the saved request before a later relaunch can replay it");
        if (overlap) notifyHistory(plugin, device, bpPacket(0x73, 4, 0));
        BOOL empty = [mode isEqual:@"noBaseline"] || [mode isEqual:@"overlapNoBaseline"];
        NSString *midnight = @"2026-12-01T16:00:00.000000Z";
        plugin.stepRows = [@[
            @{@"date":@"2026-12-01T16:00:00.000001Z", @"deviceSerial":serial, @"readingId":@"off-by-microsecond"},
            @{@"date":midnight, @"deviceSerial":@"other", @"readingId":@"other-watch"}
        ] mutableCopy];
        if (!empty) [plugin.stepRows addObject:@{@"date":midnight, @"deviceSerial":serial, @"readingId":@"old", @"value":@100}];
        plugin.failStepDelete = [mode isEqual:@"deleteFailure"];
        plugin.deferStepLookup = [mode isEqual:@"handoff"];
        plugin.deferStepVerification = [@[@"verifyFailure", @"staleValue", @"duplicate", @"partialPage"] containsObject:mode];
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        notifyHistory(plugin, device, stepPacket(0));
        notifyHistory(plugin, device, stepPacket(1));
        if ([mode isEqual:@"handoff"]) {
            [plugin bgEnterForeground];
            plugin.stepLookupReply([NSJSONSerialization dataWithJSONObject:@{@"data":plugin.stepRows} options:0 error:NULL], nil, 200);
            plugin.stepLookupReply = nil;
        }
        NSArray *methods = [plugin.stepRequests valueForKey:@"HTTPMethod"];
        if ([mode isEqual:@"handoff"] || [mode isEqual:@"noBaseline"]) {
            check([methods isEqual:@[@"GET"]], @"a cancelled or missing baseline cannot trigger a test mutation");
            continue;
        }
        if ([mode isEqual:@"overlapNoBaseline"]) {
            check([methods isEqual:@[@"GET", @"POST"]] && plugin.uploadNotifications.count == 1, @"real first-of-day upload survives a missing test baseline");
            continue;
        }
        check([plugin.stepRequests[1].URL.path isEqual:@"/reading/old"], @"DELETE targets the exact matched reading ID");
        if (plugin.failStepDelete) {
            check([methods isEqual:@[@"GET", @"DELETE"]] && [plugin.testEvents.lastObject[@"details"][@"stage"] isEqual:@"delete"] &&
                !plugin.testEvents.lastObject[@"details"][@"status"], @"test stops after DELETE without a response");
            continue;
        }
        check([methods isEqual:@[@"GET", @"DELETE", @"POST", @"GET"]] && [plugin.stepRequests.firstObject.URL isEqual:plugin.stepRequests.lastObject.URL],
            @"one replacement followed by a read-only lookup at the same instant");
        NSMutableDictionary *query = [NSMutableDictionary dictionary];
        for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:plugin.stepRequests.firstObject.URL resolvingAgainstBaseURL:NO].queryItems)
            query[item.name] = item.value;
        check([query[@"metric"] isEqual:@"Activity Steps"] && [query[@"start_date"] isEqual:@"2026-12-01T16:00:00.000Z"] &&
            [query[@"end_date"] isEqual:query[@"start_date"]] && [[plugin.stepRequests.firstObject valueForHTTPHeaderField:@"X-Auth-Token"] isEqual:@"lookup-token"] &&
            [[plugin.stepRequests[1] valueForHTTPHeaderField:@"X-Auth-Token"] isEqual:@"mock-token"], @"real requests use watch midnight and the host's distinct headers");
        check(plugin.uploadNotifications.count == 1 && plugin.stepRows.count == 3 &&
            [plugin.stepRows.lastObject[@"value"] isEqual:@4280] && [plugin.stepRows.lastObject[@"date"] isEqual:@"2026-12-01T16:00:00.000Z"],
            @"server model contains the updated midnight total and preserves unrelated rows");
        if (plugin.deferStepVerification) {
            NSInteger status = 200;
            NSError *error = nil;
            NSMutableDictionary *row = [plugin.stepRows.lastObject mutableCopy];
            if ([mode isEqual:@"verifyFailure"]) {
                status = 503;
                error = [NSError errorWithDomain:@"MockHTTP" code:status userInfo:nil];
            } else if ([mode isEqual:@"staleValue"]) row[@"value"] = @100;
            else if ([mode isEqual:@"duplicate"]) [plugin.stepRows addObject:row];
            [plugin.stepRows replaceObjectAtIndex:plugin.stepRows.count - 1 withObject:row];
            NSMutableDictionary *response = [@{@"data":plugin.stepRows} mutableCopy];
            if ([mode isEqual:@"partialPage"]) response[@"meta"] = @{@"total":@(plugin.stepRows.count + 1)};
            plugin.stepLookupReply([NSJSONSerialization dataWithJSONObject:response options:0 error:NULL], error, status);
            plugin.stepLookupReply = nil;
            check([plugin.testEvents.lastObject[@"event"] isEqual:@"steps_history_stopped"] &&
                [plugin.testEvents.lastObject[@"details"][@"stage"] isEqual:@"verify"] &&
                [plugin.testEvents.lastObject[@"details"][@"status"] isEqual:@(status)] &&
                ![[plugin.watchDiagnostics valueForKeyPath:@"message.title"] containsObject:@"Step replacement verified"],
                @"readback failure cannot confirm replacement or repeat mutations");
            continue;
        }
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(plugin.watchDiagnostics.count == 2, @"one start and one verification alert even when triggers overlap");
        NSString *trigger = @"background_connection_ready_test";
        if ([mode hasPrefix:@"delay"]) trigger = @"background_delay_test";
        if ([mode isEqual:@"delayWatch"]) trigger = @"watch_73_04";
        check(device.writes.count == 2 && [plugin.testEvents.lastObject[@"details"][@"stage"] isEqual:@"verify"] &&
            [plugin.testEvents.lastObject[@"details"][@"trigger"] isEqual:trigger] &&
            [plugin.testEvents.lastObject[@"details"][@"matchedRows"] isEqual:@1], @"test verifies the result without queuing a second read");
        check([plugin.watchDiagnostics.lastObject[@"message"][@"title"] isEqual:@"Step replacement verified"],
            @"readback confirmation works independently of raw frame diagnostics");
        if ([mode isEqual:@"success"]) {
            NSArray *details = [plugin.testEvents valueForKey:@"details"];
            check([details containsObject:@{@"stage":@"lookup", @"trigger":@"background_connection_ready_test", @"status":@200, @"matchedReadings":@1}] &&
                [details containsObject:@{@"stage":@"delete", @"trigger":@"background_connection_ready_test", @"status":@204, @"matchedIndex":@1}],
                @"diagnostics correlate the actual DELETE to its baseline match");
            [plugin bgEnterForeground];
            [plugin centralManager:(id)manager didDisconnectPeripheral:(id)device error:nil];
            [plugin bgEnterBackground];
            device.state = CBPeripheralStateConnected;
            [plugin centralManager:(id)manager didConnectPeripheral:(id)device];
            [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
            notifyHistory(plugin, device, bpPacket(0x14, UINT32_MAX, 0));
            [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
            check(device.writes.count == 3 && plugin.stepRequests.count == 4, @"a second background visit runs only its normal BP history");
        }
    }
    [NSTimeZone setDefaultTimeZone:previousZone];
}

static void testBackgroundSteps(void) {
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    for (NSString *mode in @[@"disabled", @"success", @"lookupFailure", @"deleteFailure", @"postFailure", @"handoff",
        @"second400Duplicate", @"mixedErrors", @"secondNoResponse"]) {
        NSMutableDictionary *state = historyState().mutableCopy;
        state[@"localNotifications"] = @{@"diagnosticUrionFrames":@YES};
        if (![mode isEqual:@"disabled"]) {
            NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
            options[@"steps"] = @{@"readingType":@"steps-reading", @"historyUrl":@"https://example.invalid/history",
                @"historyHeaders":@{@"x-auth-token":@"mock-token", @"App-Client-Key":@"mock-client"}};
            options[@"uploadNotifications"] = @{@"steps":@{@"title":@"Watch upload", @"body":@"Steps uploaded"}};
            state[@"urionBPHistory"] = options;
        }
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        FakeCharacteristic *systemID = addWatchIdentity(device);
        TestPlugin *plugin = [TestPlugin new];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        [plugin setValue:[MemoryStore new] forKey:@"bgHistoryStore"];
        plugin.failStepLookup = [mode isEqual:@"lookupFailure"];
        plugin.failStepDelete = [mode isEqual:@"deleteFailure"];
        plugin.failStepPost = [mode isEqual:@"postFailure"];
        plugin.deferStepLookup = [mode isEqual:@"handoff"];
        if ([mode isEqual:@"second400Duplicate"] || [mode isEqual:@"mixedErrors"]) {
            plugin.secondDeleteStatus = @400;
            plugin.stepPostStatus = [mode isEqual:@"mixedErrors"] ? 200 : 409;
            NSArray *errors = [mode isEqual:@"mixedErrors"] ? @[@{@"error":@"duplicate_reading"}, @{@"error":@"invalid"}] : @[@{@"error":@"duplicate_reading"}];
            NSData *json = [NSJSONSerialization dataWithJSONObject:@{@"rawResponse":@{@"errorFound":errors}} options:0 error:nil];
            plugin.stepPostBody = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
        }
        if ([mode isEqual:@"secondNoResponse"]) plugin.secondDeleteStatus = @0;
        restore(plugin, manager, device);
        [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
        FakeCharacteristic *write = ((FakeService *)device.services[0]).characteristics[1];
        NSData *changed = bpPacket(0x73, 4, 0);
        notifyHistory(plugin, device, [changed subdataWithRange:NSMakeRange(0, 8)]);
        NSMutableData *bundle = [changed subdataWithRange:NSMakeRange(8, 8)].mutableCopy;
        [bundle appendData:changed];
        [bundle appendData:bpPacket(0x14, UINT32_MAX, 0)];
        notifyHistory(plugin, device, bundle);
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        if ([mode isEqual:@"disabled"]) {
            check(device.writes.count == 1 && plugin.stepRequests.count == 0, @"native steps require explicit opt-in");
            check([[plugin.watchDiagnostics valueForKeyPath:@"message.body"] containsObject:@"Background step upload is not configured."],
                @"with diagnostics enabled, a valid trigger reports missing step configuration");
            continue;
        }
        check(device.writes.count == 2 && [device.writes.lastObject isEqualToData:bpPacket(0x07, 0, 0)],
            @"fragmented repeated steps notifications queue one day-zero request behind BP");
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        notifyHistory(plugin, device, stepPacket(1));
        check(plugin.stepRequests.count == 0, @"step lookup waits for both frames");
        notifyHistory(plugin, device, stepPacket(0));
        check([plugin.stepRequests.firstObject.HTTPMethod isEqual:@"GET"] &&
            [[plugin.stepRequests.firstObject valueForHTTPHeaderField:@"App-Client-Key"] isEqual:@"mock-client"],
            @"native step lookup uses its configured headers");
        if ([mode isEqual:@"handoff"]) {
            [plugin bgEnterForeground];
            plugin.stepLookupReply([@"{\"data\":[]}" dataUsingEncoding:NSUTF8StringEncoding], nil, 200);
            plugin.stepLookupReply = nil;
            check(plugin.stepRequests.count == 1 && plugin.historyPosts.count == 0, @"stale step lookup cannot delete or post after handoff");
        } else if (plugin.secondDeleteStatus) {
            NSArray *methods = [plugin.stepRequests valueForKey:@"HTTPMethod"];
            NSArray *expected = plugin.secondDeleteStatus.integerValue ? @[@"GET",@"DELETE",@"DELETE",@"POST"] : @[@"GET",@"DELETE",@"DELETE"];
            check([methods isEqual:expected] && [plugin.stepRequests[1].URL.lastPathComponent isEqual:@"matching"] &&
                [plugin.stepRequests[2].URL.lastPathComponent isEqual:@"second"], @"two matched deletes continue on HTTP 400 and stop on a missing response");
            if ([mode isEqual:@"second400Duplicate"]) check([plugin.testEvents.lastObject[@"details"][@"outcome"] isEqual:@"duplicate_reading"],
                @"duplicate acknowledgement from an HTTP error body is recorded");
        } else if (plugin.failStepLookup) {
            check(plugin.stepRequests.count == 1, @"failed lookup cannot delete or upload");
            check([[plugin.watchDiagnostics valueForKeyPath:@"message.body"] containsObject:@"Could not look up the existing step total. HTTP 503."],
                @"lookup diagnostics show the HTTP status");
        } else {
            check(plugin.stepRequests.count >= 2 && [plugin.stepRequests[1].HTTPMethod isEqual:@"DELETE"] &&
                [plugin.stepRequests[1].URL.lastPathComponent isEqual:@"matching"], @"delete uses exact timestamp and matching serial");
            check(plugin.stepRequests.count == ([mode isEqual:@"deleteFailure"] ? 2 : 3), @"post follows successful deletion only");
            if ([mode isEqual:@"success"]) {
                NSDictionary *posted = [NSJSONSerialization JSONObjectWithData:plugin.stepRequests.lastObject.HTTPBody options:0 error:NULL];
                NSDictionary *reading = [posted[@"readings"] firstObject];
                check([reading[@"readingType"] isEqual:@"steps-reading"] && [reading[@"value"] isEqual:@[@4280, @65704, @3120]],
                    @"native upload uses the opted-in step type and paired summary values");
            } else {
                NSString *reason = plugin.failStepDelete ? @"No HTTP response to the step deletion." :
                    @"Could not upload the step total. HTTP 503.";
                check([[plugin.watchDiagnostics valueForKeyPath:@"message.body"] containsObject:reason],
                    @"step diagnostics distinguish deletion from upload failure");
            }
        }
        NSArray *expectedNotifications = ([mode isEqual:@"success"] || [mode isEqual:@"second400Duplicate"]) ? @[
            @{@"type":@"steps", @"message":@{@"title":@"Watch upload", @"body":@"Steps uploaded"}}
        ] : @[];
        check([plugin.uploadNotifications isEqualToArray:expectedNotifications], @"steps confirm only a completed background upload");
        check(![[plugin.watchDiagnostics valueForKeyPath:@"message.title"] containsObject:@"Watch step test starting"],
            @"routine watch notifications do not announce a test read");
    }
}

static void testHistoryPackets(void) {
    BLEBackgroundBPHistory *history = [[BLEBackgroundBPHistory alloc] initWithSerial:@"bpw123" afterTimestamp:1];
    NSData *request = [history beginPage];
    const uint8_t *bytes = request.bytes;
    check(request.length == 16 && bytes[0] == 0x14 && bytes[5] == 0 && bytes[6] == 50 && bytes[15] == 0x46,
        @"history requests 50 records with computed sum8");
    for (uint32_t timestamp = 52; timestamp >= 3; timestamp--) [history receivePacket:bpPacket(0x14, timestamp, 115)];
    check(history.result == BLEHistoryNextPage, @"a full page continues even without a sentinel");
    request = [history beginPage]; bytes = request.bytes;
    check(bytes[1] == 3 && bytes[5] == 1 && bytes[15] == 0x4a, @"next request uses the oldest timestamp and backward direction");
    for (uint32_t timestamp = 3; timestamp >= 1; timestamp--) [history receivePacket:bpPacket(0x14, timestamp, 115)];
    check(history.result == BLEHistoryReceiving, @"drain the page when reaching the saved timestamp");
    [history receivePacket:bpPacket(0x14, UINT32_MAX, 0)];
    NSArray *readings = [history readingsWithMetadata:historyState()[@"urionBPHistory"] phoneTimeZone:NSTimeZone.localTimeZone];
    check(readings.count == 51 && [readings.firstObject[@"timestamp"] isEqual:@2] &&
        [readings.lastObject[@"timestamp"] isEqual:@52], @"inclusive overlap is deduplicated and the cutoff is exclusive");
    history = [[BLEBackgroundBPHistory alloc] initWithSerial:@"bpw123" afterTimestamp:0];
    [history beginPage]; [history receivePacket:bpPacket(0x94, 0, 0)];
    check(history.result == BLEHistoryFailed, @"protocol error ends the read");
}

static void testHistoryTimeZones(void) {
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    // Expected upload dates match the foreground parser in each phone time zone.
    NSArray<NSArray<NSString *> *> *cases = @[
        @[@"Asia/Manila", @"2026-01-15T01:00:00Z", @"2026-01-15T01:00:00.000Z"],
        @[@"America/Los_Angeles", @"2026-01-15T01:00:00Z", @"2026-01-15T17:00:00.000Z"],
        @[@"America/Los_Angeles", @"2026-07-15T01:00:00Z", @"2026-07-15T16:00:00.000Z"],
        @[@"America/Los_Angeles", @"2026-03-07T18:30:00Z", @"2026-03-08T10:30:00.000Z"],
        @[@"America/Los_Angeles", @"2026-10-31T17:30:00Z", @"2026-11-01T08:30:00.000Z"]
    ];
    for (NSArray<NSString *> *example in cases) {
        NSTimeZone *phoneTimeZone = [NSTimeZone timeZoneWithName:example[0]];
        uint32_t timestamp = (uint32_t)[formatter dateFromString:example[1]].timeIntervalSince1970;
        BLEBackgroundBPHistory *history = [[BLEBackgroundBPHistory alloc] initWithSerial:@"bpw123" afterTimestamp:0];
        [history beginPage];
        [history receivePacket:bpPacket(0x14, timestamp, 115)];
        [history receivePacket:bpPacket(0x14, UINT32_MAX, 0)];
        NSDictionary *reading = [history readingsWithMetadata:historyState()[@"urionBPHistory"] phoneTimeZone:phoneTimeZone].firstObject;
        check([reading[@"payload"][@"date"] isEqual:example[2]] && [reading[@"payload"][@"timezone"] isEqual:example[0]],
            [NSString stringWithFormat:@"upload date matches the foreground for %@ at %@", example[0], example[1]]);
        check([reading[@"timestamp"] isEqual:@(timestamp)], @"time zone correction preserves the raw timestamp for upload tracking");
    }
}

static void testAdvertisedHistorySerial(void) {
    NSMutableDictionary *state = historyState().mutableCopy;
    NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
    options[@"iosSerialSource"] = @"manufacturerData";
    options[@"serialPrefix"] = @"smtest";
    state[@"urionBPHistory"] = options;

    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    FakeCentral *manager = central();
    FakePeripheral *watch = peripheral(YES);
    TestPlugin *plugin = TestPlugin.new;
    [plugin prepare:state store:MemoryStore.new central:manager];
    restore(plugin, manager, watch);
    check(watch.discoveries == 0 && !watch.lastRead && watch.writes.count == 0 &&
        [plugin.testEvents.lastObject[@"event"] isEqual:@"bp_history_serial_missing"],
        @"advertisement mode waits for a serial without reading System ID");
    notifyHistory(plugin, watch, bpPacket(0x73, 2, 0));
    check(watch.writes.count == 0 && plugin.historyPosts.count == 0, @"BP waits for an advertised serial");
    notifyHistory(plugin, watch, bpPacket(0x42, 0, 0));
    check(watch.writes.count == 1 && ((const uint8_t *)[watch.writes[0] bytes])[0] == 0x42 && plugin.posts.count == 1,
        @"missing BP identity leaves SOS acknowledgement and delivery working");

    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    manager = central();
    watch = peripheral(YES);
    MemoryStore *store = MemoryStore.new;
    plugin = TestPlugin.new;
    [plugin prepare:state store:store central:manager];
    uint8_t bytes[] = {0x34, 0x12, 0xfe, 0xe7, 0xcb, 0xbf, 0x61, 0x2f, 0x15, 0xf3};
    NSDictionary *advertisement = @{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:bytes length:sizeof(bytes)]};
    FakePeripheral *other = peripheral(YES);
    other.identifier = NSUUID.UUID;
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)other advertisementData:advertisement RSSI:@(-50)];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch
        advertisementData:@{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:bytes length:9]} RSSI:@(-50)];
    check(store.state == nil, @"short advertisements and other peripherals cannot set the serial");
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:advertisement RSSI:@(-50)];
    NSString *serial = @"bpwcbbf612f15f3";
    check([store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial],
        @"captures the MAC in foreground byte order and persists it for the selected watch");

    NSMutableDictionary *refreshedSession = [state[@"session"] mutableCopy];
    refreshedSession[@"expiresAt"] = @4000000001;
    [plugin backgroundSetSession:stepsCommand(refreshedSession)];
    options[@"session"] = refreshedSession;
    [plugin backgroundSetUrionBPHistory:stepsCommand(options)];
    check([store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial] &&
        [store.state[@"urionBPHistory"][@"serialPrefix"] isEqual:@"smtest"] &&
        [store.state[@"urionBPHistory"][@"session"] isEqual:refreshedSession],
        @"refreshing the same account and watch credentials retains the observed serial");

    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    manager = central();
    watch = peripheral(YES);
    plugin = TestPlugin.new;
    [plugin prepare:store.state store:store central:manager];
    MemoryStore *historyStore = MemoryStore.new;
    [plugin setValue:historyStore forKey:@"bgHistoryStore"];
    restore(plugin, manager, watch);
    check(watch.discoveries == 0 && !watch.lastRead && watch.writes.count == 1 &&
        ((const uint8_t *)[watch.writes[0] bytes])[0] == 0x14,
        @"a relaunched plugin requests BP history without System ID or a fresh advertisement");
    notifyHistory(plugin, watch, bpPacket(0x14, 102, 115));
    notifyHistory(plugin, watch, bpPacket(0x14, UINT32_MAX, 0));
    [plugin peripheral:(id)watch didWriteValueForCharacteristic:((FakeService *)watch.services[0]).characteristics[1] error:nil];
    NSDictionary *reading = [plugin.historyPosts.firstObject[@"readings"] firstObject];
    NSString *uploadSerial = [@"smtest" stringByAppendingString:serial];
    check([reading[@"serial"] isEqual:uploadSerial], @"Native BP upload adds the saved test prefix to the advertised serial");
    check([historyStore.state[@"timestamps"][uploadSerial] isEqual:@102] && !historyStore.state[@"timestamps"][serial],
        @"A test upload advances the cursor for its own serial");

    [plugin backgroundSetSession:stepsCommand(@{@"accountId":@"other-patient", @"expiresAt":@4000000000})];
    check(!store.state[@"urionBPHistory"], @"account change clears the saved serial and upload configuration");

    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    manager = central();
    watch = peripheral(YES);
    store = MemoryStore.new;
    plugin = TestPlugin.new;
    NSDictionary *legacy = historyState();
    [plugin prepare:legacy store:store central:manager];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:advertisement RSSI:@(-50)];
    check(store.state == nil, @"legacy hosts do not persist an advertisement serial");
    options[@"session"] = legacy[@"session"];
    [plugin backgroundSetUrionBPHistory:stepsCommand(options)];
    check([store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial],
        @"a scan result received before the opt-in is saved when the history options arrive");
}

static void testAdvertisedSerialRecoveryEdges(void) {
    NSMutableDictionary *state = historyState().mutableCopy;
    NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
    options[@"iosSerialSource"] = @"manufacturerData";
    NSString *serial = @"bpw112233445566";
    uint8_t bytes[] = {0x34, 0x12, 0xfe, 0xe7, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66};
    NSDictionary *advertisement = @{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:bytes length:sizeof(bytes)]};
    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    FakeCentral *manager = central();
    FakePeripheral *watch = peripheral(YES);
    MemoryStore *store = MemoryStore.new;
    TestPlugin *plugin = TestPlugin.new;
    [plugin prepare:@{@"session":state[@"session"]} store:store central:manager];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:@{} RSSI:@(-50)];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:advertisement RSSI:@(-50)];
    FakePeripheral *otherWatch = peripheral(YES);
    otherWatch.identifier = NSUUID.UUID;
    uint8_t otherBytes[] = {0x34, 0x12, 0xfe, 0xe7, 1, 2, 3, 4, 5, 6};
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)otherWatch
        advertisementData:@{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:otherBytes length:sizeof(otherBytes)]} RSSI:@(-50)];
    check(store.state == nil, @"an unarmed watch observation stays in memory");
    [plugin backgroundConfigure:stepsCommand(state[@"configuration"])];
    [plugin backgroundStart:stepsCommand(@{})];
    [plugin backgroundSetUrionBPHistory:stepsCommand(options)];
    check([store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial],
        @"arming after a scan selects the correct earlier manufacturer payload even after another watch advertises");
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:@{} RSSI:@(-50)];
    check([store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial],
        @"a later advertisement without manufacturer data preserves the saved serial");

    manager = central();
    store = MemoryStore.new;
    plugin = TestPlugin.new;
    [plugin prepare:@{@"session":state[@"session"]} store:store central:manager];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:advertisement RSSI:@(-50)];
    NSDictionary *newSession = @{@"accountId":@"other-patient", @"expiresAt":@4000000000};
    [plugin backgroundSetSession:stepsCommand(newSession)];
    NSMutableDictionary *newConfiguration = [state[@"configuration"] mutableCopy];
    newConfiguration[@"restoration"] = newSession;
    NSMutableDictionary *newOptions = options.mutableCopy;
    newOptions[@"session"] = newSession;
    [plugin backgroundConfigure:stepsCommand(newConfiguration)];
    [plugin backgroundStart:stepsCommand(@{})];
    [plugin backgroundSetUrionBPHistory:stepsCommand(newOptions)];
    check(store.state[@"urionBPHistory"] && !store.state[@"urionBPHistory"][@"advertisedSerial"],
        @"an account change clears unpersisted advertisements even when the same peripheral is armed");

    // The BLE connection can start before a second advertisement gives storage another chance.
    state[@"urionBPHistory"] = options;
    manager = central();
    watch = peripheral(YES);
    store = MemoryStore.new;
    store.fail = YES;
    plugin = TestPlugin.new;
    [plugin prepare:state store:store central:manager];
    [plugin setValue:MemoryStore.new forKey:@"bgHistoryStore"];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)watch advertisementData:advertisement RSSI:@(-50)];
    check(!store.state && [plugin.testEvents.lastObject[@"event"] isEqual:@"bp_history_serial_save_failed"],
        @"a failed serial save is observable while the advertisement remains in memory");
    store.fail = NO;
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    restore(plugin, manager, watch);
    check(watch.writes.count == 1 && !watch.lastRead && [store.state[@"urionBPHistory"][@"advertisedSerial"] isEqual:serial],
        @"background history retries serial persistence even if the watch stopped advertising");

    // A native host default also covers a stored pre-upgrade configuration.
    Method infoMethod = class_getInstanceMethod(NSBundle.class, @selector(objectForInfoDictionaryKey:));
    IMP originalInfo = method_getImplementation(infoMethod);
    IMP overrideInfo = imp_implementationWithBlock(^id(NSBundle *bundle, NSString *key) {
        if ([key isEqual:@"BLEBackgroundUrionSerialFromManufacturerData"]) return @YES;
        return ((id (*)(id, SEL, id))originalInfo)(bundle, @selector(objectForInfoDictionaryKey:), key);
    });
    method_setImplementation(infoMethod, overrideInfo);
    @try {
        manager = central();
        watch = peripheral(YES);
        FakeCharacteristic *legacyID = addWatchIdentity(watch);
        plugin = TestPlugin.new;
        [plugin prepare:historyState() store:MemoryStore.new central:manager];
        restore(plugin, manager, watch);
        check(legacyID && !watch.lastRead && watch.writes.count == 0 &&
            [plugin.testEvents.lastObject[@"event"] isEqual:@"bp_history_serial_missing"],
            @"native recovery of old upload configuration does not read System ID when the host opts in");
    } @finally {
        method_setImplementation(infoMethod, originalInfo);
        imp_removeBlock(overrideInfo);
    }
}

static void completeHistoryResponse(FakeLiveUploadSession *session, NSInteger status, NSDictionary *body) {
    check(session.reply != nil, @"The native history request reached the HTTP transport");
    NSData *data = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:session.request.URL statusCode:status
        HTTPVersion:@"HTTP/1.1" headerFields:nil];
    void (^reply)(NSData *, NSURLResponse *, NSError *) = session.reply;
    session.reply = nil;
    reply(data, response, nil);
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
}

static void testBackgroundHistory(void) {
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    NSString *serial = @"bpwcbbf612f15f3";
    for (NSString *mode in @[@"success", @"probeFailure", @"batchFailure", @"sameSecond", @"accountMismatch", @"handoff",
        @"duplicateProbe", @"probeRejected", @"mixedBatch", @"credentialRejected"]) {
        BOOL duplicateProbe = [mode isEqual:@"duplicateProbe"];
        BOOL probeRejected = [mode isEqual:@"probeRejected"];
        BOOL mixedBatch = [mode isEqual:@"mixedBatch"];
        BOOL credentialRejected = [mode isEqual:@"credentialRejected"];
        NSMutableDictionary *state = historyState().mutableCopy;
        NSMutableDictionary *bpOptions = [state[@"urionBPHistory"] mutableCopy];
        bpOptions[@"uploadNotifications"] = @{@"bloodPressure":@{@"title":@"Watch upload", @"body":@"Blood pressure uploaded"}};
        state[@"urionBPHistory"] = bpOptions;
        if ([mode isEqual:@"accountMismatch"]) {
            NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
            options[@"session"] = @{@"accountId":@"another-patient", @"expiresAt":@4000000000};
            state[@"urionBPHistory"] = options;
        }
        MemoryStore *cursor = [MemoryStore new];
        cursor.state = @{@"accountId":@"synthetic-patient", @"timestamps":@{serial:@99}};
        TestPlugin *plugin = [TestPlugin new];
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        FakeCharacteristic *systemID = [FakeCharacteristic new];
        systemID.UUID = [CBUUID UUIDWithString:@"2A23"]; systemID.properties = CBCharacteristicPropertyRead;
        uint8_t systemIDBytes[] = {0xf3, 0x15, 0x2f, 0, 0, 0x61, 0xbf, 0xcb};
        systemID.value = [NSData dataWithBytes:systemIDBytes length:sizeof(systemIDBytes)];
        FakeService *information = [FakeService new]; information.UUID = [CBUUID UUIDWithString:@"180A"];
        information.characteristics = @[];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        [plugin setValue:cursor forKey:@"bgHistoryStore"];
        if (duplicateProbe || probeRejected || mixedBatch || credentialRejected) {
            plugin.historySession = [FakeLiveUploadSession new];
            [plugin setValue:plugin.historySession forKey:@"bgSession"];
            [plugin setValue:NSMutableSet.set forKey:@"bgRequests"];
        }
        restore(plugin, manager, device);
        if ([mode isEqual:@"accountMismatch"]) {
            check(device.discoveries == 0 && !device.lastRead && !device.writes.count, @"history cannot start under another account");
            continue;
        }
        check(device.discoveries == 1 && !device.writes.count, @"restoration discovers System ID before requesting history");
        device.services = [device.services arrayByAddingObject:information];
        [plugin peripheral:(id)device didDiscoverServices:nil];
        check(device.characteristicDiscoveries == 1, @"discover System ID characteristic on the native connection");
        information.characteristics = @[systemID];
        [plugin peripheral:(id)device didDiscoverCharacteristicsForService:(id)information error:nil];
        check(device.lastRead == systemID, @"read System ID without any advertisement");
        [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
        check(device.writes.count == 1 && ((const uint8_t *)[device.writes[0] bytes])[0] == 0x14, @"read System ID unlocks history query");
        if ([mode isEqual:@"probeFailure"]) [plugin.historyStatuses addObject:@503];
        if ([mode isEqual:@"batchFailure"] || [mode isEqual:@"sameSecond"]) [plugin.historyStatuses addObjectsFromArray:@[@204, @503]];
        if ([mode isEqual:@"handoff"]) plugin.deferHistoryReply = YES;
        NSData *record = bpPacket(0x14, 102, 115);
        NSMutableData *tail = [[record subdataWithRange:NSMakeRange(8, 8)] mutableCopy];
        [tail appendData:bpPacket(0x14, [mode isEqual:@"sameSecond"] ? 102 : 101, 120)];
        if (mixedBatch) [tail appendData:bpPacket(0x14, 100, 123)];
        [tail appendData:bpPacket(0x14, 99, 130)];
        [tail appendData:bpPacket(0x14, UINT32_MAX, 0)];
        notifyHistory(plugin, device, bpPacket(0x42, 0, 0));
        notifyHistory(plugin, device, [record subdataWithRange:NSMakeRange(0, 8)]);
        notifyHistory(plugin, device, tail);
        check(device.writes.count == 1 && plugin.posts.count == 1 && plugin.historyPosts.count == 0,
            @"history does not consume SOS and the ACK waits for the pending GATT write");
        [plugin peripheral:(id)device didWriteValueForCharacteristic:((FakeService *)device.services[0]).characteristics[1] error:nil];
        check(device.writes.count == 2 && ((const uint8_t *)[device.writes[1] bytes])[0] == 0x42, @"queued SOS ACK runs after the history command write");
        NSDictionary *probe = [plugin.historyPosts.firstObject[@"readings"] firstObject];
        check([probe[@"serial"] isEqual:serial] && [probe[@"manual"] isEqual:@"false"] &&
            [probe[@"timezone"] isEqual:NSTimeZone.localTimeZone.name] && [probe[@"readingValue"][@"pulseRate"] isEqual:@81],
            @"native payload uses the watch serial, current time zone and API field names");
        if ([mode isEqual:@"handoff"]) {
            [plugin bgEnterForeground];
            plugin.historyReply(nil, nil, 200);
            plugin.historyReply = nil;
        }
        if (plugin.historySession) {
            NSDictionary *duplicate = @{@"message":@"DUPLICATE reading"};
            NSDictionary *rejection = @{@"error":@"possible_malformed_reading"};
            if (duplicateProbe || credentialRejected) {
                completeHistoryResponse(plugin.historySession, credentialRejected ? 401 : 409,
                    @{@"rawResponse":@{@"errorFound":@[duplicate]}});
                if (duplicateProbe) completeHistoryResponse(plugin.historySession, 201, @{});
            } else if (probeRejected) {
                completeHistoryResponse(plugin.historySession, 200, @{@"errorFound":@[rejection]});
            } else {
                completeHistoryResponse(plugin.historySession, 201, @{});
                check([plugin.historyPosts.lastObject[@"readings"] count] == 2, @"The remaining readings are sent in a batch");
                completeHistoryResponse(plugin.historySession, 200, @{@"errorFound":@[duplicate, rejection]});
            }
        }
        BOOL onePost = [mode isEqual:@"probeFailure"] || [mode isEqual:@"handoff"] || probeRejected || credentialRejected;
        check(plugin.historyPosts.count == (onePost ? 1 : 2),
            [@"Only a successful and current probe allows the batch: " stringByAppendingString:mode]);
        check(plugin.uploadNotifications.count == 0, @"routine BP history never shows a local notification");
        NSInteger expectedCursor = 99;
        if ([mode isEqual:@"success"] || duplicateProbe) expectedCursor = 102;
        else if ([mode isEqual:@"batchFailure"]) expectedCursor = 101;
        else if (mixedBatch) expectedCursor = 100;
        check([cursor.state[@"timestamps"][serial] integerValue] == expectedCursor,
            [@"Persist only the latest safely completed upload timestamp: " stringByAppendingString:mode]);
        if ([mode isEqual:@"success"]) {
            NSArray *remaining = plugin.historyPosts[1][@"readings"];
            check([probe[@"value"] isEqual:@[@120,@75,@81]] && remaining.count == 1 &&
                [probe[@"date"] hasSuffix:@"Z"] && [remaining[0][@"date"] hasSuffix:@"Z"] &&
                [probe[@"date"] compare:remaining[0][@"date"]] == NSOrderedAscending,
                @"oldest reading is probed first and remaining readings are batched in UTC");
            notifyHistory(plugin, device, bpPacket(0x73, 2, 0));
            check(device.writes.count == 2, @"new BP notification queues history behind the active SOS ACK");
            [plugin peripheral:(id)device didWriteValueForCharacteristic:((FakeService *)device.services[0]).characteristics[1] error:nil];
            check(device.writes.count == 3 && ((const uint8_t *)[device.writes[2] bytes])[0] == 0x14, @"new BP notification refreshes on the same connection");
            [plugin peripheral:(id)device didWriteValueForCharacteristic:((FakeService *)device.services[0]).characteristics[1] error:nil];
            notifyHistory(plugin, device, bpPacket(0x14, 104, 118));
            notifyHistory(plugin, device, bpPacket(0x14, 103, 119));
            notifyHistory(plugin, device, bpPacket(0x14, UINT32_MAX, 0));
            check(plugin.historyPosts.count == 4 && plugin.uploadNotifications.count == 1 &&
                [plugin.uploadNotifications.firstObject[@"type"] isEqual:@"bloodPressure"], @"two successful BP requests yield one confirmation");
        }
    }
}

static NSData *poPacket(uint8_t sequence, uint32_t sourceDay) {
    uint8_t bytes[16] = {0x2d, sequence};
    if (sequence == 0) { bytes[2] = 4; bytes[3] = 60; }
    if (sequence == 1) {
        for (NSUInteger i = 0; i < 4; i++) bytes[2 + i] = (uint8_t)(sourceDay >> (8 * i));
        bytes[6] = 95; bytes[7] = 96; bytes[8] = 97;
    }
    if (sequence == 2) bytes[2] = 98;
    if (sequence == 3) { bytes[3] = 99; bytes[4] = 100; }
    for (NSUInteger i = 0; i < 15; i++) bytes[15] += bytes[i];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static NSData *heartRatePacket(uint8_t sequence, uint32_t midnight, uint8_t latest) {
    uint8_t bytes[16] = {0x15, sequence};
    if (sequence == 0) { bytes[2] = 3; bytes[3] = 5; }
    if (sequence == 1) {
        for (NSUInteger i = 0; i < 4; i++) bytes[2 + i] = (uint8_t)(midnight >> (8 * i));
        bytes[6] = 71;
    }
    if (sequence == 2) bytes[3] = latest; // Slot 10 at 00:50.
    for (NSUInteger i = 0; i < 15; i++) bytes[15] += bytes[i];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

static void testBackgroundHeartRate(void) {
    NSTimeZone *phoneZone = [NSTimeZone timeZoneWithName:@"Asia/Kathmandu"];
    NSISO8601DateFormatter *iso = [NSISO8601DateFormatter new];
    uint32_t midnight = (uint32_t)[iso dateFromString:@"2026-12-02T16:00:00Z"].timeIntervalSince1970;
    uint32_t trigger = midnight + 75 * 60; // 23:00 in Kathmandu, 01:15 in Manila.
    NSDictionary *hourlyOffsets = @{@"hourly00":@0, @"hourly01":@60, @"hourly02":@120, @"hourly03":@239, @"legacyHourly":@20};
    for (NSString *mode in @[@"disabled", @"hourly00", @"hourly01", @"hourly02", @"hourly03", @"legacyHourly",
            @"success", @"muted", @"duplicate", @"conflict", @"handoff"]) {
        NSNumber *hourlyOffset = hourlyOffsets[mode];
        BOOL legacyHourly = [mode isEqual:@"legacyHourly"];
        uint32_t triggerTime = trigger + (hourlyOffset ? hourlyOffset.unsignedIntValue : 5 * 60);
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        NSMutableDictionary *state = historyState().mutableCopy;
        BOOL muted = [mode isEqual:@"muted"];
        if (muted) state[@"localNotifications"] = @{@"mutedUploads":@[@"heartRate"]};
        NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
        if (![mode isEqual:@"disabled"]) {
            NSMutableDictionary *heartRate = [@{@"url":@"https://example.invalid/heart-rate",
                @"headers":@{@"x-auth-token":@"mock-token", @"App-Client-Key":@"mock-key"}} mutableCopy];
            if (legacyHourly) heartRate[@"atStartOfHourOnly"] = @YES;
            else if (hourlyOffset) heartRate[@"hourlyWindowLastMinute"] = @3;
            options[@"heartRate"] = heartRate;
            options[@"uploadNotifications"] = @{@"heartRate":@{@"title":@"Watch upload", @"body":@"Heart rate uploaded"}};
        }
        state[@"urionBPHistory"] = options;
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        FakeCharacteristic *systemID = [FakeCharacteristic new];
        systemID.UUID = [CBUUID UUIDWithString:@"2A23"]; systemID.properties = CBCharacteristicPropertyRead;
        uint8_t identity[] = {0xf3, 0x15, 0x2f, 0, 0, 0x61, 0xbf, 0xcb};
        systemID.value = [NSData dataWithBytes:identity length:sizeof(identity)];
        FakeService *information = [FakeService new];
        information.UUID = [CBUUID UUIDWithString:@"180A"]; information.characteristics = @[systemID];
        device.services = [device.services arrayByAddingObject:information];
        TestPlugin *plugin = [TestPlugin new];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        plugin.heartRatePhoneTimeZone = phoneZone;
        [plugin setValue:MemoryStore.new forKey:@"bgHistoryStore"];
        MemoryStore *cursor = MemoryStore.new;
        [plugin setValue:cursor forKey:@"bgHeartRateHistoryStore"];
        restore(plugin, manager, device);
        [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
        FakeCharacteristic *write = ((FakeService *)device.services[0]).characteristics[1];
        NSData *changed = bpPacket(0x73, 1, 0);
        if (hourlyOffset || [mode isEqual:@"disabled"]) {
            plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:trigger - 1];
            notifyHistory(plugin, device, changed);
            plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:trigger + (legacyHourly ? 60 : 240)];
            notifyHistory(plugin, device, changed);
        } else {
            plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:trigger + 5 * 60];
            NSMutableData *corrupt = changed.mutableCopy;
            ((uint8_t *)corrupt.mutableBytes)[15] ^= 1;
            notifyHistory(plugin, device, corrupt);
        }
        BOOL queuedBehindBP = [mode isEqual:@"success"] || [mode isEqual:@"hourly03"];
        if (queuedBehindBP) {
            plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:triggerTime];
            NSMutableData *bundle = [changed mutableCopy];
            [bundle appendData:changed];
            notifyHistory(plugin, device, bundle);
            check(device.writes.count == 1, @"bundled heart-rate triggers wait for the active BP history read");
            plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:midnight + 86400];
        }
        notifyHistory(plugin, device, bpPacket(0x14, UINT32_MAX, 0));
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(device.writes.count == (queuedBehindBP ? 2 : 1),
            @"only eligible triggers queue HR, and bundled triggers coalesce");
        if ([mode isEqual:@"disabled"]) continue;

        plugin.heartRateNotificationTime = [NSDate dateWithTimeIntervalSince1970:triggerTime];
        if (!queuedBehindBP) {
            notifyHistory(plugin, device, [changed subdataWithRange:NSMakeRange(0, 6)]);
            check(device.writes.count == 1, @"partial 73 01 does not start a read");
            notifyHistory(plugin, device, [changed subdataWithRange:NSMakeRange(6, 10)]);
        }
        check(device.writes.count == 2 && [device.writes.lastObject isEqualToData:bpPacket(0x15, midnight + 43200, 0)],
            @"0x15 requests the notification's Manila day and hourly mode checks the phone clock");
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        notifyHistory(plugin, device, heartRatePacket(0, midnight, 0));
        notifyHistory(plugin, device, heartRatePacket(2, midnight, 74));
        check(plugin.heartRateRequests.count == 0, @"missing sequence 1 keeps the upload pending");
        notifyHistory(plugin, device, heartRatePacket(1, midnight, 0));
        NSURLRequest *request = plugin.heartRateRequests.firstObject;
        NSDictionary *payload = [NSJSONSerialization JSONObjectWithData:request.HTTPBody options:0 error:nil];
        check([request.HTTPMethod isEqual:@"POST"] && [[request valueForHTTPHeaderField:@"App-Client-Key"] isEqual:@"mock-key"] &&
            [payload isEqual:@{@"serial":@"bpwcbbf612f15f3", @"device":@"bp-device", @"heartRate":@74,
                @"timezone":phoneZone.name, @"date":@"2026-12-02T19:05:00.000Z"}],
            [NSString stringWithFormat:@"expected one Doctor Watch object with the adjusted newest slot, received %@", payload]);
        if ([mode isEqual:@"handoff"]) [plugin bgEnterForeground];
        BOOL conflict = [mode isEqual:@"conflict"];
        BOOL duplicate = [mode isEqual:@"duplicate"];
        NSData *body = [(duplicate ? @"{\"message\":\"DUPLICATE_FOUND\"}" : @"{\"message\":\"CONFLICT\"}")
            dataUsingEncoding:NSUTF8StringEncoding];
        NSInteger status = duplicate || conflict ? 409 : 201;
        NSError *error = status == 409 ? [NSError errorWithDomain:@"MockHTTP" code:409 userInfo:nil] : nil;
        void (^reply)(NSData *, NSError *, NSInteger) = plugin.heartRateReply;
        plugin.heartRateReply = nil;
        reply(body, error, status);
        BOOL success = !conflict && ![mode isEqual:@"handoff"];
        NSUInteger expectedNotifications = success && !muted ? 1 : 0;
        check((cursor.state != nil) == success && plugin.uploadNotifications.count == expectedNotifications,
            @"a muted heart-rate upload advances its cursor without posting the confirmation");
        if (!success) continue;
        notifyHistory(plugin, device, changed);
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        notifyHistory(plugin, device, heartRatePacket(0, midnight, 0));
        notifyHistory(plugin, device, heartRatePacket(1, midnight, 0));
        notifyHistory(plugin, device, heartRatePacket(2, midnight, 74));
        check(plugin.heartRateRequests.count == 1 && plugin.uploadNotifications.count == expectedNotifications,
            @"an unchanged slot after a confirmed upload does not POST again");
    }
}

static void testPOHistoryPackets(void) {
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    NSDate *now = [formatter dateFromString:@"2026-10-18T10:00:00Z"];
    uint32_t midnight = (uint32_t)[formatter dateFromString:@"2026-10-17T16:00:00Z"].timeIntervalSince1970;
    BLEBackgroundPOHistory *history = [[BLEBackgroundPOHistory alloc] initWithSerial:@"bpw123" lastUploadedTimestamp:0 spo2:0 now:now];
    for (NSUInteger day = 0; day < 30; day++) {
        uint32_t anchor = midnight - (uint32_t)(29 - day) * 86400 + 43200;
        check([[history beginPage] isEqualToData:bpPacket(0x2d, anchor, 0)], @"PO requests each Manila date at noon with sum8");
        [history receivePacket:poPacket(0xff, 0)];
        check(history.result == (day == 29 ? BLEHistoryComplete : BLEHistoryNextPage), @"no-data replies advance the bounded PO lookback");
    }

    history = [[BLEBackgroundPOHistory alloc] initWithSerial:@"bpw123" lastUploadedTimestamp:midnight + 3600 spo2:96 now:now];
    check([[history beginPage] isEqualToData:bpPacket(0x2d, midnight + 43200, 0)], @"resume from the Manila day of the PO cutoff");
    [history receivePacket:bpPacket(0x94, 0, 0)];
    [history receivePacket:poPacket(0, 0)];
    [history receivePacket:poPacket(1, midnight + 43200)];
    [history receivePacket:poPacket(3, 0)];
    [history receivePacket:poPacket(3, 0)];
    check(history.result == BLEHistoryReceiving, @"duplicate PO packets cannot complete a series with a missing packet");
    [history receivePacket:poPacket(2, 0)];
    NSArray *readings = [history readingsWithMetadata:historyState()[@"urionBPHistory"] phoneTimeZone:[NSTimeZone timeZoneWithName:@"America/Los_Angeles"]];
    NSDictionary *payload = readings.firstObject[@"payload"];
    check(history.result == BLEHistoryComplete && readings.count == 3 && [payload[@"date"] isEqual:@"2026-10-18T09:00:00.000Z"] &&
        [payload[@"timezone"] isEqual:@"America/Los_Angeles"] && [readings.firstObject[@"timestamp"] isEqual:@(midnight + 2 * 3600)],
        @"skip zero, padding and cutoff samples, and convert the watch clock only for upload");
    check([payload[@"readingValue"] isEqual:@{@"spo2":@97, @"pulseRate":@0}] && [payload[@"value"] isEqual:@[@97, @0]] &&
        [readings[1][@"timestamp"] isEqual:@(midnight + 9 * 3600)] && [readings.lastObject[@"timestamp"] isEqual:@(midnight + 23 * 3600)],
        @"PO samples are ordered by slot and match the upload contract");

#if DEBUG
    history = [[BLEBackgroundPOHistory alloc] initWithSerial:@"bpw123" lastUploadedTimestamp:midnight + 23 * 3600 spo2:99 now:now];
    [history beginPage];
    for (uint8_t sequence = 0; sequence < 4; sequence++) [history receivePacket:poPacket(sequence, midnight)];
    NSTimeZone *phoneTimeZone = [NSTimeZone timeZoneWithName:@"Asia/Manila"];
    NSDictionary *metadata = historyState()[@"urionBPHistory"];
    NSDictionary *latest = [history latestReadingWithMetadata:metadata phoneTimeZone:phoneTimeZone];
    check([history readingsWithMetadata:metadata phoneTimeZone:phoneTimeZone].count == 0 &&
        [latest[@"date"] isEqual:@"2026-10-18T15:00:00.000Z"] && [latest[@"readingValue"][@"spo2"] isEqual:@99],
        @"the latest returned sample remains available for Debug logging at the upload cutoff");
#endif

    for (NSData *badPacket in @[bpPacket(0xad, 0, 0), poPacket(1, midnight - 86400)]) {
        history = [[BLEBackgroundPOHistory alloc] initWithSerial:@"bpw123" lastUploadedTimestamp:midnight spo2:95 now:now];
        [history beginPage];
        [history receivePacket:poPacket(0, 0)];
        [history receivePacket:badPacket];
        check(history.result == BLEHistoryFailed, @"reject a PO command error or data from another day");
    }
}

static void testBackgroundPOHistory(void) {
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    NSString *serial = @"bpwcbbf612f15f3";
    uint32_t midnight = (uint32_t)[BLEWatchHistoryCalendar() startOfDayForDate:NSDate.date].timeIntervalSince1970;
    for (NSArray *statuses in @[@[@200, @204], @[@503], @[@204, @503]]) {
        NSMutableDictionary *state = historyState().mutableCopy;
        NSMutableDictionary *options = [state[@"urionBPHistory"] mutableCopy];
        options[@"poReadingType"] = @"po-reading";
        options[@"uploadNotifications"] = @{@"bloodOxygen":@{@"title":@"Watch upload", @"body":@"Blood oxygen uploaded"}};
        state[@"urionBPHistory"] = options;
        MemoryStore *bpCursor = [MemoryStore new];
        bpCursor.state = @{@"accountId":@"synthetic-patient", @"timestamps":@{serial:@(UINT32_MAX)}};
        MemoryStore *poCursor = [MemoryStore new];
        poCursor.state = @{@"accounts":@{@"synthetic-patient":@{serial:@{@"timestamp":@(midnight), @"spo2":@95}, @"bpwother":@7},
            @"other-patient":@{serial:@(UINT32_MAX)}}};
        TestPlugin *plugin = [TestPlugin new];
        FakeCentral *manager = central();
        FakePeripheral *device = peripheral(YES);
        FakeCharacteristic *systemID = [FakeCharacteristic new];
        systemID.UUID = [CBUUID UUIDWithString:@"2A23"]; systemID.properties = CBCharacteristicPropertyRead;
        uint8_t systemIDBytes[] = {0xf3, 0x15, 0x2f, 0, 0, 0x61, 0xbf, 0xcb};
        systemID.value = [NSData dataWithBytes:systemIDBytes length:sizeof(systemIDBytes)];
        FakeService *information = [FakeService new]; information.UUID = [CBUUID UUIDWithString:@"180A"];
        information.characteristics = @[systemID];
        device.services = [device.services arrayByAddingObject:information];
        [plugin prepare:state store:[MemoryStore new] central:manager];
        [plugin setValue:bpCursor forKey:@"bgHistoryStore"];
        [plugin setValue:poCursor forKey:@"bgPOHistoryStore"];
        [plugin.historyStatuses addObjectsFromArray:statuses];
        restore(plugin, manager, device);
        check(device.lastRead == systemID && device.writes.count == 0, @"both histories use the existing native identity lookup");
        [plugin peripheral:(id)device didUpdateValueForCharacteristic:(id)systemID error:nil];
        FakeCharacteristic *write = ((FakeService *)device.services[0]).characteristics[1];
        notifyHistory(plugin, device, poPacket(0xff, 0));
        notifyHistory(plugin, device, bpPacket(0x14, UINT32_MAX, 0));
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
        check(device.writes.count == 2 && [device.writes.lastObject isEqualToData:bpPacket(0x2d, midnight + 43200, 0)],
            @"BP completes first and the armed session reads PO from its independent cutoff");

        notifyHistory(plugin, device, bpPacket(0x94, 0, 0));
        notifyHistory(plugin, device, bpPacket(0x42, 0, 0));
        for (uint8_t sequence = 0; sequence < 4; sequence++) notifyHistory(plugin, device, poPacket(sequence, midnight));
        check(plugin.posts.count == 1 && device.writes.count == 2 && plugin.historyPosts.count == 0,
            @"PO ignores BP replies and does not consume SOS or bypass its pending write callback");
        [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
        check(device.writes.count == 3 && [device.writes.lastObject isEqualToData:bpPacket(0x42, 0, 0)], @"SOS ACK uses the shared write queue during PO");
        NSDictionary *probe = [plugin.historyPosts.firstObject[@"readings"] firstObject];
        check([probe[@"serial"] isEqual:serial] && [probe[@"readingType"] isEqual:@"po-reading"] &&
            [probe[@"device"] isEqual:options[@"device"]] && [probe[@"source"] isEqual:options[@"source"]] &&
            [probe[@"manual"] isEqual:@"false"] && [probe[@"value"] isEqual:@[@96, @0]], @"PO uploads the oldest eligible sample first");
        check(plugin.historyPosts.count == statuses.count, @"PO only sends the batch after a successful probe");
        check(plugin.uploadNotifications.count == 0, @"routine PO history never shows a local notification");
        if (statuses.count == 2) {
            NSArray *batch = plugin.historyPosts.lastObject[@"readings"];
            check(batch.count == 3 && [batch.lastObject[@"value"] isEqual:@[@99, @0]], @"PO sends all remaining samples in one batch");
        }
        uint32_t expected = statuses.count == 1 ? midnight : midnight + ([statuses.lastObject isEqual:@204] ? 23 : 1) * 3600;
        NSNumber *expectedSpO2 = statuses.count == 1 ? @95 : [statuses.lastObject isEqual:@204] ? @99 : @96;
        NSDictionary *accounts = poCursor.state[@"accounts"];
        check([accounts[@"synthetic-patient"][serial] isEqual:@{@"timestamp":@(expected), @"spo2":expectedSpO2}] &&
            [accounts[@"synthetic-patient"][@"bpwother"] isEqual:@7] &&
            [accounts[@"other-patient"][serial] isEqual:@(UINT32_MAX)] && [bpCursor.state[@"timestamps"][serial] isEqual:@(UINT32_MAX)],
            @"PO stores the raw timestamp and value from the latest successful request for this watch and account");

        if ([statuses.lastObject isEqual:@204]) {
            NSMutableData *badNotification = [bpPacket(0x73, 3, 0) mutableCopy];
            ((uint8_t *)badNotification.mutableBytes)[15] ^= 1;
            notifyHistory(plugin, device, badNotification);
            check([plugin.testEvents.lastObject[@"event"] isEqual:@"packet_rejected"], @"an invalid checksum cannot signal PO receipt");
            notifyHistory(plugin, device, bpPacket(0x73, 3, 0));
            check([plugin.testEvents.lastObject isEqual:@{@"event":@"po_notification_received", @"details":@{}}],
                @"log a validated PO notification before its queued history read can start");
            check(device.writes.count == 3, @"a PO notification queues behind the SOS ACK");
            [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
            check(device.writes.count == 4 && [device.writes.lastObject isEqualToData:bpPacket(0x2d, midnight + 43200, 0)], @"PO change notification starts a fresh PO read");
            [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
            for (uint8_t sequence = 0; sequence < 4; sequence++) notifyHistory(plugin, device, poPacket(sequence, midnight));
            check(plugin.historyPosts.count == 2, @"PO skips older samples and the unchanged sample at the cutoff");

            NSMutableData *changedDay = [NSMutableData data];
            for (uint8_t sequence = 0; sequence < 3; sequence++) [changedDay appendData:poPacket(sequence, midnight)];
            NSMutableData *lastPacket = [poPacket(3, 0) mutableCopy];
            uint8_t *bytes = lastPacket.mutableBytes;
            bytes[3]--;
            bytes[15]--;
            [changedDay appendData:lastPacket];
            [plugin.historyStatuses addObjectsFromArray:@[@503, @204]];
            for (NSUInteger attempt = 0; attempt < 3; attempt++) {
                notifyHistory(plugin, device, bpPacket(0x73, 3, 0));
                [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
                notifyHistory(plugin, device, changedDay);
                check(plugin.historyPosts.count == (attempt == 0 ? 3 : 4),
                    @"retry a changed value at the latest timestamp after HTTP failure, then skip it after success");
                check(plugin.uploadNotifications.count == (attempt == 0 ? 0 : 1),
                    @"only the successful changed PO slot shows a confirmation");
                NSArray *updated = plugin.historyPosts.lastObject[@"readings"];
                check(updated.count == 1 && [updated.firstObject[@"value"] isEqual:@[@98, @0]],
                    @"the same-slot update posts only the changed sample");
                check([poCursor.state[@"accounts"][@"synthetic-patient"][serial]
                    isEqual:@{@"timestamp":@(expected), @"spo2":attempt == 0 ? @99 : @98}],
                    @"the equal-time cursor changes value only after a successful request");
            }

            poCursor.state = @{@"accounts":@{@"synthetic-patient":@{serial:@(expected)}}};
            notifyHistory(plugin, device, bpPacket(0x73, 3, 0));
            [plugin peripheral:(id)device didWriteValueForCharacteristic:(id)write error:nil];
            notifyHistory(plugin, device, changedDay);
            check(plugin.historyPosts.count == 5 && [poCursor.state[@"accounts"][@"synthetic-patient"][serial]
                isEqual:@{@"timestamp":@(expected), @"spo2":@98}], @"a timestamp-only cursor learns its value after one successful upload");
        }
    }
}

static NSDictionary *mockNativeCentralOptions;
static id mockCentralInitializer(__attribute__((ns_consumed)) id manager, SEL selector, id delegate,
    dispatch_queue_t queue, NSDictionary *options) __attribute__((ns_returns_retained));
static id mockCentralInitializer(__attribute__((ns_consumed)) id manager, SEL selector, id delegate,
    dispatch_queue_t queue, NSDictionary *options) {
    mockNativeCentralOptions = options;
    return central();
}

static void testHostRestorationSwitch(void) {
    Method infoMethod = class_getInstanceMethod(NSBundle.class, @selector(objectForInfoDictionaryKey:));
    IMP originalInfo = method_getImplementation(infoMethod);
    IMP disabledInfo = imp_implementationWithBlock(^id(NSBundle *bundle, NSString *key) {
        if ([key isEqual:@"BLEBackgroundStateRestorationEnabled"]) return @NO;
        return ((id (*)(id, SEL, id))originalInfo)(bundle, @selector(objectForInfoDictionaryKey:), key);
    });
    Method initializer = class_getInstanceMethod(CBCentralManager.class, @selector(initWithDelegate:queue:options:));
    IMP originalInitializer = method_setImplementation(initializer, (IMP)mockCentralInitializer);
    BLEBackgroundPlugin *defaultHost = [BLEBackgroundPlugin new];
    [defaultHost bgCreateManager];
    check(mockNativeCentralOptions[CBCentralManagerOptionRestoreIdentifierKey] != nil, @"default host opts into native manager restoration");

    method_setImplementation(infoMethod, disabledInfo);
    BLEBackgroundPlugin *disabledHost = [BLEBackgroundPlugin new];
    [disabledHost bgCreateManager];
    check(mockNativeCentralOptions != nil && mockNativeCentralOptions[CBCentralManagerOptionRestoreIdentifierKey] == nil, @"native manager honors host restoration opt-out");
    method_setImplementation(initializer, originalInitializer);
    mockNativeCentralOptions = nil;

    CDVInvokedUrlCommand *initialize = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"restoreKey":@"inherited", @"request":@YES}]
        callbackId:@"mock" className:@"BluetoothLePlugin" methodName:@"initialize"];
    [disabledHost initialize:initialize];
    [disabledHost initializePeripheral:initialize];
    check(MockForegroundInitializeOptions[@"restoreKey"] == nil && [MockForegroundInitializeOptions[@"request"] boolValue],
        @"foreground central strips restoration and keeps other options");
    check(MockPeripheralInitializeOptions[@"restoreKey"] == nil && [MockPeripheralInitializeOptions[@"request"] boolValue],
        @"foreground peripheral strips restoration and keeps other options");

    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    TestPlugin *coldLaunch = [TestPlugin new];
    [coldLaunch prepare:savedState() store:[MemoryStore new] central:nil];
    launchPlugin = coldLaunch;
    [TestPlugin restoreAtLaunch:@{UIApplicationLaunchOptionsBluetoothCentralsKey:@[@"cordova.bluetoothle-background.central.v1"]}];
    check(!coldLaunch.hasManager && ![coldLaunch.bgStatus[@"restorationSupported"] boolValue] &&
        ![coldLaunch.bgStatus[@"recoveryArmed"] boolValue], @"opt-out ignores legacy launch hints and saved recovery");
    launchPlugin = nil;

    TestPlugin *running = [TestPlugin new];
    FakeCentral *manager = central();
    FakePeripheral *watch = peripheral(YES);
    manager.cached = @[watch];
    [running prepare:savedState() store:[MemoryStore new] central:manager];
    [running bgEnterBackground];
    watch.state = CBPeripheralStateConnected;
    [running centralManager:(id)manager didConnectPeripheral:(id)watch];
    receive(running, watch);
    check([running.bgStatus[@"monitoring"] boolValue] && watch.writes.count == 1 && running.posts.count == 1,
        @"opt-out host still monitors, acknowledges and delivers in the same process");

    method_setImplementation(infoMethod, originalInfo);
    imp_removeBlock(disabledInfo);
    [defaultHost initialize:initialize];
    check([MockForegroundInitializeOptions[@"restoreKey"] isEqual:@"cordova.bluetoothle-background.central.v1"],
        @"default host still opts the foreground central into restoration");
}

static void testBackgroundGlucoseClockAndCredentials(void) {
    TestPlugin *plugin = [TestPlugin new];
    FakeCentral *central = [FakeCentral new];
    central.state = CBManagerStatePoweredOn;
    FakePeripheral *meter = [FakePeripheral new];
    meter.identifier = NSUUID.UUID;
    meter.writes = [NSMutableArray array];
    FakeService *measurement = [FakeService new], *information = [FakeService new];
    measurement.UUID = [CBUUID UUIDWithString:@"1808"];
    information.UUID = [CBUUID UUIDWithString:@"180A"];
    FakeCharacteristic *notify = [FakeCharacteristic new], *clock = [FakeCharacteristic new], *serial = [FakeCharacteristic new];
    notify.UUID = [CBUUID UUIDWithString:@"2A18"];
    notify.properties = CBCharacteristicPropertyIndicate;
    clock.UUID = [CBUUID UUIDWithString:@"2A08"];
    clock.properties = CBCharacteristicPropertyWrite;
    serial.UUID = [CBUUID UUIDWithString:@"2A25"];
    measurement.characteristics = @[notify, clock];
    information.characteristics = @[serial];
    meter.services = @[measurement, information];
    central.cached = @[meter];
    [plugin prepare:@{} store:MemoryStore.new central:central];
    MemoryStore *glucoseStore = MemoryStore.new;
    NSDictionary *scope = @{@"accountId":@"patient", @"expiresAt":@(NSDate.date.timeIntervalSince1970 + 3600)};
    NSDictionary *options = @{@"session":scope, @"headers":@{@"X-Auth-Token":@"same-token"}};
    glucoseStore.state = @{@"configuration":options};
    [plugin setValue:glucoseStore forKey:@"bgGlucoseStore"];
    [plugin setValue:options forKey:@"bgGlucoseOptions"];
    [plugin setValue:meter.identifier forKey:@"bgGlucoseID"];
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    [plugin bgEnterBackground];
    CDVInvokedUrlCommand *sameToken = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"token":@"same-token"}]
        callbackId:@"same" className:@"BluetoothLePlugin" methodName:@"backgroundSyncEmpecsGlucoseCredential"];
    [plugin backgroundSyncEmpecsGlucoseCredential:sameToken];
    check(glucoseStore.state != nil && [plugin.bgStatus[@"ownsBluetooth"] boolValue], @"Hydrating the same credential preserves native glucose recovery");
    CDVInvokedUrlCommand *watchSession = [[CDVInvokedUrlCommand alloc] initWithArguments:@[scope]
        callbackId:@"watch" className:@"BluetoothLePlugin" methodName:@"backgroundSetSession"];
    [plugin backgroundSetSession:watchSession];
    check([plugin.bgStatus[@"ownsBluetooth"] boolValue], @"Synchronizing the watch session leaves background glucose active");
    for (NSUInteger attempt = 1; attempt <= 2; attempt++) {
        meter.state = CBPeripheralStateConnected;
        [plugin centralManager:(id)central didConnectPeripheral:(id)meter];
        check(meter.writes.count == attempt && [meter.writes.lastObject length] == 7 && meter.lastWritten == (id)clock,
            @"Every EMPECS connection writes one meter clock packet");
        check(meter.subscriptions == attempt - 1, @"The clock write precedes subscription");
        [plugin peripheral:(id)meter didWriteValueForCharacteristic:(id)clock error:nil];
        check(meter.subscriptions == attempt && meter.lastRead == serial, @"Clock completion starts the subscription and serial read");
        meter.state = CBPeripheralStateDisconnected;
        [plugin centralManager:(id)central didDisconnectPeripheral:(id)meter error:nil];
        if (attempt == 1) [plugin centralManagerDidUpdateState:(id)central];
    }
    CDVInvokedUrlCommand *newToken = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"token":@"new-token"}]
        callbackId:@"new" className:@"BluetoothLePlugin" methodName:@"backgroundSyncEmpecsGlucoseCredential"];
    [plugin backgroundSyncEmpecsGlucoseCredential:newToken];
    check(glucoseStore.state == nil && [plugin valueForKey:@"bgGlucoseOptions"] == nil, @"A replaced credential revokes glucose recovery");
}

static void testLiveReadingSerialPrefix(void) {
    TestPlugin *plugin = TestPlugin.new;
    [plugin prepare:@{} store:MemoryStore.new central:central()];
    FakeLiveUploadSession *session = FakeLiveUploadSession.new;
    [plugin setValue:session forKey:@"bgSession"];
    NSDictionary *options = @{@"url":@"https://example.invalid/readings", @"headers":@{}, @"serialPrefix":@"smtest"};
    [plugin setValue:options forKey:@"bgGlucoseOptions"];
    [plugin setValue:options forKeyPath:@"bgThermometer.options"];
    [plugin setValue:options forKeyPath:@"bgOximeter.options"];
    for (NSString *sensor in @[@"bgGlucoseOptions", @"bgThermometer", @"bgOximeter"]) {
        id jumper = [sensor isEqual:@"bgGlucoseOptions"] ? nil : [plugin valueForKey:sensor];
        NSDictionary *reading = @{@"serial":@"test-device", @"value":@[@42]};
        [plugin bgUploadLiveReading:reading jumper:jumper];
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:session.request.HTTPBody options:0 error:nil];
        check([body[@"readings"][0][@"serial"] isEqual:@"smtesttest-device"] &&
            [reading[@"serial"] isEqual:@"test-device"], @"Live uploads prefix the outgoing copy and retain the original serial");
    }
    session.reply = nil;
}

static void testThermometerFirstReading(void) {
    TestPlugin *plugin = TestPlugin.new;
    FakeCentral *manager = FakeCentral.new;
    manager.state = CBManagerStatePoweredOn;
    FakePeripheral *thermometer = FakePeripheral.new;
    thermometer.identifier = NSUUID.UUID;
    thermometer.state = CBPeripheralStateDisconnected;
    FakeService *service = FakeService.new;
    service.UUID = [CBUUID UUIDWithString:@"FFF0"];
    FakeCharacteristic *notify = FakeCharacteristic.new;
    notify.UUID = [CBUUID UUIDWithString:@"FFF3"];
    notify.properties = CBCharacteristicPropertyNotify;
    service.characteristics = @[notify];
    thermometer.services = @[service];
    [plugin prepare:@{} store:MemoryStore.new central:manager];
    plugin.temperatureReadings = NSMutableArray.array;
    MemoryStore *temperatureStore = MemoryStore.new;
    [plugin setValue:temperatureStore forKeyPath:@"bgThermometer.store"];
    NSDictionary *options = @{@"deviceId":thermometer.identifier.UUIDString, @"patientId":@"patient", @"url":@"https://example.invalid/readings",
        @"session":@{@"accountId":@"patient", @"expiresAt":@(NSDate.date.timeIntervalSince1970 + 3600)},
        @"headers":@{@"X-Auth-Token":@"first-token"}, @"source":@"mobile", @"device":@"jumper", @"readingType":@"temperature"};
    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    [plugin backgroundSetJumperThermometer:stepsCommand(options)];
    check([temperatureStore.state[@"configuration"] isEqual:options] && !temperatureStore.state[@"serial"],
        @"Picker UUID and credentials arm thermometer recovery before the serial is known");

    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    [plugin bgEnterBackground];
    check(manager.scanning && [manager.scanServices containsObject:[CBUUID UUIDWithString:@"FFF0"]] &&
        [manager.scanServices containsObject:[CBUUID UUIDWithString:@"cdeacb80-5235-4c07-8846-93a37ee6b86d"]] && manager.connects == 0,
        @"The first background handoff scans for advertised Jumper services");
    const uint8_t manufacturer[] = {0x34, 0x12, 0x11, 0x22, 0x33, 0x44, 0xab, 0xcd};
    NSDictionary *advertisement = @{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:manufacturer length:sizeof(manufacturer)]};
    FakePeripheral *other = FakePeripheral.new;
    other.identifier = NSUUID.UUID;
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)other advertisementData:advertisement RSSI:@-50];
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)thermometer advertisementData:@{} RSSI:@-50];
    check(!temperatureStore.state[@"serial"] && manager.scanning && manager.connects == 0,
        @"Other thermometers and advertisements without manufacturer data do not connect");
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)thermometer advertisementData:advertisement RSSI:@-50];
    check([temperatureStore.state[@"serial"] isEqual:@"jtm11223344abcd"] && !manager.scanning && manager.connects == 1,
        @"The selected advertisement saves the derived identity and starts the connection");

    thermometer.state = CBPeripheralStateConnected;
    [plugin centralManager:(id)manager didConnectPeripheral:(id)thermometer];
    check(thermometer.subscriptions == 1 && !thermometer.lastRead, @"The discovered thermometer subscribes to the live characteristic");
    notify.notifying = YES;
    [plugin peripheral:(id)thermometer didUpdateNotificationStateForCharacteristic:(id)notify error:nil];
    const uint8_t packet[] = {0xaa, 0x33, 0x0e, 0x24, 0x0f};
    notify.value = [NSData dataWithBytes:packet length:sizeof(packet)];
    [plugin peripheral:(id)thermometer didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.temperatureReadings.count == 1 && [plugin.temperatureReadings[0][@"serial"] isEqual:@"jtm11223344abcd"],
        @"The first background temperature uses the advertised serial");

    [plugin bgEnterForeground];
    [plugin centralManager:(id)manager didDisconnectPeripheral:(id)thermometer error:nil];
    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    NSMutableDictionary *preferences = options.mutableCopy;
    preferences[@"notifyUpload"] = @NO;
    [plugin backgroundSetJumperThermometer:stepsCommand(preferences)];
    check([temperatureStore.state[@"serial"] isEqual:@"jtm11223344abcd"], @"Changing a notification preference retains the verified identity");
    manager.cached = @[thermometer];
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    [plugin bgEnterBackground];
    check(!manager.scanning && manager.connects == 2, @"The verified thermometer can reconnect directly");
}

static void testThermometerRestoration(void) {
    TestPlugin *plugin = TestPlugin.new;
    FakeCentral *manager = central();
    manager.state = CBManagerStateUnknown;
    FakePeripheral *watch = peripheral(YES);
    FakePeripheral *thermometer = FakePeripheral.new;
    thermometer.identifier = NSUUID.UUID;
    thermometer.state = CBPeripheralStateConnected;
    FakeService *service = FakeService.new;
    service.UUID = [CBUUID UUIDWithString:@"cdeacb80-5235-4c07-8846-93a37ee6b86d"];
    FakeCharacteristic *notify = FakeCharacteristic.new;
    notify.UUID = [CBUUID UUIDWithString:@"cdeacb81-5235-4c07-8846-93a37ee6b86d"];
    notify.properties = CBCharacteristicPropertyNotify;
    notify.notifying = YES;
    service.characteristics = @[notify];
    thermometer.services = @[service];
    [plugin prepare:savedState() store:MemoryStore.new central:manager];
    plugin.temperatureReadings = NSMutableArray.array;
    MemoryStore *temperatureStore = MemoryStore.new;
    NSDictionary *options = @{@"session":@{@"expiresAt":@(NSDate.date.timeIntervalSince1970 + 3600)},
        @"headers":@{@"X-Auth-Token":@"same-token"},
        @"source":@"mobile", @"device":@"jumper", @"readingType":@"temperature"};
    temperatureStore.state = @{@"configuration":options, @"serial":@"jtm112233445566"};
    [plugin setValue:temperatureStore forKeyPath:@"bgThermometer.store"];
    [plugin setValue:options forKeyPath:@"bgThermometer.options"];
    [plugin setValue:thermometer.identifier forKeyPath:@"bgThermometer.identifier"];
    [plugin setValue:temperatureStore.state[@"serial"] forKeyPath:@"bgThermometer.serial"];
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    [plugin centralManager:(id)manager willRestoreState:@{CBCentralManagerRestoredStatePeripheralsKey:@[watch, thermometer]}];
    check([plugin valueForKeyPath:@"bgThermometer.measurement"] == notify && [plugin valueForKey:@"bgPeripheral"] == watch,
        @"Independent legacy thermometer and watch subscriptions restore on the shared central");
    const uint8_t packet[] = {0xaa, 0x22, 0x0e, 0x24, 0xfe};
    notify.value = [NSData dataWithBytes:packet length:sizeof(packet)];
    [plugin peripheral:(id)thermometer didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.temperatureReadings.count == 1 &&
        [plugin.temperatureReadings[0][@"readingValue"][@"temperature"] isEqual:@36.2],
        @"A restored subscription delivers a live reading before JS or the powered-on callback");
    manager.state = CBManagerStatePoweredOn;
    [plugin centralManagerDidUpdateState:(id)manager];
    check(!thermometer.subscriptions && !thermometer.lastRead && !thermometer.lastWritten &&
        [plugin.watchDiagnostics.lastObject[@"message"][@"title"] isEqual:@"Thermometer connected"],
        @"A restored thermometer alerts without resubscribing or issuing other GATT commands");
    CDVInvokedUrlCommand *newToken = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"token":@"new-token"}]
        callbackId:@"new" className:@"BluetoothLePlugin" methodName:@"backgroundSyncJumperThermometerCredential"];
    [plugin backgroundSyncJumperThermometerCredential:newToken];
    [plugin centralManager:(id)manager didDisconnectPeripheral:(id)thermometer error:nil];
    [plugin peripheral:(id)thermometer didUpdateValueForCharacteristic:(id)notify error:nil];
    check(!temperatureStore.state && plugin.temperatureReadings.count == 1 &&
        [plugin valueForKey:@"bgPeripheral"] == watch && [plugin.bgStatus[@"ownsBluetooth"] boolValue],
        @"Revoking the thermometer drops late readings and keeps the active watch connection");
}

static void testOximeterStream(void) {
    TestPlugin *plugin = TestPlugin.new;
    FakeCentral *manager = central();
    FakePeripheral *oximeter = FakePeripheral.new;
    oximeter.identifier = NSUUID.UUID;
    FakeService *service = FakeService.new;
    service.UUID = [CBUUID UUIDWithString:@"cdeacb80-5235-4c07-8846-93a37ee6b86d"];
    FakeCharacteristic *notify = FakeCharacteristic.new;
    notify.UUID = [CBUUID UUIDWithString:@"cdeacb81-5235-4c07-8846-93a37ee6b86d"];
    notify.properties = CBCharacteristicPropertyNotify;
    service.characteristics = @[notify];
    oximeter.services = @[service];
    [plugin prepare:@{} store:MemoryStore.new central:manager];
    plugin.oximeterReadings = NSMutableArray.array;
    MemoryStore *store = MemoryStore.new;
    [plugin setValue:store forKeyPath:@"bgOximeter.store"];
    NSDictionary *options = @{@"deviceId":oximeter.identifier.UUIDString, @"patientId":@"patient", @"url":@"https://example.invalid/readings",
        @"session":@{@"accountId":@"patient", @"expiresAt":@(NSDate.date.timeIntervalSince1970 + 3600)},
        @"headers":@{@"X-Auth-Token":@"test-token"}, @"source":@"mobile", @"device":@"jumper", @"readingType":@"blood-oxygen"};
    UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
    [plugin backgroundSetJumperOximeter:stepsCommand(options)];
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    [plugin bgEnterBackground];
    check(manager.scanServices.count == 1 && [manager.scanServices containsObject:service.UUID],
        @"Oximeter-only monitoring scans its advertised service");
    const uint8_t serialBytes[] = {0x11, 0x22, 0x33, 0x44, 0xab, 0xcd, 0x99};
    NSDictionary *advertisement = @{CBAdvertisementDataManufacturerDataKey:[NSData dataWithBytes:serialBytes length:sizeof(serialBytes)]};
    [plugin centralManager:(id)manager didDiscoverPeripheral:(id)oximeter advertisementData:advertisement RSSI:@-50];
    check([store.state[@"serial"] isEqual:@"jpo11223344abcd"] && manager.connects == 1 && !manager.scanning,
        @"The authorized advertisement provides the established oximeter serial");
    oximeter.state = CBPeripheralStateConnected;
    [plugin centralManager:(id)manager didConnectPeripheral:(id)oximeter];
    notify.notifying = YES;
    [plugin peripheral:(id)oximeter didUpdateNotificationStateForCharacteristic:(id)notify error:nil];
    check(oximeter.subscriptions == 1 && !oximeter.lastRead, @"The oximeter subscribes directly to the reading stream");
    const uint8_t outOfRange[] = {0x81, 0, 0, 0};
    notify.value = [NSData dataWithBytes:outOfRange length:sizeof(outOfRange)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.oximeterQuietCompletion == nil && plugin.watchDiagnostics.count == 1,
        @"An out-of-range packet cannot start a reading");
    const uint8_t first[] = {0x81, 80, 96, 0};
    notify.value = [NSData dataWithBytes:first length:sizeof(first)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    dispatch_block_t firstCheck = plugin.oximeterQuietCompletion;
    check(firstCheck != nil && plugin.watchDiagnostics.count == 2 &&
        [plugin.watchDiagnostics.lastObject[@"message"][@"body"] isEqual:@"Your reading will be uploaded after you remove your finger from the pulse oximeter."],
        @"The first sample schedules the quiet check and posts the instructions");
    notify.value = [NSData dataWithBytes:outOfRange length:sizeof(outOfRange)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.oximeterQuietCompletion != firstCheck && !plugin.oximeterReadings.count && plugin.watchDiagnostics.count == 2,
        @"An out-of-range measurement packet keeps the active stream open");
    dispatch_block_t extendedCheck = plugin.oximeterQuietCompletion;
    const uint8_t last[] = {0x81, 83, 98, 0};
    notify.value = [NSData dataWithBytes:last length:sizeof(last)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.oximeterQuietCompletion != extendedCheck && !plugin.oximeterReadings.count && plugin.watchDiagnostics.count == 2,
        @"The next sample rearms the timer without posting or uploading");
    dispatch_block_t validCheck = plugin.oximeterQuietCompletion;
    notify.value = [NSData dataWithBytes:outOfRange length:sizeof(outOfRange)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.oximeterQuietCompletion != validCheck, @"Trailing out-of-range measurement packets also extend the wait");
    dispatch_block_t finalCheck = plugin.oximeterQuietCompletion;
    const uint8_t otherFrame[] = {0x80, 0, 0, 0};
    notify.value = [NSData dataWithBytes:otherFrame length:sizeof(otherFrame)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    check(plugin.oximeterQuietCompletion == finalCheck, @"Other packet types do not count as measurement activity");
    plugin.oximeterQuietCompletion();
    check(plugin.oximeterReadings.count == 1 && [plugin.oximeterReadings.firstObject[@"value"] isEqual:@[@98, @83]],
        @"The end of the quiet period uploads only the last valid pair");
    notify.value = [NSData dataWithBytes:last length:sizeof(last)];
    [plugin peripheral:(id)oximeter didUpdateValueForCharacteristic:(id)notify error:nil];
    dispatch_block_t interrupted = plugin.oximeterQuietCompletion;
    oximeter.state = CBPeripheralStateDisconnected;
    [plugin centralManager:(id)manager didDisconnectPeripheral:(id)oximeter error:nil];
    interrupted();
    check(plugin.oximeterReadings.count == 1, @"A stale callback after disconnect cannot upload a partial stream");
    plugin.oximeterQuietCompletion = nil;
}

static void testGlucoseConnectionNotifications(void) {
    for (NSUInteger scenario = 0; scenario < 3; scenario++) {
        FakeCentral *central = [FakeCentral new];
        central.state = CBManagerStatePoweredOn;
        FakePeripheral *meter = [FakePeripheral new];
        meter.identifier = NSUUID.UUID;
        meter.state = CBPeripheralStateDisconnected;
        central.cached = @[meter];
        TestPlugin *plugin = [TestPlugin new];
        [plugin prepare:@{} store:MemoryStore.new central:central];
        NSMutableDictionary *options = [@{@"session":@{@"expiresAt":@(NSDate.date.timeIntervalSince1970 + 3600)}} mutableCopy];
        if (scenario == 1) options[@"notifyConnection"] = @NO;
        [plugin setValue:options forKey:@"bgGlucoseOptions"];
        [plugin setValue:meter.identifier forKey:@"bgGlucoseID"];
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        [plugin bgEnterBackground];
        check(central.connects == 1 && plugin.watchDiagnostics.count == 0, @"A pending EMPECS connection stays silent");
        meter.state = CBPeripheralStateConnected;
        [plugin centralManager:(id)central didConnectPeripheral:(id)meter];
        [plugin centralManager:(id)central didConnectPeripheral:(id)meter];
        NSUInteger expected = scenario == 1 ? 0 : 1;
        check(plugin.watchDiagnostics.count == expected, @"A connected EMPECS meter alerts once when enabled");
        if (expected) check([plugin.watchDiagnostics[0][@"message"][@"title"] isEqual:@"Glucose meter connected"], @"Correct connection title");
        if (scenario == 2) [plugin bgEnterForeground];
        meter.state = CBPeripheralStateDisconnected;
        [plugin centralManager:(id)central didDisconnectPeripheral:(id)meter error:nil];
        [plugin centralManager:(id)central didDisconnectPeripheral:(id)meter error:nil];
        if (scenario == 0) {
            expected++;
            check([plugin.watchDiagnostics.lastObject[@"message"][@"title"] isEqual:@"Glucose meter disconnected"], @"Correct disconnection title");
        }
        check(plugin.watchDiagnostics.count == expected, @"Only the enabled background disconnection alerts");
    }
}

int main(void) {
    @autoreleasepool {
        testHostRestorationSwitch();
        CDVInvokedUrlCommand *startupInitialize = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{}] callbackId:@"startup" className:@"BluetoothLePlugin" methodName:@"initialize"];
        CDVInvokedUrlCommand *startupSuspend = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"disarm":@NO}] callbackId:@"startupStop" className:@"BluetoothLePlugin" methodName:@"backgroundStop"];
        for (NSNumber *appState in @[@(UIApplicationStateBackground), @(UIApplicationStateInactive)]) {
            UIApplication.sharedApplication.applicationState = appState.integerValue;
            TestPlugin *startup = [TestPlugin new];
            [startup prepare:savedState() store:[MemoryStore new] central:nil];
            launchPlugin = startup;
            [TestPlugin restoreAtLaunch:appState.integerValue == UIApplicationStateBackground ? nil : @{}];
            check(startup.managerCreations == 1 && [startup.bgStatus[@"ownsBluetooth"] boolValue], @"nil/empty scene launch options start native recovery");
            NSDictionary *event = startup.testEvents.firstObject;
            check([event[@"event"] isEqual:@"native_startup"] && [event[@"details"][@"recoveryEnabled"] boolValue] &&
                ![event[@"details"][@"legacyBluetoothHint"] boolValue] && event[@"details"][@"processId"], @"startup diagnostics identify saved recovery without inventing a launch reason");
            [TestPlugin restoreAtLaunch:@{}];
            check(startup.managerCreations == 1, @"repeated launch entry does not create another central");
            FakePeripheral *restoredDevice = peripheral(YES);
            restore(startup, startup.recreatedManager, restoredDevice);
            check(restoredDevice.subscriptions == 0 && startup.recreatedManager.connects == 0, @"scene startup reuses the restored subscription and connection");
            [startup backgroundStop:startupSuspend];
            NSUInteger initializations = MockForegroundInitializeCalls;
            [startup initialize:startupInitialize];
            check([startup.bgStatus[@"monitoring"] boolValue] && startup.recreatedManager.cancellations == 0 &&
                MockForegroundInitializeCalls == initializations, @"inactive/background startup JS cannot take native recovery ownership");
            receive(startup, restoredDevice);
            check(restoredDevice.writes.count == 1 && startup.posts.count == 1, @"scene launch handles restored ACK and mock delivery without JavaScript readiness");
            // A real foreground transition releases recovery, even while the
            // application is still inactive on its way to becoming active.
            UIApplication.sharedApplication.applicationState = UIApplicationStateInactive;
            [startup bgEnterForeground];
            [startup centralManager:(id)startup.recreatedManager didDisconnectPeripheral:(id)restoredDevice error:nil];
            check(![startup.bgStatus[@"ownsBluetooth"] boolValue], @"foreground entry hands the shared manager back to measurements");
            check(startup.recreatedManager.prematureCommands == 0, @"foreground handoff also defers cancellation until powered-on");
            UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
            startup.recreatedManager.state = CBManagerStateUnknown;
            [startup initialize:startupInitialize];
            check(MockForegroundInitializeCalls == initializations, @"foreground initialize waits for the early manager's unknown state");
            startup.recreatedManager.state = CBManagerStateResetting;
            [startup centralManagerDidUpdateState:(id)startup.recreatedManager];
            check(MockForegroundInitializeCalls == initializations, @"resetting cannot reject pending foreground initialization");
            startup.recreatedManager.state = CBManagerStatePoweredOff;
            [startup centralManagerDidUpdateState:(id)startup.recreatedManager];
            void (^staleInitialization)(void) = startup.settledState;
            check(MockForegroundInitializeCalls == initializations, @"transient powered-off does not reject pending initialization");
            startup.recreatedManager.state = CBManagerStatePoweredOn;
            [startup centralManagerDidUpdateState:(id)startup.recreatedManager];
            staleInitialization();
            check(MockForegroundInitializeCalls == initializations + 1 && MockForegroundInitializeState == CBManagerStatePoweredOn,
                @"settled powered-on registers the pending parent callback once");
            [startup initialize:startupInitialize];
            check(MockForegroundInitializeCalls == initializations + 2 && startup.managerCreations == 1, @"foreground initialization reuses the native launch manager");
        }
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        for (NSString *mode in @[@"missing", @"disabled", @"expired", @"account", @"pendingSetup"]) {
            NSMutableDictionary *state = savedState().mutableCopy;
            if ([mode isEqual:@"missing"]) state = [NSMutableDictionary dictionary];
            if ([mode isEqual:@"disabled"] || [mode isEqual:@"pendingSetup"]) state[@"armed"] = @NO;
            if ([mode isEqual:@"expired"]) state[@"session"] = @{@"accountId":@"synthetic-patient", @"expiresAt":@1};
            if ([mode isEqual:@"account"]) state[@"session"] = @{@"accountId":@"another-patient", @"expiresAt":@4000000000};
            TestPlugin *blockedStartup = [TestPlugin new];
            [blockedStartup prepare:state store:[MemoryStore new] central:nil];
            launchPlugin = blockedStartup;
            [TestPlugin restoreAtLaunch:@{}];
            check(![blockedStartup hasManager] && ![blockedStartup.bgStatus[@"ownsBluetooth"] boolValue], [mode stringByAppendingString:@" prevents early global manager creation"]);
        }
        TestPlugin *legacy = [TestPlugin new];
        [legacy prepare:@{} store:[MemoryStore new] central:nil]; launchPlugin = legacy;
        [TestPlugin restoreAtLaunch:@{UIApplicationLaunchOptionsBluetoothCentralsKey:@[@"cordova.bluetoothle-background.central.v1"]}];
        FakePeripheral *orphan = peripheral(YES);
        legacy.recreatedManager.scanning = YES;
        restore(legacy, legacy.recreatedManager, orphan); receive(legacy, orphan);
        check(legacy.recreatedManager.cancellations == 0 && legacy.recreatedManager.prematureCommands == 0 &&
            legacy.recreatedManager.isScanning, @"disabled restoration defers scan stop and orphan cancellation until powered-on");
        legacy.recreatedManager.state = CBManagerStatePoweredOn;
        [legacy centralManagerDidUpdateState:(id)legacy.recreatedManager];
        check(legacy.managerCreations == 1 && legacy.recreatedManager.cancellations == 1 && orphan.writes.count == 0 && legacy.posts.count == 0,
            @"legacy launch hint cancels disarmed orphan work without restoring effects");
        check(!legacy.recreatedManager.isScanning && legacy.recreatedManager.prematureCommands == 0, @"restored scan is stopped with a valid powered-on manager");
        [legacy centralManagerDidUpdateState:(id)legacy.recreatedManager];
        check(legacy.recreatedManager.cancellations == 1, @"a second state update does not repeat orphan cancellation");
        CDVInvokedUrlCommand *scanCommand = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"services":@[]}] callbackId:@"scan" className:@"BluetoothLePlugin" methodName:@"startScan"];
        legacy.recreatedManager.scanning = YES;
        [legacy startScan:scanCommand];
        [legacy centralManagerDidUpdateState:(id)legacy.recreatedManager];
        check(legacy.recreatedManager.isScanning, @"later foreground scan is not stopped by stale restoration cleanup");
        NSUInteger discoveries = MockForegroundDiscoveries;
        [legacy centralManager:(id)legacy.recreatedManager didDiscoverPeripheral:(id)orphan advertisementData:@{} RSSI:@(-50)];
        [legacy centralManager:(id)legacy.recreatedManager didDiscoverPeripheral:(id)orphan advertisementData:@{} RSSI:@(-51)];
        check(MockForegroundDiscoveries == discoveries + 2, @"disabled SOS forwards all foreground discoveries to the original plugin");
        NSArray *scanEvents = [legacy.testEvents filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *entry, NSDictionary *bindings) {
            return [entry[@"event"] isEqual:@"foreground_scan_result"];
        }]];
        check(scanEvents.count == 1, @"foreground discovery diagnostics record once per scan without suppressing callbacks");
        UIApplication.sharedApplication.applicationState = UIApplicationStateInactive;
        TestPlugin *foregroundRestoration = [TestPlugin new]; FakeCentral *foregroundRestorationManager = central(); foregroundRestorationManager.state = CBManagerStateUnknown;
        [foregroundRestoration prepare:savedState() store:[MemoryStore new] central:foregroundRestorationManager];
        [foregroundRestoration bgEnterForeground];
        FakePeripheral *foregroundOrphan = peripheral(YES);
        restore(foregroundRestoration, foregroundRestorationManager, foregroundOrphan);
        check(![foregroundRestoration.bgStatus[@"ownsBluetooth"] boolValue] && foregroundRestorationManager.prematureCommands == 0,
            @"late inactive restoration cannot reclaim ownership after foreground entry");
        foregroundRestorationManager.state = CBManagerStatePoweredOn;
        [foregroundRestoration centralManagerDidUpdateState:(id)foregroundRestorationManager];
        check(foregroundRestorationManager.cancellations == 1 && foregroundRestorationManager.connects == 0,
            @"foreground restoration retires the old connection without enabling SOS");
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        TestPlugin *foregroundStartup = [TestPlugin new];
        [foregroundStartup prepare:savedState() store:[MemoryStore new] central:nil]; launchPlugin = foregroundStartup;
        [TestPlugin restoreAtLaunch:@{}];
        check(foregroundStartup.managerCreations == 1 && ![foregroundStartup.bgStatus[@"ownsBluetooth"] boolValue], @"already active launch creates the manager without claiming background ownership");
        [foregroundStartup initialize:startupInitialize];
        NSUInteger waiting = MockForegroundInitializeCalls;
        foregroundStartup.recreatedManager.state = CBManagerStatePoweredOff;
        [foregroundStartup centralManagerDidUpdateState:(id)foregroundStartup.recreatedManager];
        foregroundStartup.settledState();
        check(MockForegroundInitializeCalls == waiting + 1 && MockForegroundInitializeState == CBManagerStatePoweredOff, @"stable disabled state resolves the pending parent initialization with its normal error");
        [foregroundStartup initialize:startupInitialize];
        check(MockForegroundInitializeCalls == waiting + 1, @"initialize on an already off launch manager also waits for a settled result");
        foregroundStartup.settledState();
        check(MockForegroundInitializeCalls == waiting + 2 && MockForegroundInitializeState == CBManagerStatePoweredOff, @"already off manager retains the normal parent initialization error");
        UIApplication.sharedApplication.applicationState = UIApplicationStateInactive;
        TestPlugin *reconnectStartup = [TestPlugin new];
        MemoryStore *reconnectStore = [MemoryStore new];
        [reconnectStartup prepare:savedState() store:reconnectStore central:nil]; launchPlugin = reconnectStartup;
        [TestPlugin restoreAtLaunch:nil];
        FakePeripheral *cachedDevice = peripheral(NO); cachedDevice.state = CBPeripheralStateDisconnected;
        reconnectStartup.recreatedManager.cached = @[cachedDevice];
        reconnectStartup.recreatedManager.state = CBManagerStatePoweredOn;
        [reconnectStartup centralManagerDidUpdateState:(id)reconnectStartup.recreatedManager];
        check(reconnectStartup.recreatedManager.connects == 1 && cachedDevice.delegate == reconnectStartup, @"inactive launch reconnects the saved watch without a restoration callback or JavaScript");
        cachedDevice.state = CBPeripheralStateConnected;
        [reconnectStartup centralManager:(id)reconnectStartup.recreatedManager didConnectPeripheral:(id)cachedDevice];
        check(cachedDevice.subscriptions == 1, @"native startup restores a missing subscription after reconnect");
        CDVInvokedUrlCommand *disableStartup = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"disarm":@YES}] callbackId:@"disable" className:@"BluetoothLePlugin" methodName:@"backgroundStop"];
        [reconnectStartup backgroundStop:disableStartup];
        check(![reconnectStartup.bgStatus[@"armed"] boolValue] && reconnectStore.state == nil && reconnectStartup.recreatedManager.cancellations == 1, @"explicit disable still revokes and tears down inactive startup recovery");
        launchPlugin = nil;
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        MemoryStore *store = [MemoryStore new]; TestPlugin *plugin = [TestPlugin new]; FakeCentral *manager = central(); FakePeripheral *device = peripheral(YES);
        [plugin prepare:savedState() store:store central:manager]; plugin.httpFailure = YES; restore(plugin, manager, device);
        check(device.delegate == plugin, @"delegate bound before notification callback");
        check([plugin.bgStatus[@"monitoring"] boolValue], @"restored subscription is immediately usable");
        check(device.subscriptions == 0 && manager.connects == 0, @"no competing connection or duplicate subscription");
        check(!manager.scanning, @"foreground scan is stopped");
        CDVInvokedUrlCommand *lateStartup = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{@"disarm":@NO}] callbackId:@"mock" className:@"BluetoothLePlugin" methodName:@"backgroundStop"];
        [plugin backgroundStop:lateStartup];
        check([plugin.bgStatus[@"monitoring"] boolValue] && manager.cancellations == 0, @"cold background JavaScript startup cannot suspend native recovery");
        receive(plugin, device);
        check(device.writes.count == 1 && plugin.posts.count == 1, @"restored notification ACK and HTTP are native");
        check([device.writes[0] isEqual:((FakeCharacteristic *)((FakeService *)device.services[0]).characteristics[0]).value], @"ACK echoes identical bytes");
        check(store.state[@"incidents"] != nil, @"native handler commits ledger");
        check([plugin.testEvents.lastObject[@"event"] isEqual:@"delivery_failed"], @"HTTP failure is distinct from ACK");
        TestPlugin *relaunched = [TestPlugin new]; FakeCentral *otherManager = central(); FakePeripheral *otherDevice = peripheral(YES);
        [relaunched prepare:store.state store:store central:otherManager]; restore(relaunched, otherManager, otherDevice); receive(relaunched, otherDevice);
        check(relaunched.posts.count == 0 && otherDevice.writes.count == 1, @"relaunch deduplicates HTTP and resumes ACK");
        [relaunched onReset]; check([relaunched.bgStatus[@"ownsBluetooth"] boolValue], @"WebView reset does not stop native recovery");
        CDVInvokedUrlCommand *logout = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{}] callbackId:@"mock" className:@"BluetoothLePlugin" methodName:@"backgroundSetSession"];
        [relaunched backgroundSetSession:logout];
        check(store.state == nil && ![relaunched.bgStatus[@"recoveryArmed"] boolValue], @"logout clears durable recovery without a dashboard");
        receive(relaunched, otherDevice);
        check(relaunched.posts.count == 0, @"late notification cannot deliver after logout");

        TestPlugin *partial = [TestPlugin new]; FakeCentral *partialManager = central(); FakePeripheral *partialDevice = peripheral(NO);
        NSArray *services = partialDevice.services; partialDevice.services = @[];
        [partial prepare:savedState() store:[MemoryStore new] central:partialManager]; restore(partial, partialManager, partialDevice);
        check(partialDevice.discoveries == 1, @"missing services resume discovery");
        partialDevice.services = services;
        [partial peripheral:(id)partialDevice didDiscoverServices:nil];
        check(partialDevice.characteristicDiscoveries == 1, @"discovered service resumes characteristics");
        [partial peripheral:(id)partialDevice didDiscoverCharacteristicsForService:services[0] error:nil];
        check(partialDevice.subscriptions == 1, @"missing subscription is enabled once");
        [partial centralManagerDidUpdateState:(id)partialManager];
        [partial peripheral:(id)partialDevice didDiscoverCharacteristicsForService:services[0] error:nil];
        check(partialDevice.subscriptions == 1, @"overlapping restoration callbacks do not duplicate a pending subscription");

        TestPlugin *pending = [TestPlugin new]; FakeCentral *pendingManager = central(); FakePeripheral *pendingDevice = peripheral(NO); pendingDevice.state = CBPeripheralStateConnecting;
        [pending prepare:savedState() store:[MemoryStore new] central:pendingManager]; restore(pending, pendingManager, pendingDevice);
        check(pendingManager.connects == 0 && pendingDevice.discoveries == 0, @"pending restored connection is retained");

        for (NSString *mode in @[@"disabled", @"expired", @"account", @"foreground"]) {
            NSMutableDictionary *state = savedState().mutableCopy;
            if ([mode isEqual:@"disabled"]) state[@"armed"] = @NO;
            if ([mode isEqual:@"expired"]) state[@"session"] = @{@"accountId":@"synthetic-patient", @"expiresAt":@1};
            if ([mode isEqual:@"account"]) state[@"session"] = @{@"accountId":@"another-patient", @"expiresAt":@4000000000};
            UIApplication.sharedApplication.applicationState = [mode isEqual:@"foreground"] ? UIApplicationStateActive : UIApplicationStateBackground;
            TestPlugin *blocked = [TestPlugin new]; FakeCentral *blockedManager = central(); FakePeripheral *blockedDevice = peripheral(YES);
            [blocked prepare:state store:[MemoryStore new] central:blockedManager]; restore(blocked, blockedManager, blockedDevice); receive(blocked, blockedDevice);
            check(blockedManager.cancellations == 1 && blocked.posts.count == 0 && blockedDevice.writes.count == 0, [mode stringByAppendingString:@" prevents restored effects"]);
        }
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        TestPlugin *history = [TestPlugin new];
        [history prepare:@{} store:[MemoryStore new] central:nil];
        check(![history.bgStatus[@"managerInitializedInProcess"] boolValue], @"fresh process has not initialized Bluetooth");
        CDVInvokedUrlCommand *initialize = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{}] callbackId:@"initialize" className:@"BluetoothLePlugin" methodName:@"initialize"];
        [history initialize:initialize];
        check([history.bgStatus[@"managerInitializedInProcess"] boolValue], @"foreground initialization records migration ordering history");
        FakeCentral *startingManager = central();
        [history prepare:@{} store:[MemoryStore new] central:startingManager];
        NSUInteger previousCallbacks = MockForegroundStateCallbacks;
        startingManager.state = CBManagerStateUnknown;
        [history centralManagerDidUpdateState:(id)startingManager];
        startingManager.state = CBManagerStateResetting;
        [history centralManagerDidUpdateState:(id)startingManager];
        check(MockForegroundStateCallbacks == previousCallbacks, @"temporary manager states do not fail foreground initialization");
        startingManager.state = CBManagerStatePoweredOn;
        [history centralManagerDidUpdateState:(id)startingManager];
        startingManager.state = CBManagerStatePoweredOff;
        [history centralManagerDidUpdateState:(id)startingManager];
        check(MockForegroundStateCallbacks == previousCallbacks + 1, @"initial powered-off waits briefly before failing startup");
        void (^staleOff)(void) = history.settledState;
        startingManager.state = CBManagerStatePoweredOn;
        [history centralManagerDidUpdateState:(id)startingManager];
        staleOff();
        check(MockForegroundStateCallbacks == previousCallbacks + 2, @"powered-on invalidates a stale powered-off initialization result");
        startingManager.state = CBManagerStatePoweredOff;
        [history centralManagerDidUpdateState:(id)startingManager];
        history.settledState();
        check(MockForegroundStateCallbacks == previousCallbacks + 3, @"stable powered-off retains the parent callback behavior");
        TestPlugin *setup = [TestPlugin new]; FakeCentral *setupManager = central();
        [setup prepare:savedState() store:[MemoryStore new] central:setupManager];
        setupManager.delegate = setup; setupManager.deferDisconnect = YES;
        FakePeripheral *foregroundDevice = peripheral(YES);
        [setup addForegroundPeripheral:foregroundDevice];
        CDVInvokedUrlCommand *prepareSetup = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{}] callbackId:@"setup" className:@"BluetoothLePlugin" methodName:@"backgroundPrepareAccessorySetup"];
        [setup backgroundPrepareAccessorySetup:prepareSetup];
        check([setup hasManager] && [setup.bgStatus[@"ownsBluetooth"] boolValue], @"setup retains ownership until foreground disconnection completes");
        foregroundDevice.state = CBPeripheralStateDisconnected;
        [setup centralManager:(id)setupManager didDisconnectPeripheral:(id)foregroundDevice error:nil];
        check(![setup hasManager] && setupManager.delegate == nil, @"setup releases the global manager instead of only stopping its scan");
        check([setup.bgStatus[@"ownsBluetooth"] boolValue] && setup.managerCreations == 0, @"picker reservation blocks legacy BLE and does not create a competing manager");
        CDVInvokedUrlCommand *finishSetup = [[CDVInvokedUrlCommand alloc] initWithArguments:@[@{}] callbackId:@"finish" className:@"BluetoothLePlugin" methodName:@"backgroundFinishAccessorySetup"];
        [setup backgroundFinishAccessorySetup:finishSetup];
        check([setup hasManager] && setup.managerCreations == 1, @"picker completion recreates one shared manager");
        check([setup.bgStatus[@"ownsBluetooth"] boolValue], @"recreated manager must report a ready state before foreground ownership is released");
        setup.recreatedManager.state = CBManagerStatePoweredOn;
        [setup centralManagerDidUpdateState:(id)setup.recreatedManager];
        check(![setup.bgStatus[@"ownsBluetooth"] boolValue] && [setup.bgStatus[@"armed"] boolValue], @"powered-on callback releases setup ownership while preserving SOS arming");
        [setup backgroundFinishAccessorySetup:finishSetup];
        check(setup.managerCreations == 1, @"repeated setup completion does not create another manager");
        UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
        MemoryStore *completedStore = [MemoryStore new];
        TestPlugin *completedPlugin = [TestPlugin new]; FakeCentral *completedManager = central(); FakePeripheral *completedDevice = peripheral(YES);
        [completedPlugin prepare:savedState() store:completedStore central:completedManager];
        restore(completedPlugin, completedManager, completedDevice); receive(completedPlugin, completedDevice);
        [completedPlugin peripheral:(id)completedDevice didWriteValueForCharacteristic:((FakeService *)completedDevice.services[0]).characteristics[1] error:nil];
        check([completedStore.state[@"incidents"][@"event"][@"acknowledged"] boolValue], @"real native write callback persists ACK completion into recovery storage");
        NSString *completedID = completedStore.state[@"incidents"][@"event"][@"incidentId"];
        NSMutableDictionary *laterState = completedStore.state.mutableCopy;
        NSMutableDictionary *laterIncidents = [laterState[@"incidents"] mutableCopy];
        NSMutableDictionary *laterIncident = [laterIncidents[@"event"] mutableCopy];
        laterIncident[@"lastReceived"] = @(NSProcessInfo.processInfo.systemUptime - 20);
        laterIncidents[@"event"] = laterIncident; laterState[@"incidents"] = laterIncidents;
        TestPlugin *laterPlugin = [TestPlugin new]; FakeCentral *laterManager = central(); FakePeripheral *laterDevice = peripheral(YES);
        [laterPlugin prepare:laterState store:[MemoryStore new] central:laterManager];
        restore(laterPlugin, laterManager, laterDevice); receive(laterPlugin, laterDevice);
        check(laterPlugin.posts.count == 1 && ![laterPlugin.posts[0][@"incidentId"] isEqual:completedID], @"native restored later SOS delivers once with a new incident identity");
        [laterPlugin backgroundStop:disableStartup];
        [laterPlugin centralManager:(id)laterManager didDisconnectPeripheral:(id)laterDevice error:nil];
        UIApplication.sharedApplication.applicationState = UIApplicationStateActive;
        CDVInvokedUrlCommand *configureAgain = [[CDVInvokedUrlCommand alloc] initWithArguments:@[savedState()[@"configuration"]] callbackId:@"configureAgain" className:@"BluetoothLePlugin" methodName:@"backgroundConfigure"];
        [laterPlugin backgroundConfigure:configureAgain];
        NSDictionary *configuredIncidents = [laterPlugin valueForKey:@"bgSaved"][@"incidents"];
        check(configuredIncidents.count == 0, @"explicit disable and reconfigure discard the previous in-memory incident ledger");
        check(laterPlugin.posts.count == 1, @"resetting the disabled monitor never replays a request");
        testHistoryPackets();
        testHistoryTimeZones();
        testBackgroundHistory();
        testAdvertisedHistorySerial();
        testAdvertisedSerialRecoveryEdges();
        testPOHistoryPackets();
        testBackgroundPOHistory();
        testBackgroundHeartRate();
        testBackgroundSteps();
        testConnectionReadySteps();
        testWatchDiagnostics();
        testBackgroundSOSAlerts();
        testGlucoseConnectionNotifications();
        testBackgroundGlucoseClockAndCredentials();
        testLiveReadingSerialPrefix();
        testThermometerFirstReading();
        testThermometerRestoration();
        testOximeterStream();
        printf("Native restoration/ownership and BP/PO/steps history passed (%lu checks), using mocked UIKit/Bluetooth/HTTP/Keychain.\n", (unsigned long)checks);
    }
}
