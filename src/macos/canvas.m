// SPDX-License-Identifier: AGPL-3.0-only
#import "canvas.h"
#import "document.h"

static const CGFloat Margin = 16, Gap = 14;
static const size_t CacheBudget = 64 * 1024 * 1024;

static NSError *readerError(char *message, NSString *fallback) {
    NSString *reason = message ? [NSString stringWithUTF8String:message] : nil;
    if (message) sumi_mac_free_string(message);
    return [NSError errorWithDomain:@"Setsuna.PDF" code:1
                           userInfo:@{NSLocalizedDescriptionKey:reason ?: fallback}];
}

static id readJSON(char *json) {
    if (!json) return nil;
    NSData *data = [[NSData alloc] initWithBytesNoCopy:json length:strlen(json) deallocator:^(void *bytes, NSUInteger length) {
        sumi_mac_free_string(bytes);
    }];
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
}

static NSArray<NSValue *> *unitRects(NSArray *coordinates) {
    NSMutableArray *rects = [NSMutableArray arrayWithCapacity:coordinates.count];
    for (NSArray<NSNumber *> *r in coordinates) {
        if (r.count != 4) continue;
        CGFloat x = r[0].doubleValue, y = r[1].doubleValue;
        NSRect rect = NSMakeRect(x, y, r[2].doubleValue - x, r[3].doubleValue - y);
        rect = NSIntersectionRect(rect, NSMakeRect(0, 0, 1, 1));
        if (!NSIsEmptyRect(rect)) [rects addObject:[NSValue valueWithRect:rect]];
    }
    return rects;
}

static NSRect displayRect(NSRect page, NSRect unit) {
    return NSMakeRect(page.origin.x + page.size.width * unit.origin.x,
                      page.origin.y + page.size.height * unit.origin.y,
                      page.size.width * unit.size.width, page.size.height * unit.size.height);
}

static NSRect between(NSPoint a, NSPoint b) {
    return NSMakeRect(MIN(a.x,b.x), MIN(a.y,b.y), fabs(a.x-b.x), fabs(a.y-b.y));
}

// A worker can outlive its view while a reader call finishes. Its handle is
// created, used and finally closed on the same serial queue.
@interface SumiReader : NSObject
@property(nonatomic, readonly) dispatch_queue_t queue;
@property(nonatomic) SumiDoc *doc;
@end
@implementation SumiReader
- (instancetype)init {
    if ((self = [super init])) {
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
        attr = dispatch_queue_attr_make_with_autorelease_frequency(attr, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM);
        _queue = dispatch_queue_create("org.setsuna.pdf.reader", attr);
    }
    return self;
}
- (void)dealloc {
    SumiDoc *doc = _doc;
    if (doc) dispatch_async(_queue, ^{ sumi_mac_close(doc); });
}
@end

@interface SumiRaster : NSObject
@property(nonatomic) CGImageRef image;
@property(nonatomic) uint32_t request;
@end
@implementation SumiRaster
- (void)dealloc { if (_image) CGImageRelease(_image); }
@end

static size_t rasterBytes(SumiRaster *raster) {
    return raster ? CGImageGetBytesPerRow(raster.image) * CGImageGetHeight(raster.image) : 0;
}

static double heightUnits(double ratio) {
    // A pathological PDF may have a nearly zero width. Keep its full aspect
    // ratio by narrowing the page as well when it reaches this layout limit.
    return MIN(256.0, 1.0 / ratio);
}

static uint32_t rasterWidth(uint32_t requested, double ratio, size_t pixelBudget) {
    double width = MIN(requested, 8192.0 * MIN(1.0, ratio));
    uint32_t pixels = (uint32_t)MAX(1.0, floor(MIN(width, sqrt(pixelBudget * ratio))));
    double rows = ceil(pixels / ratio);
    if (pixels > 1 && pixels * rows > pixelBudget) pixels = (uint32_t)MAX(1, floor(pixelBudget / rows));
    return pixels;
}

static SumiRaster *makeRaster(SumiDoc *doc, uint32_t page, uint32_t request, NSError **error) {
    uint32_t w = 0, h = 0;
    char *message = NULL;
    uint8_t *pixels = sumi_mac_render(doc, page, request, &w, &h, &message);
    if (!pixels) {
        *error = readerError(message, @"Could not draw this page.");
        return nil;
    }
    NSData *data = [[NSData alloc] initWithBytesNoCopy:pixels length:(size_t)w * h * 4 deallocator:^(void *bytes, NSUInteger length) {
        sumi_mac_free_pixels(bytes, w, h);
    }];
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(w, h, 8, 32, (size_t)w * 4, rgb,
        kCGBitmapByteOrder32Little | kCGImageAlphaPremultipliedFirst, provider, NULL, true, kCGRenderingIntentDefault);
    CGColorSpaceRelease(rgb);
    CGDataProviderRelease(provider);
    if (!image) {
        *error = readerError(NULL, @"Could not display the page image.");
        return nil;
    }
    SumiRaster *raster = [SumiRaster new];
    raster.image = image;
    raster.request = request;
    return raster;
}

