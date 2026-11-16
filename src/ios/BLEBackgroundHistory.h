#import <Foundation/Foundation.h>

typedef NS_ENUM(NSUInteger, BLEHistoryResult) {
    BLEHistoryReceiving,
    BLEHistoryNextPage,
    BLEHistoryComplete,
    BLEHistoryFailed
};

@protocol BLEBackgroundHistoryReader <NSObject>
@property(nonatomic, readonly) BLEHistoryResult result;
- (NSData *)beginPage;
- (void)receivePacket:(NSData *)packet;
- (NSArray<NSDictionary *> *)readingsWithMetadata:(NSDictionary *)metadata phoneTimeZone:(NSTimeZone *)phoneTimeZone;
@end

NSCalendar *BLEWatchHistoryCalendar(void);
NSArray<NSDictionary *> *BLEWatchHistoryPayloads(NSArray<NSDictionary *> *records, NSArray<NSString *> *valueKeys,
    NSString *serial, NSDictionary *metadata, NSTimeZone *phoneTimeZone);
