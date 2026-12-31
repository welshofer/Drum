#import "Core.h"

NS_ASSUME_NONNULL_BEGIN

/// Plays what Blood's cues say to. AVFoundation decodes and mixes; the waveforms are Blood's.
@interface DRMSound : NSObject
- (instancetype)initWithCore:(DRMCore *)core;
- (void)cue:(NSDictionary<NSString *, id> *)cue;
@end

NS_ASSUME_NONNULL_END
