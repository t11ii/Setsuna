#import "window.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSMenuItem *Add(NSMenu *menu, NSString *title, SEL action, NSString *key, NSEventModifierFlags flags) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key];
    item.keyEquivalentModifierMask = flags;
    [menu addItem:item];
    return item;
}

static NSMenu *Submenu(NSMenu *parent, NSString *title) {
    NSMenuItem *item = [parent addItemWithTitle:title action:nil keyEquivalent:@""];
    NSMenu *menu = [[NSMenu alloc] initWithTitle:title];
    item.submenu = menu;
    return menu;
}

@interface SumiApp ()
@property(nonatomic) NSMutableArray<SumiWindow *> *controllers;
@property(nonatomic) NSArray<NSURL *> *arguments;
@property(nonatomic) BOOL quitting;
@end

@implementation SumiApp

- (instancetype)init {
    if ((self = [super init])) _controllers = [NSMutableArray array];
    return self;
}

- (void)installMenus {
    NSMenu *bar = [[NSMenu alloc] initWithTitle:@""];
    NSApp.mainMenu = bar;
    NSUInteger cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift;
    NSMenu *app = Submenu(bar, @"Setsuna");
    Add(app, @"About Setsuna", @selector(orderFrontStandardAboutPanel:), @"", 0);
    [app addItem:NSMenuItem.separatorItem];
    Add(app, @"Restore Previous Tabs at Startup", @selector(toggleRestore:), @"", 0).target = self;
    [app addItem:NSMenuItem.separatorItem];
    Add(app, @"Hide Setsuna", @selector(hide:), @"h", cmd);
    Add(app, @"Hide Others", @selector(hideOtherApplications:), @"h", cmd|NSEventModifierFlagOption);
    [app addItem:NSMenuItem.separatorItem];
    Add(app, @"Quit Setsuna", @selector(terminate:), @"q", cmd);
    NSMenu *file = Submenu(bar, @"File");
    Add(file, @"Open PDF…", @selector(openFiles:), @"o", cmd).target = self;
    Add(file, @"Close Tab", @selector(performClose:), @"w", cmd);
    [file addItem:NSMenuItem.separatorItem];
    Add(file, @"Save Annotations As…", @selector(saveMarks:), @"s", cmd|shift);
    Add(file, @"Sign PDF…", @selector(signPDF:), @"s", cmd);
    NSMenu *edit = Submenu(bar, @"Edit");
    Add(edit, @"Undo Annotation", @selector(undoMark:), @"z", cmd);
    [edit addItem:NSMenuItem.separatorItem];
    Add(edit, @"Cut", @selector(cut:), @"x", cmd);
    Add(edit, @"Copy", @selector(copy:), @"c", cmd);
    Add(edit, @"Paste", @selector(paste:), @"v", cmd);
    Add(edit, @"Select All", @selector(selectAll:), @"a", cmd);
    [edit addItem:NSMenuItem.separatorItem];
    Add(edit, @"Find…", @selector(showFind:), @"f", cmd);
    Add(edit, @"Find Next", @selector(findNext:), @"g", cmd);
    Add(edit, @"Find Previous", @selector(findPrevious:), @"g", cmd|shift);
    NSMenu *view = Submenu(bar, @"View");
    Add(view, @"Zoom In", @selector(zoomIn:), @"=", cmd);
    Add(view, @"Zoom Out", @selector(zoomOut:), @"-", cmd);
    Add(view, @"Fit Width", @selector(fit:), @"0", cmd);
    [view addItem:NSMenuItem.separatorItem];
    Add(view, @"Previous Page", @selector(previousPage:), @"[", cmd);
    Add(view, @"Next Page", @selector(nextPage:), @"]", cmd);
    Add(view, @"Go to Page…", @selector(goToPage:), @"j", cmd);
    NSMenu *tools = Submenu(bar, @"Tools");
    Add(tools, @"Highlight Selection", @selector(highlight:), @"h", cmd|shift);
    Add(tools, @"Underline Selection", @selector(underline:), @"u", cmd|shift);
    NSMenu *colors = Submenu(tools, @"Annotation Color");
    NSArray *palette = @[NSColor.systemYellowColor, NSColor.systemRedColor, NSColor.systemGreenColor, NSColor.systemBlueColor];
    NSArray *names = @[@"Yellow", @"Red", @"Green", @"Blue"];
    for (NSInteger index = 0; index < 4; ++index) {
        NSMenuItem *item = Add(colors, names[index], @selector(chooseColor:), @"", 0);
        item.tag = index;
        NSColor *color = palette[index];
        item.image = [NSImage imageWithSize:NSMakeSize(14,14) flipped:NO drawingHandler:^BOOL(NSRect rect) {
            [color setFill]; [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(rect,2,2)] fill]; return YES;
        }];
    }
    NSMenu *appearance = Submenu(tools, @"Signature Appearance");
    Add(appearance, @"Choose Signature Image…", @selector(pickSignatureImage:), @"", 0);
    Add(appearance, @"Use Certificate Name", @selector(resetSignatureImage:), @"", 0);
    Add(appearance, @"Choose Watermark PNG…", @selector(pickWatermark:), @"", 0);
    Add(appearance, @"Use Standard Watermark", @selector(resetWatermark:), @"", 0);
    NSMenu *window = Submenu(bar, @"Window");
    Add(window, @"Minimize", @selector(performMiniaturize:), @"m", cmd);
    Add(window, @"Select Next Tab", @selector(selectNextTab:), @"\t", NSEventModifierFlagControl);
    Add(window, @"Select Previous Tab", @selector(selectPreviousTab:), @"\t", NSEventModifierFlagControl|shift);
    NSApp.windowsMenu = window;
    NSMenu *help = Submenu(bar, @"Help");
    Add(help, @"Keyboard Shortcuts", @selector(shortcuts:), @"?", 0).target = self;
}

