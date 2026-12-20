// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>

// One text system in either backend. No extra editable document or input
// client. AppKit owns glyph generation, selection and the insertion point.
@interface CFMetalTextView : NSTextView
@property (class) int rendererMode;
@property NSInteger cursorStyle; // 0 bar, 1 outlined box, 2 horizontal bar
- (void)applyRendererMode;
- (void)viewportMoved:(NSNotification *)notification;
@property (readonly) NSDictionary<NSString *, NSNumber *> *metalMetrics;
@property (readonly) NSData *metalReadback;
@end
