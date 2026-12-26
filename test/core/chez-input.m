// SPDX-License-Identifier: GPL-3.0-or-later
// Loaded only in a benchmark process with an isolated profile. A record
// belongs to one synthetic key, never to the most recently completed GPU
// command. Store timestamps in memory until the last key has been handled.
#import "core/chez-metal.h"
#import <QuartzCore/QuartzCore.h>
#include <stdatomic.h>

typedef struct
{
  double eventTime, post, dequeue, change, enter, dispatched, done, draw;
  double hookStart, hooks, syntaxStart, syntax, attrStart, attrs, layoutStart, layout;
  uint64_t bytes, gc, gcTime;
  int hookCount, styles;
  _Atomic double frame[CFFrameStageCount];
} Sample;

static Sample *rows, *current;
static int count, indexNext;
static BOOL metal, frames, scheme;
static double period, viewDelay;

static void
fail (const char *what)
{
  fprintf (stderr, "Input benchmark failed at %d (%s)\n", indexNext, what);
  exit (2);
}

// Called on the Scheme thread. No inputs, command names or paths.
void
cf_input_phase (const char *name, uint64_t bytes, uint64_t gc, uint64_t gcTime)
{
  Sample *s = current;
  if (!s || !s->dequeue || s->done) return;
  double now = CACurrentMediaTime ();
  if (!strcmp (name, "enter"))
    {
      s->enter = now;
      s->bytes = bytes;
      s->gc = gc;
      s->gcTime = gcTime;
    }
  else if (!strcmp (name, "dispatched")) s->dispatched = now;
  else if (!strcmp (name, "hook")) { s->hookStart = now; ++s->hookCount; }
  else if (!strcmp (name, "hooked")) s->hooks += now - s->hookStart;
  else if (!strcmp (name, "syntax")) { s->syntaxStart = now; ++s->styles; }
  else if (!strcmp (name, "styled")) s->syntax += now - s->syntaxStart;
  else if (!strcmp (name, "attributes")) s->attrStart = now;
  else if (!strcmp (name, "applied")) s->attrs += now - s->attrStart;
  else if (!strcmp (name, "layout")) s->layoutStart = now;
  else if (!strcmp (name, "laid-out")) s->layout += now - s->layoutStart;
  else if (!strcmp (name, "done"))
    {
      s->done = now;
      s->bytes = bytes - s->bytes;
      s->gc = gc - s->gc;
      s->gcTime = gcTime - s->gcTime;
    }
}

@interface CFInputTrial : NSObject <CFInputTimer>
@property (weak) CFMetalTextView *view;
@property NSUInteger originalLength;
@end

@implementation CFInputTrial
- (void)dequeuedKeyAt:(NSTimeInterval)eventTime
{
  if (!current || current->dequeue) fail ("duplicate key");
  // AppKit can round a posted timestamp to native ticks on the way
  // through the queue. Only one synthetic event is in flight.
  if (fabs (eventTime - current->eventTime) > 1e-6)
    {
      fprintf (stderr, "Unexpected timestamp delta %.9f\n", eventTime - current->eventTime);
      fail ("unmatched key");
    }
  current->dequeue = CACurrentMediaTime ();
}

- (CFFrameTimer)frameStartingAt:(CFTimeInterval)start
{
  Sample *row = current;
  if (!row || !row->change || row->draw) return nil;
  if (self.view.string.length != self.originalLength + (indexNext & 1)) return nil;
  row->draw = start;
  // Only the sample pointer crosses queues. The array lives until exit.
  return ^(CFFrameStage phase, CFTimeInterval when) {
    atomic_store (&row->frame[phase], when);
  };
}
@end

static void
post (NSWindow *window, NSString *key, int code, NSEventModifierFlags flags, Sample *row)
{
  NSEvent *event = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
    modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:window.windowNumber
    context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:code];
  if (row)
    {
      row->eventTime = event.timestamp;
      row->post = CACurrentMediaTime ();
    }
  [NSApp postEvent:event atStart:NO];
}

static void
report (CFMetalTextView *v)
{
  static const char *names[CFFrameStageCount] = {
    "appkit_draw", "offered", "coalesced", "retired", "commit", "gpu_start", "gpu_end",
    "failed", "presented"
  };
  NSDictionary *metrics = v.metalMetrics;
  if (metal ? (![metrics[@"direct"] boolValue] || [metrics[@"readbacks"] boolValue]
               || [metrics[@"failed"] boolValue]) : metrics != nil)
    fail ("wrong renderer or readback enabled");
  int hz = 0;
  if (@available (macOS 12.0, *)) hz = (int)v.window.screen.maximumFramesPerSecond;
  printf ("INPUT {\"scale\":%.2f,\"max_hz\":%d,\"width\":%.1f,\"height\":%.1f,"
          "\"point_size\":%.1f,\"metal\":%d,\"visible\":%d,\"asleep\":%d,\"profile_to_view_ns\":%lld}\n",
          v.window.backingScaleFactor, hz, NSWidth (v.visibleRect), NSHeight (v.visibleRect),
          v.font.pointSize, metal, !!(v.window.occlusionState & NSWindowOcclusionStateVisible),
          CGDisplayIsAsleep (CGMainDisplayID ()), llround (viewDelay * 1e9));
  for (int i = 0; i < count; i++)
    {
      Sample *s = rows + i;
      printf ("INPUT {\"id\":%d,\"post_ns\":%lld", i, llround ((s->post - rows->post) * 1e9));
      void (^stamp) (const char *, double) = ^(const char *label, double value) {
        if (value >= 0) printf (",\"%s\":%lld", label, value ? llround ((value - s->post) * 1e9) : 0LL);
      };
      stamp ("change", s->change);
      if (frames)
        {
          stamp ("dequeue", s->dequeue);
          if (s->draw) stamp ("draw", s->draw);
          for (int j = 0; j < CFFrameStageCount; ++j)
            stamp (names[j], atomic_load (&s->frame[j]));
        }
      if (scheme)
        {
          stamp ("enter", s->enter);
          stamp ("dispatched", s->dispatched);
          stamp ("done", s->done);
          printf (",\"bytes\":%llu,\"gc\":%llu,\"gc_ns\":%llu,\"hooks\":%d,\"styles\":%d,"
                  "\"hook_ns\":%lld,\"syntax_ns\":%lld,\"attributes_ns\":%lld,\"layout_ns\":%lld",
                  s->bytes, s->gc, s->gcTime, s->hookCount, s->styles,
                  llround (s->hooks * 1e9), llround (s->syntax * 1e9),
                  llround (s->attrs * 1e9), llround (s->layout * 1e9));
        }
      puts ("}");
    }
  fflush (stdout);
}

