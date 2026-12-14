#import <Foundation/Foundation.h>

typedef NS_ENUM(NSUInteger, BLEGlucoseDelivery) {
    BLEGlucoseDeliveryFailed, BLEGlucoseDeliverySaved, BLEGlucoseDeliveryDuplicate
};

NSString *BLEGlucoseSerial(NSData *value);
NSData *BLEGlucoseClockPacket(NSDate *date, NSTimeZone *zone);
NSDictionary *BLEGlucoseReading(NSData *value, NSString *serial, NSDictionary *options, NSTimeZone *zone);
BLEGlucoseDelivery BLEGlucoseUploadResult(NSInteger status, NSData *body);
NSString *BLEGlucoseRejectionCode(NSData *body);
