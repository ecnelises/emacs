// SPDX-License-Identifier: GPL-3.0-or-later
// Main-thread adapter. No Scheme callback or borrowed bytevector
// survives an FFI call. Scheme pulls edits after AppKit dispatch.
#import "chez-grid.h"
#import "chez-metal.h"

@interface CFEditingWindow : NSObject
  <NSApplicationDelegate, NSWindowDelegate, NSTextStorageDelegate>
@property NSWindow *window;
@property NSTextView *view;
@property NSMutableDictionary<NSNumber *, NSScrollView *> *panes;
@property NSString *tree;
@property CFGridView *terminal;
@property NSSplitView *split;
@property NSScrollView *sidebar;
@property NSTextField *status;
@property NSArray<NSColor *> *syntaxColors;
@property NSMenu *commands;
@property NSSet<NSString *> *keyRoots;
@property NSMutableDictionary<NSString *, NSMenu *> *groups;
@property NSMutableArray<NSString *> *files;
@property int action;
@property BOOL syncing, coding, pendingKey, suggestion;
@property NSUInteger prefix, suffix, baseLength;
@property NSUInteger clickOffset;
@property NSRange lastSelection;
@property NSData *payload;
@property NSData *copied;
@property BOOL pasted;
@end

static CFEditingWindow *host;
#import "chez-minibuffer.h"
#import "chez-page.h"

// Match the rope's LF rank. TextKit also breaks at bare CR and Unicode
// paragraph separators, but those fragments still belong to the same row.
static NSUInteger
logical_line_end (NSString *s, NSUInteger pos)
{
  NSRange lf = [s rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange (pos, s.length - pos)];
  return lf.location == NSNotFound ? s.length : NSMaxRange (lf);
}

// Draw only visible logical lines. Wrapped fragments never receive
// additional numbers. Keep a nearby line start as the scroll anchor.
@interface CFLineRuler : NSRulerView
@property NSUInteger anchor, row, diagnostic;
@property NSUInteger numberStyle, currentLine, digits;
@property NSFont *labelFont, *currentFont;
@property NSColor *numberColor;
@end

@implementation CFLineRuler
- (BOOL)isFlipped { return YES; }
- (void)measure
{
  CGFloat advance = [@"0" sizeWithAttributes:@{NSFontAttributeName:self.currentFont}].width;
  CGFloat width = ceil (self.digits * advance) + 14;
  if (self.ruleThickness != width)
    self.ruleThickness = width;
}
- (NSUInteger)numberForLine:(NSUInteger)line
{
  if (self.numberStyle != 2 || line == self.currentLine)
    return line;
  return line > self.currentLine ? line - self.currentLine : self.currentLine - line;
}
- (void)drawLine:(NSUInteger)line fragment:(NSRect)r problem:(BOOL)problem
{
  NSTextView *v = (NSTextView *)self.clientView;
  NSPoint p = [self convertPoint:NSMakePoint (0, NSMinY (r) + v.textContainerOrigin.y) fromView:v];
  BOOL current = line == self.currentLine;
  NSString *text = [NSString stringWithFormat:@"%lu", (unsigned long)[self numberForLine:line]];
  NSColor *color = problem ? host.syntaxColors[6] : current ? v.insertionPointColor : self.numberColor;
  NSDictionary *attrs = @{NSFontAttributeName: current ? self.currentFont : self.labelFont,
                          NSForegroundColorAttributeName:color};
  NSSize size = [text sizeWithAttributes:attrs];
  [text drawAtPoint:NSMakePoint (self.ruleThickness - size.width - 7,
                                 p.y + (NSHeight (r) - size.height) / 2)
     withAttributes:attrs];
}
- (void)drawHashMarksAndLabelsInRect:(NSRect)rect
{
  if (!self.numberStyle) return;
  NSTextView *v = (NSTextView *) self.clientView;
  [v.backgroundColor setFill];
  NSRectFill (rect);
  NSString *s = v.string;
  NSLayoutManager *layout = v.layoutManager;
  NSRect visible = NSOffsetRect (v.visibleRect, -v.textContainerOrigin.x, -v.textContainerOrigin.y);
  NSRange glyphs = [layout glyphRangeForBoundingRect:visible inTextContainer:v.textContainer];
  // Empty buffers and the blank line following a final newline have
  // no glyph of their own. TextKit gives them an extra line fragment.
  BOOL extra = (!s.length || [s characterAtIndex:s.length - 1] == '\n')
    && layout.extraLineFragmentTextContainer == v.textContainer
    && NSIntersectsRect (visible, layout.extraLineFragmentRect);
  if (!glyphs.length && !extra) return;
  NSUInteger start = glyphs.length ? [layout characterIndexForGlyphAtIndex:glyphs.location] : s.length;
  if (self.anchor > s.length || start < self.anchor / 2)
    self.anchor = self.row = 0;
  NSUInteger pos = self.anchor, line = self.row;
  while (pos > start)
    {
      NSRange lf = [s rangeOfString:@"\n" options:NSLiteralSearch | NSBackwardsSearch
                              range:NSMakeRange (0, pos - 1)];
      pos = lf.location == NSNotFound ? 0 : NSMaxRange (lf);
      --line;
    }
  while (pos < start)
    {
      NSUInteger end = logical_line_end (s, pos);
      if (end > start) break;
      pos = end;
      ++line;
    }
  self.anchor = pos;
  self.row = line;
  while (pos < s.length)
    {
      NSUInteger glyph = [layout glyphIndexForCharacterAtIndex:pos];
      if (glyph >= NSMaxRange (glyphs)) break;
      NSRect r = [layout lineFragmentRectForGlyphAtIndex:glyph effectiveRange:NULL];
      NSUInteger end = logical_line_end (s, pos);
      ++line;
      if (!([layout propertyForGlyphAtIndex:glyph] & NSGlyphPropertyNull))
        [self drawLine:line fragment:r problem:pos <= self.diagnostic && self.diagnostic < end];
      pos = end;
    }
  if (extra && pos == s.length)
    [self drawLine:line + 1 fragment:layout.extraLineFragmentRect problem:NO];
}
@end

