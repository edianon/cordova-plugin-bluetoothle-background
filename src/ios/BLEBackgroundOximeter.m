#import "BLEBackgroundOximeter.h"

NSString *BLEOximeterSerial(NSData *manufacturerData) {
    if (![manufacturerData isKindOfClass:NSData.class] || manufacturerData.length < 6) return nil;
    // The Jumper oximeter puts its address at the start of the manufacturer data.
    const uint8_t *mac = manufacturerData.bytes;
    return [NSString stringWithFormat:@"jpo%02x%02x%02x%02x%02x%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
}

NSDictionary *BLEOximeterReading(NSData *packet, NSString *serial, NSDictionary *options, NSDate *received, NSTimeZone *zone) {
    if (packet.length < 3 || !serial.length) return nil;
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] != 0x81 || bytes[1] < 25 || bytes[1] > 250 || bytes[2] < 35 || bytes[2] > 100) return nil;
    NSNumber *pulseRate = @(bytes[1]), *spo2 = @(bytes[2]);
    NSString *timestamp = [NSISO8601DateFormatter.new stringFromDate:received];
    return @{@"serial":serial, @"device":options[@"device"], @"readingType":options[@"readingType"],
        @"source":options[@"source"], @"manual":@"false", @"date":timestamp, @"timezone":zone.name,
        @"readingValue":@{@"spo2":spo2, @"pulseRate":pulseRate}, @"value":@[spo2, pulseRate]};
}
