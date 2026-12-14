#import "BLEBackgroundHistory.h"

// A paired Urion activity/sleep summary and the optional daily-step REST contract.
@interface BLEBackgroundSteps : NSObject <BLEBackgroundHistoryReader>
- (instancetype)initWithSerial:(NSString *)serial;
+ (BOOL)validOptions:(NSDictionary *)options;
+ (NSURLRequest *)lookupForReading:(NSDictionary *)reading options:(NSDictionary *)options;
+ (NSArray<NSDictionary *> *)matchingRowsFromData:(NSData *)data reading:(NSDictionary *)reading requireCompletePage:(BOOL)requireCompletePage;
+ (NSURLRequest *)deleteReadingID:(NSString *)readingID options:(NSDictionary *)options;
+ (NSString *)uploadOutcomeForStatus:(NSInteger)status data:(NSData *)data;
@end
