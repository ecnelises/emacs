// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the public NSTextInputClient protocol while AppKit is running.
// This module is loaded only by the isolated graphical test process.
#import <Cocoa/Cocoa.h>
#import <IOSurface/IOSurface.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/CAMetalLayer.h>
#include <emacs-module.h>
#include <string.h>

int plugin_is_GPL_compatible;
static const char *result;

static const char *
check_composition (id<NSTextInputClient> view)
{
  NSRange initial = [view selectedRange];
  if (!NSEqualRanges (initial, NSMakeRange (1, 1)))
    return "unexpected starting selection";

  [view setMarkedText:@"中😺" selectedRange:NSMakeRange (1, 2)
      replacementRange:NSMakeRange (NSNotFound, 0)];
  if (![view hasMarkedText]
      || !NSEqualRanges ([view markedRange], NSMakeRange (1, 3))
      || !NSEqualRanges ([view selectedRange], NSMakeRange (2, 2)))
    return "marked selection";

  NSRange actual;
  NSRect caret = [view firstRectForCharacterRange:NSMakeRange (0, 1000000)
                                      actualRange:&actual];
  if (!NSEqualRanges (actual, NSMakeRange (2, 0))
      || NSWidth (caret) != 1 || NSHeight (caret) <= 0
      || !NSEqualRects (caret, [view firstRectForCharacterRange:NSMakeRange (2, 0)
                                                    actualRange:NULL]))
    return "candidate window anchor";

  NSAttributedString *text
    = [view attributedSubstringForProposedRange:NSMakeRange (0, 20)
                                    actualRange:&actual];
  if (![[text string] isEqualToString:@"A中😺B"]
      || !NSEqualRanges (actual, NSMakeRange (0, 5)))
    return "virtual composition";
  if (![[((NSView *)view) accessibilityValue] isEqual:@"A旧B"])
    return "composition exposed as committed text";

  text = [view attributedSubstringForProposedRange:NSMakeRange (3, 2)
                                       actualRange:&actual];
  if (![[text string] isEqualToString:@"😺B"]
      || !NSEqualRanges (actual, NSMakeRange (2, 3)))
    return "low surrogate and suffix";

  text = [view attributedSubstringForProposedRange:NSMakeRange (0, 3)
                                       actualRange:NULL];
  if (![[text string] isEqualToString:@"A中😺"])
    return "prefix and high surrogate";

  [view setMarkedText:@"中😺" selectedRange:NSMakeRange (2, 0)
      replacementRange:NSMakeRange (NSNotFound, 0)];
  if (!NSEqualRanges ([view selectedRange], NSMakeRange (2, 0)))
    return "caret between surrogate units";

  [view setMarkedText:@"中😺" selectedRange:NSMakeRange (2, NSUIntegerMax)
      replacementRange:NSMakeRange (NSNotFound, 0)];
  if (!NSEqualRanges ([view selectedRange], NSMakeRange (2, 2)))
    return "oversized marked selection";

  [view unmarkText];
  if ([view hasMarkedText] || [view markedRange].location != NSNotFound
      || !NSEqualRanges ([view selectedRange], initial))
    return "selection after unmark";
  return "ok";
}