static void
invalidate_lines (NSTextView *view, NSUInteger start)
{
  CFLineRuler *ruler = (CFLineRuler *)view.enclosingScrollView.verticalRulerView;
  if (![ruler isKindOfClass:CFLineRuler.class]) return;
  if (start <= ruler.anchor)
    ruler.anchor = ruler.row = 0;
  ruler.needsDisplay = YES;
}

static NSColor *
rgb (unsigned value)
{
  return [NSColor colorWithSRGBRed:(value >> 16) / 255.0 green:((value >> 8) & 255) / 255.0
                              blue:(value & 255) / 255.0 alpha:1];
}

// Let AppKit resolve input methods and key bindings before interpreting
// newline and tab. Paste and marked-text commits remain literal input.
@interface CFCodeView : CFMetalTextView <NSLayoutManagerDelegate>
@property (copy) NSIndexSet *hiddenCharacters;
@end

@implementation CFCodeView
// The buffer, selection, input method and undo manager always address the
// original string. Replace the first line break by a marker, and make the
// remaining glyphs (including line breaks) take up no layout space.
- (NSUInteger)layoutManager:(NSLayoutManager *)manager
       shouldGenerateGlyphs:(const CGGlyph *)glyphs properties:(const NSGlyphProperty *)props
           characterIndexes:(const NSUInteger *)indices font:(NSFont *)font
              forGlyphRange:(NSRange)range
{
  NSIndexSet *hidden = self.hiddenCharacters;
  if (!hidden.count || !range.length) return 0;
  NSUInteger lo = indices[0], hi = indices[range.length - 1];
  if (lo <= hi && ![hidden intersectsIndexesInRange:NSMakeRange (lo, hi - lo + 1)])
    return 0;
  NSMutableData *g = [NSMutableData dataWithBytes:glyphs length:sizeof *glyphs * range.length];
  NSMutableData *p = [NSMutableData dataWithBytes:props length:sizeof *props * range.length];
  CGGlyph *out = g.mutableBytes;
  NSGlyphProperty *properties = p.mutableBytes;
  UniChar dots = 0x2026;
  CGGlyph marker = 0;
  CTFontGetGlyphsForCharacters ((__bridge CTFontRef)font, &dots, &marker, 1);
  for (NSUInteger i = 0; i < range.length; ++i)
    {
      NSUInteger pos = indices[i];
      if (![hidden containsIndex:pos]) continue;
      BOOL first = marker && (!pos || ![hidden containsIndex:pos - 1]);
      out[i] = first ? marker : 0;
      properties[i] = first ? 0 : NSGlyphPropertyNull;
    }
  [manager setGlyphs:out properties:properties characterIndexes:indices font:font forGlyphRange:range];
  return range.length;
}

- (BOOL)writeSelectionToPasteboard:(NSPasteboard *)board type:(NSPasteboardType)type
{
  BOOL ok = [super writeSelectionToPasteboard:board type:type];
  if (ok && !host.copied && self == host.view && self.selectedRange.length && !self.hasMarkedText)
    host.copied = [[self.string substringWithRange:self.selectedRange]
                    dataUsingEncoding:NSUTF8StringEncoding];
  return ok;
}
- (BOOL)readSelectionFromPasteboard:(NSPasteboard *)board type:(NSPasteboardType)type
{
  BOOL ok = [super readSelectionFromPasteboard:board type:type];
  // Record only the text AppKit actually committed. Never poll or read
  // the system pasteboard in the background.
  if (ok && self == host.view && host.prefix != NSNotFound && !self.hasMarkedText)
    host.pasted = YES;
  return ok;
}
- (void)mouseDown:(NSEvent *)event
{
  // Let AppKit track drags and composition. Only offer a plain click on
  // an actual glyph to Scheme, which checks the Org list syntax and mode.
  BOOL single = self == host.view && event.clickCount == 1 && !self.hasMarkedText
    && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                | NSEventModifierFlagShift | NSEventModifierFlagOption));
  [super mouseDown:event];
  if (!single || self.hasMarkedText || self.selectedRange.length || host.action)
    return;
  NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
  point.x -= self.textContainerOrigin.x;
  point.y -= self.textContainerOrigin.y;
  NSLayoutManager *layout = self.layoutManager;
  NSUInteger glyph = [layout glyphIndexForPoint:point inTextContainer:self.textContainer];
  if (glyph >= layout.numberOfGlyphs
      || !NSPointInRect (point, [layout boundingRectForGlyphRange:NSMakeRange (glyph, 1)
                                                   inTextContainer:self.textContainer]))
    return;
  NSUInteger i = [layout characterIndexForGlyphAtIndex:glyph];
  NSString *s = self.string;
  for (NSUInteger a = i > 1 ? i - 2 : 0; a <= i && a + 2 < s.length; ++a)
    if ([s characterAtIndex:a] == '[' && [s characterAtIndex:a + 2] == ']')
      {
        host.clickOffset = i;
        host.action = 42;
        break;
      }
}
- (void)insertNewline:(id)sender
{
  if (host.coding && self == host.view && !self.hasMarkedText)
    host.action = 19;
  else
    [super insertNewline:sender];
}
- (void)insertTab:(id)sender
{
  if (host.coding && self == host.view && !self.hasMarkedText)
    host.action = 20;
  else
    [super insertTab:sender];
}
@end

void cf_gui_coding (int enabled) { host.coding = enabled != 0; }

@implementation CFEditingWindow
- (void)application:(NSApplication *)sender openFiles:(NSArray<NSString *> *)paths
{
  // During finishLaunching AppKit also replays argv as Open Documents.
  // Scheme has already consumed those arguments, including support files.
  NSMutableSet *startup = nil;
  if (!self.window)
    {
      startup = [NSMutableSet set];
      for (NSString *arg in NSProcessInfo.processInfo.arguments)
        [startup addObject:[NSURL fileURLWithPath:arg].standardizedURL.path];
    }
  for (NSString *path in paths)
    if (![startup containsObject:[NSURL fileURLWithPath:path].standardizedURL.path])
      [self.files addObject:path];
  [sender replyToOpenOrPrint:NSApplicationDelegateReplySuccess];
}
- (BOOL)windowShouldClose:(NSWindow *)sender
{
  self.action = 1;
  return NO;
}
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
  self.action = 1;
  return NSTerminateCancel;
}
- (void)sidebarClick:(NSButton *)sender
{
  self.clickOffset = sender.tag;
  self.action = 52;
}

