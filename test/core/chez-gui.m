// SPDX-License-Identifier: GPL-3.0-or-later
// Only loaded by the opt-in standalone AppKit integration test.
#import <Cocoa/Cocoa.h>

// The probe is a separate bundle. Query the actual view installed by
// the editor, including the same label calculation used when drawing.
@interface NSRulerView (CFLineRulerProbe)
@property (readonly) NSUInteger numberStyle, currentLine;
- (NSUInteger)numberForLine:(NSUInteger)line;
@end

static void
key (NSWindow *w, NSString *s, int code, NSEventModifierFlags flags)
{
  NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                           modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime
                            windowNumber:w.windowNumber context:nil characters:s
             charactersIgnoringModifiers:s isARepeat:NO keyCode:code];
  [NSApp postEvent:e atStart:NO];
}

static id
child (NSView *container, NSString *identifier)
{
  for (NSView *view in container.subviews)
    if ([view.identifier isEqualToString:identifier])
      return view;
  return nil;
}

static void
click_character (NSTextView *view, NSUInteger index)
{
  NSLayoutManager *layout = view.layoutManager;
  NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:index];
  NSRect r = [layout boundingRectForGlyphRange:NSMakeRange (glyph, 1)
                               inTextContainer:view.textContainer];
  NSPoint p = NSMakePoint (NSMidX (r) + view.textContainerOrigin.x, NSMidY (r) + view.textContainerOrigin.y);
  p = [view convertPoint:p toView:nil];
  // A background window can consume the first click for activation.
  // Verify the hit target and deliver the event to that text view.
  if ([view.window.contentView hitTest:p] != view) exit (16);
  for (int i = 1; i >= 0; --i)
    {
      NSEvent *event = [NSEvent mouseEventWithType:i ? NSEventTypeLeftMouseUp : NSEventTypeLeftMouseDown
                                        location:p modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                    windowNumber:view.window.windowNumber context:nil eventNumber:i+1
                                      clickCount:1 pressure:i ? 0 : 1];
      if (i) [NSApp postEvent:event atStart:YES];
      else [view mouseDown:event];
    }
}

