#import <Foundation/Foundation.h>

NSString *BLEOximeterSerial(NSData *manufacturerData);
NSDictionary *BLEOximeterReading(NSData *packet, NSString *serial, NSDictionary *options, NSDate *received, NSTimeZone *zone);
