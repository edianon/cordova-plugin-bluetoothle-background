#import "BLEBackgroundBPHistory.h"

static const NSUInteger recordsPerPage = 50;
static const NSUInteger maximumPages = 10;

@interface BLEBackgroundBPHistory ()
@property(nonatomic, readwrite) BLEHistoryResult result;
@property(nonatomic) NSString *serial;
@property(nonatomic) uint32_t cutoff;
@property(nonatomic) uint32_t pageAnchor;
@property(nonatomic) uint32_t oldestInPage;
@property(nonatomic) NSUInteger pageCount;
@property(nonatomic) NSUInteger receivedCount;
@property(nonatomic) NSMutableOrderedSet<NSDictionary *> *records;
@end

@implementation BLEBackgroundBPHistory
+ (NSString *)serialFromSystemID:(NSData *)systemID {
    if (systemID.length != 8) return nil;
    const uint8_t *bytes = systemID.bytes;
    // Observed Urion System ID layout. The two middle bytes are padding.
    if (bytes[3] != 0 || bytes[4] != 0) return nil;
    if (!(bytes[7] | bytes[6] | bytes[5] | bytes[2] | bytes[1] | bytes[0])) return nil;
    return [NSString stringWithFormat:@"bpw%02x%02x%02x%02x%02x%02x", bytes[7], bytes[6], bytes[5], bytes[2], bytes[1], bytes[0]];
}

+ (BOOL)validUploadOptions:(NSDictionary *)options {
    if (![options isKindOfClass:NSDictionary.class] || !BLEWatchHistoryValidEndpoint(options[@"url"], options[@"headers"])) return NO;
    for (NSString *key in @[@"device", @"readingType", @"source"]) {
        if (![options[key] isKindOfClass:NSString.class] || ![options[key] length]) return NO;
    }
    return YES;
}

BOOL BLEWatchHistoryValidEndpoint(id urlString, id headers) {
    if (![urlString isKindOfClass:NSString.class]) return NO;
    NSURL *url = [NSURL URLWithString:urlString];
    if (![url.scheme.lowercaseString isEqual:@"https"] || !url.host.length || url.user || url.password || url.fragment) return NO;
    if (![headers isKindOfClass:NSDictionary.class] || ![headers count]) return NO;
    BOOL hasToken = NO;
    for (id name in headers) {
        id value = headers[name];
        if (![name isKindOfClass:NSString.class] || ![name length] || ![value isKindOfClass:NSString.class] ||
            [name rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound ||
            [value rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].location != NSNotFound) return NO;
        if ([name caseInsensitiveCompare:@"x-auth-token"] == NSOrderedSame && [value length]) hasToken = YES;
    }
    return hasToken;
}

- (instancetype)initWithSerial:(NSString *)serial afterTimestamp:(uint32_t)timestamp {
    self = [super init];
    if (self) {
        _serial = [serial copy];
        _cutoff = timestamp;
        _records = [NSMutableOrderedSet orderedSet];
    }
    return self;
}

- (NSData *)beginPage {
    self.pageCount++;
    self.receivedCount = 0;
    self.oldestInPage = UINT32_MAX;
    self.result = BLEHistoryReceiving;
    uint32_t anchor = self.pageAnchor;
    uint8_t bytes[16] = {0x14, anchor & 0xff, (anchor >> 8) & 0xff, (anchor >> 16) & 0xff, anchor >> 24,
        anchor ? 1 : 0, recordsPerPage};
    for (NSUInteger i = 0; i < 15; i++) bytes[15] += bytes[i];
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

- (void)receivePacket:(NSData *)packet {
    if (self.result != BLEHistoryReceiving || packet.length != 16) return;
    // The shared frame decoder has already checked the checksum.
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] == 0x94) { self.result = BLEHistoryFailed; return; }
    if (bytes[0] != 0x14) return;
    uint32_t timestamp = (uint32_t)bytes[1] | ((uint32_t)bytes[2] << 8) |
        ((uint32_t)bytes[3] << 16) | ((uint32_t)bytes[4] << 24);
    if (timestamp == UINT32_MAX) { self.result = BLEHistoryComplete; return; }
    if (!timestamp || timestamp > self.oldestInPage || (self.pageAnchor && timestamp > self.pageAnchor)) {
        self.result = BLEHistoryFailed; return;
    }
    self.oldestInPage = timestamp;
    if (timestamp > self.cutoff) {
        [self.records addObject:@{@"timestamp":@(timestamp), @"value":@[@(bytes[6]), @(bytes[5]), @(bytes[7])]}];
    }
    if (++self.receivedCount < recordsPerPage) return;
    if (timestamp <= self.cutoff) { self.result = BLEHistoryComplete; return; }
    // A page can include its starting timestamp. Deduplicate that overlap and
    // require progress before continuing so a watch cannot repeat a full page forever.
    if (timestamp == self.pageAnchor || self.pageCount >= maximumPages) {
        self.result = BLEHistoryFailed; return;
    }
    self.pageAnchor = timestamp;
    self.result = BLEHistoryNextPage;
}

- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete) return @[];
    NSArray *sorted = [self.records.array sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"timestamp" ascending:YES]]];
    return BLEWatchHistoryPayloads(sorted, @[@"systolic", @"diastolic", @"pulseRate"], self.serial, metadata, phoneTimeZone);
}
@end

NSCalendar *BLEWatchHistoryCalendar(void) {
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Manila"];
    return calendar;
}

NSArray<NSDictionary *> *BLEWatchHistoryReadings(NSArray<NSDictionary *> *records, NSTimeZone *phoneTimeZone,
    NSDictionary *(^payload)(NSArray *values, NSString *date)) {
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    NSCalendar *watchCalendar = BLEWatchHistoryCalendar();
    NSCalendar *phoneCalendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    phoneCalendar.timeZone = phoneTimeZone;
    NSCalendarUnit clockUnits = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
        NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond;
    NSMutableArray *readings = [NSMutableArray arrayWithCapacity:records.count];
    for (NSDictionary *record in records) {
        // Match the foreground parser. Decode the watch's Manila clock time
        // and interpret those same calendar fields in the phone's time zone.
        NSDate *watchDate = [NSDate dateWithTimeIntervalSince1970:[record[@"timestamp"] doubleValue]];
        NSDateComponents *clockTime = [watchCalendar components:clockUnits fromDate:watchDate];
        NSDate *readingDate = [phoneCalendar dateFromComponents:clockTime];
        if (!readingDate) return @[];
        [readings addObject:@{@"timestamp":record[@"timestamp"],
            @"payload":payload(record[@"value"], [formatter stringFromDate:readingDate])}];
    }
    return readings;
}

NSArray<NSDictionary *> *BLEWatchHistoryPayloads(NSArray<NSDictionary *> *records, NSArray<NSString *> *valueKeys,
    NSString *serial, NSDictionary *metadata, NSTimeZone *phoneTimeZone) {
    return BLEWatchHistoryReadings(records, phoneTimeZone, ^NSDictionary *(NSArray *values, NSString *date) {
        return @{@"serial":serial, @"device":metadata[@"device"], @"readingType":metadata[@"readingType"],
            @"source":metadata[@"source"], @"manual":@"false", @"date":date, @"timezone":phoneTimeZone.name,
            @"readingValue":[NSDictionary dictionaryWithObjects:values forKeys:valueKeys], @"value":values};
    });
}