- (void)request:(NSMenuItem *)sender
{
  self.action = (int)sender.tag;
}
- (void)textStorage:(NSTextStorage *)storage
  didProcessEditing:(NSTextStorageEditActions)mask
              range:(NSRange)range changeInLength:(NSInteger)delta
{
  if (self.syncing || !(mask & NSTextStorageEditedCharacters))
    return;
  invalidate_lines (self.view, range.location);
  // The shortest untouched prefix and suffix bound all splices in
  // an event, including repeated replacements during composition.
  self.prefix = MIN (self.prefix, range.location);
  self.suffix = MIN (self.suffix, storage.length - NSMaxRange (range));
}
- (void)acknowledge
{
  self.baseLength = self.view.string.length;
  self.prefix = self.suffix = NSNotFound;
  self.lastSelection = self.view.selectedRange;
  self.payload = nil;
  self.pasted = NO;
}
@end

static NSMenu *
submenu (NSString *title)
{
  NSMenuItem *item = [NSApp.mainMenu addItemWithTitle:title action:nil keyEquivalent:@""];
  item.submenu = [[NSMenu alloc] initWithTitle:title];
  return item.submenu;
}

static void
command (NSMenu *menu, NSString *title, NSString *key, NSInteger tag)
{
  NSMenuItem *item = [menu addItemWithTitle:title action:@selector(request:) keyEquivalent:key];
  item.target = host;
  item.tag = tag;
}

static NSTextView *
new_pane (void)
{
  NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:host.split.bounds];
  scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  scroll.hasVerticalScroller = YES;
  scroll.borderType = NSNoBorder;
  NSTextView *v = [[CFCodeView alloc] initWithFrame:(NSRect){NSZeroPoint, scroll.contentSize}];
  v.layoutManager.delegate = (CFCodeView *)v;
  v.richText = NO;
  v.allowsUndo = NO;
  v.importsGraphics = NO;
  v.automaticQuoteSubstitutionEnabled = NO;
  v.automaticDashSubstitutionEnabled = NO;
  v.automaticSpellingCorrectionEnabled = NO;
  v.automaticTextReplacementEnabled = NO;
  v.continuousSpellCheckingEnabled = NO;
  v.font = [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
  v.textContainerInset = NSMakeSize (14, 14);
  v.verticallyResizable = YES;
  v.horizontallyResizable = NO;
  v.autoresizingMask = NSViewWidthSizable;
  v.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
  v.textContainer.containerSize = NSMakeSize (scroll.contentSize.width, CGFLOAT_MAX);
  v.textContainer.widthTracksTextView = YES;
  scroll.documentView = v;
  [host.split addSubview:scroll];
  return v;
}

// Consume the editor's preorder tree. Retain scroll views by pane id
// while reparenting so a split or focus change cannot reset text state.
static void
arrange (NSSplitView *parent, NSScanner *scanner,
         NSMutableDictionary<NSNumber *, NSScrollView *> *panes, BOOL root)
{
  NSInteger token;
  if (![scanner scanInteger:&token])
    return;
  if (token > 0)
    {
      NSScrollView *scroll = host.panes[@(token)] ?: new_pane ().enclosingScrollView;
      [scroll removeFromSuperview];
      scroll.frame = parent.bounds;
      [parent addSubview:scroll];
      panes[@(token)] = scroll;
      return;
    }
  NSSplitView *split = root ? parent : [[NSSplitView alloc] initWithFrame:parent.bounds];
  if (!root)
    [parent addSubview:split];
  split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
  split.vertical = token == -1;
  arrange (split, scanner, panes, NO);
  arrange (split, scanner, panes, NO);
  [split adjustSubviews];
  [split setPosition:(split.vertical ? NSWidth (split.bounds) : NSHeight (split.bounds)) / 2
     ofDividerAtIndex:0];
}

void
cf_gui_layout (const char *tree, int focus, int balance)
{
  @autoreleasepool
    {
      NSString *spec = [NSString stringWithUTF8String:tree];
      host.view.textStorage.delegate = nil;
      if (balance || ![spec isEqual:host.tree])
        {
          NSMutableDictionary *panes = [NSMutableDictionary dictionary];
          for (NSView *v in host.split.subviews.copy)
            [v removeFromSuperview];
          arrange (host.split, [NSScanner scannerWithString:spec], panes, YES);
          host.tree = spec;
          host.panes = panes;
        }
      host.view = host.panes[@(focus)].documentView;
      for (NSScrollView *scroll in host.panes.allValues)
        [(NSTextView *) scroll.documentView setEditable:scroll.documentView == host.view];
      host.view.textStorage.delegate = host;
      [host.window makeFirstResponder:host.view];
      [host acknowledge];
    }
}

