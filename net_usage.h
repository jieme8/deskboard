#import <Foundation/Foundation.h>

typedef struct {
    double today;
    double total7d;
    double total30d;
    double coveredToday;
    double covered7d;
    double covered30d;
} DeskNetUsageSnapshot;

@interface DeskNetUsage : NSObject
- (instancetype)initWithPath:(NSString *)path;
- (BOOL)load;
- (void)noteSampleAt:(NSTimeInterval)now
                recv:(unsigned long long)recv
                send:(unsigned long long)send
           continuous:(BOOL)continuous;
- (DeskNetUsageSnapshot)snapshotAt:(NSTimeInterval)now;
- (BOOL)flushIfNeeded;
- (BOOL)flush;
@end