@interface SumiRequest : NSObject
@property(atomic) BOOL cancelled;
@end
@implementation SumiRequest
@end
@interface SumiRasterRequest : SumiRequest
@property(nonatomic) uint32_t page, width;
@end
@implementation SumiRasterRequest
@end

@interface SumiMark : NSObject
@property(nonatomic) uint32_t page;
@property(nonatomic) NSInteger color;
@property(nonatomic) BOOL underline;
@property(nonatomic) NSUInteger revision;
@property(nonatomic, copy) NSArray<NSValue *> *rects;
@property(nonatomic, copy) NSArray<NSNumber *> *directions;
@end
@implementation SumiMark
@end

@interface SumiCanvas ()
- (void)updateViewport;
- (void)paintPage:(uint32_t)page inRect:(NSRect)rect;
- (void)beginDrag:(NSPoint)point;
- (void)updateDrag:(NSPoint)point finished:(BOOL)finished;
- (BOOL)isPlacing;
@end

// Only visible sheets have drawing views. The scroll document itself never
// allocates a backing image the size of a book.
@interface SumiPaper : NSView
@property(nonatomic, weak) SumiCanvas *canvas;
@property(nonatomic) uint32_t page;
@property(nonatomic) NSRect pageRect;
@end
@implementation SumiPaper
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)drawRect:(NSRect)dirty { [_canvas paintPage:_page inRect:_pageRect]; }
@end

@interface SumiPageList : NSView
@property(nonatomic, weak) SumiCanvas *canvas;
@end
@implementation SumiPageList
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    [_canvas beginDrag:[self convertPoint:event.locationInWindow fromView:nil]];
}
- (void)mouseDragged:(NSEvent *)event {
    [self autoscroll:event];
    [_canvas updateDrag:[self convertPoint:event.locationInWindow fromView:nil] finished:NO];
}
- (void)mouseUp:(NSEvent *)event {
    [_canvas updateDrag:[self convertPoint:event.locationInWindow fromView:nil] finished:YES];
}
- (void)magnifyWithEvent:(NSEvent *)event { [_canvas magnifyWithEvent:event]; }
- (void)copy:(id)sender {
    if (_canvas.selectedText.length) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:_canvas.selectedText forType:NSPasteboardTypeString];
    }
}
- (void)cancelOperation:(id)sender {
    if (_canvas.isPlacing) [_canvas cancelPlacement];
    else [self.window.windowController tryToPerform:@selector(cancelOperation:) with:sender];
}
- (void)keyDown:(NSEvent *)event {
    if ([event.charactersIgnoringModifiers isEqualToString:@"\x1b"]) [self cancelOperation:self];
    else [super keyDown:event];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:self.visibleRect cursor:_canvas.isPlacing ? NSCursor.crosshairCursor : NSCursor.IBeamCursor];
}
@end

typedef struct { uint32_t page; NSPoint unit; } PageAnchor;

@implementation SumiCanvas {
    SumiReader *_reader;
    SumiPageList *_list;
    CGFloat _pageWidth;
    NSSize _viewportSize;
    double _typicalRatio;
    BOOL _updating;
    NSMutableDictionary<NSNumber *, NSNumber *> *_ratios, *_heightTree;
    NSMutableDictionary<NSNumber *, SumiPaper *> *_papers;
    NSMutableDictionary<NSNumber *, SumiRaster *> *_images;
    NSMutableDictionary<NSNumber *, NSString *> *_errors;
    SumiRasterRequest *_rendering;
    NSRange _visible;
    uint32_t _displayWidth;

    BOOL _dragging, _selectionRunning, _selectionNeeded;
    uint32_t _selectionPage;
    NSPoint _start, _end, _selectedStart, _selectedEnd;
    NSUInteger _selectionVersion;
    NSArray<NSValue *> *_selection;
    NSArray<NSNumber *> *_directions;
    void (^_placement)(uint32_t, NSRect);

    NSMutableArray<SumiMark *> *_marks;
    NSMutableDictionary<NSNumber *, NSMutableArray<SumiMark *> *> *_marksByPage;
    NSUInteger _revision, _savedRevision, _pendingEdits;
    NSString *_query;
    uint32_t _findPage;
    NSInteger _findIndex;
    NSArray<NSArray<NSValue *> *> *_hits;
    SumiRequest *_search;
    void (^_findDone)(BOOL);
}

