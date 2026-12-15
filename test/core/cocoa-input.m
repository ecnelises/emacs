// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise the public NSTextInputClient protocol while AppKit is running.
// This module is loaded only by the isolated graphical test process.
#import <Cocoa/Cocoa.h>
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

static emacs_value
probe (emacs_env *env, ptrdiff_t nargs, emacs_value *args, void *data)
{
  if (nargs && env->is_not_nil (env, args[0]))
    {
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
              result = check_composition (view);
            }
          @finally
            {
              if ([view hasMarkedText])
                [view unmarkText];
            }
        }];
    }
  return result ? env->make_string (env, result, strlen (result))
                : env->intern (env, "nil");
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
  return env->non_local_exit_check (env) == emacs_funcall_exit_return ? 0 : 1;
}
