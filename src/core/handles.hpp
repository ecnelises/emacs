// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef EMACS_CORE_HANDLES_HPP
#define EMACS_CORE_HANDLES_HPP

#include <cstddef>
#include <exception>
#include <type_traits>

namespace emacs::gc
{
// One chain per execution context.  The VM must stop the owner before
// visiting its roots.  No process-global state or allocation is needed.
template<class Value> class Rooted;

template<class Value>
class HandleScope final
{
  static_assert (std::is_trivially_copyable_v<Value>);
  friend class Rooted<Value>;
  Rooted<Value> *head_ = nullptr;
  bool visiting_ = false;

public:
  HandleScope () = default;
  HandleScope (const HandleScope &) = delete;
  HandleScope &operator= (const HandleScope &) = delete;

  ~HandleScope ()
  {
    if (head_ || visiting_)
      std::terminate ();
  }

  // Same range convention as gc_slot_visitor.  Updating a slot changes
  // what all subsequent reads through its root see.
  template<class Visitor>
    requires std::is_nothrow_invocable_v<Visitor &, Value *, std::ptrdiff_t>
  void visit (Visitor &&visitor) noexcept
  {
    if (visiting_)
      std::terminate ();
    visiting_ = true;
    for (auto *root = head_; root; root = root->previous_)
      visitor (&root->value_, std::ptrdiff_t {1});
    visiting_ = false;
  }
};

// Automatic storage only, in reverse destruction order.  A copied Value
// is valid only until the next safepoint.  Pass Rooted by reference across
// operations that may collect and reload with get () afterwards.
template<class Value>
class Rooted final
{
  friend class HandleScope<Value>;
  HandleScope<Value> &scope_;
  Rooted *previous_;
  Value value_;

public:
  Rooted (HandleScope<Value> &scope, Value value) noexcept
    : scope_ (scope), previous_ (scope.head_), value_ (value)
  {
    if (scope_.visiting_)
      std::terminate ();
    scope_.head_ = this;
  }

  Rooted (const Rooted &) = delete;
  Rooted &operator= (const Rooted &) = delete;
  static void *operator new (std::size_t) = delete;
  static void *operator new[] (std::size_t) = delete;

  ~Rooted ()
  {
    if (scope_.visiting_ || scope_.head_ != this)
      std::terminate ();
    scope_.head_ = previous_;
  }

  [[nodiscard]] Value get () const noexcept { return value_; }
  void set (Value value) noexcept { value_ = value; }
};
}

#endif
