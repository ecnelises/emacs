// SPDX-License-Identifier: GPL-3.0-or-later
// An inline field editor, independent of the document's text and undo
// history. Scheme owns completion, candidate selection and path semantics.
#import <Cocoa/Cocoa.h>

static NSString *modified_key (NSEvent *, BOOL, BOOL, BOOL);

@interface CFMiniBuffer : NSView <NSTextFieldDelegate>
@property NSResponder *previous;
@property NSTextField *prompt, *field, *count;
@property NSMutableArray<NSButton *> *rows;
@property NSUInteger used;
@property NSInteger selected;
@property CGFloat lineHeight;
@property int action, capture;
@property NSString *token;
@property BOOL path;
- (void)updateLayout;
@end

@implementation CFMiniBuffer

- (instancetype)initWithTitle:(NSString *)title
{
  if ((self = [super initWithFrame:NSZeroRect]))
    {
      self.identifier = @"ChezMinibufferView";
      self.previous = host.window.firstResponder;
      self.rows = [NSMutableArray array];
      self.prompt = [NSTextField labelWithString:title];
      self.field = [[NSTextField alloc] initWithFrame:NSZeroRect];
      self.count = [NSTextField labelWithString:@""];
      self.count.identifier = @"ChezMinibufferCount";
      self.field.identifier = @"ChezMinibuffer";
      self.field.accessibilityLabel = title;
      self.field.bordered = NO;
      self.field.drawsBackground = NO;
      self.field.focusRingType = NSFocusRingTypeNone;
      self.field.usesSingleLineMode = YES;
      self.field.delegate = self;
      self.field.font = host.view.font;
      self.field.textColor = host.view.textColor;
      self.prompt.font = [NSFont systemFontOfSize:MAX (13, self.field.font.pointSize - 2)
                                           weight:NSFontWeightSemibold];
      self.prompt.lineBreakMode = NSLineBreakByTruncatingMiddle;
      self.prompt.textColor = host.syntaxColors[1] ?: NSColor.controlAccentColor;
      self.count.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
      self.count.textColor = NSColor.secondaryLabelColor;
      self.lineHeight = MAX (24, ceil (self.field.intrinsicContentSize.height) + 5);
      [self addSubview:self.prompt];
      [self addSubview:self.field];
      [self addSubview:self.count];
      [host.window.contentView addSubview:self];
      [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resized:)
                                                name:NSWindowDidResizeNotification object:host.window];
      [self updateLayout];
      [host.window makeFirstResponder:self.field];
      NSTextView *editor = (NSTextView *)self.field.currentEditor;
      editor.automaticQuoteSubstitutionEnabled = NO;
      editor.automaticDashSubstitutionEnabled = NO;
      editor.automaticTextReplacementEnabled = NO;
      editor.automaticSpellingCorrectionEnabled = NO;
    }
  return self;
}

- (void)resized:(NSNotification *)note { [self updateLayout]; }

