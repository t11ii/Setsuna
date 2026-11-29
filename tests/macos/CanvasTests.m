// SPDX-License-Identifier: AGPL-3.0-only
// Build with canvas.m and AppKit. The instrumented reader gives us a large
// document and records which pages (and which thread) the real view requests.
#import "canvas.h"
#import "document.h"
#include <stdatomic.h>

enum { Pages = 1200 };
struct SumiDoc { unsigned markCount; bool wide; };
static atomic_uint measured, rendered, widths[Pages], wideWidths[Pages], firstDistant, staleSearches;
static atomic_size_t pixelBytes;
static atomic_bool usedMainThread;

static void recordThread(void) {
    if (NSThread.isMainThread) atomic_store(&usedMainThread, true);
}

SumiDoc *sumi_mac_open(const char *path, char **error) {
    recordThread();
    if (strstr(path, "broken")) {
        *error = strdup("Unreadable test PDF");
        return NULL;
    }
    SumiDoc *doc = calloc(1, sizeof(SumiDoc));
    doc->wide = strstr(path, "wide") != NULL;
    return doc;
}
void sumi_mac_close(SumiDoc *doc) { free(doc); }
uint32_t sumi_mac_pages(SumiDoc *doc) { return Pages; }
double sumi_mac_ratio(SumiDoc *doc, uint32_t page, char **error) {
    recordThread();
    atomic_fetch_add(&measured, 1);
    return doc->wide ? 12 : (page % 5 == 4 ? 2.0 : 0.8);
}
uint8_t *sumi_mac_render(SumiDoc *doc, uint32_t page, uint32_t requestedWidth,
                         uint32_t *w, uint32_t *h, char **error) {
    recordThread();
    if (page >= Pages) abort();
    atomic_fetch_add(&rendered, 1);
    atomic_store(&widths[page], requestedWidth);
    if (page >= 899 && page <= 901) {
        unsigned empty = 0;
        atomic_compare_exchange_strong(&firstDistant, &empty, page);
    }
    *w = doc->wide ? requestedWidth : 80;
    *h = doc->wide ? ceil(*w/12.0) : (page % 5 == 4 ? 40 : 100);
    size_t count = (size_t)*w * *h;
    uint8_t *pixels = malloc(count * 4);
    atomic_fetch_add(&pixelBytes, count * 4);
    if (doc->wide) {
        memset(pixels, 255, count * 4);
        atomic_store(&wideWidths[page], requestedWidth);
        return pixels;
    }
    // Green is invariant under a red/blue swap, so flipping the image and
    // swapping the channels together cannot accidentally produce a passing test.
    for (size_t i = 0; i < count; ++i) {
        pixels[4*i] = 0;
        pixels[4*i+1] = i < count / 2 ? 0 : 255;
        pixels[4*i+2] = i < count / 2 ? 255 : 0;
        pixels[4*i+3] = 255;
    }
    return pixels;
}
void sumi_mac_free_pixels(uint8_t *bytes, uint32_t w, uint32_t h) {
    atomic_fetch_sub(&pixelBytes, (size_t)w*h*4);
    free(bytes);
}
char *sumi_mac_select(SumiDoc *doc, uint32_t page, double x0, double y0,
                      double x1, double y1, char **error) {
    recordThread();
    return strdup("{\"text\":\"test text\",\"rects\":[[0.1,0.2,0.4,0.25]],\"directions\":[0]}");
}
char *sumi_mac_find(SumiDoc *doc, uint32_t page, const char *query, char **error) {
    recordThread();
    if (strncmp(query, "obsolete", 8) == 0) atomic_fetch_add(&staleSearches, 1);
    if (strcmp(query, "term") == 0) {
        if (page == 2) return strdup("[[[0.1,0.08,0.3,0.12]],[[0.1,0.92,0.3,0.95]]]");
        if (page == 4) return strdup("[[[0.1,0.2,0.3,0.3]]]");
    }
    return strdup("[]");
}
int sumi_mac_add_mark(SumiDoc *doc, uint32_t page, double x0, double y0,
                      double x1, double y1, int color, char **error) {
    recordThread();
    doc->markCount++;
    return 1;
}
int sumi_mac_add_underline(SumiDoc *doc, uint32_t page, double x0, double y0,
                           double x1, double y1, int color, char **error) {
    return sumi_mac_add_mark(doc, page, x0, y0, x1, y1, color, error);
}
int sumi_mac_undo_mark(SumiDoc *doc) {
    recordThread();
    if (doc->markCount == 0) return 0;
    --doc->markCount;
    return 1;
}
int sumi_mac_save_marks(SumiDoc *doc, const char *output, char **error) {
    recordThread();
    if (strstr(output, "fail")) {
        *error = strdup("Could not write test file");
        return 0;
    }
    return 1;
}
void sumi_mac_free_string(char *string) { free(string); }