static const char *
check_accessibility (NSView *view, bool hidden)
{
  if (![view isAccessibilityElement]
      || ![[view accessibilityRole] isEqual:NSAccessibilityTextAreaRole])
    return "missing text area";
  if ([view isAccessibilitySelectorAllowed:@selector(setAccessibilityValue:)]
      || [view isAccessibilitySelectorAllowed:@selector(setAccessibilitySelectedText:)]
      || [view isAccessibilitySelectorAllowed:@selector(setAccessibilitySelectedTextRange:)])
    return "writable text";
  if (hidden)
    {
      if ([[view accessibilityValue] length] || [[view accessibilitySelectedText] length]
          || [view accessibilityNumberOfCharacters]
          || [view accessibilitySelectedTextRange].location != NSNotFound
          || [[view accessibilitySelectedTextRanges] count]
          || [view accessibilityStringForRange:NSMakeRange (0, 1)]
          || [view accessibilityLineForIndex:0] != NSNotFound
          || [view accessibilityRangeForLine:0].location != NSNotFound
          || [view accessibilityInsertionPointLineNumber] != NSNotFound)
        return "private text metadata";
      return "ok";
    }
  if (![[view accessibilityValue] isEqual:@"😀\n中e\u0301\n"]
      || [view accessibilityNumberOfCharacters] != 7
      || ![[view accessibilitySelectedText] isEqual:@"😀\n中"]
      || !NSEqualRanges ([view accessibilitySelectedTextRange], NSMakeRange (0, 4))
      || ![[view accessibilitySelectedTextRanges]
            isEqual:@[[NSValue valueWithRange:NSMakeRange (0, 4)]]])
    return "text selection";
  if (![[view accessibilityStringForRange:NSMakeRange (0, 6)] isEqual:@"😀\n中e\u0301"]
      || ![[view accessibilityStringForRange:NSMakeRange (7, 0)] isEqual:@""]
      || [view accessibilityStringForRange:NSMakeRange (1, 2)]
      || [view accessibilityStringForRange:NSMakeRange (0, 1)]
      || [view accessibilityStringForRange:NSMakeRange (8, 0)]
      || [view accessibilityStringForRange:NSMakeRange (2, NSUIntegerMax)])
    return "text range";
  if ([view accessibilityInsertionPointLineNumber] != 1
      || [view accessibilityLineForIndex:1] != 0
      || [view accessibilityLineForIndex:2] != 0
      || [view accessibilityLineForIndex:3] != 1
      || [view accessibilityLineForIndex:7] != 2
      || [view accessibilityLineForIndex:8] != NSNotFound
      || [view accessibilityLineForIndex:-1] != NSNotFound
      || !NSEqualRanges ([view accessibilityRangeForLine:0], NSMakeRange (0, 3))
      || !NSEqualRanges ([view accessibilityRangeForLine:1], NSMakeRange (3, 4))
      || !NSEqualRanges ([view accessibilityRangeForLine:2], NSMakeRange (7, 0))
      || [view accessibilityRangeForLine:3].location != NSNotFound
      || [view accessibilityRangeForLine:-1].location != NSNotFound)
    return "line mapping";
  /* Exercise named attributes as well as the modern protocol.  */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  if (![[view accessibilityAttributeNames] containsObject:NSAccessibilitySelectedTextRangeAttribute]
      || ![[view accessibilityParameterizedAttributeNames]
            containsObject:NSAccessibilityRangeForLineParameterizedAttribute]
      || ![[view accessibilityAttributeValue:NSAccessibilityRangeForLineParameterizedAttribute
                                forParameter:@1]
            isEqual:[NSValue valueWithRange:NSMakeRange (3, 4)]]
      || ![[view accessibilityAttributeValue:NSAccessibilityLineForIndexParameterizedAttribute
                                forParameter:@7] isEqual:@2]
      || [view accessibilityAttributeValue:NSAccessibilityStringForRangeParameterizedAttribute
                               forParameter:@1]
      || [view accessibilityIsAttributeSettable:NSAccessibilitySelectedTextAttribute]
      || [view accessibilityIsAttributeSettable:NSAccessibilityValueAttribute]
      || ![[view accessibilityAttributeValue:NSAccessibilitySelectedTextAttribute]
         isEqual:@"😀\n中"]
      || ![[view accessibilityAttributeValue:NSAccessibilityNumberOfCharactersAttribute]
            isEqual:@7]
      || ![[view accessibilityAttributeValue:NSAccessibilityStringForRangeParameterizedAttribute
                                forParameter:[NSValue valueWithRange:NSMakeRange (3, 3)]]
            isEqual:@"中e\u0301"])
    return "AppKit attribute bridge";
#pragma clang diagnostic pop
  return "ok";
}

// NSEvent's public constructors cannot specify fractional scroll phases.
// Supply only the selectors consumed by the real scrollWheel: handler.
@interface CoreScrollSample : NSObject <NSCopying>
@property NSEventPhase phase;
@property NSEventPhase momentumPhase;
@property CGFloat scrollingDeltaY;
@end

@implementation CoreScrollSample
- (NSEventType)type { return NSEventTypeScrollWheel; }
- (NSEventModifierFlags)modifierFlags { return 0; }
- (NSTimeInterval)timestamp { return 42; }
- (BOOL)hasPreciseScrollingDeltas { return YES; }
- (CGFloat)scrollingDeltaX { return 0; }
- (NSPoint)locationInWindow { return NSMakePoint (100, 100); }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
@end

static void
send_scroll (NSView *view, CGFloat delta)
{
  for (int i = 0; i < 10; ++i)
    {
      CoreScrollSample *sample = [CoreScrollSample new];
      NSEventPhase phase = i % 5 == 0 ? NSEventPhaseBegan
        : i % 5 == 4 ? NSEventPhaseEnded : NSEventPhaseChanged;
      if (i < 5)
        sample.phase = phase;
      else
        sample.momentumPhase = phase;
      sample.scrollingDeltaY = i % 5 == 4 ? 0 : delta;
      [view scrollWheel:(NSEvent *)sample];
      [sample release];
    }
}

enum input_action { composition, preview, commit, direct, invalid, partial, cancel, ax, ax_private, ax_lines, wheel, wheel_reverse };

