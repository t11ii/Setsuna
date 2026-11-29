#import "window.h"
#import "credentials.h"
#import "document.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSString *const signatureKey = @"SignatureImagePath";
static NSString *const watermarkKey = @"WatermarkPath";
static NSString *const pfxKey = @"RecentCertificatePath";
static NSString *const keychainKey = @"RecentKeychainCertificate";
static NSString *const placementHint = @"Drag a box on the PDF for your signature. Esc cancels.";

static NSError *ReadError(char *raw) {
    NSString *message = raw ? [NSString stringWithUTF8String:raw] : @"The operation could not be completed.";
    sumi_mac_free_string(raw);
    return [NSError errorWithDomain:@"Setsuna.PDF" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}

static void ShowError(NSWindow *window, NSError *error) {
    if (error) [[NSAlert alertWithError:error] beginSheetModalForWindow:window completionHandler:nil];
}

@interface DropView : NSView
@property(nonatomic,weak) SumiApp *host;
@end
@implementation DropView
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return [sender.draggingPasteboard canReadObjectForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}] ? NSDragOperationCopy : NSDragOperationNone;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *urls = [sender.draggingPasteboard readObjectsForClasses:@[NSURL.class]
        options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    [self.host openURLs:urls]; return urls.count > 0;
}
@end

@interface SumiWindow ()
@property(nonatomic, readwrite) SumiCanvas *canvas;
@property(nonatomic, readwrite) NSURL *URL;
@property(nonatomic, readwrite) BOOL busy;
@property(nonatomic) NSView *body;
@property(nonatomic) NSStackView *findBar;
@property(nonatomic) NSSearchField *search;
@property(nonatomic) NSTextField *status;
@property(nonatomic) NSButton *welcome;
@property(nonatomic) NSString *hint;
@property(nonatomic) SumiIdentity *identity;
@end

@implementation SumiWindow

- (instancetype)initWithHost:(SumiApp *)host {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,920,760)
        styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskResizable|NSWindowStyleMaskMiniaturizable
        backing:NSBackingStoreBuffered defer:NO];
    if (!(self = [super initWithWindow:window])) return nil;
    _host = host;
    window.delegate = self;
    window.title = @"Setsuna";
    window.subtitle = [@"v" stringByAppendingString:@SUMI_VERSION];
    window.tabbingIdentifier = @"Setsuna.Documents"; window.tabbingMode = NSWindowTabbingModePreferred;
    window.releasedWhenClosed = NO;
    window.minSize = NSMakeSize(420, 300);
    window.toolbarStyle = NSWindowToolbarStyleUnifiedCompact;
    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:@"Setsuna.DocumentToolbar"];
    toolbar.delegate = self; toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    toolbar.sizeMode = NSToolbarSizeModeSmall;
    window.toolbar = toolbar;
    DropView *root = [[DropView alloc] initWithFrame:window.contentView.bounds];
    root.host = host;
    [root registerForDraggedTypes:@[NSPasteboardTypeFileURL]];
    window.contentView = root;
    _body = [NSView new];
    _search = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    _search.placeholderString = @"Find in PDF"; _search.delegate = self;
    _search.sendsSearchStringImmediately = YES;
    [_search.widthAnchor constraintGreaterThanOrEqualToConstant:160].active = YES;
    NSButton *back = [NSButton buttonWithTitle:@"Previous" target:self action:@selector(findPrevious:)];
    NSButton *next = [NSButton buttonWithTitle:@"Next" target:self action:@selector(findNext:)];
    NSButton *done = [NSButton buttonWithTitle:@"Done" target:self action:@selector(hideFind:)];
    _findBar = [NSStackView stackViewWithViews:@[_search,back,next,done]];
    _findBar.edgeInsets = NSEdgeInsetsMake(3,10,3,10); _findBar.hidden = YES;
    _status = [NSTextField labelWithString:@""];
    _status.font = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    _status.textColor = NSColor.secondaryLabelColor;
    _status.lineBreakMode = NSLineBreakByTruncatingTail;
    _status.accessibilityIdentifier = @"DocumentStatus";
    NSStackView *stack = [NSStackView stackViewWithViews:@[_findBar,_body,_status]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical; stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 2; stack.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:root.topAnchor], [stack.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-3],
        [stack.leadingAnchor constraintEqualToAnchor:root.leadingAnchor], [stack.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [_body.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [_status.trailingAnchor constraintLessThanOrEqualToAnchor:stack.trailingAnchor constant:-5]
    ]];
    _welcome = [NSButton buttonWithTitle:@"Open PDF…" target:host action:@selector(openFiles:)];
    _welcome.translatesAutoresizingMaskIntoConstraints = NO;
    [_body addSubview:_welcome];
    [NSLayoutConstraint activateConstraints:@[[_welcome.centerXAnchor constraintEqualToAnchor:_body.centerXAnchor],
        [_welcome.centerYAnchor constraintEqualToAnchor:_body.centerYAnchor]]];
    [window center];
    return self;
}

