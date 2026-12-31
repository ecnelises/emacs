// SPDX-License-Identifier: GPL-3.0-or-later
// An inline field editor, independent of the document's text and undo
// history. Scheme owns completion, candidate selection and path semantics.
#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import "chez-canvas.h"
#import "chez-metal.h"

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
@property BOOL path, keyMenu, scanning, multiline;
@property BOOL direct;
@property (readonly) NSDictionary *metalMetrics;
@property (readonly) NSData *metalReadback;
- (void)paintRows;
- (void)updateLayout;
@end

// Only the labels and their background are scene data. Keep the actual
// field editor, button targets, titles, identifiers, accessibility tree,
// input method and hit testing in AppKit.
@interface CFMiniSurface : NSView
@property (readonly) NSColor *backgroundColor;
@end
@interface CFMiniLabel : NSTextField
@end
@interface CFMiniCandidate : NSButton
@end

@implementation CFMiniSurface
- (BOOL)isFlipped { return YES; }
- (BOOL)isAccessibilityElement { return NO; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (NSColor *)backgroundColor { return host.view.backgroundColor ?: NSColor.textBackgroundColor; }
- (void)drawRect:(NSRect)dirty { [(CFMiniBuffer *)self.superview paintRows]; }
- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  self.needsDisplay = YES;
}
@end

@implementation CFMiniLabel
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)dirty
{
  if (!NSGraphicsContext.currentContext.isDrawingToScreen || ![(CFMiniBuffer *)self.superview direct])
    [super drawRect:dirty];
}
@end

@implementation CFMiniCandidate
- (BOOL)wantsUpdateLayer { return NO; }
- (void)drawRect:(NSRect)dirty
{
  if (!NSGraphicsContext.currentContext.isDrawingToScreen || ![(CFMiniBuffer *)self.superview direct])
    [super drawRect:dirty];
}
@end

static NSTextField *
mini_label (NSString *title)
{
  NSTextField *label = [[CFMiniLabel alloc] initWithFrame:NSZeroRect];
  label.bordered = label.editable = label.selectable = label.drawsBackground = NO;
  label.usesSingleLineMode = YES;
  label.lineBreakMode = NSLineBreakByTruncatingMiddle;
  label.stringValue = title;
  return label;
}

static CTLineRef
mini_line (NSString *string, NSFont *font, CGFloat width)
{
  if (!string.length || !font || width < 1) return NULL;
  NSDictionary *attrs = @{NSFontAttributeName:font};
  NSAttributedString *text = [[NSAttributedString alloc] initWithString:string attributes:attrs];
  CTLineRef line = CTLineCreateWithAttributedString ((__bridge CFAttributedStringRef)text);
  if (!line) return NULL;
  if (CTLineGetTypographicBounds (line, NULL, NULL, NULL) > width)
    {
      NSAttributedString *suffix = [[NSAttributedString alloc] initWithString:@"…" attributes:attrs];
      CTLineRef dots = CTLineCreateWithAttributedString ((__bridge CFAttributedStringRef)suffix);
      CTLineRef shortLine = CTLineCreateTruncatedLine (line, width, kCTLineTruncationMiddle, dots);
      CFRelease (dots);
      CFRelease (line);
      line = shortLine;
    }
  return line;
}

static void
mini_text (CFTextFrame *frame, NSString *string, NSFont *font, NSColor *ink, NSRect rect, CGFloat y)
{
  CTLineRef line = mini_line (string, font, rect.size.width - 4);
  if (!line) return;
  for (id item in (__bridge NSArray *)CTLineGetGlyphRuns (line))
    {
      CTRunRef run = (__bridge CTRunRef)item;
      NSDictionary *style = (__bridge NSDictionary *)CTRunGetAttributes (run);
      NSFont *actual = style[NSFontAttributeName] ?: font;
      CFIndex count = CTRunGetGlyphCount (run);
      for (CFIndex i = 0; i < count; i += 64)
        {
          CGGlyph glyphs[64];
          CGPoint positions[64];
          CFRange range = CFRangeMake (i, MIN (count - i, 64));
          CTRunGetGlyphs (run, range, glyphs);
          CTRunGetPositions (run, range, positions);
          for (CFIndex j = 0; j < range.length; ++j)
            {
              positions[j].x += NSMinX (rect) + 2;
              positions[j].y = y - positions[j].y;
            }
          [frame glyphs:glyphs positions:positions count:range.length font:actual ink:ink
                   bold:NO italic:NO];
        }
    }
  CFRelease (line);
}