static const char *
check_replacement (id<NSTextInputClient> view, enum input_action action)
{
  NSRange implicit = NSMakeRange (NSNotFound, 0);
  switch (action)
    {
    case wheel:
    case wheel_reverse:
      send_scroll ((NSView *)view, action == wheel ? -.5 : .5);
      break;
    case ax_lines:
      {
        NSView *area = (NSView *)view;
        for (int trial = 0; trial < 5; ++trial)
          {
            CFAbsoluteTime start = CFAbsoluteTimeGetCurrent ();
            for (int i = 0; i < 4096; ++i)
              {
                NSInteger line = (i * 7919) % 32768;
                NSRange span = [area accessibilityRangeForLine:line];
                if (!NSEqualRanges (span, NSMakeRange (line * 4, 4))
                    || [area accessibilityLineForIndex:line * 4 + 2] != line)
                  return "large document line mapping";
              }
            fprintf (stderr, "AX line pairs 4096 %.3f ms\n",
                     1000 * (CFAbsoluteTimeGetCurrent () - start));
          }
        if (!NSEqualRanges ([area accessibilityRangeForLine:32768],
                            NSMakeRange (131072, 0))
            || [area accessibilityRangeForLine:32769].location != NSNotFound)
          return "trailing empty line";
        return "ok";
      }
    case ax:
    case ax_private:
      return check_accessibility ((NSView *)view, action == ax_private);
    case preview:
      [view setMarkedText:@"中😺文" selectedRange:NSMakeRange (1, 2)
          replacementRange:NSMakeRange (1, 3)];
      if (!NSEqualRanges ([view markedRange], NSMakeRange (1, 4))
          || !NSEqualRanges ([view selectedRange], NSMakeRange (2, 2)))
        return "wrong explicit preview range";
      if (![[[view attributedSubstringForProposedRange:NSMakeRange (0, 10)
                                          actualRange:NULL] string]
            isEqualToString:@"A中😺文B"])
        return "wrong preview document";
      break;
    case commit:
      if (![view hasMarkedText])
        return "lost composition";
      [view insertText:@"新文" replacementRange:implicit];
      break;
    case direct:
      [view insertText:@"新文" replacementRange:NSMakeRange (1, 3)];
      break;
    case invalid:
      [view insertText:@"bad" replacementRange:NSMakeRange (2, 1)];
      [view insertText:@"bad" replacementRange:NSMakeRange (1, 1)];
      [view insertText:@"bad" replacementRange:NSMakeRange (9, 1)];
      [view insertText:@"bad" replacementRange:NSMakeRange (1, NSUIntegerMax)];
      break;
    case partial:
      [view insertText:@"新" replacementRange:NSMakeRange (2, 2)];
      break;
    case cancel:
      [view unmarkText];
      break;
    case composition:
      return check_composition (view);
    }
  return "ok";
}

