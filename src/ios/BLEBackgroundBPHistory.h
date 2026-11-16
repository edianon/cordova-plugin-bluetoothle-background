#import "BLEBackgroundHistory.h"

// Urion short-packet history. Transport and account lifetime are owned by the plugin.
@interface BLEBackgroundBPHistory : NSObject <BLEBackgroundHistoryReader>
+ (NSString *)serialFromSystemID:(NSData *)systemID;
+ (BOOL)validUploadOptions:(NSDictionary *)options;
- (instancetype)initWithSerial:(NSString *)serial afterTimestamp:(uint32_t)timestamp;
@end
