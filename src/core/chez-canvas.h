// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>
#import "chez-timing.h"

// The layout thread owns a frame until submission. The renderer takes
// only positioned glyph IDs, retained fonts, colors and backing pixels.
@interface CFTextFrame : NSObject
@property (nonatomic, copy) CFFrameTimer timer;
- (instancetype)initWithView:(NSView *)view visible:(NSRect)visible scale:(CGFloat)scale;
- (void)glyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions
         count:(NSInteger)count font:(NSFont *)font ink:(NSColor *)ink
          bold:(BOOL)bold italic:(BOOL)italic;
- (void)image:(NSImage *)image inRect:(NSRect)rect;
- (void)fill:(NSRect)rect color:(NSColor *)color above:(BOOL)above;
@end

typedef NS_ENUM (NSInteger, CFCursorStyle) {
  CFCursorBar, CFCursorBox, CFCursorHBar, CFCursorWideBar
};

// A nil packet draws directly into the current AppKit context.
void cf_draw_cursor (CFTextFrame *packet, NSRect rect, NSColor *ink,
                     CFCursorStyle style, CGFloat scale);

@interface CFMetalCanvas : NSObject
- (instancetype)initWithView:(NSView *)view visible:(NSRect)visible scale:(CGFloat)scale;
- (BOOL)matches:(NSView *)view visible:(NSRect)visible scale:(CGFloat)scale;
- (void)submit:(CFTextFrame *)frame visible:(NSRect)visible start:(CFTimeInterval)start;
- (void)detach;
@property (readonly) BOOL failed;
@property (readonly) NSDictionary *metrics;
@property (readonly) NSData *readback;
@end
