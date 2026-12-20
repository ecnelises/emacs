// SPDX-License-Identifier: GPL-3.0-or-later
#import "chez-metal.h"
#import "../nsmetal.h"
#include "jank.h"

// TextKit knows the actual fallback font, shaped glyph IDs and positions.
// Only copied geometry and retained CTFonts cross the queue boundary. An
// invalid run or any mismatch with the final BGRA pixels uses those pixels.
@interface CFMetalLayoutManager : NSLayoutManager
@property EmacsMetalRecorder *scene;
@property CGFloat scale;
@property NSPoint origin;
@end

@implementation CFMetalLayoutManager
- (void)showCGGlyphs:(const CGGlyph *)glyphs positions:(const CGPoint *)positions
               count:(NSInteger)count font:(NSFont *)font textMatrix:(CGAffineTransform)matrix
          attributes:(NSDictionary<NSAttributedStringKey, id> *)attributes
           inContext:(CGContextRef)context
{
  if (_scene)
    {
      CGContextSaveGState (context);
      CGContextSetShouldSmoothFonts (context, true);
      CGContextSetShouldSubpixelPositionFonts (context, true);
      CGContextSetShouldSubpixelQuantizeFonts (context, false);
    }
  [super showCGGlyphs:glyphs positions:positions count:count font:font
           textMatrix:matrix attributes:attributes inContext:context];
  if (_scene) CGContextRestoreGState (context);
  if (!_scene || !font || count <= 0) return;

  // Keep the size bounded and split at changes in baseline. Device space
  // uses top-down bitmap rows regardless of TextKit's current text matrix.
  struct emacs_scene_glyph batch[128];
  for (NSInteger first = 0; first < count && _scene.count < EMACS_MAX_REGIONS;)
    {
      NSUInteger n = 0;
      while (first < count && n < 128)
        {
          CGPoint p = CGContextConvertPointToDeviceSpace (context, positions[first]);
          if (n && round (p.y) != batch[0].baseline) break;
          ++first;
          if (!(p.x >= -64 && p.x <= 65536 && p.y >= 0 && p.y <= 65536)) break;
          int x = lround (p.x * EMACS_GLYPH_PHASES);
          int left = floor ((double)x / EMACS_GLYPH_PHASES);
          batch[n++] = (struct emacs_scene_glyph){
            glyphs[first - 1], x - left * EMACS_GLYPH_PHASES, left, lround (p.y)};
        }
      if (n)
        [_scene append:batch count:n font:(__bridge CTFontRef)font
                 scale:_scale ink:0 backdrop:(struct emacs_pixel_rect){0}];
    }
}

- (void)fillBackgroundRectArray:(const NSRect *)rects count:(NSUInteger)count
              forCharacterRange:(NSRange)range color:(NSColor *)color
{
  [super fillBackgroundRectArray:rects count:count forCharacterRange:range color:color];
  if (!_scene) return;
  CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
  for (NSUInteger i = 0; i < count; ++i)
    [_scene fill:NSOffsetRect (rects[i], -_origin.x, -_origin.y) color:color.CGColor
             kind:EMACS_FILL_BACKGROUND scale:_scale context:ctx];
}
@end

// One generation per pane and backing size. Rendering a complete scrolling
// document into its own texture would make memory scale with the file size.
@interface CFMetalViewport : NSObject
@property CALayer *owner;
@property EmacsMetalPresenter *presenter;
@property NSMutableArray *writers;
@property NSRect viewport;
@property CGFloat scale;
@property BOOL verify;
@end

@implementation CFMetalViewport
- (void)detach
{
  [_presenter detach];
  [_owner removeFromSuperlayer];
}
- (void)dealloc { [self detach]; }

- (IOSurfaceRef)writer:(size_t)width height:(size_t)height
{
  for (id entry in _writers)
    {
      IOSurfaceRef s = (__bridge IOSurfaceRef)entry;
      if (![_presenter ownsSurface:s] && !IOSurfaceIsInUse (s)) return s;
    }
  // Two queued pairs, one pending pair, and the current CPU writer.
  if (_writers.count >= 7) return NULL;
  IOSurfaceRef surface = [_presenter takeSpareSurface];
  if (!surface)
    surface = IOSurfaceCreate ((__bridge CFDictionaryRef)@{
      (__bridge id)kIOSurfaceWidth: @(width),
      (__bridge id)kIOSurfaceHeight: @(height),
      (__bridge id)kIOSurfaceBytesPerRow: @(IOSurfaceAlignProperty (kIOSurfaceBytesPerRow, width * 4)),
      (__bridge id)kIOSurfaceBytesPerElement: @4,
      (__bridge id)kIOSurfacePixelFormat: @((uint32_t)'BGRA')});
  if (surface) [_writers addObject:CFBridgingRelease (surface)];
  return surface;
}

