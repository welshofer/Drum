#import "App.h"
#import <Accessibility/Accessibility.h>
#import <Carbon/Carbon.h>
#import <poll.h>
#import <sys/ioctl.h>
#import <fcntl.h>
#import <unistd.h>
#import "FindBar.h"
#import "Form.h"
#import "Sound.h"
#import "TerminalView.h"

@implementation DRMApp {
    NSUserDefaults *_defaults;
    DRMSound *_sound;
    DRMFindBar *_find;
    NSWindow *_settings;
    dispatch_source_t _output, _exit;
    BOOL _secret, _mayEnd;
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if (!(self = [super init])) return nil;
    _defaults = defaults;
    _question = ^{
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"A program is still running";
        alert.informativeText = @"It ends when Drum quits, and what it has not saved is lost.";
        [alert addButtonWithTitle:@"Quit"].hasDestructiveAction = YES;
        [alert addButtonWithTitle:@"Cancel"];
        return (BOOL)([alert runModal] == NSAlertFirstButtonReturn);
    };
    return self;
}

/// Holding a key repeats it instead of offering accents. macOS looks once, before the first key. A
/// choice someone has made for all apps still counts.
- (void)applicationWillFinishLaunching:(NSNotification *)note {
    [NSUserDefaults.standardUserDefaults registerDefaults:@{@"ApplePressAndHoldEnabled": @NO}];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [NSApp registerServicesMenuSendTypes:@[NSPasteboardTypeString] returnTypes:@[]];
    NSApp.mainMenu = [self menu];
    NSError *error = nil;
    _core = [[DRMCore alloc] initWithDefaults:_defaults];
    _sound = [[DRMSound alloc] initWithCore:_core];
    __weak DRMApp *app = self;
    _core.effect = ^(NSDictionary *effect) { [app perform:effect]; };
    _terminal = _core ? [[DRMTerminalView alloc] initWithCore:_core error:&error] : nil;
    if (!_terminal) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Drum could not start its display.";
        alert.informativeText = error.localizedDescription ?: @"Reopen Drum to try again.";
        [alert runModal];
        [NSApp terminate:nil];
        return;
    }
    _core.schedule = ^{ [app.terminal wake]; };
    [self open];
    [self motionChanged];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(motionChanged)
        name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(caretSettingChanged)
        name:AXPrefersNonBlinkingTextInsertionIndicatorDidChangeNotification object:nil];
    [self caretSettingChanged];
    [_core set:@"active" on:NSApp.active];
    [_core set:@"power" on:YES];
}

- (void)open {
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1280, 400) styleMask:style backing:NSBackingStoreBuffered defer:NO];
    _window.title = @"Drum";
    _window.releasedWhenClosed = NO;
    _window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _window.backgroundColor = NSColor.blackColor;
    // A narrower window would wrap the history until it no longer fits.
    _window.contentMinSize = NSMakeSize(480, 160);
    _window.tabbingMode = NSWindowTabbingModeDisallowed;
    _window.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    _window.delegate = self;
    NSView *content = [NSView new];
    _terminal.frame = content.bounds;
    _terminal.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [content addSubview:_terminal];
    _find = [[DRMFindBar alloc] initWithCore:_core];
    _find.hidden = YES;
    __weak DRMApp *app = self;
    _find.closed = ^{ [app.window makeFirstResponder:app.terminal]; };
    [content addSubview:_find];
    NSLayoutConstraint *high = [_find.topAnchor constraintEqualToAnchor:content.topAnchor constant:12];
    NSLayoutConstraint *low = [_find.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-12];
    [NSLayoutConstraint activateConstraints:@[[_find.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-28], high]];
    _find.moved = ^(BOOL down) {
        (down ? high : low).active = NO;
        (down ? low : high).active = YES;
    };
    _window.contentView = content;
    // The title bar is part of the 400 points.
    [_window setFrame:NSMakeRect(0, 0, 1280, 400) display:NO];
    [_window center];
    [_window setFrameAutosaveName:@"terminal"];
    [_window makeFirstResponder:_terminal];
    [_window makeKeyAndOrderFront:nil];
}

