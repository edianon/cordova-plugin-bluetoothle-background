#import "BLEBackgroundProtocol.h"
#import <math.h>

static NSError *configurationError(NSString *message) {
    return [NSError errorWithDomain:@"BluetoothLEBackground.Configuration" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

static BOOL integerBetween(id value, NSUInteger minimum, NSUInteger maximum) {
    if (![value isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
    double number = [value doubleValue];
    return isfinite(number) && floor(number) == number && number >= minimum && number <= maximum;
}

static BOOL byteArray(id value, NSUInteger maximum) {
    if (![value isKindOfClass:NSArray.class] || [value count] == 0 || [value count] > maximum) return NO;
    for (id byte in value) if (!integerBetween(byte, 0, 255)) return NO;
    return YES;
}

static BOOL booleanOption(id value) { return !value || CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID(); }

@interface BLEBackgroundProtocol ()
@property(nonatomic, readwrite) NSDictionary *configuration;
@property(nonatomic) NSMutableData *pendingBytes;
@property(nonatomic) NSMutableDictionary<NSString *, NSMutableDictionary *> *incidents;
@property(nonatomic) NSMutableArray<NSDictionary *> *writeQueue;
@property(nonatomic) BOOL writing;
@end

@implementation BLEBackgroundProtocol
- (instancetype)initWithConfiguration:(NSDictionary *)options error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    NSString *problem = nil;
    if (![options isKindOfClass:NSDictionary.class]) problem = @"Configuration must be an object.";
    else if (![options[@"deviceId"] isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:options[@"deviceId"]]) problem = @"deviceId must be a cached iOS device UUID.";
    else if (!integerBetween(options[@"packetLength"], 1, 512)) problem = @"packetLength must be an integer from 1 to 512.";
    else if (![@[@"sum8", @"none"] containsObject:options[@"checksum"]]) problem = @"checksum must be sum8 or none.";
    else if ([options[@"checksum"] isEqual:@"sum8"] && [options[@"packetLength"] unsignedIntegerValue] < 2) problem = @"sum8 needs at least two packet bytes.";
    else if (![options[@"rules"] isKindOfClass:NSArray.class] || [options[@"rules"] count] < 1 || [options[@"rules"] count] > 16) problem = @"Provide 1–16 notification rules.";
    else if (options[@"maxEvents"] && !integerBetween(options[@"maxEvents"], 10, 1000)) problem = @"maxEvents must be 10–1000.";
    else if (options[@"maxConnectionFailures"] && !integerBetween(options[@"maxConnectionFailures"], 1, 10)) problem = @"maxConnectionFailures must be 1–10.";
    else if (!booleanOption(options[@"includePayload"])) problem = @"includePayload must be a boolean.";
    else if (options[@"metadata"] && ![options[@"metadata"] isKindOfClass:NSDictionary.class]) problem = @"metadata must be an object.";
    if (!problem) {
        for (NSString *key in @[@"serviceUuid", @"notifyCharacteristicUuid", @"writeCharacteristicUuid"]) {
            id uuid = options[key];
            // Core Bluetooth accepts 16-bit, 32-bit and full UUID strings.
            NSRegularExpression *pattern = [NSRegularExpression regularExpressionWithPattern:@"^(?:[0-9A-Fa-f]{4}|[0-9A-Fa-f]{8}|[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12})$" options:0 error:nil];
            if (![uuid isKindOfClass:NSString.class] || [pattern numberOfMatchesInString:uuid options:0 range:NSMakeRange(0, [uuid length])] != 1) {
                problem = [key stringByAppendingString:@" must be a Bluetooth UUID string."]; break;
            }
        }
    }
    NSMutableSet *identifiers = [NSMutableSet set];
    if (!problem) for (id value in options[@"rules"]) {
        if (![value isKindOfClass:NSDictionary.class]) { problem = @"Each rule must be an object."; break; }
        NSDictionary *rule = value;
        NSString *identifier = rule[@"id"];
        NSDictionary *match = rule[@"match"];
        NSDictionary *ack = rule[@"acknowledgement"];
        NSUInteger length = [options[@"packetLength"] unsignedIntegerValue];
        if (![identifier isKindOfClass:NSString.class] || identifier.length == 0 || identifier.length > 64 || [identifiers containsObject:identifier]) { problem = @"Rule IDs must be unique strings of 1–64 characters."; break; }
        [identifiers addObject:identifier];
        if (![match isKindOfClass:NSDictionary.class] || !integerBetween(match[@"offset"], 0, length - 1) || !byteArray(match[@"bytes"], length)) { problem = @"Each rule needs match.offset and match.bytes within the packet."; break; }
        if ([match[@"offset"] unsignedIntegerValue] + [match[@"bytes"] count] > length) { problem = @"Match extends past the packet."; break; }
        if (match[@"mask"] && (!byteArray(match[@"mask"], length) || [match[@"mask"] count] != [match[@"bytes"] count])) { problem = @"Match mask must contain one byte per match byte."; break; }
        if (rule[@"quietPeriodMs"] && !integerBetween(rule[@"quietPeriodMs"], 100, 300000)) { problem = @"quietPeriodMs must be 100–300000."; break; }
        if (![ack isKindOfClass:NSDictionary.class] || ![@[@"none", @"echo", @"fixed"] containsObject:ack[@"mode"]]) { problem = @"acknowledgement.mode must be none, echo, or fixed."; break; }
        if ([ack[@"mode"] isEqual:@"fixed"] && !byteArray(ack[@"bytes"], 512)) { problem = @"Fixed acknowledgement needs 1–512 bytes."; break; }
        if (ack[@"maxAttempts"] && !integerBetween(ack[@"maxAttempts"], 1, 10)) { problem = @"maxAttempts must be 1–10."; break; }
        if (ack[@"timeoutMs"] && !integerBetween(ack[@"timeoutMs"], 100, 30000)) { problem = @"timeoutMs must be 100–30000."; break; }
    }
    if (!problem && options[@"reporting"]) {
        NSDictionary *reporting = options[@"reporting"];
        if (![reporting isKindOfClass:NSDictionary.class] || ![reporting[@"url"] isKindOfClass:NSString.class]) problem = @"reporting.url is required when reporting is configured.";
        else {
            NSURL *url = [NSURL URLWithString:reporting[@"url"]];
            BOOL https = [url.scheme.lowercaseString isEqual:@"https"];
            BOOL http = [url.scheme.lowercaseString isEqual:@"http"] && [reporting[@"allowInsecureHttp"] isEqual:@YES];
            if ((!https && !http) || !url.host.length || url.user || url.password || url.fragment) problem = @"Use an HTTPS reporting URL, or explicitly allow HTTP. Credentials and fragments are not accepted in the URL.";
            else if (!booleanOption(reporting[@"allowInsecureHttp"])) problem = @"allowInsecureHttp must be a boolean.";
            else if (reporting[@"timeoutMs"] && !integerBetween(reporting[@"timeoutMs"], 100, 30000)) problem = @"reporting.timeoutMs must be 100–30000.";
            else if (reporting[@"body"] && ![reporting[@"body"] isKindOfClass:NSDictionary.class]) problem = @"reporting.body must be a JSON object, not a serialized string.";
            else if (reporting[@"headers"] && ![reporting[@"headers"] isKindOfClass:NSDictionary.class]) problem = @"reporting.headers must be an object.";
            else for (id key in reporting[@"headers"]) {
                id header = reporting[@"headers"][key];
                NSCharacterSet *newline = NSCharacterSet.newlineCharacterSet;
                if (![key isKindOfClass:NSString.class] || ![header isKindOfClass:NSString.class] || [key length] == 0 || [key rangeOfCharacterFromSet:newline].location != NSNotFound || [header rangeOfCharacterFromSet:newline].location != NSNotFound) {
                    problem = @"Reporting headers must be strings without newlines."; break;
                }
            }
        }
    }
    NSData *json = !problem && [NSJSONSerialization isValidJSONObject:options] ? [NSJSONSerialization dataWithJSONObject:options options:0 error:nil] : nil;
    if (!problem && (!json || json.length > 65536)) problem = @"Configuration must be JSON and at most 64 KiB.";
    if (problem) { if (error) *error = configurationError(problem); return nil; }
    _configuration = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
    _pendingBytes = [NSMutableData data];
    _incidents = [NSMutableDictionary dictionary];
    _writeQueue = [NSMutableArray array];
    return self;
}

- (void)resetStream { [self.pendingBytes setLength:0]; }

- (NSDictionary *)incidentSnapshot {
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *rule in self.incidents) {
        NSMutableDictionary *state = [self.incidents[rule] mutableCopy];
        state[@"pending"] = @NO; // A dead process cannot have an in-flight BLE write.
        snapshot[rule] = state;
    }
    return snapshot;
}

- (BOOL)restoreIncidents:(NSDictionary *)incidents {
    return [self restoreIncidents:incidents afterRelaunch:YES];
}

- (BOOL)restoreIncidents:(NSDictionary *)incidents afterRelaunch:(BOOL)afterRelaunch {
    if (![incidents isKindOfClass:NSDictionary.class]) return NO;
    NSMutableDictionary *restored = [NSMutableDictionary dictionary];
    for (NSDictionary *rule in self.configuration[@"rules"]) {
        NSDictionary *saved = incidents[rule[@"id"]];
        if (!saved) continue;
        if (![saved isKindOfClass:NSDictionary.class] || ![saved[@"incidentId"] isKindOfClass:NSString.class] ||
            ![[NSUUID alloc] initWithUUIDString:saved[@"incidentId"]] || !integerBetween(saved[@"attempts"], 0, 10) ||
            ![saved[@"context"] isKindOfClass:NSDictionary.class] || ![saved[@"lastReceived"] isKindOfClass:NSNumber.class] ||
            !booleanOption(saved[@"acknowledged"])) return NO;
        NSMutableDictionary *state = [saved mutableCopy];
        state[@"pending"] = @NO;
        // An unresolved claim remains conservative across process death. A saved
        // successful ACK permits a later incident after the normal quiet period.
        if (afterRelaunch) state[@"restored"] = @YES;
        restored[rule[@"id"]] = state;
    }
    self.incidents = restored;
    return YES;
}

- (BOOL)matchesRule:(NSDictionary *)rule packet:(NSData *)packet {
    NSDictionary *match = rule[@"match"];
    const uint8_t *bytes = packet.bytes;
    NSUInteger offset = [match[@"offset"] unsignedIntegerValue];
    NSArray *expected = match[@"bytes"], *mask = match[@"mask"];
    for (NSUInteger index = 0; index < expected.count; index++) {
        uint8_t bits = mask ? [mask[index] unsignedCharValue] : 255;
        if ((bytes[offset + index] & bits) != ([expected[index] unsignedCharValue] & bits)) return NO;
    }
    return YES;
}

- (void)pumpWrites {
    if (self.writing || self.writeQueue.count == 0) return;
    NSDictionary *job = self.writeQueue.firstObject;
    BOOL (^shouldWrite)(void) = job[@"shouldWrite"];
    if (shouldWrite && !shouldWrite()) {
        [self.writeQueue removeObjectAtIndex:0];
        [self pumpWrites];
        return;
    }
    self.writing = YES;
    if (job[@"details"]) self.recordEvent(@"acknowledgement_started", job[@"details"]);
    __block BOOL completed = NO;
    self.writePacket(job[@"packet"], [job[@"timeout"] unsignedIntegerValue], ^(NSError *error) {
        if (completed) return;
        completed = YES;
        void (^completion)(NSError *) = job[@"completion"];
        completion(error);
        [self.writeQueue removeObjectAtIndex:0];
        self.writing = NO;
        [self pumpWrites];
    });
}

- (void)enqueueCommand:(NSData *)packet timeoutMs:(NSUInteger)timeoutMs
    shouldWrite:(BOOL (^)(void))shouldWrite completion:(void (^)(NSError *))completion {
    [self.writeQueue addObject:@{@"packet":packet, @"timeout":@(timeoutMs),
        @"shouldWrite":[shouldWrite copy], @"completion":[completion copy]}];
    [self pumpWrites];
}

- (void)receiveData:(NSData *)data atTime:(NSTimeInterval)time context:(NSDictionary *)context {
    [self.pendingBytes appendData:data];
    NSUInteger length = [self.configuration[@"packetLength"] unsignedIntegerValue];
    while (self.pendingBytes.length >= length) {
        NSData *packet = [self.pendingBytes subdataWithRange:NSMakeRange(0, length)];
        [self.pendingBytes replaceBytesInRange:NSMakeRange(0, length) withBytes:NULL length:0];
        if (self.receivePacket) self.receivePacket(packet);
        const uint8_t *bytes = packet.bytes;
        if ([self.configuration[@"checksum"] isEqual:@"sum8"]) {
            uint8_t checksum = 0;
            for (NSUInteger index = 0; index + 1 < length; index++) checksum += bytes[index];
            if (checksum != bytes[length - 1]) { self.recordEvent(@"packet_rejected", @{@"reason":@"checksum"}); continue; }
        }
        // First matching rule owns the frame. Put more specific rules first.
        for (NSDictionary *rule in self.configuration[@"rules"]) {
            if (![self matchesRule:rule packet:packet]) continue;
            NSString *ruleID = rule[@"id"];
            NSMutableDictionary *state = self.incidents[ruleID];
            NSTimeInterval quiet = [rule[@"quietPeriodMs"] ?: @5000 doubleValue] / 1000.0;
            BOOL restoredIncident = [state[@"restored"] boolValue];
            BOOL fresh = !state || ((!restoredIncident || [state[@"acknowledged"] boolValue]) &&
                time - [state[@"lastReceived"] doubleValue] >= quiet && ![state[@"pending"] boolValue]);
            if (fresh) {
                state = [@{@"incidentId":NSUUID.UUID.UUIDString, @"attempts":@0, @"pending":@NO, @"context":[context copy]} mutableCopy];
                self.incidents[ruleID] = state;
            }
            state[@"lastReceived"] = @(time);
            state[@"restored"] = @NO;
            NSMutableDictionary *details = [state[@"context"] mutableCopy];
            details[@"deviceId"] = self.configuration[@"deviceId"];
            details[@"ruleId"] = ruleID;
            details[@"incidentId"] = state[@"incidentId"];
            if (self.configuration[@"metadata"]) details[@"metadata"] = self.configuration[@"metadata"];
            if ([self.configuration[@"includePayload"] boolValue]) {
                NSMutableArray *values = [NSMutableArray array];
                for (NSUInteger index = 0; index < length; index++) [values addObject:@(bytes[index])];
                details[@"payload"] = values;
            }
            NSDictionary *ack = rule[@"acknowledgement"];
            NSUInteger attempts = [state[@"attempts"] unsignedIntegerValue];
            BOOL shouldWrite = ![ack[@"mode"] isEqual:@"none"] && ![state[@"pending"] boolValue] && attempts < [ack[@"maxAttempts"] ?: @3 unsignedIntegerValue];
            if (shouldWrite) state[@"attempts"] = @(attempts + 1);
            BOOL unclaimed = [state[@"unclaimed"] boolValue];
            [state removeObjectForKey:@"unclaimed"];
            if (self.persistIncidents && !self.persistIncidents([self incidentSnapshot])) {
                // Preserve the incident and retry persistence on a retransmission,
                // but never submit an unclaimed POST or dismiss the watch alert.
                state[@"attempts"] = @(attempts);
                state[@"unclaimed"] = @(fresh || unclaimed);
                self.recordEvent(@"incident_persistence_failed", @{}); break;
            }
            fresh = fresh || unclaimed;
            self.recordEvent(fresh ? @"notification_received" : @"notification_repeated", details);
            if (!fresh && restoredIncident) self.recordEvent(@"delivery_deduplicated", @{
                @"incidentId":state[@"incidentId"], @"reason":[state[@"acknowledged"] boolValue] ? @"within_quiet_period" : @"restored_unresolved"});
            if (shouldWrite) {
                state[@"pending"] = @YES;
                NSMutableData *ackPacket = [packet mutableCopy];
                if ([ack[@"mode"] isEqual:@"fixed"]) {
                    [ackPacket setLength:0];
                    for (NSNumber *value in ack[@"bytes"]) { uint8_t byte = value.unsignedCharValue; [ackPacket appendBytes:&byte length:1]; }
                }
                NSMutableDictionary *writeDetails = [details mutableCopy];
                writeDetails[@"attempt"] = @(attempts + 1);
                void (^completion)(NSError *) = ^(NSError *error) {
                    state[@"pending"] = @NO;
                    if (error) writeDetails[@"error"] = error.localizedDescription;
                    else {
                        id previous = state[@"acknowledged"];
                        state[@"acknowledged"] = @YES;
                        if (self.persistIncidents && !self.persistIncidents([self incidentSnapshot])) {
                            state[@"acknowledged"] = previous ?: @NO;
                            self.recordEvent(@"incident_completion_persistence_failed", @{@"incidentId":state[@"incidentId"]});
                        }
                    }
                    self.recordEvent(error ? @"acknowledgement_failed" : @"acknowledgement_written", writeDetails);
                };
                NSDictionary *job = @{@"packet":ackPacket, @"timeout":ack[@"timeoutMs"] ?: @3000, @"details":writeDetails, @"completion":[completion copy]};
                self.recordEvent(@"acknowledgement_queued", writeDetails);
                NSUInteger index = self.writing ? 1 : 0;
                while (index < self.writeQueue.count && self.writeQueue[index][@"details"]) index++;
                [self.writeQueue insertObject:job atIndex:index];
                [self pumpWrites];
            }
            if (fresh) {
                if (self.configuration[@"reporting"]) {
                    self.recordEvent(@"delivery_started", details);
                    self.deliverIncident(details, ^(NSError *error) {
                        NSMutableDictionary *result = [details mutableCopy];
                        if (error) result[@"error"] = error.localizedDescription;
                        self.recordEvent(error ? @"delivery_failed" : @"delivery_succeeded", result);
                    });
                } else self.recordEvent(@"delivery_skipped", details);
            }
            break;
        }
        if (self.receiveValidatedPacket) self.receiveValidatedPacket(packet);
    }
}
@end
