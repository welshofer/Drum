#import "FindBar.h"

@interface DRMFindBar () <NSSearchFieldDelegate>
@end

@implementation DRMFindBar {
    DRMCore *_core;
    NSSearchField *_field;
    NSTextField *_status;
    NSArray<NSButton *> *_options;
}

- (instancetype)initWithCore:(DRMCore *)core {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _core = core;
    self.material = NSVisualEffectMaterialHUDWindow;
    self.state = NSVisualEffectStateActive;
    self.wantsLayer = YES;
    self.layer.cornerRadius = 10;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _field = [NSSearchField new];
    _field.placeholderString = @"Find";
    _field.delegate = self;
    _field.target = self;
    _field.action = @selector(search:);
    [_field.widthAnchor constraintEqualToConstant:200].active = YES;
    _status = [NSTextField labelWithString:@""];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
    [_status.widthAnchor constraintGreaterThanOrEqualToConstant:70].active = YES;
    _options = @[
        [self option:@"Aa" help:@"Match case"], [self option:@".*" help:@"Regular expression"], [self option:@"W" help:@"Whole words"],
    ];
    NSStackView *row = [NSStackView stackViewWithViews:[[@[_field] arrayByAddingObjectsFromArray:_options] arrayByAddingObjectsFromArray:@[
        _status, [self button:@"chevron.up" help:@"Previous match" action:@selector(previous:)],
        [self button:@"chevron.down" help:@"Next match" action:@selector(next:)],
        [self button:@"xmark" help:@"Close" action:@selector(close:)],
    ]]];
    row.spacing = 6;
    row.edgeInsets = NSEdgeInsetsMake(6, 8, 6, 8);
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [row.topAnchor constraintEqualToAnchor:self.topAnchor], [row.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
    ]];
    return self;
}

- (NSButton *)option:(NSString *)title help:(NSString *)help {
    NSButton *b = [NSButton buttonWithTitle:title target:self action:@selector(search:)];
    [b setButtonType:NSButtonTypePushOnPushOff];
    b.bezelStyle = NSBezelStyleAccessoryBarAction;
    b.toolTip = b.accessibilityLabel = help;
    return b;
}

- (NSButton *)button:(NSString *)symbol help:(NSString *)help action:(SEL)action {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:help];
    NSButton *b = [NSButton buttonWithImage:image target:self action:action];
    b.bezelStyle = NSBezelStyleAccessoryBarAction;
    b.toolTip = help;
    return b;
}

- (void)open {
    BOOL fresh = self.hidden;
    self.hidden = NO;
    [_core set:@"find" on:YES];
    // Start with the selection when it is on one line; a longer one is left alone.
    NSString *seed = [_core text:@"find_seed"];
    if (seed.length && ![seed isEqual:_field.stringValue]) {
        _field.stringValue = seed;
        [self search:nil];
    } else if (fresh && !seed.length && ![_core can:@"copy"]) {
        [self search:nil];
    } else {
        [_core command:@"find_count"];
        [self refresh];
    }
    [self.window makeFirstResponder:_field];
}

- (void)search:(nullable id)sender {
    uint32_t options = 0;
    for (NSUInteger i = 0; i < _options.count; i++) if (_options[i].state == NSControlStateValueOn) options |= 1u << i;
    [_core search:_field.stringValue options:options];
    [self refresh];
}

- (void)refresh {
    _status.stringValue = [_core text:@"find"];
    if (_moved) _moved([_core is:@"find_low"]);
}

- (void)next:(nullable id)sender {
    [_core command:@"find_next"];
    [self refresh];
}

- (void)previous:(nullable id)sender {
    [_core command:@"find_previous"];
    [self refresh];
}

- (void)close:(nullable id)sender {
    self.hidden = YES;
    [_core set:@"find" on:NO];
    if (_closed) _closed();
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)text doCommandBySelector:(SEL)selector {
    // Return looks further back, like the up arrow; Shift-Return looks ahead.
    if (selector == @selector(insertNewline:)) {
        if (NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) [self next:nil]; else [self previous:nil];
        return YES;
    }
    if (selector == @selector(cancelOperation:)) {
        [self close:nil];
        return YES;
    }
    return NO;
}
@end
