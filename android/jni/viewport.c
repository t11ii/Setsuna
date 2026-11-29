/* SPDX-License-Identifier: AGPL-3.0-only */
#include <jni.h>
#include "viewport.h"

static sv_viewport *viewport(jlong handle) {
    return (sv_viewport *)(intptr_t)handle;
}

JNIEXPORT jlong JNICALL Java_io_github_t11ii_setsuna_Viewport_create(
    JNIEnv *env, jclass type, jint pages, jint width, jint height, jfloat density, jdouble ratio) {
    (void)env;
    (void)type;
    return (jlong)(intptr_t)sv_create(pages, width, height, density, ratio);
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_dispose(
    JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    sv_dispose(viewport(handle));
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_resize(
    JNIEnv *env, jclass type, jlong handle, jint width, jint height) {
    (void)env;
    (void)type;
    sv_resize(viewport(handle), width, height);
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_setRatio(
    JNIEnv *env, jclass type, jlong handle, jint page, jdouble ratio) {
    (void)env;
    (void)type;
    sv_set_ratio(viewport(handle), page, ratio);
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_scrollBy(
    JNIEnv *env, jclass type, jlong handle, jdouble dx, jdouble dy) {
    (void)env;
    (void)type;
    sv_scroll_by(viewport(handle), dx, dy);
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_pinch(
    JNIEnv *env, jclass type, jlong handle, jdouble old_x, jdouble old_y,
    jdouble new_x, jdouble new_y, jdouble factor) {
    (void)env;
    (void)type;
    sv_pinch(viewport(handle), old_x, old_y, new_x, new_y, factor);
}

JNIEXPORT void JNICALL Java_io_github_t11ii_setsuna_Viewport_goTo(
    JNIEnv *env, jclass type, jlong handle, jint page) {
    (void)env;
    (void)type;
    sv_go_to(viewport(handle), page);
}

JNIEXPORT jint JNICALL Java_io_github_t11ii_setsuna_Viewport_page(
    JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    return sv_page(viewport(handle));
}

JNIEXPORT jdouble JNICALL Java_io_github_t11ii_setsuna_Viewport_zoom(
    JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    return sv_zoom(viewport(handle));
}

JNIEXPORT jlong JNICALL Java_io_github_t11ii_setsuna_Viewport_generation(
    JNIEnv *env, jclass type, jlong handle) {
    (void)env;
    (void)type;
    return (jlong)sv_generation(viewport(handle));
}

JNIEXPORT jintArray JNICALL Java_io_github_t11ii_setsuna_Viewport_plan(
    JNIEnv *env, jclass type, jlong handle) {
    (void)type;
    int32_t length = 0;
    const int32_t *values = sv_plan(viewport(handle), &length);
    jintArray plan = (*env)->NewIntArray(env, length);
    if (plan && length > 0) {
        (*env)->SetIntArrayRegion(env, plan, 0, length, (const jint *)values);
    }
    return plan;
}
