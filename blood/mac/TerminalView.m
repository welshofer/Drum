#import "TerminalView.h"
#import <QuartzCore/QuartzCore.h>
#import "Renderer.h"

enum { KeyTaken = 1, KeyCompose = 2 };
enum { Down, Up, Drag, Move };
enum { Shift = 1, Control = 2, Option = 4, Command = 8, CapsLock = 16 };

static uint32_t Mods(NSEventModifierFlags f) {
    return (f & NSEventModifierFlagShift ? Shift : 0) | (f & NSEventModifierFlagControl ? Control : 0)
        | (f & NSEventModifierFlagOption ? Option : 0) | (f & NSEventModifierFlagCommand ? Command : 0)
        | (f & NSEventModifierFlagCapsLock ? CapsLock : 0);
}

@implementation DRMTerminalView {
    DRMCore *_core;
    DRMRenderer *_renderer;
    CAMetalLayer *_metal;
    CADisplayLink *_link;
    NSTimer *_timer;
    NSString *_marked;
    NSRange _markedSelection;
    NSString *_accessText;
    uint64_t _accessRevision;
    NSArray *_observers;
    id _monitor;
    BOOL _crowded;
}

- (nullable instancetype)initWithCore:(DRMCore *)core error:(NSError **)error {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 1280, 400)])) return nil;
    _core = core;
    _renderer = [[DRMRenderer alloc] initWithCore:core error:error];
    if (!_renderer) return nil;
    _marked = @"";
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawDuringViewResize;
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, NSPasteboardTypeString]];
    drum_double_click(core.app, NSEvent.doubleClickInterval);
    return self;
}

- (CALayer *)makeBackingLayer {
    _metal = [CAMetalLayer new];
    _metal.allowsNextDrawableTimeout = YES;
    _metal.contentsGravity = kCAGravityTopLeft;
    [_renderer attach:_metal];
    return _metal;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

// Size, scale and time.

- (double)scale { return self.window.backingScaleFactor ?: 2; }

- (void)refont {
    float size = 0;
    uint32_t face = drum_font(_core.app, &size);
    _renderer.glyphs = [[DRMGlyphs alloc] initWithFace:face size:size scale:self.scale];
    [self arrange];
}

- (void)arrange {
    DRMGlyphs *g = _renderer.glyphs;
    if (!g) return;
    double scale = self.scale;
    _metal.contentsScale = scale;
    _metal.drawableSize = CGSizeMake(MAX(1, round(self.bounds.size.width * scale)), MAX(1, round(self.bounds.size.height * scale)));
    drum_arrange(_core.app, (float)self.bounds.size.width, (float)self.bounds.size.height, (float)scale,
                 g.cellWidth, g.cellHeight, g.baseline, g.underline, g.thickness);
    [_core settle];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_link invalidate];
    _link = nil;
    for (id o in _observers) [NSNotificationCenter.defaultCenter removeObserver:o];
    if (_monitor) [NSEvent removeMonitor:_monitor];
    _monitor = nil;
    NSWindow *window = self.window;
    if (!window) return;
    _link = [self displayLinkWithTarget:self selector:@selector(frame:)];
    _link.preferredFrameRateRange = CAFrameRateRangeMake(30, 60, 60);
    _link.paused = YES;
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    __weak DRMTerminalView *view = self;
    void (^key)(NSNotification *) = ^(NSNotification *note) { [view focusChanged]; };
    void (^seen)(NSNotification *) = ^(NSNotification *note) { [view seenChanged]; };
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    _observers = @[
        [center addObserverForName:NSWindowDidBecomeKeyNotification object:window queue:nil usingBlock:key],
        [center addObserverForName:NSWindowDidResignKeyNotification object:window queue:nil usingBlock:key],
        [center addObserverForName:NSWindowDidChangeOcclusionStateNotification object:window queue:nil usingBlock:seen],
    ];
    // Command can be let go in the find bar or in Settings, where this view doesn't hear of it.
    _monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged handler:^NSEvent *(NSEvent *event) {
        if (!(event.modifierFlags & NSEventModifierFlagCommand)) [view leaveLink];
        return event;
    }];
    [self refont];
    [self seenChanged];
}

- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    if (self.window) [self refont];
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [self arrange];
    if (self.inLiveResize) [self drawNow];
}

- (void)viewWillStartLiveResize {
    [super viewWillStartLiveResize];
    _renderer.resizing = YES;
    [_core set:@"resizing" on:YES];
}

- (void)viewDidEndLiveResize {
    [super viewDidEndLiveResize];
    _renderer.resizing = NO;
    [_core set:@"resizing" on:NO];
}

- (void)updateLayer { [self drawNow]; }

- (void)seenChanged {
    [_core set:@"visible" on:(self.window.occlusionState & NSWindowOcclusionStateVisible) != 0];
}

- (void)focusChanged {
    [_core set:@"focus" on:self.window.isKeyWindow && self.window.firstResponder == self];
}

- (BOOL)becomeFirstResponder {
    BOOL yes = [super becomeFirstResponder];
    [_core set:@"focus" on:yes && self.window.isKeyWindow];
    return yes;
}

- (BOOL)resignFirstResponder {
    BOOL yes = [super resignFirstResponder];
    if (yes) [_core set:@"focus" on:NO];
    return yes;
}

- (void)frame:(CADisplayLink *)link {
    // After a hiccup every frame would wait for the display until the next one was due, and that
    // leaves the main thread no time for the shell. One frame less, and nothing waits any more.
    if (_crowded) {
        _crowded = NO;
        return;
    }
    double now = DRMNow();
    drum_tick(_core.app, now);
    if (drum_next(_core.app, now) == 0) _crowded = [_renderer drawAt:now];
    [_core settle];
}

- (void)drawNow {
    if (_core.app && _renderer.glyphs) [_renderer drawAt:DRMNow()];
}

- (void)wake {
    [_timer invalidate];
    _timer = nil;
    if (!_core.app) return;
    double wait = drum_next(_core.app, DRMNow());
    _link.paused = wait != 0;
    if (wait <= 0) return;
    __weak DRMTerminalView *view = self;
    _timer = [NSTimer timerWithTimeInterval:wait repeats:NO block:^(NSTimer *timer) { [view due]; }];
    _timer.tolerance = MIN(wait * 0.05, 0.05);
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)due {
    if (!_core.app) return;
    double now = DRMNow();
    drum_tick(_core.app, now);
    // Usually the cursor blinking: one frame, which isn't worth waking the display link for.
    if (drum_next(_core.app, now) == 0 && _link.paused) [self drawNow];
    [_core settle];
}

- (nullable NSBitmapImageRep *)snapshot { return [_renderer snapshotOf:_metal.drawableSize at:DRMNow()]; }

// Keyboard.

- (uint32_t)send:(NSEvent *)event action:(uint32_t)action {
    NSData *text = [event.characters dataUsingEncoding:NSUTF8StringEncoding];
    NSData *shifted = [[event charactersByApplyingModifiers:event.modifierFlags & NSEventModifierFlagShift] dataUsingEncoding:NSUTF8StringEncoding];
    NSData *base = [[event charactersByApplyingModifiers:0] dataUsingEncoding:NSUTF8StringEncoding];
    // Many layouts have [ and ] on Option, and macOS has no control character for them there.
    const NSEventModifierFlags both = NSEventModifierFlagControl | NSEventModifierFlagOption;
    NSData *plain = (event.modifierFlags & both) == both
        ? [[event charactersByApplyingModifiers:event.modifierFlags & ~NSEventModifierFlagControl] dataUsingEncoding:NSUTF8StringEncoding] : nil;
    return drum_key(_core.app, DRMNow(), event.keyCode, Mods(event.modifierFlags), action, text.bytes, text.length,
                    shifted.bytes, shifted.length, base.bytes, base.length,
                    plain.bytes, plain.length);
}

