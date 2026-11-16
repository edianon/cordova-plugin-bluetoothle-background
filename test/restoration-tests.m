#import "BLEBackgroundPlugin.h"
#import "BLEBackgroundBPHistory.h"
#import "BLEBackgroundPOHistory.h"
#import "BLEBackgroundStore.h"

static NSUInteger checks;
extern NSUInteger MockForegroundStateCallbacks;
extern NSUInteger MockForegroundInitializeCalls;
extern CBManagerState MockForegroundInitializeState;
extern NSUInteger MockForegroundDiscoveries;
static void check(BOOL condition, NSString *message) { checks++; if (!condition) { NSLog(@"FAIL: %@", message); exit(1); } }
@interface BLEBackgroundPlugin (Testing)
+ (instancetype)sharedPlugin;
- (BOOL)bgInstallConfiguration:(NSDictionary *)configuration error:(NSError **)error;
- (NSDictionary *)bgStatus;
- (void)bgEnterForeground;
- (void)bgRecord:(NSString *)event details:(NSDictionary *)details;
- (void)bgPost:(NSDictionary *)incident reporting:(NSDictionary *)reporting completion:(void (^)(NSError *, NSInteger))completion;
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
@end
@implementation FakePeripheral
- (void)discoverServices:(NSArray *)services { self.discoveries++; }
- (void)discoverCharacteristics:(NSArray *)characteristics forService:(CBService *)service { self.characteristicDiscoveries++; }
- (void)setNotifyValue:(BOOL)value forCharacteristic:(FakeCharacteristic *)characteristic { self.subscriptions++; }
- (NSUInteger)maximumWriteValueLengthForType:(CBCharacteristicWriteType)type { return 512; }
- (void)writeValue:(NSData *)value forCharacteristic:(CBCharacteristic *)characteristic type:(CBCharacteristicWriteType)type { [self.writes addObject:value]; }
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
@end
@implementation FakeCentral
- (void)stopScan { if (self.state != CBManagerStatePoweredOn) { self.prematureCommands++; return; } self.scanning = NO; }
- (void)cancelPeripheralConnection:(FakePeripheral *)peripheral {
    if (self.state != CBManagerStatePoweredOn) { self.prematureCommands++; return; }
    self.cancellations++; peripheral.state = self.deferDisconnect ? CBPeripheralStateDisconnecting : CBPeripheralStateDisconnected;
}
- (void)connectPeripheral:(FakePeripheral *)peripheral options:(NSDictionary *)options { self.connects++; peripheral.state = CBPeripheralStateConnecting; }
- (NSArray *)retrievePeripheralsWithIdentifiers:(NSArray *)identifiers { return self.cached ?: @[]; }
@end
@interface TestPlugin : BLEBackgroundPlugin
@property(nonatomic) NSMutableArray *testEvents;
@property(nonatomic) NSMutableArray *posts;
@property(nonatomic) BOOL httpFailure;
@property(nonatomic) NSMutableArray *historyPosts;
@property(nonatomic) NSMutableArray<NSNumber *> *historyStatuses;
@property(nonatomic, copy) void (^historyReply)(NSError *, NSInteger);
@property(nonatomic) BOOL deferHistoryReply;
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
    self.testEvents = [NSMutableArray array]; self.posts = [NSMutableArray array];
    self.historyPosts = [NSMutableArray array]; self.historyStatuses = [NSMutableArray array];
    [self setValue:store forKey:@"bgStore"];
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
- (void)bgAfterManagerStateSettles:(void (^)(void))completion { self.settledState = completion; }
- (void)bgPost:(NSDictionary *)incident reporting:(NSDictionary *)reporting completion:(void (^)(NSError *, NSInteger))completion {
    if (reporting[@"body"][@"readings"]) {
        [self.historyPosts addObject:reporting];
        if (self.deferHistoryReply) { self.historyReply = completion; return; }
        NSInteger status = self.historyStatuses.count ? self.historyStatuses.firstObject.integerValue : 200;
        if (self.historyStatuses.count) [self.historyStatuses removeObjectAtIndex:0];
        completion(nil, status);
        return;
    }
    [self.posts addObject:incident];
    completion(self.httpFailure ? [NSError errorWithDomain:@"MockHTTP" code:503 userInfo:nil] : nil, self.httpFailure ? 503 : 200);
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

static void testBackgroundHistory(void) {
    UIApplication.sharedApplication.applicationState = UIApplicationStateBackground;
    NSString *serial = @"bpwcbbf612f15f3";
    for (NSString *mode in @[@"success", @"probeFailure", @"batchFailure", @"sameSecond", @"accountMismatch", @"handoff"]) {
        NSMutableDictionary *state = historyState().mutableCopy;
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
        [tail appendData:bpPacket(0x14, 99, 130)];
        [tail appendData:bpPacket(0x14, UINT32_MAX, 0)];
        notifyHistory(plugin, device, bpPacket(0x42, 0, 0));
        notifyHistory(plugin, device, [record subdataWithRange:NSMakeRange(0, 8)]);
        notifyHistory(plugin, device, tail);
        check(device.writes.count == 1 && plugin.posts.count == 1 && plugin.historyPosts.count == 0,
            @"history does not consume SOS and the ACK waits for the pending GATT write");
        [plugin peripheral:(id)device didWriteValueForCharacteristic:((FakeService *)device.services[0]).characteristics[1] error:nil];
        check(device.writes.count == 2 && ((const uint8_t *)[device.writes[1] bytes])[0] == 0x42, @"queued SOS ACK runs after the history command write");
        NSDictionary *probe = [plugin.historyPosts.firstObject[@"body"][@"readings"] firstObject];
        check([probe[@"serial"] isEqual:serial] && [probe[@"manual"] isEqual:@"false"] &&
            [probe[@"timezone"] isEqual:NSTimeZone.localTimeZone.name] && [probe[@"readingValue"][@"pulseRate"] isEqual:@81],
            @"native payload uses the watch serial, current time zone and API field names");
        if ([mode isEqual:@"handoff"]) {
            [plugin bgEnterForeground];
            plugin.historyReply(nil, 200);
            plugin.historyReply = nil;
        }
        BOOL onePost = [mode isEqual:@"probeFailure"] || [mode isEqual:@"handoff"];
        check(plugin.historyPosts.count == (onePost ? 1 : 2), @"only a successful and current probe allows the batch");
        NSInteger expectedCursor = [mode isEqual:@"success"] ? 102 : [mode isEqual:@"batchFailure"] ? 101 : 99;
        check([cursor.state[@"timestamps"][serial] integerValue] == expectedCursor, @"persist only the latest safely completed upload timestamp");
        if ([mode isEqual:@"success"]) {
            NSArray *remaining = plugin.historyPosts[1][@"body"][@"readings"];
            check([probe[@"value"] isEqual:@[@120,@75,@81]] && remaining.count == 1 &&
                [probe[@"date"] hasSuffix:@"Z"] && [remaining[0][@"date"] hasSuffix:@"Z"] &&
                [probe[@"date"] compare:remaining[0][@"date"]] == NSOrderedAscending,
                @"oldest reading is probed first and remaining readings are batched in UTC");
            notifyHistory(plugin, device, bpPacket(0x73, 2, 0));
            check(device.writes.count == 2, @"new BP notification queues history behind the active SOS ACK");
            [plugin peripheral:(id)device didWriteValueForCharacteristic:((FakeService *)device.services[0]).characteristics[1] error:nil];
            check(device.writes.count == 3 && ((const uint8_t *)[device.writes[2] bytes])[0] == 0x14, @"new BP notification refreshes on the same connection");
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
        NSDictionary *probe = [plugin.historyPosts.firstObject[@"body"][@"readings"] firstObject];
        check([probe[@"serial"] isEqual:serial] && [probe[@"readingType"] isEqual:@"po-reading"] &&
            [probe[@"device"] isEqual:options[@"device"]] && [probe[@"source"] isEqual:options[@"source"]] &&
            [probe[@"manual"] isEqual:@"false"] && [probe[@"value"] isEqual:@[@96, @0]], @"PO uploads the oldest eligible sample first");
        check(plugin.historyPosts.count == statuses.count, @"PO only sends the batch after a successful probe");
        if (statuses.count == 2) {
            NSArray *batch = plugin.historyPosts.lastObject[@"body"][@"readings"];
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
                NSArray *updated = plugin.historyPosts.lastObject[@"body"][@"readings"];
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

int main(void) {
    @autoreleasepool {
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
        testPOHistoryPackets();
        testBackgroundPOHistory();
        printf("Native restoration/ownership and BP/PO history passed (%lu checks), using mocked UIKit/Bluetooth/HTTP/Keychain.\n", (unsigned long)checks);
    }
}