- (void)motionChanged { [_core set:@"reduce_motion" on:NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion]; }
- (void)caretSettingChanged { [_core set:@"still_caret" on:AXPrefersNonBlinkingTextInsertionIndicator()]; }
- (void)applicationDidBecomeActive:(NSNotification *)note { [_core set:@"active" on:YES]; }
- (void)applicationWillResignActive:(NSNotification *)note {
    [_core set:@"active" on:NO];
    // Another app hears of it when Command-Tab ends.
    [_core set:@"command" on:NO];
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return _window != nil; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

/// Closing the terminal ends Drum, even with Settings open.
- (void)windowWillClose:(NSNotification *)note { if (note.object == _window) [_settings close]; }

/// The first ⌘Q is refused so the tube can switch off; Blood then asks for the second. A
/// logout or restart is answered at once: refusing it even briefly calls the whole thing off.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (!_core.app || !_window) return NSTerminateNow;
    if (![_core is:@"quitting"] && ![self mayEndProgram]) return NSTerminateCancel;
    BOOL now = drum_quit(_core.app, DRMNow(), self.systemQuit || !_window.visible);
    [_core settle];
    return now ? NSTerminateNow : NSTerminateCancel;
}

/// Asks before a program that is still running ends with the terminal. A background job doesn't
/// count, nor do tmux and screen, which go on without it.
- (BOOL)mayEndProgram {
    [_core lookAtShellAndFolder:NO];
    if (_mayEnd || ![_core is:@"busy"]) return YES;
    [NSApp unhide:nil];
    [NSApp activate];
    return _mayEnd = self.question();
}

- (BOOL)windowShouldClose:(NSWindow *)window { return window != _window || [self mayEndProgram]; }

- (BOOL)systemQuit {
    NSAppleEventDescriptor *event = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    NSAppleEventDescriptor *why = [event attributeDescriptorForKeyword:kAEQuitReason] ?: [event paramDescriptorForKeyword:kAEQuitReason];
    if (!why) return NO;
    OSType reason = why.enumCodeValue;
    return reason == kAEQuitAll || reason == kAEShutDown || reason == kAERestart || reason == kAELogOut || reason == kAEReallyLogOut;
}

- (void)applicationWillTerminate:(NSNotification *)note {
    [self keepSecret:NO];
    [self stopListening];
    [_core close];
}

// What Blood asks for.

- (void)perform:(NSDictionary<NSString *, id> *)effect {
    NSString *what = effect[@"do"];
    if ([what isEqual:@"shell"]) [self listen];
    else if ([what isEqual:@"shell_quiet"]) [self stopReading];
    else if ([what isEqual:@"shell_gone"]) [self stopListening];
    else if ([what isEqual:@"sound"]) [_sound cue:effect];
    else if ([what isEqual:@"watch"]) [_core lookAtShellAndFolder:YES];
    else if ([what isEqual:@"check"]) [_core check:effect];
    else if ([what isEqual:@"title"]) _window.title = effect[@"text"];
    else if ([what isEqual:@"subtitle"]) _window.subtitle = effect[@"text"];
    else if ([what isEqual:@"dock"]) {
        NSApp.dockTile.badgeLabel = [effect[@"bell"] length] ? @"•" : nil;
        if ([effect[@"bell"] length]) [NSApp requestUserAttention:NSInformationalRequest];
    }
    else if ([what isEqual:@"copy"]) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:effect[@"text"] forType:NSPasteboardTypeString];
    } else if ([what isEqual:@"look"]) {
        [_terminal refont];
        [self refreshSettings];
    } else if ([what isEqual:@"settings"]) [self refreshSettings];
    else if ([what isEqual:@"find"]) [_find refresh];
    else if ([what isEqual:@"open"]) [self openLink:effect[@"url"]];
    else if ([what isEqual:@"ask"]) [self askAbout:effect];
    else if ([what isEqual:@"beep"]) NSBeep();
    else if ([what isEqual:@"secret_on"]) [self keepSecret:YES];
    else if ([what isEqual:@"secret_off"]) [self keepSecret:NO];
    else if ([what isEqual:@"quit"]) dispatch_async(dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
}

/// While a password is being typed, other apps can't read the keyboard.
- (void)keepSecret:(BOOL)on {
    if (on == _secret) return;
    _secret = on;
    if (on) EnableSecureEventInput(); else DisableSecureEventInput();
}

- (void)openLink:(NSString *)address {
    NSURL *url = [NSURL URLWithString:address];
    if (!url || ![NSWorkspace.sharedWorkspace openURL:url]) NSBeep();
}

- (void)askAbout:(NSDictionary *)link {
    NSAlert *alert = [NSAlert new];
    alert.messageText = link[@"title"];
    alert.informativeText = link[@"detail"];
    [alert addButtonWithTitle:@"Cancel"];
    [alert addButtonWithTitle:@"Open"];
    [alert beginSheetModalForWindow:_window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn) [self openLink:link[@"url"]];
    }];
}

// The shell's output and its exit, both on the main queue.