- (void)keyDown:(NSEvent *)event {
    if (!(event.modifierFlags & NSEventModifierFlagCommand)) [NSCursor setHiddenUntilMouseMoves:YES];
    uint32_t route = [self send:event action:event.isARepeat ? 1 : 0];
    if (route == KeyCompose) [self interpretKeyEvents:@[event]];
    [_core settle];
}

/// ⌃⏎ opens the menu, as everywhere on the Mac, unless a program asked to know the keys
/// themselves. A Korean syllable that isn't finished would be lost there, so it still opens then.
- (void)contextMenuKeyDown:(NSEvent *)event {
    const NSEventModifierFlags held = NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift;
    if (event.keyCode == 36 && (event.modifierFlags & held) == NSEventModifierFlagControl && !_marked.length && [_core is:@"kitty"]) {
        [self keyDown:event];
    } else {
        [super contextMenuKeyDown:event];
    }
}

- (void)keyUp:(NSEvent *)event {
    [self send:event action:2];
    [_core settle];
}

- (void)flagsChanged:(NSEvent *)event {
    drum_modifier(_core.app, DRMNow(), event.keyCode, Mods(event.modifierFlags));
    [self pointAt];
    [_core settle];
}

/// Keys an input method passes over were already sent, or mean nothing to a shell.
- (void)doCommandBySelector:(SEL)selector {}

- (void)insertText:(id)string replacementRange:(NSRange)range {
    _marked = @"";
    [_core insert:[string isKindOfClass:NSAttributedString.class] ? [string string] : string];
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selected replacementRange:(NSRange)range {
    _marked = [string isKindOfClass:NSAttributedString.class] ? [string string] : string;
    _markedSelection = selected;
    // The caret inside the text, in whole characters rather than UTF-16 units.
    NSString *before = [_marked substringToIndex:MIN(selected.location, _marked.length)];
    NSUInteger caret = [before lengthOfBytesUsingEncoding:NSUTF32LittleEndianStringEncoding] / 4;
    NSData *text = [_marked dataUsingEncoding:NSUTF8StringEncoding];
    drum_compose(_core.app, text.bytes, text.length, caret);
    [_core settle];
}

- (void)unmarkText {
    _marked = @"";
    drum_compose(_core.app, (const uint8_t *)"", 0, 0);
    [_core settle];
}

- (BOOL)hasMarkedText { return _marked.length > 0; }
- (NSRange)markedRange { return _marked.length ? NSMakeRange(0, _marked.length) : NSMakeRange(NSNotFound, 0); }
- (NSRange)selectedRange { return _marked.length ? _markedSelection : NSMakeRange(0, 0); }
- (NSArray<NSAttributedStringKey> *)validAttributesForMarkedText { return @[]; }
- (NSUInteger)characterIndexForPoint:(NSPoint)point { return NSNotFound; }

- (nullable NSAttributedString *)attributedSubstringForProposedRange:(NSRange)range actualRange:(nullable NSRangePointer)actual {
    NSRange have = NSIntersectionRange(range, NSMakeRange(0, _marked.length));
    if (!have.length) return nil;
    if (actual) *actual = have;
    return [[NSAttributedString alloc] initWithString:[_marked substringWithRange:have]];
}

- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(nullable NSRangePointer)actual {
    float at[4];
    drum_caret(_core.app, DRMNow(), at, 4);
    NSRect inWindow = [self convertRect:NSMakeRect(at[0], at[1], at[2], at[3]) toView:nil];
    return [self.window convertRectToScreen:inWindow];
}

// Mouse.

- (BOOL)point:(NSEvent *)event motion:(uint32_t)motion button:(uint32_t)button {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSUInteger clicks = motion == Move ? 0 : (NSUInteger)MAX(1, event.clickCount);
    BOOL menu = drum_pointer(_core.app, DRMNow(), motion, button, clicks, Mods(event.modifierFlags), (float)p.x, (float)p.y);
    [self pointAt];
    [_core settle];
    return menu;
}

/// The pointer went elsewhere, or Command was let go.
- (void)leaveLink {
    if ([_core is:@"link"]) [_core set:@"command" on:NO];
}
- (void)mouseExited:(NSEvent *)event { [self leaveLink]; }

- (void)pointAt { [([_core is:@"link"] ? NSCursor.pointingHandCursor : NSCursor.IBeamCursor) set]; }

- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    [self point:event motion:Down button:0];
}
- (void)mouseUp:(NSEvent *)event { [self point:event motion:Up button:0]; }
- (void)mouseDragged:(NSEvent *)event { [self point:event motion:Drag button:0]; }
- (void)mouseMoved:(NSEvent *)event { [self point:event motion:Move button:0]; }
- (void)cursorUpdate:(NSEvent *)event { [self pointAt]; }
- (void)rightMouseDown:(NSEvent *)event {
    if ([self point:event motion:Down button:2]) [NSMenu popUpContextMenu:self.contextMenu withEvent:event forView:self];
}
/// AppKit asks this for a click with Control. A program that reads the mouse gets that click.
- (nullable NSMenu *)menuForEvent:(NSEvent *)event {
    return event.type == NSEventTypeLeftMouseDown && [_core is:@"program_mouse"] ? nil : self.contextMenu;
}
- (void)rightMouseUp:(NSEvent *)event { [self point:event motion:Up button:2]; }
- (void)rightMouseDragged:(NSEvent *)event { [self point:event motion:Drag button:2]; }
/// AppKit counts the middle button as 2 and right as 1.
- (void)otherMouseDown:(NSEvent *)event { [self point:event motion:Down button:event.buttonNumber == 2 ? 1 : (uint32_t)event.buttonNumber]; }
- (void)otherMouseUp:(NSEvent *)event { [self point:event motion:Up button:event.buttonNumber == 2 ? 1 : (uint32_t)event.buttonNumber]; }
- (void)otherMouseDragged:(NSEvent *)event { [self point:event motion:Drag button:event.buttonNumber == 2 ? 1 : (uint32_t)event.buttonNumber]; }

