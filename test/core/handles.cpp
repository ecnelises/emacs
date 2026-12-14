// SPDX-License-Identifier: GPL-3.0-or-later
#include "handles.hpp"

#include <array>
#include <cstdlib>

using emacs::gc::HandleScope;
using emacs::gc::Rooted;

struct Cell
{
  int value;
  Cell *forwarding = nullptr;
};

using Scope = HandleScope<Cell *>;
using Root = Rooted<Cell *>;
static_assert (!std::is_copy_constructible_v<Root>);
static_assert (!std::is_move_constructible_v<Root>);
static_assert (!std::is_move_constructible_v<Scope>);

static void
check (bool ok)
{
  if (!ok)
    std::abort ();
}

// Copy reachable leaf cells, preserving aliases.  Poison the old payload
// so that a stale copy of a pointer cannot pass a value-only check.
struct Copy
{
  std::array<Cell, 4> to {};
  std::size_t used = 0;
  std::size_t visited = 0;

  void operator() (Cell **slots, std::ptrdiff_t n) noexcept
  {
    for (std::ptrdiff_t i = 0; i < n; ++i)
      {
        ++visited;
        Cell *old = slots[i];
        if (!old)
          continue;
        if (!old->forwarding)
          {
            check (used < to.size ());
            old->forwarding = &to[used++];
            old->forwarding->value = old->value;
            old->value = -1;
          }
        slots[i] = old->forwarding;
      }
  }
};

static void
nested_call (Scope &scope, Root &argument, Copy &copy)
{
  Cell local {42};
  Root alias (scope, argument.get ());
  Root temporary (scope, &local);
  Root empty (scope, nullptr);
  scope.visit (copy);
  check (copy.used == 2 && copy.visited == 4);
  check (alias.get () == argument.get () && alias.get ()->value == 7);
  check (temporary.get () != &local && temporary.get ()->value == 42);
  check (!empty.get ());
  argument.set (temporary.get ());
  throw 1;
}

int
main ()
{
  Scope scope, other;
  Cell first {7}, untouched {10};
  Copy copy, again;
  Root isolated (other, &untouched);
  {
    Root argument (scope, &first);
    try
      {
        nested_call (scope, argument, copy);
      }
    catch (int)
      {
        scope.visit (again);
      }
    check (again.visited == 1 && again.used == 1);
    check (argument.get () == &again.to[0] && argument.get ()->value == 42);
    check (first.value == -1 && isolated.get ()->value == 10);
  }
  scope.visit (again);
  check (again.visited == 1);
}