void
cf_gui_test (const char *scratch)
{
  @autoreleasepool
    {
      NSString *path = [NSString stringWithUTF8String:scratch];
      __block unsigned prompts = 0;
      __block unsigned filtering = 0;
      // The embedded app must finish native termination, even with other
      // buffers open. Merely closing the edited buffer cannot pass this.
      [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification
        object:nil queue:nil usingBlock:^(NSNotification *note) {
          if (prompts != 13) exit (17);
          [@"quit" writeToFile:[path stringByAppendingString:@".quit"] atomically:YES
                     encoding:NSUTF8StringEncoding error:NULL];
        }];
      [NSTimer scheduledTimerWithTimeInterval:0.16 repeats:YES block:^(NSTimer *timer) {
        static int step, attempts;
        static NSTextView *first, *second, *terminalInput;
        static NSMenuItem *oldCommand;
        NSWindow *w = NSApp.keyWindow;
        // A background test process may own a visible window without
        // becoming the frontmost app. Address only our own editor window.
        if (!w)
          for (NSWindow *candidate in NSApp.windows)
            if (candidate.visible && ([candidate.firstResponder isKindOfClass:NSTextView.class]
                  || [candidate.firstResponder isKindOfClass:NSClassFromString (@"CFGridView")]))
              {
                w = candidate;
                break;
              }
        NSTextView *v = (NSTextView *)w.firstResponder;
        if (++attempts > 280)
          {
            NSLog (@"GUI test timeout at step %d prompts %d window %@ responder %@", step, prompts, w, v);
            exit (3);
          }
        if (![v isKindOfClass:NSTextView.class]
            && ![v isKindOfClass:NSClassFromString (@"CFGridView")])
          return;
        const NSEventModifierFlags cmd = NSEventModifierFlagCommand;
#define CHECK(expr) do { if (!(expr)) { NSLog (@"Step %d prompts %u failed: %s, text=%@, selection=%@", \
  step - 1, prompts, #expr, v.string, NSStringFromRange (v.selectedRange)); exit (2); } } while (0)
        if ([v isKindOfClass:NSTextView.class] && v.isFieldEditor)
          {
            // File names, command arguments and live search all use the
            // same inline field. Deliver the events in the normal run loop.
            NSView *bar = child (w.contentView, @"ChezMinibufferView");
            NSTextField *field = child (bar, @"ChezMinibuffer");
            NSTextField *count = child (bar, @"ChezMinibufferCount");
            NSString *title = field.accessibilityLabel;
            CHECK (bar && field && count && field.currentEditor == v && !NSApp.modalWindow);
            CHECK (NSHeight (bar.frame) < NSHeight (w.contentView.bounds));
            if (![title isEqualToString:@"Org capture"]) CHECK (NSMinY (bar.frame) == 0);
            if (prompts == 4
                || ((prompts == 5 || prompts == 6) && [title hasPrefix:@"Discard this buffer?"])
                || (prompts >= 11 && [title hasPrefix:@"Discard unsaved edits?"]))
              {
                CHECK ([title hasSuffix:@"Type yes: "] && !v.string.length);
                if (prompts == 5 || prompts == 6) CHECK ([title hasPrefix:@"Discard this buffer?"]);
                int current = prompts++;
                if (current == 5) key (w, @"\033", 53, 0);
                else
                  {
                    [v insertText:current == 11 ? @"no" : @"yes" replacementRange:v.selectedRange];
                    key (w, @"\r", 36, 0);
                  }
                return;
              }
            if ([title isEqualToString:@"Org capture"])
              {
                NSButton *task = child (bar, @"ChezCandidate");
                CHECK (task && !task.hidden && NSContainsRect (bar.visibleRect, task.frame));
                CHECK (NSMinY (bar.frame) > 0 && ![[bar valueForKey:@"direct"] boolValue]);
                NSPoint center = NSMakePoint (NSMidX (task.bounds), NSMidY (task.bounds));
                CHECK ([w.contentView hitTest:[task convertPoint:center toView:nil]] == task);
                CHECK ([task.attributedTitle.string isEqualToString:@"[t] Task"]);
                [task performClick:nil];
                return;
              }
            if ([title isEqualToString:@"Switch buffer"])
              {
                CHECK ([count.stringValue isEqualToString:@"2"]);
                NSButton *firstRow = child (bar, @"ChezCandidate");
                CHECK ([firstRow.attributedTitle.string hasPrefix:@"1 * "]);
                key (w, @"\r", 36, 0);
                return;
              }
            if (prompts < 11)
              {
                NSString *input;
                switch (prompts++)
                  {
                  case 0:
                    CHECK ([title hasPrefix:@"Find file"]);
                    input = path;
                    break;
                  case 1: case 2: input = @"x"; break;
                  case 3: input = @"λ"; break;
                  case 7: input = @"sleep 0.3; echo lib.scm:1:10: error >&2; exit 1"; break;
                  case 8: input = @"yes"; break;
                  case 9: input = @"2 duplicate"; break;
                  case 10:
                    CHECK ([title hasPrefix:@"Save as new file"]);
                    input = [path stringByAppendingString:@".new.scm"];
                    break;
                  default: exit (4);
                  }
                [v insertText:input replacementRange:NSMakeRange (0, v.string.length)];
                key (w, @"\r", 36, 0);
                return;
              }
            switch (filtering++)
              {
              case 0:
                [v insertText:@"😀 " replacementRange:v.selectedRange];
                break;
              case 1:
                CHECK ([v.string isEqualToString:@"😀 "]);
                [v insertText:@"中文" replacementRange:v.selectedRange];
                break;
              case 2: case 9: case 11: case 13:
                CHECK (count.integerValue == 1);
                key (w, @"\r", 36, 0);
                break;
              case 3:
                [v insertText:@"TEST two.new.scm" replacementRange:v.selectedRange];
                break;
              case 4:
                CHECK (count.integerValue == 3);
                key (w, @"\uf701", 125, NSEventModifierFlagFunction);
                key (w, @"\r", 36, 0);
                break;
              case 5: key (w, @"\033", 53, 0); break;
              case 6:
                CHECK ([title hasPrefix:@"Workbench"]);
                [v insertText:@"action project file" replacementRange:v.selectedRange];
                break;
              case 7:
                CHECK (count.integerValue == 1);
                key (w, @"\033", 53, 0);
                break;
              case 8:
                CHECK ([title hasPrefix:@"Files"]);
                [v insertText:@"lbsc" replacementRange:v.selectedRange];
                break;
              case 10:
                CHECK ([title hasPrefix:@"Go to file"]);
                [v insertText:@"two.org" replacementRange:v.selectedRange];
                break;
              case 12:
                CHECK ([title hasPrefix:@"Kill ring"] && count.integerValue == 2);
                [v insertText:@"answer" replacementRange:v.selectedRange];
                break;
              case 14:
                CHECK ([title hasPrefix:@"Find file"] && count.integerValue > 1);
                [v insertText:@"two.o" replacementRange:v.selectedRange];
                break;
              case 15:
                {
                  NSButton *match = child (bar, @"ChezCandidate");
                  CHECK (count.integerValue == 1 && !match.hidden && [match.title isEqualToString:@"two.org"]);
                  key (w, @"\t", 48, 0);
                  break;
                }
              case 16:
                CHECK ([v.string isEqualToString:@"two.org"]);
                key (w, @"g", 5, NSEventModifierFlagControl);
                break;
              case 17:
                CHECK ([title hasPrefix:@"Find file"] && !v.string.length);
                key (w, @"\r", 36, 0);
                break;
              case 18:
                CHECK ([title hasPrefix:@"M-x"]);
                [v insertText:@"display-line-numbers-mode" replacementRange:v.selectedRange];
                break;
              case 19:
                CHECK ([[(NSButton *)child (bar, @"ChezCandidate") title]
                        hasPrefix:@"display-line-numbers-mode "]);
                key (w, @"\r", 36, 0);
                break;
              case 20:
                {
                  CHECK ([title hasPrefix:@"Eval Scheme"]);
                  NSString *forms = @"(define-interactive (glyph ctx) \"Glyph\" (insert! \"Q\")) ; bind below\n"
                                     "(local-set-key! \"C-c j\" 'glyph)\n";
                  NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
                  [board clearContents];
                  [board setString:forms forType:NSPasteboardTypeString];
                  CHECK ([v readSelectionFromPasteboard:board type:NSPasteboardTypeString]);
                  [board releaseGlobally];
                  CHECK ([v.string isEqual:forms]);
                  key (w, @"\r", 36, 0);
                  break;
                }
              case 21:
                CHECK ([title hasPrefix:@"Eval Scheme"]);
                [v insertText:@"(local-set-key! \"C-a\" 'glyph)" replacementRange:NSMakeRange (0, v.string.length)];
                key (w, @"\r", 36, 0);
                break;
              case 22:
                CHECK ([title hasPrefix:@"Describe key"] && !v.string.length);
                key (w, @"x", 7, NSEventModifierFlagControl);
                break;
              case 23:
                key (w, @"f", 3, NSEventModifierFlagControl);
                break;
              case 24:
                CHECK ([title hasPrefix:@"Describe key"] && !v.string.length);
                key (w, @"c", 8, NSEventModifierFlagControl);
                key (w, @";", 41, 0);
                key (w, @"R", 15, NSEventModifierFlagShift);
                break;
              case 25:
                CHECK ([title hasPrefix:@"Describe key"] && !v.string.length);
                key (w, @":", 41, NSEventModifierFlagOption | NSEventModifierFlagShift);
                break;
              case 26:
                CHECK ([title hasPrefix:@"Describe key"] && !v.string.length);
                key (w, @"x", 7, NSEventModifierFlagControl);
                key (w, @"g", 5, NSEventModifierFlagControl);
                break;
              case 27:
                CHECK ([title hasPrefix:@"Describe key"]);
                key (w, @"\t", 48, 0);
                break;
              case 28:
              case 29:
              case 30:
                CHECK ([title hasPrefix:@"M-x"]);
                [v insertText:filtering == 30 ? @"renderer-status" : @"metal-mode"
              replacementRange:NSMakeRange (0, v.string.length)];
                key (w, @"\r", 36, 0);
                break;
              default: exit (14);
              }
            return;
          }
        switch (step++)
          {
          case 0:
            CHECK ([v.string isEqualToString:@"😀中"]);
            CHECK (w.collectionBehavior & NSWindowCollectionBehaviorFullScreenPrimary);
            {
              NSMenu *menu = [NSApp.mainMenu itemWithTitle:@"View"].submenu;
              NSMenuItem *full = [menu itemWithTitle:@"Enter Full Screen"];
              CHECK (full.action == @selector(toggleFullScreen:) && [full.keyEquivalent isEqual:@"f"]);
              CHECK (full.keyEquivalentModifierMask == (NSEventModifierFlagControl | NSEventModifierFlagCommand));
            }
            v.selectedRange = NSMakeRange (2, 0);
            break;
          case 1: key (w, @"x", 7, 0); break;
          case 2:
            CHECK ([v.string isEqualToString:@"😀x中"] && w.documentEdited);
            [v setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0)
               replacementRange:NSMakeRange (NSNotFound, 0)];
            break;
          case 3:
            CHECK (v.hasMarkedText);
            CHECK ([[v.layoutManager temporaryAttributesAtCharacterIndex:v.markedRange.location
                                                          effectiveRange:NULL][NSUnderlineStyleAttributeName] integerValue]
                   || [[v.textStorage attribute:NSUnderlineStyleAttributeName atIndex:v.markedRange.location
                                 effectiveRange:NULL] integerValue]);
            [v insertText:@"你" replacementRange:NSMakeRange (NSNotFound, 0)];
            break;
          case 4:
            CHECK ([v.string isEqualToString:@"😀x你中"] && !v.hasMarkedText);
            CHECK (![v.layoutManager temporaryAttributesAtCharacterIndex:3
                                                          effectiveRange:NULL][NSUnderlineStyleAttributeName]);
            key (w, @"z", 6, cmd); break;
          case 5:
            CHECK ([v.string isEqualToString:@"😀x中"] && v.selectedRange.location == 3);
            key (w, @"Z", 6, cmd | NSEventModifierFlagShift); break;
          case 6:
            CHECK ([v.string isEqualToString:@"😀x你中"]);
            oldCommand = [NSApp.mainMenu itemWithTitle:@"Scheme"].submenu.itemArray.firstObject;
            key (w, @"R", 15, cmd | NSEventModifierFlagShift); break;
          case 7:
            CHECK ([NSApp.mainMenu itemWithTitle:@"Scheme"].submenu.itemArray.firstObject != oldCommand);
            CHECK (w.documentEdited && v.selectedRange.location == 4);
            key (w, @"d", 2, cmd); break;
          case 8:
            CHECK ([v.string isEqualToString:@"😀x你中\n😀x你中"]);
            key (w, @"s", 1, cmd); break;
          case 9:
            CHECK (!w.documentEdited);
            first = v;
            key (w, @"o", 31, cmd); break;
          case 10:
            CHECK (prompts == 1 && [v.string isEqualToString:@"other"]);
            key (w, @"]", 30, cmd); break;
          case 11:
            CHECK ([v.string isEqualToString:@"😀x你中\n😀x你中"]);
            // This case needs a different buffer in each pane. The
            // mirrored Command-2 split is checked at steps 26 and 109.
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"w", 13, 0);
            key (w, @"2", 19, 0); break;
          case 12:
            CHECK (first.enclosingScrollView.superview.subviews.count == 2);
            key (w, @"E", 14, cmd | NSEventModifierFlagShift);
            break;
          case 13:
            CHECK ([v.string isEqualToString:@"other"]);
            v.selectedRange = NSMakeRange (0, 5);
            break;
          case 14: key (w, @"x", 7, 0); break;
          case 15:
            CHECK ([v.string isEqualToString:@"x"]);
            key (w, @"s", 1, cmd); break;
          case 16:
            CHECK (!w.documentEdited);
            key (w, @"f", 3, cmd); break;
          case 17:
            CHECK (prompts == 2 && NSEqualRanges (v.selectedRange, NSMakeRange (0, 1)));
            key (w, @"r", 15, cmd); break;
          case 18:
            CHECK (v != first && [first.string isEqualToString:@"😀λ你中\n😀λ你中"]);
            CHECK (prompts == 5 && [v.string isEqualToString:@"λ"] && w.documentEdited);
            key (w, @"b", 11, cmd); break;
          case 19:
            CHECK ([v.string isEqualToString:@"😀λ你中\n😀λ你中"] && w.documentEdited);
            key (w, @"z", 6, cmd); break;
          case 20:
            CHECK ([v.string isEqualToString:@"😀x你中\n😀x你中"] && !w.documentEdited);
            key (w, @"]", 30, cmd); break;
          case 21:
            CHECK ([v.string isEqualToString:@"x"] && !w.documentEdited);
            key (w, @"1", 18, cmd);
            break;
          case 22:
            CHECK (v.enclosingScrollView.superview.subviews.count == 1 && v.editable);
            CHECK ([@"external" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
            [v insertText:@"local" replacementRange:NSMakeRange (0, 1)];
            break;
          case 23: key (w, @"s", 1, cmd); break;
          case 24:
            CHECK (w.documentEdited && [v.string isEqualToString:@"local"]);
            {
              NSString *root = NSProcessInfo.processInfo.environment[@"CHEZ_EDITOR_STATE"];
              BOOL found = NO;
              for (NSString *entry in [NSFileManager.defaultManager enumeratorAtPath:root])
                if ([entry.pathExtension isEqualToString:@"draft"])
                  {
                    NSString *draft = [root stringByAppendingPathComponent:entry];
                    NSString *s = [NSString stringWithContentsOfFile:draft
                                                            encoding:NSUTF8StringEncoding error:NULL];
                    found |= [s isEqualToString:@"local"];
                  }
              if (!found)
                {
                  --step;
                  break;
                }
            }
            key (w, @"w", 13, cmd); break;
          case 25:
            CHECK (prompts == 6 && w.documentEdited && [v.string isEqualToString:@"local"]);
            key (w, @"w", 13, cmd); break;
          case 26:
            CHECK (prompts == 7 && [v.string isEqualToString:@"😀x你中\n😀x你中"]);
            CHECK (!w.documentEdited);
            first = v;
            v.selectedRange = NSMakeRange (2, 1);
            key (w, @"2", 19, cmd); break;
          case 27:
            CHECK (first.enclosingScrollView.superview.subviews.count == 2);
            v.selectedRange = NSMakeRange (0, 0);
            break;
          case 28: key (w, @"a", 0, 0); break;
          case 29: key (w, @"E", 14, cmd | NSEventModifierFlagShift); break;
          case 30:
            second = v;
            CHECK (v != first && v.editable && [v.string isEqualToString:first.string]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (3, 1)));
            key (w, @"b", 11, 0); break;
          case 31:
            CHECK ([first.string hasPrefix:@"a😀b你"] && first.selectedRange.location == 1);
            key (w, @"E", 14, cmd | NSEventModifierFlagShift); break;
          case 32:
            CHECK (v == first && v.selectedRange.location == 1);
            key (w, @"z", 6, cmd); break;
          case 33:
            CHECK ([v.string hasPrefix:@"a😀x你"] && [v.string isEqualToString:second.string]);
            CHECK (NSEqualRanges (second.selectedRange, NSMakeRange (3, 1)));
            key (w, @"z", 6, cmd); break;
          case 34:
            CHECK (!w.documentEdited && [v.string isEqualToString:second.string]);
            CHECK (NSEqualRanges (second.selectedRange, NSMakeRange (2, 1)));
            key (w, @"1", 18, cmd); break;
          case 35:
            CHECK (v.enclosingScrollView.superview.subviews.count == 1);
            v.selectedRange = NSMakeRange (2, 2);
            key (w, @"j", 38, cmd); break;
          case 36:
            CHECK ([v.string isEqualToString:@"x你"] && !w.documentEdited);
            key (w, @"a", 0, cmd); break;
          case 37: key (w, @"t", 17, 0); break;
          case 38:
            CHECK ([v.string isEqualToString:@"t"] && w.documentEdited);
            key (w, @"k", 40, cmd); break;
          case 39:
            CHECK ([v.string isEqualToString:@"😀t中\n😀x你中"] && v.selectedRange.location == 3);
            key (w, @"z", 6, cmd); break;
          case 40:
            CHECK ([v.string isEqualToString:@"😀x你中\n😀x你中"] && !w.documentEdited);
            v.selectedRange = NSMakeRange (0, 0);
            break;
          case 41: key (w, @"(", 25, 0); break;
          case 42:
            CHECK ([v.string hasPrefix:@"()😀"] && v.selectedRange.location == 1);
            key (w, @"\r", 36, 0); break;
          case 43:
            CHECK ([v.string hasPrefix:@"(\n \n )😀"] && v.selectedRange.location == 3);
            key (w, @"\t", 48, 0); break;
          case 44:
            CHECK ([v.string hasPrefix:@"(\n \n )😀"] && v.selectedRange.location == 3);
            v.selectedRange = NSMakeRange (5, 0);
            key (w, @"/", 44, cmd); break;
          case 45:
            CHECK ([v.string hasPrefix:@"(\n \n ;; )😀"]);
            key (w, @"z", 6, cmd); break;
          case 46: case 47: key (w, @"z", 6, cmd); break;
          case 48: break;
          case 49:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"😀x你中\n😀x你中"]);
            v.selectedRange = NSMakeRange (0, 0);
            [v insertText:@"(test 😀)" replacementRange:v.selectedRange];
            break;
          case 50:
            v.selectedRange = NSMakeRange (3, 0);
            key (w, @"e", 14, cmd); break;
          case 51:
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 9)));
            key (w, @"j", 38, cmd); break;
          case 52:
            CHECK ([v.string isEqualToString:@"(test 😀)"]);
            key (w, @"z", 6, cmd); break;
          case 53:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"😀x你中\n😀x你中"]);
            v.selectedRange = NSMakeRange (0, 0);
            [v insertText:@"(answer)" replacementRange:v.selectedRange];
            break;
          case 54:
            v.selectedRange = NSMakeRange (3, 0);
            key (w, @",", 43, cmd); break;
          case 55:
            CHECK ([v.string isEqualToString:@"(define (answer) 42)"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (9, 6)));
            key (w, @"y", 16, cmd); break;
          case 56:
            CHECK (w.documentEdited && NSEqualRanges (v.selectedRange, NSMakeRange (3, 0)));
            key (w, @"z", 6, cmd); break;
          case 57:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"😀x你中\n😀x你中"]);
            key (w, @";", 41, cmd); break;
          case 58:
            CHECK ([v.string isEqualToString:@"(oops ]"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (6, 0)));
            key (w, @"y", 16, cmd); break;
          case 59:
            CHECK (!w.documentEdited && [v.string hasPrefix:@"😀"]);
            key (w, @"9", 25, cmd); break;
          case 60:
            CHECK (prompts == 8);
            [v insertText:@"!" replacementRange:v.selectedRange];
            break;
          case 61:
            CHECK (w.documentEdited);
            key (w, @"z", 6, cmd); break;
          case 62:
            CHECK (!w.documentEdited);
            key (w, @"6", 22, cmd); break;
          case 63:
            if (![v.string hasPrefix:@"(define"])
              {
                step = 62;
                break;
              }
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (9, 0)));
            key (w, @"y", 16, cmd); break;
          case 64:
            CHECK ([v.string hasPrefix:@"😀"]);
            key (w, @";", 41, cmd); break;
          case 65:
            CHECK ([v.string isEqualToString:@"(oops ]"]);
            key (w, @"5", 23, cmd); break;
          case 66:
            CHECK (prompts == 9);
            key (w, @"y", 16, cmd); break;
          case 67:
            CHECK ([v.string hasPrefix:@"😀"]);
            key (w, @"6", 22, cmd); break;
          case 68:
            if (![v.string isEqualToString:@"(oops ]"])
              {
                step = 67;
                break;
              }
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (7, 0)));
            key (w, @"n", 45, cmd); break;
          case 69:
            CHECK (!v.string.length && !w.documentEdited);
            [v insertText:@"test" replacementRange:v.selectedRange];
            break;
          case 70:
            key (w, @"P", 35, cmd | NSEventModifierFlagShift); break;
          case 71:
            CHECK (prompts == 10 && [v.string isEqualToString:@"test\ntest\ntest"]);
            key (w, @"s", 1, cmd); break;
          case 72:
            CHECK (prompts == 11 && !w.documentEdited && [w.title hasSuffix:@".new.scm"]);
            v.selectedRange = NSMakeRange (v.string.length, 0);
            [v insertText:@" string-lengt" replacementRange:v.selectedRange];
            step = 79;
            break;
          case 79:
            key (w, @"\\", 42, cmd); break;
          case 80:
            CHECK ([v.string hasSuffix:@" string-length"] && w.documentEdited);
            key (w, @"z", 6, cmd); break;
          case 81:
            CHECK ([v.string hasSuffix:@" string-lengt"]);
            key (w, @"z", 6, cmd); break;
          case 82:
            CHECK ([v.string isEqualToString:@"test\ntest\ntest"] && !w.documentEdited);
            step = 73;
            [NSApp.delegate application:NSApp openFiles:@[path]];
            break;
          case 73:
            CHECK ([v.string isEqualToString:@"external"]);
            key (w, @"4", 21, cmd); break;
          case 74:
            if (![v isKindOfClass:NSClassFromString (@"CFGridView")]) exit (8);
            key (w, @"p", 35, 0);
            key (w, @"w", 13, 0);
            key (w, @"d", 2, 0);
            key (w, @"\r", 36, 0); break;
          case 75:
            if (![[v accessibilityValue] containsString:path.stringByDeletingLastPathComponent.lastPathComponent])
              {
                step = 75;
                break;
              }
            terminalInput = child (v, @"ChezTerminalInput");
            [terminalInput setMarkedText:@"ni" selectedRange:NSMakeRange (2, 0)
                       replacementRange:terminalInput.selectedRange];
            if (!terminalInput.hasMarkedText) exit (8);
            key (w, @"4", 21, cmd); break;
          case 76:
            CHECK ([v.string isEqualToString:@"external"] && !w.documentEdited);
            CHECK (!terminalInput.superview && !terminalInput.string.length);
            key (w, @"4", 21, cmd); break;
          case 77:
            if (![[v accessibilityValue] containsString:path.stringByDeletingLastPathComponent.lastPathComponent]) exit (9);
            if (!child (v, @"ChezTerminalInput") || child (v, @"ChezTerminalInput") == terminalInput
                || [child (v, @"ChezTerminalInput") hasMarkedText]) exit (9);
            key (w, @"e", 14, 0);
            key (w, @"x", 7, 0);
            key (w, @"i", 34, 0);
            key (w, @"t", 17, 0);
            key (w, @"\r", 36, 0); break;
          case 78:
            if (![v isKindOfClass:NSTextView.class])
              {
                step = 78;
                break;
              }
            CHECK ([v.string isEqualToString:@"external"] && !w.documentEdited);
            [NSApp.delegate application:NSApp openFiles:@[[path stringByAppendingString:@".org"]]];
            step = 83;
            break;
          case 83:
            CHECK ([v.string hasPrefix:@"* TODO 计划"]);
            v.selectedRange = [v.string rangeOfString:@"中文"];
            break;
          case 84:
            key (w, @"\r", 36, cmd); break;
          case 85:
            CHECK ([v.string containsString:@"[1/1]\n- [X]"] && w.documentEdited);
            key (w, @"z", 6, cmd); break;
          case 86:
            CHECK ([v.string containsString:@"[0/1]\n- [ ]"] && !w.documentEdited);
            key (w, @"Z", 6, cmd | NSEventModifierFlagShift); break;
          case 87:
            key (w, @"T", 17, cmd | NSEventModifierFlagShift); break;
          case 88:
            CHECK ([v.string hasPrefix:@"* DONE 计划🌟 [1/1]"]);
            key (w, @"s", 1, cmd); break;
          case 89:
            CHECK (!w.documentEdited);
            key (w, @"F", 3, cmd | NSEventModifierFlagShift); break;
          case 90:
            CHECK (filtering == 3 && v.selectedRange.location == [v.string rangeOfString:@"- [X]"].location);
            key (w, @"G", 5, cmd | NSEventModifierFlagShift); break;
          case 91:
            CHECK (filtering == 5 && [v.string hasPrefix:@"test\n"] && v.selectedRange.location == 5);
            key (w, @"y", 16, cmd); break;
          case 92:
            CHECK ([v.string hasPrefix:@"* DONE"] && v.selectedRange.location == [v.string rangeOfString:@"- [X]"].location);
            key (w, @"I", 34, cmd | NSEventModifierFlagShift); break;
          case 93:
            CHECK (filtering == 6 && !w.documentEdited && v.selectedRange.location == [v.string rangeOfString:@"- [X]"].location);
            click_character (v, [v.string rangeOfString:@"[X]"].location + 1); break;
          case 94:
            CHECK (w.documentEdited && [v.string containsString:@"[0/1]\n- [ ]"]);
            key (w, @"z", 6, cmd); break;
          case 95:
            CHECK (!w.documentEdited);
            click_character (v, [v.string rangeOfString:@"[X]" options:NSBackwardsSearch].location); break;
          case 96:
            CHECK (!w.documentEdited && [v.string containsString:@"[1/1]\n- [X]"]);
            key (w, @"W", 13, cmd | NSEventModifierFlagShift); break;
          case 97:
            CHECK (!v.editable && !NSApp.modalWindow);
            CHECK ([v.string hasPrefix:@"Workbench\n"] && [v.string containsString:@"Actions\n"]
                   && [v.string containsString:@"Recent Files\n"] && [v.string containsString:@"Projects\n"]);
            key (w, @"/", 44, 0); break;
          case 98:
            {
              CHECK (filtering == 8 && [v.string hasPrefix:@"Workbench\n"] && !v.editable);
              NSRange link = [v.string rangeOfString:@"Project file"];
              CHECK (link.location != NSNotFound);
              click_character (v, link.location);
              break;
            }
          case 99:
            CHECK (filtering == 10 && [v.string hasPrefix:@"(define (answer"]);
            key (w, @"J", 38, cmd | NSEventModifierFlagShift); break;
          case 100:
            CHECK (!v.editable && [v.string containsString:@"../"]);
            CHECK ([v.string containsString:@"two.org"] && [v.string containsString:@"lib.scm"]);
            key (w, @"/", 44, 0); break;
          case 101:
            CHECK (filtering == 12 && !v.editable);
            CHECK (v.selectedRange.location == [v.string rangeOfString:@"two.org"].location);
            key (w, @"\r", 36, 0); break;
          case 102:
            CHECK (filtering == 12 && [v.string hasPrefix:@"* DONE"]);
            key (w, @"y", 16, cmd); break;
          case 103:
            {
              static BOOL fromDired;
              if (!fromDired)
                {
                  CHECK (!v.editable && [v.string containsString:@"../"]);
                  fromDired = YES;
                  step = 103;
                  key (w, @"y", 16, cmd);
                  break;
                }
              CHECK ([v.string hasPrefix:@"(define (answer"]);
              // Exercise AppKit's actual text transfer without touching
              // the user's general pasteboard.
              NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
              [v setSelectedRange:[v.string rangeOfString:@"answer"]];
              CHECK ([v writeSelectionToPasteboard:board types:v.writablePasteboardTypes]);
              CHECK ([[board stringForType:NSPasteboardTypeString] isEqualToString:@"answer"]);
              [board releaseGlobally];
              break;
            }
          case 104:
            {
              NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
              [board clearContents];
              [board setString:@"粘贴😀" forType:NSPasteboardTypeString];
              [v setSelectedRange:NSMakeRange (v.string.length, 0)];
              CHECK ([v readSelectionFromPasteboard:board]);
              [board releaseGlobally];
              break;
            }
          case 105:
            CHECK ([v.string hasSuffix:@"粘贴😀"]);
            key (w, @"V", 9, cmd | NSEventModifierFlagShift); break;
          case 106:
            CHECK (filtering == 14 && [v.string isEqualToString:@"(define (answer) 42)answer"]);
            key (w, @"z", 6, cmd); break;
          case 107:
            CHECK ([v.string hasSuffix:@"粘贴😀"]);
            key (w, @"z", 6, cmd); break;
          case 108:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"(define (answer) 42)"]);
            first = v;
            key (w, @"3", 20, cmd); break;
          case 109:
            CHECK ([(NSSplitView *)v.enclosingScrollView.superview isVertical]);
            key (w, @"2", 19, cmd); break;
          case 110:
            CHECK (![(NSSplitView *)v.enclosingScrollView.superview isVertical]
                   && v.enclosingScrollView.superview.subviews.count == 2);
            key (w, @"E", 14, cmd | NSEventModifierFlagShift); break;
          case 111:
            CHECK (v != first && [v.string isEqual:first.string]);
            second = v;
            key (w, @"E", 14, cmd | NSEventModifierFlagShift); break;
          case 112:
            CHECK (v != first && v != second && [v.string isEqual:first.string]);
            [v insertText:@"字" replacementRange:NSMakeRange (0, 0)]; break;
          case 113:
            CHECK ([first.string hasPrefix:@"字"] && [second.string isEqual:v.string]);
            key (w, @"z", 6, cmd); break;
          case 114:
            CHECK (!w.documentEdited && [first.string isEqual:v.string]);
            key (w, @"1", 18, cmd); break;
          case 115:
            CHECK (v.enclosingScrollView.superview.subviews.count == 1);
            key (w, @"[", 33, cmd); break;
          case 116:
            CHECK (v.enclosingScrollView.superview.subviews.count == 2);
            CHECK (v.enclosingScrollView.rulersVisible && v.font.pointSize == 17);
            // The bundled profile starts in Lacold Rainbow Light (#3874ac).
            CHECK (fabs (v.insertionPointColor.blueComponent - 0xac / 255.0) < 0.01);
            CHECK ([v.layoutManager temporaryAttribute:NSForegroundColorAttributeName
                                       atCharacterIndex:1 effectiveRange:NULL]);
            key (w, @"L", 37, cmd | NSEventModifierFlagShift); break;
          case 117:
            CHECK (!w.documentEdited && v.backgroundColor.redComponent < 0.2);
            CHECK (fabs (v.insertionPointColor.blueComponent - 0xc2 / 255.0) < 0.01);
            CHECK (fabs ([v.selectedTextAttributes[NSBackgroundColorAttributeName] redComponent]
                         - 56 / 255.0) < 0.01);
            [v setSelectedRange:NSMakeRange (0, 0)];
            [v setMarkedText:@"zhong" selectedRange:NSMakeRange (5, 0)
             replacementRange:NSMakeRange (NSNotFound, 0)]; break;
          case 118:
            CHECK (v.hasMarkedText && !w.documentEdited);
            [v insertText:@"中👩‍💻" replacementRange:NSMakeRange (NSNotFound, 0)]; break;
          case 119:
            CHECK (!v.hasMarkedText && w.documentEdited && [v.string hasPrefix:@"中👩‍💻("]);
            key (w, @"z", 6, cmd); break;
          case 120:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"(define (answer) 42)"]);
            key (w, @"=", 24, cmd); break;
          case 121:
            CHECK (v.font.pointSize == 18);
            key (w, @"+", 24, cmd | NSEventModifierFlagShift); break;
          case 122:
            CHECK (v.font.pointSize == 19);
            key (w, @"-", 27, cmd); break;
          case 123:
            CHECK (v.font.pointSize == 18);
            key (w, @"0", 29, cmd); break;
          case 124:
            CHECK (v.font.pointSize == 17);
            key (w, @"t", 17, cmd); break;
          case 125:
            CHECK (v.enclosingScrollView.superview.subviews.count == 1 && !w.documentEdited);
            key (w, @"w", 13, cmd); break;
          case 126:
            CHECK (v.enclosingScrollView.superview.subviews.count == 2 && !w.documentEdited);
            key (w, @";", 41, NSEventModifierFlagControl);
            key (w, @"f", 3, 0); break;
          case 127:
            CHECK (!w.documentEdited);
            v.selectedRange = NSMakeRange (v.string.length, 0);
            [v insertText:@"\nans" replacementRange:NSMakeRange (NSNotFound, 0)]; break;
          case 128:
            CHECK ([v.string hasSuffix:@"\nans"]);
            key (w, @"\t", 48, 0); break;
          case 129:
            CHECK ([v.string hasSuffix:@"\nanswer"]);
            key (w, @"z", 6, cmd); break;
          case 130:
            CHECK ([v.string hasSuffix:@"\nans"]);
            key (w, @"z", 6, cmd); break;
          case 131:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"(define (answer) 42)"]);
            key (w, @";", 41, NSEventModifierFlagControl);
            key (w, @"b", 11, 0); break;
          case 132:
            {
              NSAccessibilityElement *file = nil;
              for (NSView *panel in w.contentView.subviews)
                if ([panel isKindOfClass:NSScrollView.class])
                  {
                    NSView *doc = ((NSScrollView *)panel).documentView;
                    if (![doc.identifier isEqual:@"ChezSidebar"]) continue;
                    for (NSAccessibilityElement *item in doc.accessibilityChildren)
                      if ([[item.accessibilityLabel stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                            isEqualToString:@"two"]) file = item;
                  }
              CHECK (file && [file accessibilityPerformPress]);
              break;
            }
          case 133:
            CHECK ([v.string isEqualToString:@"external"]);
            key (w, @";", 41, NSEventModifierFlagControl);
            key (w, @"b", 11, 0); break;
          case 134:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"external"]);
            v.selectedRange = NSMakeRange (0, 0);
            break;
          case 135:
            key (w, @"\uf703", 124, NSEventModifierFlagOption | NSEventModifierFlagFunction); break;
          case 136:
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (8, 0)));
            key (w, @"\uf702", 123, NSEventModifierFlagOption | NSEventModifierFlagFunction
                 | NSEventModifierFlagShift); break;
          case 137:
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 8)));
            key (w, @"x", 7, 0); break;
          case 138:
            CHECK ([v.string isEqualToString:@"x"] && w.documentEdited);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"u", 32, 0); break;
          case 139:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"external"]);
            [NSApp.delegate application:NSApp openFiles:@[[path stringByAppendingString:@".org"]]];
            break;
          case 140:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"* DONE 计划🌟 [1/1]\n- [X] 中文 😀 [X]\n"]);
            v.selectedRange = [v.string rangeOfString:@"中文"];
            break;
          case 141:
            // C-c C-x C inserts a child. Lowercase c clones a subtree.
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"C", 8, NSEventModifierFlagShift); break;
          case 142:
            CHECK (w.documentEdited && [v.string hasSuffix:@"\n** TODO \n"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (v.string.length - 1, 0)));
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"u", 32, 0); break;
          case 143:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"* DONE 计划🌟 [1/1]\n- [X] 中文 😀 [X]\n"]);
            CHECK (NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"中文"]));
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"z", 6, 0);
            key (w, @"z", 6, 0); break;
          case 144:
            if (![v isKindOfClass:NSClassFromString (@"CFGridView")]) exit (22);
            if (![[v accessibilityValue] containsString:@"chez>"])
              {
                step = 144;
                break;
              }
            key (w, @"(", 25, 0);
            key (w, @"+", 24, 0);
            key (w, @" ", 49, 0);
            key (w, @"6", 22, 0);
            key (w, @" ", 49, 0);
            key (w, @"7", 26, 0);
            key (w, @")", 29, 0);
            key (w, @"\r", 36, 0); break;
          case 145:
            if (![[v accessibilityValue] containsString:@"13"])
              {
                step = 145;
                break;
              }
            key (w, @"4", 21, cmd); break;
          case 146:
            CHECK (!w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            v.selectedRange = [v.string rangeOfString:@"中文"];
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"f", 3, NSEventModifierFlagControl); break;
          case 147:
            CHECK (filtering == 17 && !w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            CHECK (NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"中文"]));
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"f", 3, NSEventModifierFlagControl); break;
          case 148:
            CHECK (filtering == 18 && !v.editable && [v.string containsString:@"../"]);
            CHECK ([v.string containsString:@"one.scm"] && [v.string containsString:@"two.org"]);
            key (w, @"q", 12, 0); break;
          case 149:
            CHECK (!w.documentEdited && v.editable && [v.string hasPrefix:@"* DONE 计划"]);
            CHECK (NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"中文"]));
            CHECK (!v.enclosingScrollView.rulersVisible);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @";", 41, 0);
            key (w, @"n", 45, 0); break;
          case 150:
            {
              NSRulerView *ruler = v.enclosingScrollView.verticalRulerView;
              CHECK (v.enclosingScrollView.rulersVisible && ruler.numberStyle == 1);
              CHECK (ruler.currentLine == 2 && [ruler numberForLine:3] == 3);
              CHECK (!w.documentEdited && NSEqualRanges (v.selectedRange, [v.string rangeOfString:@"中文"]));
              key (w, @"c", 8, NSEventModifierFlagControl);
              key (w, @";", 41, 0);
              key (w, @"R", 15, NSEventModifierFlagShift); break;
            }
          case 151:
            {
              NSRulerView *ruler = v.enclosingScrollView.verticalRulerView;
              CHECK (ruler.numberStyle == 2 && [ruler numberForLine:2] == 2 && [ruler numberForLine:3] == 1);
              v.selectedRange = NSMakeRange (v.string.length, 0);
              break;
            }
          case 152:
            {
              NSRulerView *ruler = v.enclosingScrollView.verticalRulerView;
              CHECK (ruler.currentLine == 3 && [ruler numberForLine:1] == 2 && [ruler numberForLine:3] == 3);
              [NSApp.delegate application:NSApp openFiles:@[path]];
              break;
            }
          case 153:
            CHECK ([v.string isEqualToString:@"external"] && !v.enclosingScrollView.rulersVisible);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @";", 41, 0);
            key (w, @"n", 45, 0); break;
          case 154:
            CHECK (v.enclosingScrollView.rulersVisible && v.enclosingScrollView.verticalRulerView.numberStyle == 1);
            key (w, @"x", 7, NSEventModifierFlagOption); break;
          case 155:
            CHECK (filtering == 20 && !w.documentEdited && !v.enclosingScrollView.rulersVisible);
            [NSApp.delegate application:NSApp openFiles:@[[path stringByAppendingString:@".org"]]];
            break;
          case 156:
            CHECK ([v.string hasPrefix:@"* DONE 计划"] && v.enclosingScrollView.rulersVisible);
            CHECK (v.enclosingScrollView.verticalRulerView.numberStyle == 2);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @";", 41, 0);
            key (w, @"n", 45, 0); break;
          case 157:
            CHECK (!w.documentEdited && !v.enclosingScrollView.rulersVisible);
            v.selectedRange = NSMakeRange (0, 0);
            break;
          case 158:
            // Define and bind a new command in the running editor. It
            // should participate in normal dispatch, undo and help.
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"z", 6, 0);
            key (w, @":", 41, NSEventModifierFlagShift); break;
          case 159:
            CHECK (filtering == 21 && !w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"j", 38, 0); break;
          case 160:
            CHECK (w.documentEdited && [v.string hasPrefix:@"Q* DONE 计划"]);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"u", 32, 0); break;
          case 161:
            CHECK (!w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
            key (w, @"h", 4, NSEventModifierFlagControl);
            key (w, @"m", 46, 0); break;
          case 162:
            CHECK (!v.editable);
            CHECK ([v.string hasPrefix:@"*Help*\n"]);
            CHECK ([v.string containsString:@"C-c j"] && [v.string containsString:@"glyph"]
                   && [v.string containsString:@"display-line-numbers"]);
            key (w, @"q", 12, 0); break;
          case 163:
            CHECK (v.editable && !w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
            key (w, @":", 41, NSEventModifierFlagOption | NSEventModifierFlagShift); break;
          case 164:
            CHECK (filtering == 22 && !w.documentEdited);
            key (w, @"a", 0, NSEventModifierFlagControl); break;
          case 165:
            CHECK (w.documentEdited && [v.string hasPrefix:@"Q* DONE 计划"]);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"u", 32, 0); break;
          case 166:
            CHECK (!w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
            [NSApp.delegate application:NSApp openFiles:@[path]];
            break;
          case 167:
            CHECK ([v.string isEqualToString:@"external"]);
            v.selectedRange = NSMakeRange (v.string.length, 0);
            break;
          case 168:
            // Leaving the Org buffer must give C-a back to AppKit.
            key (w, @"a", 0, NSEventModifierFlagControl); break;
          case 169:
            CHECK (!w.documentEdited && [v.string isEqualToString:@"external"]);
            CHECK (NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
            key (w, @"h", 4, NSEventModifierFlagControl);
            key (w, @"k", 40, 0); break;
          case 170:
            CHECK (filtering == 24 && !v.editable && [v.string hasPrefix:@"*Help*\n"]);
            CHECK ([v.string containsString:@"find-file"] && [v.string containsString:@"C-x C-f"]);
            key (w, @"q", 12, 0); break;
          case 171:
            CHECK (v.editable && !w.documentEdited && [v.string isEqualToString:@"external"]);
            key (w, @"h", 4, NSEventModifierFlagControl);
            key (w, @"k", 40, 0); break;
          case 172:
            CHECK (filtering == 25 && !v.editable && [v.string containsString:@"display-relative-line-numbers-mode"]);
            key (w, @"q", 12, 0); break;
          case 173:
            key (w, @"h", 4, NSEventModifierFlagControl);
            key (w, @"k", 40, 0); break;
          case 174:
            CHECK (filtering == 26 && !v.editable && [v.string containsString:@"eval-expression"]);
            key (w, @"q", 12, 0); break;
          case 175:
            key (w, @"h", 4, NSEventModifierFlagControl);
            key (w, @"k", 40, 0); break;
          case 176:
            CHECK (filtering == 27 && v.editable && !w.documentEdited);
            if (getenv ("CHEZ_VERIFY_METAL"))
              {
                NSDictionary *stats = [v valueForKey:@"metalMetrics"];
                NSLog (@"Chez editor Metal %@", stats);
                CHECK ([stats[@"checked"] integerValue] > 0);
                CHECK (![stats[@"errors"] integerValue] && ![stats[@"failed"] boolValue]);
              }
            CHECK ([v.string isEqualToString:@"external"] && NSEqualRanges (v.selectedRange, NSMakeRange (0, 0)));
            [NSApp.delegate application:NSApp openFiles:@[[path stringByAppendingString:@".org"]]];
            break;
          case 177:
            CHECK ([v.string hasPrefix:@"* DONE 计划"]);
            v.selectedRange = NSMakeRange (0, 0);
            break;
          case 178:
            key (w, @"\t", 48, 0); break;
          case 179:
          case 180:
            {
              BOOL folded = step == 180;
              CHECK (!w.documentEdited && [v.string containsString:@"- [X] 中文 😀"]);
              NSLayoutManager *layout = v.layoutManager;
              [layout ensureLayoutForTextContainer:v.textContainer];
              NSUInteger body = [layout glyphIndexForCharacterAtIndex:[v.string rangeOfString:@"中文"].location];
              CHECK ((([layout propertyForGlyphAtIndex:body] & NSGlyphPropertyNull) != 0) == folded);
              NSRect a = [layout lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL];
              NSRect b = [layout lineFragmentRectForGlyphAtIndex:body effectiveRange:NULL];
              CHECK ((NSMinY (a) == NSMinY (b)) == folded);
              if (folded) key (w, @"\t", 48, 0);
              else
                {
                  key (w, @"h", 4, NSEventModifierFlagControl);
                  key (w, @"k", 40, 0);
                }
              break;
            }
          case 181:
            CHECK (filtering == 28 && !v.editable && [v.string containsString:@"org-cycle"]);
            key (w, @"q", 12, 0); break;
          case 182:
          case 183:
          case 184:
            CHECK (v.editable && !w.documentEdited && [v.string hasPrefix:@"* DONE 计划"]);
            key (w, @"x", 7, NSEventModifierFlagOption); break;
          case 185:
            CHECK (filtering == 31 && v.editable && !w.documentEdited && !v.selectedRange.location);
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"c", 8, 0); break;
          case 186:
            CHECK (v.editable && [v.string containsString:@"* TODO "]);
            [v insertText:@"输入示例" replacementRange:v.selectedRange];
            break;
          case 187:
            CHECK ([v.string containsString:@"* TODO 输入示例"]);
            CHECK (NSIntersectsRect (v.visibleRect, NSInsetRect ([v convertRect:
              [w convertRectFromScreen:[v firstRectForCharacterRange:v.selectedRange actualRange:NULL]]
              fromView:nil], -1, 0)));
            key (w, @"c", 8, NSEventModifierFlagControl);
            key (w, @"c", 8, NSEventModifierFlagControl); break;
          case 188:
            // Finishing capture saves a clean target. Make a separate
            // edit to exercise cancellation and discard on quit.
            CHECK (!w.documentEdited && [v.string containsString:@"* TODO 输入示例"]);
            [v insertText:@"unsaved" replacementRange:v.selectedRange];
            break;
          case 189:
            CHECK (w.documentEdited && [v.string containsString:@"unsaved"]);
            key (w, @"x", 7, NSEventModifierFlagControl);
            key (w, @"q", 12, cmd); break;
          case 190:
            CHECK (prompts == 12 && w.documentEdited && [v.string containsString:@"unsaved"]);
            key (w, @"q", 12, cmd); break;
          case 191:
            NSLog (@"Confirmed quit returned to the editor");
            exit (18);
          }
      }];
    }
}
