#import "Form.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface DRMFlipped : NSView
@end
@implementation DRMFlipped
- (BOOL)isFlipped { return YES; }
@end

@interface DRMForm () <NSTextFieldDelegate>
@end

@implementation DRMForm {
    DRMCore *_core;
    NSString *_tab, *_shape;
    NSStackView *_page;
    /// Every control by its id, and the text beside sliders by the same id.
    NSMutableDictionary<NSString *, NSControl *> *_controls;
    NSMutableDictionary<NSString *, NSTextField *> *_labels;
    /// What to ask before a button acts, by its id.
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *_questions;
    NSUInteger _notes;
}

- (instancetype)initWithCore:(DRMCore *)core tab:(NSString *)tab {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _core = core;
    _tab = tab;
    return self;
}

- (void)loadView {
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 500, 660)];
    scroll.hasVerticalScroller = YES;
    scroll.drawsBackground = NO;
    DRMFlipped *document = [DRMFlipped new];
    document.translatesAutoresizingMaskIntoConstraints = NO;
    _page = [NSStackView new];
    _page.orientation = NSUserInterfaceLayoutOrientationVertical;
    _page.alignment = NSLayoutAttributeLeading;
    _page.spacing = 6;
    _page.edgeInsets = NSEdgeInsetsMake(16, 20, 20, 20);
    _page.translatesAutoresizingMaskIntoConstraints = NO;
    [document addSubview:_page];
    scroll.documentView = document;
    [NSLayoutConstraint activateConstraints:@[
        [document.leadingAnchor constraintEqualToAnchor:scroll.contentView.leadingAnchor],
        [document.trailingAnchor constraintEqualToAnchor:scroll.contentView.trailingAnchor],
        [document.topAnchor constraintEqualToAnchor:scroll.contentView.topAnchor],
        [_page.leadingAnchor constraintEqualToAnchor:document.leadingAnchor], [_page.trailingAnchor constraintEqualToAnchor:document.trailingAnchor],
        [_page.topAnchor constraintEqualToAnchor:document.topAnchor], [_page.bottomAnchor constraintEqualToAnchor:document.bottomAnchor],
    ]];
    self.view = scroll;
    self.preferredContentSize = NSMakeSize(500, 660);
}

- (void)viewWillAppear {
    [super viewWillAppear];
    [self refresh];
}

- (void)viewWillDisappear {
    [super viewWillDisappear];
    [_core set:@"preview" on:NO];
}

/// Rebuild only when the rows themselves differ, so a slider being dragged is never replaced.
- (void)refresh {
    if (!self.viewLoaded) return;
    NSArray<NSDictionary *> *sections = [_core json:[@"form:" stringByAppendingString:_tab]];
    NSMutableString *shape = [NSMutableString new];
    for (NSDictionary *section in sections) {
        [shape appendFormat:@"[%@|%@", section[@"header"], section[@"footer"]];
        for (NSDictionary *row in section[@"rows"]) {
            [shape appendFormat:@";%@ %@", row[@"kind"], row[@"id"]];
            for (NSDictionary *option in row[@"options"]) [shape appendFormat:@",%@ %@", option[@"id"], option[@"title"]];
        }
    }
    if (![shape isEqual:_shape]) {
        _shape = shape;
        [self build:sections];
    }
    _notes = 0;
    for (NSDictionary *section in sections) for (NSDictionary *row in section[@"rows"]) [self fill:row];
}

