#import <Foundation/Foundation.h>
#import "BLEBackgroundGlucose.h"

int main(void) {
    @autoreleasepool {
        uint8_t packet[] = {0x42, 0, 0, 0xea, 7, 12, 14, 10, 15, 59, 0, 0, 110, 0xb0, 0};
        uint8_t serial[] = {'M', 0xe9};
        NSDictionary *options = @{@"device":@"device", @"readingType":@"type", @"source":@"mobile"};
        NSTimeZone *zone = [NSTimeZone timeZoneWithName:@"Asia/Manila"];
        NSDate *now = [[NSISO8601DateFormatter new] dateFromString:@"2026-12-14T02:15:59Z"];
        const uint8_t clock[] = {0xea, 7, 12, 14, 10, 15, 59};
        NSCAssert([BLEGlucoseClockPacket(now, zone) isEqual:[NSData dataWithBytes:clock length:sizeof(clock)]], @"EMPECS receives phone local time");
        NSDictionary *reading = BLEGlucoseReading([NSData dataWithBytes:packet length:sizeof(packet)],
            BLEGlucoseSerial([NSData dataWithBytes:serial length:sizeof(serial)]), options, zone);
        NSCAssert([reading[@"serial"] isEqual:@"M\u00e9"], @"Serial uses one character per byte");
        NSCAssert([reading[@"date"] isEqual:@"2026-12-14T02:15:00Z"], @"Date uses local minute and UTC output");
        NSCAssert([reading[@"value"][0] isEqual:@110], @"Expected mg/dL");
        NSCAssert([reading[@"readingValue"][@"eventDescription"] isEqual:@"Before Meal"], @"Expected meal event");
        packet[1] = 1;
        NSCAssert(!BLEGlucoseReading([NSData dataWithBytes:packet length:sizeof(packet)], @"meter", options, zone), @"Stored record");
        packet[1] = 0;
        packet[6] = 32;
        NSCAssert(!BLEGlucoseReading([NSData dataWithBytes:packet length:sizeof(packet)], @"meter", options, zone), @"Invalid date");
        NSData *duplicate = [@"{\"errorFound\":[{\"error\":\"Duplicate reading\"}]}" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *error = [@"{\"errorFound\":[{\"error\":\"possible_malformed_reading\"}]}" dataUsingEncoding:NSUTF8StringEncoding];
        NSCAssert(BLEGlucoseUploadResult(409, duplicate) == BLEGlucoseDeliveryDuplicate, @"Duplicate HTTP error");
        NSCAssert(BLEGlucoseUploadResult(200, duplicate) == BLEGlucoseDeliveryDuplicate, @"Duplicate per-reading response");
        NSCAssert(BLEGlucoseUploadResult(200, error) == BLEGlucoseDeliveryFailed, @"Other per-reading errors fail");
        NSCAssert([BLEGlucoseRejectionCode(error) isEqual:@"possible_malformed_reading"], @"Known failure code is safe to log");
        NSData *stored = [@"{\"error\":null,\"data\":{\"readingsStored\":1}}" dataUsingEncoding:NSUTF8StringEncoding];
        NSData *none = [@"{\"data\":{\"readingsStored\":0}}" dataUsingEncoding:NSUTF8StringEncoding];
        NSCAssert(BLEGlucoseUploadResult(200, stored) == BLEGlucoseDeliverySaved, @"Empty error fields do not block real success");
        NSCAssert(BLEGlucoseUploadResult(200, none) == BLEGlucoseDeliveryFailed, @"HTTP 200 can report that no reading was stored");
        puts("EMPECS iOS decoder and upload outcomes passed");
    }
}