int
cf_gui_open (void)
{
  @autoreleasepool
    {
      if (host || !NSThread.isMainThread)
        return 0;
      [NSApplication sharedApplication];
      host = [CFEditingWindow new];
      host.files = [NSMutableArray new];
      NSApp.delegate = host;
      // The opt-in AppKit probe posts events to its own window. Do not
      // pull unrelated desktop keystrokes into a test document on launch.
      BOOL testing = getenv ("CHEZ_EDITOR_TEST_BACKGROUND") != NULL;
      [NSApp setActivationPolicy:testing ? NSApplicationActivationPolicyAccessory
                                       : NSApplicationActivationPolicyRegular];
      NSApp.mainMenu = [NSMenu new];
      NSMenu *app = submenu (@"Chez");
      [app addItemWithTitle:@"Hide" action:@selector(hide:) keyEquivalent:@"h"];
      command (app, @"Quit", @"q", 1);
      NSMenu *file = submenu (@"File");
      command (file, @"New Buffer", @"n", 34);
      command (file, @"Open Path…", @"o", 14);
      command (file, @"Save", @"s", 2);
      command (file, @"Save As New File…", @"s", 35);
      [file itemWithTag:35].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      command (file, @"Save All", @"s", 36);
      [file itemWithTag:36].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagOption;
      command (file, @"Switch Buffer…", @"b", 16);
      command (file, @"Next Buffer", @"]", 3);
      command (file, @"Reload Scheme Profile", @"R", 13);
      command (file, @"Close Buffer", @"w", 15);
      NSMenu *edit = submenu (@"Edit");
      command (edit, @"Execute Scheme Command…", @"p", 37);
      [edit itemWithTag:37].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      command (edit, @"Undo", @"z", 4);
      command (edit, @"Redo", @"z", 5);
      [edit itemWithTag:5].keyEquivalentModifierMask = NSEventModifierFlagCommand | NSEventModifierFlagShift;
      [edit addItem:NSMenuItem.separatorItem];
      [edit addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
      [edit addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
      [edit addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
      [edit addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
      command (edit, @"Narrow to Selection", @"j", 17);
      command (edit, @"Widen", @"k", 18);
      host.groups = [NSMutableDictionary dictionary];
      host.commands = submenu (@"Scheme");
      [NSApp finishLaunching];

      NSUInteger style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable;
      NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect (0, 0, 860, 600)
                                                    styleMask:style
                                                      backing:NSBackingStoreBuffered defer:NO];
      host.window = window;
      window.releasedWhenClosed = NO;
      window.delegate = host;
      window.contentMinSize = NSMakeSize (360, 180);
      [window center];
      host.split = [[NSSplitView alloc] initWithFrame:NSMakeRect (0, 28, 860, 572)];
      host.split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      host.split.vertical = NO;
      [window.contentView addSubview:host.split];
      NSTextView *v = host.view = new_pane ();
      host.panes = [@{@1: v.enclosingScrollView} mutableCopy];
      host.tree = @"1";
      host.status = [NSTextField labelWithString:@""];
      host.status.frame = NSMakeRect (14, 5, 830, 18);
      host.status.autoresizingMask = NSViewWidthSizable | NSViewMaxYMargin;
      host.status.font = [NSFont systemFontOfSize:12];
      host.status.textColor = NSColor.secondaryLabelColor;
      host.status.lineBreakMode = NSLineBreakByTruncatingTail;
      [window.contentView addSubview:host.status];
      v.textStorage.delegate = host;
      [host acknowledge];
      [window makeFirstResponder:v];
      [window makeKeyAndOrderFront:nil];
      if (testing) [window orderBack:nil];
      else [NSApp activateIgnoringOtherApps:YES];
      return 1;
    }
}

unsigned
cf_gui_terminal_size (void)
{
  NSSize size = host.split.bounds.size;
  int w = MAX (2, MIN (512, (int)((size.width - 2 * inset) / gridX)));
  int h = MAX (1, MIN (256, (int)((size.height - 2 * inset) / gridY)));
  return (h << 16) | w;
}

void
cf_gui_terminal (struct emacs_vt *grid)
{
  @autoreleasepool
    {
      if (!grid)
        {
          host.terminal.grid = NULL;
          [host.terminal removeFromSuperview];
          host.terminal = nil;
          [host.window makeFirstResponder:host.view];
          return;
        }
      if (!host.terminal)
        {
          host.terminal = [[CFGridView alloc] initWithFrame:host.split.frame];
          host.terminal.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
          [host.window.contentView addSubview:host.terminal];
          [host.window makeFirstResponder:host.terminal];
        }
      host.terminal.grid = grid;
      host.terminal.needsDisplay = YES;
    }
}

void
cf_gui_clear_commands (void)
{
  @autoreleasepool
    {
      [host.commands removeAllItems];
      for (NSMenu *menu in host.groups.allValues)
        [NSApp.mainMenu removeItemAtIndex:[NSApp.mainMenu indexOfItemWithSubmenu:menu]];
      [host.groups removeAllObjects];
    }
}

void
cf_gui_command (const char *group, const char *title, const char *key, int tag)
{
  @autoreleasepool
    {
      NSString *name = [NSString stringWithUTF8String:group];
      NSMenu *menu = [name isEqualToString:@"Scheme"] ? host.commands : host.groups[name];
      if (!menu)
        host.groups[name] = menu = submenu (name);
      command (menu, [NSString stringWithUTF8String:title],
               [NSString stringWithUTF8String:key], tag);
    }
}

// Rows carry opaque indices into the Scheme snapshot, never paths
// reconstructed from display text. Rebuild only on explicit navigation.
void
cf_gui_sidebar (int count)
{
  @autoreleasepool
    {
      [host.sidebar removeFromSuperview];
      host.sidebar = nil;
      NSRect area = host.window.contentView.bounds;
      area.origin.y += 28;
      area.size.height -= 28;
      if (count > 0)
        {
          CGFloat width = MIN (216, floor (area.size.width / 3));
          NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:
            NSMakeRect (0, 28, width, area.size.height)];
          scroll.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
          scroll.hasVerticalScroller = YES;
          scroll.autohidesScrollers = YES;
          scroll.documentView = [[NSView alloc] initWithFrame:NSMakeRect (0, 0, width - 18, count * 25)];
          [host.window.contentView addSubview:scroll];
          [scroll.documentView scrollPoint:NSMakePoint (0, count * 25)];
          host.sidebar = scroll;
          area.origin.x += width;
          area.size.width -= width;
        }
      host.split.frame = area;
      [host.split adjustSubviews];
    }
}

void
cf_gui_sidebar_row (int index, const char *title)
{
  @autoreleasepool
    {
      NSView *doc = host.sidebar.documentView;
      NSString *name = [NSString stringWithUTF8String:title];
      NSButton *button = [NSButton buttonWithTitle:name target:host action:@selector(sidebarClick:)];
      button.frame = NSMakeRect (8, doc.frame.size.height - (index + 1) * 25, doc.frame.size.width - 8, 25);
      button.bordered = NO;
      button.alignment = NSTextAlignmentLeft;
      button.lineBreakMode = NSLineBreakByTruncatingMiddle;
      button.toolTip = name;
      button.tag = index;
      if ([name hasSuffix:@"/"]) button.contentTintColor = NSColor.controlAccentColor;
      [doc addSubview:button];
    }
}

void
cf_gui_close (void)
{
  @autoreleasepool
    {
      cf_gui_page_close ();
      host.window.delegate = nil;
      [host.window close];
      NSApp.delegate = nil;
      host = nil;
    }
}

void
cf_gui_status (const char *path, const char *status, int dirty)
{
  @autoreleasepool
    {
      host.window.title = [NSString stringWithUTF8String:path].lastPathComponent;
      host.window.documentEdited = dirty;
      host.status.stringValue = [NSString stringWithUTF8String:status];
    }
}

// Display settings never modify the Scheme document or its undo state.
void
cf_gui_appearance (int pane, int theme, int numbers, const char *family, int size, const char *han,
                   const unsigned char *colors)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      NSTextView *v = scroll.documentView;
      if (!v || v.hasMarkedText) return;
      BOOL dark = theme == 2;
      NSAppearance *appearance = theme ? [NSAppearance appearanceNamed:
        dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua] : nil;
      host.window.appearance = appearance;
      scroll.appearance = appearance;
      NSFont *font = [NSFont fontWithName:[NSString stringWithUTF8String:family] size:size];
      if (!font)
        font = [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
      if (*han)
        {
          NSFontDescriptor *fallback = [NSFontDescriptor fontDescriptorWithFontAttributes:
            @{NSFontFamilyAttribute: [NSString stringWithUTF8String:han]}];
          NSFontDescriptor *face = [font.fontDescriptor fontDescriptorByAddingAttributes:
            @{NSFontCascadeListAttribute: @[fallback]}];
          font = [NSFont fontWithDescriptor:face size:size] ?: font;
        }
      v.font = font;
      host.status.font = [NSFont systemFontOfSize:MAX (11, size - 5)];
      // Matches store! in (cf palette). Copy into AppKit values before
      // returning to Chez. Rendering another keystroke needs no decoding.
      uint32_t p[11];
      memcpy (p, colors, sizeof p);
      v.textColor = theme ? rgb (p[0]) : NSColor.textColor;
      v.backgroundColor = theme ? rgb (p[1]) : NSColor.textBackgroundColor;
      v.insertionPointColor = theme ? rgb (p[2]) : NSColor.textColor;
      v.selectedTextAttributes = @{NSBackgroundColorAttributeName:
         theme ? rgb (p[3]) : NSColor.selectedTextBackgroundColor};
      host.syntaxColors = theme
        ? @[v.textColor, rgb (p[10]), rgb (p[7]), rgb (p[4]), rgb (p[8]), rgb (p[9]), rgb (p[6])]
        : @[v.textColor, NSColor.systemBlueColor, NSColor.systemGreenColor, NSColor.secondaryLabelColor,
            NSColor.systemOrangeColor, NSColor.systemBlueColor, NSColor.systemRedColor];
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if (![ruler isKindOfClass:CFLineRuler.class])
        {
          ruler = [[CFLineRuler alloc] initWithScrollView:scroll orientation:NSVerticalRuler];
          ruler.clientView = v;
          ruler.diagnostic = NSNotFound;
          ruler.digits = 3;
          ruler.currentLine = 1;
          scroll.verticalRulerView = ruler;
          scroll.hasHorizontalRuler = NO;
          scroll.hasVerticalRuler = YES;
        }
      CGFloat points = MAX (10, size - 3);
      ruler.labelFont = [NSFont monospacedDigitSystemFontOfSize:points weight:NSFontWeightRegular];
      ruler.currentFont = [NSFont monospacedDigitSystemFontOfSize:points weight:NSFontWeightSemibold];
      ruler.numberColor = theme ? rgb (p[5]) : NSColor.secondaryLabelColor;
      ruler.numberStyle = numbers ? (ruler.numberStyle ?: 1) : 0;
      [ruler measure];
      scroll.rulersVisible = numbers;
      ruler.needsDisplay = YES;
    }
}

// Scheme supplies logical, one-based coordinates for this pane. Moving
// point only repaints the ruler, without touching fonts or syntax spans.
void
cf_gui_line_numbers (int pane, int style, int digits, int currentLine, int lineCount)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if (![ruler isKindOfClass:CFLineRuler.class]) return;
      NSUInteger width = 1;
      for (int n = lineCount; n >= 10; n /= 10) ++width;
      width = MAX (width, (NSUInteger)MAX (1, MIN (12, digits)));
      NSUInteger line = MAX (1, currentLine);
      NSUInteger kind = style == 2 ? 2 : style == 1 ? 1 : 0;
      if (ruler.numberStyle == kind && ruler.currentLine == line && ruler.digits == width)
        return;
      ruler.numberStyle = kind;
      ruler.currentLine = line;
      if (ruler.digits != width)
        {
          ruler.digits = width;
          [ruler measure];
        }
      if (scroll.rulersVisible != (kind != 0))
        scroll.rulersVisible = kind != 0;
      ruler.needsDisplay = YES;
    }
}