void
cf_input_test (int pairs, double periodMS, int level, int direct)
{
  if (pairs < 1 || pairs > 50000 || rows || !getenv ("CHEZ_EDITOR_TEST_BACKGROUND"))
    fail ("test parameters");
  frames = level >= 1;
  scheme = level >= 2;
  metal = direct;
  count = pairs * 2;
  period = periodMS / 1000;
  rows = calloc (count, sizeof (Sample));
  if (!rows) fail ("allocation");
  for (int i = 0; i < count; ++i)
    for (int j = 0; j < CFFrameStageCount; ++j) atomic_init (&rows[i].frame[j], -1.);
  CFInputTrial *trial = [CFInputTrial new];
  NSString *path = [NSString stringWithUTF8String:getenv ("CF_INPUT_DOCUMENT")];
  __block NSString *expected = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
  if (!expected) fail ("fixture");
  __block double start = CACurrentMediaTime (), ready = 0, saved = 0;
  [NSTimer scheduledTimerWithTimeInterval:0.002 repeats:YES block:^(NSTimer *timer) {
    double now = CACurrentMediaTime ();
    if (!ready)
      {
        if (now - start > 20) fail ("no editor");
        for (NSWindow *w in NSApp.windows)
          if ([w.firstResponder respondsToSelector:NSSelectorFromString (@"bindPrintableKeys")]
              && [w.firstResponder isKindOfClass:NSTextView.class])
            {
              CFMetalTextView *v = (CFMetalTextView *)w.firstResponder;
              if (!v.editable || v.isFieldEditor || !w.visible) continue;
              if (w.documentEdited || ![v.string isEqualToString:expected]) continue;
              // Starts at the test profile and ends before the settling
              // delay. This does not time process startup or first paint.
              viewDelay = now - start;
              trial.view = v;
              w.ignoresMouseEvents = YES;
              [w setContentSize:NSMakeSize (900, 640)];
              if (getenv ("CF_INPUT_VISIBLE")) [w orderFrontRegardless];
              ready = now + 0.35;
              return;
            }
        return;
      }
    if (now < ready) return;
    CFMetalTextView *v = trial.view;
    NSWindow *w = v.window;
    // Startup may replace a provisional document view. Require a stable
    // first responder before the first key and never switch mid-run.
    if (!indexNext && (!w || w.firstResponder != v || v.hasMarkedText))
      { ready = 0; return; }
    if (!w) fail ("editor window");
    if (w.firstResponder != v) fail ("editor focus");
    if (v.hasMarkedText) fail ("marked text");
    if (saved)
      {
        if (now - saved > 5) fail ("save timeout");
        if (w.documentEdited || now - saved < 0.05) return;
        [timer invalidate];
        post (w, @"q", 12, NSEventModifierFlagCommand, NULL);
        return;
      }
    if (!indexNext)
      {
        if (w.documentEdited) fail ("dirty on startup");
        if (v.selectedRange.location || v.selectedRange.length) fail ("initial selection");
        if (metal && ![v.metalMetrics[@"completed"] integerValue])
          {
            if (now - ready > 4) fail ("initial Metal frame");
            return;
          }
        if (![v.string isEqual:expected]) fail ("initial text");
        expected = nil;
        trial.originalLength = v.string.length;
        if (frames) v.inputTimer = trial;
        [NSNotificationCenter.defaultCenter
          addObserverForName:NSTextStorageDidProcessEditingNotification object:v.textStorage queue:nil
          usingBlock:^(NSNotification *note) {
            NSTextStorage *storage = note.object;
            if (current && !current->change && (storage.editedMask & NSTextStorageEditedCharacters)
                && storage.length == trial.originalLength + (indexNext & 1))
              current->change = CACurrentMediaTime ();
          }];
      }
    if (current)
      {
        double age = now - current->post;
        if (age > 5) fail (!current->change ? "missing edit" : "incomplete dispatch");
        if (age < period || !current->change || (scheme && !current->done)) return;
        NSUInteger point = indexNext & 1;
        if (!NSEqualRanges (v.selectedRange, NSMakeRange (point, 0))
            || v.string.length != trial.originalLength + point
            || (point && [v.string characterAtIndex:0] != 'x')) fail ("wrong edit or selection");
        if (indexNext == count)
          {
            if (age < 0.25) return;
            report (v);
            current = NULL;
            if (frames) v.inputTimer = nil;
            saved = now;
            post (w, @"s", 1, NSEventModifierFlagCommand, NULL);
            return;
          }
      }
    current = rows + indexNext++;
    if (indexNext & 1) post (w, @"x", 7, 0, current);
    else post (w, @"\x7f", 51, 0, current);
  }];
}
