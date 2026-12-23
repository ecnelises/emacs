// SPDX-License-Identifier: GPL-3.0-or-later
// One TextKit document and one viewport. Paths identify scroll anchors
// and tooltips. Activation sends the Scheme row index.
@interface CFSidebarEntry : NSAccessibilityElement
@property NSUInteger index, offset;
@property NSString *path;
@end

@interface CFSidebarView : CFMetalTextView
@property NSMutableArray<CFSidebarEntry *> *entries;
@property NSUInteger expected, pressed;
@property int currentIndex;
@property NSArray *style;
@property NSString *rootPath, *scrollAnchor;
@property CGFloat scrollInset;
- (NSRect)rectForEntry:(CFSidebarEntry *)entry;
- (BOOL)activateEntry:(CFSidebarEntry *)entry;
@end

static NSString *
sidebar_label (NSString *name)
{
  name = [[name componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
                componentsJoinedByString:@"↩"];
  return [name stringByReplacingOccurrencesOfString:@"\t" withString:@"⇥"];
}

@implementation CFSidebarEntry
- (NSRect)accessibilityFrame
{
  CFSidebarView *view = self.accessibilityParent;
  return [view.window convertRectToScreen:[view convertRect:[view rectForEntry:self] toView:nil]];
}

- (BOOL)accessibilityPerformPress
{
  CFSidebarView *view = self.accessibilityParent;
  return [view activateEntry:self];
}
@end

static void
cf_sidebar_layout (void)
{
  NSRect area = host.window.contentView.bounds;
  CGFloat height = NSHeight (host.status.frame);
  area.origin.y += height;
  area.size.height = MAX (1, area.size.height - height);
  if (host.sidebar)
    {
      CGFloat points = ((CFCodeView *)host.view).variableFace.pointSize;
      CGFloat width = MIN (MAX (204, ceil (14 * points)), floor (area.size.width / 3));
      NSRect side = NSMakeRect (NSMinX (area), NSMinY (area), width, NSHeight (area));
      if (!NSEqualRects (host.sidebar.frame, side)) host.sidebar.frame = side;
      area.origin.x += width;
      area.size.width -= width;
    }
  if (!NSEqualRects (host.split.frame, area))
    {
      host.split.frame = area;
      [host.split adjustSubviews];
      if (page.window == host.window) page.enclosingScrollView.frame = area;
      if (host.terminal) host.terminal.frame = area;
    }
}

@implementation CFSidebarView
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityGroupRole; }
- (NSArray *)accessibilityChildren { return self.entries; }

- (void)windowResized:(NSNotification *)note
{
  if (self == host.sidebar.documentView) cf_sidebar_layout ();
}