void
cf_gui_folds (int pane, const unsigned char *bytes, int count)
{
  @autoreleasepool
    {
      CFCodeView *v = host.panes[@(pane)].documentView;
      if (!v || v.hasMarkedText || (!count && !v.hiddenCharacters.count)) return;
      NSMutableIndexSet *next = [NSMutableIndexSet indexSet];
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[2];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          if (row[0] < row[1] && row[1] <= v.string.length)
            [next addIndexesInRange:NSMakeRange (row[0], row[1] - row[0])];
        }
      if ([v.hiddenCharacters isEqual:next]) return;
      NSUInteger start = MIN (v.hiddenCharacters.count ? v.hiddenCharacters.firstIndex : NSNotFound,
                              next.firstIndex);
      v.hiddenCharacters = next;
      if (start < v.string.length)
        {
          NSRange dirty = NSMakeRange (start, v.string.length - start);
          [v.layoutManager invalidateGlyphsForCharacterRange:dirty changeInLength:0 actualCharacterRange:NULL];
          [v.layoutManager invalidateLayoutForCharacterRange:dirty actualCharacterRange:NULL];
        }
      invalidate_lines (v, 0);
      if (v == host.view) [v scrollRangeToVisible:v.selectedRange];
      v.needsDisplay = YES;
    }
}