static void check(BOOL pass, const char *message) {
    if (!pass) { fprintf(stderr, "FAIL: %s\n", message); exit(1); }
}
static BOOL until(BOOL (^condition)(void)) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!condition() && end.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.004]];
    return condition();
}
static NSURL *file(NSString *name) { return [NSURL fileURLWithPath:[@"/tmp" stringByAppendingPathComponent:name]]; }
static NSEvent *mouse(NSView *view, NSEventType type, NSPoint point) {
    return [NSEvent mouseEventWithType:type location:[view convertPoint:point toView:nil] modifierFlags:0
                             timestamp:0 windowNumber:view.window.windowNumber context:nil eventNumber:1
                            clickCount:1 pressure:1];
}
static void drag(NSView *view, NSPoint start, NSPoint end) {
    [view mouseDown:mouse(view, NSEventTypeLeftMouseDown, start)];
    [view mouseDragged:mouse(view, NSEventTypeLeftMouseDragged, end)];
    [view mouseUp:mouse(view, NSEventTypeLeftMouseUp, end)];
}
static void findTerm(SumiCanvas *canvas, BOOL backwards, uint32_t expectedPage) {
    __block BOOL finished = NO;
    [canvas findText:@"term" backwards:backwards completion:^(BOOL found) {
        check(found && NSThread.isMainThread, "search must publish its match on main");
        finished = YES;
    }];
    check(until(^BOOL{ return finished; }), "search completion");
    check(canvas.currentPage == expectedPage, "search must reveal the requested occurrence");
}
static void addMark(SumiCanvas *canvas, BOOL underline) {
    __block BOOL finished = NO;
    void (^done)(NSError *) = ^(NSError *error) {
        check(!error && NSThread.isMainThread, "markup completion");
        finished = YES;
    };
    if (underline) [canvas addUnderline:2 completion:done]; else [canvas addHighlight:0 completion:done];
    check(canvas.hasUnsavedMarks, "a close immediately after requesting an edit must protect the annotation");
    check(until(^BOOL{ return finished; }), "the edit must complete");
}
static void selectText(SumiCanvas *canvas) {
    [canvas goToPage:0];
    drag(canvas.documentView, NSMakePoint(85, 88), NSMakePoint(220, 109));
    check(until(^BOOL{ return [canvas.selectedText isEqual:@"test text"]; }), "a mouse selection must expose copyable text");
}