// Use TextKit's actual line fragments for hit testing and VoiceOver.
// The entire row, including its empty margins, belongs to the entry.
- (NSRect)rectForEntry:(CFSidebarEntry *)entry
{
  if (entry.offset >= self.textStorage.length) return NSZeroRect;
  NSUInteger g = [self.layoutManager glyphIndexForCharacterAtIndex:entry.offset];
  NSRect r = [self.layoutManager lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
  return NSMakeRect (0, NSMinY (r) + self.textContainerOrigin.y, NSWidth (self.bounds), NSHeight (r));
}

- (CFSidebarEntry *)entryAt:(NSPoint)p
{
  if (!NSPointInRect (p, self.bounds)) return nil;
  NSUInteger lo = 0, hi = self.entries.count;
  while (lo < hi)
    {
      NSUInteger mid = lo + (hi - lo) / 2;
      CFSidebarEntry *entry = self.entries[mid];
      NSRect r = [self rectForEntry:entry];
      if (p.y < NSMinY (r)) hi = mid;
      else if (p.y >= NSMaxY (r)) lo = mid + 1;
      else return entry;
    }
  return nil;
}

- (id)accessibilityHitTest:(NSPoint)screen
{
  NSPoint p = [self convertPoint:[self.window convertPointFromScreen:screen] fromView:nil];
  return [self entryAt:p] ?: (id)self;
}

- (BOOL)activateEntry:(CFSidebarEntry *)entry
{
  if (!entry || host.action || self != host.sidebar.documentView
      || entry.index >= self.entries.count || self.entries[entry.index] != entry) return NO;
  host.clickOffset = entry.index;
  host.action = 52;
  return YES;
}

- (void)mouseDown:(NSEvent *)event
{
  CFSidebarEntry *entry = [self entryAt:[self convertPoint:event.locationInWindow fromView:nil]];
  self.pressed = entry ? entry.index : NSNotFound;
}

- (void)mouseUp:(NSEvent *)event
{
  CFSidebarEntry *entry = [self entryAt:[self convertPoint:event.locationInWindow fromView:nil]];
  if (entry && entry.index == self.pressed) [self activateEntry:entry];
  self.pressed = NSNotFound;
}

- (void)resetCursorRects
{
  if (!self.entries.count) return;
  NSRect first = [self rectForEntry:self.entries.firstObject];
  NSRect last = [self rectForEntry:self.entries.lastObject];
  NSRect rows = NSIntersectionRect (NSUnionRect (first, last), self.visibleRect);
  if (!NSIsEmptyRect (rows)) [self addCursorRect:rows cursor:NSCursor.pointingHandCursor];
}

- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag
             point:(NSPoint)point userData:(void *)data
{
  CFSidebarEntry *entry = [self entryAt:point];
  if (entry) return entry.accessibilityHelp;
  return point.y < NSMinY ([self rectForEntry:self.entries.firstObject])
    ? sidebar_label (self.rootPath) : nil;
}

- (void)setFrameSize:(NSSize)size
{
  [super setFrameSize:size];
  if (self.entries.count)
    {
      [self removeAllToolTips];
      [self addToolTipRect:self.bounds owner:self userData:NULL];
    }
}

- (void)rememberScrollAnchor
{
  NSPoint origin = self.visibleRect.origin;
  CFSidebarEntry *top = [self entryAt:origin];
  self.scrollAnchor = top.path;
  self.scrollInset = top ? origin.y - NSMinY ([self rectForEntry:top]) : 0;
}

- (NSRange)currentRange
{
  if (self.currentIndex < 0 || (NSUInteger)self.currentIndex >= self.entries.count)
    return NSMakeRange (0, 0);
  CFSidebarEntry *entry = self.entries[self.currentIndex];
  return NSMakeRange (entry.offset, entry.accessibilityLabel.length);
}

- (void)paintCurrentFile
{
  NSRange range = [self currentRange];
  if (!range.length) return;
  NSColor *accent = host.syntaxColors[1] ?: NSColor.controlAccentColor;
  NSColor *fill = [self.backgroundColor blendedColorWithFraction:.22 ofColor:accent];
  [self.layoutManager addTemporaryAttribute:NSBackgroundColorAttributeName
      value:fill ?: NSColor.selectedTextBackgroundColor forCharacterRange:range];
}

- (void)showCurrentFile:(int)index reveal:(BOOL)reveal
{
  if (index != self.currentIndex)
    {
      NSRange previous = [self currentRange];
      if (previous.length)
        {
          self.entries[self.currentIndex].accessibilityValue = nil;
          [self.layoutManager removeTemporaryAttribute:NSBackgroundColorAttributeName
                                      forCharacterRange:previous];
        }
      self.currentIndex = index;
      if (index >= 0 && (NSUInteger)index < self.entries.count)
        self.entries[index].accessibilityValue = @"Current file";
      [self paintCurrentFile];
      [self setNeedsDisplayInRect:self.visibleRect];
    }
  NSRange range = [self currentRange];
  if (reveal && range.length) [self scrollRangeToVisible:range];
}

- (void)refreshAppearance
{
  if (!self.expected || self.entries.count != self.expected) return;
  CFCodeView *source = (CFCodeView *)host.view;
  NSColor *ink = source.textColor ?: NSColor.textColor;
  NSColor *paper = source.backgroundColor ?: NSColor.textBackgroundColor;
  NSColor *accent = host.syntaxColors[1] ?: NSColor.controlAccentColor;
  NSArray *style = @[source.variableFace ?: editor_font (YES, 0, NO), ink, paper, accent];
  if ([self.style isEqual:style]) return;
  if (self.style) [self rememberScrollAnchor];
  self.style = style;
  self.backgroundColor = [paper blendedColorWithFraction:.045 ofColor:ink] ?: paper;
  viewport_background (self.enclosingScrollView, self.backgroundColor);
  NSFont *title = editor_font (YES, 1, YES);
  NSFont *folder = editor_font (YES, -1, YES);
  NSFont *file = editor_font (YES, -1, NO);
  NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
  p.minimumLineHeight = ceil (file.pointSize * 1.62);
  p.lineBreakMode = NSLineBreakByTruncatingMiddle;
  NSMutableParagraphStyle *heading = [p mutableCopy];
  heading.paragraphSpacing = 5;
  NSString *titleText = [@"Files " stringByAppendingString:sidebar_label (self.rootPath.lastPathComponent)];
  self.accessibilityLabel = titleText;
  NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
    initWithString:[titleText stringByAppendingString:@"\n"]
    attributes:@{NSFontAttributeName:title, NSForegroundColorAttributeName:ink,
                 NSParagraphStyleAttributeName:heading}];
  CFSidebarEntry *anchor = nil;
  for (CFSidebarEntry *entry in self.entries)
    {
      if ([entry.path isEqualToString:self.scrollAnchor]) anchor = entry;
      entry.offset = text.length;
      NSString *label = entry.accessibilityLabel;
      BOOL directory = [label hasSuffix:@"/"];
      if (entry != self.entries.lastObject) label = [label stringByAppendingString:@"\n"];
      [text appendAttributedString:[[NSAttributedString alloc] initWithString:label
        attributes:@{NSFontAttributeName:directory ? folder : file,
                     NSForegroundColorAttributeName:directory ? accent : ink,
                     NSParagraphStyleAttributeName:p}]];
    }
  NSPoint origin = self.visibleRect.origin;
  [self.textStorage setAttributedString:text];
  [self paintCurrentFile];
  if (anchor || origin.y > 0)
    {
      // Lay out the new height before the clip view clamps the scroll point.
      [self.layoutManager ensureLayoutForTextContainer:self.textContainer];
      [self sizeToFit];
      if (anchor) origin.y = NSMinY ([self rectForEntry:anchor]) + self.scrollInset;
      [self scrollPoint:origin];
    }
  self.scrollAnchor = nil;
  [self.window invalidateCursorRectsForView:self];
  [self removeAllToolTips];
  [self addToolTipRect:self.bounds owner:self userData:NULL];
}
@end

