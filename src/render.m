// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Unravel.tech, Vedang Manerikar
//
// The only Objective-C file. WebKit has no C interface, so this file wraps
// an off-screen WKWebView in the plain C functions of render.h.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <WebKit/WebKit.h>
#include "render.h"

// A snapshot taller than this is taken in pieces and joined.
static const int piece_rows = 2048;
static const double wait_seconds = 20.0;

@interface RHView : NSObject <WKNavigationDelegate>
@property(strong) WKWebView *web;
@property(copy) NSString *error;
@property BOOL done;
@property BOOL failed;
@end

@implementation RHView
- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
  self.done = YES;
}
- (void)webView:(WKWebView *)webView
    didFailNavigation:(WKNavigation *)navigation
            withError:(NSError *)error {
  [self fail:error.localizedDescription];
}
- (void)webView:(WKWebView *)webView
    didFailProvisionalNavigation:(WKNavigation *)navigation
                       withError:(NSError *)error {
  [self fail:error.localizedDescription];
}
- (void)webViewWebContentProcessDidTerminate:(WKWebView *)webView {
  [self fail:@"the WebKit content process stopped"];
}
- (void)fail:(NSString *)message {
  self.error = message;
  self.failed = YES;
  self.done = YES;
}
// Run the main run loop until a callback sets `done`, or until the deadline.
- (BOOL)wait:(double)seconds {
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
  while (!self.done && [deadline timeIntervalSinceNow] > 0) {
    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
  }
  if (!self.done) [self fail:@"WebKit did not answer in time"];
  return !self.failed;
}
- (void)begin {
  self.done = NO;
  self.failed = NO;
}
@end

static RHView *view_of(rh_view *view) { return (__bridge RHView *)(void *)view; }

rh_view *rh_open(int width, int height, const char *script) {
  @autoreleasepool {
    [NSApplication sharedApplication];
    // No Dock icon and no menu bar: the program stays a terminal tool.
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    WKWebViewConfiguration *config = [[WKWebViewConfiguration alloc] init];
    if (script) {
      WKUserScript *user = [[WKUserScript alloc] initWithSource:[NSString stringWithUTF8String:script]
                                                  injectionTime:WKUserScriptInjectionTimeAtDocumentEnd
                                               forMainFrameOnly:YES];
      [config.userContentController addUserScript:user];
    }
    RHView *v = [[RHView alloc] init];
    v.web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, width, height) configuration:config];
    v.web.navigationDelegate = v;
    return (rh_view *)(__bridge_retained void *)v;
  }
}

void rh_close(rh_view *view) {
  @autoreleasepool {
    RHView *v = (__bridge_transfer RHView *)(void *)view;
    v.web.navigationDelegate = nil;
    v.web = nil;
  }
}

const char *rh_error(rh_view *view) {
  NSString *error = view_of(view).error;
  return error ? error.UTF8String : "unknown error";
}

int rh_load(rh_view *view, const char *path, double timeout_seconds) {
  @autoreleasepool {
    RHView *v = view_of(view);
    NSURL *url = [NSURL fileURLWithPath:[NSString stringWithUTF8String:path]];
    [v begin];
    // The page can read its own folder, for its images, styles and scripts.
    [v.web loadFileURL:url allowingReadAccessToURL:[url URLByDeletingLastPathComponent]];
    return [v wait:timeout_seconds] ? 0 : 1;
  }
}

void rh_resize(rh_view *view, int width, int height) {
  @autoreleasepool {
    [view_of(view).web setFrameSize:NSMakeSize(width, height)];
  }
}

void rh_zoom(rh_view *view, double zoom) {
  @autoreleasepool {
    view_of(view).web.pageZoom = zoom;
  }
}