static void
mini_fill (CFTextFrame *frame, NSRect rect, NSColor *color)
{
  if (frame) [frame fill:rect color:color above:NO];
  else { [color setFill]; NSRectFill (rect); }
}

@implementation CFMiniBuffer
{
  CFMiniSurface *surface;
  CFMetalCanvas *canvas;
  NSRange visibleRows;
  NSString *beforePreedit;
  NSRange preeditSelection;
  BOOL failed;
}

- (instancetype)initWithTitle:(NSString *)title multiline:(BOOL)multiline
{
  if ((self = [super initWithFrame:NSZeroRect]))
    {
      self.identifier = @"ChezMinibufferView";
      self.wantsLayer = YES;
      surface = [[CFMiniSurface alloc] initWithFrame:self.bounds];
      surface.wantsLayer = YES;
      [self addSubview:surface];
      self.previous = host.window.firstResponder;
      self.rows = [NSMutableArray array];
      self.prompt = mini_label (title);
      self.field = [[NSTextField alloc] initWithFrame:NSZeroRect];
      self.count = mini_label (@"");
      self.count.identifier = @"ChezMinibufferCount";
      self.field.identifier = @"ChezMinibuffer";
      self.field.accessibilityLabel = title;
      self.field.bordered = NO;
      self.field.drawsBackground = NO;
      self.field.focusRingType = NSFocusRingTypeNone;
      self.multiline = multiline;
      self.field.usesSingleLineMode = !multiline;
      if (multiline)
        {
          self.field.cell.wraps = YES;
          self.field.cell.scrollable = NO;
          self.field.lineBreakMode = NSLineBreakByCharWrapping;
        }
      self.field.delegate = self;
      self.field.font = editor_font (NO, 0, NO);
      self.field.textColor = host.syntaxColors.firstObject ?: host.view.textColor ?: NSColor.textColor;
      self.prompt.font = editor_font (NO, 0, YES);
      self.prompt.lineBreakMode = NSLineBreakByTruncatingMiddle;
      self.prompt.textColor = host.syntaxColors[1] ?: NSColor.controlAccentColor;
      self.count.font = editor_font (NO, -2, NO);
      self.count.textColor = [self.field.textColor colorWithAlphaComponent:0.68];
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
      editor.font = self.field.font;
      editor.typingAttributes = @{NSFontAttributeName:self.field.font,
                                  NSForegroundColorAttributeName:self.field.textColor};
      editor.insertionPointColor = host.view.insertionPointColor;
      editor.selectedTextAttributes = host.view.selectedTextAttributes;
      editor.automaticQuoteSubstitutionEnabled = NO;
      editor.automaticDashSubstitutionEnabled = NO;
      editor.automaticTextReplacementEnabled = NO;
      editor.automaticSpellingCorrectionEnabled = NO;
    }
  return self;
}

- (void)resized:(NSNotification *)note { [self updateLayout]; }

// AppKit lends NSTextField a shared field editor. Text committed by an
// input method can leave a different font both on the new English text
// and in typingAttributes. Leave marked text and CJK-only runs alone.
- (void)restoreInputFont:(NSTextView *)input
{
  NSFont *font = self.field.font;
  if (!input || !font || input.hasMarkedText) return;
  NSTextStorage *storage = input.textStorage;
  for (NSUInteger i = 0; i < storage.length;)
    {
      NSRange run;
      NSFont *actual = [storage attribute:NSFontAttributeName atIndex:i effectiveRange:&run];
      if (![font isEqual:actual]
          && [storage.string rangeOfCharacterFromSet:[NSCharacterSet characterSetWithRange:NSMakeRange (32, 95)]
                                             options:0 range:run].location != NSNotFound)
        [storage addAttribute:NSFontAttributeName value:font range:run];
      i = NSMaxRange (run);
    }
  if (![font isEqual:input.typingAttributes[NSFontAttributeName]])
    {
      NSMutableDictionary *typing = [input.typingAttributes mutableCopy] ?: [NSMutableDictionary dictionary];
      typing[NSFontAttributeName] = font;
      input.typingAttributes = typing;
    }
}

