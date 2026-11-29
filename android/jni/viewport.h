/* SPDX-License-Identifier: AGPL-3.0-only */
#ifndef SETSUNA_VIEWPORT_H
#define SETSUNA_VIEWPORT_H

#include <stdint.h>

typedef struct sv_viewport sv_viewport;

sv_viewport *sv_create(int32_t pages, int32_t width, int32_t height, float density, double first_ratio);
void sv_dispose(sv_viewport *view);
void sv_resize(sv_viewport *view, int32_t width, int32_t height);
void sv_set_ratio(sv_viewport *view, int32_t page, double width_over_height);
void sv_scroll_by(sv_viewport *view, double dx, double dy);
void sv_pinch(sv_viewport *view, double old_x, double old_y, double new_x, double new_y, double factor);
void sv_go_to(sv_viewport *view, int32_t page);
int32_t sv_page(const sv_viewport *view);
double sv_zoom(const sv_viewport *view);
uint64_t sv_generation(const sv_viewport *view);
/* The caller copies length integers before the next call on this handle. */
const int32_t *sv_plan(sv_viewport *view, int32_t *length);

#endif
