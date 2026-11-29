/* SPDX-License-Identifier: AGPL-3.0-only */
#ifndef SUMIPDF_MACOS_DOCUMENT_H
#define SUMIPDF_MACOS_DOCUMENT_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SumiDoc SumiDoc;
/* Return 1 and a malloc-allocated detached CMS, or 0 and a malloc-allocated
   UTF-8 error. The bridge frees both pointers after the callback. */
typedef int (*SumiSigner)(void *ctx, const uint8_t *a, size_t na, const uint8_t *b,
                          size_t nb, uint8_t **der, size_t *nder, char **error);

/* Serialize calls per document. Page indices are zero-based. Coordinates use
   fractions of the visible, rotated page, starting at its upper left. */
SumiDoc *sumi_mac_open(const char *path, char **err);
void sumi_mac_close(SumiDoc *doc);
uint32_t sumi_mac_pages(SumiDoc *doc);
double sumi_mac_ratio(SumiDoc *doc, uint32_t page, char **err);
uint8_t *sumi_mac_render(SumiDoc *doc, uint32_t page, uint32_t requested_width,
                         uint32_t *width, uint32_t *height, char **err);
/* Supply the actual width and height returned alongside the BGRA pixels. */
void sumi_mac_free_pixels(uint8_t *pixels, uint32_t width, uint32_t height);
char *sumi_mac_select(SumiDoc *doc, uint32_t page, double x0, double y0,
                      double x1, double y1, char **err);
char *sumi_mac_find(SumiDoc *doc, uint32_t page, const char *query, char **err);
int sumi_mac_add_mark(SumiDoc *doc, uint32_t page, double x0, double y0,
                      double x1, double y1, int color, char **err);
int sumi_mac_add_underline(SumiDoc *doc, uint32_t page, double x0, double y0,
                           double x1, double y1, int color, char **err);
int sumi_mac_undo_mark(SumiDoc *doc);
int sumi_mac_save_marks(SumiDoc *doc, const char *out, char **err);
char *sumi_mac_inspect(SumiDoc *doc, char **err);
int sumi_mac_sign(SumiDoc *doc, uint32_t page, double left, double top,
                  double right, double bottom, const char *field, const char *name,
                  const char *watermarkPath, const char *signatureImagePath,
                  SumiSigner signer, void *ctx, const char *out, char **err);
/* Release any non-NULL JSON or error string returned by the bridge. */
void sumi_mac_free_string(char *value);

#ifdef __cplusplus
}
#endif
#endif