- (instancetype)initWithFrame:(NSRect)frame URL:(NSURL *)url ready:(void (^)(NSError *))ready {
    if (!(self = [super initWithFrame:frame])) return nil;
    _reader = [SumiReader new];
    _ratios = [NSMutableDictionary dictionary];
    _heightTree = [NSMutableDictionary dictionary];
    _papers = [NSMutableDictionary dictionary];
    _images = [NSMutableDictionary dictionary];
    _errors = [NSMutableDictionary dictionary];
    _marks = [NSMutableArray array];
    _marksByPage = [NSMutableDictionary dictionary];
    _selectedText = @"";
    _zoomScale = 1;
    _typicalRatio = 210.0 / 297.0;
    self.hasVerticalScroller = YES;
    self.hasHorizontalScroller = YES;
    self.autohidesScrollers = YES;
    self.borderType = NSNoBorder;
    self.backgroundColor = NSColor.underPageBackgroundColor;
    self.accessibilityIdentifier = @"PDFCanvas";
    self.accessibilityLabel = @"PDF pages";
    _list = [[SumiPageList alloc] initWithFrame:self.contentView.bounds];
    _list.canvas = self;
    self.documentView = _list;
    self.contentView.postsBoundsChangedNotifications = YES;
    self.contentView.postsFrameChangedNotifications = YES;
    for (NSNotificationName name in @[NSViewBoundsDidChangeNotification, NSViewFrameDidChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(clipChanged:) name:name object:self.contentView];

    SumiReader *reader = _reader;
    __weak SumiCanvas *weak = self;
    dispatch_async(reader.queue, ^{
        char *message = NULL;
        reader.doc = sumi_mac_open(url.fileSystemRepresentation, &message);
        uint32_t count = reader.doc ? sumi_mac_pages(reader.doc) : 0;
        NSError *error = count ? nil : readerError(message, @"Could not open the PDF.");
        double ratio = count ? sumi_mac_ratio(reader.doc, 0, &message) : 0;
        if (count && message) sumi_mac_free_string(message);
        dispatch_async(dispatch_get_main_queue(), ^{
            SumiCanvas *canvas = weak;
            if (!canvas) return;
            canvas->_pageCount = count;
            if (isfinite(ratio) && ratio > 0) {
                canvas->_typicalRatio = ratio;
                canvas->_ratios[@0] = @(ratio);
            }
            [canvas updateViewport];
            ready(error);
        });
    });
    return self;
}

- (void)dealloc {
    _rendering.cancelled = YES;
    _search.cancelled = YES;
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)notifyState { if (_stateDidChange) _stateDidChange(); }
- (void)clipChanged:(NSNotification *)notification { [self updateViewport]; }
- (void)viewDidChangeBackingProperties {
    [super viewDidChangeBackingProperties];
    [self updateViewport];
}

// The sparse Fenwick tree stores deviations from the first page's aspect
// ratio. Jumping to page N never asks the PDF engine for pages 1 through N.
- (double)unitsBefore:(uint32_t)page {
    double units = heightUnits(_typicalRatio) * page;
    for (uint64_t i = page; i; i -= i & -i) units += _heightTree[@(i)].doubleValue;
    return units;
}
- (CGFloat)topOfPage:(uint32_t)page { return Margin + _pageWidth * [self unitsBefore:page] + Gap * page; }
- (double)ratioForPage:(uint32_t)page {
    NSNumber *ratio = _ratios[@(page)];
    return ratio ? ratio.doubleValue : _typicalRatio;
}
- (NSRect)sheetRectForPage:(uint32_t)page {
    double ratio = [self ratioForPage:page];
    CGFloat height = _pageWidth * heightUnits(ratio);
    CGFloat width = MIN(_pageWidth, height * ratio);
    return NSMakeRect((NSWidth(_list.frame) - width) / 2, [self topOfPage:page], width, height);
}
- (uint32_t)pageAtY:(CGFloat)y {
    uint32_t lo = 0, hi = _pageCount;
    while (lo + 1 < hi) {
        uint32_t mid = lo + (hi - lo) / 2;
        if ([self topOfPage:mid] <= y) lo = mid; else hi = mid;
    }
    return lo;
}
- (PageAnchor)anchorAt:(NSPoint)point {
    uint32_t page = [self pageAtY:point.y];
    NSRect rect = [self sheetRectForPage:page];
    return (PageAnchor){page, NSMakePoint((point.x - rect.origin.x) / MAX(1, NSWidth(rect)),
                                         (point.y - rect.origin.y) / MAX(1, NSHeight(rect)))};
}
- (void)sizeDocument {
    NSSize view = self.contentView.bounds.size;
    _viewportSize = view;
    _pageWidth = MAX(1, view.width - 2 * Margin) * _zoomScale;
    CGFloat height = [self topOfPage:_pageCount] - Gap + Margin;
    [_list setFrameSize:NSMakeSize(MAX(view.width, _pageWidth + 2 * Margin), MAX(view.height, height))];
}
- (void)restoreAnchor:(PageAnchor)anchor atOffset:(NSPoint)offset {
    NSRect page = [self sheetRectForPage:anchor.page];
    NSRect target = self.contentView.bounds;
    target.origin = NSMakePoint(page.origin.x + anchor.unit.x * page.size.width - offset.x,
                                page.origin.y + anchor.unit.y * page.size.height - offset.y);
    [self.contentView scrollToPoint:[self.contentView constrainBoundsRect:target].origin];
    [self reflectScrolledClipView:self.contentView];
}
- (void)recordRatio:(double)ratio forPage:(uint32_t)page {
    if (_ratios[@(page)] || !isfinite(ratio) || ratio <= 0) return;
    double delta = heightUnits(ratio) - heightUnits(_typicalRatio);
    PageAnchor anchor = [self anchorAt:self.contentView.bounds.origin];
    _ratios[@(page)] = @(ratio);
    if (delta == 0) return;
    for (uint64_t i = (uint64_t)page + 1; i <= _pageCount; i += i & -i)
        _heightTree[@(i)] = @(_heightTree[@(i)].doubleValue + delta);
    _updating = YES;
    [self sizeDocument];
    [self restoreAnchor:anchor atOffset:NSZeroPoint];
    _updating = NO;
}

- (void)updateViewport {
    if (_updating || !_pageCount || !_list) return;
    _updating = YES;
    NSRect viewport = self.contentView.bounds;
    CGFloat width = MAX(1, NSWidth(viewport) - 2 * Margin) * _zoomScale;
    if (_pageWidth != width || !NSEqualSizes(_viewportSize, viewport.size)) {
        BOOL initial = _pageWidth == 0;
        PageAnchor anchor = initial ? (PageAnchor){0, NSZeroPoint} : [self anchorAt:viewport.origin];
        [self sizeDocument];
        if (initial) [self.contentView scrollToPoint:NSZeroPoint];
        else [self restoreAnchor:anchor atOffset:NSZeroPoint];
        viewport = self.contentView.bounds;
    }
    CGFloat scale = self.window.backingScaleFactor ?: NSScreen.mainScreen.backingScaleFactor ?: 1;
    uint32_t displayWidth = (uint32_t)MIN(UINT32_MAX, MAX(1, ceil(_pageWidth * scale)));
    if (displayWidth != _displayWidth) [_errors removeAllObjects];
    _displayWidth = displayWidth;
    uint32_t first = [self pageAtY:NSMinY(viewport)];
    uint32_t last = [self pageAtY:NSMaxY(viewport)];
    _visible = NSMakeRange(first, (NSUInteger)last - first + 1);
    uint32_t current = [self pageAtY:NSMinY(viewport) + Margin + 0.5];
    if (NSMinY(viewport) > 0 && NSMaxY(viewport) >= NSHeight(_list.frame) - 0.5) current = _pageCount - 1;
    BOOL pageChanged = current != _currentPage;
    _currentPage = current;
    for (NSNumber *key in _papers.allKeys) {
        if (!NSLocationInRange(key.unsignedIntValue, _visible)) {
            [_papers[key] removeFromSuperview];
            [_papers removeObjectForKey:key];
        }
    }
    for (NSUInteger p = first; p <= last; ++p) {
        NSNumber *key = @(p);
        SumiPaper *sheet = _papers[key];
        NSRect page = [self sheetRectForPage:(uint32_t)p];
        // During large zooms, bound the size of each AppKit drawing surface.
        // Reuse the buffered surface while small trackpad movements stay inside it.
        NSRect frame = NSIntersectionRect(page, NSInsetRect(viewport, -NSWidth(viewport), -NSHeight(viewport)));
        if (NSIsEmptyRect(frame)) continue;
        if (sheet && NSEqualRects(NSOffsetRect(sheet.pageRect, NSMinX(sheet.frame), NSMinY(sheet.frame)), page) &&
            NSContainsRect(sheet.frame, NSIntersectionRect(page, viewport))) frame = sheet.frame;
        if (!sheet) {
            sheet = [[SumiPaper alloc] initWithFrame:frame];
            sheet.page = (uint32_t)p;
            sheet.canvas = self;
            sheet.accessibilityElement = YES;
            sheet.accessibilityRole = NSAccessibilityImageRole;
            sheet.accessibilityLabel = [NSString stringWithFormat:@"Page %lu of %u", (unsigned long)p + 1, _pageCount];
            _papers[key] = sheet;
            [_list addSubview:sheet];
        }
        NSRect local = NSOffsetRect(page, -frame.origin.x, -frame.origin.y);
        if (!NSEqualRects(sheet.frame, frame) || !NSEqualRects(sheet.pageRect, local)) {
            sheet.frame = frame;
            sheet.pageRect = local;
            sheet.needsDisplay = YES;
        }
    }
    for (NSNumber *key in _images.allKeys) {
        if (![self wantsPage:key.unsignedIntValue]) [_images removeObjectForKey:key];
    }
    for (NSNumber *key in _errors.allKeys) {
        if (![self wantsPage:key.unsignedIntValue]) [_errors removeObjectForKey:key];
    }
    if (_rendering && (![self wantsPage:_rendering.page] || _rendering.width != [self widthForPage:_rendering.page]))
        _rendering.cancelled = YES;
    _updating = NO;
    if (pageChanged) [self notifyState];
    [self requestRaster];
}

- (BOOL)wantsPage:(uint32_t)page {
    return (NSUInteger)page + 1 >= _visible.location && page <= NSMaxRange(_visible);
}
- (size_t)pagePixelBudget {
    return MAX(1UL, CacheBudget / 4 / MAX(2UL, _visible.length));
}
- (uint32_t)widthForPage:(uint32_t)page {
    return rasterWidth(_displayWidth, [self ratioForPage:page], [self pagePixelBudget]);
}

- (void)cacheRaster:(SumiRaster *)raster forKey:(NSNumber *)key {
    _images[key] = raster;
    size_t bytes = 0;
    for (NSNumber *page in _images) bytes += rasterBytes(_images[page]);
    // Keep current visible rasters. Together they fit the per-page budgets.
    for (NSNumber *other in _images.allKeys) {
        if (bytes <= CacheBudget) break;
        uint32_t page = other.unsignedIntValue;
        if ([other isEqual:key] || (NSLocationInRange(page, _visible) && _images[other].request == [self widthForPage:page]))
            continue;
        bytes -= rasterBytes(_images[other]);
        [_images removeObjectForKey:other];
    }
}

- (void)requestRaster {
    if (_rendering || !_pageCount || _visible.length == 0) return;
    NSMutableArray<NSNumber *> *order = [NSMutableArray arrayWithCapacity:_visible.length + 2];
    [order addObject:@(_currentPage)];
    for (NSUInteger i = _visible.location; i < NSMaxRange(_visible); ++i)
        if (i != _currentPage) [order addObject:@(i)];
    if (NSMaxRange(_visible) < _pageCount) [order addObject:@(NSMaxRange(_visible))];
    if (_visible.location > 0) [order addObject:@(_visible.location - 1)];
    size_t resident = 0;
    for (NSNumber *page in _images) resident += rasterBytes(_images[page]);
    for (NSNumber *key in order) {
        uint32_t page = key.unsignedIntValue;
        uint32_t w = [self widthForPage:page];
        if (_images[key].request == w || _errors[key]) continue;
        double ratio = [self ratioForPage:page];
        size_t estimate = (size_t)w * (size_t)MIN(8192.0, MAX(1.0, ceil(w / ratio))) * 4;
        if (!NSLocationInRange(page, _visible) && resident - rasterBytes(_images[key]) + estimate > CacheBudget) continue;
        SumiRasterRequest *request = [SumiRasterRequest new];
        request.page = page;
        request.width = w;
        uint32_t fullWidth = _displayWidth;
        size_t budget = [self pagePixelBudget];
        _rendering = request;
        BOOL known = _ratios[key] != nil;
        __weak SumiCanvas *weak = self;
        SumiReader *reader = _reader;
        dispatch_async(reader.queue, ^{
            char *message = NULL;
            double actual = ratio;
            if (!request.cancelled && !known) actual = sumi_mac_ratio(reader.doc, page, &message);
            NSError *error = message ? readerError(message, @"Could not read the page dimensions.") : nil;
            SumiRaster *raster = nil;
            if (!request.cancelled && !error && actual > 0 && isfinite(actual))
                raster = makeRaster(reader.doc, page, rasterWidth(fullWidth, actual, budget), &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                SumiCanvas *canvas = weak;
                if (!canvas) return;
                canvas->_rendering = nil;
                if (!request.cancelled && [canvas wantsPage:page]) {
                    [canvas recordRatio:actual forPage:page];
                    if (raster) [canvas cacheRaster:raster forKey:key];
                    else canvas->_errors[key] = error.localizedDescription ?: @"Could not draw this page.";
                    canvas->_papers[key].needsDisplay = YES;
                }
                [canvas updateViewport];
            });
        });
        return;
    }
}

