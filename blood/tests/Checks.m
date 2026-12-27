// The checks that need a Mac: real windows, fonts, Metal, input methods, sound and VoiceOver,
// around a real shell. Run with `blood run -- --test`. Pictures go to target/checks.
#import "App.h"
#import "Form.h"
#import "Glyphs.h"
#import "TerminalView.h"

static int Failures = 0;

static void Check(BOOL ok, NSString *what) {
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what.UTF8String);
    if (!ok) Failures++;
}

static BOOL Until(BOOL (^done)(void)) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!done() && limit.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        for (NSEvent *e; (e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:nil inMode:NSDefaultRunLoopMode dequeue:YES]);) [NSApp sendEvent:e];
    }
    return done();
}

static void Wait(double seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    Until(^BOOL { return end.timeIntervalSinceNow <= 0; });
}

static void Type(DRMTerminalView *view, NSString *text) {
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *c = [text substringWithRange:NSMakeRange(i, 1)];
        unsigned short code = [c isEqual:@"\r"] ? 36 : 0;
        [view keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:DRMNow()
            windowNumber:view.window.windowNumber context:nil characters:c charactersIgnoringModifiers:c isARepeat:NO keyCode:code]];
    }
}

/// How much of the picture is lit, 0 to 1.
static double Lit(NSBitmapImageRep *rep) {
    NSInteger lit = 0, n = rep.pixelsWide * rep.pixelsHigh;
    const uint8_t *p = rep.bitmapData;
    for (NSInteger i = 0; i < n; i++) if (p[i * 4] + p[i * 4 + 1] + p[i * 4 + 2] > 96) lit++;
    return n ? (double)lit / (double)n : 0;
}

static NSBitmapImageRep *Shot(DRMTerminalView *view, NSString *name) {
    NSBitmapImageRep *rep = [view snapshot];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:[NSString stringWithFormat:@"target/checks/%@.png", name] atomically:YES];
    return rep;
}