- (void)scrollWheel:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    drum_wheel(_core.app, DRMNow(), (float)event.scrollingDeltaY, event.hasPreciseScrollingDeltas, Mods(event.modifierFlags), (float)p.x, (float)p.y);
    [_core settle];
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *area in self.trackingAreas) [self removeTrackingArea:area];
    NSTrackingAreaOptions options = NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingCursorUpdate | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect;
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:options owner:self userInfo:nil]];
}

- (NSMenu *)contextMenu {
    NSMenu *menu = [NSMenu new];
    [menu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@""];
    [menu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@""];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@""];
    return menu;
}

// Dropping files types their paths.

- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender { return sender.draggingSourceOperationMask & NSDragOperationCopy; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)sender { return [self draggingEntered:sender]; }

- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSPasteboard *board = sender.draggingPasteboard;
    NSArray<NSURL *> *files = [board readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
    if (files.count) {
        if (![_core drop:files]) return NO;
    } else {
        NSString *text = [board stringForType:NSPasteboardTypeString];
        if (!text) return NO;
        [_core paste:text];
    }
    [self.window makeFirstResponder:self];
    return YES;
}

// The Edit menu.

- (void)copy:(nullable id)sender {
    NSString *text = [_core text:@"selection"];
    if (!text.length) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text forType:NSPasteboardTypeString];
}

- (void)paste:(nullable id)sender {
    if (_marked.length) {
        [self.inputContext discardMarkedText];
        [self unmarkText];
    }
    // Without text there may be a picture, which programs fetch themselves once they hear of a paste.
    [_core paste:[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] ?: @""];
}

- (void)selectAll:(nullable id)sender {
    [_core command:@"select_all"];
    [self announce];
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(copy:)) return [_core can:@"copy"];
    if (item.action == @selector(paste:)) return NSPasteboard.generalPasteboard.pasteboardItems.count > 0;
    return YES;
}

// Services of other apps can use the selected text. None of them gets to type here.