- (void)zoomTo:(CGFloat)scale at:(NSPoint)point {
    if (!_pageCount || !isfinite(scale)) return;
    scale = MIN(8, MAX(0.25, scale));
    if (scale == _zoomScale) return;
    NSPoint origin = self.contentView.bounds.origin;
    PageAnchor anchor = [self anchorAt:point];
    NSPoint offset = NSMakePoint(point.x - origin.x, point.y - origin.y);
    _updating = YES;
    _zoomScale = scale;
    [self sizeDocument];
    [self restoreAnchor:anchor atOffset:offset];
    _updating = NO;
    [self updateViewport];
    [self notifyState];
}
- (void)zoomBy:(CGFloat)factor {
    if (!isfinite(factor) || factor <= 0) return;
    NSRect view = self.contentView.bounds;
    [self zoomTo:_zoomScale * factor at:NSMakePoint(NSMidX(view), NSMidY(view))];
}
- (void)fitWidth { [self zoomBy:1 / _zoomScale]; }
- (void)magnifyWithEvent:(NSEvent *)event {
    NSPoint point = [_list convertPoint:event.locationInWindow fromView:nil];
    [self zoomTo:_zoomScale * (1 + event.magnification) at:point];
}
- (void)goToPage:(uint32_t)page {
    if (!_pageCount) return;
    page = MIN(page, _pageCount - 1);
    NSRect target = self.contentView.bounds;
    target.origin.y = [self topOfPage:page] - (page ? Gap : Margin);
    [self.contentView scrollToPoint:[self.contentView constrainBoundsRect:target].origin];
    [self reflectScrolledClipView:self.contentView];
    [self updateViewport];
}