- (void)updateLayout
{
  NSSize size = self.superview.bounds.size;
  CGFloat w = size.width, h = self.lineHeight;
  NSInteger visible = MIN ((NSInteger)self.used, MAX (1, floor ((size.height * .60 - h - 12) / h)));
  NSInteger top = MAX (0, self.selected + 1 - visible);
  self.frame = NSMakeRect (0, 0, w, 12 + (visible + 1) * h);
  // A label with a trailing space can otherwise elide a short prompt
  // such as "Find file: ~/" at the exact intrinsic width on Retina.
  CGFloat label = MIN (floor (w * .40), ceil (self.prompt.intrinsicContentSize.width) + 8);
  CGFloat right = w - 14 - ceil (self.count.intrinsicContentSize.width);
  self.prompt.frame = NSMakeRect (14, floor (6 + (h - self.prompt.intrinsicContentSize.height) / 2),
                                  label, self.prompt.intrinsicContentSize.height);
  self.field.frame = NSMakeRect (label + 22, floor (6 + (h - self.field.intrinsicContentSize.height) / 2),
                                 MAX (1, right - label - 28), self.field.intrinsicContentSize.height);
  self.count.frame = NSMakeRect (right, floor (6 + (h - self.count.intrinsicContentSize.height) / 2),
                                 w - 14 - right, self.count.intrinsicContentSize.height);
  for (NSInteger i = 0; i < (NSInteger)self.rows.count; ++i)
    {
      NSButton *row = self.rows[i];
      row.hidden = i < top || i >= top + visible;
      if (!row.hidden)
        row.frame = NSMakeRect (14, 6 + h * (visible - i + top), w - 28, h);
    }
  self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty
{
  [host.view.backgroundColor setFill];
  NSRectFill (self.bounds);
  [NSColor.separatorColor setFill];
  NSRectFill (NSMakeRect (0, NSHeight (self.bounds) - 1, NSWidth (self.bounds), 1));
  if (self.selected >= 0 && self.selected < (NSInteger)self.used)
    {
      NSRect r = self.rows[self.selected].frame;
      NSColor *color = host.view.selectedTextAttributes[NSBackgroundColorAttributeName];
      [(color ?: NSColor.selectedTextBackgroundColor) setFill];
      NSRectFill (NSInsetRect (r, -14, 0));
      [self.prompt.textColor setFill];
      NSRectFill (NSMakeRect (0, r.origin.y, 3, r.size.height));
    }
}

- (void)choose:(NSButton *)button { self.action = 100 + (int)button.tag; }

- (void)addRow:(NSString *)label
{
  if (self.used == self.rows.count)
    {
      NSButton *row = [NSButton buttonWithTitle:@"" target:self action:@selector(choose:)];
      row.identifier = @"ChezCandidate";
      row.tag = self.used;
      row.bordered = NO;
      row.alignment = NSTextAlignmentLeft;
      row.lineBreakMode = NSLineBreakByTruncatingMiddle;
      [self addSubview:row];
      [self.rows addObject:row];
    }
  self.rows[self.used++].attributedTitle = [[NSAttributedString alloc] initWithString:label
          attributes:@{ NSForegroundColorAttributeName:self.field.textColor,
                        NSFontAttributeName:self.field.font }];
}

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)sel
{
  if (view.hasMarkedText) return NO;
  if (sel == @selector(cancelOperation:)) self.action = -1;
  else if (sel == @selector(insertNewline:)) self.action = 1;
  else if (sel == @selector(insertTab:)) self.action = 2;
  else if (sel == @selector(moveDown:)) self.action = 3;
  else if (sel == @selector(moveUp:)) self.action = 4;
  else if (sel == @selector(insertBacktab:)) self.action = 7;
  else return NO;
  return YES;
}

- (void)handleEvent:(NSEvent *)event
{
  if (event.window == host.window && event.type == NSEventTypeLeftMouseDown)
    {
      NSPoint p = [self.superview convertPoint:event.locationInWindow fromView:nil];
      if (NSPointInRect (p, self.superview.bounds) && !NSPointInRect (p, self.frame))
        {
          self.action = -1;
          return;
        }
    }
  if (event.window == host.window && event.type == NSEventTypeKeyDown)
    {
      NSString *key = event.charactersIgnoringModifiers.lowercaseString;
      NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagControl
        | NSEventModifierFlagCommand | NSEventModifierFlagOption);
      BOOL ctrl = flags == NSEventModifierFlagControl;
      NSTextView *editor = (NSTextView *)self.field.currentEditor;
      if (ctrl && [key isEqualToString:@"g"]) self.action = -1;
      else if (flags == NSEventModifierFlagCommand)
        {
          // The main menu's Undo item targets the document explicitly.
          // Keep clipboard and undo within the field editor instead.
          if ([key isEqualToString:@"a"]) [editor selectAll:nil];
          else if ([key isEqualToString:@"v"]) [editor pasteAsPlainText:nil];
          else if ([key isEqualToString:@"c"]) [editor copy:nil];
          else if ([key isEqualToString:@"x"]) [editor cut:nil];
          else if ([key isEqualToString:@"z"])
            {
              if (event.modifierFlags & NSEventModifierFlagShift) [editor.undoManager redo];
              else [editor.undoManager undo];
            }
          else [NSApp sendEvent:event];
          return;
        }
      else if (!editor.hasMarkedText)
        {
          if (event.keyCode == 53) self.action = -1;
          // Describe Key accepts ordinary text filtering until a chord
          // starts a sequence. Its suffix keys never edit the query.
          else if (self.capture && editor && event.keyCode == 48 && !flags && !editor.string.length)
            {
              self.token = (event.modifierFlags & NSEventModifierFlagShift) ? @"S-TAB" : @"TAB";
              self.action = 9;
            }
          else if (editor && key.length && !(flags & NSEventModifierFlagCommand)
                   && (self.capture == 2 || (self.capture == 1 && flags && !editor.string.length)))
            {
              BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
              self.token = flags ? modified_key (event, (flags & NSEventModifierFlagControl) != 0,
                                                 (flags & NSEventModifierFlagOption) != 0, shift)
                : shift ? event.charactersIgnoringModifiers.uppercaseString : event.charactersIgnoringModifiers;
              self.action = 9;
            }
          else if (self.path && event.keyCode == 51
              && NSEqualRanges (editor.selectedRange, NSMakeRange (editor.string.length, 0))
              && (flags == NSEventModifierFlagOption
                  || (!flags && (!editor.string.length || [editor.string hasSuffix:@"/"]))))
            self.action = 8;
          else if (ctrl && [key isEqualToString:@"n"]) self.action = 3;
          else if (ctrl && [key isEqualToString:@"p"]) self.action = 4;
          else if ((ctrl && [key isEqualToString:@"l"])
                   || (flags == NSEventModifierFlagOption && event.keyCode == 126))
            self.action = 5;
          else if (ctrl && [key isEqualToString:@"j"]) self.action = 6;
        }
      if (self.action != 0) return;
    }
  [NSApp sendEvent:event];
}
@end