- (void)updateLayout
{
  NSSize size = self.superview.bounds.size;
  CGFloat w = size.width, h = self.lineHeight;
  if (self.keyMenu)
    {
      w = MIN (w, MAX (440, 32 * self.field.font.pointSize));
      h = self.lineHeight + 4;
    }
  NSInteger visible = MIN ((NSInteger)self.used, MAX (1, floor ((size.height * .60 - h - 12) / h)));
  NSInteger top = MAX (0, MIN ((NSInteger)self.used, self.selected + 1) - visible);
  visibleRows = NSMakeRange (top, visible);
  CGFloat height = 12 + (visible + 1) * h;
  CGFloat right = w - 14 - ceil (self.count.intrinsicContentSize.width) - 6;
  // The two text cells both inset their first glyph by two points. Place
  // the input at the typographic end of the prompt, including a trailing
  // space or a truncated directory. Never add a gap inside a file name.
  CGFloat limit = floor (w * (self.path ? .63 : .45));
  CTLineRef line = mini_line (self.prompt.stringValue, self.prompt.font, limit);
  CGFloat advance = line ? CTLineGetTypographicBounds (line, NULL, NULL, NULL) : 0;
  if (line) CFRelease (line);
  CGFloat scale = self.window.backingScaleFactor ?: 1;
  CGFloat x = 14 + round (advance * scale) / scale;
  if (!self.path && ![self.prompt.stringValue hasSuffix:@" "]) x += 8;
  CGFloat promptY = 6 + (self.keyMenu ? visible * h : 0);
  NSTextView *input = (NSTextView *)self.field.currentEditor;
  CGFloat fieldHeight = self.multiline ? self.prompt.intrinsicContentSize.height
                                        : self.field.intrinsicContentSize.height;
  CGFloat y = floor (promptY + (h - fieldHeight) / 2);
  CGFloat width = MAX (1, right - x - 6);
  if (self.multiline && input)
    {
      // Retain real line endings, including a blank final line. Keep the
      // shared field editor alive while resizing so IME and undo survive.
      if (NSWidth (self.field.frame) != width)
        [self.field setFrameSize:NSMakeSize (width, NSHeight (self.field.frame))];
      NSLayoutManager *manager = input.layoutManager;
      [manager ensureLayoutForTextContainer:input.textContainer];
      CGFloat used = MAX (NSMaxY ([manager usedRectForTextContainer:input.textContainer]),
                          NSMaxY (manager.extraLineFragmentRect));
      CGFloat extra = MAX (0, MIN (ceil (used) - fieldHeight,
                                   MIN (9 * h, floor (size.height * .45) - height)));
      height += extra;
      fieldHeight += extra;
      promptY += extra;
    }
  if (self.keyMenu)
    self.frame = NSMakeRect (floor ((size.width - w) / 2),
                             MAX (0, floor ((size.height - height) / 2)), w, height);
  else self.frame = NSMakeRect (0, 0, w, height);
  surface.frame = self.bounds;
  self.field.frame = NSMakeRect (x, y, width, fieldHeight);
  CGFloat baseline = y + self.field.lastBaselineOffsetFromBottom;
  // Keep the path stationary when the field editor substitutes a taller
  // font for Han or marked text. The cell alone doesn't know its baseline.
  [self restoreInputFont:input];
  if (self.multiline)
    {
      baseline = floor (promptY + (h - self.prompt.intrinsicContentSize.height) / 2)
                 + self.prompt.lastBaselineOffsetFromBottom;
      if (input && !input.hasMarkedText) [input scrollRangeToVisible:input.selectedRange];
    }
  else if (input.string.length)
    {
      NSLayoutManager *manager = input.layoutManager;
      [manager ensureLayoutForTextContainer:input.textContainer];
      NSRect fragment = [manager lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL];
      NSPoint p = [manager locationForGlyphAtIndex:0];
      p.y += NSMinY (fragment) + input.textContainerOrigin.y;
      CGFloat offset = baseline - [self convertPoint:p fromView:input].y;
      if (fabs (offset) * scale > .5)
        [self.field setFrameOrigin:NSMakePoint (x, y + round (offset * scale) / scale)];
    }
  self.prompt.frame = NSMakeRect (14, baseline - self.prompt.lastBaselineOffsetFromBottom,
                                  MIN (limit, ceil (advance) + 1) + 4, self.prompt.intrinsicContentSize.height);
  self.count.frame = NSMakeRect (right, floor (promptY + (h - self.count.intrinsicContentSize.height) / 2),
                                 w - 14 - right, self.count.intrinsicContentSize.height);
  for (NSInteger i = 0; i < (NSInteger)self.rows.count; ++i)
    {
      NSButton *row = self.rows[i];
      row.hidden = i < top || i >= top + visible;
      if (!row.hidden)
        row.frame = NSMakeRect (14, 6 + h * (visible - i + top - (self.keyMenu ? 1 : 0)), MAX (1, w - 28), h);
    }
  surface.needsDisplay = YES;
  CFCompositionMoved (input);
}

