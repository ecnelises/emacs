/* SPDX-License-Identifier: GPL-3.0-or-later */
#import "nsglyphatlas.h"
#include "core/scene.h"
#include <stdio.h>

#define CHECK(x) do { if (!(x)) { fprintf (stderr, "atlas failure at line %d: %s\n", __LINE__, #x); return 1; } } while (0)

enum { width = 256, height = 144 };
static unsigned char reference[height][width], pixels[height][width][4];

static int
compare_times (const void *a, const void *b)
{
  double x = *(const double *)a, y = *(const double *)b;
  return (x > y) - (x < y);
}

/* Compare a pass followed by individual blits with completing the same
   pass using texel reads.  The clear represents previously drawn ink.
   Read back in a separate command so it is outside the GPU timing.  */
static int
surface_regions (void)
{
  enum { w = 1200, h = 1000, bytes = w * h * 4, samples = 31 };
  id<MTLDevice> device = MTLCreateSystemDefaultDevice ();
  EmacsGlyphAtlas *atlas = [[EmacsGlyphAtlas alloc] initWithDevice:device colorSpace:NULL];
  id<MTLCommandQueue> queue = [device newCommandQueue];
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:w height:h mipmapped:NO];
  desc.usage = MTLTextureUsageShaderRead;
  id<MTLTexture> source = [device newTextureWithDescriptor:desc];
  desc.usage = MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> target = [device newTextureWithDescriptor:desc];
  id<MTLBuffer> result = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
  CHECK (atlas && queue && source && target && result);
  NSMutableData *image = [NSMutableData dataWithLength:bytes];
  unsigned char *data = image.mutableBytes;
  for (size_t i = 0; i < bytes; ++i)
    data[i] = (i * 73 + i / 11 + i / 257) & 255;
  [source replaceRegion:MTLRegionMake2D (0, 0, w, h) mipmapLevel:0
              withBytes:data bytesPerRow:w * 4];
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = target;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].clearColor = MTLClearColorMake (0, 0, 0, 0);
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  BOOL measure = getenv ("EMACS_METAL_SURFACE_BENCH") != NULL;
  const unsigned holes[] = {1, 7, 35, EMACS_MAX_REGIONS};
  for (unsigned k = 0; k < sizeof holes / sizeof *holes; ++k)
    {
      struct emacs_regions plan = {.width = w, .height = h};
      NSMutableData *expected = [image mutableCopy];
      for (unsigned i = 0; i < holes[k]; ++i)
        {
          struct emacs_pixel_rect r = {1 + i * 103 % 1024, 1 + i * 7, 157, 5};
          CHECK (emacs_regions_add (&plan, r));
          for (unsigned y = r.y; y < r.y + r.height; ++y)
            memset ((unsigned char *)expected.mutableBytes + (y * w + r.x) * 4, 0, r.width * 4);
        }
      struct emacs_pixel_rect rects[EMACS_MAX_COPIES];
      size_t count = emacs_regions_copies (&plan, rects);
      CHECK (count == 3 * holes[k] + 1);
      double cpu[2][samples] = {}, gpu[2][samples] = {};
      for (unsigned round = 0; round < (measure ? samples + 1 : 1); ++round)
        for (unsigned trial = 0; trial < 2; ++trial)
          @autoreleasepool
            {
              unsigned draw = trial ^ (round & 1);
              id<MTLCommandBuffer> cmd = [queue commandBuffer];
              id<MTLRenderCommandEncoder> encoder = [cmd renderCommandEncoderWithDescriptor:pass];
              CHECK (encoder);
              [encoder setScissorRect:(MTLScissorRect){7, 10, 1, 1}];
              CFAbsoluteTime start = CFAbsoluteTimeGetCurrent ();
              if (draw)
                {
                  NSUInteger batches = [atlas drawSurface:source rectangles:rects
                                                     count:count encoder:encoder];
                  CHECK (batches == (count + 255) / 256);
                }
              [encoder endEncoding];
              if (!draw)
                {
                  id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
                  for (size_t i = 0; i < count; ++i)
                    {
                      struct emacs_pixel_rect r = rects[i];
                      MTLOrigin origin = MTLOriginMake (r.x, r.y, 0);
                      [blit copyFromTexture:source sourceSlice:0 sourceLevel:0 sourceOrigin:origin
                                 sourceSize:MTLSizeMake (r.width, r.height, 1)
                                  toTexture:target destinationSlice:0 destinationLevel:0
                          destinationOrigin:origin];
                    }
                  [blit endEncoding];
                }
              double elapsed = 1e6 * (CFAbsoluteTimeGetCurrent () - start);
              [cmd commit];
              [cmd waitUntilCompleted];
              CHECK (cmd.status == MTLCommandBufferStatusCompleted);
              if (round)
                {
                  cpu[draw][round - 1] = elapsed;
                  if (@available (macOS 10.15, *))
                    gpu[draw][round - 1] = 1e6 * (cmd.GPUEndTime - cmd.GPUStartTime);
                  continue;
                }
              id<MTLCommandBuffer> read = [queue commandBuffer];
              id<MTLBlitCommandEncoder> copy = [read blitCommandEncoder];
              [copy copyFromTexture:target sourceSlice:0 sourceLevel:0
                       sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:MTLSizeMake (w, h, 1)
                           toBuffer:result destinationOffset:0 destinationBytesPerRow:w * 4
                  destinationBytesPerImage:bytes];
              [copy endEncoding];
              [read commit];
              [read waitUntilCompleted];
              CHECK (read.status == MTLCommandBufferStatusCompleted);
              CHECK (!memcmp (expected.bytes, result.contents, bytes));
            }
      if (measure)
        for (unsigned mode = 0; mode < 2; ++mode)
          {
            qsort (cpu[mode], samples, sizeof (double), compare_times);
            qsort (gpu[mode], samples, sizeof (double), compare_times);
            printf ("Surface %zu %s CPU %.2f/%.2f GPU %.2f/%.2f us P50/P95\n",
                    count, mode ? "draw" : "blit", cpu[mode][15], cpu[mode][29],
                    gpu[mode][15], gpu[mode][29]);
          }
    }
  return 0;
}