// Never let TextKit or the recorder escape with a reference to the
// borrowed bitmap. Draw and release it synchronously on the main thread.
- (void)paint:(NSRect)rect view:(CFMetalTextView *)view context:(CGContextRef)ctx
        scene:(EmacsMetalRecorder *)scene
{
  CFMetalLayoutManager *manager = (CFMetalLayoutManager *)view.layoutManager;
  [NSGraphicsContext saveGraphicsState];
  @try
    {
      NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:ctx
                                                                               flipped:YES];
      CGContextTranslateCTM (ctx, 0, CGBitmapContextGetHeight (ctx));
      CGContextScaleCTM (ctx, _scale, -_scale);
      CGContextTranslateCTM (ctx, -_viewport.origin.x, -_viewport.origin.y);
      CGContextClipToRect (ctx, rect);
      CGContextSetAllowsFontSubpixelPositioning (ctx, true);
      CGContextSetShouldSubpixelPositionFonts (ctx, true);
      CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
      [view.backgroundColor setFill];
      NSRectFill (rect);
      manager.scale = _scale;
      manager.origin = _viewport.origin;
      manager.scene = scene;
      NSPoint origin = view.textContainerOrigin;
      NSRange glyphs = [manager glyphRangeForBoundingRect:NSOffsetRect (rect, -origin.x, -origin.y)
                                         inTextContainer:view.textContainer];
      [manager drawBackgroundForGlyphRange:glyphs atPoint:origin];
      [manager drawGlyphsForGlyphRange:glyphs atPoint:origin];
      CGContextFlush (ctx);
    }
  @finally
    {
      manager.scene = nil;
      [NSGraphicsContext restoreGraphicsState];
    }
}

