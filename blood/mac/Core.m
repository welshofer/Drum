#import "Core.h"
#import "System.h"
#import <QuartzCore/QuartzCore.h>
#import <pwd.h>
#import <unistd.h>

double DRMNow(void) { return CACurrentMediaTime(); }

/// Keeps the UTF-8 alive for the length of a call.
static NSData *UTF8(NSString *text) { return [text dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES] ?: NSData.data; }

#define BYTES(data) (const uint8_t *)(data).bytes, (data).length

static NSArray<NSString *> *SavedKeys(void) {
    return @[@"crt.v3", @"crt.v2", @"crt", @"preset", @"font", @"fontSize", @"sound.v1", @"profiles.v1", @"optionAsMeta", @"scrollback"];
}

static NSString *const ClipboardKey = @"drum.terminal.allowClipboardWrites", *const DockBellKey = @"drum.terminal.bellInDock";

@implementation DRMCore {
    NSUserDefaults *_defaults;
    BOOL _settling, _looking;
}

- (nullable instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if (!(self = [super init])) return nil;
    _defaults = defaults;
    [self adoptSwiftSettings];
    NSData *opening = [NSJSONSerialization dataWithJSONObject:self.opening options:0 error:nil];
    _app = drum_open(BYTES(opening));
    if (!_app) return nil;
    return self;
}

/// The first time this version runs it starts from the Swift app's settings, if there are any.
- (void)adoptSwiftSettings {
    if ([_defaults objectForKey:@"drum.crt.v3"]) return;
    NSUserDefaults *swift = [[NSUserDefaults alloc] initWithSuiteName:@"com.welshofer.Drum"];
    for (NSString *key in SavedKeys()) {
        NSString *full = [@"drum." stringByAppendingString:key];
        NSData *data = [swift dataForKey:full];
        if (data) [_defaults setObject:data forKey:full];
    }
    for (NSString *key in @[ClipboardKey, DockBellKey]) {
        id flag = [swift objectForKey:key];
        if (flag) [_defaults setObject:flag forKey:key];
    }
}

- (NSDictionary *)opening {
    NSMutableDictionary *saved = [NSMutableDictionary new];
    for (NSString *key in SavedKeys()) {
        NSString *full = [@"drum." stringByAppendingString:key];
        NSData *data = [_defaults dataForKey:full];
        if (!data) continue;
        saved[key] = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        // Not even text: kept aside, because the next save writes over it.
        if (!saved[key]) [_defaults setObject:data forKey:[full stringByAppendingString:@".recovery"]];
    }
    // The login shell comes from the password database; $SHELL can be stale.
    NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
    struct passwd *user = getpwuid(getuid());
    NSString *shell = user && user->pw_shell && *user->pw_shell ? @(user->pw_shell) : (env[@"SHELL"] ?: @"/bin/zsh");
    // An app opened from the Finder gets no LANG.
    NSString *lang = env[@"LANG"] ? @"" : DRMLanguageSetting(NSLocale.preferredLanguages.firstObject ?: @"", NSLocale.currentLocale.regionCode);
    id dock = [_defaults objectForKey:DockBellKey];
    return @{
        @"home": NSHomeDirectory(), @"hosts": DRMHostNames(), @"shell": shell, @"shell_runs": @(DRMCanRun(shell)), @"lang": lang,
        @"version": [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"", @"dock_bell": @(dock ? [dock boolValue] : YES),
        @"bash": @(access("/bin/bash", X_OK) == 0), @"clipboard": @([_defaults boolForKey:ClipboardKey]), @"saved": saved,
    };
}

- (void)close {
    if (_app) drum_close(_app);
    _app = 0;
}

- (void)lookAtShellAndFolder:(BOOL)folder {
    pid_t shell = _app ? (pid_t)drum_pid(_app) : 0;
    if (shell <= 0) return;
    pid_t group = DRMGroupInFront(drum_fd(_app));
    void (^tell)(NSString *, NSString *) = ^(NSString *path, NSString *file) {
        if (!self->_app) return;
        NSData *name = UTF8(DRMProcessName(shell)), *program = UTF8(DRMProcessName(group)), *where = UTF8(path), *which = UTF8(file);
        drum_saw(self->_app, DRMNow(), (uint32_t)shell, BYTES(name), BYTES(program), group == shell, BYTES(where), BYTES(which));
        [self settle];
    };
    // Only one question at a time: a volume that stopped answering would hold them all.
    if (!folder || _looking) return tell(@"", @"");
    _looking = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *path = nil, *file = nil;
        DRMFolderOf(shell, &path, &file);
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_looking = NO;
            tell(path ?: @"", file ?: @"");
        });
    });
}