static emacs_value
probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  if (nargs && env->is_not_nil (env, args[0]))
    {
      enum input_action action = composition;
      const char *names[] = { "composition", "preview", "commit", "direct",
                              "invalid", "partial", "cancel", "ax", "ax-private", "ax-lines", "wheel", "wheel-reverse" };
      for (int i = 0; i <= wheel_reverse; ++i)
        if (env->eq (env, args[0], env->intern (env, names[i])))
          action = i;
      result = NULL;
      [NSTimer scheduledTimerWithTimeInterval:0.001 repeats:NO
        block:^(NSTimer *timer) {
          // At startup AppKit need not have designated a main window yet.
          id view = nil;
          for (NSWindow *window in [NSApp windows])
            if ([[window delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
              {
                view = [window delegate];
                break;
              }
          if (![view conformsToProtocol:@protocol (NSTextInputClient)])
            {
              result = "no input client";
              return;
            }
          @try
            {
              result = check_replacement (view, action);
            }
          @finally
            {
              if (action != preview && [view hasMarkedText])
                [view unmarkText];
            }
        }];
    }
  return result ? env->make_string (env, result, strlen (result))
                : env->intern (env, "nil");
}

@protocol CoreMetalVerification
- (dispatch_queue_t)verificationQueue;
@end

@protocol CoreBitmapLayer
- (id<CoreMetalVerification>)metalPresenter;
- (instancetype)initWithDoubleBuffered:(bool)flag;
- (CGContextRef)getContext;
- (CGContextRef)getTrackedContext;
- (void)noteWrite:(NSRect)rect;
- (BOOL)scrollSurface:(NSRect)source to:(NSPoint)dest;
- (void)finishRepair;
- (NSArray *)metalStatus;
- (void)releaseSurfaces;
- (void)display;
@end

/* AppKit can report an unoccluded window on a sleeping screen.
   Preserve the raw occlusion and power flags in display-state.  */
static int
screen_asleep (NSScreen *screen)
{
  NSNumber *number = [[screen deviceDescription] objectForKey:@"NSScreenNumber"];
  return number ? (int) CGDisplayIsAsleep ([number unsignedIntValue]) : -1;
}

static BOOL
display_visible (NSWindow *window)
{
  return ([window occlusionState] & NSWindowOcclusionStateVisible)
    && screen_asleep (window.screen) != 1;
}

/* Force a burst without pumping the main run loop.  The renderer
   must keep the newest pending image and protect every GPU reader.  */
static emacs_value
metal_probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  for (NSWindow *window in [NSApp windows])
    if ([window isVisible]
        && [[window delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
      {
        id<CoreBitmapLayer> layer = (id)[(NSView *)[window delegate] layer];
        if (![(id)layer respondsToSelector:@selector(metalStatus)])
          continue;
        if (nargs && env->eq (env, args[0], env->intern (env, "scroll-setup")))
          {
            [NSApp activateIgnoringOtherApps:YES];
            [window makeKeyAndOrderFront:nil];
            if (@available (macOS 10.13.2, *))
              for (CALayer *child in [(CALayer *)layer sublayers])
                if ([child isKindOfClass:NSClassFromString (@"CAMetalLayer")])
                  {
                    CAMetalLayer *metal = (CAMetalLayer *)child;
                    const char *setting = getenv ("EMACS_BENCH_DRAWABLES");
                    if (setting && (!strcmp (setting, "2") || !strcmp (setting, "3")))
                      metal.maximumDrawableCount = atoi (setting);
                    return env->make_integer (env, metal.maximumDrawableCount);
                  }
            return env->make_integer (env, 0);
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "keyless")))
          return env->intern (env, !NSApp.active && !NSApp.keyWindow
                              && !window.miniaturized && !window.attachedSheet ? "t" : "nil");
        if (nargs && env->eq (env, args[0], env->intern (env, "display-state")))
          {
            NSScreen *screen = [window screen];
            NSInteger hz = 0;
            if (@available (macOS 12.0, *))
              hz = [screen maximumFramesPerSecond];
            intmax_t values[] = { [NSApp isActive], [window isKeyWindow],
                                  [window isOnActiveSpace],
                                  !([window occlusionState] & NSWindowOcclusionStateVisible),
                                  screen_asleep (screen),
                                  hz };
            emacs_value result[sizeof values / sizeof *values];
            for (size_t i = 0; i < sizeof values / sizeof *values; ++i)
              result[i] = env->make_integer (env, values[i]);
            return env->funcall (env, env->intern (env, "list"),
                                 sizeof values / sizeof *values, result);
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "visible")))
          return env->intern (env, display_visible (window) ? "t" : "nil");
        if (nargs && env->eq (env, args[0], env->intern (env, "reset")))
          [layer releaseSurfaces];
        if (nargs && env->eq (env, args[0], env->intern (env, "mismatch")))
          for (CALayer *child in [(CALayer *)layer sublayers])
            if ([child isKindOfClass:NSClassFromString (@"CAMetalLayer")])
              [(CAMetalLayer *)child setDrawableSize:CGSizeMake (8, 8)];
        if (nargs && env->eq (env, args[0], env->intern (env, "fallback")))
          return env->intern (env, [(CALayer *)layer contents] ? "t" : "nil");
        static unsigned burst;
        if (nargs && env->eq (env, args[0], env->intern (env, "repeat")))
          {
            if ([layer getContext])
              [layer display];
          }
        else if (nargs && env->eq (env, args[0], env->intern (env, "empty-focus")))
          {
            if (![layer getTrackedContext])
              return env->intern (env, "nil");
            [layer display];
          }
        else if (nargs && env->eq (env, args[0], env->intern (env, "repeat-clips")))
          {
            /* Two disjoint cursor clips in the same bands, with no
               change in final ink.  Announce both before returning the writer.  */
            CGContextRef ctx = [layer getTrackedContext];
            if (!ctx)
              return env->intern (env, "nil");
            for (int y = 32; y < 320; y += 32)
              for (int x = 24; x <= 200; x += 176)
                [layer noteWrite:NSMakeRect (x, y, 1, 12)];
            [layer display];
          }
        else if (nargs && env->is_not_nil (env, args[0]))
          {
            dispatch_queue_t queue = NULL;
            if (env->eq (env, args[0], env->intern (env, "pressure")))
              {
                queue = [[layer metalPresenter] verificationQueue];
                if (!queue)
                  return env->intern (env, "nil");
                dispatch_suspend (queue);
              }
            @try
              {
                for (int i = 0; i < 12; i++)
                  {
                    CGContextRef ctx = [layer getTrackedContext];
                    if (!ctx)
                      break;
                    CGContextSaveGState (ctx);
                    if (i == 0)
                      burst++;
                    CGContextSetRGBFillColor (ctx, i / 12.0, burst % 2, 0.75, 1);
                    NSRect rect = NSMakeRect (i * 13, (i % 3) * 17, 1, 8);
                    [layer noteWrite:rect];
                    CGContextFillRect (ctx, rect);
                    CGContextRestoreGState (ctx);
                    [layer display];
                  }
              }
            @finally
              {
                if (queue)
                  dispatch_resume (queue);
              }
          }
        BOOL visible = display_visible (window);
        NSArray *status = [[layer metalStatus] arrayByAddingObject:@(visible)];
        /* Lisp calls can drain the autorelease pool mid-enumeration.  */
        intmax_t values[64];
        NSUInteger count = status.count;
        if (count > sizeof values / sizeof *values)
          return env->intern (env, "nil");
        for (NSUInteger i = 0; i < count; i++)
          values[i] = [status[i] longLongValue];
        emacs_value list = env->intern (env, "nil");
        while (count)
          {
            emacs_value pair[] = {env->make_integer (env, values[--count]), list};
            list = env->funcall (env, env->intern (env, "cons"), 2, pair);
          }
        return list;
      }
  return env->intern (env, "nil");
}

/* Hold the published surface in use to force alternate writers on an
   offscreen layer.  The shadow contains the complete preceding frame.
   Exclude the comparisons and shadow copies from acquisition timing.  */
