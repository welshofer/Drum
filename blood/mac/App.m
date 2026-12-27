#import "App.h"
#import <Carbon/Carbon.h>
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
    BOOL _secret;
}

- (instancetype)initWithDefaults:(NSUserDefaults *)defaults {
    if (!(self = [super init])) return nil;
    _defaults = defaults;
    return self;
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    // Holding a key repeats it; the accent menu has no place in a terminal.
    [_defaults registerDefaults:@{@"ApplePressAndHoldEnabled": @NO}];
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
    _window.contentMinSize = NSMakeSize(240, 120);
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
    [NSLayoutConstraint activateConstraints:@[
        [_find.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-28],
        [_find.topAnchor constraintEqualToAnchor:content.topAnchor constant:12],
    ]];
    _window.contentView = content;
    [_window center];
    [_window setFrameAutosaveName:@"terminal"];
    [_window makeFirstResponder:_terminal];
    [_window makeKeyAndOrderFront:nil];
}

- (void)motionChanged { [_core set:@"reduce_motion" on:NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion]; }
- (void)applicationDidBecomeActive:(NSNotification *)note { [_core set:@"active" on:YES]; }
- (void)applicationWillResignActive:(NSNotification *)note { [_core set:@"active" on:NO]; }
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return _window != nil; }
- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }

/// Closing the terminal ends Drum, even with Settings open.
- (void)windowWillClose:(NSNotification *)note { if (note.object == _window) [_settings close]; }

/// The first ⌘Q is refused so the tube can switch off; Blood then asks for the second. A
/// logout or restart is answered at once: refusing it even briefly calls the whole thing off.
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    if (!_core.app || !_window) return NSTerminateNow;
    BOOL now = drum_quit(_core.app, DRMNow(), self.systemQuit || !_window.visible);
    [_core settle];
    return now ? NSTerminateNow : NSTerminateCancel;
}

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
    else if ([what isEqual:@"title"]) _window.title = effect[@"text"];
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

- (void)read {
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
        _settings.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
        _settings.toolbarStyle = NSWindowToolbarStylePreference;
        _settings.releasedWhenClosed = NO;
        _settings.title = @"Drum Settings";
        [_settings setContentSize:NSMakeSize(500, 660)];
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

- (void)find:(nullable id)sender { [_find open]; }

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

    NSMenu *view = add(@"View");
    [view addItem:[self item:@"Increase Font Size" does:@"zoom_in" key:@"+" flags:cmd]];
    NSMenuItem *plain = [self item:@"Increase Font Size" does:@"zoom_in" key:@"=" flags:cmd];
    plain.hidden = YES;
    plain.allowsKeyEquivalentWhenHidden = YES;
    [view addItem:plain];
    [view addItem:[self item:@"Decrease Font Size" does:@"zoom_out" key:@"-" flags:cmd]];
    [view addItem:[self item:@"Reset Font Size" does:@"zoom_reset" key:@"0" flags:cmd]];
    [view addItem:NSMenuItem.separatorItem];
    [view addItemWithTitle:@"Enter Full Screen" action:@selector(toggleFullScreen:) keyEquivalent:@"f"].keyEquivalentModifierMask = cmd | NSEventModifierFlagControl;

    NSMenu *tube = add(@"Tube");
    [tube addItem:[self item:@"Power Cycle" does:@"power_cycle" key:@"r" flags:cmd]];
    [tube addItem:[self item:@"Retry Shell" does:@"retry_shell" key:@"R" flags:shift]];
    [tube addItem:NSMenuItem.separatorItem];
    [tube addItem:[self item:@"Clear Scrollback" does:@"clear" key:@"k" flags:cmd]];
    [tube addItem:[self item:@"Option Key Sends Meta" does:@"option_as_meta" key:@"o" flags:option]];

    NSMenu *window = add(@"Window");
    [window addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [window addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    NSApp.windowsMenu = window;
    NSMenu *help = add(@"Help");
    NSApp.helpMenu = help;
    return bar;
}
@end
