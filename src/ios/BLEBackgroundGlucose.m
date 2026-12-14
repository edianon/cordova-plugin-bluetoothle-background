#import "BLEBackgroundGlucose.h"
#import <math.h>

NSString *BLEGlucoseSerial(NSData *value) {
    if (!value.length) return nil;
    const uint8_t *bytes = value.bytes;
    NSMutableString *serial = [NSMutableString stringWithCapacity:value.length];
    for (NSUInteger index = 0; index < value.length; index++) {
        uint8_t character = bytes[index];
        if (character < 32 || (character >= 127 && character <= 159)) return nil;
        [serial appendFormat:@"%C", (unichar)character];
    }
    return [serial stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length ? serial : nil;
}

NSData *BLEGlucoseClockPacket(NSDate *date, NSTimeZone *zone) {
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = zone;
    NSDateComponents *parts = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
        NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:date];
    const uint8_t bytes[] = {(uint8_t)parts.year, (uint8_t)(parts.year >> 8), (uint8_t)parts.month, (uint8_t)parts.day,
        (uint8_t)parts.hour, (uint8_t)parts.minute, (uint8_t)parts.second};
    return [NSData dataWithBytes:bytes length:sizeof(bytes)];
}

NSDictionary *BLEGlucoseReading(NSData *value, NSString *serial, NSDictionary *options, NSTimeZone *zone) {
    if (value.length < 15 || !serial.length) return nil;
    const uint8_t *bytes = value.bytes;
    if (bytes[1] != 0 || !(bytes[0] & 2)) return nil;
    NSUInteger mantissa = bytes[12] | ((bytes[13] & 15) << 8);
    if (mantissa == 0 || mantissa >= 0x7fe) return nil;
    int exponent = bytes[13] >> 4;
    double glucose = (bytes[0] & 4) ? round(18 * mantissa * pow(10, exponent - 13)) : mantissa * pow(10, exponent - 11);
    if (glucose <= 0) return nil;
    NSUInteger event = 0;
    if (bytes[14] == 164) event = 5;
    else if (bytes[0] & 64) event = 4;
    else if (bytes[0] & 128) event = 3;
    NSArray *messages = @[@"No Event", @"", @"", @"After Meal", @"Before Meal", @"Control Solution"];
    NSDateComponents *components = [NSDateComponents new];
    components.year = bytes[3] | (bytes[4] << 8);
    components.month = bytes[5]; components.day = bytes[6];
    components.hour = bytes[7]; components.minute = bytes[8]; components.second = 0;
    if (components.year < 1 || components.year > 9999 || components.month < 1 || components.month > 12 ||
        components.day < 1 || components.day > 31 || components.hour > 23 || components.minute > 59) return nil;
    NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    if (![components isValidDateInCalendar:calendar]) return nil;
    calendar.timeZone = zone;
    NSDate *date = [calendar dateFromComponents:components];
    if (!date) return nil;
    NSISO8601DateFormatter *formatter = [NSISO8601DateFormatter new];
    return @{@"serial":serial, @"device":options[@"device"], @"readingType":options[@"readingType"], @"source":options[@"source"],
        @"manual":@"false", @"date":[formatter stringFromDate:date], @"timezone":zone.name,
        @"readingValue":@{@"glucose":@(glucose), @"event":@(event), @"eventDescription":messages[event]},
        @"value":@[@(glucose), @(event)]};
}

static BOOL BLEGlucoseDuplicate(id value) {
    if ([value isKindOfClass:NSString.class]) return [value rangeOfString:@"duplicate" options:NSCaseInsensitiveSearch].location != NSNotFound;
    if (![value isKindOfClass:NSDictionary.class]) return NO;
    return BLEGlucoseDuplicate(value[@"error"]) || BLEGlucoseDuplicate(value[@"code"]) || BLEGlucoseDuplicate(value[@"message"]);
}

static BOOL BLEGlucoseHasError(id value) {
    if (!value || value == NSNull.null) return NO;
    if ([value isKindOfClass:NSNumber.class]) return [value boolValue];
    if ([value isKindOfClass:NSString.class]) return [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    if ([value isKindOfClass:NSArray.class] || [value isKindOfClass:NSDictionary.class]) return [value count] > 0;
    return YES;
}

BLEGlucoseDelivery BLEGlucoseUploadResult(NSInteger status, NSData *body) {
    BOOL accepted = status >= 200 && status < 300;
    id response = body.length ? [NSJSONSerialization JSONObjectWithData:body options:NSJSONReadingFragmentsAllowed error:nil] : nil;
    if (![response isKindOfClass:NSDictionary.class]) {
        NSString *message = [response isKindOfClass:NSString.class] ? response : [[NSString alloc] initWithData:body ?: NSData.data encoding:NSUTF8StringEncoding];
        if (BLEGlucoseDuplicate(message)) return BLEGlucoseDeliveryDuplicate;
        return accepted ? BLEGlucoseDeliverySaved : BLEGlucoseDeliveryFailed;
    }
    NSDictionary *raw = [response[@"rawResponse"] isKindOfClass:NSDictionary.class] ? response[@"rawResponse"] : nil;
    id errors = raw[@"errorFound"] ?: response[@"errorFound"];
    if ([errors isKindOfClass:NSArray.class] && [errors count]) {
        for (id message in errors) if (!BLEGlucoseDuplicate(message)) return BLEGlucoseDeliveryFailed;
        return BLEGlucoseDeliveryDuplicate;
    }
    NSDictionary *result = [response[@"data"] isKindOfClass:NSDictionary.class] ? response[@"data"] : nil;
    if (BLEGlucoseDuplicate(response) || BLEGlucoseDuplicate(raw) || [response[@"duplicate_reading"] isEqual:@YES] ||
        ([result[@"duplicateReadings"] isKindOfClass:NSNumber.class] && [result[@"duplicateReadings"] integerValue] > 0))
        return BLEGlucoseDeliveryDuplicate;
    if (!accepted || [response[@"success"] isEqual:@NO] || [raw[@"success"] isEqual:@NO] ||
        BLEGlucoseHasError(response[@"error"]) || BLEGlucoseHasError(raw[@"error"]) || BLEGlucoseHasError(errors)) return BLEGlucoseDeliveryFailed;
    id stored = result[@"readingsStored"] ?: response[@"readingsStored"];
    return [stored isKindOfClass:NSNumber.class] && [stored integerValue] < 1 ? BLEGlucoseDeliveryFailed : BLEGlucoseDeliverySaved;
}

NSString *BLEGlucoseRejectionCode(NSData *body) {
    if (!body.length) return @"no_server_details";
    NSString *message = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding].lowercaseString;
    for (NSString *code in @[@"reading_date_is_one_month_in_the_future", @"reading_date_is_one_year_or_more_in_the_past", @"possible_malformed_reading"]) {
        if ([message containsString:code]) return code;
    }
    if ([message containsString:@"device is assigned to another user"]) return @"device_assigned_to_another_user";
    return @"server_rejected_reading";
}