- (void)loadURL:(NSURL *)url page:(uint32_t)page {
    self.URL = url; self.window.title = url.lastPathComponent; self.window.representedURL = url;
    self.hint = @"Opening…"; [self.welcome removeFromSuperview];
    __weak typeof(self) weak = self;
    SumiCanvas *canvas = [[SumiCanvas alloc] initWithFrame:self.body.bounds URL:url ready:^(NSError *error) {
        SumiWindow *owner = weak;
        if (!owner) return;
        owner.hint = error ? error.localizedDescription : nil;
        if (!error && page) [owner.canvas goToPage:MIN(page, owner.canvas.pageCount-1)];
        [owner updateStatus];
        if (error) ShowError(owner.window,error);
    }];
    self.canvas = canvas;
    canvas.autoresizingMask = NSViewWidthSizable|NSViewHeightSizable;
    canvas.stateDidChange = ^{ [weak updateStatus]; };
    [self.body addSubview:canvas];
    [self.window makeFirstResponder:canvas.documentView];
    [self updateStatus];
}

- (void)updateStatus {
    if ([self.hint isEqualToString:placementHint] && !self.canvas.isPlacing) self.hint = nil;
    self.window.documentEdited = self.canvas.hasUnsavedMarks;
    NSString *position = self.canvas.pageCount ? [NSString stringWithFormat:@"  %u / %u    %.0f%%",
        self.canvas.currentPage + 1, self.canvas.pageCount, self.canvas.zoomScale * 100] : @"";
    self.status.stringValue = self.hint.length ? [NSString stringWithFormat:@"%@    %@", position, self.hint] : position;
    [self.window.toolbar validateVisibleItems];
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)toolbar {
    return @[@"open",NSToolbarFlexibleSpaceItemIdentifier,@"prev",@"next",@"less",@"fit",@"more",
             @"find",@"mark",@"sign",@"save"];
}
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)toolbar { return [self toolbarDefaultItemIdentifiers:toolbar]; }
- (NSToolbarItem *)toolbar:(NSToolbar *)toolbar itemForItemIdentifier:(NSString *)key willBeInsertedIntoToolbar:(BOOL)insert {
    NSDictionary *entries = @{
        @"open":@[@"folder",@"Open PDF…",@"openFiles:"], @"prev":@[@"chevron.left",@"Previous Page",@"previousPage:"],
        @"next":@[@"chevron.right",@"Next Page",@"nextPage:"], @"less":@[@"minus.magnifyingglass",@"Zoom Out",@"zoomOut:"],
        @"fit":@[@"arrow.left.and.right",@"Fit Width",@"fit:"], @"more":@[@"plus.magnifyingglass",@"Zoom In",@"zoomIn:"],
        @"find":@[@"magnifyingglass",@"Find…",@"showFind:"], @"mark":@[@"highlighter",@"Highlight Selection",@"highlight:"],
        @"sign":@[@"signature",@"Sign PDF…",@"signPDF:"], @"save":@[@"square.and.arrow.down",@"Save Annotations As…",@"saveMarks:"]
    };
    NSArray *entry = entries[key]; if (!entry) return nil;
    NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:key];
    item.label = entry[1]; item.toolTip = entry[1];
    item.image = [[NSImage imageWithSystemSymbolName:entry[0] accessibilityDescription:entry[1]]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightRegular]];
    item.target = [key isEqualToString:@"open"] ? (id)self.host : self; item.action = NSSelectorFromString(entry[2]);
    return item;
}