@interface CancelProbe : NSWindowController
@property(nonatomic) BOOL received;
@end
@implementation CancelProbe
- (void)cancelOperation:(id)sender { self.received = YES; }
@end

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        Class canvasClass = NSClassFromString(@"SumiCanvas");
        NSRect frame = NSMakeRect(0, 0, 600, 360);
        __block BOOL ready = NO;
        SumiCanvas *canvas = [[canvasClass alloc] initWithFrame:frame URL:file(@"test.pdf") ready:^(NSError *error) {
            check(!error && NSThread.isMainThread, "open completion");
            ready = YES;
        }];
        check(!ready, "opening must return without blocking on the PDF worker");
        check(until(^BOOL{ return ready; }), "the viewer must finish opening an accessible PDF");
        NSWindow *window = [[NSWindow alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless
                                                        backing:NSBackingStoreBuffered defer:NO];
        CancelProbe *controller = [[CancelProbe alloc] initWithWindow:window];
        window.contentView = canvas;
        [window layoutIfNeeded];
        check(canvas.pageCount == Pages, "every page must be reachable");
        check(until(^BOOL{ return atomic_load(&widths[0]) > 0; }), "render the first visible page");
        check(atomic_load(&measured) < 12 && atomic_load(&rendered) < 12, "opening a large PDF must be lazy");
        check(atomic_load(&widths[0]) >= 500, "raster dimensions must follow the displayed page");
        check(!canvas.hasDisplayedPage, "requesting pixels alone cannot count as painting");
        check(until(^BOOL{
            NSView *document = canvas.documentView;
            NSRect visible = canvas.documentVisibleRect;
            NSBitmapImageRep *rep = [document bitmapImageRepForCachingDisplayInRect:visible];
            [document cacheDisplayInRect:visible toBitmapImageRep:rep];
            if (!canvas.hasDisplayedPage) return NO;
            NSColor *top = [[rep colorAtX:rep.pixelsWide/2 y:rep.pixelsHigh/2] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            check(top.redComponent > 0.8 && top.blueComponent < 0.2, "BGRA and top-left PDF coordinates must draw a red upper half");
            return YES;
        }), "publish first paint after the first real page draw");
        [canvas goToPage:900];
        check(until(^BOOL{ return atomic_load(&widths[900]) != 0; }), "jump directly to page 901");
        check(canvas.currentPage == 900 && atomic_load(&measured) < 22, "a long jump cannot walk intervening PDF pages");
        check(atomic_load(&firstDistant) == 900, "render the destination before its offscreen neighbor after a jump");
        uint32_t originalWidth = atomic_load(&widths[900]);
        [canvas zoomBy:2];
        check(until(^BOOL{ return atomic_load(&widths[900]) > originalWidth * 1.8; }), "zoom needs a sharper raster");
        check(canvas.currentPage == 900, "zoom must preserve the reader's page");
        [canvas fitWidth];
        [canvas goToPage:2];
        findTerm(canvas, NO, 2);
        findTerm(canvas, NO, 2);
        findTerm(canvas, NO, 4);
        findTerm(canvas, YES, 2);
        __block BOOL obsolete = NO, replacement = NO;
        [canvas findText:@"missing" backwards:NO completion:^(BOOL found) { obsolete = !found; }];
        [canvas findText:@"term" backwards:NO completion:^(BOOL found) { replacement = found; }];
        check(until(^BOOL{ return obsolete && replacement; }), "a replacement search must cancel the obsolete scan");
        dispatch_semaphore_t gate = dispatch_semaphore_create(0);
        [canvas withDocument:^(SumiDoc *doc){ dispatch_semaphore_wait(gate, DISPATCH_TIME_FOREVER); } completion:^{}];
        for (int i = 0; i < 8; ++i)
            [canvas findText:[NSString stringWithFormat:@"obsolete-%d", i] backwards:NO completion:^(BOOL found){}];
        replacement = NO;
        [canvas findText:@"term" backwards:NO completion:^(BOOL found){ replacement = found; }];
        dispatch_semaphore_signal(gate);
        check(until(^BOOL{ return replacement; }) && atomic_load(&staleSearches) == 0, "queued obsolete queries must yield before extracting glyphs");
        selectText(canvas);
        addMark(canvas, NO);
        check(canvas.hasMarks && canvas.hasUnsavedMarks, "pending highlights mark the document edited");
        __block BOOL saved = NO;
        [canvas saveHighlightsToURL:file(@"saved.pdf") completion:^(NSError *error){ saved = !error; }];
        check(until(^BOOL{ return saved; }) && !canvas.hasUnsavedMarks && canvas.hasMarks, "Save As retains a clean annotation stack");
        selectText(canvas);
        addMark(canvas, YES);
        check(canvas.hasUnsavedMarks, "underline after a save is a new edit");
        [canvas undoMark];
        check(until(^BOOL{ return !canvas.hasUnsavedMarks; }), "undo back to the saved revision clears edited state");
        [canvas undoMark];
        check(until(^BOOL{ return !canvas.hasMarks; }) && canvas.hasUnsavedMarks, "undoing a saved mark diverges from the saved copy");
        selectText(canvas);
        addMark(canvas, YES);
        check(canvas.hasUnsavedMarks, "a different edit at the saved stack depth stays dirty");
        __block BOOL failed = NO;
        [canvas saveHighlightsToURL:file(@"fail.pdf") completion:^(NSError *error){ failed = error != nil; }];
        check(until(^BOOL{ return failed; }) && canvas.hasUnsavedMarks, "failed save must preserve edits");
        __block BOOL placed = NO;
        [canvas chooseSignatureArea:^(uint32_t page, NSRect rect) {
            placed = page == 0 && NSMinX(rect) >= 0 && NSMaxX(rect) <= 1 &&
                     NSWidth(rect) > 0.12 && NSHeight(rect) > 0.04 && NSMaxY(rect) < 0.5;
        }];
        drag(canvas.documentView, NSMakePoint(240, 150), NSMakePoint(80, 83));
        check(placed, "reverse signature drag returns a normalized top-left rectangle");
        [canvas chooseSignatureArea:^(uint32_t page, NSRect rect){ abort(); }];
        NSEvent *escape = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                         timestamp:0 windowNumber:window.windowNumber context:nil
                                        characters:@"\e" charactersIgnoringModifiers:@"\e" isARepeat:NO keyCode:53];
        [canvas.documentView keyDown:escape];
        check(!canvas.isPlacing, "Escape on the page canvas must cancel signature placement");
        [canvas.documentView keyDown:escape];
        check(controller.received, "Escape without a placement must reach the window's Find bar");
        __block BOOL accessed = NO;
        [canvas withDocument:^(SumiDoc *doc) { check(doc->markCount == 1 && !NSThread.isMainThread, "serialized document operation"); }
                  completion:^{ accessed = NSThread.isMainThread; }];
        check(until(^BOOL{ return accessed; }) && !atomic_load(&usedMainThread), "all reader calls must be off the UI thread");
        __block NSError *failure = nil;
        SumiCanvas *broken = [[canvasClass alloc] initWithFrame:frame URL:file(@"broken.pdf") ready:^(NSError *error){ failure = error; }];
        check(until(^BOOL{ return failure != nil; }) && broken.pageCount == 0, "failed opens must reach the window as errors");
        size_t baseline = atomic_load(&pixelBytes);
        __block BOOL wideReady = NO;
        SumiCanvas *wide = [[canvasClass alloc] initWithFrame:NSMakeRect(0, 0, 1000, 2500) URL:file(@"wide.pdf")
                                                       ready:^(NSError *error){ wideReady = !error; }];
        check(until(^BOOL{ return wideReady; }), "open panorama document");
        @autoreleasepool {
            [wide zoomBy:8];
            [wide goToPage:0];
        }
        check(until(^BOOL{ return atomic_load(&wideWidths[3]) > 1500; }), "high zoom must draw multiple panoramas lazily");
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.16]];
        check(atomic_load(&pixelBytes) <= baseline + 64 * 1024 * 1024, "several wide pages on a tall display must fit the raster cache budget");
        puts("CanvasTests passed");
    }
    return 0;
}
