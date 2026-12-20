// SPDX-License-Identifier: GPL-3.0-or-later
// Workbench and Dired share a read-only page. Display text and link
// indices belong to one Scheme snapshot, separate from editable panes.
@interface CFPageView : CFMetalTextView
@property NSMutableArray<NSValue *> *links;
@property NSMutableData *rowStarts;
@property NSMutableAttributedString *content;
@property NSFont *normal, *bold, *small;
@property NSColor *ink, *muted, *accent;
@property NSRange highlight;
@property BOOL inlineLinks;
@property BOOL dired;
@property NSFont *titleFont, *sectionFont;
@property NSUInteger firstEntry;
@property CGFloat detailColumn;
@property NSFont *actionFont;
@property NSUInteger shortcuts;
@property CGFloat actionWidth;
@end

@implementation CFPageView
- (void)alignDetails
{
  // One paragraph attribute for all entries. Resizing must not rebuild
  // the directory snapshot or move the selected link.
  if (self.content || !self.firstEntry || self.firstEntry >= self.textStorage.length) return;
  if (!self.dired && !self.shortcuts) return;
  CGFloat column = floor (NSWidth (self.bounds) - 2 * (self.textContainerInset.width
                             + self.textContainer.lineFragmentPadding) - 4);
  if (column < 1 || self.detailColumn == column) return;
  self.detailColumn = column;
  NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
  if (self.shortcuts)
    {
      NSInteger columns = MAX (1, MIN (4, floor (column / MAX (1, self.actionWidth + 16))));
      p.defaultTabInterval = floor (column / columns);
      p.tabStops = @[];
      p.minimumLineHeight = ceil (self.actionFont.pointSize * 1.66);
      NSRange actions = NSUnionRange (self.links.firstObject.rangeValue, self.links[self.shortcuts - 1].rangeValue);
      [self.textStorage beginEditing];
      for (NSUInteger i = 1; i < self.shortcuts; ++i)
        {
          // Swap a single separator. Existing links, selection and
          // keyboard targets stay at the same UTF-16 offsets.
          NSUInteger j = self.links[i].rangeValue.location - 1;
          unichar sep = i % columns == 0 ? '\n' : '\t';
          if ([self.string characterAtIndex:j] != sep)
            [self.textStorage replaceCharactersInRange:NSMakeRange (j, 1)
                                            withString:sep == '\t' ? @"\t" : @"\n"];
        }
      [self.textStorage addAttribute:NSParagraphStyleAttributeName value:p range:actions];
      [self.textStorage endEditing];
      return;
    }
  p.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:column options:@{}]];
  p.lineBreakMode = NSLineBreakByTruncatingMiddle;
  p.minimumLineHeight = ceil (self.normal.pointSize * 1.55);
  [self.textStorage addAttribute:NSParagraphStyleAttributeName value:p
                          range:NSMakeRange (self.firstEntry, self.textStorage.length - self.firstEntry)];
}

- (void)setFrameSize:(NSSize)size
{
  [super setFrameSize:size];
  if (!self.inLiveResize || !self.dired) [self alignDetails];
}

- (void)viewDidEndLiveResize
{
  [super viewDidEndLiveResize];
  [self alignDetails];
}

- (void)clickedOnLink:(id)link atIndex:(NSUInteger)pos
{
  // Never ask Launch Services to interpret a label or path as a URL.
  if (host.action || ![link isKindOfClass:NSString.class]) return;
  NSUInteger i = [link integerValue];
  if (i < self.links.count && NSLocationInRange (pos, self.links[i].rangeValue))
    {
      host.clickOffset = i;
      host.action = 54;
    }
}

- (void)append:(NSString *)text font:(NSFont *)font color:(NSColor *)color
{
  [self.content appendAttributedString:[[NSAttributedString alloc]
    initWithString:text attributes:@{NSFontAttributeName:font, NSForegroundColorAttributeName:color}]];
}

- (void)spaceFrom:(NSUInteger)start before:(CGFloat)before after:(CGFloat)after
{
  NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
  p.paragraphSpacingBefore = before;
  p.paragraphSpacing = after;
  [self.content addAttribute:NSParagraphStyleAttributeName value:p
                       range:NSMakeRange (start, self.content.length - start)];
}
@end