static CFMiniBuffer *mini;

void
cf_gui_mini_set (const char *input)
{
  @autoreleasepool
    {
      NSString *s = [NSString stringWithUTF8String:input];
      mini.field.stringValue = s;
      NSTextView *editor = (NSTextView *)mini.field.currentEditor;
      editor.selectedRange = NSMakeRange (s.length, 0);
      [editor scrollRangeToVisible:editor.selectedRange];
    }
}

void
cf_gui_mini_open (const char *title, const char *initial)
{
  @autoreleasepool
    {
      mini = [[CFMiniBuffer alloc] initWithTitle:[NSString stringWithUTF8String:title]];
      cf_gui_mini_set (initial);
    }
}

void
cf_gui_mini_title (const char *title)
{
  @autoreleasepool
    {
      mini.prompt.stringValue = [NSString stringWithUTF8String:title];
      mini.field.accessibilityLabel = mini.prompt.stringValue;
    }
}

void
cf_gui_mini_row (const char *label)
{
  @autoreleasepool { [mini addRow:[NSString stringWithUTF8String:label]]; }
}

int
cf_gui_mini_read (int total, int selected)
{
  @autoreleasepool
    {
      mini.action = 0;
      mini.token = nil;
      mini.selected = selected;
      mini.count.stringValue = total > 0 ? [NSString stringWithFormat:@"%d", total] : @"";
      [mini updateLayout];
      [NSApp updateWindows];
      NSTextView *editor = (NSTextView *)mini.field.currentEditor;
      NSString *before = editor.string.copy;
      // Pull events only until committed text changes or a key selects an
      // action. Never call back into Scheme or filter a partial IME preedit.
      while (editor && !host.action && !host.files.count && !mini.action
             && (editor.hasMarkedText || [before isEqualToString:editor.string]))
        @autoreleasepool
          {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                untilDate:[NSDate dateWithTimeIntervalSinceNow:.05]
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [mini handleEvent:event];
            [NSApp updateWindows];
            editor = (NSTextView *)mini.field.currentEditor;
          }
      host.payload = [(mini.token ?: editor.string ?: mini.field.stringValue)
                       dataUsingEncoding:NSUTF8StringEncoding];
      mini.capture = 0;
      mini.used = 0;
      if (!host.payload || host.action || host.files.count || mini.action < 0
          || (!editor && !mini.action))
        return -1;
      return (int)host.payload.length;
    }
}

void cf_gui_mini_path (void) { mini.path = YES; }
void cf_gui_mini_keys (int capture) { mini.capture = capture; }
int cf_gui_mini_action (void) { return mini.action; }

void
cf_gui_mini_close (void)
{
  @autoreleasepool
    {
      [host.window makeFirstResponder:mini.previous ?: host.view];
      [mini removeFromSuperview];
      mini = nil;
    }
}