static bool
check_layer_repair (id<CoreBitmapLayer> layer, unsigned scale)
{
  CALayer *view = (CALayer *)layer;
  view.contentsScale = scale;
  view.bounds = CGRectMake (0, 0, 961, 541);
  size_t width = 961 * scale, height = 541 * scale;
  NSMutableData *shadow = [NSMutableData dataWithLength:width * height * 4];
  unsigned char *previous = shadow.mutableBytes;
  unsigned rotated = 0, inplace = 0;
  double times[100];
  id alternate = nil;
  for (unsigned i = 0; i < 104; ++i)
    {
      /* The first acquisition may discard the entire old generation
         on a scale change.  Only pin surfaces from this generation.  */
      IOSurfaceRef front = i ? (IOSurfaceRef)view.contents : NULL;
      /* Pin the other buffer periodically to exercise two successive
         changes to the front before the alternate is repaired.  */
      BOOL repeat = alternate && i % 5 == 0;
      IOSurfaceRef held = repeat ? (IOSurfaceRef)alternate : front;
      if (held)
        IOSurfaceIncrementUseCount (held);
      double start = CACurrentMediaTime ();
      CGContextRef ctx = [layer getTrackedContext];
      double elapsed = CACurrentMediaTime () - start;
      if (held)
        IOSurfaceDecrementUseCount (held);
      if (!ctx || CGBitmapContextGetWidth (ctx) != width
          || CGBitmapContextGetHeight (ctx) != height)
        return false;
      unsigned char *pixels = CGBitmapContextGetData (ctx);
      size_t stride = CGBitmapContextGetBytesPerRow (ctx);
      if (i)
        for (size_t y = 0; y < height; ++y)
          if (memcmp (previous + y * width * 4, pixels + y * stride, width * 4))
            return false;
      CGRect rect = CGRectMake (i * 59 % 945, i * 47 % 520, 2, 16);
      if (i == 0 || i == 51)
        rect = view.bounds;
      if (i == 29)
        rect = CGRectMake (960, 540, 1, 1);
      if (i == 35)
        ctx = [layer getContext];
      else
        [layer noteWrite:rect];
      CGContextSetRGBFillColor (ctx, i / 105.0, 0.25, 0.5, 1);
      CGContextFillRect (ctx, rect);
      CGContextFlush (ctx);
      for (size_t y = 0; y < height; ++y)
        memcpy (previous + y * width * 4, pixels + y * stride, width * 4);
      start = CACurrentMediaTime ();
      [layer display];
      elapsed += CACurrentMediaTime () - start;
      if (i >= 4)
        times[i - 4] = elapsed * 1e6;
      if (!view.contents || held == (IOSurfaceRef)view.contents)
        return false;
      if (front == (IOSurfaceRef)view.contents)
        ++inplace;
      else if (front && i)
        {
          /* The layer retains both surfaces until its dimensions change.  */
          alternate = (id)front;
          ++rotated;
        }
    }
  for (unsigned i = 1; i < 100; ++i)
    for (unsigned j = i; j && times[j] < times[j - 1]; --j)
      {
        double t = times[j]; times[j] = times[j - 1]; times[j - 1] = t;
      }
  fprintf (stderr, "Cocoa repair %ux %u rotations %u in place P50/P95 %.2f/%.2f us\n",
           scale, rotated, inplace, times[49], times[94]);
  return rotated >= 80 && inplace >= 20;
}

// Supply only the window scale used by the layer's backing-pixel check.
@interface CoreScaleDelegate : NSObject <CALayerDelegate>
@property CGFloat backingScaleFactor;
@end
@implementation CoreScaleDelegate
- (id)window { return self; }
@end

static BOOL
check_layer_scroll (id<CoreBitmapLayer> layer, unsigned scale)
{
  CALayer *view = (CALayer *)layer;
  [layer releaseSurfaces];
  view.contentsScale = scale;
  view.bounds = CGRectMake (0, 0, 961, 541);
  size_t w = 961 * scale, h = 541 * scale, pitch = w * 4;
  NSMutableData *shadow = [NSMutableData dataWithLength:pitch * h];
  unsigned char *ref = shadow.mutableBytes;
  for (size_t y = 0; y < h; ++y)
    memset (ref + y * pitch, y, pitch);
  unsigned fused = 0;
  for (unsigned i = 0; i < 24; ++i)
    {
      IOSurfaceRef held = (IOSurfaceRef)view.contents;
      if (held)
        IOSurfaceIncrementUseCount (held);
      CGContextRef ctx = i ? [layer getTrackedContext] : [layer getContext];
      if (held)
        IOSurfaceDecrementUseCount (held);
      if (!ctx || CGBitmapContextGetWidth (ctx) != w || CGBitmapContextGetHeight (ctx) != h)
        return NO;
      unsigned char *pixels = CGBitmapContextGetData (ctx);
      size_t stride = CGBitmapContextGetBytesPerRow (ctx);
      if (!i)
        for (size_t y = 0; y < h; ++y)
          memcpy (pixels + y * stride, ref + y * pitch, pitch);
      else if (i == 9)
        [layer getContext];
      else
        {
          // Earlier ink in a source band must survive the translation.
          [layer noteWrite:NSMakeRect (110, 60, 1, 1)];
          pixels[60 * scale * stride + 440 * scale] ^= 63;
          ref[60 * scale * pitch + 440 * scale] ^= 63;
          unsigned from = i % 4 < 2 ? 17 : 0, to = 17 - from;
          NSRect src = NSMakeRect (5, from, 951, 524);
          BOOL moved = [layer scrollSurface:src to:NSMakePoint (5, to)];
          if (moved)
            ++fused;
          else
            {
              [layer finishRepair];
              [layer noteWrite:NSMakeRect (5, to, 951, 524)];
            }
          for (size_t r = 0; r < 524 * scale; ++r)
            {
              size_t row = to ? 524 * scale - 1 - r : r;
              size_t a = from * scale + row, b = to * scale + row;
              memcpy (ref + b * pitch + 20 * scale, ref + a * pitch + 20 * scale,
                      951 * scale * 4);
              if (!moved)
                memcpy (pixels + b * stride + 20 * scale, pixels + a * stride + 20 * scale,
                        951 * scale * 4);
            }
        }
      for (size_t y = 0; y < h; ++y)
        if (memcmp (pixels + y * stride, ref + y * pitch, pitch))
          return NO;
      [layer display];
      if (!view.contents || (IOSurfaceRef)view.contents == held)
        return NO;
    }
  fprintf (stderr, "Cocoa %ux fused scrolls %u\n", scale, fused);
  return fused >= 18;
}

