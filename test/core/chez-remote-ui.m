// SPDX-License-Identifier: GPL-3.0-or-later
// Exercise both Cocoa event loops with an explicitly gated SSH transport.
#import <Cocoa/Cocoa.h>

static void
key (NSWindow *w, NSString *s, int code, NSEventModifierFlags flags)
{
  [NSApp postEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
      modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber
      context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code] atStart:NO];
}

static id
find (NSView *parent, NSString *name)
{
  if ([parent.identifier isEqual:name]) return parent;
  for (NSView *v in parent.subviews)
    {
      id result = find (v, name);
      if (result) return result;
    }
  return nil;
}

static NSString *
readText (NSString *path)
{
  return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

#define REQUIRE(expr) do { if (!(expr)) { NSLog (@"Remote UI step %d failed: %s", step, #expr); exit (3); } } while (0)

void
cf_remote_ui_test (const char *fixture)
{
  NSString *dir = [NSString stringWithUTF8String:fixture];
  NSString *host = @"ssh+native://dev@fixture";
  NSString *root = [[host stringByAppendingString:dir] stringByAppendingString:@"/project name/"];
  NSString *src = [root stringByAppendingString:@"src/"];
  NSString *name = @"测试 note.txt";
  NSString *file = [dir stringByAppendingString:@"/project name/src/测试 note.txt"];
  NSString *starts = [dir stringByAppendingPathComponent:@"starts"];
  NSString *hold = [dir stringByAppendingPathComponent:@"hold"];
  NSEventModifierFlags ctrl = NSEventModifierFlagControl;

  [NSTimer scheduledTimerWithTimeInterval:0.10 repeats:YES block:^(NSTimer *timer) {
    static int step, attempts;
    NSWindow *w = nil;
    for (NSWindow *candidate in NSApp.windows)
      if (find (candidate.contentView, @"ChezModeLine")) { w = candidate; break; }
    NSTextView *bar = find (w.contentView, @"ChezModeLine");
    NSView *mini = find (w.contentView, @"ChezMinibufferView");
    NSTextField *field = find (mini, @"ChezMinibuffer");
    NSTextField *count = find (mini, @"ChezMinibufferCount");
    NSButton *row = find (mini, @"ChezCandidate");
    NSTextView *v = (NSTextView *)w.firstResponder;
    if (![v isKindOfClass:NSTextView.class]) v = nil;
    BOOL prompt = v.isFieldEditor && v == field.currentEditor;
    BOOL loading = [count.stringValue isEqual:@"…"];
    NSString *first = row.hidden ? nil : row.attributedTitle.string;
    if (++attempts > 180)
      {
        NSLog (@"Remote UI timeout at %d. Status %@ prompt %@ text %@ count %@ row %@",
               step, bar.string, field.accessibilityLabel, v.string, count.stringValue, first);
        exit (2);
      }
    if (!v) return;
    switch (step)
      {
      case 0: case 4:
        if (mini || ![v.string isEqual:@"local\n"]) return;
        REQUIRE (!w.documentEdited);
        key (w, @"x", 7, ctrl);
        key (w, @"f", 3, ctrl);
        break;
      case 1: case 5:
        if (!prompt) return;
        [v insertText:[root stringByAppendingString:@"s"] replacementRange:v.selectedRange];
        break;
      case 2: case 6:
        if (![v.string hasSuffix:@"/s"]) return;
        REQUIRE (step == 2 ? !readText (starts) : [readText (starts) isEqual:@"ssh\n"]);
        key (w, @"\t", 48, 0);
        break;
      case 3: case 7:
        if (!loading || ![readText (starts) isEqual:(step == 3 ? @"ssh\n" : @"ssh\nssh\n")]) return;
        REQUIRE (prompt && [first containsString:@"SSH listing"]);
        if (step == 3) key (w, @"g", 5, ctrl);
        else key (w, @"r", 15, 0);
        break;
      case 8:
        if (![v.string hasSuffix:@"/sr"]) return;
        REQUIRE (loading && [NSFileManager.defaultManager removeItemAtPath:hold error:NULL]);
        break;
      case 9:
        if (loading || ![first isEqual:@"src/"]) return;
        // A late response must filter the current text, never overwrite it.
        REQUIRE ([v.string isEqual:[root stringByAppendingString:@"sr"]]);
        key (w, @"\t", 48, 0);
        break;
      case 10: case 12:
        if (loading || ![first isEqual:name]) return;
        REQUIRE ([v.string isEqual:src]);
        if (step == 10) key (w, @"l", 37, ctrl);
        else [v insertText:@"测试" replacementRange:v.selectedRange];
        break;
      case 11:
        if (loading || ![first isEqual:@"src/"]) return;
        REQUIRE ([v.string isEqual:root]);
        key (w, @"n", 45, ctrl);
        key (w, @"\t", 48, 0);
        break;
      case 13:
        if (![v.string hasSuffix:@"/测试"]) return;
        key (w, @"\t", 48, 0);
        break;
      case 14:
        if (![v.string isEqual:[src stringByAppendingString:name]]) return;
        key (w, @"\r", 36, 0);
        break;
      case 15:
        if (mini || ![v.string isEqual:@"first 😀\n"]) return;
        REQUIRE (!w.documentEdited && [readText (starts) isEqual:@"ssh\nssh\n"]);
        [v insertText:@"本地 " replacementRange:NSMakeRange (0, 0)];
        break;
      case 16: case 18:
        if (!w.documentEdited) return;
        key (w, @"x", 7, ctrl);
        key (w, @"s", 1, ctrl);
        break;
      case 17:
        if (w.documentEdited || ![readText (file) isEqual:@"本地 first 😀\n"]) return;
        REQUIRE ([@"outside\n" writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
        [v insertText:@"X" replacementRange:NSMakeRange (0, 0)];
        break;
      case 19: case 21:
        if (mini || (step == 19 && ![bar.string containsString:@"Remote file changed"])) return;
        REQUIRE (w.documentEdited && [v.string isEqual:@"X本地 first 😀\n"]);
        REQUIRE ([readText (file) isEqual:@"outside\n"]);
        key (w, @"x", 7, ctrl);
        key (w, @"p", 35, 0);
        key (w, @"R", 15, NSEventModifierFlagShift);
        break;
      case 20: case 22:
        if (!prompt || ![field.accessibilityLabel containsString:@"Replace unsaved edits"]) return;
        if (step == 20) key (w, @"g", 5, ctrl);
        else
          {
            [v insertText:@"yes" replacementRange:v.selectedRange];
            key (w, @"\r", 36, 0);
          }
        break;
      case 23: case 25:
        if (mini || w.documentEdited || ![v.string isEqual:@"outside\n"]) return;
        key (w, @"x", 7, ctrl);
        if (step == 23) key (w, @"u", 32, 0);
        else key (w, @"f", 3, ctrl);
        break;
      case 24:
        if (!w.documentEdited || ![v.string isEqual:@"X本地 first 😀\n"]) return;
        REQUIRE ([readText (file) isEqual:@"outside\n"]);
        // C-x r is the register prefix. Redo the checked revert.
        key (w, @"Z", 6, NSEventModifierFlagCommand | NSEventModifierFlagShift);
        break;
      case 26:
        if (!prompt || ![field.accessibilityLabel containsString:@"TAB for SSH"]) return;
        key (w, @"\t", 48, 0);
        break;
      case 27:
        if (!prompt || loading || ![first isEqual:name]) return;
        REQUIRE ([v.string isEqual:src]);
        key (w, @"g", 5, ctrl);
        break;
      default:
        if (mini) return;
        REQUIRE (!w.documentEdited && [v.string isEqual:@"outside\n"]);
        REQUIRE ([NSFileManager.defaultManager createFileAtPath:[dir stringByAppendingPathComponent:@"passed"]
                       contents:nil attributes:nil]);
        [timer invalidate];
        key (w, @"q", 12, NSEventModifierFlagCommand);
      }
    step++;
  }];
}