- (void)listen {
    [self stopListening];
    int fd = drum_fd(_core.app);
    pid_t pid = (pid_t)drum_pid(_core.app);
    if (fd < 0 || pid <= 0) return;
    fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
    // A copy of its own, so the source never watches a number Blood has closed.
    int copy = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (copy < 0) return;
    __weak DRMApp *app = self;
    _output = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)copy, 0, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_output, ^{ [app read]; });
    dispatch_source_set_cancel_handler(_output, ^{ close(copy); });
    dispatch_resume(_output);
    // A job left in the background can hold the terminal open after the shell has gone.
    _exit = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_exit, ^{ [app read]; });
    dispatch_resume(_exit);
    // It may have gone before anyone was listening.
    if (kill(pid, 0) != 0) dispatch_async(dispatch_get_main_queue(), ^{ [app read]; });
}

static double LastEvent;
static BOOL Stuck;
- (void)probe {
    double quiet = DRMNow() - LastEvent;
    if (quiet < 0.05 || !_core.app) return;
    int fd = drum_fd(_core.app);
    struct pollfd p = {fd, POLLIN, 0};
    int polled = poll(&p, 1, 0);
    fd_set set; FD_ZERO(&set); FD_SET(fd, &set);
    struct timeval none = {0, 0};
    int selected = select(fd + 1, &set, NULL, NULL, &none);
    int queued = -1, out = -1;
    ioctl(fd, FIONREAD, &queued);
    ioctl(fd, TIOCOUTQ, &out);
    if ((polled > 0 || selected > 0 || queued > 0) && !Stuck) {
        Stuck = YES;
        FILE *f = fopen("/tmp/drum-probe.txt", "a");
        fprintf(f, "quiet %.3f poll %d (%x) select %d fionread %d outq %d\n", quiet, polled, p.revents, selected, queued, out);
        fclose(f);
    }
    if (quiet > 0.6 && Stuck) {
        double before = LastEvent;
        [self read];
        FILE *f = fopen("/tmp/drum-probe.txt", "a");
        fprintf(f, "  read by hand after %.3f\n", DRMNow() - before);
        fclose(f);
    }
}

- (void)read {
    LastEvent = DRMNow();
    Stuck = NO;
    if (!_core.app) return;
    drum_read(_core.app, DRMNow());
    [_core settle];
    [_terminal announce];
}

- (void)stopReading {
    if (_output) dispatch_source_cancel(_output);
    _output = nil;
}

- (void)stopListening {
    [self stopReading];
    if (_exit) dispatch_source_cancel(_exit);
    _exit = nil;
}

// Settings.

- (void)showSettings:(nullable id)sender {
    if (!_settings) {
        NSTabViewController *tabs = [NSTabViewController new];
        tabs.tabStyle = NSTabViewControllerTabStyleToolbar;
        for (NSDictionary *tab in [_core json:@"tabs"]) {
            NSTabViewItem *item = [NSTabViewItem tabViewItemWithViewController:[[DRMForm alloc] initWithCore:_core tab:tab[@"id"]]];
            item.label = tab[@"title"];
            item.image = [NSImage imageWithSystemSymbolName:tab[@"symbol"] accessibilityDescription:nil];
            [tabs addTabViewItem:item];
        }
        _settings = [NSWindow windowWithContentViewController:tabs];
        // One that can be resized is kept no higher than its display, and every tab scrolls.
        _settings.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable;
        _settings.toolbarStyle = NSWindowToolbarStylePreference;
        _settings.releasedWhenClosed = NO;
        _settings.title = @"Drum Settings";
        [_settings setContentSize:NSMakeSize(500, 660)];
        _settings.contentMinSize = NSMakeSize(500, 150);
        _settings.contentMaxSize = NSMakeSize(500, 10000);
        [_settings center];
    }
    [_settings makeKeyAndOrderFront:nil];
}

- (void)refreshSettings {
    if (!_settings.visible) return;
    for (NSTabViewItem *item in ((NSTabViewController *)_settings.contentViewController).tabViewItems) [(DRMForm *)item.viewController refresh];
}

// Menus. An item's identifier is the command Blood knows it by.

- (void)command:(NSMenuItem *)item {
    [_core command:item.identifier];
    if ([item.identifier hasPrefix:@"find_"]) [_find refresh];
}

- (void)find:(nullable id)sender {
    [_window makeKeyAndOrderFront:nil];
    [_find open];
}

- (void)showHelp:(nullable id)sender { [self openLink:@"https://github.com/welshofer/Drum#using-drum"]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (!_core.app) return item.action != @selector(command:);
    if (item.action != @selector(command:)) return YES;
    if ([item.identifier isEqual:@"option_as_meta"]) item.state = [_core is:item.identifier];
    return [_core can:item.identifier];
}

- (NSMenuItem *)item:(NSString *)title does:(NSString *)command key:(NSString *)key flags:(NSEventModifierFlags)flags {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:@selector(command:) keyEquivalent:key];
    item.keyEquivalentModifierMask = flags;
    item.identifier = command;
    item.target = self;
    return item;
}

