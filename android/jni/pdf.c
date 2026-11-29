#include <android/bitmap.h>
#include <jni.h>
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include <mupdf/fitz.h>
#include <mupdf/pdf.h>

#define JNI_PDF(name) Java_io_github_t11ii_setsuna_NativePdf_##name
#define HANDLE(type, value) ((type *)(intptr_t)(value))

typedef struct {
    int number;
    fz_rect bounds;
    fz_display_list *list;
} PageDrawing;

typedef struct {
    FILE *file;
    fz_context *ctx;
    pdf_document *pdf;
    int count;
    PageDrawing recent[2];
} Document;

static void io_error(JNIEnv *env, const char *message)
{
    jclass cls = (*env)->FindClass(env, "java/io/IOException");
    if (cls) (*env)->ThrowNew(env, cls, message);
}

static void close_document(Document *doc)
{
    if (!doc) return;
    if (doc->ctx) {
        for (unsigned i = 0; i < 2; ++i)
            fz_drop_display_list(doc->ctx, doc->recent[i].list);
        pdf_drop_document(doc->ctx, doc->pdf);
        fz_drop_context(doc->ctx);
    }
    if (doc->file) fclose(doc->file);
    free(doc);
}

JNIEXPORT jlong JNICALL JNI_PDF(open)(JNIEnv *env, jclass cls, jint fd)
{
    Document *doc = calloc(1, sizeof *doc);
    if (!doc) { io_error(env, "Insufficient memory to open PDF."); return 0; }
    int owned = dup(fd);
    if (owned >= 0) doc->file = fdopen(owned, "rb");
    if (owned >= 0 && !doc->file) close(owned);
    if (!doc->file || fseeko(doc->file, 0, SEEK_SET) != 0) {
        io_error(env, "The PDF descriptor is not seekable.");
        close_document(doc);
        return 0;
    }
    fz_context *ctx = doc->ctx = fz_new_context(NULL, NULL, 32u << 20);
    if (!ctx) {
        io_error(env, "Insufficient memory to start MuPDF.");
        close_document(doc);
        return 0;
    }
    fz_stream *stream = NULL;
    fz_var(stream);
    fz_try(ctx) {
        stream = fz_open_file_ptr_no_close(ctx, doc->file);
        doc->pdf = pdf_open_document_with_stream(ctx, stream);
        if (pdf_needs_password(ctx, doc->pdf))
            fz_throw(ctx, FZ_ERROR_UNSUPPORTED, "This PDF requires a password.");
        doc->count = pdf_count_pages(ctx, doc->pdf);
        if (!doc->count) fz_throw(ctx, FZ_ERROR_FORMAT, "This PDF has no pages.");
    }
    fz_always(ctx) fz_drop_stream(ctx, stream);
    fz_catch(ctx) {
        io_error(env, fz_convert_error(ctx, NULL));
        close_document(doc);
        return 0;
    }
    return (jlong)(intptr_t)doc;
}

JNIEXPORT jint JNICALL JNI_PDF(count)(JNIEnv *env, jclass cls, jlong handle)
{
    Document *doc = HANDLE(Document, handle);
    return doc ? doc->count : 0;
}

static fz_rect bounds_of(fz_context *ctx, pdf_page *page)
{
    fz_rect b = pdf_bound_page(ctx, page, FZ_CROP_BOX);
    if (!isfinite(b.x1 - b.x0) || !isfinite(b.y1 - b.y0) || b.x1 <= b.x0 || b.y1 <= b.y0)
        fz_throw(ctx, FZ_ERROR_FORMAT, "Invalid PDF page dimensions.");
    return b;
}

JNIEXPORT jdouble JNICALL JNI_PDF(ratio)(JNIEnv *env, jclass cls, jlong handle, jint number)
{
    Document *doc = HANDLE(Document, handle);
    if (!doc || number < 0 || number >= doc->count) { io_error(env, "Invalid PDF page."); return 0; }
    fz_context *ctx = doc->ctx;
    pdf_page *page = NULL;
    fz_rect b;
    fz_var(page);
    fz_try(ctx) {
        page = pdf_load_page(ctx, doc->pdf, number);
        b = bounds_of(ctx, page);
    }
    fz_always(ctx) pdf_drop_page(ctx, page);
    fz_catch(ctx) { io_error(env, fz_convert_error(ctx, NULL)); return 0; }
    return ((double)b.x1 - b.x0) / ((double)b.y1 - b.y0);
}

JNIEXPORT void JNICALL JNI_PDF(close)(JNIEnv *env, jclass cls, jlong handle)
{
    close_document(HANDLE(Document, handle));
}

JNIEXPORT jlong JNICALL JNI_PDF(cookie)(JNIEnv *env, jclass cls)
{
    fz_cookie *cookie = calloc(1, sizeof *cookie);
    if (!cookie) {
        jclass error = (*env)->FindClass(env, "java/lang/OutOfMemoryError");
        if (error) (*env)->ThrowNew(env, error, "MuPDF cancellation cookie");
    }
    return (jlong)(intptr_t)cookie;
}

