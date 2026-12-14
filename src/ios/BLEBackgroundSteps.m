#import "BLEBackgroundSteps.h"
#import "BLEBackgroundBPHistory.h"

@interface BLEBackgroundSteps ()
@property(nonatomic, readwrite) BLEHistoryResult result;
@property(nonatomic) NSString *serial;
@property(nonatomic) NSMutableDictionary<NSNumber *, NSData *> *frames;
@property(nonatomic) NSArray<NSDictionary *> *records;
@end

static NSInteger StepBCD(uint8_t value) {
    if ((value >> 4) > 9 || (value & 0x0f) > 9) return -1;
    return (value >> 4) * 10 + (value & 0x0f);
}

static uint32_t StepUInt24(const uint8_t *bytes) {
    return ((uint32_t)bytes[0] << 16) | ((uint32_t)bytes[1] << 8) | bytes[2];
}

static NSDate *StepDate(NSString *value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSISO8601DateFormatter *formatter = NSISO8601DateFormatter.new;
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *date = [formatter dateFromString:value];
    if (date) return date;
    formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime;
    return [formatter dateFromString:value];
}

@implementation BLEBackgroundSteps
- (instancetype)initWithSerial:(NSString *)serial {
    self = [super init];
    if (self) {
        _serial = [serial copy];
        _frames = [NSMutableDictionary dictionary];
        _records = @[];
    }
    return self;
}

- (NSData *)beginPage {
    uint8_t bytes[16] = {0x07};
    bytes[15] = 0x07; // Day offset zero and sum8 checksum.
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

- (void)receivePacket:(NSData *)packet {
    if (self.result != BLEHistoryReceiving || packet.length != 16) return;
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] == 0x87) { self.result = BLEHistoryFailed; return; }
    if (bytes[0] != 0x07 || bytes[2] != 0) return;
    NSNumber *index = @(bytes[1]);
    NSData *previous = self.frames[index];
    if (bytes[1] > 1 || (previous && ![previous isEqualToData:packet])) {
        self.result = BLEHistoryFailed;
        return;
    }
    self.frames[index] = [packet copy];
    if (self.frames.count != 2) return;

    const uint8_t *activity = self.frames[@0].bytes;
    const uint8_t *sleep = self.frames[@1].bytes;
    if (memcmp(activity + 3, sleep + 3, 3) != 0) { self.result = BLEHistoryFailed; return; }
    NSCalendar *calendar = BLEWatchHistoryCalendar();
    NSDateComponents *day = NSDateComponents.new;
    day.year = 2000 + StepBCD(activity[3]);
    day.month = StepBCD(activity[4]);
    day.day = StepBCD(activity[5]);
    if (day.year < 2000 || day.month < 1 || day.day < 1 || ![day isValidDateInCalendar:calendar]) {
        self.result = BLEHistoryFailed;
        return;
    }
    uint32_t steps = StepUInt24(activity + 6);
    uint32_t calories = ((uint32_t)sleep[14] << 16) | ((uint32_t)activity[9] << 8) | activity[10];
    if (steps > 0) self.records = @[@{
        @"timestamp":@((int64_t)[calendar dateFromComponents:day].timeIntervalSince1970),
        @"value":@[@(steps), @(calories), @(StepUInt24(activity + 12))]
    }];
    self.result = BLEHistoryComplete;
}

- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone {
    if (self.result != BLEHistoryComplete) return @[];
    return BLEWatchHistoryPayloads(self.records, @[@"steps", @"calories", @"distance"], self.serial, metadata, phoneTimeZone);
}

+ (BOOL)validOptions:(NSDictionary *)options {
    NSDictionary *steps = options[@"steps"];
    if (![steps isKindOfClass:NSDictionary.class]) return NO;
    NSString *type = steps[@"readingType"];
    if (![type isKindOfClass:NSString.class] || type.length == 0 ||
        [type isEqual:options[@"readingType"]] || [type isEqual:options[@"poReadingType"]]) return NO;
    NSMutableDictionary *lookup = [options mutableCopy];
    lookup[@"url"] = steps[@"historyUrl"];
    lookup[@"headers"] = steps[@"historyHeaders"];
    if (![BLEBackgroundBPHistory validUploadOptions:lookup]) return NO;
    return [NSURLComponents componentsWithString:lookup[@"url"]].query == nil &&
        [NSURLComponents componentsWithString:options[@"url"]].query == nil;
}

+ (NSURLRequest *)requestWithURL:(NSURL *)url headers:(NSDictionary *)headers method:(NSString *)method {
    if (!url) return nil;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:8];
    request.HTTPMethod = method;
    request.allHTTPHeaderFields = headers;
    return request;
}