- (NSDictionary *)metalMetrics { return canvas.metrics; }
- (NSData *)metalReadback { return canvas.readback; }

- (void)viewWillMoveToWindow:(NSWindow *)window
{
  if (window != self.window)
    {
      [canvas detach];
      canvas = nil;
      failed = NO;
    }
  [super viewWillMoveToWindow:window];
}

- (void)paintRows
{
  BOOL screen = NSGraphicsContext.currentContext.isDrawingToScreen;
  CGFloat scale = self.window.backingScaleFactor;
  CFTimeInterval start = CACurrentMediaTime ();
  NSRect visible = surface.bounds;
  CFTextFrame *packet = nil;
  if (screen)
    {
      [CATransaction begin];
      [CATransaction setDisableActions:YES];
      // A one-key menu can be the only frame drawn before the command
      // blocks. Keep its prompt and buttons on the native AppKit path.
      BOOL enabled = !self.keyMenu && CFMetalTextView.rendererMode == 1
        && surface.layer && surface.window && scale > 0 && !NSIsEmptyRect (visible);
      if (canvas.failed) failed = YES;
      if (!enabled) failed = NO;
      if (canvas && (!enabled || failed || ![canvas matches:surface visible:visible scale:scale]))
        {
          [canvas detach];
          canvas = nil;
        }
      if (enabled && !failed && !canvas)
        {
          canvas = [[CFMetalCanvas alloc] initWithView:surface visible:visible scale:scale];
          if (!canvas) failed = YES;
        }
      if (canvas)
        packet = [[CFTextFrame alloc] initWithView:surface visible:visible scale:scale];
      if (self.direct != (packet != nil))
        {
          self.direct = packet != nil;
          self.prompt.needsDisplay = self.count.needsDisplay = YES;
          for (NSButton *row in self.rows) if (!row.hidden) row.needsDisplay = YES;
        }
      [CATransaction commit];
    }
  if (!packet) mini_fill (nil, visible, surface.backgroundColor);
  mini_fill (packet, NSMakeRect (0, 0, NSWidth (visible), 1), NSColor.separatorColor);
  if (visibleRows.length)
    mini_fill (packet, NSMakeRect (14, self.keyMenu ? self.lineHeight + 10 : NSHeight (visible) - self.lineHeight - 6,
                                  MAX (0, NSWidth (visible) - 28), 1),
               [self.field.textColor colorWithAlphaComponent:.13]);
  if (self.selected >= 0 && NSLocationInRange (self.selected, visibleRows))
    {
      NSRect r = [surface convertRect:self.rows[self.selected].frame fromView:self];
      NSColor *color = host.view.selectedTextAttributes[NSBackgroundColorAttributeName];
      r.origin.x = NSMinX (visible);
      r.size.width = NSWidth (visible);
      mini_fill (packet, r, color ?: NSColor.selectedTextBackgroundColor);
      if (self.keyMenu)
        {
          // The selection tint can be very close to the background.
          // Point at the active shortcut inside the rounded menu edge.
          NSBezierPath *pointer = [NSBezierPath bezierPath];
          CGFloat y = NSMidY (r);
          [pointer moveToPoint:NSMakePoint (5, y - 6)];
          [pointer lineToPoint:NSMakePoint (13, y)];
          [pointer lineToPoint:NSMakePoint (5, y + 6)];
          [pointer closePath];
          [host.view.insertionPointColor setFill];
          [pointer fill];
        }
      else mini_fill (packet, NSMakeRect (0, r.origin.y, 3, r.size.height), self.prompt.textColor);
    }
  if (!packet) return;
  for (NSUInteger i = visibleRows.location; i < NSMaxRange (visibleRows); ++i)
    {
      NSButton *row = self.rows[i];
      NSRect rect = [surface convertRect:row.frame fromView:self];
      mini_text (packet, row.attributedTitle.string, row.font, self.field.textColor,
                 rect, round (NSMidY (rect) + (row.font.ascender + row.font.descender) * .5));
    }
  for (NSTextField *label in @[self.prompt, self.count])
    {
      NSRect rect = [surface convertRect:label.frame fromView:self];
      mini_text (packet, label.stringValue, label.font, label.textColor, rect,
                 NSMaxY (rect) - label.lastBaselineOffsetFromBottom);
    }
  [canvas submit:packet visible:visible start:start];
}