void
cf_gui_styles (int pane, int theme, const unsigned char *bytes, int count, ptrdiff_t diagnostic,
               ptrdiff_t focus, ptrdiff_t focusEnd)
{
  @autoreleasepool
    {
      NSScrollView *scroll = host.panes[@(pane)];
      NSTextView *v = scroll.documentView;
      if (!v || v.hasMarkedText) return;
      NSLayoutManager *layout = v.layoutManager;
      NSUInteger n = v.string.length;
      NSRange all = NSMakeRange (0, n);
      [layout removeTemporaryAttribute:NSForegroundColorAttributeName forCharacterRange:all];
      [layout removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:all];
      [layout removeTemporaryAttribute:NSUnderlineStyleAttributeName forCharacterRange:all];
      [layout removeTemporaryAttribute:NSUnderlineColorAttributeName forCharacterRange:all];
      NSArray *palette = host.syntaxColors;
      for (int i = 0; i < count; ++i)
        {
          uint32_t row[3];
          memcpy (row, bytes + i * sizeof row, sizeof row);
          unsigned color = row[2] & 7;
          if (row[1] > n || row[0] >= row[1] || color >= palette.count) continue;
          NSRange range = NSMakeRange (row[0], row[1] - row[0]);
          if (row[2] & 16)
            [layout addTemporaryAttribute:NSBackgroundColorAttributeName
                value:[palette[color] colorWithAlphaComponent:0.27] forCharacterRange:range];
          else if (color)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:palette[color]
                        forCharacterRange:range];
          if (row[2] & 8)
            [layout addTemporaryAttributes:@{NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
                                             NSUnderlineColorAttributeName: palette[color]}
                         forCharacterRange:range];
        }
      if (focus >= 0 && focusEnd >= focus && (NSUInteger) focusEnd <= n)
        {
          NSRange line = NSMakeRange (focus, focusEnd - focus);
          NSColor *muted = theme ? palette[3] : [v.textColor colorWithAlphaComponent:0.42];
          if (line.location)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:muted
                        forCharacterRange:NSMakeRange (0, line.location)];
          if (NSMaxRange (line) < n)
            [layout addTemporaryAttribute:NSForegroundColorAttributeName value:muted
                        forCharacterRange:NSMakeRange (NSMaxRange (line), n - NSMaxRange (line))];
        }
      if (diagnostic >= 0 && (NSUInteger) diagnostic < n)
        {
          NSRange range = [v.string rangeOfComposedCharacterSequenceAtIndex:diagnostic];
          [layout addTemporaryAttributes:@{NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
                                           NSUnderlineColorAttributeName: palette[6]}
                       forCharacterRange:range];
        }
      CFLineRuler *ruler = (CFLineRuler *)scroll.verticalRulerView;
      if ([ruler isKindOfClass:CFLineRuler.class])
        {
          ruler.diagnostic = diagnostic < 0 ? NSNotFound : (NSUInteger) diagnostic;
          ruler.needsDisplay = YES;
        }
    }
}

// Replace only the changed span, preserving layout outside it. Full
// reconciliation is reserved for initial display and error recovery.
int
cf_gui_show_pane (const void *bytes, size_t length, int pane, int full, NSUInteger start,
             NSUInteger end, NSUInteger a, NSUInteger b)
{
  @autoreleasepool
    {
      NSString *s = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
      NSTextView *v = host.panes[@(pane)].documentView;
      BOOL peer = v != host.view;
      if (!v)
        return 0;
      NSUInteger n = v.string.length;
      if (full)
        {
          start = 0;
          end = n;
        }
      if (!s || end < start || end > n || b < a || b > n - (end - start) + s.length)
        return 0;
      host.syncing = YES;
      @try
        {
          if (full)
            v.string = s;
          else if (end != start || s.length)
            [v.textStorage replaceCharactersInRange:NSMakeRange (start, end - start)
                                                withString:s];
          if (full || end != start || s.length)
            invalidate_lines (v, start);
          v.selectedRange = NSMakeRange (a, b - a);
          if (!peer || full)
            [v scrollRangeToVisible:v.selectedRange];
        }
      @finally
        {
          host.syncing = NO;
        }
      if (!peer)
        [host acknowledge];
      return 1;
    }
}

// Only the active Scheme keymap can opt a Control or Option chord out
// of AppKit editing. A buffer switch replaces this set, including removal.
void
cf_gui_keymap (const char *tokens)
{
  @autoreleasepool
    {
      host.keyRoots = tokens && *tokens ? [NSSet setWithArray:
        [[NSString stringWithUTF8String:tokens] componentsSeparatedByCharactersInSet:
          NSCharacterSet.whitespaceAndNewlineCharacterSet]] : nil;
    }
}

static NSString *
modified_key (NSEvent *event, BOOL ctrl, BOOL option, BOOL shift)
{
  NSString *name = event.charactersIgnoringModifiers;
  switch (event.keyCode)
    {
    case 36: case 76: name = @"RET"; break;
    case 48: name = @"TAB"; break;
    case 49: name = @"SPC"; break;
    case 51: name = @"DEL"; break;
    case 123: case 124: case 125: case 126:
      name = @[@"left", @"right", @"down", @"up"][event.keyCode - 123];
      if (shift) name = [@"S-" stringByAppendingString:name];
      break;
    default: name = shift ? name.uppercaseString : name.lowercaseString;
    }
  return [(ctrl ? (option ? @"C-M-" : @"C-") : @"M-") stringByAppendingString:name];
}