+ (NSURLRequest *)lookupForReading:(NSDictionary *)reading options:(NSDictionary *)options {
    NSDictionary *steps = options[@"steps"];
    NSURLComponents *url = [NSURLComponents componentsWithString:steps[@"historyUrl"]];
    NSString *date = reading[@"date"];
    url.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"metric" value:@"Activity Steps"],
        [NSURLQueryItem queryItemWithName:@"start_date" value:date],
        [NSURLQueryItem queryItemWithName:@"end_date" value:date],
        [NSURLQueryItem queryItemWithName:@"per_page" value:@"50"],
        [NSURLQueryItem queryItemWithName:@"sort" value:@"-date"]
    ];
    return [self requestWithURL:url.URL headers:steps[@"historyHeaders"] method:@"GET"];
}

+ (NSArray<NSDictionary *> *)matchingRowsFromData:(NSData *)data reading:(NSDictionary *)reading requireCompletePage:(BOOL)requireCompletePage {
    if (data.length == 0 || data.length > 1048576) return nil;
    NSDictionary *response = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![response isKindOfClass:NSDictionary.class] || ![response[@"data"] isKindOfClass:NSArray.class]) return nil;
    NSDate *day = StepDate(reading[@"date"]);
    // The replacement test can only establish uniqueness with a complete history result.
    if (requireCompletePage) {
        NSUInteger count = [response[@"data"] count];
        NSDictionary *links = [response[@"links"] isKindOfClass:NSDictionary.class] ? response[@"links"] : nil;
        NSDictionary *meta = [response[@"meta"] isKindOfClass:NSDictionary.class] ? response[@"meta"] : response;
        id total = meta[@"total"];
        if (count >= 50 || [links[@"next"] isKindOfClass:NSString.class] || [response[@"next_page_url"] isKindOfClass:NSString.class] ||
            ([total isKindOfClass:NSNumber.class] && [total unsignedIntegerValue] > count)) return nil;
    }
    NSMutableArray *matches = [NSMutableArray array];
    NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"\\A[A-Za-z0-9_-]{1,128}\\z" options:0 error:NULL];
    for (NSDictionary *row in response[@"data"]) {
        if (![row isKindOfClass:NSDictionary.class]) return nil;
        if (![reading[@"serial"] isEqual:row[@"deviceSerial"]]) continue;
        NSDate *rowDate = StepDate(row[@"date"]);
        if (!rowDate) return nil;
        if (![day isEqualToDate:rowDate]) continue;
        // The history API returns microseconds. Foundation can discard digits
        // beyond milliseconds, so also check for a nonzero fraction at midnight.
        if ([row[@"date"] rangeOfString:@"[.][0-9]*[1-9]" options:NSRegularExpressionSearch].location != NSNotFound) continue;
        NSString *readingID = row[@"readingId"];
        if (![readingID isKindOfClass:NSString.class] ||
            [pattern numberOfMatchesInString:readingID options:0 range:NSMakeRange(0, readingID.length)] != 1) return nil;
        [matches addObject:row];
    }
    return matches;
}

+ (NSURLRequest *)deleteReadingID:(NSString *)readingID options:(NSDictionary *)options {
    NSURL *url = [[NSURL URLWithString:options[@"url"]] URLByAppendingPathComponent:readingID];
    return [self requestWithURL:url headers:options[@"headers"] method:@"DELETE"];
}

+ (NSString *)uploadOutcomeForStatus:(NSInteger)status data:(NSData *)data {
    if (status < 100 || status > 599 || data.length > 1048576) return nil;
    NSString *httpOutcome = status >= 200 && status < 300 ? @"accepted" : nil;
    if (!data.length) return httpOutcome;
    id body = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:NULL];
    if (!body) {
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        body = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if ([body isEqual:@"duplicate_reading"]) return @"duplicate_reading";
    if (![body isKindOfClass:NSDictionary.class]) return httpOutcome;
    NSDictionary *raw = body[@"rawResponse"];
    id errors = [raw isKindOfClass:NSDictionary.class] ? raw[@"errorFound"] : nil;
    if (!errors || errors == NSNull.null) errors = body[@"errorFound"];
    if ([errors isKindOfClass:NSArray.class] && [errors count] > 0) {
        for (id entry in errors) {
            if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"error"] isEqual:@"duplicate_reading"]) return nil;
        }
        return @"duplicate_reading";
    }
    if ([body[@"error"] isEqual:@"duplicate_reading"] || [body[@"code"] isEqual:@"duplicate_reading"]) return @"duplicate_reading";
    return httpOutcome;
}
@end