static int
color_glyphs (void)
{
  id<MTLDevice> device = MTLCreateSystemDefaultDevice ();
  EmacsGlyphAtlas *atlas = [[EmacsGlyphAtlas alloc] initWithDevice:device colorSpace:NULL];
  CHECK (atlas);
  [atlas beginFrame];
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:width height:height mipmapped:NO];
  desc.usage = MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> target = [device newTextureWithDescriptor:desc];
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = target;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  pass.colorAttachments[0].clearColor = MTLClearColorMake (0, 0, 0, 0);
  id<MTLCommandQueue> queue = [device newCommandQueue];
  id<MTLCommandBuffer> cmd = [queue commandBuffer];
  id<MTLRenderCommandEncoder> encoder = [cmd renderCommandEncoderWithDescriptor:pass];
  MTLSize size = MTLSizeMake (width, height, 1);
  CTFontRef font = CTFontCreateWithName (CFSTR ("Apple Color Emoji"), 16, NULL);
  CHECK (font && (CTFontGetSymbolicTraits (font) & kCTFontColorGlyphsTrait));
  UniChar chars[] = {0xd83d, 0xde00};
  CGGlyph ids[2] = {};
  CHECK (CTFontGetGlyphsForCharacters (font, chars, ids, 2) && ids[0]);
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB ();
  memset (pixels, 0, sizeof pixels);
  CGContextRef ctx = CGBitmapContextCreate (pixels, width, height, 8, width * 4,
    space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  CHECK (ctx);
  for (int scale = 1; scale <= 2; ++scale)
    {
      CGContextSaveGState (ctx);
      CGContextScaleCTM (ctx, scale, scale);
      struct emacs_scene_glyph run[4];
      for (int i = 0; i < 4; ++i)
        {
          run[i] = (struct emacs_scene_glyph){ids[0], (i % 2) * 64, 10 + i * 60, scale * 56};
          CGPoint pos = {(run[i].x + (double) run[i].phase / EMACS_GLYPH_PHASES) / scale,
                         (height - run[i].baseline) / (CGFloat)scale};
          CTFontDrawGlyphs (font, ids, &pos, 1, ctx);
        }
      CGContextRestoreGState (ctx);
      vector_float4 ink = {0, 0, 0, 1};
      CHECK ([atlas draw:run count:4 font:font scale:scale color:ink size:size encoder:encoder]);
    }
  CGContextRelease (ctx);
  [encoder endEncoding];
  id<MTLBuffer> result = [device newBufferWithLength:sizeof pixels
                                             options:MTLResourceStorageModeShared];
  id<MTLBlitCommandEncoder> copy = [cmd blitCommandEncoder];
  [copy copyFromTexture:target sourceSlice:0 sourceLevel:0
           sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:size
               toBuffer:result destinationOffset:0 destinationBytesPerRow:width * 4
  destinationBytesPerImage:sizeof pixels];
  [copy endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  CHECK (cmd.status == MTLCommandBufferStatusCompleted);
  CHECK (!memcmp (pixels, result.contents, sizeof pixels));
  unsigned colored = 0;
  for (int y = 0; y < height; ++y)
    for (int x = 0; x < width; ++x)
      colored += pixels[y][x][0] != pixels[y][x][2];
  CHECK (colored > 1000 && atlas.hits == 4 && atlas.misses == 4);
  printf ("Metal color atlas %u colored pixels, 4 hits, 4 misses\n", colored);

  /* The first glyph is valid, but a late overwrite of the second must
     release both reservations without disturbing the existing one.  */
  [atlas beginFrame];
  cmd = [queue commandBuffer];
  encoder = [cmd renderCommandEncoderWithDescriptor:pass];
  struct emacs_scene_glyph pair[] = {{ids[0], 0, 16, 60}, {ids[0], 0, 96, 60}};
  struct emacs_pixel_rect cell = {16, 20, 120, 48};
  struct emacs_regions plan = {.width = width, .height = height};
  CHECK (emacs_regions_add (&plan, (struct emacs_pixel_rect){0, 0, 1, 1}));
  memset (pixels, 255, sizeof pixels);
  ctx = CGBitmapContextCreate (pixels, width, height, 8, width * 4, space,
    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  CHECK (ctx);
  CGContextScaleCTM (ctx, 2, 2);
  for (int i = 0; i < 2; ++i)
    {
      CGPoint pos = {pair[i].x / 2, (height - pair[i].baseline) / 2};
      CTFontDrawGlyphs (font, ids, &pos, 1, ctx);
    }
  CGContextRelease (ctx);
  unsigned char *changed = NULL;
  for (int y = 0; y < height && !changed; ++y)
    for (int x = 96; x < width; ++x)
      if (pixels[y][x][0] != pixels[y][x][2])
        {
          changed = pixels[y][x];
          break;
        }
  CHECK (changed);
  *changed ^= 1;
  CHECK (![atlas drawMatching:pair count:2 font:font scale:2 backdrop:cell
                        pixels:(unsigned char *)pixels stride:sizeof pixels[0]
                          size:size regions:&plan encoder:encoder]);
  CHECK (plan.count == 1);
  *changed ^= 1;
  CHECK ([atlas drawMatching:pair count:2 font:font scale:2 backdrop:cell
                       pixels:(unsigned char *)pixels stride:sizeof pixels[0]
                         size:size regions:&plan encoder:encoder]);
  CHECK (plan.count == 3);
  CHECK (![atlas drawMatching:pair count:2 font:font scale:2 backdrop:cell
                        pixels:(unsigned char *)pixels stride:sizeof pixels[0]
                          size:size regions:&plan encoder:encoder]);
  CHECK (plan.count == 3);
  [encoder endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  CHECK (cmd.status == MTLCommandBufferStatusCompleted);
  CGColorSpaceRelease (space);
  CFRelease (font);
  return 0;
}

/* Compare the instanced background and ink against a full bitmap.
   Keep the last glyph visible at both sides of the inline byte limit.  */
static int
matched_runs (id<MTLDevice> device, id<MTLCommandQueue> queue,
              MTLRenderPassDescriptor *pass, id<MTLTexture> target)
{
  EmacsGlyphAtlas *atlas = [[EmacsGlyphAtlas alloc] initWithDevice:device colorSpace:NULL];
  [atlas beginFrame];
  CTFontRef font = CTFontCreateWithName (CFSTR ("Menlo"), 20, NULL);
  UniChar chars[] = {' ', 'M'};
  CGGlyph ids[2];
  CHECK (atlas && font && CTFontGetGlyphsForCharacters (font, chars, ids, 2));
  CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB ();
  memset (pixels, 255, sizeof pixels);
  CGContextRef ctx = CGBitmapContextCreate (pixels, width, height, 8, width * 4, space,
    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Host);
  CGColorSpaceRelease (space);
  CHECK (ctx);
  CGContextSetAllowsFontSubpixelPositioning (ctx, true);
  CGContextSetShouldSubpixelPositionFonts (ctx, true);
  CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
  for (unsigned row = 0; row < 3; ++row)
    {
      CGPoint p = {180 + 0.25 * row, height - (row * 36 + 26)};
      CTFontDrawGlyphs (font, &ids[1], &p, 1, ctx);
    }
  CGContextRelease (ctx);

  id<MTLCommandBuffer> cmd = [queue commandBuffer];
  id<MTLRenderCommandEncoder> encoder = [cmd renderCommandEncoderWithDescriptor:pass];
  struct emacs_regions regions = {.width = width, .height = height};
  const unsigned lengths[] = {1, 255, 256, 256};
  for (unsigned row = 0; row < 4; ++row)
    {
      struct emacs_scene_glyph run[256];
      unsigned n = lengths[row];
      for (unsigned i = 0; i < n; ++i)
        run[i] = (struct emacs_scene_glyph){ids[0], 0, 8, row * 36 + 26};
      if (row < 3)
        run[n - 1] = (struct emacs_scene_glyph){ids[1], row * 64, 180, row * 36 + 26};
      struct emacs_pixel_rect cell = {0, row * 36, width, 36};
      CHECK ([atlas drawMatching:run count:n font:font scale:1 backdrop:cell
                          pixels:(unsigned char *)pixels stride:sizeof pixels[0]
                            size:MTLSizeMake (width, height, 1) regions:&regions encoder:encoder]);
    }
  [encoder endEncoding];
  id<MTLBuffer> result = [device newBufferWithLength:sizeof pixels
                                             options:MTLResourceStorageModeShared];
  id<MTLBlitCommandEncoder> copy = [cmd blitCommandEncoder];
  [copy copyFromTexture:target sourceSlice:0 sourceLevel:0
           sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:MTLSizeMake (width, height, 1)
               toBuffer:result destinationOffset:0 destinationBytesPerRow:width * 4
  destinationBytesPerImage:sizeof pixels];
  [copy endEncoding];
  [cmd commit];
  [cmd waitUntilCompleted];
  CFRelease (font);
  CHECK (cmd.status == MTLCommandBufferStatusCompleted && regions.count == 4);
  CHECK (!memcmp (pixels, result.contents, sizeof pixels));
  CHECK (atlas.glyphDraws == 5);
  [atlas beginFrame];
  CHECK (!atlas.glyphDraws);
  return 0;
}

static int
exercise (void)
{
  id<MTLDevice> device = MTLCreateSystemDefaultDevice ();
  EmacsGlyphAtlas *atlas = [[EmacsGlyphAtlas alloc] initWithDevice:device colorSpace:NULL];
  CHECK (atlas);
  [atlas beginFrame];
  CTFontRef firstFont = NULL;
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:width height:height mipmapped:NO];
  desc.usage = MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> target = [device newTextureWithDescriptor:desc];
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = target;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  pass.colorAttachments[0].clearColor = MTLClearColorMake (0, 0, 0, 0);
  id<MTLCommandQueue> queue = [device newCommandQueue];
  id<MTLCommandBuffer> command = [queue commandBuffer];
  id<MTLRenderCommandEncoder> encoder = [command renderCommandEncoderWithDescriptor:pass];
  CHECK (encoder);
  MTLScissorRect clip = {6, 0, width - 12, height};
  [encoder setScissorRect:clip];
  MTLSize size = MTLSizeMake (width, height, 1);
  /* A fill-only frame must reset the preceding scissor and render both
     edges without creating a font page.  The third fill has one bad pixel.  */
  struct emacs_scene_fill solids[] = {
    {{0, 0, 3, 11}, 0xff123456, EMACS_FILL_CURSOR},
    {{width - 13, height - 1, 13, 1}, 0xff9876ab, EMACS_FILL_DECORATION},
    {{8, 4, 2, 1}, 0xff010203, EMACS_FILL_BACKGROUND},
    {{5, 14, 239, 2}, 0xffee8811, EMACS_FILL_DOTS, 4},
    {{9, 21, 240, 3}, 0xff2299dd, EMACS_FILL_DASHES, 18},
    {{7, 26, 231, 3}, 0xff000000, EMACS_FILL_WAVE, 4},
    {{3, 31, 229, 6}, 0xff000000, EMACS_FILL_WAVE, 8}
  };
  uint32_t expected[height][width] = {0};
  for (int y = 0; y < 11; ++y)
    for (int x = 0; x < 3; ++x)
      expected[y][x] = solids[0].bgra;
  for (int x = width - 13; x < width; ++x)
    expected[height - 1][x] = solids[1].bgra;
  expected[4][8] = solids[2].bgra;
  for (int i = 3; i <= 4; ++i)
    {
      struct emacs_pixel_rect r = solids[i].rect;
      unsigned segment = i == 3 ? 2 : 9;
      for (unsigned y = r.y; y < r.y + r.height; ++y)
        for (unsigned x = r.x; x < r.x + r.width; ++x)
          expected[y][x] = x / segment % 2 ? 0xffe2d134 : solids[i].bgra;
    }
  for (int i = 5; i <= 6; ++i)
    {
      struct emacs_pixel_rect r = solids[i].rect;
      for (unsigned y = 0; y < r.height; ++y)
        for (unsigned x = 0; x < r.width; ++x)
          expected[r.y + y][r.x + x] = 0xff123400 + 16 * y + x % (r.height / 3 * 4);
    }
  struct emacs_regions regions = {.width = width, .height = height};
  /* Unmatched backgrounds also cost validation work.  Separate batches
     must not restart the frame budget.  The cursor fits on the next frame.  */
  struct emacs_scene_fill mismatch =
    {{0, 0, 256, 128}, 0xffffffff, EMACS_FILL_BACKGROUND};
  for (int i = 0; i < 8; ++i)
    [atlas drawFills:&mismatch count:1 pixels:(const unsigned char *)expected
               stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  struct emacs_fill_stats exhausted = [atlas drawFills:solids count:1
    pixels:(const unsigned char *)expected stride:sizeof expected[0]
    size:size regions:&regions encoder:encoder];
  CHECK (!exhausted.cursors && !regions.count);
  [atlas beginFrame];
  struct emacs_fill_stats stats = [atlas drawFills:solids count:7
    pixels:(const unsigned char *)expected stride:sizeof expected[0]
    size:size regions:&regions encoder:encoder];
  CHECK (stats.cursors == 1 && stats.decorations == 5 && !stats.backgrounds);
  CHECK (regions.count == 6 && !atlas.pages);

  /* Cropping in both axes retains the original horizontal period.
     In particular a three-row 2x wave must not turn into a 1x wave.  */
  struct emacs_scene_fill cropped[] = {
    {{5, 114, 201, 1}, 0xff123456, EMACS_FILL_DOTS, 4},
    {{7, 116, 201, 2}, 0xff778899, EMACS_FILL_DASHES, 24},
    {{9, 119, 203, 3}, 0xff000000, EMACS_FILL_WAVE, 8},
    {{3, 123, 207, 1}, 0xff000000, EMACS_FILL_WAVE, 4}
  };
  for (unsigned i = 0; i < 4; ++i)
    {
      struct emacs_pixel_rect r = cropped[i].rect;
      for (unsigned y = 0; y < r.height; ++y)
        for (unsigned x = 0; x < r.width; ++x)
          expected[r.y + y][r.x + x] = i < 2
            ? ((r.x + x) / (i ? 12 : 2) % 2 ? 0xffabcdef : cropped[i].bgra)
            : 0xff112200 + 16 * y + (x + 1) % (i == 2 ? 8 : 4);
    }
  stats = [atlas drawFills:cropped count:4 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  CHECK (stats.decorations == 4 && regions.count == 10);

  /* Repeated waves and dots should need only two styles.  */
  struct emacs_scene_fill full[23];
  for (unsigned i = 0; i < 10; ++i)
    {
      full[i] = (struct emacs_scene_fill){{0, 40 + 6*i, 16, 6}, 0xff000000, EMACS_FILL_WAVE, 8};
      for (unsigned y = 0; y < 6; ++y)
        for (unsigned x = 0; x < 16; ++x)
          expected[40 + 6*i + y][x] = 0xff000000 + 16 * y + x % 8;
    }
  for (unsigned i = 0; i < 12; ++i)
    {
      full[10 + i] = (struct emacs_scene_fill){{0, 100 + i, 2, 1}, 0xff123456, EMACS_FILL_DOTS, 2};
      expected[100 + i][0] = 0xff123456;
      expected[100 + i][1] = 0xffabcdef;
    }
  full[22] = (struct emacs_scene_fill){{0, 112, 1, 1}, 0xff778899, EMACS_FILL_CURSOR};
  expected[112][0] = full[22].bgra;
  stats = [atlas drawFills:full count:23 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  size_t repeated = stats.decorations, cursors = stats.cursors;
  size_t repeated_slots = stats.style_slots, repeated_batches = stats.batches;

  /* Distinct styles require several inline uploads in the same pass.
     The last tile also seeds a narrow crop in another draw call.  */
  struct emacs_scene_fill unique[24];
  for (unsigned i = 0; i < 24; ++i)
    {
      unsigned left = 24 + i % 12 * 18, top = 40 + i / 12 * 6;
      unique[i] = (struct emacs_scene_fill){{left, top, 16, 6}, 0xff000000, EMACS_FILL_WAVE, 8};
      for (unsigned y = 0; y < 6; ++y)
        for (unsigned x = 0; x < 16; ++x)
          expected[top + y][left + x] = 0xff010000 + i * 256 + 16 * y + x % 8;
    }
  stats = [atlas drawFills:unique count:24 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  size_t distinct = stats.decorations;
  size_t distinct_slots = stats.style_slots, distinct_batches = stats.batches;
  struct emacs_scene_fill narrow = {{31, 60, 13, 3}, 0xff000000, EMACS_FILL_WAVE, 8};
  for (unsigned y = 0; y < 3; ++y)
    for (unsigned x = 0; x < 13; ++x)
      expected[60 + y][31 + x] = 0xff010000 + 23 * 256 + 16 * (y + 2) + (x + 3) % 8;
  stats = [atlas drawFills:&narrow count:1 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  printf ("Wave coverage repeated=%zu distinct=%zu narrow=%zu regions=%zu\n",
          repeated, distinct, stats.decorations, regions.count);
  size_t short_count = stats.decorations;
  printf ("Wave uploads repeated=%zu/%zu distinct=%zu/%zu slots/batches\n",
          repeated_slots, repeated_batches, distinct_slots, distinct_batches);
  [atlas beginFrame];
  struct emacs_regions empty = {.width = width, .height = height};
  stats = [atlas drawFills:&narrow count:1 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&empty encoder:encoder];
  size_t stale = stats.decorations + empty.count;
  /* The third occurrence rebinds the second's immutable buffer.  A
     one-pixel change per period must miss.  Evict the original before
     committing to check the lifetime of the encoded resource.  */
  size_t reused = 0, uploaded = 0;
  for (unsigned i = 0; i < 12; ++i)
    {
      unsigned left = 24 + 18 * i;
      struct emacs_scene_fill line = {{left, 70, 16, 6}, 0xff000000, EMACS_FILL_WAVE, 8};
      for (unsigned y = 0; y < 6; ++y)
        for (unsigned x = 0; x < 16; ++x)
          expected[70 + y][left + x] = 0xff550000 + 16 * y + x % 8
            + (i >= 3 && y == 5 && x % 8 == 7 ? i * 256 : 0);
      stats = [atlas drawFills:&line count:1 pixels:(const unsigned char *)expected
                       stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
      reused += stats.style_reuses;
      uploaded += stats.style_slots;
    }
  size_t beforeMixed = regions.count;
  /* Gaps include both already drawn pixels and transparent holes.
     The first and last ink runs are cropped in backing coordinates.  */
  struct emacs_scene_fill mixed[] = {
    {{6, 127, 1, 2}, 0xff665544, EMACS_FILL_BACKGROUND},
    {{19, 127, 2, 1}, 0xff112233, EMACS_FILL_CURSOR},
    {{4, 127, 24, 2}, 0xff33aa66, EMACS_FILL_DASHES, 12},
    {{3, 131, 12, 1}, 0xff993355, EMACS_FILL_DOTS, 4},
    {{1, 133, 2, 1}, 0xff998877, EMACS_FILL_DASHES, 12}
  };
  expected[127][6] = expected[128][6] = mixed[0].bgra;
  expected[127][19] = expected[127][20] = mixed[1].bgra;
  for (unsigned i = 2; i < 5; ++i)
    {
      struct emacs_pixel_rect r = mixed[i].rect;
      for (unsigned y = r.y; y < r.y + r.height; ++y)
        for (unsigned x = r.x; x < r.x + r.width; ++x)
          if (x / (i == 3 ? 2 : 6) % 2 == 0)
            expected[y][x] = mixed[i].bgra;
    }
  stats = [atlas drawFills:mixed count:5 pixels:(const unsigned char *)expected
                   stride:sizeof expected[0] size:size regions:&regions encoder:encoder];
  printf ("Mixed gaps %zu decorations, %zu rectangles\n", stats.decorations, regions.count - beforeMixed);
  [encoder endEncoding];
  id<MTLBuffer> result = [device newBufferWithLength:sizeof expected
                                            options:MTLResourceStorageModeShared];
  id<MTLBlitCommandEncoder> copy = [command blitCommandEncoder];
  [copy copyFromTexture:target sourceSlice:0 sourceLevel:0
           sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:size
               toBuffer:result destinationOffset:0 destinationBytesPerRow:width * 4
  destinationBytesPerImage:sizeof expected];
  [copy endEncoding];
  [command commit];
  [command waitUntilCompleted];
  CHECK (command.status == MTLCommandBufferStatusCompleted);
  CHECK (stats.decorations == 3 && stats.cursors == 1 && stats.backgrounds == 1);
  CHECK (!stale && short_count == 1 && regions.count == 79);
  CHECK (reused == 1 && uploaded == 11 * 13);
  CHECK (repeated == 22 && cursors == 1 && repeated_slots == 14 && repeated_batches == 1);
  CHECK (distinct == 24 && distinct_slots == 312 && distinct_batches == 3);

  expected[4][8] = 0;
  CHECK (!memcmp (expected, result.contents, sizeof expected));
  command = [queue commandBuffer];
  encoder = [command renderCommandEncoderWithDescriptor:pass];
  CHECK (encoder);
  [encoder setScissorRect:clip];
  CGContextRef ctx = CGBitmapContextCreate (reference, width, height, 8, width,
                                            NULL, (CGBitmapInfo)kCGImageAlphaOnly);
  CHECK (ctx);
  CGContextSetAllowsFontSubpixelPositioning (ctx, true);
  CGContextSetShouldSubpixelPositionFonts (ctx, true);
  CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
  CGContextSetShouldSmoothFonts (ctx, false);
  CGContextClipToRect (ctx, CGRectMake (6, 0, width - 12, height));
  for (int row = 0; row < 3; row++)
    {
      CGFloat scale = row ? 2 : 1;
      CTFontRef font = CTFontCreateWithName (CFSTR ("Menlo"), row == 2 ? 15.5 : 12.5, NULL);
      if (!row)
        firstFont = CFRetain (font);
      UniChar c = 'g';
      CGGlyph glyph;
      CHECK (CTFontGetGlyphsForCharacters (font, &c, &glyph, 1));
      struct emacs_scene_glyph run[8];
      CGContextSaveGState (ctx);
      CGContextScaleCTM (ctx, scale, scale);
      for (int i = 0; i < 8; i++)
        {
          struct emacs_glyph_phase p = emacs_glyph_phase_for ((i % 4 - 2) * 62 / scale, scale);
          int x = 1 + i * 35 + p.pixel, baseline = 34 + row * 48;
          run[i] = (struct emacs_scene_glyph){glyph, p.phase, x, baseline};
          CGPoint pos = {(x + (double) p.phase / EMACS_GLYPH_PHASES) / scale, (height - baseline) / scale};
          CTFontDrawGlyphs (font, &glyph, &pos, 1, ctx);
        }
      CGContextRestoreGState (ctx);
      vector_float4 ink = {1, 0, 0, 1};
      CHECK ([atlas draw:run count:8 font:font scale:scale color:ink size:size encoder:encoder]);
      if (row == 2)
        {
          CHECK (atlas.hits == 12 && atlas.misses == 12 && atlas.pages == 3);
          /* Reuse the masks with a second color, then exhaust this page
             before submitting.  Earlier draws must retain the old bytes.  */
          vector_float4 blue = {0, 0, 1, 1};
          CHECK ([atlas draw:run count:8 font:font scale:scale color:blue size:size encoder:encoder]);
          CHECK (atlas.hits == 20);
          struct emacs_scene_glyph fill[256];
          for (int i = 0; i < 256; i++)
            {
              UniChar letter = '!' + i / 4;
              CGGlyph other;
              CHECK (CTFontGetGlyphsForCharacters (font, &letter, &other, 1));
              fill[i] = (struct emacs_scene_glyph){other, i % 4, -100, 0};
            }
          CHECK ([atlas draw:fill count:256 font:font scale:scale color:ink size:size encoder:encoder]);
          CHECK (atlas.pages == 4 && atlas.misses == 12 + 252 + 256);
          /* A fifth allocation must fall back, but returning to the
             original font and scale can still hit the first page.  */
          struct emacs_scene_glyph offscreen = {glyph, 0, -100, 0};
          CHECK (![atlas draw:&offscreen count:1 font:font scale:1
                        color:ink size:size encoder:encoder]);
          CHECK ([atlas draw:&offscreen count:1 font:firstFont scale:1
                       color:ink size:size encoder:encoder]);
          CHECK (atlas.pages == 4 && atlas.hits == 21);
        }
      run[0].phase = EMACS_GLYPH_PHASES;
      CHECK (![atlas draw:run count:1 font:font scale:scale color:ink size:size encoder:encoder]);
      CFRelease (font);
    }
  CGContextRelease (ctx);
  [encoder endEncoding];
  id<MTLBuffer> buffer = [device newBufferWithLength:sizeof pixels
                                            options:MTLResourceStorageModeShared];
  id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
  [blit copyFromTexture:target sourceSlice:0 sourceLevel:0
           sourceOrigin:MTLOriginMake (0, 0, 0) sourceSize:size
               toBuffer:buffer destinationOffset:0 destinationBytesPerRow:width * 4
  destinationBytesPerImage:sizeof pixels];
  [blit endEncoding];
  [command commit];
  /* Begin a second frame without waiting for the first.  Two new
     fonts fill the fourth slot and evict the oldest page.  The most
     recently used font from the first frame must still be cached.  */
  [atlas beginFrame];
  id<MTLCommandBuffer> next = [queue commandBuffer];
  pass.colorAttachments[0].loadAction = MTLLoadActionLoad;
  encoder = [next renderCommandEncoderWithDescriptor:pass];
  CHECK (encoder);
  for (int i = 0; i < 3; i++)
    {
      CTFontRef font = i == 2 ? firstFont
        : CTFontCreateWithName (CFSTR ("Menlo"), 16.5 + i, NULL);
      UniChar c = 'g';
      CGGlyph glyph;
      CHECK (CTFontGetGlyphsForCharacters (font, &c, &glyph, 1));
      struct emacs_scene_glyph run = {glyph, 0, -100, 0};
      vector_float4 ink = {1, 0, 0, 1};
      CHECK ([atlas draw:&run count:1 font:font scale:1
                   color:ink size:size encoder:encoder]);
      CFRelease (font);
    }
  CHECK (atlas.pages == 6 && atlas.misses == 522 && atlas.hits == 22);
  [encoder endEncoding];
  [next commit];
  [next waitUntilCompleted];
  CHECK (command.status == MTLCommandBufferStatusCompleted);
  CHECK (next.status == MTLCommandBufferStatusCompleted);
  memcpy (pixels, buffer.contents, sizeof pixels);
  int inked = 0;
  for (int y = 0; y < height; y++)
    for (int x = 0; x < width; x++)
      {
        unsigned char *p = pixels[y][x];
        unsigned char alpha = reference[y][x];
        int blue = y >= 96 ? alpha : 0;
        int red = (alpha * (255 - blue) + 127) / 255;
        if (p[0] != blue || p[1] || abs (p[2] - red) > (blue ? 1 : 0)
            || abs (p[3] - red - blue) > (blue ? 1 : 0))
          {
            fprintf (stderr, "%d,%d expected %d got %d %d %d %d\n",
                     x, y, alpha, p[0], p[1], p[2], p[3]);
            return 1;
          }
        inked += alpha != 0;
      }
  CHECK (inked > 500);
  /* Normalise the borrowed pixel for the two negative offsets.  A
     renderer that rounds all four phases to an integer must fail.  */
  for (int i = 1; i <= 4; i++)
    for (int j = i + 1; j <= 4; j++)
      {
        int a = 1 + 35 * i - (i % 4 < 2);
        int b = 1 + 35 * j - (j % 4 < 2);
        bool distinct = false;
        for (int y = 48; y < 96; y++)
          if (memcmp (&reference[y][a], &reference[y][b], 24))
            distinct = true;
        CHECK (distinct);
      }
  printf ("Metal glyph atlas: %d inked pixels, 22 hits, 522 misses, 6 pages\n", inked);
  return matched_runs (device, queue, pass, target);
}

/* Grow the private buffer with 1,024 distinct CJK glyphs, then draw
   again from cache. Verify that old and new masks survive the resize. */
static int
grid (EmacsGlyphAtlas *atlas, id<MTLCommandQueue> queue, CTFontRef han,
      CTFontRef large, struct emacs_scene_glyph retained, CGFloat scale)
{
  enum { cols = 32, n = cols * cols, cell = 40, w = cols * cell,
         h = w + height, bytes = 4 * w * h };
  UniChar letters[n];
  CGGlyph ids[n];
  struct emacs_scene_glyph glyphs[n];
  for (unsigned i = 0; i < n; ++i) letters[i] = 0x4e00+i;
  CHECK (CTFontGetGlyphsForCharacters (han, letters, ids, n));
  for (unsigned i = 0; i < n; ++i)
    glyphs[i] = (struct emacs_scene_glyph){ids[i], i%256, cell*(i%cols)+3, cell*(i/cols)+30};
  retained.baseline += w;
  id<MTLDevice> device = queue.device;
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
  desc.usage = MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> target = [device newTextureWithDescriptor:desc];
  id<MTLBuffer> result = [device newBufferWithLength:bytes options:MTLResourceStorageModeShared];
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = target;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  pass.colorAttachments[0].clearColor = MTLClearColorMake (0,0,0,0);
  MTLSize size = MTLSizeMake (w,h,1);
  NSData *first = nil;
  for (unsigned frame = 0; frame < 2; ++frame)
    {
      CFAbsoluteTime startTime = CFAbsoluteTimeGetCurrent ();
      [atlas beginFrame];
      id<MTLCommandBuffer> cmd = [queue commandBuffer];
      CHECK ([atlas stageGlyphs:glyphs count:n font:han scale:scale bold:NO italic:NO smooth:YES]);
      CHECK ([atlas stageGlyphs:&retained count:1 font:large scale:scale bold:NO italic:NO smooth:NO]);
      CHECK ([atlas encodeMasks:cmd]);
      CHECK (frame ? atlas.rasterizedMasks == 0 : atlas.rasterizedMasks >= n-1);
      CHECK (atlas.hintedMasks == atlas.rasterizedMasks);
      id<MTLRenderCommandEncoder> encoder = [cmd renderCommandEncoderWithDescriptor:pass];
      vector_float4 ink = {1, 0, 0, 1};
      CHECK ([atlas drawGlyphs:glyphs count:n font:han scale:scale bold:NO italic:NO smooth:YES
                          color:ink size:size encoder:encoder]);
      CHECK ([atlas drawGlyphs:&retained count:1 font:large scale:scale bold:NO italic:NO smooth:NO
                          color:ink size:size encoder:encoder]);
      [encoder endEncoding];
      [cmd commit];
      double cpu = 1000 * (CFAbsoluteTimeGetCurrent () - startTime);
      [cmd waitUntilCompleted];
      CHECK (cmd.status == MTLCommandBufferStatusCompleted);
      printf ("CJK 1024 glyphs, %.0fx, %u new masks, CPU %.3f ms, GPU %.3f ms\n",
              scale, (unsigned)atlas.rasterizedMasks, cpu, 1000 * (cmd.GPUEndTime - cmd.GPUStartTime));
      /* Readback is outside the timed command. */
      id<MTLCommandBuffer> read = [queue commandBuffer];
      id<MTLBlitCommandEncoder> copy = [read blitCommandEncoder];
      [copy copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake (0,0,0)
                 sourceSize:size toBuffer:result destinationOffset:0 destinationBytesPerRow:w*4
       destinationBytesPerImage:bytes];
      [copy endEncoding];
      [read commit];
      [read waitUntilCompleted];
      CHECK (read.status == MTLCommandBufferStatusCompleted);
      if (frame) CHECK (!memcmp (first.bytes, result.contents, bytes));
      else
        {
          first = [NSData dataWithBytes:result.contents length:bytes];
          const unsigned char *alpha = (const unsigned char *)first.bytes + 3;
          unsigned ink[n] = {0}, retainedInk = 0, diff = 0;
          for (unsigned y = 0; y < w; ++y)
            for (unsigned x = 0; x < w; ++x)
              ink[y/cell*cols+x/cell] += alpha[4*(w*y+x)];
          for (unsigned i = 0; i < n; ++i) CHECK (ink[i] > 1000);
          {
            /* Draw each glyph independently. Compare every cell after
               packing, wrapping and flushing multiple mask batches. */
            CGContextRef ctx = CGBitmapContextCreate (NULL, w, w, 8, w, NULL,
                                                      (CGBitmapInfo)kCGImageAlphaOnly);
            CHECK (ctx);
            CGContextClearRect (ctx, CGRectMake (0, 0, w, w));
            CGContextSetShouldSmoothFonts (ctx, true);
            CGContextSetAllowsFontSubpixelPositioning (ctx, true);
            CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
            CGContextScaleCTM (ctx, scale, scale);
            for (unsigned i = 0; i < n; ++i)
              {
                struct emacs_scene_glyph g = glyphs[i];
                CGPoint p = {(g.x + g.phase / (CGFloat)EMACS_GLYPH_PHASES) / scale,
                             (w - g.baseline) / scale};
                CTFontDrawGlyphs (han, &g.glyph, &p, 1, ctx);
              }
            const unsigned char *expected = CGBitmapContextGetData (ctx);
            unsigned error[n] = {0}, total = 0;
            for (unsigned y = 0; y < w; ++y)
              for (unsigned x = 0; x < w; ++x)
                error[y/cell*cols+x/cell] += abs (alpha[4*(w*y+x)] - expected[w*y+x]);
            for (unsigned i = 0; i < n; ++i)
              {
                total += error[i];
                CHECK (error[i] < ink[i] / 50);
              }
            printf ("CJK single-glyph reference, %.0fx, total alpha difference %u\n", scale, total);
            CGContextRelease (ctx);
          }
          for (unsigned y = 50; y < height; ++y)
            for (unsigned x = 0; x < width; ++x)
              {
                unsigned char a = alpha[4*(w*(y+w)+x)];
                retainedInk += a;
                diff += abs (a - reference[y][x]);
              }
          CHECK (retainedInk > 62500 * scale * scale && diff < retainedInk / 4);
        }
    }
  return 0;
}

/* Test the direct path without a CPU reference bitmap in the renderer.
   Compare GPU readback against independent Core Text coverage in this
   fixture, allowing different edge sampling and font hinting. */
static int
direct_masks (CGFloat scale)
{
  id<MTLDevice> device = MTLCreateSystemDefaultDevice ();
  EmacsGlyphAtlas *atlas = [[EmacsGlyphAtlas alloc] initForDirectRenderingWithDevice:device colorSpace:NULL];
  id<MTLCommandQueue> queue = [device newCommandQueue];
  MTLTextureDescriptor *desc = [MTLTextureDescriptor
    texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
    width:width height:height mipmapped:NO];
  desc.usage = MTLTextureUsageRenderTarget;
  desc.storageMode = MTLStorageModePrivate;
  id<MTLTexture> target = [device newTextureWithDescriptor:desc];
  id<MTLBuffer> result = [device newBufferWithLength:sizeof pixels options:MTLResourceStorageModeShared];
  CHECK (device && atlas && queue && target && result);
  MTLSize size = MTLSizeMake (width, height, 1);
  MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
  pass.colorAttachments[0].texture = target;
  pass.colorAttachments[0].loadAction = MTLLoadActionClear;
  pass.colorAttachments[0].storeAction = MTLStoreActionStore;
  pass.colorAttachments[0].clearColor = MTLClearColorMake (0, 0, 0, 0);

  CTFontRef latin = CTFontCreateWithName (CFSTR ("Menlo"), 17, NULL);
  CTFontRef han = CTFontCreateWithName (CFSTR ("PingFangSC-Regular"), 17, NULL);
  CTFontRef large = CTFontCreateWithName (CFSTR ("PingFangSC-Regular"), 42, NULL);
  CTFontRef emoji = CTFontCreateWithName (CFSTR ("Apple Color Emoji"), 17, NULL);
  UniChar chars[] = {'O', 'a', 'g', ' '}, cjk[] = {0x4e2d, 0x6587, 0x9f8d}, smile[] = {0xd83d,0xde00};
  CGGlyph ids[4], chinese[3], big, color[2];
  CHECK (CTFontGetGlyphsForCharacters (latin, chars, ids, 4));
  CHECK (CTFontGetGlyphsForCharacters (han, cjk, chinese, 3));
  CHECK (CTFontGetGlyphsForCharacters (large, cjk + 2, &big, 1));
  CHECK (CTFontGetGlyphsForCharacters (emoji, smile, color, 2));
  struct emacs_scene_glyph glyphs[] = {
    {ids[0], 0, 8, 38}, {ids[1], 96, 34, 38}, {ids[2], 192, 60, 38}, {ids[3], 0, 88, 38},
    {chinese[0], 0, 100, 38}, {chinese[1], 64, 142, 38}, {chinese[2], 128, 185, 38},
    {big, 0, 6, 118}, {color[0], 0, 100, 118}
  };
  CTFontRef fonts[] = {latin, han, large, emoji};
  unsigned start[] = {0,4,7,8,9};
  memset (reference, 0, sizeof reference);
  CGContextRef ctx = CGBitmapContextCreate (reference, width, height, 8, width, NULL,
                                            (CGBitmapInfo)kCGImageAlphaOnly);
  CHECK (ctx);
  CGContextSetShouldSmoothFonts (ctx, false);
  CGContextSetAllowsFontSubpixelPositioning (ctx, true);
  CGContextSetShouldSubpixelQuantizeFonts (ctx, false);
  CGContextScaleCTM (ctx, scale, scale);
  for (unsigned i = 0; i < 3; ++i)
    for (unsigned j = start[i]; j < start[i+1]; ++j)
      {
        struct emacs_scene_glyph g = glyphs[j];
        CGPoint p = {(g.x + g.phase / 256.) / scale, (height-g.baseline)/scale};
        CTFontDrawGlyphs (fonts[i], &g.glyph, &p, 1, ctx);
      }
  CGContextRelease (ctx);

  /* An encoded, abandoned frame must never be reused as a valid mask. */
  [atlas beginFrame];
  CHECK ([atlas stageGlyphs:glyphs count:4 font:latin scale:scale bold:NO italic:NO smooth:NO]);
  CHECK ([atlas encodeMasks:[queue commandBuffer]]);
  CHECK (atlas.rasterizedMasks == 3);
  CHECK (atlas.hintedMasks == 3);
  unsigned regular = 0;
  for (int frame = 0; frame < 4; ++frame)
    {
      [atlas beginFrame];
      BOOL bold = frame == 2, italic = frame == 3;
      id<MTLCommandBuffer> cmd = [queue commandBuffer];
      for (unsigned i = 0; i < 4; ++i)
        CHECK ([atlas stageGlyphs:glyphs + start[i] count:start[i+1]-start[i]
                             font:fonts[i] scale:scale bold:bold italic:italic smooth:NO]);
      CHECK ([atlas encodeMasks:cmd]);
      CHECK (atlas.rasterizedMasks == (frame == 0 || italic ? 7 : 0));
      CHECK (atlas.hintedMasks == (frame == 0 ? 7 : 0));
      id<MTLRenderCommandEncoder> encoder = [cmd renderCommandEncoderWithDescriptor:pass];
      vector_float4 ink = {1, 0, 0, 1};
      for (unsigned i = 0; i < 4; ++i)
        CHECK ([atlas drawGlyphs:glyphs + start[i] count:start[i+1]-start[i]
                           font:fonts[i] scale:scale bold:bold italic:italic smooth:NO color:ink size:size encoder:encoder]);
      CHECK (atlas.outlineGlyphs == 7 && atlas.bitmapGlyphs == 1 && atlas.colorGlyphs == 1);
      [encoder endEncoding];
      id<MTLBlitCommandEncoder> copy = [cmd blitCommandEncoder];
      [copy copyFromTexture:target sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake (0,0,0)
                 sourceSize:size toBuffer:result destinationOffset:0 destinationBytesPerRow:width*4
       destinationBytesPerImage:sizeof pixels];
      [copy endEncoding];
      [cmd commit];
      [cmd waitUntilCompleted];
      CHECK (cmd.status == MTLCommandBufferStatusCompleted);
      if (frame == 1) CHECK (!memcmp (pixels, result.contents, sizeof pixels));
      memcpy (pixels, result.contents, sizeof pixels);
      unsigned colored = 0, expected = 0, inked = 0, diff = 0, smallDiff = 0, smallInk = 0;
      for (int y = 0; y < height; ++y)
        for (int x = 0; x < width; ++x)
          {
            unsigned char *p = pixels[y][x];
            if (x >= 96 && y >= 52)
              colored += p[0] != p[2];
            else
              {
                CHECK (!p[0] && !p[1] && p[2] == p[3]);
                expected += reference[y][x];
                inked += p[3];
                diff += abs (p[3] - reference[y][x]);
                if (y < 52)
                  {
                    smallDiff += abs (p[3] - reference[y][x]);
                    smallInk += reference[y][x];
                  }
              }
          }
      printf ("Direct masks: %.0fx frame %d, ink %u, Core Text %u, difference %u, small %u/%u, emoji %u\n",
              scale, frame, inked, expected, diff, smallDiff, smallInk, colored);
      CHECK (colored > 125 * scale * scale && expected > 62500 * scale * scale);
      if (!bold && !italic)
        {
          regular = inked;
          CHECK (diff < expected / 4);
          /* Exercise the small text on its own. The 42pt sample
             contributes most of the reference ink in this fixture. */
          CHECK (smallInk && smallDiff < smallInk / 50);
        }
      if (bold) CHECK (inked > regular * 1.15);
      if (italic) CHECK (diff > expected / 3 && abs ((int)inked-(int)regular) < regular / 20);
    }
  CHECK (!grid (atlas, queue, han, large, glyphs[7], scale));
  CFRelease (latin);
  CFRelease (han);
  CFRelease (large);
  CFRelease (emoji);
  return 0;
}

int
main (void)
{
  @autoreleasepool
    {
      return exercise () || color_glyphs () || surface_regions () || direct_masks (1) || direct_masks (2);
    }
}