- (SumiWindow *)front {
    NSWindowController *active = NSApp.keyWindow.windowController ?: NSApp.mainWindow.windowController;
    return [active isKindOfClass:SumiWindow.class] ? (SumiWindow *)active : self.controllers.lastObject;
}

- (void)welcome {
    SumiWindow *blank = [[SumiWindow alloc] initWithHost:self];
    [self.controllers addObject:blank];
    [blank showWindow:nil];
}

- (void)presentURL:(NSURL *)url page:(uint32_t)page {
    if (!url.isFileURL) return;
    url = url.URLByStandardizingPath;
    for (SumiWindow *item in self.controllers) {
        if ([item.URL isEqual:url]) { [item.window makeKeyAndOrderFront:nil]; return; }
    }
    SumiWindow *front = self.front;
    SumiWindow *item = front && !front.URL ? front : [[SumiWindow alloc] initWithHost:self];
    if (item != front) {
        [self.controllers addObject:item];
        if (front) [front.window addTabbedWindow:item.window ordered:NSWindowAbove];
    }
    [item loadURL:url page:page];
    [item showWindow:nil];
    [NSDocumentController.sharedDocumentController noteNewRecentDocumentURL:url];
}

- (void)openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *url in urls) [self presentURL:url page:0];
}

- (void)openFiles:(id)sender {
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.allowedContentTypes = @[UTTypePDF]; panel.allowsMultipleSelection = YES;
    [panel beginWithCompletionHandler:^(NSModalResponse response) {
        if (response == NSModalResponseOK) [self openURLs:panel.URLs];
    }];
}

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    [self openURLs:urls];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    [self openURLs:self.arguments];
    self.arguments = nil;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (!self.controllers.count && [defaults boolForKey:@"RestoreTabs"]) {
        for (NSDictionary *entry in [defaults arrayForKey:@"Tabs"]) {
            NSString *path = entry[@"path"];
            if ([path isKindOfClass:NSString.class] && [NSFileManager.defaultManager fileExistsAtPath:path]) {
                [self presentURL:[NSURL fileURLWithPath:path] page:[entry[@"page"] unsignedIntValue]];
            }
        }
        NSString *active = [defaults stringForKey:@"ActiveTab"];
        for (SumiWindow *item in self.controllers)
            if ([active isEqualToString:item.URL.path]) [item.window makeKeyAndOrderFront:nil];
    }
    if (!self.controllers.count) [self welcome];
    [NSApp activate];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)application hasVisibleWindows:(BOOL)visible {
    if (!visible) self.controllers.count ? [self.front showWindow:nil] : [self welcome];
    return YES;
}

- (void)closed:(SumiWindow *)controller { [self.controllers removeObject:controller]; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender {
    for (SumiWindow *item in self.controllers.copy) {
        if (![item canDiscard]) return NSTerminateCancel;
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([defaults boolForKey:@"RestoreTabs"]) {
        NSMutableArray *saved = [NSMutableArray array];
        for (SumiWindow *item in self.controllers)
            if (item.URL && item.canvas.pageCount) [saved addObject:@{@"path":item.URL.path, @"page":@(item.canvas.currentPage)}];
        [defaults setObject:saved forKey:@"Tabs"];
        [defaults setObject:self.front.URL.path forKey:@"ActiveTab"];
    }
    return NSTerminateNow;
}

- (void)toggleRestore:(id)sender {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    BOOL enabled = ![defaults boolForKey:@"RestoreTabs"];
    [defaults setBool:enabled forKey:@"RestoreTabs"];
    if (!enabled) { [defaults removeObjectForKey:@"Tabs"]; [defaults removeObjectForKey:@"ActiveTab"]; }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(toggleRestore:)) item.state = [NSUserDefaults.standardUserDefaults boolForKey:@"RestoreTabs"];
    return YES;
}

- (void)shortcuts:(id)sender {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Keyboard shortcuts";
    alert.informativeText = @"⌘O    Open PDF\n⌘W    Close tab\n⌃Tab    Next tab\n⌘F    Find\n⌘G / ⇧⌘G    Next / previous match\n⌘J    Go to page\n⌘[ / ⌘]    Previous / next page\n⌘+ / ⌘−    Zoom\n⌘0    Fit width\n⌘C    Copy selected text\n⇧⌘H / ⇧⌘U    Highlight / underline\n⌘Z    Undo annotation\n⇧⌘S    Save annotations\n⌘S    Sign PDF\nEsc    Close search or cancel placement";
    [alert runModal];
}
@end

int sumi_mac_run(int count, const char *const *paths) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        NSWindow.allowsAutomaticWindowTabbing = NO;
        NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"RestoreTabs":@YES}];
        SumiApp *delegate = [SumiApp new];
        NSMutableArray *urls = [NSMutableArray array];
        for (int i = 0; i < count; ++i)
            [urls addObject:[NSURL fileURLWithFileSystemRepresentation:paths[i] isDirectory:NO relativeToURL:nil]];
        delegate.arguments = urls;
        NSApp.delegate = delegate;
        [delegate installMenus];
        [NSApp run];
        // NSApplication's delegate property is weak.
        (void)delegate.controllers;
    }
    return 0;
}
