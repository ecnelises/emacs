// SPDX-License-Identifier: GPL-3.0-or-later
struct window { int width; };
struct window *XWINDOW (long);
void call1 (long);

__attribute__((objc_root_class))
@interface View
@end

@implementation View
- (int)width:(long)value
{
  struct window *w = XWINDOW (value);
  call1 (value);
  return w->width; // expected-warning {{GC audit: 'w' may be stale}}
}

+ (int)refreshedWidth:(long)value
{
  struct window *w = XWINDOW (value);
  call1 (value);
  w = XWINDOW (value);
  return w->width;
}
@end

@implementation View (Callbacks)
+ (int)aliasWidth:(long)value
{
  struct window *w = XWINDOW (value);
  struct window *alias = w;
  call1 (value);
  return alias->width; // expected-warning {{GC audit: 'alias' may be stale}}
}
@end