static int
publish_key (NSString *token, unsigned char *result, int action)
{
  host.payload = [token dataUsingEncoding:NSUTF8StringEncoding];
  uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
  memcpy (result, fields, sizeof fields);
  return action;
}

void
cf_gui_key_state (int prefix, int suggestion)
{
  host.pendingKey = prefix;
  host.suggestion = suggestion;
}

// 6 = committed replacement, 7 = selection only. Publish these before
// requests so Save and buffer switching see all committed input.
int
cf_gui_next (unsigned char *result)
{
  for (;;)
    @autoreleasepool
      {
        NSTextView *v = host.view;
        NSResponder *responder = host.window.firstResponder;
        NSNumber *clicked = nil;
        if (responder != v && [responder isKindOfClass:CFCodeView.class])
          clicked = [host.panes allKeysForObject:((NSTextView *) responder).enclosingScrollView].firstObject;
        if ((host.action || clicked) && v.hasMarkedText)
          [v unmarkText];
        if (!v.hasMarkedText)
          {
            NSRange sel = v.selectedRange;
            BOOL edit = host.prefix != NSNotFound;
            if (edit || !NSEqualRanges (sel, host.lastSelection))
              {
                NSUInteger a = edit ? host.prefix : 0;
                NSUInteger b = edit ? host.baseLength - host.suffix : 0;
                if (edit)
                  {
                    NSRange range = NSMakeRange (a, v.string.length - host.suffix - a);
                    NSString *s = [v.string substringWithRange:range];
                    host.payload = [s dataUsingEncoding:NSUTF8StringEncoding];
                    if (!host.payload)
                      return -1;
                  }
                uint64_t fields[] = {a, b, sel.location, NSMaxRange (sel), host.payload.length};
                memcpy (result, fields, sizeof fields);
                return edit ? (host.pasted ? 44 : 6) : 7;
              }
            if (host.copied)
              {
                host.payload = host.copied;
                host.copied = nil;
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 43;
              }
            if (clicked)
              {
                NSRange r = ((NSTextView *) responder).selectedRange;
                uint64_t fields[] = {clicked.unsignedIntValue, 0, r.location, NSMaxRange (r), 0};
                memcpy (result, fields, sizeof fields);
                return 11;
              }
            if (host.files.count && !host.action)
              {
                host.payload = [host.files.firstObject dataUsingEncoding:NSUTF8StringEncoding];
                [host.files removeObjectAtIndex:0];
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 38;
              }
            if (host.action)
              {
                int action = host.action;
                host.action = 0;
                if (action == 42 || action == 52 || action == 54)
                  {
                    uint64_t index = host.clickOffset;
                    memcpy (result, &index, sizeof index);
                  }
                return action;
              }
          }
        NSEvent *event = [NSApp nextEventMatchingMask:NSEventMaskAny
                                            untilDate:[NSDate dateWithTimeIntervalSinceNow:host.terminal ? 0.012 : 0.05]
                                               inMode:NSDefaultRunLoopMode dequeue:YES];
        // Some input sources report lower-case key equivalents even
        // with Shift held. Dispatch history and reload explicitly.
        NSString *key = event.type == NSEventTypeKeyDown
          ? event.charactersIgnoringModifiers.lowercaseString : nil;
        if (host.terminal && key && event.window == host.window)
          {
            BOOL cmd = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
            if ((cmd && ([key isEqualToString:@"4"] || [key isEqualToString:@"w"]))
                || [event.characters isEqualToString:@"\035"])
              return 39;
            if (!cmd && (event.modifierFlags & NSEventModifierFlagShift))
              {
                if (event.keyCode == 116) return 48;
                if (event.keyCode == 121) return 49;
              }
            if (!cmd || [key isEqualToString:@"v"])
              {
                NSString *input = [host.terminal inputForKey:event];
                host.payload = [input dataUsingEncoding:NSUTF8StringEncoding];
                uint64_t fields[] = {0, 0, 0, 0, host.payload.length};
                memcpy (result, fields, sizeof fields);
                return 40;
              }
          }
        BOOL editorCommand = event.type == NSEventTypeKeyDown && event.window == host.window
            && host.window.firstResponder == v && !v.hasMarkedText
            && (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl
                                       | NSEventModifierFlagOption)) == NSEventModifierFlagCommand;
        // Capture only explicit prefixes and active suggestions. AppKit
        // still owns composition, ordinary Tab, and unmodified editing.
        if (key && event.window == host.window && (host.window.firstResponder == v || cf_page_focused ())
            && !v.hasMarkedText && !host.terminal)
          {
            BOOL ctrl = (event.modifierFlags & NSEventModifierFlagControl) != 0;
            if (editorCommand && [key isEqualToString:@"+"]) return 46;
            if (host.suggestion && event.keyCode == 48 && !ctrl
                && !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagOption)))
              return event.modifierFlags & NSEventModifierFlagShift ? 51 : 50;
            if (event.keyCode == 53 || (ctrl && [key isEqualToString:@"g"])) return 47;
            BOOL option = (event.modifierFlags & NSEventModifierFlagOption) != 0;
            BOOL shift = (event.modifierFlags & NSEventModifierFlagShift) != 0;
            BOOL command = (event.modifierFlags & NSEventModifierFlagCommand) != 0;
            if (!host.pendingKey && !command)
              {
                if (!option && !ctrl && event.keyCode == 48 && host.window.firstResponder == v)
                  {
                    NSString *token = shift ? @"S-TAB" : @"TAB";
                    if ([host.keyRoots containsObject:token]) return publish_key (token, result, 45);
                  }
                if (option && !ctrl && [key isEqualToString:@"x"]) return 37;
                if ((ctrl || option) && host.window.firstResponder == v && host.keyRoots.count)
                  {
                    NSString *token = modified_key (event, ctrl, option, shift);
                    if ([host.keyRoots containsObject:token])
                      return publish_key (token, result, 45);
                  }
                if (ctrl && !option && [key isEqualToString:@"s"]) return 56;
                if (option && !ctrl && ([key isEqualToString:@"s"] || [key isEqualToString:@"g"]))
                  return publish_key ([@"M-" stringByAppendingString:key], result, 45);
              }
            if (cf_page_focused () && !command && !host.pendingKey
                && !(ctrl && ([@[@";", @"x", @"c", @"h"] containsObject:key])))
              {
                NSString *token = nil;
                switch (event.keyCode)
                  {
                  case 36: case 76: token = @"return"; break;
                  case 48: token = shift ? @"backtab" : @"tab"; break;
                  case 116: token = @"page-up"; break;
                  case 121: token = @"page-down"; break;
                  case 115: token = @"home"; break;
                  case 119: token = @"end"; break;
                  case 123: token = @"left"; break;
                  case 124: token = @"right"; break;
                  case 125: token = @"down"; break;
                  case 126: token = @"up"; break;
                  default:
                    if (ctrl)
                      token = [key isEqualToString:@"n"] ? @"down"
                        : [key isEqualToString:@"p"] ? @"up" : @"unknown";
                    else
                      token = shift ? event.charactersIgnoringModifiers.uppercaseString
                                    : event.charactersIgnoringModifiers;
                  }
                return publish_key (token, result, 55);
              }
            if (ctrl && !command && !host.pendingKey
                && ([key isEqualToString:@"/"] || [key isEqualToString:@"_"]))
              return option ? 5 : 4;
            if (option && !ctrl && !command && !host.pendingKey
                && event.keyCode >= 123 && event.keyCode <= 126)
              return publish_key (modified_key (event, ctrl, option, shift), result, 45);
            if (host.pendingKey || (ctrl && !command && !option
                                    && [@[@";", @"x", @"c", @".", @"h"] containsObject:key]))
              {
                NSString *token = ctrl || option ? modified_key (event, ctrl, option, shift)
                  : shift ? event.charactersIgnoringModifiers.uppercaseString : event.charactersIgnoringModifiers;
                return publish_key (token, result, 45);
              }
          }
        // The target window can receive a key event before AppKit's
        // global responder chain has caught up with its first responder.
        if (editorCommand && [key isEqualToString:@"a"]
            && !(event.modifierFlags & NSEventModifierFlagShift))
          [v selectAll:nil];
        else if (editorCommand && (event.modifierFlags & NSEventModifierFlagShift)
                 && ([key isEqualToString:@"p"] || [key isEqualToString:@"s"]))
          host.action = [key isEqualToString:@"p"] ? 37 : 35;
        else if (editorCommand && ([key isEqualToString:@"z"]
                || ([key isEqualToString:@"r"] && (event.modifierFlags & NSEventModifierFlagShift))))
          host.action = [key isEqualToString:@"r"] ? 13
            : (event.modifierFlags & NSEventModifierFlagShift ? 5 : 4);
        else if (event)
          [NSApp sendEvent:event];
        [NSApp updateWindows];
        if (!event && !v.hasMarkedText && !host.action && host.prefix == NSNotFound)
          return 12;
      }
}

