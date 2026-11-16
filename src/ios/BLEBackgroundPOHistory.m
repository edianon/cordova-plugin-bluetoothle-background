#import "BLEBackgroundPOHistory.h"

@interface BLEBackgroundPOHistory ()
@property(nonatomic, readwrite) BLEHistoryResult result;
@property(nonatomic) NSString *serial;
@property(nonatomic) NSCalendar *calendar;
@property(nonatomic) NSDate *day;
@property(nonatomic) NSDate *lastDay;
@property(nonatomic) uint32_t cutoff;
@property(nonatomic) uint8_t uploadedSpO2;
@property(nonatomic) uint8_t packetCount;
@property(nonatomic) uint8_t intervalMinutes;
@property(nonatomic) NSMutableDictionary<NSNumber *, NSData *> *packets;
@property(nonatomic) NSMutableArray<NSDictionary *> *records;
#if DEBUG
@property(nonatomic) uint32_t latestTimestamp;
@property(nonatomic) uint8_t latestSpO2;
#endif
@end

@implementation BLEBackgroundPOHistory
- (instancetype)initWithSerial:(NSString *)serial lastUploadedTimestamp:(uint32_t)timestamp spo2:(uint8_t)spo2 now:(NSDate *)now {
    self = [super init];
    if (self) {
        _serial = [serial copy];
        _cutoff = timestamp;
        _uploadedSpO2 = spo2;
        _calendar = BLEWatchHistoryCalendar();
        _lastDay = [_calendar startOfDayForDate:now];
        NSDate *firstDay = [_calendar dateByAddingUnit:NSCalendarUnitDay value:-29 toDate:_lastDay options:0];
        NSDate *cutoffDay = [_calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:timestamp]];
        _day = [[firstDay laterDate:cutoffDay] earlierDate:_lastDay];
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
    uint8_t bytes[16] = {0x2d, anchor & 0xff, (anchor >> 8) & 0xff, (anchor >> 16) & 0xff, anchor >> 24};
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
    if (bytes[0] == 0xad) { self.result = BLEHistoryFailed; return; }
    if (bytes[0] != 0x2d) return;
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

    for (NSUInteger index = 1; index < self.packetCount; index++) {
        const uint8_t *data = self.packets[@(index)].bytes;
        NSUInteger offset = index == 1 ? 6 : 2;
        NSUInteger sample = index == 1 ? 0 : 9 + (index - 2) * 13;
        for (; offset < 15 && sample * self.intervalMinutes < 24 * 60; offset++, sample++) {
            uint8_t oxygen = data[offset];
            if (!oxygen) continue;
            uint32_t timestamp = (uint32_t)self.day.timeIntervalSince1970 + (uint32_t)(sample * self.intervalMinutes * 60);
#if DEBUG
            // Days and slots arrive here in chronological order, before upload filtering.
            self.latestTimestamp = timestamp;
            self.latestSpO2 = oxygen;
#endif
            if (timestamp > self.cutoff || (timestamp == self.cutoff && oxygen != self.uploadedSpO2)) {
                [self.records addObject:@{@"timestamp":@(timestamp), @"value":@[@(oxygen), @0]}];
            }
        }
    }
    [self finishDay];
}

- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete) return @[];
    return BLEWatchHistoryPayloads(self.records, @[@"spo2", @"pulseRate"], self.serial, metadata, phoneTimeZone);
}

#if DEBUG
- (NSDictionary *)latestReadingWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete || !self.latestSpO2) return nil;
    NSDictionary *record = @{@"timestamp":@(self.latestTimestamp), @"value":@[@(self.latestSpO2), @0]};
    return BLEWatchHistoryPayloads(@[record], @[@"spo2", @"pulseRate"], self.serial, metadata, phoneTimeZone).firstObject[@"payload"];
}
#endif
@end