- (BOOL)enabled:(SEL)action {
    if (action == @selector(highlight:) || action == @selector(underline:)) return !self.busy && self.canvas.selectedText.length;
    if (action == @selector(saveMarks:)) return !self.busy && (self.canvas.hasMarks || self.canvas.hasUnsavedMarks);
    if (action == @selector(undoMark:)) return !self.busy && self.canvas.hasMarks;
    if (action == @selector(previousPage:)) return self.canvas.currentPage > 0;
    if (action == @selector(nextPage:)) return self.canvas.currentPage + 1 < self.canvas.pageCount;
    return self.canvas.pageCount && !self.busy;
}
- (BOOL)validateToolbarItem:(NSToolbarItem *)item { return [self enabled:item.action]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(chooseColor:)) {
        item.state = item.tag == [NSUserDefaults.standardUserDefaults integerForKey:@"AnnotationColor"];
        return YES;
    }
    return [self enabled:item.action];
}
- (void)zoomIn:(id)sender { [self.canvas zoomBy:1.25]; }
- (void)zoomOut:(id)sender { [self.canvas zoomBy:0.8]; }
- (void)fit:(id)sender { [self.canvas fitWidth]; }
- (void)previousPage:(id)sender { if (self.canvas.currentPage) [self.canvas goToPage:self.canvas.currentPage-1]; }
- (void)nextPage:(id)sender { if (self.canvas.currentPage+1 < self.canvas.pageCount) [self.canvas goToPage:self.canvas.currentPage+1]; }
- (void)goToPage:(id)sender {
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Go to page";
    alert.informativeText = [NSString stringWithFormat:@"Page 1 to %u", self.canvas.pageCount];
    NSTextField *input = [[NSTextField alloc] initWithFrame:NSMakeRect(0,0,180,24)];
    input.integerValue = self.canvas.currentPage+1; alert.accessoryView = input;
    [alert addButtonWithTitle:@"Go"]; [alert addButtonWithTitle:@"Cancel"]; alert.window.initialFirstResponder = input;
    if ([alert runModal] == NSAlertFirstButtonReturn && input.integerValue >= 1 && input.integerValue <= self.canvas.pageCount)
        [self.canvas goToPage:(uint32_t)input.integerValue-1];
}
- (void)showFind:(id)sender { self.findBar.hidden = NO; [self.window makeFirstResponder:self.search]; [self.search selectText:nil]; }
- (void)hideFind:(id)sender {
    self.findBar.hidden = YES; self.hint = nil;
    [self.canvas findText:@"" backwards:NO completion:^(BOOL found) { (void)found; }];
    [self.window makeFirstResponder:self.canvas.documentView]; [self updateStatus];
}
- (void)searchBackwards:(BOOL)backwards {
    NSString *query = self.search.stringValue;
    if (!query.length) {
        [self.canvas findText:@"" backwards:NO completion:^(BOOL found) { (void)found; }]; self.hint = nil; [self updateStatus]; return;
    }
    self.hint = @"Searching…"; [self updateStatus];
    [self.canvas findText:query backwards:backwards completion:^(BOOL found) {
        if (self.findBar.hidden || ![query isEqualToString:self.search.stringValue]) return;
        self.hint = found ? nil : @"No matches"; [self updateStatus];
    }];
}
- (void)findNext:(id)sender { if (self.findBar.hidden) [self showFind:sender]; [self searchBackwards:NO]; }
- (void)findPrevious:(id)sender { if (self.findBar.hidden) [self showFind:sender]; [self searchBackwards:YES]; }
- (void)controlTextDidChange:(NSNotification *)note { if (note.object == self.search) [self searchBackwards:NO]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)textView doCommandBySelector:(SEL)command {
    if (command == @selector(cancelOperation:)) { [self hideFind:nil]; return YES; }
    if (command == @selector(insertNewline:)) { [self searchBackwards:(NSApp.currentEvent.modifierFlags & NSEventModifierFlagShift) != 0]; return YES; }
    return NO;
}
- (void)cancelOperation:(id)sender { [self.canvas cancelPlacement]; [self hideFind:sender]; }
- (void)chooseColor:(NSMenuItem *)item { [NSUserDefaults.standardUserDefaults setInteger:item.tag forKey:@"AnnotationColor"]; }
- (void)highlight:(id)sender {
    NSWindow *window = self.window;
    [self.canvas addHighlight:[NSUserDefaults.standardUserDefaults integerForKey:@"AnnotationColor"] completion:^(NSError *e){ ShowError(window,e); }];
}
- (void)underline:(id)sender {
    NSWindow *window = self.window;
    [self.canvas addUnderline:[NSUserDefaults.standardUserDefaults integerForKey:@"AnnotationColor"] completion:^(NSError *e){ ShowError(window,e); }];
}
- (void)undoMark:(id)sender { [self.canvas undoMark]; }

