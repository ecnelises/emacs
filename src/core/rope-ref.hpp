// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "snapshot.h"
#include <utility>

namespace emacs::text {

// An owning reference to a published root.  Builders transfer their
// initial reference.  Borrowers must retain before crossing threads.
class RopeRef
{
  const emacs_rope *root = nullptr;

public:
  RopeRef () noexcept = default;
  explicit RopeRef (emacs_rope *owned) noexcept : root (owned) {}
  static RopeRef retain (const emacs_rope *borrowed) noexcept
  {
    RopeRef result;
    result.root = emacs_rope_retain (borrowed);
    return result;
  }
  RopeRef (const RopeRef &other) noexcept : root (emacs_rope_retain (other.root)) {}
  RopeRef (RopeRef &&other) noexcept : root (std::exchange (other.root, nullptr)) {}
  ~RopeRef () { emacs_rope_release (root); }
  RopeRef &operator= (RopeRef other) noexcept
  {
    std::swap (root, other.root);
    return *this;
  }
  void reset () noexcept { emacs_rope_release (std::exchange (root, nullptr)); }
  const emacs_rope *get () const noexcept { return root; }
  explicit operator bool () const noexcept { return root != nullptr; }
  bool operator== (const RopeRef &) const = default;
};
}