- (NSMenu *)menu {
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = cmd | NSEventModifierFlagShift, option = cmd | NSEventModifierFlagOption;
    NSMenu *bar = [NSMenu new];
    NSMenu *(^add)(NSString *) = ^(NSString *title) {
        NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
        [bar addItemWithTitle:title action:nil keyEquivalent:@""].submenu = menu;
        return menu;
    };
    NSMenu *drum = add(@"Drum");
    [drum addItemWithTitle:@"About Drum" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [drum addItem:NSMenuItem.separatorItem];
    [drum addItemWithTitle:@"Settings…" action:@selector(showSettings:) keyEquivalent:@","].target = self;
    [drum addItem:NSMenuItem.separatorItem];
    NSMenu *services = [NSMenu new];
    [drum addItemWithTitle:@"Services" action:nil keyEquivalent:@""].submenu = services;
    NSApp.servicesMenu = services;
    [drum addItem:NSMenuItem.separatorItem];
    [drum addItemWithTitle:@"Hide Drum" action:@selector(hide:) keyEquivalent:@"h"];
    [drum addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"].keyEquivalentModifierMask = option;
    [drum addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [drum addItem:NSMenuItem.separatorItem];
    [drum addItemWithTitle:@"Quit Drum" action:@selector(terminate:) keyEquivalent:@"q"];

    [add(@"File") addItemWithTitle:@"Close" action:@selector(performClose:) keyEquivalent:@"w"];

    NSMenu *edit = add(@"Edit");
    [edit addItemWithTitle:@"Undo" action:@selector(undo:) keyEquivalent:@"z"];
    [edit addItemWithTitle:@"Redo" action:@selector(redo:) keyEquivalent:@"Z"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItemWithTitle:@"Find…" action:@selector(find:) keyEquivalent:@"f"].target = self;
    [edit addItem:[self item:@"Find Next" does:@"find_next" key:@"g" flags:cmd]];
    [edit addItem:[self item:@"Find Previous" does:@"find_previous" key:@"G" flags:shift]];
    [edit addItem:NSMenuItem.separatorItem];
    [edit addItem:[self item:@"Use Option as Meta Key" does:@"option_as_meta" key:@"o" flags:option]];
    [edit addItem:[self item:@"Clear to Start" does:@"clear" key:@"k" flags:cmd]];

    NSMenu *view = add(@"View");
    [view addItem:[self item:@"Increase Font Size" does:@"zoom_in" key:@"+" flags:cmd]];
    NSMenuItem *plain = [self item:@"Increase Font Size" does:@"zoom_in" key:@"=" flags:cmd];
    plain.hidden = YES;
    plain.allowsKeyEquivalentWhenHidden = YES;
    [view addItem:plain];
    [view addItem:[self item:@"Decrease Font Size" does:@"zoom_out" key:@"-" flags:cmd]];
    [view addItem:[self item:@"Reset Font Size" does:@"zoom_reset" key:@"0" flags:cmd]];
    [view addItem:NSMenuItem.separatorItem];
    NSString *(^named)(unichar) = ^(unichar key) { return [NSString stringWithCharacters:&key length:1]; };
    [view addItem:[self item:@"Scroll to Top" does:@"scroll_top" key:named(NSHomeFunctionKey) flags:cmd]];
    [view addItem:[self item:@"Scroll to Bottom" does:@"scroll_bottom" key:named(NSEndFunctionKey) flags:cmd]];
    [view addItem:[self item:@"Page Up" does:@"page_up" key:named(NSPageUpFunctionKey) flags:cmd]];
    [view addItem:[self item:@"Page Down" does:@"page_down" key:named(NSPageDownFunctionKey) flags:cmd]];
    [view addItem:NSMenuItem.separatorItem];
    [view addItemWithTitle:@"Enter Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"].keyEquivalentModifierMask = cmd | NSEventModifierFlagControl;

    NSMenu *tube = add(@"Tube");
    [tube addItem:[self item:@"Power Cycle" does:@"power_cycle" key:@"r" flags:cmd]];
    [tube addItem:[self item:@"Reset Terminal" does:@"reset_terminal" key:@"r" flags:option]];
    [tube addItem:[self item:@"Retry Shell" does:@"retry_shell" key:@"R" flags:shift]];

    NSMenu *window = add(@"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    NSApp.windowsMenu = window;
    NSMenu *help = add(@"Help");
    [help addItemWithTitle:@"Drum Help" action:@selector(showHelp:) keyEquivalent:@"?"].target = self;
    NSApp.helpMenu = help;
    return bar;
}
@end
