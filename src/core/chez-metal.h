// SPDX-License-Identifier: GPL-3.0-or-later
#import <Cocoa/Cocoa.h>
#import "chez-timing.h"

extern NSAttributedStringKey const CFOrgNumberAttribute;
extern NSAttributedStringKey const CFOrgInlineAttribute;
extern NSAttributedStringKey const CFInlayHintAttribute;

// Report geometry only. Never restart a live syllable to reposition it.
void CFCompositionMoved (NSTextView *client);

// A nil editor theme follows the application's effective appearance.
@interface CFMetalWindow : NSWindow
@property (readonly) BOOL drawingSnapshot;
- (void)cacheView:(NSView *)view toBitmapImageRep:(NSBitmapImageRep *)rep;
- (void)useEditorAppearance:(NSAppearance *)appearance;
// Terminal input goes directly to its context, bypassing NSWindow's
// ordinary key dispatch for documents and the shared field editor.
- (BOOL)handleTerminalKey:(NSEvent *)event client:(NSTextView *)client;
@end

// One text system in either backend. No extra editable document or input
// client. AppKit owns glyph generation, selection and the insertion point.
@interface CFMetalTextView : NSTextView
@property (nonatomic, strong) id<CFInputTimer> inputTimer;
@property (class) int rendererMode;
@property BOOL hasVirtualLabels;
@property int whitespaceMarks;
@property (copy) NSIndexSet *hiddenCharacters;
// An emphasized insertion site stays visible while the view retains
// first responder, including across changes of key window.
@property (nonatomic) BOOL emphasizeCaret;
// One-based UTF-16 position, or zero for no highlighted line.
@property (nonatomic) NSUInteger highlightedLinePosition;
@property (nonatomic) BOOL captureDraft;
@property (nonatomic) NSInteger cursorStyle; // 0 bar, 1 outlined box, 2 horizontal bar
- (void)applyRendererMode;
- (void)viewportMoved:(NSNotification *)notification;
@property (readonly) NSDictionary<NSString *, NSNumber *> *metalMetrics;
@property (readonly) NSData *metalReadback;
@end