- (void)destination:(NSString *)suffix completion:(void (^)(NSURL *))done {
    NSSavePanel *panel = NSSavePanel.savePanel; panel.allowedContentTypes = @[UTTypePDF];
    panel.directoryURL = self.URL.URLByDeletingLastPathComponent;
    NSString *stem = self.URL.lastPathComponent.stringByDeletingPathExtension;
    panel.nameFieldStringValue = [NSString stringWithFormat:@"%@-%@.pdf",stem,suffix];
    panel.message = @"Choose a new filename for the PDF copy.";
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) done(panel.URL);
    }];
}
- (void)saveMarks:(id)sender {
    [self destination:@"annotated" completion:^(NSURL *url) {
        self.busy = YES; self.hint = @"Saving…"; [self updateStatus];
        [self.canvas saveHighlightsToURL:url completion:^(NSError *error) {
            self.busy = NO; self.hint = error ? nil : [@"Saved " stringByAppendingString:url.lastPathComponent];
            [self updateStatus]; ShowError(self.window,error);
        }];
    }];
}
- (void)chooseImageForKey:(NSString *)key types:(NSArray<UTType *> *)types {
    NSOpenPanel *panel = NSOpenPanel.openPanel; panel.allowedContentTypes = types;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response){
        if (response == NSModalResponseOK) [NSUserDefaults.standardUserDefaults setObject:panel.URL.path forKey:key];
    }];
}
- (void)pickSignatureImage:(id)sender { [self chooseImageForKey:signatureKey types:@[UTTypePNG,UTTypeJPEG]]; }
- (void)pickWatermark:(id)sender { [self chooseImageForKey:watermarkKey types:@[UTTypePNG]]; }
- (void)resetSignatureImage:(id)sender { [NSUserDefaults.standardUserDefaults removeObjectForKey:signatureKey]; }
- (void)resetWatermark:(id)sender { [NSUserDefaults.standardUserDefaults removeObjectForKey:watermarkKey]; }

- (SumiIdentity *)selectIdentity {
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Signing certificate";
    NSString *recent = [NSUserDefaults.standardUserDefaults stringForKey:pfxKey];
    NSDictionary *lastKeychain = [NSUserDefaults.standardUserDefaults dictionaryForKey:keychainKey];
    BOOL hasPFX = recent && [NSFileManager.defaultManager fileExistsAtPath:recent];
    NSPopUpButton *picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,360,26) pullsDown:NO];
    if (self.identity) { [picker addItemWithTitle:self.identity.name]; picker.lastItem.tag = 0; }
    if (lastKeychain[@"name"] && lastKeychain[@"fingerprint"]) {
        [picker addItemWithTitle:[NSString stringWithFormat:@"%@  ·  Keychain", lastKeychain[@"name"]]];
        picker.lastItem.tag = 4;
    }
    if (hasPFX) { [picker addItemWithTitle:recent.lastPathComponent]; picker.lastItem.tag = 3; }
    [picker addItemWithTitle:@"Choose from Keychain…"]; picker.lastItem.tag = 1;
    [picker addItemWithTitle:@"Open PFX / PKCS#12 file…"]; picker.lastItem.tag = 2;
    alert.accessoryView = picker; [alert addButtonWithTitle:@"Continue"]; [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return nil;
    if (picker.selectedTag == 0) return self.identity;
    NSError *error = nil; SumiIdentity *chosen = nil;
    if (picker.selectedTag == 1 || picker.selectedTag == 4) {
        if (picker.selectedTag == 4) {
            NSArray<SumiIdentity *> *items = [SumiIdentity keychainIdentities:&error];
            for (SumiIdentity *item in items) {
                if ([lastKeychain[@"fingerprint"] isEqual:item.fingerprint]) { chosen = item; break; }
            }
        }
        if (!chosen && !error) chosen = SumiChooseKeychain(&error);
        if (chosen) [NSUserDefaults.standardUserDefaults setObject:@{@"name": chosen.name, @"fingerprint": chosen.fingerprint} forKey:keychainKey];
    }
    else {
        NSURL *url = nil;
        if (picker.selectedTag == 3) url = [NSURL fileURLWithPath:recent];
        else {
            NSOpenPanel *panel = NSOpenPanel.openPanel;
            panel.allowedContentTypes = @[[UTType typeWithFilenameExtension:@"pfx"],[UTType typeWithFilenameExtension:@"p12"]];
            if ([panel runModal] != NSModalResponseOK) return nil;
            url = panel.URL;
        }
        chosen = SumiOpenPFX(url,&error);
        if (chosen) {
            [NSUserDefaults.standardUserDefaults setObject:url.path forKey:pfxKey];
            [NSUserDefaults.standardUserDefaults removeObjectForKey:keychainKey];
        }
    }
    if (chosen) self.identity = chosen;
    ShowError(self.window,error);
    return chosen;
}