- (void)paintPage:(uint32_t)page inRect:(NSRect)rect {
    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    [NSColor.whiteColor setFill];
    NSRectFill(rect);
    NSNumber *key = @(page);
    SumiRaster *raster = _images[key];
    if (raster) {
        CGContextSaveGState(ctx);
        CGContextTranslateCTM(ctx, NSMinX(rect), NSMaxY(rect));
        CGContextScaleCTM(ctx, 1, -1);
        CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
        CGContextDrawImage(ctx, CGRectMake(0, 0, NSWidth(rect), NSHeight(rect)), raster.image);
        CGContextRestoreGState(ctx);
        if (!_hasDisplayedPage && NSIntersectsRect(_papers[key].frame, self.contentView.bounds)) {
            _hasDisplayedPage = YES;
            dispatch_async(dispatch_get_main_queue(), ^{ [self notifyState]; });
        }
    } else if (_errors[key]) {
        [_errors[key] drawInRect:NSInsetRect(rect, 16, 16) withAttributes:@{
            NSFontAttributeName:[NSFont systemFontOfSize:13], NSForegroundColorAttributeName:NSColor.darkGrayColor
        }];
    }
    for (SumiMark *mark in _marksByPage[key]) {
        static const CGFloat colors[4][3] = {{1,1,0}, {1,0,0}, {0,1,0}, {0,0,1}};
        const CGFloat *rgb = colors[mark.color];
        CGContextSaveGState(ctx);
        CGContextSetBlendMode(ctx, kCGBlendModeMultiply);
        CGContextSetRGBFillColor(ctx, rgb[0], rgb[1], rgb[2], mark.underline ? 1 : 0.45);
        NSUInteger i = 0;
        for (NSValue *box in mark.rects) {
            NSRect ink = displayRect(rect, box.rectValue);
            if (mark.underline) {
                NSInteger direction = i < mark.directions.count ? mark.directions[i].integerValue : 0;
                CGFloat h = MAX(1, NSHeight(ink) * 0.1), w = MAX(1, NSWidth(ink) * 0.1);
                switch (direction) {
                    case 1: ink.size.width = w; break;
                    case 2: ink.size.height = h; break;
                    case 3: ink.origin.x = NSMaxX(ink) - w; ink.size.width = w; break;
                    default: ink.origin.y = NSMaxY(ink) - h; ink.size.height = h; break;
                }
            }
            CGContextFillRect(ctx, ink);
            ++i;
        }
        CGContextRestoreGState(ctx);
    }
    if (page == _findPage) {
        for (NSUInteger i = 0; i < _hits.count; ++i) {
            CGContextSetRGBFillColor(ctx, 1, i == (NSUInteger)_findIndex ? 0.52 : 0.88, 0.1, i == (NSUInteger)_findIndex ? 0.55 : 0.30);
            for (NSValue *box in _hits[i]) CGContextFillRect(ctx, displayRect(rect, box.rectValue));
        }
    }
    if (page == _selectionPage) {
        CGContextSetRGBFillColor(ctx, 0.20, 0.55, 0.98, 0.34);
        for (NSValue *box in _selection) CGContextFillRect(ctx, displayRect(rect, box.rectValue));
        if (_placement && _dragging) {
            NSRect shape = displayRect(rect, between(_start, _end));
            CGContextSetRGBFillColor(ctx, 0.15, 0.44, 0.86, 0.12);
            CGContextFillRect(ctx, shape);
            NSBezierPath *border = [NSBezierPath bezierPathWithRect:shape];
            CGFloat dash[] = {5, 3};
            [border setLineDash:dash count:2 phase:0];
            [NSColor.systemBlueColor setStroke];
            [border stroke];
        }
    }
}

