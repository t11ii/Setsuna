// Linked only into the window smoke-test binary. The shipping executable uses
// the same AppKit entry point, document controller and drawing code.
#import "../../src/macos/window.h"
#include <stdio.h>

static CFAbsoluteTime started;
static void Check(BOOL condition, NSString *message) {
    if (condition) return;
    fprintf(stderr, "Window smoke failed: %s\n", message.UTF8String);
    exit(1);
}
static void Until(NSString *description, BOOL (^condition)(void), void (^next)(void)) {
    if (condition()) { next(); return; }
    Check(CFAbsoluteTimeGetCurrent() - started < 30, description);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_MSEC), dispatch_get_main_queue(),
                   ^{ Until(description, condition, next); });
}
static SumiWindow *WindowNamed(NSString *name) {
    for (NSWindow *window in NSApp.windows) {
        if ([window.title isEqualToString:name] && [window.windowController isKindOfClass:SumiWindow.class])
            return (SumiWindow *)window.windowController;
    }
    return nil;
}
static void CheckViewer(void) {
    Until(@"opening and painting the first page", ^BOOL {
        return WindowNamed(@"book.pdf").canvas.hasDisplayedPage;
    }, ^{
        SumiWindow *first = WindowNamed(@"book.pdf");
        SumiCanvas *canvas = first.canvas;
        Check(canvas.pageCount == 240 && canvas.currentPage == 0, @"240-page document opened at page 1");
        NSUInteger icons = 0;
        for (NSToolbarItem *item in first.window.toolbar.visibleItems) {
            if ([item.itemIdentifier isEqualToString:NSToolbarFlexibleSpaceItemIdentifier]) continue;
            Check(item.image != nil && item.toolTip.length && item.action != NULL, @"toolbar symbol, label and action");
            ++icons;
        }
        Check(icons >= 4, @"compact toolbar items visible");
        double firstMS = (CFAbsoluteTimeGetCurrent()-started)*1000;
        NSString *preview = NSProcessInfo.processInfo.environment[@"SETSUNA_WINDOW_PREVIEW"];
        if (preview.length) {
            NSView *frame = first.window.contentView.superview;
            NSBitmapImageRep *rep = [frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
            [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:rep];
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:preview atomically:YES];
        }
        [canvas goToPage:199];
        Check(canvas.currentPage == 199, @"page 200 scroll position");
        CGFloat previous = canvas.zoomScale;
        [canvas zoomBy:1.25]; Check(canvas.zoomScale > previous, @"zoom command");
        [canvas fitWidth];
        [canvas findText:@"page 240" backwards:NO completion:^(BOOL found){
            Check(found && canvas.currentPage == 239, @"search moved to page 240");
            NSURL *secondURL = [first.URL.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"second.pdf"];
            [(id<NSApplicationDelegate>)NSApp.delegate application:NSApp openURLs:@[secondURL]];
            Until(@"opening the second PDF in a visible tab", ^BOOL {
                return WindowNamed(@"second.pdf").canvas.hasDisplayedPage;
            }, ^{
                SumiWindow *second = WindowNamed(@"second.pdf");
                Check(second.canvas.pageCount == 3 && second.window.tabbedWindows.count == 2, @"two native PDF tabs");
                [second.window performClose:nil];
                Check(!WindowNamed(@"second.pdf") || !second.window.visible, @"close tab");
                Check(first.canvas.currentPage == 239, @"first tab kept its reading position");
                printf("AppKit painted a real 240-page PDF in %.0f ms from test process initialization. Verified zoom, search, Finder open, tab close and position.\n",firstMS);
                fflush(stdout); exit(0);
            });
        }];
    });
}
__attribute__((constructor)) static void InstallWindowProbe(void) {
    started = CFAbsoluteTimeGetCurrent();
    @autoreleasepool {
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification
            object:nil queue:nil usingBlock:^(NSNotification *notification) {
                dispatch_async(dispatch_get_main_queue(), ^{ CheckViewer(); });
            }];
    }
}