- (void)signPage:(uint32_t)page rect:(NSRect)rect field:(NSString *)field {
    self.hint = nil; [self updateStatus];
    SumiIdentity *identity = [self selectIdentity]; if (!identity) return;
    [self destination:@"signed" completion:^(NSURL *url) {
        NSString *watermark = [NSUserDefaults.standardUserDefaults stringForKey:watermarkKey];
        NSString *image = [NSUserDefaults.standardUserDefaults stringForKey:signatureKey];
        self.busy = YES; self.hint = @"Signing…"; [self updateStatus];
        __block NSError *failure = nil;
        [self.canvas withDocument:^(SumiDoc *doc) {
            char *error = NULL;
            if (!sumi_mac_sign(doc,page,NSMinX(rect),NSMinY(rect),NSMaxX(rect),NSMaxY(rect),field.UTF8String,
                identity.name.UTF8String,watermark.fileSystemRepresentation,image.fileSystemRepresentation,
                sumi_identity_sign,(__bridge void *)identity,url.fileSystemRepresentation,&error)) failure = ReadError(error);
        } completion:^{
            self.busy = NO; self.hint = nil; [self updateStatus];
            if (failure) ShowError(self.window,failure); else [self.host presentURL:url page:page];
        }];
    }];
}
- (void)chooseTarget:(NSDictionary *)info {
    NSArray *fields = info[@"fields"]; BOOL canDraw = [info[@"allowsNewField"] boolValue];
    if (!fields.count && !canDraw) {
        NSAlert *alert = [NSAlert new]; alert.messageText = @"This PDF has no writable signature field.";
        [alert beginSheetModalForWindow:self.window completionHandler:nil]; return;
    }
    if (fields.count) {
        NSAlert *alert = [NSAlert new]; alert.messageText = @"Choose a signature field";
        NSPopUpButton *picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,350,26) pullsDown:NO];
        for (NSDictionary *f in fields) {
            NSString *title = [NSString stringWithFormat:@"Page %@  ·  %@",f[@"page"],f[@"name"]];
            NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
            item.representedObject = f;
            item.toolTip = f[@"tooltip"] ?: f[@"id"];
            [picker.menu addItem:item];
        }
        if (canDraw) [picker addItemWithTitle:@"Draw signature box"];
        alert.accessoryView = picker; [alert addButtonWithTitle:@"Continue"]; [alert addButtonWithTitle:@"Cancel"];
        if ([alert runModal] != NSAlertFirstButtonReturn) return;
        NSDictionary *f = picker.selectedItem.representedObject;
        if (f) {
            uint32_t page = [f[@"page"] unsignedIntValue]-1;
            [self.canvas goToPage:page]; [self signPage:page rect:NSZeroRect field:f[@"id"]]; return;
        }
    }
    self.hint = placementHint;
    [self.window makeFirstResponder:self.canvas.documentView];
    __weak typeof(self) weak = self;
    [self.canvas chooseSignatureArea:^(uint32_t page, NSRect rect) { [weak signPage:page rect:rect field:nil]; }];
    [self updateStatus];
}
- (void)signPDF:(id)sender {
    if (self.busy || !self.canvas.pageCount) return;
    self.busy = YES; self.hint = @"Checking signature fields…"; [self updateStatus];
    __block NSDictionary *info = nil; __block NSError *failure = nil;
    [self.canvas withDocument:^(SumiDoc *doc) {
        char *rawError = NULL; char *json = sumi_mac_inspect(doc,&rawError);
        if (!json) { failure = ReadError(rawError); return; }
        info = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:json length:strlen(json)] options:0 error:&failure];
        sumi_mac_free_string(json);
    } completion:^{
        self.busy = NO; self.hint = nil; [self updateStatus];
        if (info) [self chooseTarget:info]; else ShowError(self.window,failure);
    }];
}
- (BOOL)canDiscard {
    if (self.busy) { NSBeep(); return NO; }
    if (!self.canvas.hasUnsavedMarks) return YES;
    [self.window makeKeyAndOrderFront:nil];
    NSAlert *alert = [NSAlert new]; alert.messageText = @"Discard unsaved annotations?";
    alert.informativeText = self.URL.lastPathComponent;
    [alert addButtonWithTitle:@"Keep Open"]; [alert addButtonWithTitle:@"Discard"];
    return [alert runModal] == NSAlertSecondButtonReturn;
}
- (BOOL)windowShouldClose:(NSWindow *)sender { return [self canDiscard]; }
- (void)windowWillClose:(NSNotification *)notification { [self.host closed:self]; }
@end