- (void)clearSelection {
    ++_selectionVersion;
    _selectionNeeded = NO;
    _selection = nil;
    _directions = nil;
    BOOL hadText = _selectedText.length != 0;
    _selectedText = @"";
    _papers[@(_selectionPage)].needsDisplay = YES;
    if (hadText) [self notifyState];
}
- (void)beginDrag:(NSPoint)point {
    _dragging = NO;
    [self clearSelection];
    if (!_pageCount) return;
    PageAnchor anchor = [self anchorAt:point];
    if (!NSPointInRect(point, [self sheetRectForPage:anchor.page])) return;
    _selectionPage = anchor.page;
    _start = _end = anchor.unit;
    _dragging = YES;
}
- (void)updateDrag:(NSPoint)point finished:(BOOL)finished {
    if (!_dragging) return;
    NSRect page = [self sheetRectForPage:_selectionPage];
    NSPoint end = NSMakePoint(MIN(1, MAX(0, (point.x - page.origin.x) / NSWidth(page))),
                              MIN(1, MAX(0, (point.y - page.origin.y) / NSHeight(page))));
    BOOL moved = !NSEqualPoints(_end, end);
    _end = end;
    if (finished) _dragging = NO;
    if (_placement) {
        _papers[@(_selectionPage)].needsDisplay = YES;
        NSRect unit = between(_start, end);
        if (finished && unit.size.width * NSWidth(page) >= 3 && unit.size.height * NSHeight(page) >= 3) {
            void (^chosen)(uint32_t, NSRect) = _placement;
            [self cancelPlacement];
            chosen(_selectionPage, unit);
        }
    } else if (moved) {
        if (hypot((_start.x-end.x)*NSWidth(page), (_start.y-end.y)*NSHeight(page)) < 2) {
            [self clearSelection];
            return;
        }
        ++_selectionVersion;
        _selectionNeeded = YES;
        [self requestSelection];
    }
}
- (void)requestSelection {
    if (_selectionRunning || !_selectionNeeded) return;
    _selectionRunning = YES;
    _selectionNeeded = NO;
    NSUInteger version = _selectionVersion;
    NSPoint start = _start, end = _end;
    uint32_t page = _selectionPage;
    SumiReader *reader = _reader;
    __weak SumiCanvas *weak = self;
    dispatch_async(reader.queue, ^{
        char *error = NULL;
        NSDictionary *result = readJSON(sumi_mac_select(reader.doc, page, start.x, start.y, end.x, end.y, &error));
        if (error) sumi_mac_free_string(error);
        NSArray *rects = unitRects(result[@"rects"]);
        dispatch_async(dispatch_get_main_queue(), ^{
            SumiCanvas *canvas = weak;
            if (!canvas) return;
            canvas->_selectionRunning = NO;
            if (version == canvas->_selectionVersion) {
                canvas->_selectedText = result[@"text"] ?: @"";
                canvas->_selection = rects;
                canvas->_directions = result[@"directions"];
                canvas->_selectedStart = start;
                canvas->_selectedEnd = end;
                canvas->_papers[@(page)].needsDisplay = YES;
                [canvas notifyState];
            }
            [canvas requestSelection];
        });
    });
}
- (BOOL)isPlacing { return _placement != nil; }
- (void)chooseSignatureArea:(void (^)(uint32_t, NSRect))chosen {
    [self clearSelection];
    _dragging = NO;
    _placement = [chosen copy];
    [self.window makeFirstResponder:_list];
    [self.window invalidateCursorRectsForView:_list];
    [self notifyState];
}
- (void)cancelPlacement {
    if (!_placement) return;
    _placement = nil;
    _dragging = NO;
    _papers[@(_selectionPage)].needsDisplay = YES;
    [self.window invalidateCursorRectsForView:_list];
    [self notifyState];
}

