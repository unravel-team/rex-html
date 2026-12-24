// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// C interface to an off-screen WKWebView. Call every function on the main
// thread. A function that waits runs the main run loop until WebKit answers.
#ifndef REX_HTML_RENDER_H
#define REX_HTML_RENDER_H

#include <stddef.h>

typedef struct rh_view rh_view;

// Create a web view of the given size in pixels. `script` runs in each page
// when its document is ready.
rh_view *rh_open(int width, int height, const char *script);
void rh_close(rh_view *view);

// The message of the last failure. The view owns the text.
const char *rh_error(rh_view *view);

// Load a local HTML file and wait for the load to end. 0 on success.
int rh_load(rh_view *view, const char *path, double timeout_seconds);

void rh_resize(rh_view *view, int width, int height);
void rh_zoom(rh_view *view, double zoom);

// Run `body` as the body of an async JavaScript function. `args_json` is a
// JSON object, or NULL. Its keys become the function arguments. The return
// value comes back as JSON text. The caller frees it with rh_free. NULL on
// failure.
char *rh_eval(rh_view *view, const char *body, const char *args_json);

// Write the rows y .. y+height of the view as a PNG of the view width.
// The caller frees *png with rh_free. 0 on success.
int rh_snapshot(rh_view *view, int y, int height, unsigned char **png, size_t *len);

// Decode a PNG to RGBA rows, top row first. The caller frees *rgba with
// rh_free. 0 on success.
int rh_png_decode(const unsigned char *png, size_t len, unsigned char **rgba, int *width, int *height);

// Run the main run loop for a while so that WebKit can do pending work.
void rh_pump(double seconds);

void rh_free(void *pointer);

#endif
