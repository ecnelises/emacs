// SPDX-License-Identifier: GPL-3.0-or-later
#include "markers.h"
#include <cassert>

void
emacs_marker_link (emacs_marker **head, emacs_marker *node)
{
  node->prev = nullptr;
  node->next = *head;
  if (*head)
    (*head)->prev = node;
  *head = node;
}

void
emacs_marker_unlink (emacs_marker **head, emacs_marker *node)
{
  auto &link = node->prev ? node->prev->next : *head;
  assert (link == node);
  link = node->next;
  if (node->next)
    node->next->prev = node->prev;
  node->prev = node->next = nullptr;
  node->need_adjustment = false;
}

void
emacs_markers_replace (emacs_marker *head, ptrdiff_t from, ptrdiff_t from_byte,
                       ptrdiff_t to, ptrdiff_t to_byte,
                       ptrdiff_t chars, ptrdiff_t bytes, bool before_markers)
{
  for (auto *m = head; m; m = m->next)
    {
      if (m->charpos < from && m->bytepos < from_byte)
        continue;
      auto bias = before_markers ? EMACS_POSITION_AFTER : m->bias;
      m->charpos = emacs_map_offset (m->charpos, from, to, chars, bias);
      m->bytepos = emacs_map_offset (m->bytepos, from_byte, to_byte, bytes, bias);
    }
}

void
emacs_markers_transpose (emacs_marker *head, emacs_transposition chars,
                         emacs_transposition bytes)
{
  for (auto *m = head; m; m = m->next)
    {
      m->charpos = emacs_transpose_offset (m->charpos, chars);
      m->bytepos = emacs_transpose_offset (m->bytepos, bytes);
    }
}

bool
emacs_markers_prepare_conversion (emacs_marker *head, ptrdiff_t from, ptrdiff_t to)
{
  bool pending = false;
  for (auto *m = head; m; m = m->next)
    {
      m->need_adjustment = m->charpos == (m->bias ? from : to);
      pending |= m->need_adjustment;
    }
  return pending;
}

void
emacs_markers_finish_conversion (emacs_marker *head, ptrdiff_t from,
                                 ptrdiff_t from_byte, ptrdiff_t chars, ptrdiff_t bytes)
{
  for (auto *m = head; m; m = m->next)
    if (m->need_adjustment)
      {
        m->need_adjustment = false;
        m->charpos = m->bias ? from : from + chars;
        m->bytepos = m->bias ? from_byte : from_byte + bytes;
      }
}
