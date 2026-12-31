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

/// Average colour of a rectangle in points, 0 to 1 each.
static NSArray<NSNumber *> *Average(NSBitmapImageRep *rep, NSRect r, double scale) {
    double sum[3] = {0};
    NSInteger n = 0;
    for (NSInteger y = (NSInteger)(NSMinY(r) * scale); y < (NSInteger)(NSMaxY(r) * scale); y++) {
        for (NSInteger x = (NSInteger)(NSMinX(r) * scale); x < (NSInteger)(NSMaxX(r) * scale); x++, n++) {
            if (x < 0 || y < 0 || x >= rep.pixelsWide || y >= rep.pixelsHigh) continue;
            for (int k = 0; k < 3; k++) sum[k] += rep.bitmapData[(y * rep.pixelsWide + x) * 4 + k] / 255.0;
        }
    }
    return @[@(sum[0] / MAX(n, 1)), @(sum[1] / MAX(n, 1)), @(sum[2] / MAX(n, 1))];
}

static void Mouse(DRMTerminalView *view, NSEventType type, NSPoint at, NSInteger clicks) {
    NSEvent *e = [NSEvent mouseEventWithType:type location:[view convertPoint:at toView:nil] modifierFlags:0 timestamp:DRMNow()
        windowNumber:view.window.windowNumber context:nil eventNumber:0 clickCount:clicks pressure:1];
    if (type == NSEventTypeLeftMouseDown) [view mouseDown:e];
    if (type == NSEventTypeLeftMouseDragged) [view mouseDragged:e];
    if (type == NSEventTypeLeftMouseUp) [view mouseUp:e];
}

