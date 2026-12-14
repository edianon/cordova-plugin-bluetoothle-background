#import "BLEBackgroundHistory.h"

// Shared 16-byte automatic measurement series, queried by Manila calendar day.
@interface BLEBackgroundAutomaticHistory : NSObject
@property(nonatomic, readonly) BLEHistoryResult result;
- (NSData *)beginPage;
- (void)receivePacket:(NSData *)packet;
@end

@interface BLEBackgroundPOHistory : BLEBackgroundAutomaticHistory <BLEBackgroundHistoryReader>
- (instancetype)initWithSerial:(NSString *)serial lastUploadedTimestamp:(uint32_t)timestamp spo2:(uint8_t)spo2 now:(NSDate *)now;
#if DEBUG
- (NSDictionary *)latestReadingWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone;
#endif
@end

@interface BLEBackgroundHeartRateHistory : BLEBackgroundAutomaticHistory <BLEBackgroundHistoryReader>
- (instancetype)initWithSerial:(NSString *)serial notificationDate:(NSDate *)date;
@end
