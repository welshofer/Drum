#import "Listener.h"
#import <fcntl.h>
#import <poll.h>
#import <unistd.h>

/// How long to wait before asking again after output, in milliseconds, doubled each time nothing
/// comes. After the last there is no hurry left, and the thread sleeps until something does.
enum { FirstWait = 20, LastWait = 640 };

@implementation DRMListener {
    int _stop;
    BOOL _stopped;
}

- (nullable instancetype)initWithTerminal:(int)terminal heard:(void (^)(void))heard {
    if (!(self = [super init])) return nil;
    int copy = fcntl(terminal, F_DUPFD_CLOEXEC, 0), ends[2];
    if (copy < 0) return nil;
    if (pipe(ends) != 0) {
        close(copy);
        return nil;
    }
    for (int i = 0; i < 2; i++) fcntl(ends[i], F_SETFD, FD_CLOEXEC);
    int asked = ends[0];
    _stop = ends[1];
    __weak DRMListener *listener = self;
    void (^tell)(void) = ^{
        DRMListener *l = listener;
        if (l && !l->_stopped) heard();
    };
    NSThread *thread = [[NSThread alloc] initWithBlock:^{ Listen(copy, asked, tell); }];
    thread.name = @"Drum output";
    thread.qualityOfService = NSQualityOfServiceUserInteractive;
    [thread start];
    return self;
}

static void Listen(int terminal, int asked, void (^tell)(void)) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    struct pollfd ends[2] = {{terminal, POLLIN, 0}, {asked, POLLIN, 0}};
    int wait = -1;
    for (;;) {
        int ready = poll(ends, 2, wait);
        if (ready < 0 && errno == EINTR) continue;
        if (ready < 0 || ends[1].revents) break;
        if (ready == 0) {
            wait = wait >= LastWait ? -1 : wait * 2;
            continue;
        }
        // Not before the last of it was read, or the answer would be the same.
        dispatch_async(dispatch_get_main_queue(), ^{
            tell();
            dispatch_semaphore_signal(done);
        });
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        wait = FirstWait;
    }
    close(terminal);
    close(asked);
}

- (void)stop {
    if (_stopped) return;
    _stopped = YES;
    // The thread sees its end of the pipe close.
    close(_stop);
}

- (void)dealloc { [self stop]; }
@end