- (void)build:(NSArray<NSDictionary *> *)sections {
    for (NSView *old in _page.arrangedSubviews.copy) [old removeFromSuperview];
    _controls = [NSMutableDictionary new];
    _labels = [NSMutableDictionary new];
    _questions = [NSMutableDictionary new];
    _notes = 0;
    for (NSDictionary *section in sections) {
        if ([section[@"header"] length]) {
            NSTextField *header = [NSTextField labelWithString:section[@"header"]];
            header.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
            [_page addArrangedSubview:header];
        }
        NSStackView *rows = [NSStackView new];
        rows.orientation = NSUserInterfaceLayoutOrientationVertical;
        rows.alignment = NSLayoutAttributeLeading;
        rows.spacing = 9;
        rows.edgeInsets = NSEdgeInsetsMake(10, 12, 10, 12);
        rows.translatesAutoresizingMaskIntoConstraints = NO;
        for (NSDictionary *row in section[@"rows"]) {
            NSView *view = [self row:row];
            [rows addArrangedSubview:view];
            [view.widthAnchor constraintEqualToAnchor:rows.widthAnchor constant:-24].active = YES;
        }
        NSBox *box = [NSBox new];
        box.boxType = NSBoxCustom;
        box.cornerRadius = 10;
        box.borderColor = NSColor.separatorColor;
        box.fillColor = NSColor.quaternarySystemFillColor;
        box.contentViewMargins = NSZeroSize;
        box.contentView = rows;
        [_page addArrangedSubview:box];
        [NSLayoutConstraint activateConstraints:@[
            [rows.leadingAnchor constraintEqualToAnchor:box.leadingAnchor], [rows.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
            [rows.topAnchor constraintEqualToAnchor:box.topAnchor], [rows.bottomAnchor constraintEqualToAnchor:box.bottomAnchor],
            [box.widthAnchor constraintEqualToAnchor:_page.widthAnchor constant:-40],
        ]];
        if (section[@"footer"]) {
            NSTextField *footer = [NSTextField wrappingLabelWithString:section[@"footer"]];
            footer.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
            footer.textColor = NSColor.secondaryLabelColor;
            [_page addArrangedSubview:footer];
            [footer.widthAnchor constraintEqualToAnchor:_page.widthAnchor constant:-40].active = YES;
        }
        [_page setCustomSpacing:16 afterView:_page.arrangedSubviews.lastObject];
    }
}

- (NSStackView *)line:(NSArray<NSView *> *)views {
    NSStackView *line = [NSStackView stackViewWithViews:views];
    line.spacing = 8;
    line.distribution = NSStackViewDistributionFill;
    return line;
}

- (NSView *)gap {
    NSView *gap = [NSView new];
    [gap setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return gap;
}

- (id)keep:(NSControl *)control as:(NSString *)name {
    control.identifier = name;
    control.target = self;
    _controls[name] = control;
    return control;
}

- (NSSlider *)slider:(NSString *)name title:(NSString *)title from:(double)lo to:(double)hi {
    NSSlider *slider = [self keep:[NSSlider sliderWithValue:lo minValue:lo maxValue:hi target:nil action:@selector(slid:)] as:name];
    slider.continuous = YES;
    slider.accessibilityLabel = title;
    return slider;
}

- (NSTextField *)figure:(NSString *)name width:(CGFloat)width {
    NSTextField *label = [NSTextField labelWithString:@""];
    label.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
    label.textColor = NSColor.secondaryLabelColor;
    label.alignment = NSTextAlignmentRight;
    [label.widthAnchor constraintEqualToConstant:width].active = YES;
    _labels[name] = label;
    return label;
}

- (NSView *)row:(NSDictionary *)row {
    NSString *kind = row[@"kind"], *name = row[@"id"], *title = row[@"title"];
    if ([kind isEqual:@"note"]) {
        NSTextField *note = [NSTextField wrappingLabelWithString:title];
        note.textColor = NSColor.secondaryLabelColor;
        _labels[[NSString stringWithFormat:@"note.%lu", _notes++]] = note;
        return note;
    }
    if ([kind isEqual:@"toggle"]) {
        NSButton *box = [self keep:[NSButton checkboxWithTitle:title target:nil action:@selector(toggled:)] as:name];
        box.toolTip = row[@"help"];
        return [self line:@[box, [self gap]]];
    }
    if ([kind isEqual:@"buttons"]) {
        NSMutableArray *views = [NSMutableArray new];
        for (NSDictionary *b in row[@"buttons"]) [views addObject:[self keep:[NSButton buttonWithTitle:b[@"title"] target:nil action:@selector(pressed:)] as:b[@"id"]]];
        [views addObject:[self gap]];
        return [self line:views];
    }
    NSTextField *label = [NSTextField labelWithString:title];
    if ([kind isEqual:@"slider"]) {
        [label.widthAnchor constraintEqualToConstant:112].active = YES;
        NSSlider *slider = [self slider:name title:title from:[row[@"lo"] doubleValue] to:[row[@"hi"] doubleValue]];
        return [self line:@[label, slider, [self figure:name width:72]]];
    }
    if ([kind isEqual:@"choice"]) {
        NSPopUpButton *menu = [self keep:[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO] as:name];
        menu.action = @selector(chosen:);
        menu.accessibilityLabel = title;
        NSString *group = @"";
        for (NSDictionary *option in row[@"options"]) {
            if (![option[@"group"] isEqual:group]) {
                group = option[@"group"];
                [menu.menu addItem:[NSMenuItem sectionHeaderWithTitle:group]];
            }
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:option[@"title"] action:nil keyEquivalent:@""];
            item.representedObject = option[@"id"];
            [menu.menu addItem:item];
        }
        return [self line:@[label, [self gap], menu]];
    }
    if ([kind isEqual:@"colour"]) {
        NSColorWell *well = [self keep:[NSColorWell colorWellWithStyle:NSColorWellStyleDefault] as:name];
        well.action = @selector(coloured:);
        well.supportsAlpha = NO;
        well.accessibilityLabel = title;
        return [self line:@[label, [self gap], well]];
    }
    if ([kind isEqual:@"text"]) {
        NSTextField *field = [self keep:[NSTextField textFieldWithString:@""] as:name];
        field.placeholderString = title;
        field.accessibilityLabel = title;
        field.delegate = self;
        return field;
    }
    // A sound: switch and preview above, volume below.
    NSButton *box = [self keep:[NSButton checkboxWithTitle:title target:nil action:@selector(toggled:)] as:[name stringByAppendingString:@".on"]];
    NSTextField *playing = [NSTextField labelWithString:@"Playing"];
    playing.textColor = NSColor.secondaryLabelColor;
    playing.accessibilityElement = NO;
    _labels[[name stringByAppendingString:@".playing"]] = playing;
    NSString *preview = [name stringByAppendingString:@".preview"], *volume = [name stringByAppendingString:@".volume"];
    NSButton *play = [self keep:[NSButton buttonWithTitle:@"" target:nil action:@selector(pressed:)] as:preview];
    play.imagePosition = NSImageOnly;
    NSSlider *slider = [self slider:volume title:[title stringByAppendingString:@" volume"] from:0 to:1];
    NSStackView *both = [NSStackView stackViewWithViews:@[
        [self line:@[box, [self gap], playing, play]], [self line:@[[NSTextField labelWithString:@"Volume"], slider, [self figure:volume width:44]]],
    ]];
    both.orientation = NSUserInterfaceLayoutOrientationVertical;
    both.alignment = NSLayoutAttributeLeading;
    for (NSView *line in both.arrangedSubviews) [line.widthAnchor constraintEqualToAnchor:both.widthAnchor].active = YES;
    return both;
}

- (void)fill:(NSDictionary *)row {
    NSString *kind = row[@"kind"], *name = row[@"id"];
    BOOL enabled = [row[@"enabled"] boolValue];
    if ([kind isEqual:@"note"]) {
        _labels[[NSString stringWithFormat:@"note.%lu", _notes++]].stringValue = row[@"title"];
        return;
    }
    if ([kind isEqual:@"buttons"]) {
        for (NSDictionary *b in row[@"buttons"]) {
            _controls[b[@"id"]].enabled = [b[@"enabled"] boolValue];
            _controls[b[@"id"]].toolTip = b[@"help"];
            _questions[b[@"id"]] = b[@"ask"];
        }
        return;
    }
    if ([kind isEqual:@"sound"]) {
        BOOL playing = [row[@"playing"] boolValue];
        ((NSButton *)_controls[[name stringByAppendingString:@".on"]]).state = [row[@"on"] boolValue];
        _controls[[name stringByAppendingString:@".volume"]].doubleValue = [row[@"value"] doubleValue];
        _labels[[name stringByAppendingString:@".volume"]].stringValue = row[@"shown"];
        _labels[[name stringByAppendingString:@".playing"]].hidden = !playing;
        NSButton *play = (NSButton *)_controls[[name stringByAppendingString:@".preview"]];
        play.image = [NSImage imageWithSystemSymbolName:playing ? @"stop.fill" : @"speaker.wave.2" accessibilityDescription:row[@"help"]];
        play.enabled = [row[@"audible"] boolValue];
        play.toolTip = play.accessibilityLabel = row[@"help"];
        play.accessibilityValue = playing ? @"Playing" : @"Stopped";
        return;
    }
    NSControl *control = _controls[name];
    control.enabled = enabled;
    if ([kind isEqual:@"toggle"]) ((NSButton *)control).state = [row[@"on"] boolValue];
    if ([kind isEqual:@"slider"]) {
        control.doubleValue = [row[@"value"] doubleValue];
        _labels[name].stringValue = row[@"shown"];
    }
    if ([kind isEqual:@"choice"]) {
        NSPopUpButton *menu = (NSPopUpButton *)control;
        NSInteger index = [menu indexOfItemWithRepresentedObject:row[@"value"]];
        if (index >= 0) [menu selectItemAtIndex:index];
    }
    if ([kind isEqual:@"colour"]) {
        NSColorWell *well = (NSColorWell *)control;
        if (!well.active) {
            well.color = [NSColor colorWithSRGBRed:[row[@"red"] doubleValue] green:[row[@"green"] doubleValue] blue:[row[@"blue"] doubleValue] alpha:1];
        }
    }
    if ([kind isEqual:@"text"] && ![control.stringValue isEqual:row[@"value"]]) control.stringValue = row[@"value"];
}

// What the user did.

- (void)change:(NSString *)name to:(NSString *)value {
    [_core change:name to:value];
    [self refresh];
}

- (void)toggled:(NSButton *)box { [self change:box.identifier to:box.state ? @"true" : @"false"]; }
- (void)slid:(NSSlider *)slider { [self change:slider.identifier to:@(slider.doubleValue).stringValue]; }
- (void)chosen:(NSPopUpButton *)menu { [self change:menu.identifier to:menu.selectedItem.representedObject]; }
- (void)controlTextDidChange:(NSNotification *)note { [self change:@"profile_name" to:[note.object stringValue]]; }

- (void)coloured:(NSColorWell *)well {
    NSColor *c = [well.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (c) [self change:well.identifier to:[NSString stringWithFormat:@"%f,%f,%f", c.redComponent, c.greenComponent, c.blueComponent]];
}

- (void)pressed:(NSButton *)button {
    NSString *name = button.identifier;
    if ([name isEqual:@"save_profile"]) {
        [self report:[_core addProfile:nil]];
    } else if ([name isEqual:@"import_profile"]) {
        [self import];
    } else if ([name isEqual:@"export_profile"]) {
        [self export];
    } else if (_questions[name]) {
        [self ask:_questions[name] before:name];
    } else {
        [self change:name to:@""];
    }
}

- (void)ask:(NSDictionary<NSString *, NSString *> *)question before:(NSString *)name {
    NSAlert *alert = [NSAlert new];
    alert.messageText = question[@"title"];
    alert.informativeText = question[@"detail"];
    [alert addButtonWithTitle:question[@"yes"]].hasDestructiveAction = YES;
    [alert addButtonWithTitle:@"Cancel"];
    [alert beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn) [self change:name to:question[@"value"]];
    }];
}

- (void)report:(nullable NSString *)trouble {
    [self refresh];
    if (!trouble) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Profile Could Not Be Saved or Opened";
    alert.informativeText = trouble;
    [alert beginSheetModalForWindow:self.view.window completionHandler:nil];
}

- (void)import {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.allowedContentTypes = @[UTTypeJSON];
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URL) return;
        [panel orderOut:nil];
        // One byte past the limit is enough for Blood to refuse it; a huge file is never read whole.
        NSError *error = nil;
        NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:panel.URL error:&error];
        NSData *data = [file readDataUpToLength:65537 error:&error];
        if (file && !data && !error) data = NSData.data;
        [self report:data ? [self->_core addProfile:data] : error.localizedDescription];
    }];
}

- (void)export {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.allowedContentTypes = @[UTTypeJSON];
    panel.nameFieldStringValue = [_core text:@"export_name"];
    NSData *file = [[_core text:@"export"] dataUsingEncoding:NSUTF8StringEncoding];
    [panel beginSheetModalForWindow:self.view.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URL) return;
        [panel orderOut:nil];
        NSError *error = nil;
        if (![file writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) [self report:error.localizedDescription];
    }];
}
@end