- (BOOL)draw:(NSRect)dirty view:(CFMetalTextView *)view visible:(NSRect)visible
{
  uint64_t start = jank_clock ();
  size_t width = lround (NSWidth (visible) * _scale);
  size_t height = lround (NSHeight (visible) * _scale);
  // Bound IOSurface allocation even on pathological external display sizes.
  if (!width || !height || width > 16384 || height > 16384 || width * height > 16000000)
    return NO;
  if (!_writers) _writers = [NSMutableArray array];
  IOSurfaceRef writer = [self writer:width height:height];
  if (!writer || IOSurfaceLock (writer, 0, NULL) != kIOReturnSuccess) return NO;
  EmacsMetalRecorder *scene = [EmacsMetalRecorder new];
  struct emacs_scroll_plan scroll = {0};
  BOOL changed = NO;
  CGColorSpaceRef space = CGColorSpaceCreateWithName (kCGColorSpaceSRGB);
  CGContextRef bitmap = CGBitmapContextCreate (IOSurfaceGetBaseAddress (writer), width, height,
    8, IOSurfaceGetBytesPerRow (writer), space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  @try
    {
      if (!bitmap) return NO;
      if (!_presenter)
        {
          _owner = [CALayer layer];
          _owner.contentsScale = _scale;
          _owner.frame = visible;
          _presenter = [[EmacsMetalPresenter alloc] initWithParent:_owner surface:writer
                                                       colorSpace:space verify:_verify];
          if (!_presenter) return NO;
          [view.layer insertSublayer:_owner atIndex:0];
        }
      IOSurfaceRef old = _presenter.latestSurface;
      NSRect paint = visible;
      if (old && NSEqualRects (visible, _viewport))
        {
          NSRect clip = NSIntersectionRect (visible, NSIntegralRect (dirty));
          if (!NSIsEmptyRect (clip) && !NSEqualRects (clip, visible)
              && IOSurfaceLock (old, kIOSurfaceLockReadOnly, NULL) == kIOReturnSuccess)
            {
              [_presenter repair:writer defer:NO];
              IOSurfaceUnlock (old, kIOSurfaceLockReadOnly, NULL);
              paint = clip;
            }
        }
      else if (old && NSMinX (visible) == NSMinX (_viewport))
        {
          // Hint only. The C++ damage engine verifies every retained row
          // against the complete new image before a history blit is legal.
          long dy = lround ((NSMinY (visible) - NSMinY (_viewport)) * _scale);
          if (dy && labs (dy) < height)
            {
              scroll.count = 1;
              scroll.moves[0] = (struct emacs_scroll_blit){
                0, MAX (dy, 0), MAX (-dy, 0), width, height - labs (dy)};
            }
        }
      _viewport = visible;
      _owner.frame = visible;
      [self paint:paint view:view context:bitmap scene:scene];
      struct emacs_damage clips = {0};
      NSRect pixels = NSIntegralRect (CGContextConvertRectToDeviceSpace (bitmap, paint));
      uint64_t bands = emacs_damage_bands (height, NSMinY (pixels), NSMaxY (pixels));
      emacs_damage_clip (&clips, width, bands, NSMinX (pixels), NSMaxX (pixels));
      changed = [_presenter recordChanges:writer bands:bands clips:&clips
                                    scroll:&scroll trace:NULL after:0];
    }
  @finally
    {
      if (bitmap) CGContextRelease (bitmap);
      CGColorSpaceRelease (space);
      IOSurfaceUnlock (writer, 0, NULL);
    }
  if (changed)
    [_presenter submit:writer scene:[scene freeze] scroll:scroll drawStart:start];
  return YES;
}
@end

static int requested = -1;

@implementation CFMetalTextView
{
  CFMetalViewport *metal;
  BOOL enabled, verify;
  __weak NSClipView *clip;
}

+ (int)rendererMode
{
  if (requested < 0)
    {
      const char *option = getenv ("EMACS_COCOA_METAL");
      requested = option && !strcmp (option, "verify") ? 2 : option && !strcmp (option, "1");
    }
  return requested;
}

+ (void)setRendererMode:(int)mode
{
  if (mode >= 0 && mode <= 2) requested = mode;
}

- (void)applyRendererMode
{
  metal = nil;
  enabled = CFMetalTextView.rendererMode != 0;
  verify = CFMetalTextView.rendererMode == 2;
  if (enabled) self.wantsLayer = YES;
  self.needsDisplay = YES;
}

- (instancetype)initWithFrame:(NSRect)frame
{
  if ((self = [super initWithFrame:frame]))
    {
      // Set up the layout manager once, before the editor installs its
      // fold delegate and temporary attributes. A live renderer switch
      // must leave the TextKit object graph and selection untouched.
      [self.textContainer replaceLayoutManager:[CFMetalLayoutManager new]];
      [self applyRendererMode];
    }
  return self;
}

- (NSDictionary *)metalMetrics { return metal.presenter.metrics; }

- (void)viewDidMoveToSuperview
{
  [super viewDidMoveToSuperview];
  NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
  if (clip)
    [center removeObserver:self name:NSViewBoundsDidChangeNotification object:clip];
  clip = self.enclosingScrollView.contentView;
  if (clip)
    {
      clip.postsBoundsChangedNotifications = YES;
      [center addObserver:self selector:@selector(viewportMoved:)
                     name:NSViewBoundsDidChangeNotification object:clip];
    }
}

- (void)viewportMoved:(NSNotification *)note
{
  if (metal) [self setNeedsDisplayInRect:self.visibleRect];
}

- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  if (enabled) self.needsDisplay = YES;
}

- (void)viewWillMoveToWindow:(NSWindow *)window
{
  if (window != self.window) metal = nil;
  [super viewWillMoveToWindow:window];
}

- (void)drawRect:(NSRect)dirty
{
  if (!enabled || !NSGraphicsContext.currentContext.isDrawingToScreen)
    {
      [super drawRect:dirty];
      return;
    }
  CGFloat scale = self.window.backingScaleFactor;
  NSRect visible = [self convertRectFromBacking:NSIntegralRect ([self convertRectToBacking:self.visibleRect])];
  BOOL ready = !self.inLiveResize && !self.hasMarkedText && !NSIsEmptyRect (visible)
    && self.layer && self.drawsBackground && (scale == 1 || scale == 2)
    && [self.layoutManager isKindOfClass:CFMetalLayoutManager.class];
  BOOL drew = NO;
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  if (metal && (!ready || !NSEqualSizes (visible.size, metal.viewport.size)
                || scale != metal.scale || metal.owner.superlayer != self.layer))
    {
      metal = nil;
      [self setNeedsDisplayInRect:visible];
    }
  if (ready)
    {
      BOOL first = !metal;
      if (first)
        {
          metal = [CFMetalViewport new];
          metal.scale = scale;
          metal.verify = verify;
        }
      if (![metal draw:dirty view:self visible:visible])
        {
          enabled = NO;
          metal = nil;
          [self setNeedsDisplayInRect:visible];
        }
      else
        drew = !first;
    }
  [CATransaction commit];
  // Prime the backing during first drawable acquisition. TextKit stays
  // live for the native caret, hit testing, accessibility and marked text.
  if (!drew) [super drawRect:dirty];
}
@end