- (void)findText:(NSString *)query backwards:(BOOL)backwards completion:(void (^)(BOOL))done {
    _search.cancelled = YES;
    _search = [SumiRequest new];
    void (^obsolete)(BOOL) = _findDone;
    _findDone = nil;
    if (obsolete) obsolete(NO);
    BOOL same = _query && [_query isEqualToString:query];
    _query = [query copy];
    _findDone = [done copy];
    if (!query.length || !_pageCount) {
        _hits = nil;
        _papers[@(_findPage)].needsDisplay = YES;
        [self finishFind:NO];
        return;
    }
    uint32_t page = _currentPage;
    if (same && _hits.count && _findPage == _currentPage) {
        NSInteger next = _findIndex + (backwards ? -1 : 1);
        if (next >= 0 && next < (NSInteger)_hits.count) {
            _findIndex = next;
            [self revealHit];
            [self finishFind:YES];
            return;
        }
        page = [self nextPage:page backwards:backwards];
    }
    _papers[@(_findPage)].needsDisplay = YES;
    _hits = nil;
    [self scanPage:page backwards:backwards remaining:_pageCount];
}
- (uint32_t)nextPage:(uint32_t)page backwards:(BOOL)backwards {
    if (backwards) return page ? page - 1 : _pageCount - 1;
    return page == _pageCount - 1 ? 0 : page + 1;
}
- (void)finishFind:(BOOL)found {
    void (^done)(BOOL) = _findDone;
    _findDone = nil;
    if (done) done(found);
}
- (void)scanPage:(uint32_t)page backwards:(BOOL)backwards remaining:(uint32_t)remaining {
    SumiReader *reader = _reader;
    __weak SumiCanvas *weak = self;
    NSString *query = _query;
    SumiRequest *search = _search;
    dispatch_async(reader.queue, ^{
        if (search.cancelled) return;
        char *error = NULL;
        NSArray *matches = readJSON(sumi_mac_find(reader.doc, page, query.UTF8String, &error));
        if (error) sumi_mac_free_string(error);
        if (search.cancelled) return;
        NSMutableArray *hits = [NSMutableArray arrayWithCapacity:matches.count];
        for (NSArray *match in matches) {
            NSArray *rects = unitRects(match);
            if (rects.count) [hits addObject:rects];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            SumiCanvas *canvas = weak;
            if (!canvas || canvas->_search != search) return;
            if (hits.count) {
                canvas->_findPage = page;
                canvas->_hits = hits;
                canvas->_findIndex = backwards ? (NSInteger)hits.count - 1 : 0;
                [canvas revealHit];
                [canvas finishFind:YES];
            } else if (remaining > 1) {
                [canvas scanPage:[canvas nextPage:page backwards:backwards] backwards:backwards remaining:remaining - 1];
            } else {
                [canvas finishFind:NO];
            }
        });
    });
}
- (void)revealHit {
    if (_currentPage != _findPage) [self goToPage:_findPage];
    NSRect first = displayRect([self sheetRectForPage:_findPage], _hits[_findIndex].firstObject.rectValue);
    [_list scrollRectToVisible:NSInsetRect(first, -6, -6)];
    _papers[@(_findPage)].needsDisplay = YES;
    [self updateViewport];
}