- (void)choose:(NSButton *)button { self.action = 100 + (int)button.tag; }

- (void)addRow:(NSString *)label
{
  if (self.used == self.rows.count)
    {
      NSButton *row = [[CFMiniCandidate alloc] initWithFrame:NSZeroRect];
      row.target = self;
      row.action = @selector(choose:);
      row.identifier = @"ChezCandidate";
      row.tag = self.used;
      row.bordered = NO;
      row.font = self.field.font;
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
  else if (!self.multiline && sel == @selector(moveDown:)) self.action = 3;
  else if (!self.multiline && sel == @selector(moveUp:)) self.action = 4;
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
  if (event.type == NSEventTypeKeyDown && event.windowNumber == host.window.windowNumber)
    {
      NSString *key = event.charactersIgnoringModifiers.lowercaseString;
      NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagControl
        | NSEventModifierFlagCommand | NSEventModifierFlagOption);
      BOOL ctrl = flags == NSEventModifierFlagControl;
      NSTextView *editor = (NSTextView *)self.field.currentEditor;
      if (self.capture == 4 && !editor.hasMarkedText && (ctrl || event.keyCode == 48
          || event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 51))
        {
          if (ctrl && key.length == 1 && [key characterAtIndex:0] < 128)
            {
              unichar ch = [key characterAtIndex:0] & 31;
              self.token = [NSString stringWithCharacters:&ch length:1];
            }
          else self.token = event.characters;
          self.action = 9;
          return;
        }
      if (ctrl && [key isEqualToString:@"g"]) self.action = self.capture == 3 ? 13 : -1;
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
          else if (self.multiline && !flags && (event.modifierFlags & NSEventModifierFlagShift)
                   && (event.keyCode == 36 || event.keyCode == 76))
            {
              [editor insertText:@"\n" replacementRange:editor.selectedRange];
              return;
            }
          else if (self.keyMenu && event.keyCode == 51) self.action = 8;
          else if (self.keyMenu && (event.keyCode == 36 || event.keyCode == 76)) self.action = 1;
          else if (self.keyMenu && event.keyCode == 125) self.action = 3;
          else if (self.keyMenu && event.keyCode == 126) self.action = 4;
          else if (self.keyMenu && event.keyCode == 48)
            self.action = event.modifierFlags & NSEventModifierFlagShift ? 7 : 2;
          // Template keys are commands. Let a Latin shortcut work while
          // Pinyin is selected without starting a composition in the field.
          else if (self.keyMenu && !flags && event.charactersIgnoringModifiers.length == 1
                   && [key characterAtIndex:0] >= 0x20 && [key characterAtIndex:0] < 0x7f)
            {
              self.token = event.charactersIgnoringModifiers;
              self.action = 9;
            }
          else if (self.capture == 5 && flags == NSEventModifierFlagOption
                   && [key isEqualToString:@"p"]) self.action = 14;
          else if (self.capture == 5 && flags == NSEventModifierFlagOption
                   && [key isEqualToString:@"n"]) self.action = 15;
          else if (self.capture == 3 && ctrl && [key isEqualToString:@"s"]) self.action = 10;
          else if (self.capture == 3 && ctrl && [key isEqualToString:@"r"]) self.action = 11;
          else if (self.capture == 3 && ctrl && [key isEqualToString:@"w"]) self.action = 16;
          else if (self.capture == 3 && ctrl && [key isEqualToString:@"u"])
            {
              [editor selectAll:nil];
              [editor deleteBackward:nil];
              return;
            }
          else if (self.capture == 3 && ((ctrl && ![key isEqualToString:@"j"])
                   || (event.keyCode >= 123 && event.keyCode <= 126)))
            {
              // End I-search, then deliver the movement or prefix to the document.
              self.action = 12;
              [NSApp postEvent:event atStart:YES];
            }
          // Describe Key accepts ordinary text filtering until a chord
          // starts a sequence. Its suffix keys never edit the query.
          else if (self.capture == 3 && !flags && event.keyCode == 48)
            {
              [editor insertText:@"\t" replacementRange:editor.selectedRange];
              return;
            }
          else if ((self.capture == 1 || self.capture == 2) && editor
                   && event.keyCode == 48 && !flags && !editor.string.length)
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
          else if (!self.multiline && ctrl && [key isEqualToString:@"n"]) self.action = 3;
          else if (!self.multiline && ctrl && [key isEqualToString:@"p"]) self.action = 4;
          else if ((ctrl && [key isEqualToString:@"l"])
                   || (flags == NSEventModifierFlagOption && event.keyCode == 126))
            self.action = 5;
          else if (ctrl && [key isEqualToString:@"j"]) self.action = 6;
        }
      if (self.action != 0) return;
      // This field editor is shared by prompts. Keep a snapshot only
      // while the input source is replacing a nonempty query selection.
      BOOL composing = editor.hasMarkedText;
      NSRange selection = editor.selectedRange;
      if (!composing)
        {
          beforePreedit = selection.length ? editor.string.copy : nil;
          preeditSelection = selection;
        }
      BOOL escape = composing && event.keyCode == 53 && !flags
        && beforePreedit && editor.markedRange.location == preeditSelection.location;
      [NSApp sendEvent:event];
      if (editor != self.field.currentEditor || !editor.hasMarkedText)
        {
          // Apple Chinese can remove both the marked run and the
          // selected query on Escape. Leave partial and real commits alone.
          if (escape && editor == self.field.currentEditor
              && NSEqualRanges (editor.selectedRange, NSMakeRange (preeditSelection.location, 0))
              && [editor.string isEqual:[beforePreedit stringByReplacingCharactersInRange:preeditSelection
                                                                               withString:@""]])
            {
              [editor.textStorage replaceCharactersInRange:editor.selectedRange
                                       withString:[beforePreedit substringWithRange:preeditSelection]];
              editor.selectedRange = preeditSelection;
              [editor scrollRangeToVisible:preeditSelection];
            }
          beforePreedit = nil;
        }
      return;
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
      editor.font = mini.field.font;
      editor.typingAttributes = @{NSFontAttributeName:mini.field.font,
                                  NSForegroundColorAttributeName:mini.field.textColor};
      editor.selectedRange = NSMakeRange (s.length, 0);
      [editor scrollRangeToVisible:editor.selectedRange];
    }
}