static emacs_value
layer_repair (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  id<CoreBitmapLayer> layer =
    [[NSClassFromString (@"EmacsLayer") alloc] initWithDoubleBuffered:true];
  BOOL ok = layer && check_layer_repair (layer, 1) && check_layer_repair (layer, 2);
  CoreScaleDelegate *delegate = [[CoreScaleDelegate alloc] init];
  ((CALayer *)layer).delegate = delegate;
  for (unsigned scale = 1; ok && scale <= 2; ++scale)
    {
      delegate.backingScaleFactor = scale;
      ok = check_layer_scroll (layer, scale);
    }
  ((CALayer *)layer).delegate = nil;
  [delegate release];
  [(id)layer release];
  return env->intern (env, ok ? "t" : "nil");
}

// The isolated scroll test uses one window and one vertical scroller.
static emacs_value
scroll_thumb (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  for (NSWindow *window in [NSApp windows])
    if ([window isVisible]
        && [[window delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
      for (NSView *view in [[window contentView] subviews])
        if ([view isKindOfClass:[NSScroller class]]
            && NSHeight ([view frame]) > NSWidth ([view frame]))
          {
            NSScroller *bar = (NSScroller *) view;
            emacs_value pair[] = {env->make_float (env, [bar doubleValue]),
                                  env->make_float (env, [bar knobProportion])};
            return env->funcall (env, env->intern (env, "cons"), 2, pair);
          }
  return env->intern (env, "nil");
}

// Sample an unpadded strip in the isolated test window.  Scroll tests
// request all rows so the comparison includes the newly exposed tail.
static emacs_value
text_pixels (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  for (NSWindow *window in [NSApp windows])
    if ([window isVisible]
        && [[window delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
      {
        id<CoreBitmapLayer> layer = (id)[(NSView *)[window delegate] layer];
        if (![(id)layer respondsToSelector:@selector(getContext)])
          continue;
        CGContextRef context = [layer getContext];
        if (!context || CGBitmapContextGetBitsPerPixel (context) != 32)
          continue;
        CGContextFlush (context);
        size_t scale = [window backingScaleFactor];
        size_t width = 340 * scale, height = 86 * scale;
        size_t rows = CGBitmapContextGetHeight (context);
        if (nargs && env->is_not_nil (env, args[0]))
          height = rows;
        if (CGBitmapContextGetWidth (context) < width || rows < height)
          continue;
        size_t stride = CGBitmapContextGetBytesPerRow (context);
        const unsigned char *src = CGBitmapContextGetData (context);
        NSMutableData *pixels = [NSMutableData dataWithLength:height * width * 4];
        for (size_t y = 0; y < height; ++y)
          memcpy ((unsigned char *)[pixels mutableBytes] + y * width * 4,
                  src + y * stride, width * 4);
        return env->make_unibyte_string (env, [pixels bytes], [pixels length]);
      }
  return env->intern (env, "nil");
}

static emacs_value
sheet_probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  for (NSWindow *window in [NSApp windows])
    if ([[window attachedSheet] isKindOfClass:[NSSavePanel class]])
      {
        NSSavePanel *panel = (NSSavePanel *)[window attachedSheet];
        emacs_value result = env->intern (env, "t");
        if (![panel isKindOfClass:[NSOpenPanel class]])
          {
            NSString *name = [panel nameFieldStringValue];
            result = env->make_string (env, [name UTF8String],
                                       [name lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
          }
        if (nargs)
          [panel cancel:nil];
        return result;
      }
  return env->intern (env, "nil");
}

@protocol CoreTextHit
- (NSPoint)textHitPoint:(NSPoint)point;
@end

/* Return native rectangles, independent of Emacs's frame bookkeeping.  */
static emacs_value
zoom_probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  for (NSWindow *window in [NSApp windows])
    if ([window isVisible]
        && [[window delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
      {
        if (nargs == 2)
          {
            id<CoreTextHit> view = (id)[window delegate];
            NSPoint p = NSMakePoint (env->extract_float (env, args[0]),
                                     env->extract_float (env, args[1]));
            return env->make_integer (env, [view textHitPoint:p].x);
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "scale")))
          return env->make_float (env, [window backingScaleFactor]);
        if (nargs && env->eq (env, args[0], env->intern (env, "toolbar-activate")))
          {
            for (NSToolbarItem *item in [[window toolbar] items])
              if ([[item label] isEqualToString:@"Twin"] && [item isEnabled])
                {
                  dispatch_async (dispatch_get_main_queue (), ^{
                    [NSApp sendAction:[item action] to:[item target] from:item];
                  });
                  return env->intern (env, "t");
                }
            return env->intern (env, "nil");
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "toolbar-twins")))
          {
            /* Keep native items alive across calls into Lisp.  */
            NSArray *items = [[[window toolbar] items] copy];
            emacs_value result = env->intern (env, "nil");
            for (NSToolbarItem *item in items)
              if ([[item label] isEqualToString:@"Twin"])
                {
                  NSString *help = [item toolTip] ?: @"";
                  emacs_value fields[] = {
                    env->make_integer (env, [item tag]),
                    env->intern (env, [item isEnabled] ? "t" : "nil"),
                    env->make_string (env, [help UTF8String],
                                      [help lengthOfBytesUsingEncoding:NSUTF8StringEncoding])
                  };
                  emacs_value pair[] = {
                    env->funcall (env, env->intern (env, "list"), 3, fields),
                    result
                  };
                  result = env->funcall (env, env->intern (env, "cons"), 2, pair);
                }
            [items release];
            return result;
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "toolbar-symbols")))
          {
#if MAC_OS_X_VERSION_MAX_ALLOWED >= 110000
            if (@available (macOS 11.0, *))
              {
                int count = 0;
                for (NSToolbarItem *item in [[window toolbar] items])
                  if ([[item itemIdentifier] hasPrefix:@"sf:"])
                    {
                      NSImage *image = [item image];
                      if (!image || ![[image accessibilityDescription] length])
                        return env->make_integer (env, -1);
                      ++count;
                    }
                return env->make_integer (env, count);
              }
#endif
            return env->intern (env, "nil");
          }
        if (nargs && env->eq (env, args[0], env->intern (env, "toolbar")))
          {
            NSToolbar *toolbar = [window toolbar];
            return [toolbar isVisible]
              ? env->make_integer (env, [[toolbar items] count])
              : env->intern (env, "nil");
          }
        if (nargs && env->is_not_nil (env, args[0]))
          [window performZoom:nil];
        NSRect frame = [window frame];
        NSRect area = [[window screen] visibleFrame];
        CGFloat values[] = { NSMinX (frame), NSMinY (frame),
                             NSWidth (frame), NSHeight (frame),
                             NSMinX (area), NSMinY (area),
                             NSWidth (area), NSHeight (area) };
        emacs_value coords[8];
        for (int i = 0; i < 8; ++i)
          coords[i] = env->make_float (env, values[i]);
        return env->funcall (env, env->intern (env, "list"), 8, coords);
      }
  return env->intern (env, "nil");
}

/* Ask Core Text directly, without resolving the cascade font by name.  */
static emacs_value
cascade_glyph (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  char name[256];
  ptrdiff_t length = sizeof name;
  emacs_value none = env->intern (env, "nil");
  if (!env->copy_string_contents (env, args[0], name, &length))
    return none;
  double points = env->extract_float (env, args[1]);
  intmax_t code = env->extract_integer (env, args[2]);
  if (env->non_local_exit_check (env) != emacs_funcall_exit_return
      || code < 0x20000 || code > 0x2ffff)
    return none;
  UniChar pair[2];
  CFStringGetSurrogatePairForLongCharacter (code, pair);
  CFStringRef text = CFStringCreateWithCharacters (NULL, pair, 2);
  CTFontRef base = CTFontCreateWithName ((CFStringRef)[NSString stringWithUTF8String:name],
                                          points, NULL);
  CTFontRef face = CTFontCreateForString (base, text, CFRangeMake (0, 2));
  CGGlyph glyphs[2] = {0};
  if (face)
    {
      CFStringRef family = CTFontCopyFamilyName (face);
      if (!CFEqual (family, CFSTR (".LastResort"))
          && !CFEqual (family, CFSTR ("LastResort")))
        CTFontGetGlyphsForCharacters (face, pair, glyphs, 2);
      CFRelease (family);
      CFRelease (face);
    }
  CFRelease (base);
  CFRelease (text);
  return glyphs[0] ? env->make_integer (env, glyphs[0]) : none;
}

/* Independently measure one BMP character without using the editor's
   glyph cache, layout iterator or snapped widths.  */
static emacs_value
glyph_advance (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  char name[256];
  ptrdiff_t size = sizeof name;
  emacs_value none = env->intern (env, "nil");
  if (!env->copy_string_contents (env, args[0], name, &size))
    return none;
  double points = env->extract_float (env, args[1]);
  intmax_t code = env->extract_integer (env, args[2]);
  if (env->non_local_exit_check (env) != emacs_funcall_exit_return
      || code < 0 || code > UINT16_MAX)
    return none;
  NSString *postscript = [NSString stringWithUTF8String:name];
  CTFontRef font = CTFontCreateWithName ((CFStringRef) postscript, points, NULL);
  if (!font)
    return none;
  CFStringRef actual = CTFontCopyPostScriptName (font);
  UniChar character = code;
  CGGlyph glyph;
  double width = 0;
  if (actual && CFEqual (actual, (CFStringRef) postscript)
      && CTFontGetGlyphsForCharacters (font, &character, &glyph, 1))
    width = CTFontGetAdvancesForGlyphs (font, kCTFontOrientationDefault,
                                        &glyph, NULL, 1);
  if (actual)
    CFRelease (actual);
  CFRelease (font);
  return width > 0 ? env->make_float (env, width) : none;
}

/* Limit the override to this process.  Nil restores inheritance.  */
static emacs_value
set_appearance (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  NSAppearance *appearance = nil;
  if (env->is_not_nil (env, args[0]))
    {
      bool dark = env->eq (env, args[0], env->intern (env, "dark"));
      appearance = [NSAppearance appearanceNamed:
                      dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    }
  [NSApp setAppearance:appearance];
  return args[0];
}

static emacs_value
notify_font_change (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  CFNotificationCenterPostNotification (CFNotificationCenterGetLocalCenter (),
                                        kCTFontManagerRegisteredFontsChangedNotification,
                                        NULL, NULL, true);
  return env->intern (env, "nil");
}

/* Post only into this isolated application.  Timestamp before any
   synchronous work so the test measures time waiting for AppKit too.  */
static emacs_value
post_key (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  NSWindow *window = nil;
  for (NSWindow *candidate in [NSApp windows])
    if ([candidate isVisible]
        && [[candidate delegate] isKindOfClass:NSClassFromString (@"EmacsView")])
      {
        window = candidate;
        break;
      }
  if (!window)
    return env->intern (env, "nil");
  // Optional ASCII code and Command flag for isolated shortcut tests.
  unichar ch = nargs ? env->extract_integer (env, args[0]) : 'a';
  NSString *text = [NSString stringWithCharacters:&ch length:1];
  NSEventModifierFlags flags = nargs > 1 && env->is_not_nil (env, args[1])
    ? NSEventModifierFlagCommand : 0;
  NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown
                                  location:NSZeroPoint modifierFlags:flags
                                 timestamp:[[NSProcessInfo processInfo] systemUptime]
                              windowNumber:[window windowNumber] context:nil
                                characters:text charactersIgnoringModifiers:text
                                 isARepeat:NO keyCode:(ch == 'd' ? 2 : ch == '/' ? 44 : ch == 'l' ? 37 : 0)];
  [NSApp postEvent:key atStart:NO];
  return env->intern (env, "t");
}

int
emacs_module_init (struct emacs_runtime *runtime)
{
  emacs_env *env = runtime->get_environment (runtime);
  emacs_value args[] = {
    env->intern (env, "core-cocoa-input-probe"),
    env->make_function (env, 0, 1, probe, "Start or poll the composition test.", NULL)
  };
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-post-key");
  args[1] = env->make_function (env, 0, 2, post_key,
                                "Queue a local key event in the isolated test window.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-set-appearance");
  args[1] = env->make_function (env, 1, 1, set_appearance,
                                "Set the test process appearance.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-notify-font-change");
  args[1] = env->make_function (env, 0, 0, notify_font_change,
                                "Simulate a local font catalog change.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-cascade-glyph");
  args[1] = env->make_function (env, 3, 3, cascade_glyph,
                                "Query the native supplementary glyph.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-glyph-advance");
  args[1] = env->make_function (env, 3, 3, glyph_advance,
                                "Measure a BMP character in CoreText.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-layer-repair");
  args[1] = env->make_function (env, 0, 0, layer_repair,
                                "Compare alternating Cocoa writers against full frames.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-metal-probe");
  args[1] = env->make_function (env, 0, 1, metal_probe,
                                "Read Metal counters or submit a burst.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-scroll-thumb");
  args[1] = env->make_function (env, 0, 0, scroll_thumb,
                                "Read the vertical thumb position and size.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-text-pixels");
  args[1] = env->make_function (env, 0, 1, text_pixels,
                                "Copy upper text pixels, or a full-height strip if requested.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-sheet-probe");
  args[1] = env->make_function (env, 0, 1, sheet_probe,
                                "Return t for Open or the Save As name.  An argument cancels.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  args[0] = env->intern (env, "core-cocoa-zoom-probe");
  args[1] = env->make_function (env, 0, 2, zoom_probe,
                                "Return bounds, zoom with t, count toolbar items or read scale.", NULL);
  env->funcall (env, env->intern (env, "fset"), 2, args);
  return env->non_local_exit_check (env) == emacs_funcall_exit_return ? 0 : 1;
}