// A theme or font change does not require Scheme to rescan the directory.
static void
cf_sidebar_sync (void)
{
  if (!host.sidebar) return;
  cf_sidebar_layout ();
  [(CFSidebarView *)host.sidebar.documentView refreshAppearance];
}

void
cf_gui_sidebar (int count, const char *root)
{
  @autoreleasepool
    {
      if (count <= 0)
        {
          [host.sidebar removeFromSuperview];
          host.sidebar = nil;
          cf_sidebar_layout ();
          return;
        }
      // Expanding a directory updates the existing scrolled document.
      CFSidebarView *view = host.sidebar.documentView;
      if (!view)
        {
          NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
          scroll.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
          scroll.hasVerticalScroller = YES;
          scroll.autohidesScrollers = YES;
          host.sidebar = scroll;
          cf_sidebar_layout ();
          view = [[CFSidebarView alloc] initWithFrame:(NSRect){NSZeroPoint, scroll.contentSize}];
          view.identifier = @"ChezSidebar";
          view.accessibilityLabel = @"Files";
          view.editable = view.selectable = view.allowsUndo = NO;
          view.automaticLinkDetectionEnabled = NO;
          view.verticallyResizable = YES;
          view.horizontallyResizable = NO;
          view.autoresizingMask = NSViewWidthSizable;
          view.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
          view.textContainerInset = NSMakeSize (9, 12);
          view.textContainer.containerSize = NSMakeSize (scroll.contentSize.width, CGFLOAT_MAX);
          view.textContainer.widthTracksTextView = YES;
          scroll.documentView = view;
          [host.window.contentView addSubview:scroll];
          [NSNotificationCenter.defaultCenter addObserver:view selector:@selector(windowResized:)
                name:NSWindowDidResizeNotification object:host.window];
        }
      NSString *path = [NSString stringWithUTF8String:root] ?: @"/";
      if ([view.rootPath isEqualToString:path]) [view rememberScrollAnchor];
      else [view scrollPoint:NSZeroPoint];
      view.rootPath = path;
      view.style = nil;
      view.entries = [NSMutableArray arrayWithCapacity:count];
      view.expected = count;
      view.pressed = NSNotFound;
      view.currentIndex = -1;
    }
}

void
cf_gui_sidebar_row (int index, const char *title, const char *path)
{
  @autoreleasepool
    {
      CFSidebarView *view = host.sidebar.documentView;
      if (index < 0 || (NSUInteger)index != view.entries.count || view.entries.count >= view.expected) return;
      CFSidebarEntry *entry = [CFSidebarEntry new];
      entry.accessibilityParent = view;
      entry.accessibilityRole = NSAccessibilityButtonRole;
      entry.accessibilityLabel = sidebar_label ([NSString stringWithUTF8String:title] ?: @"�");
      entry.path = [NSString stringWithUTF8String:path] ?: @"�";
      entry.accessibilityHelp = sidebar_label (entry.path);
      entry.index = index;
      [view.entries addObject:entry];
      if (view.entries.count == view.expected) [view refreshAppearance];
    }
}

void
cf_gui_sidebar_current (int index, int reveal)
{
  @autoreleasepool
    {
      [(CFSidebarView *)host.sidebar.documentView showCurrentFile:index reveal:reveal != 0];
    }
}
