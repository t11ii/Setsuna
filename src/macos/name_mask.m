#import <CoreGraphics/CoreGraphics.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

static uint8_t *copyInk(CGContextRef context, uint32_t *outWidth, uint32_t *outHeight) {
    const uint8_t *pixels = CGBitmapContextGetData(context);
    size_t width = CGBitmapContextGetWidth(context), height = CGBitmapContextGetHeight(context);
    size_t stride = CGBitmapContextGetBytesPerRow(context);
    size_t left = width, right = 0, top = height, bottom = 0;
    for (size_t y = 0; y < height; ++y) {
        for (size_t x = 0; x < width; ++x) {
            if (pixels[y * stride + x]) {
                left = MIN(x, left);
                right = MAX(x + 1, right);
                top = MIN(y, top);
                bottom = MAX(y + 1, bottom);
            }
        }
    }
    if (top >= bottom || left >= right) return NULL;
    size_t row = right - left;
    uint8_t *coverage = malloc(row * (bottom - top));
    if (!coverage) return NULL;
    for (size_t y = top; y < bottom; ++y) {
        memcpy(coverage + (y - top) * row, pixels + y * stride + left, row);
    }
    *outWidth = (uint32_t)row;
    *outHeight = (uint32_t)(bottom - top);
    return coverage;
}

// The caller receives tightly cropped, top-down, 8-bit glyph coverage and owns it with free().
uint8_t *sumi_render_name_mask(const uint8_t *bytes, size_t length, uint32_t *width, uint32_t *height) {
    @autoreleasepool {
        *width = 0;
        *height = 0;
        NSString *name = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
        if (!name.length || name.length > 1024) return NULL;
        CGFloat em = fmax(8, fmin(120, 6656.0 / name.length));
        CTFontRef font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, em, CFSTR("ja"));
        if (!font) return NULL;
        NSDictionary *attrs = @{(__bridge id)kCTFontAttributeName: (__bridge id)font,
                                (__bridge id)kCTLanguageAttributeName: @"ja",
                                (__bridge id)kCTForegroundColorFromContextAttributeName: @YES};
        NSAttributedString *styled = [[NSAttributedString alloc] initWithString:name attributes:attrs];
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)styled);
        CFRelease(font);
        if (!line) return NULL;
        CGRect typographic = CTLineGetBoundsWithOptions(line, kCTLineBoundsIncludeLanguageExtents);
        CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
        CGRect bounds = CGRectIntegral(CGRectUnion(typographic, ink));
        CGFloat w = bounds.size.width + 6, h = bounds.size.height + 6;
        if (!isfinite(w) || !isfinite(h) || w <= 0 || h <= 0 || w > 32768 || h > 1024 || w * h > 8 * 1024 * 1024) {
            CFRelease(line);
            return NULL;
        }
        CGContextRef context = CGBitmapContextCreate(NULL, (size_t)w, (size_t)h, 8, 0, NULL,
                                                      (CGBitmapInfo)kCGImageAlphaOnly);
        if (!context) {
            CFRelease(line);
            return NULL;
        }
        CGContextClearRect(context, CGRectMake(0, 0, w, h));
        CGContextSetShouldAntialias(context, true);
        CGContextSetShouldSmoothFonts(context, false);
        CGContextSetGrayFillColor(context, 1, 1);
        CGContextSetTextMatrix(context, CGAffineTransformIdentity);
        CGContextSetTextPosition(context, 3 - bounds.origin.x, 3 - bounds.origin.y);
        CTLineDraw(line, context);
        CFRelease(line);
        uint8_t *coverage = copyInk(context, width, height);
        CGContextRelease(context);
        return coverage;
    }
}