char *rh_eval(rh_view *view, const char *body, const char *args_json) {
  @autoreleasepool {
    RHView *v = view_of(view);
    NSDictionary *args = @{};
    if (args_json) {
      NSData *data = [NSData dataWithBytes:args_json length:strlen(args_json)];
      id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
      if (![parsed isKindOfClass:[NSDictionary class]]) {
        v.error = @"JavaScript arguments are not a JSON object";
        return NULL;
      }
      args = parsed;
    }
    __block id result = nil;
    [v begin];
    [v.web callAsyncJavaScript:[NSString stringWithUTF8String:body]
                     arguments:args
                       inFrame:nil
                inContentWorld:WKContentWorld.pageWorld
             completionHandler:^(id value, NSError *error) {
               if (error) {
                 [v fail:error.localizedDescription];
               } else {
                 result = value ?: [NSNull null];
                 v.done = YES;
               }
             }];
    if (![v wait:wait_seconds]) return NULL;
    NSData *json = [NSJSONSerialization dataWithJSONObject:result
                                                   options:NSJSONWritingFragmentsAllowed
                                                     error:nil];
    if (!json) {
      v.error = @"JavaScript returned a value that is not JSON";
      return NULL;
    }
    char *out = malloc(json.length + 1);
    memcpy(out, json.bytes, json.length);
    out[json.length] = 0;
    return out;
  }
}

static CGContextRef bitmap(int width, int height) {
  CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
  CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, (size_t)width * 4, space,
                                           kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
  CGColorSpaceRelease(space);
  return ctx;
}

int rh_snapshot(rh_view *view, int y, int height, unsigned char **png, size_t *len) {
  @autoreleasepool {
    RHView *v = view_of(view);
    int width = (int)v.web.frame.size.width;
    if (width <= 0 || height <= 0) {
      v.error = @"the snapshot area is empty";
      return 1;
    }
    CGContextRef ctx = bitmap(width, height);
    if (!ctx) {
      v.error = @"the page is too large to draw";
      return 1;
    }
    CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
    CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
    // Rows below the end of the view stay white.
    int available = MIN(height, (int)v.web.frame.size.height - y);
    for (int done = 0; done < available; done += piece_rows) {
      int rows = MIN(piece_rows, available - done);
      WKSnapshotConfiguration *config = [[WKSnapshotConfiguration alloc] init];
      config.rect = NSMakeRect(0, y + done, width, rows);
      config.snapshotWidth = @(width);
      __block NSImage *image = nil;
      [v begin];
      [v.web takeSnapshotWithConfiguration:config
                         completionHandler:^(NSImage *snapshot, NSError *error) {
                           if (error) {
                             [v fail:error.localizedDescription];
                           } else {
                             image = snapshot;
                             v.done = YES;
                           }
                         }];
      if (![v wait:wait_seconds]) {
        CGContextRelease(ctx);
        return 1;
      }
      CGImageRef piece = [image CGImageForProposedRect:NULL context:nil hints:nil];
      // Quartz counts rows from the bottom. The page counts from the top.
      CGContextDrawImage(ctx, CGRectMake(0, height - done - rows, width, rows), piece);
    }
    CGImageRef whole = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef dest =
        CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(dest, whole, NULL);
    BOOL ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CGImageRelease(whole);
    if (!ok) {
      v.error = @"cannot encode the PNG";
      return 1;
    }
    *png = malloc(data.length);
    memcpy(*png, data.bytes, data.length);
    *len = data.length;
    return 0;
  }
}

int rh_png_decode(const unsigned char *png, size_t len, unsigned char **rgba, int *width, int *height) {
  @autoreleasepool {
    NSData *data = [NSData dataWithBytesNoCopy:(void *)png length:len freeWhenDone:NO];
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return 1;
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, NULL);
    CFRelease(source);
    if (!image) return 1;
    int w = (int)CGImageGetWidth(image), h = (int)CGImageGetHeight(image);
    CGContextRef ctx = bitmap(w, h);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
    CGImageRelease(image);
    *rgba = malloc((size_t)w * h * 4);
    memcpy(*rgba, CGBitmapContextGetData(ctx), (size_t)w * h * 4);
    CGContextRelease(ctx);
    *width = w;
    *height = h;
    return 0;
  }
}

void rh_pump(double seconds) {
  @autoreleasepool {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:seconds];
    do {
      [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                               beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    } while ([deadline timeIntervalSinceNow] > 0);
  }
}

void rh_free(void *pointer) { free(pointer); }