- (nullable id)validRequestorForSendType:(nullable NSPasteboardType)send returnType:(nullable NSPasteboardType)back {
    if ([send isEqual:NSPasteboardTypeString] && !back.length) return [_core can:@"copy"] ? self : nil;
    return [super validRequestorForSendType:send returnType:back];
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board types:(NSArray<NSPasteboardType> *)types {
    NSString *text = [types containsObject:NSPasteboardTypeString] ? [_core text:@"selection"] : @"";
    if (!text.length) return NO;
    [board clearContents];
    return [board setString:text forType:NSPasteboardTypeString];
}

// VoiceOver sees one read-only text area holding the whole session. The picture is decoration.

typedef struct { uint64_t length, selected, selectedLength, visible, visibleLength, caretLine, lines, revision; } Access;

- (Access)access {
    Access a = {0};
    drum_access(_core.app, (uint64_t *)&a, sizeof a / sizeof(uint64_t));
    return a;
}

/// One question from VoiceOver leads to many more, so the text is fetched once for each change.
- (NSString *)accessText {
    Access a = self.access;
    if (!_accessText || a.revision != _accessRevision) {
        _accessText = [_core text:@"access"];
        _accessRevision = a.revision;
    }
    return _accessText;
}

- (void)announce {
    NSAccessibilityPostNotification(self, NSAccessibilityValueChangedNotification);
    NSAccessibilityPostNotification(self, NSAccessibilitySelectedTextChangedNotification);
}

- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityTextAreaRole; }
- (NSString *)accessibilityLabel { return @"Terminal"; }
- (id)accessibilityValue { return self.accessText; }
- (NSInteger)accessibilityNumberOfCharacters { return (NSInteger)self.access.length; }
- (NSRange)accessibilitySelectedTextRange { Access a = self.access; return NSMakeRange(a.selected, a.selectedLength); }
- (NSArray<NSValue *> *)accessibilitySelectedTextRanges { return @[[NSValue valueWithRange:self.accessibilitySelectedTextRange]]; }
- (NSString *)accessibilitySelectedText { return [self accessibilityStringForRange:self.accessibilitySelectedTextRange]; }
- (NSRange)accessibilityVisibleCharacterRange { Access a = self.access; return NSMakeRange(a.visible, a.visibleLength); }
- (NSInteger)accessibilityInsertionPointLineNumber { return (NSInteger)self.access.caretLine; }

- (nullable NSString *)accessibilityStringForRange:(NSRange)range {
    NSString *text = self.accessText;
    if (range.location > text.length || range.length > text.length - range.location) return nil;
    return [text substringWithRange:range];
}

- (nullable NSAttributedString *)accessibilityAttributedStringForRange:(NSRange)range {
    NSString *text = [self accessibilityStringForRange:range];
    return text ? [[NSAttributedString alloc] initWithString:text] : nil;
}

- (NSRange)accessibilityRangeForLine:(NSInteger)line {
    uint64_t range[2];
    if (line < 0 || !drum_access_line(_core.app, (uint64_t)line, range, 2)) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(range[0], range[1]);
}

- (NSInteger)accessibilityLineForIndex:(NSInteger)index {
    if (index < 0 || (uint64_t)index > self.access.length) return NSNotFound;
    return (NSInteger)drum_access_line_at(_core.app, (uint64_t)index);
}

- (NSRange)accessibilityRangeForIndex:(NSInteger)index {
    NSString *text = self.accessText;
    if (index < 0 || (NSUInteger)index >= text.length) return NSMakeRange((NSUInteger)index == text.length ? text.length : NSNotFound, 0);
    return [text rangeOfComposedCharacterSequenceAtIndex:(NSUInteger)index];
}

- (BOOL)isAccessibilityFocused { return self.window.firstResponder == self; }
- (void)setAccessibilityFocused:(BOOL)focused { if (focused) [self.window makeFirstResponder:self]; }

- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector {
    if (selector == @selector(setAccessibilityValue:) || selector == @selector(setAccessibilitySelectedText:)
        || selector == @selector(setAccessibilitySelectedTextRange:) || selector == @selector(setAccessibilitySelectedTextRanges:)) return NO;
    return [super isAccessibilitySelectorAllowed:selector];
}
@end
