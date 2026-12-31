#import "App.h"

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) DRMApp *delegate = [[DRMApp alloc] initWithDefaults:NSUserDefaults.standardUserDefaults];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