JNIEXPORT void JNICALL JNI_PDF(cancel)(JNIEnv *env, jclass cls, jlong handle)
{
    fz_cookie *cookie = HANDLE(fz_cookie, handle);
    if (cookie) __atomic_store_n(&cookie->abort, 1, __ATOMIC_RELAXED);
}

JNIEXPORT void JNICALL JNI_PDF(freeCookie)(JNIEnv *env, jclass cls, jlong handle)
{
    free(HANDLE(fz_cookie, handle));
}

static int cancelled(fz_cookie *cookie)
{
    return __atomic_load_n(&cookie->abort, __ATOMIC_RELAXED);
}

/* This cache belongs to the document worker. Partial display lists are never published. */
static PageDrawing *drawing_for(Document *doc, int number, fz_cookie *cookie)
{
    fz_context *ctx = doc->ctx;
    for (unsigned i = 0; i < 2; ++i) {
        if (doc->recent[i].list && doc->recent[i].number == number) {
            PageDrawing hit = doc->recent[i];
            doc->recent[i] = doc->recent[0];
            doc->recent[0] = hit;
            return &doc->recent[0];
        }
    }
    pdf_page *page = NULL;
    fz_device *dev = NULL;
    fz_display_list *list = NULL;
    fz_rect bounds;
    fz_var(page); fz_var(dev); fz_var(list);
    fz_try(ctx) {
        page = pdf_load_page(ctx, doc->pdf, number);
        bounds = bounds_of(ctx, page);
        list = fz_new_display_list(ctx, bounds);
        dev = fz_new_list_device(ctx, list);
        pdf_run_page(ctx, page, dev, fz_identity, cookie);
        fz_close_device(ctx, dev);
    }
    fz_always(ctx) {
        fz_drop_device(ctx, dev);
        pdf_drop_page(ctx, page);
    }
    fz_catch(ctx) { fz_drop_display_list(ctx, list); fz_rethrow(ctx); }
    if (cancelled(cookie)) { fz_drop_display_list(ctx, list); return NULL; }
    fz_drop_display_list(ctx, doc->recent[1].list);
    doc->recent[1] = doc->recent[0];
    doc->recent[0] = (PageDrawing){ number, bounds, list };
    return &doc->recent[0];
}

JNIEXPORT jboolean JNICALL JNI_PDF(render)(JNIEnv *env, jclass cls, jlong handle, jint number,
    jint full_width, jint full_height, jint crop_x, jint crop_y, jobject bitmap, jlong cookie_handle)
{
    Document *doc = HANDLE(Document, handle);
    fz_cookie *cookie = HANDLE(fz_cookie, cookie_handle);
    AndroidBitmapInfo info;
    if (!doc || !cookie || number < 0 || number >= doc->count || !bitmap ||
        AndroidBitmap_getInfo(env, bitmap, &info) != ANDROID_BITMAP_RESULT_SUCCESS ||
        info.format != ANDROID_BITMAP_FORMAT_RGBA_8888 || !info.width || !info.height ||
        info.stride > INT_MAX || (uint64_t)info.width * 4 > info.stride ||
        crop_x < 0 || crop_y < 0 || (int64_t)crop_x + info.width > full_width ||
        (int64_t)crop_y + info.height > full_height) {
        io_error(env, "Invalid PDF rendering region.");
        return JNI_FALSE;
    }
    if (cancelled(cookie)) return JNI_FALSE;
    fz_context *ctx = doc->ctx;
    fz_pixmap *pix = NULL;
    fz_device *dev = NULL;
    void *pixels = NULL;
    fz_var(dev); fz_var(pix); fz_var(pixels);
    fz_try(ctx) {
        PageDrawing *drawing = drawing_for(doc, number, cookie);
        if (drawing && !cancelled(cookie)) {
            if (AndroidBitmap_lockPixels(env, bitmap, &pixels) != ANDROID_BITMAP_RESULT_SUCCESS)
                fz_throw(ctx, FZ_ERROR_GENERIC, "Could not access the Android bitmap.");
            pix = fz_new_pixmap_with_data(ctx, fz_device_rgb(ctx), info.width, info.height,
                NULL, 1, info.stride, pixels);
            fz_clear_pixmap_with_value(ctx, pix, 255);
            dev = fz_new_draw_device(ctx, fz_identity, pix);
            fz_rect b = drawing->bounds;
            float sx = full_width / (b.x1 - b.x0), sy = full_height / (b.y1 - b.y0);
            fz_matrix matrix = { sx, 0, 0, sy, -b.x0 * sx - crop_x, -b.y0 * sy - crop_y };
            fz_rect clip = { 0, 0, info.width, info.height };
            fz_run_display_list(ctx, drawing->list, dev, matrix, clip, cookie);
            fz_close_device(ctx, dev);
        }
    }
    fz_always(ctx) {
        fz_drop_device(ctx, dev);
        fz_drop_pixmap(ctx, pix);
        if (pixels) AndroidBitmap_unlockPixels(env, bitmap);
    }
    fz_catch(ctx) {
        const char *message = fz_convert_error(ctx, NULL);
        if (!cancelled(cookie)) io_error(env, message);
        return JNI_FALSE;
    }
    return !cancelled(cookie);
}