/// The first thing wrong with a laid-out page: text cut short, something outside it, or two
/// neighbours on top of each other.
static NSString *Untidy(NSView *view, NSView *page) {
    NSMutableArray<NSView *> *shown = [NSMutableArray new];
    for (NSView *sub in view.subviews) if (!sub.hidden && sub.frame.size.width > 0 && sub.frame.size.height > 0) [shown addObject:sub];
    for (NSView *sub in shown) {
        NSString *name = [sub isKindOfClass:NSTextField.class] ? ((NSTextField *)sub).stringValue : sub.identifier ?: sub.className;
        NSRect frame = [sub convertRect:sub.bounds toView:page];
        if (NSMinX(frame) < -1 || NSMaxX(frame) > NSMaxX(page.bounds) + 1) return [name stringByAppendingString:@" is outside the page"];
        if ([sub isKindOfClass:NSTextField.class] && !((NSTextField *)sub).editable) {
            NSTextField *label = (NSTextField *)sub;
            NSSize need = [label.cell cellSizeForBounds:NSMakeRect(0, 0, label.bounds.size.width, 10000)];
            if (need.height > label.bounds.size.height + 1 || (label.maximumNumberOfLines == 1 && need.width > label.bounds.size.width + 1)) {
                return [name stringByAppendingString:@" is cut short"];
            }
        }
        if ([sub isKindOfClass:NSControl.class]) continue;
        NSString *inside = Untidy(sub, page);
        if (inside) return inside;
    }
    if (![view isKindOfClass:NSStackView.class]) return nil;
    for (NSUInteger i = 0; i < shown.count; i++) for (NSUInteger j = i + 1; j < shown.count; j++) {
        NSRect both = NSIntersectionRect([shown[i] alignmentRectForFrame:shown[i].frame], [shown[j] alignmentRectForFrame:shown[j].frame]);
        if (both.size.width > 1 && both.size.height > 1) return [NSString stringWithFormat:@"%@ overlaps %@", shown[i].identifier ?: shown[i].className, shown[j].identifier ?: shown[j].className];
    }
    return nil;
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
        double launched = DRMNow();
        [NSApp finishLaunching];
        printf("      launching took %.0f ms\n", (DRMNow() - launched) * 1000);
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

        // Where the VT220's font has something else, another font has the character itself.
        DRMGlyphs *tty = [[DRMGlyphs alloc] initWithFace:0 size:20 scale:2];
        NSUInteger (^inked)(NSString *) = ^NSUInteger(NSString *c) {
            NSData *drawn = [tty draw:c style:0 cells:1 width:tty.cellWidth + 10 height:tty.cellHeight + 10];
            const uint8_t *p = drawn.bytes;
            NSUInteger n = 0;
            for (NSUInteger i = 1; i < drawn.length; i += 4) n += p[i] > 64;
            return n;
        };
        NSData *times = [tty draw:@"×" style:0 cells:1 width:tty.cellWidth + 10 height:tty.cellHeight + 10], *ligature = [tty draw:@"Œ" style:0 cells:1 width:tty.cellWidth + 10 height:tty.cellHeight + 10];
        Check(inked(@"\u00A0") == 0 && inked(@"×") > 10 && inked(@"é") > 10 && ![times isEqual:ligature], @"× and the no-break space look like themselves in the default font");

        // Typing, output, picture.
        NSString *(^text)(void) = ^{ return [core text:@"access"]; };
        Type(view, @"printf 'drum-%s\\n' check; printf '\\033]0;from the shell\\007'\r");
        Check(Until(^BOOL { return [text() containsString:@"drum-check"]; }), @"typed keys reach the shell and its answer comes back");
        Check(Until(^BOOL { return [app.window.title isEqual:@"from the shell"]; }), @"the shell names the window");
        // Where a link leads, until Command is let go somewhere else.
        Type(view, @"clear; printf '\\033[H\\033]8;;https://example.com/a\\033\\\\link here\\033]8;;\\033\\\\\\n'\r");
        Until(^BOOL { return [text() containsString:@"link here"] && ![text() containsString:@"printf"]; });
        NSEvent *(^flags)(NSEventModifierFlags) = ^(NSEventModifierFlags held) {
            return [NSEvent keyEventWithType:NSEventTypeFlagsChanged location:NSZeroPoint modifierFlags:held timestamp:DRMNow() windowNumber:app.window.windowNumber
                context:nil characters:@"" charactersIgnoringModifiers:@"" isARepeat:NO keyCode:55];
        };
        NSPoint overLink = [view convertPoint:NSMakePoint(50, 33) toView:nil];
        [view mouseMoved:[NSEvent mouseEventWithType:NSEventTypeMouseMoved location:overLink modifierFlags:NSEventModifierFlagCommand timestamp:DRMNow()
            windowNumber:app.window.windowNumber context:nil eventNumber:0 clickCount:0 pressure:0]];
        BOOL shown = [core is:@"link"];
        [app.window makeFirstResponder:nil];
        [NSApp postEvent:flags(0) atStart:NO];
        Check(shown && Until(^BOOL { return ![core is:@"link"]; }), @"a link shows where it leads until Command is let go, even elsewhere");
        [app.window makeFirstResponder:view];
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

        // Right way up, in the right place, in the right colours, and under the mouse.
        Type(view, @"clear; printf '\\033[31m█\\033[0m\\nalpha beta\\n'; printf '\\033[?25l'\r");
        Until(^BOOL { return [text() hasPrefix:@"█"]; });
        Wait(0.3);
        double scale = app.window.backingScaleFactor;
        DRMGlyphs *cell = [[DRMGlyphs alloc] initWithFace:0 size:20 scale:scale];
        double cw = cell.cellWidth / scale, ch = cell.cellHeight / scale;
        NSBitmapImageRep *rep = Shot(view, @"corner");
        NSArray<NSNumber *> *red = Average(rep, NSMakeRect(28, 22, cw, ch), scale), *above = Average(rep, NSMakeRect(28, 0, cw, 21), scale);
        Check(red[0].doubleValue > 0.7 && red[1].doubleValue < 0.05 && red[2].doubleValue < 0.05 && above[0].doubleValue < 0.01,
              [NSString stringWithFormat:@"the first cell is red, whole and in its corner (%.2f %.2f %.2f)", red[0].doubleValue, red[1].doubleValue, red[2].doubleValue]);
        Mouse(view, NSEventTypeLeftMouseDown, NSMakePoint(28 + cw * 7.5, 22 + ch * 1.5), 2);
        Mouse(view, NSEventTypeLeftMouseUp, NSMakePoint(28 + cw * 7.5, 22 + ch * 1.5), 2);
        Check([[core text:@"selection"] isEqual:@"beta"], [@"a double click takes the word under it: " stringByAppendingString:[core text:@"selection"]]);
        Mouse(view, NSEventTypeLeftMouseDown, NSMakePoint(28 + cw * 0.2, 22 + ch * 1.5), 1);
        Mouse(view, NSEventTypeLeftMouseDragged, NSMakePoint(28 + cw * 4.9, 22 + ch * 1.5), 1);
        Mouse(view, NSEventTypeLeftMouseUp, NSMakePoint(28 + cw * 4.9, 22 + ch * 1.5), 1);
        Check([[core text:@"selection"] isEqual:@"alpha"], [@"a drag takes what it crosses: " stringByAppendingString:[core text:@"selection"]]);
        Type(view, @"printf '\\033[?25h'; echo curly\r");
        Until(^BOOL { return [text() hasSuffix:@"$ "] || [text() containsString:@"curly\n"]; });
        [core change:@"crt" to:@"true"];
        [core change:@"colour_mode" to:@"monochrome"];
        [core change:@"preset" to:@"green"];
        [core change:@"face" to:@"ibmVGA"];
        Wait(0.2);
        NSBitmapImageRep *green = Shot(view, @"green");
        NSArray<NSNumber *> *whole = Average(green, view.bounds, scale);
        // P1 green is 0.36, 1, 0.4: whatever is lit keeps those proportions.
        Check(whole[1].doubleValue > 0.001 && fabs(whole[0].doubleValue / whole[1].doubleValue - 0.36) < 0.12, @"another phosphor and face draw too, in one colour");
        Check([core is:@"running"] && [text() containsString:@"curly"], @"and the shell and its screen were left alone");

        // The folder in the title bar comes from the system: the shell is not asked to report it.
        Type(view, @"unset PROMPT_COMMAND precmd_functions; cd /usr/bin\r");
        Check(Until(^BOOL { return [app.window.subtitle isEqual:@"/usr/bin"]; }), [@"the title bar follows the shell's folder: " stringByAppendingString:app.window.subtitle]);

        // Quitting with a program in front.
        __block int asked = 0;
        BOOL (^question)(void) = app.question;
        app.question = ^{ asked++; return NO; };
        Wait(1.1);
        Check([app windowShouldClose:app.window] && asked == 0, @"at the prompt nothing is asked before closing");
        Type(view, @"sleep 60\r");
        Check(Until(^BOOL { return [core is:@"busy"]; }), @"a program in front is noticed");
        Check([app applicationShouldTerminate:NSApp] == NSTerminateCancel && ![app windowShouldClose:app.window] && asked == 2, @"quitting and closing ask first, and Cancel keeps both");
        [core insert:@"\x03"];
        Check(Until(^BOOL { return ![core is:@"busy"]; }), @"and nothing is asked once it has ended");
        app.question = question;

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
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        Check([view validRequestorForSendType:NSPasteboardTypeString returnType:nil] == view && ![view validRequestorForSendType:NSPasteboardTypeString returnType:NSPasteboardTypeString]
            && [view writeSelectionToPasteboard:board types:@[NSPasteboardTypeString]] && [[board stringForType:NSPasteboardTypeString] containsString:@"curly"],
            @"Services of other apps get the selected text and can't type");
        [core search:@"" options:0];
        [view mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:NSMakePoint(200, 40) modifierFlags:0 timestamp:DRMNow()
            windowNumber:app.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
        [view mouseUp:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:NSMakePoint(200, 40) modifierFlags:0 timestamp:DRMNow()
            windowNumber:app.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
        Check(![core can:@"copy"] && ![view validRequestorForSendType:NSPasteboardTypeString returnType:nil], @"a click ends the selection, and there is nothing to copy");
        NSMenu *edit = [NSApp.mainMenu itemWithTitle:@"Edit"].submenu;
        [edit performActionForItemAtIndex:[edit indexOfItemWithTitle:@"Find…"]];
        Wait(0.1);
        NSView *bar = view.superview.subviews.lastObject;
        Check(!bar.hidden && NSContainsRect(view.superview.bounds, bar.frame) && [app.window.firstResponder isKindOfClass:NSTextView.class],
              @"Find… opens a search field inside the window and puts the caret in it");
        NSString *crowded = Untidy(bar, bar);
        Check(!crowded, crowded ?: @"  with nothing cut short or overlapping");
        [core search:@"curly" options:0];
        Check([[core text:@"find"] containsString:@"of"], [@"Find counts its matches: " stringByAppendingString:[core text:@"find"]]);
        Check([[core text:@"selection"] isEqual:@"curly"], @"and selects the match, ready to copy");
        [app.window.firstResponder doCommandBySelector:@selector(cancelOperation:)];
        Check(bar.hidden && app.window.firstResponder == view, @"Escape closes it and gives the keyboard back");
        float size = 0, larger = 0;
        drum_font(core.app, &size);
        [core command:@"zoom_in"];
        drum_font(core.app, &larger);
        Check(larger == size + 1, @"the font zooms from the menu");
        BOOL menus = YES;
        for (NSString *name in @[@"Drum", @"File", @"Edit", @"View", @"Tube", @"Window", @"Help"]) menus = menus && [NSApp.mainMenu itemWithTitle:name];
        for (NSArray<NSString *> *each in @[@[@"Edit", @"Use Option as Meta Key", @"Clear to Start"], @[@"View", @"Scroll to Top", @"Scroll to Bottom", @"Page Up", @"Page Down"], @[@"Tube", @"Power Cycle", @"Reset Terminal", @"Retry Shell"], @[@"Help", @"Drum Help"]]) {
            NSMenu *menu = [NSApp.mainMenu itemWithTitle:each[0]].submenu;
            for (NSString *title in [each subarrayWithRange:NSMakeRange(1, each.count - 1)]) menus = menus && [menu itemWithTitle:title].keyEquivalent.length;
        }
        Check(menus, @"every menu is there, with its shortcuts");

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
            NSString *untidy = Untidy(page, page);
            Check(!untidy, untidy ?: @"  with nothing cut short or overlapping");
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

        // Forty megabytes. Standing still for a second is a bug.
        Type(view, @"clear; for i in $(seq 40); do head -c 1000000 /dev/zero | tr '\\0' x | fold -w 90; echo; echo part $i.; done; echo all of ''it\r");
        __block double start = DRMNow(), moved = start, longest = 0;
        __block NSString *seen = nil;
        BOOL (^finished)(void) = ^BOOL {
            NSString *all = text(), *end = [all substringFromIndex:MAX(all.length, 2000u) - 2000];
            double now = DRMNow();
            if (![end isEqual:seen]) {
                longest = MAX(longest, now - moved);
                moved = now;
                seen = end;
            }
            return [end containsString:@"all of it"];
        };
        for (int i = 0; i < 5 && !Until(finished); i++) {}
        Check(finished() && longest < 1, [NSString stringWithFormat:@"heavy output comes without a pause (%.1f s, at most %.2f s without news)", DRMNow() - start, longest]);

        Type(view, @"exit 3\r");
        Check(Until(^BOOL { return [text() containsString:@"[shell exited (exit 3)] restarting"]; }), @"an exit is announced");
        Check(Until(^BOOL { return [core is:@"running"]; }), @"and a new shell follows");
        Type(view, @"echo now in $PWD.\r");
        Check(Until(^BOOL { return [text() containsString:@"now in /usr/bin."]; }), @"in the folder where the last one was");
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
