#import "Sound.h"
#import <AVFAudio/AVFAudio.h>

static const NSTimeInterval Fade = 0.08;

@interface DRMSound () <AVAudioPlayerDelegate>
@end

@implementation DRMSound {
    DRMCore *_core;
    NSMutableDictionary<NSString *, NSArray<AVAudioPlayer *> *> *_players;
    NSMutableDictionary<NSString *, NSString *> *_variants;
    AVAudioPlayer *_preview;
}

- (instancetype)initWithCore:(DRMCore *)core {
    if (!(self = [super init])) return nil;
    _core = core;
    _players = [NSMutableDictionary new];
    _variants = [NSMutableDictionary new];
    return self;
}

- (nullable AVAudioPlayer *)player:(NSNumber *)sound {
    NSData *wav = [_core take:drum_wav(_core.app, sound.unsignedLongLongValue)];
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithData:wav error:nil];
    return [player prepareToPlay] ? player : nil;
}

- (void)failed:(NSString *)what {
    NSData *name = [what dataUsingEncoding:NSUTF8StringEncoding];
    drum_sound_failed(_core.app, name.bytes, name.length);
}

- (void)cue:(NSDictionary<NSString *, id> *)cue {
    NSString *what = cue[@"cue"], *sound = cue[@"sound"];
    float gain = [cue[@"gain"] floatValue];
    if ([what isEqual:@"prepare"]) {
        if ([_variants[sound] isEqual:cue[@"variant"]]) return;
        [self stop:sound];
        NSMutableArray *voices = [NSMutableArray new];
        for (NSInteger i = 0; i < [cue[@"voices"] integerValue]; i++) {
            AVAudioPlayer *player = [self player:cue[@"index"]];
            if (!player) {
                [self failed:sound];
                return;
            }
            [voices addObject:player];
        }
        _players[sound] = voices;
        _variants[sound] = cue[@"variant"];
    } else if ([what isEqual:@"volume"]) {
        for (AVAudioPlayer *player in _players[sound]) [player setVolume:gain fadeDuration:Fade];
    } else if ([what isEqual:@"play"]) {
        // A run of bells never queues up behind itself; keys have voices enough to overlap.
        for (AVAudioPlayer *player in _players[sound]) {
            if (player.playing) continue;
            player.currentTime = 0;
            player.volume = gain;
            if (![player play]) [self failed:@"playback"];
            return;
        }
    } else if ([what isEqual:@"loop"]) {
        AVAudioPlayer *player = _players[sound].firstObject;
        if (!player || player.playing) return;
        player.numberOfLoops = -1;
        player.volume = 0;
        if (![player play]) [self failed:sound];
        [player setVolume:gain fadeDuration:Fade];
    } else if ([what isEqual:@"stop"]) {
        [self stop:sound];
    } else if ([what isEqual:@"stop_all"]) {
        for (NSString *each in _players.allKeys) [self stop:each];
    } else if ([what isEqual:@"preview"]) {
        _preview = [self player:cue[@"index"]];
        _preview.volume = gain;
        _preview.delegate = self;
        if (![_preview play]) [self failed:@"preview"];
    } else if ([what isEqual:@"stop_preview"]) {
        _preview.delegate = nil;
        [_preview stop];
        _preview = nil;
    }
}

/// A loop cut dead clicks, so it fades first.
- (void)stop:(NSString *)sound {
    NSArray<AVAudioPlayer *> *voices = _players[sound];
    [_players removeObjectForKey:sound];
    [_variants removeObjectForKey:sound];
    if (voices.firstObject.numberOfLoops == 0) {
        for (AVAudioPlayer *player in voices) [player stop];
        return;
    }
    for (AVAudioPlayer *player in voices) [player setVolume:0 fadeDuration:Fade];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 100), dispatch_get_main_queue(), ^{
        for (AVAudioPlayer *player in voices) [player stop];
    });
}

- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)player successfully:(BOOL)ok {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (player == self->_preview) [self->_core set:@"preview" on:NO];
    });
}
@end