- (BOOL)hasMarks { return _marks.count != 0; }
- (BOOL)hasUnsavedMarks { return _pendingEdits != 0 || _marks.lastObject.revision != _savedRevision; }
- (void)addHighlight:(NSInteger)color completion:(void (^)(NSError *))done {
    [self addMark:color underline:NO completion:done];
}
- (void)addUnderline:(NSInteger)color completion:(void (^)(NSError *))done {
    [self addMark:color underline:YES completion:done];
}
- (void)addMark:(NSInteger)color underline:(BOOL)underline completion:(void (^)(NSError *))done {
    if (!_selection.count || color < 0 || color > 3) {
        done(readerError(NULL, @"Select text on a page first."));
        return;
    }
    SumiMark *mark = [SumiMark new];
    mark.page = _selectionPage;
    mark.color = color;
    mark.underline = underline;
    mark.rects = _selection;
    mark.directions = _directions;
    NSPoint start = _selectedStart, end = _selectedEnd;
    NSUInteger version = _selectionVersion;
    ++_pendingEdits;
    [self notifyState];
    __block NSError *error = readerError(NULL, @"The PDF is not open.");
    [self withDocument:^(SumiDoc *doc) {
        char *message = NULL;
        int ok = (underline ? sumi_mac_add_underline : sumi_mac_add_mark)(
            doc, mark.page, start.x, start.y, end.x, end.y, (int)color, &message);
        error = ok ? nil : readerError(message, @"Could not add the annotation.");
    } completion:^{
        --self->_pendingEdits;
        if (!error) {
            mark.revision = ++self->_revision;
            [self->_marks addObject:mark];
            NSNumber *key = @(mark.page);
            if (!self->_marksByPage[key]) self->_marksByPage[key] = [NSMutableArray array];
            [self->_marksByPage[key] addObject:mark];
            if (self->_selectionVersion == version) [self clearSelection];
            self->_papers[key].needsDisplay = YES;
        }
        [self notifyState];
        done(error);
    }];
}
- (void)undoMark {
    if (!_marks.count && !_pendingEdits) return;
    ++_pendingEdits;
    [self notifyState];
    __block BOOL undone = NO;
    [self withDocument:^(SumiDoc *doc) { undone = sumi_mac_undo_mark(doc) != 0; } completion:^{
        --self->_pendingEdits;
        if (undone && self->_marks.count) {
            NSNumber *page = @(self->_marks.lastObject.page);
            [self->_marks removeLastObject];
            [self->_marksByPage[page] removeLastObject];
            if (!self->_marksByPage[page].count) [self->_marksByPage removeObjectForKey:page];
            self->_papers[page].needsDisplay = YES;
        }
        [self notifyState];
    }];
}
- (void)saveHighlightsToURL:(NSURL *)url completion:(void (^)(NSError *))done {
    __block NSError *error = readerError(NULL, @"The PDF is not open.");
    [self withDocument:^(SumiDoc *doc) {
        char *message = NULL;
        error = sumi_mac_save_marks(doc, url.fileSystemRepresentation, &message)
            ? nil : readerError(message, @"Could not save the annotated PDF.");
    } completion:^{
        if (!error) {
            self->_savedRevision = self->_marks.lastObject.revision;
            [self notifyState];
        }
        done(error);
    }];
}
- (void)withDocument:(void (^)(SumiDoc *))operation completion:(void (^)(void))done {
    SumiReader *reader = _reader;
    dispatch_async(reader.queue, ^{
        if (reader.doc) operation(reader.doc);
        dispatch_async(dispatch_get_main_queue(), done);
    });
}
@end
