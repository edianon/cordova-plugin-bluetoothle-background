#import <Foundation/Foundation.h>

NSString *BLETemperatureSerial(NSData *manufacturerData);
NSDictionary *BLETemperatureReading(NSData *packet, NSString *serial, NSDictionary *options, NSDate *received, NSTimeZone *zone);
