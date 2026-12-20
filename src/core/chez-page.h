// SPDX-License-Identifier: GPL-3.0-or-later
// Workbench and Dired share a read-only page. Display text and link
// indices belong to one Scheme snapshot, separate from editable panes.
@interface CFPageView : NSTextView
@property NSMutableArray<NSValue *> *links;
@property NSMutableData *rowStarts;
@property NSMutableAttributedString *content;
@property NSFont *normal, *bold, *small;
@property NSColor *ink, *muted, *accent;
@property NSRange highlight;
@property BOOL inlineLinks;
@end

@implementation CFPageView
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
      page.textContainerInset = NSMakeSize (24, 20);
      page.backgroundColor = scroll.backgroundColor;
      page.linkTextAttributes = @{NSCursorAttributeName:NSCursor.pointingHandCursor};
      page.links = [NSMutableArray array];
      page.rowStarts = [NSMutableData data];
      page.content = [NSMutableAttributedString new];
      page.ink = host.view.textColor ?: NSColor.textColor;
      page.muted = [page.ink colorWithAlphaComponent:0.72];
      page.accent = host.syntaxColors[1] ?: NSColor.linkColor;
      page.normal = host.view.font ?: [NSFont monospacedSystemFontOfSize:15 weight:NSFontWeightRegular];
      NSFontManager *fonts = NSFontManager.sharedFontManager;
      page.bold = [fonts convertFont:page.normal toHaveTrait:NSBoldFontMask];
      page.small = [fonts convertFont:page.normal toSize:MAX (11, page.normal.pointSize - 2)];
      scroll.documentView = page;
      [host.window.contentView addSubview:scroll];

      NSFont *large = [fonts convertFont:page.bold toSize:round (page.bold.pointSize * 1.35)];
      [page append:[[NSString stringWithUTF8String:title] stringByAppendingString:@"\n"]
             font:large color:page.ink];
      [page spaceFrom:0 before:0 after:5];
      if (*subtitle)
        [page append:[[NSString stringWithUTF8String:subtitle] stringByAppendingString:@"\n"]
               font:page.small color:page.muted];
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
        [page append:kind == 1 ? @"   " : @"\n" font:page.normal color:page.ink];
      page.inlineLinks = kind == 1;
      NSUInteger start = page.content.length;
      [page.rowStarts appendBytes:&start length:sizeof start];
      NSString *name = [NSString stringWithUTF8String:label];
      if (kind == 0 || kind == 4)
        {
          [page append:[name stringByAppendingString:@"\n"] font:kind == 0 ? page.bold : page.small
                 color:kind == 0 ? page.ink : page.muted];
          [page spaceFrom:start before:kind == 0 ? 13 : 0 after:kind == 0 ? 5 : 2];
          return;
        }
      if (!page.inlineLinks)
        [page append:@"- " font:page.normal color:page.muted];
      NSRange range = NSMakeRange (page.content.length, name.length);
      [page append:name font:kind == 2 ? page.normal : page.bold color:page.accent];
      if (index >= 0 && (NSUInteger)index == page.links.count)
        {
          [page.links addObject:[NSValue valueWithRange:range]];
          [page.content addAttribute:NSLinkAttributeName value:@(index).stringValue range:range];
        }
      if (*detail)
        [page append:[@"  " stringByAppendingString:[NSString stringWithUTF8String:detail]]
               font:page.small color:page.muted];
      if (!page.inlineLinks)
        {
          [page append:@"\n" font:page.normal color:page.ink];
          [page spaceFrom:start before:0 after:2];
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
      [host.window makeFirstResponder:page];
      cf_gui_page_select (selected);
    }
}
