// SPDX-License-Identifier: GPL-3.0-or-later
// AppKit owns input methods and table navigation. Filtering in Scheme
// runs between modal event loops, never from an Objective-C callback.
#import <Cocoa/Cocoa.h>

@interface CFCommandPicker : NSObject
  <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate>
@property NSPanel *panel;
@property NSSearchField *field;
@property NSTableView *table;
@property NSMutableArray<NSString *> *rows;
@property NSString *title;
- (instancetype)initWithTitle:(NSString *)title;
- (NSInteger)readSelection:(int)total;
@end

@implementation CFCommandPicker
- (instancetype)initWithTitle:(NSString *)title
{
  if ((self = [super init]))
    {
      self.title = title;
      self.rows = [NSMutableArray array];
      self.panel = [[NSPanel alloc] initWithContentRect:NSMakeRect (0, 0, 610, 408)
                                             styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                               backing:NSBackingStoreBuffered defer:NO];
      self.panel.releasedWhenClosed = NO;
      self.panel.delegate = self;
      self.panel.identifier = @"ChezPicker";
      self.field = [[NSSearchField alloc] initWithFrame:NSMakeRect (14, 364, 582, 28)];
      self.field.delegate = self;
      self.field.placeholderString = @"Filter words in any order    !word to exclude";
      [self.panel.contentView addSubview:self.field];
      self.panel.initialFirstResponder = self.field;
      NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect (14, 38, 582, 314)];
      scroll.hasVerticalScroller = YES;
      self.table = [[NSTableView alloc] initWithFrame:scroll.contentView.bounds];
      self.table.headerView = nil;
      self.table.rowHeight = 20;
      self.table.usesAlternatingRowBackgroundColors = YES;
      NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"result"];
      column.width = scroll.contentSize.width - 4;
      column.editable = NO;
      [self.table addTableColumn:column];
      self.table.delegate = self;
      self.table.dataSource = self;
      self.table.target = self;
      self.table.doubleAction = @selector(accept:);
      scroll.documentView = self.table;
      [self.panel.contentView addSubview:scroll];
      NSTextField *hint = [NSTextField labelWithString:@"↑ ↓   Move      Return   Select      Esc   Cancel"];
      hint.textColor = NSColor.secondaryLabelColor;
      hint.frame = NSMakeRect (16, 9, 570, 20);
      [self.panel.contentView addSubview:hint];
      [self.panel center];
    }
  return self;
}
- (NSInteger)numberOfRowsInTableView:(NSTableView *)table { return self.rows.count; }
- (id)tableView:(NSTableView *)table objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)i
{
  return self.rows[i];
}
- (void)controlTextDidChange:(NSNotification *)notification
{
  // Keep the field editor and its marked text alive while composing.
  if (![(NSTextView *)self.field.currentEditor hasMarkedText])
    [NSApp stopModalWithCode:2];
}
- (void)accept:(id)sender
{
  if (self.table.selectedRow >= 0)
    [NSApp stopModalWithCode:1];
  else
    NSBeep ();
}
- (BOOL)windowShouldClose:(NSWindow *)sender
{
  [NSApp stopModalWithCode:0];
  return NO;
}
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)sel
{
  if (view.hasMarkedText)
    return NO;
  if (sel == @selector(cancelOperation:))
    [NSApp stopModalWithCode:0];
  else if (sel == @selector(insertNewline:))
    [self accept:view];
  else if (sel == @selector(moveDown:) || sel == @selector(moveUp:))
    {
      NSInteger n = self.rows.count;
      if (n)
        {
          NSInteger i = (self.table.selectedRow + n + (sel == @selector(moveDown:) ? 1 : -1)) % n;
          [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:i] byExtendingSelection:NO];
          [self.table scrollRowToVisible:i];
        }
    }
  else
    return NO;
  return YES;
}
- (NSInteger)readSelection:(int)total
{
  self.panel.title = [NSString stringWithFormat:@"%@    %d matches%@", self.title, total,
                               total > self.rows.count ? @" (first 200)" : @""];
  [self.table reloadData];
  if (self.rows.count)
    {
      [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
      [self.table scrollRowToVisible:0];
    }
  return [NSApp runModalForWindow:self.panel];
}
@end
