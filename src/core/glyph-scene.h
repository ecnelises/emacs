/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef EMACS_CORE_GLYPH_SCENE_H
#define EMACS_CORE_GLYPH_SCENE_H

#include <stdint.h>

/* Backing pixels from the top left.  Phase selects a quarter pixel.
   Commands refer to a frame-local resource table by integer index.  */
struct emacs_scene_glyph
{
  uint16_t glyph, phase;
  int32_t x, baseline;
};

struct emacs_glyph_command
{
  uint32_t font, first, count;
  double scale;
  uint64_t ink;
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

public:
  std::span<const emacs_glyph_command> commands () const noexcept { return commands_; }
  std::span<const emacs_scene_glyph> glyphs () const noexcept { return glyphs_; }
};

class glyph_recorder final
{
  std::unique_ptr<glyph_scene> frame_;
  size_t previous_runs_ = 0, previous_glyphs_ = 0;

public:
  size_t size () const noexcept { return frame_ ? frame_->commands_.size () : 0; }

  /* A rejected run leaves the visible prefix intact.  The renderer can
     still use reference pixels for that run.  */
  bool append (uint32_t font, double scale, uint64_t ink,
               std::span<const emacs_scene_glyph> input) noexcept
  {
    if (input.empty () || !(scale > 0) || !std::isfinite (scale)
        || input.size () > UINT32_MAX
        || (frame_ && input.size () > UINT32_MAX - frame_->glyphs_.size ()))
      return false;
    for (auto &g : input)
      if (g.phase > 3)
        return false;
    try
      {
        if (!frame_)
          {
            frame_ = std::make_unique<glyph_scene> ();
            frame_->commands_.reserve (previous_runs_);
            frame_->glyphs_.reserve (previous_glyphs_);
          }
        auto &commands = frame_->commands_;
        auto &glyphs = frame_->glyphs_;
        if (commands.size () == commands.capacity ())
          commands.reserve (commands.size () * 2 + 1);
        const auto first = static_cast<uint32_t> (glyphs.size ());
        glyphs.insert (glyphs.end (), input.begin (), input.end ());
        commands.push_back ({font, first, static_cast<uint32_t> (input.size ()), scale, ink});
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
      }
    return std::move (frame_);
  }

  void clear () noexcept
  {
    if (frame_)
      {
        frame_->commands_.clear ();
        frame_->glyphs_.clear ();
      }
  }
};
}
#endif
#endif