void cf_gui_ack (void) { @autoreleasepool { [host acknowledge]; } }

// Main-thread renderer control. New splits inherit the same preference.
int
cf_gui_metal (int mode)
{
  @autoreleasepool
    {
      if (mode >= 0 && mode <= 2 && mode != CFMetalTextView.rendererMode)
        {
          CFMetalTextView.rendererMode = mode;
          for (NSScrollView *scroll in host.panes.allValues)
            [(CFMetalTextView *)scroll.documentView applyRendererMode];
        }
      return CFMetalTextView.rendererMode;
    }
}

const char *
cf_gui_metal_status (void)
{
  @autoreleasepool
    {
      int mode = CFMetalTextView.rendererMode;
      if (!mode) return "AppKit / TextKit";
      NSDictionary *m = [(CFMetalTextView *)host.view metalMetrics];
      if (!m) return "Metal requested, AppKit active (pending redraw or fallback)";
      if ([m[@"failed"] boolValue]) return "Metal failed, using the reference surface";
      static char status[384];
      NSString *time = [m[@"presented"] unsignedIntegerValue]
        ? [NSString stringWithFormat:@"%@ presented, P95 %.2f ms from offer", m[@"presented"],
            [m[@"offerToDisplayP95ms"] doubleValue]]
        : @"display timing unavailable";
      NSString *gpu = [m[@"gpuSamples"] unsignedIntegerValue]
        ? [NSString stringWithFormat:@"GPU %.2f ms", [m[@"gpuP95ms"] doubleValue]]
        : @"GPU timing unavailable";
      NSString *message = [NSString stringWithFormat:
        @"Metal%@  %@ completed, P95 prepare %.2f ms, %@, %@, %@ atlas glyphs, %@ checked, %@ repair errors",
        mode == 2 ? @" (verify)" : @"", m[@"completed"], [m[@"prepareP95ms"] doubleValue],
        gpu, time, m[@"atlasGlyphs"], m[@"checked"], m[@"errors"]];
      snprintf (status, sizeof status, "%s", message.UTF8String);
      return status;
    }
}

int
cf_gui_payload (unsigned char *out, size_t len)
{
  if (host.payload.length != len)
    return 0;
  if (len)
    memcpy (out, host.payload.bytes, len);
  return 1;
}

// Only explicit confirmations are modal. All navigation, command
// arguments and filtered choices use the inline minibuffer.
int
cf_gui_confirm (const char *title)
{
  @autoreleasepool
    {
      NSAlert *alert = [NSAlert new];
      alert.messageText = [NSString stringWithUTF8String:title];
      [alert addButtonWithTitle:@"Cancel"];
      [alert addButtonWithTitle:@"Continue"];
      NSModalResponse answer = [alert runModal];
      [alert.window orderOut:nil];
      [host.window makeKeyAndOrderFront:nil];
      [host.window makeFirstResponder:page ?: host.view];
      return answer == NSAlertSecondButtonReturn ? 0 : -1;
    }
}
