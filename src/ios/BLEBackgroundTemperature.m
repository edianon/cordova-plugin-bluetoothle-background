#import "BLEBackgroundTemperature.h"

NSString *BLETemperatureSerial(NSData *manufacturerData) {
    if (![manufacturerData isKindOfClass:NSData.class] || manufacturerData.length < 8) return nil;
    // Match the six manufacturer-data bytes used by the foreground Jumper parser.
    const uint8_t *mac = (const uint8_t *)manufacturerData.bytes + 2;
    return [NSString stringWithFormat:@"jtm%02x%02x%02x%02x%02x%02x", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]];
}

NSDictionary *BLETemperatureReading(NSData *packet, NSString *serial, NSDictionary *options, NSDate *received, NSTimeZone *zone) {
    if (packet.length != 5 || !serial.length) return nil;
    const uint8_t *bytes = packet.bytes;
    if (bytes[0] != 0xaa || (bytes[1] != 0x22 && bytes[1] != 0x33)) return nil;
    if ((uint8_t)(bytes[0] + bytes[1] + bytes[2] + bytes[3]) != bytes[4]) return nil;
    uint16_t value = ((uint16_t)bytes[2] << 8) | bytes[3];
    // The foreground packet samples are Celsius, even when the display shows Fahrenheit.
    if (value == 0 || (value & 0x8000) != 0) return nil;
    NSNumber *temperature = @(value / 100.0);
    NSString *timestamp = [NSISO8601DateFormatter.new stringFromDate:received];
    return @{@"serial":serial, @"device":options[@"device"], @"readingType":options[@"readingType"],
        @"source":options[@"source"], @"manual":@"false", @"date":timestamp, @"timezone":zone.name,
        @"readingValue":@{@"temperature":temperature}, @"value":@[temperature]};
}
