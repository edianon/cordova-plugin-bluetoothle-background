#import <Foundation/Foundation.h>
#import "BLEBackgroundGlucose.h"
#import "BLEBackgroundTemperature.h"
#import "BLEBackgroundOximeter.h"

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
        NSDictionary *thermometer = @{@"device":@"jumper", @"readingType":@"temperature", @"source":@"mobile"};
        const uint8_t manufacturer[] = {0x34, 0x12, 0x11, 0x22, 0x33, 0x44, 0xab, 0xcd, 0xfe};
        NSString *temperatureSerial = BLETemperatureSerial([NSData dataWithBytes:manufacturer length:sizeof(manufacturer)]);
        NSCAssert([temperatureSerial isEqual:@"jtm11223344abcd"], @"Jumper identity uses only manufacturer-data offsets 2 to 7");
        NSCAssert(!BLETemperatureSerial([NSData dataWithBytes:manufacturer length:7]), @"Truncated manufacturer data is skipped");
        const uint8_t forehead[] = {0xaa, 0x33, 0x0e, 0x24, 0x0f};
        const uint8_t ear[] = {0xaa, 0x22, 0x0e, 0x24, 0xfe};
        const uint8_t object[] = {0xaa, 0x55, 0x0e, 0x24, 0x31};
        const uint8_t invalid[] = {0xaa, 0x33, 0x0e, 0x24, 0x00};
        NSDictionary *temperature = BLETemperatureReading([NSData dataWithBytes:forehead length:sizeof(forehead)], temperatureSerial, thermometer, now, zone);
        NSDictionary *expected = @{@"serial":@"jtm11223344abcd", @"device":@"jumper", @"readingType":@"temperature",
            @"source":@"mobile", @"manual":@"false", @"date":@"2026-12-14T02:15:59Z", @"timezone":@"Asia/Manila",
            @"readingValue":@{@"temperature":@36.2}, @"value":@[@36.2]};
        NSCAssert([temperature isEqual:expected], @"Jumper upload matches the foreground payload");
        NSCAssert([BLETemperatureReading([NSData dataWithBytes:ear length:sizeof(ear)], temperatureSerial, thermometer, now, zone) isEqual:temperature], @"Ear mode is a body reading");
        NSCAssert(!BLETemperatureReading([NSData dataWithBytes:object length:sizeof(object)], temperatureSerial, thermometer, now, zone), @"Object mode is skipped");
        NSCAssert(!BLETemperatureReading([NSData dataWithBytes:invalid length:sizeof(invalid)], temperatureSerial, thermometer, now, zone), @"Bad checksum is skipped");
        NSCAssert(!BLETemperatureReading([NSData dataWithBytes:forehead length:sizeof(forehead) - 1], temperatureSerial, thermometer, now, zone), @"Short packet is skipped");
        NSCAssert(!BLETemperatureReading([NSData dataWithBytes:forehead length:sizeof(forehead)], nil, thermometer, now, zone), @"A thermometer reading requires a verified serial");
        NSString *oximeterSerial = BLEOximeterSerial([NSData dataWithBytes:manufacturer length:sizeof(manufacturer)]);
        NSCAssert([oximeterSerial isEqual:@"jpo341211223344"], @"Oximeter serial uses the first six manufacturer-data bytes");
        const uint8_t oximeter[] = {0x81, 83, 98, 0};
        const uint8_t badOximeter[] = {0x81, 83, 101, 0};
        NSDictionary *oxygen = BLEOximeterReading([NSData dataWithBytes:oximeter length:sizeof(oximeter)], oximeterSerial, options, now, zone);
        NSCAssert([oxygen[@"readingValue"][@"spo2"] isEqual:@98] && [oxygen[@"readingValue"][@"pulseRate"] isEqual:@83] &&
            [oxygen[@"date"] isEqual:@"2026-12-14T02:15:59Z"], @"Oximeter upload carries SpO2, pulse rate and receipt time");
        NSCAssert(!BLEOximeterReading([NSData dataWithBytes:badOximeter length:sizeof(badOximeter)], oximeterSerial, options, now, zone),
            @"Reject an invalid oximeter sample");
        puts("EMPECS and Jumper iOS decoders and upload outcomes passed");
    }
}
