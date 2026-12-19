/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_GLYPH_SCENE_H
#define EMACS_CORE_GLYPH_SCENE_H

#include <stdint.h>
#include "regions.h"
#include "scene.h"

/* Opaque target-space BGRA in top-down backing pixels.  A fill is
   eligible for independent replay only if final pixels still match.  */
enum emacs_fill_kind
{
  EMACS_FILL_BACKGROUND, EMACS_FILL_DECORATION, EMACS_FILL_CURSOR,
  /* Alternating ink and background anchored at backing pixel x = 0.  */
  EMACS_FILL_DOTS, EMACS_FILL_DASHES, EMACS_FILL_WAVE
};

struct emacs_scene_fill
{
  struct emacs_pixel_rect rect;
  uint32_t bgra;
  enum emacs_fill_kind kind;
  /* Complete horizontal repeat in backing pixels, independent of the
     visible height.  Zero for solid fills.  */
  uint32_t period;
};

/* A crop can shrink the visible height, never the repeat.  */
static inline bool
emacs_fill_period_valid (struct emacs_scene_fill fill)
{
  switch (fill.kind)
    {
    case EMACS_FILL_DOTS:
      return fill.period % 2 == 0 && fill.period / 2 >= fill.rect.height;
    case EMACS_FILL_DASHES:
      return fill.period % 6 == 0 && fill.period / 6 >= fill.rect.height;
    case EMACS_FILL_WAVE:
      return (fill.period == 4 || fill.period == 8)
        && fill.rect.height <= fill.period / 4 * 3;
    default:
      return !fill.period;
    }
}

/* Backing pixels from the top left.  Phase is in 1/256 pixel units.
   Commands refer to a frame-local resource table by integer index.  */
struct emacs_scene_glyph
{
  uint16_t glyph, phase;
  int32_t x, baseline;
};

struct emacs_glyph_command
{
  uint32_t font, first, count;
  /* Replay fills up to this exclusive index before the run.  Remaining
     fills follow the last run, including in a frame with no glyphs.  */
  uint32_t fills_before;
  double scale;
  uint64_t ink;
  struct emacs_pixel_rect backdrop;
};

#ifdef __cplusplus
#include <cmath>
#include <memory>
#include <span>
#include <vector>

namespace emacs {
static_assert (sizeof (emacs_scene_glyph) == 12);

class glyph_scene final
{
  friend class glyph_recorder;
  std::vector<emacs_glyph_command> commands_;
  std::vector<emacs_scene_glyph> glyphs_;
  std::vector<emacs_scene_fill> fills_;

public:
  std::span<const emacs_scene_fill> fills () const noexcept { return fills_; }
  std::span<const emacs_glyph_command> commands () const noexcept { return commands_; }
  std::span<const emacs_scene_glyph> glyphs () const noexcept { return glyphs_; }
};

class glyph_recorder final
{
  std::unique_ptr<glyph_scene> frame_;
  size_t previous_runs_ = 0, previous_glyphs_ = 0, previous_fills_ = 0;

public:
  size_t size () const noexcept { return frame_ ? frame_->commands_.size () : 0; }

  size_t fill_count () const noexcept { return frame_ ? frame_->fills_.size () : 0; }

  bool fill (emacs_scene_fill command) noexcept
  {
    auto r = command.rect;
    if (!r.width || !r.height || r.width > UINT16_MAX || r.height > UINT16_MAX
        || r.x > INT32_MAX - r.width || r.y > INT32_MAX - r.height
        || (command.bgra >> 24) != 255 || !emacs_fill_period_valid (command)
        || fill_count () >= EMACS_MAX_REGIONS)
      return false;
    try
      {
        prepare ();
        frame_->fills_.push_back (command);
        return true;
      }
    catch (...)
      {
        return false;
      }
  }

  /* A rejected run leaves the visible prefix intact.  The renderer can
     still use reference pixels for that run.  */
  bool append (uint32_t font, double scale, uint64_t ink,
               std::span<const emacs_scene_glyph> input,
               emacs_pixel_rect backdrop = {}) noexcept
  {
    if (input.empty () || !(scale > 0) || !std::isfinite (scale)
        || input.size () > UINT32_MAX
        || (frame_ && input.size () > UINT32_MAX - frame_->glyphs_.size ()))
      return false;
    for (auto &g : input)
      if (g.phase >= EMACS_GLYPH_PHASES)
        return false;
    try
      {
        prepare ();
        auto &commands = frame_->commands_;
        auto &glyphs = frame_->glyphs_;
        if (commands.size () == commands.capacity ())
          commands.reserve (commands.size () * 2 + 1);
        const auto first = static_cast<uint32_t> (glyphs.size ());
        glyphs.insert (glyphs.end (), input.begin (), input.end ());
        commands.push_back ({font, first, static_cast<uint32_t> (input.size ()),
                             static_cast<uint32_t> (fill_count ()), scale, ink, backdrop});
        return true;
      }
    catch (...)
      {
        return false;
      }
  }

  std::unique_ptr<const glyph_scene> freeze () noexcept
  {
    if (frame_)
      {
        previous_runs_ = frame_->commands_.size ();
        previous_glyphs_ = frame_->glyphs_.size ();
        previous_fills_ = fill_count ();
      }
    return std::move (frame_);
  }

  void clear () noexcept
  {
    if (frame_)
      {
        frame_->fills_.clear ();
        frame_->commands_.clear ();
        frame_->glyphs_.clear ();
      }
  }

private:
  void prepare ()
  {
    if (!frame_)
      {
        frame_ = std::make_unique<glyph_scene> ();
        frame_->commands_.reserve (previous_runs_);
        frame_->glyphs_.reserve (previous_glyphs_);
        frame_->fills_.reserve (previous_fills_);
      }
  }
};
}
#endif
#endif
