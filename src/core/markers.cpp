// SPDX-License-Identifier: GPL-3.0-or-later
#include "markers.h"
#include <cassert>
#include <utility>

void
emacs_view_bind (emacs_view *view, emacs_marker *point,
                 emacs_marker *begin, emacs_marker *end)
{
  point->view = begin->view = end->view = view;
  point->anchor = EMACS_VIEW_POINT;
  begin->anchor = EMACS_VIEW_BEGIN;
  end->anchor = EMACS_VIEW_END;
  end->bias = EMACS_POSITION_AFTER;
}

static void
emacs_view_clip (emacs_view *view)
{
  if (view->point.charpos < view->begin.charpos)
    view->point = view->begin;
  else if (view->point.charpos > view->end.charpos)
    view->point = view->end;
}

bool
emacs_view_restrict (emacs_view *view, emacs_location begin, emacs_location end)
{
  // A transposition can reverse two saved restriction markers.
  if (begin.charpos > end.charpos)
    std::swap (begin, end);
  assert (begin.bytepos <= end.bytepos);
  bool changed = begin.charpos != view->begin.charpos || end.charpos != view->end.charpos;
  view->begin = begin;
  view->end = end;
  emacs_view_clip (view);
  return changed;
}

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
  if (node->anchor != EMACS_LOCAL)
    {
      auto saved = *emacs_marker_at (node);
      node->local = saved;
      node->anchor = EMACS_LOCAL;
    }
}

void
emacs_publish_positions (emacs_marker *head, emacs_view *writer,
                         buffer_splice edit, emacs_position_bias point_bias,
                         emacs_marker_policy policy)
{
  auto [from, from_byte, to, to_byte, chars, bytes] = edit;
  auto move = [&] (emacs_location &pos, emacs_position_bias bias) {
    pos.charpos = emacs_map_offset (pos.charpos, from, to, chars, bias);
    pos.bytepos = emacs_map_offset (pos.bytepos, from_byte, to_byte, bytes, bias);
  };
  if (writer)
    {
      // The splice is inside the restriction, even at an empty edge.
      move (writer->point, point_bias);
      writer->end.charpos += chars - (to - from);
      writer->end.bytepos += bytes - (to_byte - from_byte);
    }
  for (auto *m = head; m; m = m->next)
    {
      if (emacs_marker_active (m, writer))
        continue;
      auto &pos = *emacs_marker_at (m);
      if (pos.charpos < from && pos.bytepos < from_byte)
        continue;
      auto bias = m->bias;
      if (policy == EMACS_MARKER_INSERT_BEFORE)
        bias = EMACS_POSITION_AFTER;
      else if (policy == EMACS_MARKER_CONVERT && bias == EMACS_POSITION_AFTER)
        // Both endpoints stay on their original edges.  Only an
        // interior rear-advancing marker follows the converted text.
        bias = EMACS_POSITION_POINT;
      move (pos, bias);
    }
}

void
emacs_markers_transpose (emacs_marker *head, const emacs_view *active, emacs_transposition chars,
                         emacs_transposition bytes)
{
  for (auto *m = head; m; m = m->next)
    {
      if (emacs_marker_active (m, active))
        continue;
      auto *pos = emacs_marker_at (m);
      // A restriction containing the whole exchange keeps its bounds.
      if ((m->anchor == EMACS_VIEW_BEGIN || m->anchor == EMACS_VIEW_END)
          && size_t (m->view->begin.charpos) <= chars.a
          && size_t (m->view->end.charpos) >= chars.d)
        continue;
      pos->charpos = emacs_transpose_offset (pos->charpos, chars);
      pos->bytepos = emacs_transpose_offset (pos->bytepos, bytes);
    }
  // Finish after all three coordinates have moved, regardless of chain order.
  for (auto *m = head; m; m = m->next)
    if (m->anchor == EMACS_VIEW_POINT && m->view != active)
      emacs_view_restrict (m->view, m->view->begin, m->view->end);
}