- (void)check:(NSDictionary<NSString *, NSString *> *)what {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL folder = DRMFolderIsUsable(what[@"path"], what[@"file"]), shell = DRMCanRun(what[@"shell"]);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_app) return;
            drum_checked(self->_app, DRMNow(), folder, shell);
            [self settle];
        });
    });
}

- (void)settle {
    // An effect may lead to another call; the outer loop picks up whatever it adds.
    if (!_app || _settling) return;
    _settling = YES;
    for (NSArray *effects = [self json:@"effects"]; effects.count; effects = [self json:@"effects"]) {
        for (NSDictionary *e in effects) {
            NSString *what = e[@"do"];
            if ([what isEqual:@"save"]) {
                [_defaults setObject:UTF8(e[@"json"]) forKey:[@"drum." stringByAppendingString:e[@"key"]]];
            } else if ([what isEqual:@"save_flag"]) {
                [_defaults setBool:[e[@"on"] length] > 0 forKey:e[@"key"]];
            } else if (_effect) {
                _effect(e);
            }
        }
    }
    _settling = NO;
    int32_t trap = blood_last_trap_code();
    if (trap) NSLog(@"Drum: %s (%d)", blood_last_trap_msg(), trap);
    if (_schedule) _schedule();
}

- (NSData *)take:(uint64_t)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (length) drum_take(_app, data.mutableBytes, length);
    return data;
}

- (NSString *)text:(NSString *)what {
    NSData *name = UTF8(what);
    NSData *data = [self take:drum_text(_app, BYTES(name))];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

- (nullable id)json:(NSString *)what {
    NSData *name = UTF8(what);
    NSData *data = [self take:drum_text(_app, BYTES(name))];
    return data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
}

- (void)set:(NSString *)what on:(BOOL)on {
    NSData *name = UTF8(what);
    drum_set(_app, DRMNow(), BYTES(name), on);
    [self settle];
}

- (void)command:(NSString *)name {
    NSData *data = UTF8(name);
    drum_command(_app, DRMNow(), BYTES(data));
    [self settle];
}

- (BOOL)can:(NSString *)name {
    NSData *data = UTF8(name);
    return drum_can(_app, BYTES(data));
}

- (BOOL)is:(NSString *)name {
    NSData *data = UTF8(name);
    return drum_is(_app, BYTES(data));
}

- (void)change:(NSString *)control to:(NSString *)value {
    NSData *name = UTF8(control), *data = UTF8(value);
    drum_change(_app, DRMNow(), BYTES(name), BYTES(data));
    [self settle];
}

- (void)insert:(NSString *)text {
    NSData *data = UTF8(text);
    drum_insert(_app, DRMNow(), BYTES(data));
    [self settle];
}

- (void)paste:(NSString *)text {
    NSData *data = UTF8(text);
    drum_paste(_app, BYTES(data));
    [self settle];
}

- (BOOL)drop:(NSArray<NSURL *> *)files {
    NSMutableArray<NSString *> *paths = [NSMutableArray new];
    for (NSURL *file in files) [paths addObject:file.path ?: @""];
    NSData *data = UTF8([paths componentsJoinedByString:@"\0"]);
    BOOL taken = drum_drop(_app, BYTES(data));
    [self settle];
    return taken;
}

- (void)search:(NSString *)query options:(uint32_t)options {
    NSData *data = UTF8(query);
    drum_search(_app, DRMNow(), BYTES(data), options);
    [self settle];
}

- (nullable NSString *)addProfile:(nullable NSData *)file {
    NSData *name = UTF8(NSUUID.UUID.UUIDString);
    NSData *bytes = file ?: NSData.data;
    uint64_t length = drum_profile(_app, BYTES(name), BYTES(bytes), file != nil);
    NSData *trouble = [self take:length];
    [self settle];
    return trouble.length ? [[NSString alloc] initWithData:trouble encoding:NSUTF8StringEncoding] : nil;
}
@end