static CFPageView *page;

static BOOL
cf_page_focused (void)
{
  return page && host.window.firstResponder == page;
}

void
cf_gui_page_close (void)
{
  @autoreleasepool
    {
      if (cf_page_focused ()) [host.window makeFirstResponder:host.view];
      [page.enclosingScrollView removeFromSuperview];
      page = nil;
    }
}

void
cf_gui_page_open (const char *title, const char *subtitle)
{
  @autoreleasepool
    {
      cf_gui_page_close ();
      NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:host.split.frame];
      scroll.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
      scroll.hasVerticalScroller = YES;
      scroll.autohidesScrollers = YES;
      scroll.backgroundColor = host.view.backgroundColor;
      page = [[CFPageView alloc] initWithFrame:(NSRect){NSZeroPoint, scroll.contentSize}];
      page.identifier = @"ChezPage";
      page.dired = !strncmp (title, "Dired   ", 8);
      page.editable = NO;
      page.selectable = YES;
      page.allowsUndo = NO;
      page.automaticLinkDetectionEnabled = NO;
      page.verticallyResizable = YES;
      page.horizontallyResizable = NO;
      page.autoresizingMask = NSViewWidthSizable;
      page.maxSize = NSMakeSize (CGFLOAT_MAX, CGFLOAT_MAX);
      page.textContainer.containerSize = NSMakeSize (scroll.contentSize.width, CGFLOAT_MAX);
      page.textContainer.widthTracksTextView = YES;
      page.textContainerInset = page.dired ? NSMakeSize (14, 12) : NSMakeSize (22, 16);
      page.backgroundColor = scroll.backgroundColor;
      page.linkTextAttributes = @{NSCursorAttributeName:NSCursor.pointingHandCursor};
      page.links = [NSMutableArray array];
      page.rowStarts = [NSMutableData data];
      page.content = [NSMutableAttributedString new];
      page.ink = host.view.textColor ?: NSColor.textColor;
      page.muted = [page.ink colorWithAlphaComponent:0.72];
      page.accent = host.syntaxColors[1] ?: NSColor.linkColor;
      page.normal = editor_font (NO, 0, NO);
      page.bold = editor_font (NO, 0, YES);
      page.small = editor_font (NO, -2, NO);
      page.sectionFont = editor_font (YES, 1, YES);
      page.actionFont = editor_font (YES, 0, NO);
      page.titleFont = editor_font (YES, page.dired ? 3 : 6, YES);
      scroll.documentView = page;
      [host.window.contentView addSubview:scroll];

      NSString *heading = [NSString stringWithUTF8String:title];
      if (page.dired)
        {
          NSString *path = [heading substringFromIndex:8];
          if (path.isAbsolutePath) path = path.stringByAbbreviatingWithTildeInPath;
          [page append:@"Dired   " font:page.titleFont color:page.ink];
          [page append:[path stringByAppendingString:@"\n"] font:page.normal color:page.ink];
          NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
          p.lineBreakMode = NSLineBreakByTruncatingMiddle;
          p.paragraphSpacing = 4;
          [page.content addAttribute:NSParagraphStyleAttributeName value:p range:NSMakeRange (0, page.content.length)];
        }
      else
        {
          [page append:[heading stringByAppendingString:@"\n"] font:page.titleFont color:page.ink];
          [page spaceFrom:0 before:0 after:5];
        }
      if (*subtitle)
        {
          NSUInteger start = page.content.length;
          [page append:[[NSString stringWithUTF8String:subtitle] stringByAppendingString:@"\n"]
                 font:editor_font (YES, -1, NO) color:page.muted];
          [page spaceFrom:start before:0 after:10];
        }
      page.firstEntry = page.content.length;
    }
}

