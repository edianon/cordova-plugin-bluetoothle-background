#import "BLEBackgroundHistory.h"

// Automatic SpO2 history, queried by Manila calendar day.
@interface BLEBackgroundPOHistory : NSObject <BLEBackgroundHistoryReader>
- (instancetype)initWithSerial:(NSString *)serial lastUploadedTimestamp:(uint32_t)timestamp spo2:(uint8_t)spo2 now:(NSDate *)now;
#if DEBUG
- (NSDictionary *)latestReadingWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone;
#endif
@end