void
cf_gui_mini_open (const char *title, const char *initial, int multiline)
{
  @autoreleasepool
    {
      mini = [[CFMiniBuffer alloc] initWithTitle:[NSString stringWithUTF8String:title] multiline:multiline != 0];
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

static BOOL
mini_cancel_key (NSEvent *event)
{
  NSEventModifierFlags modifiers = NSEventModifierFlagControl | NSEventModifierFlagCommand
    | NSEventModifierFlagOption;
  return event.type == NSEventTypeKeyDown && event.window == host.window
    && (event.modifierFlags & modifiers) == NSEventModifierFlagControl
    && [event.charactersIgnoringModifiers.lowercaseString isEqualToString:@"g"];
}

// Only consume C-g at the head of the input queue. Dispatching events
// while scoring paths could change the query or select a stale candidate.
int
cf_gui_mini_interrupted (void)
{
  @autoreleasepool
    {
      if (quitPending || host.action || host.files.count) return 1;
      if (!mini || mini.action || mini.capture) return 0;
      NSEventMask input = NSEventMaskKeyDown | NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown
        | NSEventMaskOtherMouseDown | NSEventMaskScrollWheel;
      NSEvent *event = [NSApp nextEventMatchingMask:input untilDate:NSDate.distantPast
                                            inMode:NSDefaultRunLoopMode dequeue:NO];
      if (!mini_cancel_key (event)) return 0;
      // AppKit may return a different NSEvent object on dequeue.
      NSEvent *next = [NSApp nextEventMatchingMask:input untilDate:NSDate.distantPast
                                           inMode:NSDefaultRunLoopMode dequeue:YES];
      if (mini_cancel_key (next)) return 1;
      if (next) [NSApp postEvent:next atStart:YES];
      return 0;
    }
}

// Keep the same field editor and any marked text when the first set
// of project results arrives. Run only a bounded, nonblocking event pump.
int
cf_gui_mini_scan (void)
{
  @autoreleasepool
    {
      if (!mini.scanning)
        {
          mini.scanning = YES;
          mini.count.stringValue = @"…";
          [mini updateLayout];
        }
      for (int i = 0; i < 32 && !quitPending && !host.action && !host.files.count && !mini.action; ++i)
        {
          NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                              untilDate:[NSDate distantPast]
                                                 inMode:NSDefaultRunLoopMode dequeue:YES];
          if (!event) break;
          [mini handleEvent:event];
          // There are no rows to navigate yet. Preserve early Return/C-j.
          if (mini.action > 0 && mini.action != 1 && mini.action != 6) mini.action = 0;
        }
      [NSApp updateWindows];
      return !quitPending && !host.action && !host.files.count && mini.action >= 0;
    }
}

int
cf_gui_mini_read (int total, int selected)
{
  @autoreleasepool
    {
      if (!mini.scanning) mini.action = 0;
      mini.token = nil;
      mini.selected = selected;
      mini.count.stringValue = total > 0 ? [NSString stringWithFormat:@"%d", total] : total < 0 ? @"…" : @"";
      [mini updateLayout];
      if (mini.keyMenu)
        {
          // Commit layout and the first paint before the nested input
          // loop waits for an event, including after dismissing M-x.
          [host.window.contentView layoutSubtreeIfNeeded];
          [host.window displayIfNeeded];
          [CATransaction flush];
        }
      [NSApp updateWindows];
      NSTextView *editor = (NSTextView *)mini.field.currentEditor;
      NSString *before = mini.scanning ? @"" : (editor.string.copy ?: @"");
      mini.scanning = NO;
      // Pull events only until committed text changes or a key selects an
      // action. Never call back into Scheme or filter a partial IME preedit.
      // M-x and the template chooser can exchange first responder in
      // the same event. A shortcut menu needs no field editor to run.
      while (!quitPending && !host.action && !host.files.count && !mini.action
             && (editor ? (editor.hasMarkedText || [before isEqualToString:editor.string])
                        : (mini.keyMenu && host.window.visible)))
        @autoreleasepool
          {
            NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                                untilDate:[NSDate dateWithTimeIntervalSinceNow:.05]
                                                   inMode:NSDefaultRunLoopMode dequeue:YES];
            if (event) [mini handleEvent:event];
            [NSApp updateWindows];
            editor = (NSTextView *)mini.field.currentEditor;
            // A negative total indicates pending remote path completion.
            if (!event && total < 0 && editor && !editor.hasMarkedText) break;
          }
      host.payload = [(mini.token ?: editor.string ?: mini.field.stringValue)
                       dataUsingEncoding:NSUTF8StringEncoding];
      mini.capture = 0;
      mini.used = 0;
      if (!host.payload || quitPending || host.action || host.files.count || mini.action < 0
          || (!editor && !mini.action))
        return -1;
      return (int)host.payload.length;
    }
}

void
cf_gui_mini_path (void)
{
  mini.path = YES;
  mini.prompt.font = mini.field.font;
}
void
cf_gui_mini_keys (int capture)
{
  mini.capture = capture;
  if (capture == 6 && !mini.keyMenu)
    {
      mini.keyMenu = YES;
      mini.layer.zPosition = 1;
      mini.layer.cornerRadius = 10;
      mini.layer.masksToBounds = YES;
      mini.layer.borderWidth = 1;
      mini.layer.borderColor = [mini.prompt.textColor colorWithAlphaComponent:.65].CGColor;
      mini.field.placeholderString = @"↑ ↓   Return to select   Esc to cancel";
    }
}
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