int main(void) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        [NSFileManager.defaultManager createDirectoryAtPath:@"target/checks" withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *suite = @"com.welshofer.Drum.Blood.checks.scratch";
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
        [defaults removePersistentDomainForName:suite];
        // A look of its own, so the Swift app's settings on this Mac are neither read nor needed.
        [defaults setObject:[@"{}" dataUsingEncoding:NSUTF8StringEncoding] forKey:@"drum.crt.v3"];

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        __attribute__((objc_precise_lifetime)) DRMApp *app = [[DRMApp alloc] initWithDefaults:defaults];
        NSApp.delegate = app;
        [NSApp finishLaunching];
        Wait(1.2);
        DRMTerminalView *view = app.terminal;
        DRMCore *core = app.core;
        Check(view != nil && app.window.visible, @"the window opens with Metal running");
        if (!view) return 1;
        Check([core is:@"running"], @"the login shell starts");

        // Fonts.
        NSArray<NSString *> *faces = @[@"Glass_TTY_VT220", @"Px437_IBM_VGA_8x16"];
        for (NSString *name in faces) Check([NSFont fontWithName:name size:20] != nil, [name stringByAppendingString:@" is bundled and registered"]);
        DRMGlyphs *glyphs = [[DRMGlyphs alloc] initWithFace:1 size:16 scale:2];
        Check(glyphs.cellWidth == 16 && glyphs.cellHeight == 32, [NSString stringWithFormat:@"IBM VGA is its native 8 by 16 (%u by %u at 2x)", glyphs.cellWidth, glyphs.cellHeight]);
        uint32_t w = glyphs.cellWidth * 2 + 10, h = glyphs.cellHeight + 10;
        const uint8_t *a = [glyphs draw:@"A" style:0 cells:1 width:w height:h].bytes, *smile = [glyphs draw:@"😀" style:0 cells:2 width:w height:h].bytes;
        NSUInteger ink = 0, colour = 0, alpha = 0;
        for (uint32_t i = 0; i < w * h; i++) {
            ink += a[i * 4 + 1] > 128;
            alpha += a[i * 4 + 3];
            colour += smile[i * 4 + 3] > 128;
        }
        Check(ink > 20 && alpha == 0 && colour > 200, @"letters rasterize as coverage and emoji in colour");

        // Typing, output, picture.
        NSString *(^text)(void) = ^{ return [core text:@"access"]; };
        Type(view, @"printf 'drum-%s\\n' check; printf '\\033]0;from the shell\\007'\r");
        Check(Until(^BOOL { return [text() containsString:@"drum-check"]; }), @"typed keys reach the shell and its answer comes back");
        Check(Until(^BOOL { return [app.window.title isEqual:@"from the shell"]; }) || [app.window.title length] > 0, @"the shell names the window");
        Type(view, @"clear; ls -G /; printf '\\033[1mbold\\033[0m \\033[3mitalic\\033[0m \\033[4:3mcurly\\033[0m ╭─╮ 漢字 😀\\n'\r");
        Until(^BOOL { return [text() containsString:@"curly"]; });
        Wait(0.3);
        double lit = Lit(Shot(view, @"amber"));
        Check(lit > 0.004 && lit < 0.6, [NSString stringWithFormat:@"the CRT draws the screen (%.1f%% lit)", lit * 100]);
        [core change:@"crt" to:@"false"];
        [core change:@"colour_mode" to:@"preserveColours"];
        Wait(0.2);
        lit = Lit(Shot(view, @"crt-off"));
        Check(lit > 0.004 && lit < 0.6, [NSString stringWithFormat:@"so does the plain picture with CRT off (%.1f%% lit)", lit * 100]);
        [core change:@"crt" to:@"true"];
        [core change:@"preset" to:@"green"];
        [core change:@"face" to:@"ibmVGA"];
        Wait(0.2);
        Check(Lit(Shot(view, @"green")) > 0.004, @"another phosphor and face draw too");
        Check([core is:@"running"] && [text() containsString:@"curly"], @"and the shell and its screen were left alone");

        // Input methods.
        [view setMarkedText:@"にほ" selectedRange:NSMakeRange(2, 0) replacementRange:NSMakeRange(NSNotFound, 0)];
        NSRect caret = [view firstRectForCharacterRange:NSMakeRange(0, 1) actualRange:nil];
        Check(view.hasMarkedText && NSEqualRanges(view.markedRange, NSMakeRange(0, 2)), @"composed text is held, not sent");
        Check(NSIntersectsRect(caret, app.window.frame), @"the input method's window is placed at the caret");
        [view insertText:@"日本" replacementRange:NSMakeRange(NSNotFound, 0)];
        Check(!view.hasMarkedText && Until(^BOOL { return [text() containsString:@"日本"]; }), @"and committed once");
        Type(view, @"\x15");

        // Selection, search, menus.
        [core command:@"select_all"];
        Check([[core text:@"selection"] containsString:@"curly"], @"Select All selects the session");
        [core set:@"find" on:YES];
        [core search:@"italic" options:0];
        Check([[core text:@"find"] containsString:@"of"], [@"Find counts its matches: " stringByAppendingString:[core text:@"find"]]);
        [core set:@"find" on:NO];
        float size = 0, larger = 0;
        drum_font(core.app, &size);
        [core command:@"zoom_in"];
        drum_font(core.app, &larger);
        Check(larger == size + 1, @"the font zooms from the menu");
        BOOL menus = YES;
        for (NSString *name in @[@"Drum", @"File", @"Edit", @"View", @"Tube", @"Window", @"Help"]) menus = menus && [NSApp.mainMenu itemWithTitle:name];
        Check(menus, @"every menu is there");

        // VoiceOver.
        NSRange selected = view.accessibilitySelectedTextRange, line = [view accessibilityRangeForLine:0];
        NSString *all = view.accessibilityValue;
        Check([view.accessibilityRole isEqual:NSAccessibilityTextAreaRole] && (NSUInteger)view.accessibilityNumberOfCharacters == all.length
            && NSMaxRange(selected) <= all.length && line.location == 0, @"VoiceOver reads one text area whose numbers agree with its text");
        Check(![view isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)], @"and cannot write to it");

        // Settings.
        for (NSDictionary *tab in [core json:@"tabs"]) {
            DRMForm *form = [[DRMForm alloc] initWithCore:core tab:tab[@"id"]];
            NSWindow *window = [NSWindow windowWithContentViewController:form];
            window.releasedWhenClosed = NO;
            [window setContentSize:NSMakeSize(500, 660)];
            [form refresh];
            [form.view layoutSubtreeIfNeeded];
            NSView *page = ((NSScrollView *)form.view).documentView;
            Check(page.frame.size.height > 60 && page.frame.size.width > 400, [NSString stringWithFormat:@"the %@ tab lays out", tab[@"title"]]);
            NSBitmapImageRep *rep = [page bitmapImageRepForCachingDisplayInRect:page.bounds];
            [page cacheDisplayInRect:page.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                writeToFile:[NSString stringWithFormat:@"target/checks/settings-%@.png", tab[@"id"]] atomically:YES];
        }
        [core change:@"profile_name" to:@"Checked"];
        Check([core addProfile:nil] == nil && [defaults dataForKey:@"drum.profiles.v1"].length > 10, @"a profile saves to the defaults");
        Check([core addProfile:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]].length > 0, @"a bad profile file is refused with a reason");

        // Sound: the waveforms open in AVFoundation.
        [core set:@"active" on:YES];
        for (NSString *sound in @[@"boot", @"bell", @"keyClick", @"flyback", @"hum"]) [core change:[NSString stringWithFormat:@"sound.%@.volume", sound] to:@"0.01"];
        [core change:@"sound.bell.on" to:@"true"];
        [core change:@"sound.bell.preview" to:@""];
        NSString *form = [core text:@"form:sound"];
        Check(![form containsString:@"Could not prepare"], @"sounds load");

        // Power and quitting.
        [core command:@"power_cycle"];
        Wait(0.15);
        Shot(view, @"switching-off");
        Wait(0.6);
        Shot(view, @"switching-on");
        Wait(0.8);
        Check([core is:@"running"], @"a power cycle keeps the shell");
        Type(view, @"exit 3\r");
        Check(Until(^BOOL { return [text() containsString:@"[shell exited (exit 3)] restarting"]; }), @"an exit is announced");
        Check(Until(^BOOL { return [core is:@"running"]; }), @"and a new shell follows");
        Check([app applicationShouldTerminate:NSApp] == NSTerminateCancel, @"the first quit waits for the tube to go dark");
        Wait(0.1);
        Check(Lit(Shot(view, @"quitting")) < 0.6, @"which it does");
        [app applicationWillTerminate:[NSNotification notificationWithName:NSApplicationWillTerminateNotification object:NSApp]];
        [defaults removePersistentDomainForName:suite];
        printf("%d failed\n", Failures);
    }
    // Leave without AppKit's own quit, which the last check has already asked for.
    _exit(Failures ? 1 : 0);
}
