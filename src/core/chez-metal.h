// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>

// One text system in either backend. No extra editable document or input
// client. AppKit owns glyph generation, selection and the insertion point.
@interface CFMetalTextView : NSTextView
@property (class) int rendererMode;
- (void)applyRendererMode;
@property (readonly) NSDictionary<NSString *, NSNumber *> *metalMetrics;
@end
