#import "BLEBackgroundPOHistory.h"

@interface BLEBackgroundAutomaticHistory ()
@property(nonatomic, readwrite) BLEHistoryResult result;
@property(nonatomic) NSString *serial;
@property(nonatomic) NSCalendar *calendar;
@property(nonatomic) NSDate *day;
@property(nonatomic) NSDate *lastDay;
@property(nonatomic) uint8_t command;
@property(nonatomic) uint32_t cutoff;
@property(nonatomic) uint8_t uploadedValue;
@property(nonatomic) uint8_t packetCount;
@property(nonatomic) uint8_t intervalMinutes;
@property(nonatomic) NSMutableDictionary<NSNumber *, NSData *> *packets;
@property(nonatomic) NSMutableArray<NSDictionary *> *records;
@property(nonatomic) NSDictionary *latestRecord;
@end

@implementation BLEBackgroundAutomaticHistory
- (instancetype)initWithSerial:(NSString *)serial command:(uint8_t)command firstDay:(NSDate *)firstDay lastDay:(NSDate *)lastDay
    cutoff:(uint32_t)cutoff uploadedValue:(uint8_t)uploadedValue {
    self = [super init];
    if (self) {
        _serial = [serial copy];
        _command = command;
        _cutoff = cutoff;
        _uploadedValue = uploadedValue;
        _calendar = BLEWatchHistoryCalendar();
        _day = firstDay;
        _lastDay = lastDay;
        _packets = [NSMutableDictionary dictionary];
        _records = [NSMutableArray array];
    }
    return self;
}

- (NSData *)beginPage {
    self.result = BLEHistoryReceiving;
    self.packetCount = 0;
    [self.packets removeAllObjects];
    // Noon identifies the requested Manila calendar day.
    uint32_t anchor = (uint32_t)(self.day.timeIntervalSince1970 + 12 * 60 * 60);
    uint8_t bytes[16] = {self.command, anchor & 0xff, (anchor >> 8) & 0xff, (anchor >> 16) & 0xff, anchor >> 24};
    for (NSUInteger i = 0; i < 15; i++) bytes[15] += bytes[i];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

- (void)finishDay {
    if ([self.day isEqualToDate:self.lastDay]) {
        self.result = BLEHistoryComplete;
    } else {
        self.day = [self.calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:self.day options:0];
        self.result = BLEHistoryNextPage;
    }
}

- (void)receivePacket:(NSData *)packet {
    if (self.result != BLEHistoryReceiving || packet.length != 16) return;
    // The shared frame decoder has already checked the checksum.
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] == (self.command | 0x80)) { self.result = BLEHistoryFailed; return; }
    if (bytes[0] != self.command) return;
    uint8_t sequence = bytes[1];
    if (!self.packetCount) {
        if (sequence == 0xff) { [self finishDay]; return; }
        if (sequence != 0 || bytes[2] < 2 || !bytes[3]) { self.result = BLEHistoryFailed; return; }
        self.packetCount = bytes[2];
        self.intervalMinutes = bytes[3];
    }
    NSData *previous = self.packets[@(sequence)];
    if (sequence >= self.packetCount || (previous && ![previous isEqualToData:packet])) {
        self.result = BLEHistoryFailed; return;
    }
    if (sequence == 1) {
        uint32_t source = (uint32_t)bytes[2] | ((uint32_t)bytes[3] << 8) | ((uint32_t)bytes[4] << 16) | ((uint32_t)bytes[5] << 24);
        NSDate *sourceDay = [self.calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:source]];
        if (![sourceDay isEqualToDate:self.day]) { self.result = BLEHistoryFailed; return; }
    }
    self.packets[@(sequence)] = packet;
    if (self.packets.count != self.packetCount) return;

    NSUInteger slots = (24 * 60 + self.intervalMinutes - 1) / self.intervalMinutes;
    NSUInteger available = 9 + (self.packetCount - 2) * 13;
    for (NSUInteger slot = 0; slot < MIN(slots, available); slot++) {
        NSUInteger sequence = slot < 9 ? 1 : 2 + (slot - 9) / 13;
        NSUInteger offset = slot < 9 ? 6 + slot : 2 + (slot - 9) % 13;
        const uint8_t *data = self.packets[@(sequence)].bytes;
        uint8_t value = data[offset];
        if (!value) continue;
        uint32_t timestamp = (uint32_t)self.day.timeIntervalSince1970 + (uint32_t)(slot * self.intervalMinutes * 60);
        self.latestRecord = @{@"timestamp":@(timestamp), @"value":[self valuesForSample:value]};
        if (timestamp > self.cutoff || (timestamp == self.cutoff && value != self.uploadedValue)) {
            [self.records addObject:self.latestRecord];
        }
    }
    [self finishDay];
}

- (NSArray *)valuesForSample:(uint8_t)value { return @[@(value)]; }

@end

@implementation BLEBackgroundPOHistory
- (instancetype)initWithSerial:(NSString *)serial lastUploadedTimestamp:(uint32_t)timestamp spo2:(uint8_t)spo2 now:(NSDate *)now {
    NSCalendar *calendar = BLEWatchHistoryCalendar();
    NSDate *lastDay = [calendar startOfDayForDate:now];
    NSDate *firstDay = [calendar dateByAddingUnit:NSCalendarUnitDay value:-29 toDate:lastDay options:0];
    NSDate *cutoffDay = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:timestamp]];
    return [super initWithSerial:serial command:0x2d firstDay:[[firstDay laterDate:cutoffDay] earlierDate:lastDay]
        lastDay:lastDay cutoff:timestamp uploadedValue:spo2];
}

- (NSArray *)valuesForSample:(uint8_t)value { return @[@(value), @0]; }

- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete) return @[];
    return BLEWatchHistoryPayloads(self.records, @[@"spo2", @"pulseRate"], self.serial, metadata, phoneTimeZone);
}

#if DEBUG
- (NSDictionary *)latestReadingWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete || !self.latestRecord) return nil;
    return BLEWatchHistoryPayloads(@[self.latestRecord], @[@"spo2", @"pulseRate"], self.serial, metadata, phoneTimeZone).firstObject[@"payload"];
}
#endif
@end

@implementation BLEBackgroundHeartRateHistory
- (instancetype)initWithSerial:(NSString *)serial notificationDate:(NSDate *)date {
    NSDate *day = [BLEWatchHistoryCalendar() startOfDayForDate:date];
    return [super initWithSerial:serial command:0x15 firstDay:day lastDay:day cutoff:0 uploadedValue:0];
}

- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete || !self.latestRecord) return @[];
    return BLEWatchHistoryReadings(@[self.latestRecord], phoneTimeZone, ^NSDictionary *(NSArray *values, NSString *date) {
        return @{@"serial":self.serial, @"device":metadata[@"device"], @"date":date, @"timezone":phoneTimeZone.name,
            @"heartRate":values.firstObject};
    });
}
@end
