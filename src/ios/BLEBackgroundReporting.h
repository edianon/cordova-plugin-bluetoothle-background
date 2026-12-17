#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// Builds a request from the validated, in-memory configuration. No network I/O.
@interface BLEBackgroundReporting : NSObject
+ (BOOL)validSerialPrefix:(NSDictionary *)options;
+ (NSString *)serialForUpload:(NSString *)serial options:(NSDictionary *)options;
+ (nullable NSMutableURLRequest *)requestForIncident:(NSDictionary *)incident
    reporting:(nullable NSDictionary *)reporting
    sentAt:(NSString *)sentAt
    appState:(NSString *)appState
    error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