void
cf_gui_page_row (int kind, int index, const char *label, const char *detail)
{
  @autoreleasepool
    {
      // Only the action strip flows horizontally. Files, directories
      // and projects each occupy their own paragraph under a section.
      if (page.inlineLinks)
        [page append:kind == 1 ? @"   " : kind == 6 ? @"\t" : @"\n" font:page.normal color:page.ink];
      page.inlineLinks = kind == 1 || kind == 6;
      NSUInteger start = page.content.length;
      [page.rowStarts appendBytes:&start length:sizeof start];
      NSString *name = [NSString stringWithUTF8String:label];
      if (kind == 6)
        {
          NSString *key = [NSString stringWithUTF8String:detail];
          [page append:[key stringByAppendingString:@"  "] font:page.bold color:page.accent];
          [page append:name font:page.actionFont color:page.ink];
          NSRange range = NSMakeRange (start, page.content.length - start);
          page.actionWidth = MAX (page.actionWidth, ceil ([page.content attributedSubstringFromRange:range].size.width));
          if (index >= 0 && (NSUInteger)index == page.links.count)
            {
              [page.links addObject:[NSValue valueWithRange:range]];
              [page.content addAttribute:NSLinkAttributeName value:@(index).stringValue range:range];
              page.shortcuts++;
            }
          return;
        }
      if (kind == 0 || kind == 4)
        {
          [page append:[name stringByAppendingString:@"\n"] font:kind == 0 ? page.sectionFont : page.small
                 color:kind == 0 ? page.ink : page.muted];
          [page spaceFrom:start before:kind == 0 ? 13 : 0 after:kind == 0 ? 5 : 2];
          return;
        }
      if (!page.inlineLinks && !page.dired)
        [page append:@"- " font:page.normal color:page.muted];
      NSRange range = NSMakeRange (page.content.length, name.length);
      BOOL marked = page.dired && [name hasPrefix:@"* "];
      NSColor *color = marked ? host.syntaxColors[4] :
        page.dired && kind == 2 ? page.ink : page.accent;
      [page append:name font:kind == 2 && !marked ? page.normal : page.bold color:color];
      if (index >= 0 && (NSUInteger)index == page.links.count)
        {
          [page.links addObject:[NSValue valueWithRange:range]];
          [page.content addAttribute:NSLinkAttributeName value:@(index).stringValue range:range];
        }
      if (*detail)
        [page append:[(page.dired ? @"\t\u00a0\u00a0" : @"  ") stringByAppendingString:[NSString stringWithUTF8String:detail]]
               font:page.small color:page.muted];
      if (!page.inlineLinks)
        {
          [page append:@"\n" font:page.normal color:page.ink];
          if (!page.dired) [page spaceFrom:start before:0 after:2];
        }
    }
}

void
cf_gui_page_select (int selected)
{
  @autoreleasepool
    {
      NSLayoutManager *layout = page.layoutManager;
      if (page.highlight.length)
        [layout removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:page.highlight];
      page.highlight = NSMakeRange (0, 0);
      // -1 clears selection. -2-row scrolls to an ordinary text or
      // heading row, keeping it separate from the clickable link indices.
      if (selected < -1)
        {
          NSUInteger row = -(NSInteger) selected - 2;
          if (row < page.rowStarts.length / sizeof (NSUInteger))
            {
              const NSUInteger *starts = page.rowStarts.bytes;
              [page scrollRangeToVisible:NSMakeRange (starts[row], 0)];
            }
          return;
        }
      if (selected < 0 || (NSUInteger)selected >= page.links.count) return;
      NSRange range = page.links[selected].rangeValue;
      if (page.dired) range = [page.string lineRangeForRange:range];
      page.highlight = range;
      NSColor *bg = host.view.selectedTextAttributes[NSBackgroundColorAttributeName];
      [layout addTemporaryAttribute:NSBackgroundColorAttributeName
                              value:bg ?: NSColor.selectedTextBackgroundColor forCharacterRange:range];
      [page scrollRangeToVisible:range];
    }
}

void
cf_gui_page_show (int selected)
{
  @autoreleasepool
    {
      // Layout once, including for directories with thousands of files.
      [page.textStorage setAttributedString:page.content];
      page.content = nil;
      [page alignDetails];
      [host.window makeFirstResponder:page];
      cf_gui_page_select (selected);
    }
}
