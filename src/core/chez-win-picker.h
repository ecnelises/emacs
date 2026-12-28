// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#include "chez-win.h"
#include "chez-desktop.h"
#include "chez-win-gui-resource.h"
#include <commctrl.h>

namespace rev::win {
// The Scheme matcher owns ordering and target identity. The virtual list
// can ask for text between calls, so never retain a pointer into its heap.
struct Picker
{
  HWND hwnd = nullptr, list = nullptr;
  std::optional<desktop::PickerAction> action;
  std::string labels;
  std::vector<size_t> offsets;

  bool rows (std::string_view data, size_t count, size_t total)
  {
    if (count > INT_MAX || count > data.size ()) return false;
    labels.assign (data);
    offsets.clear ();
    offsets.reserve (count);
    for (size_t pos = 0; pos < labels.size (); )
      {
        offsets.push_back (pos);
        auto end = labels.find ('\0', pos);
        if (end == labels.npos) return false;
        pos = end + 1;
      }
    if (offsets.size () != count) return false;
    auto caption = std::to_wstring (std::min (count, total));
    if (total > count) caption += L" of " + std::to_wstring (total);
    caption += total == 1 ? L" match" : L" matches";
    SetDlgItemTextW (hwnd, ID_GUI_COUNT, caption.c_str ());
    ListView_SetItemCountEx (list, int (count), LVSICF_NOSCROLL);
    fit_column ();
    // A new query can change every label without changing the count.
    InvalidateRect (list, nullptr, FALSE);
    return true;
  }

  void supply (LVITEMW &item) const
  {
    if (!(item.mask & LVIF_TEXT) || !item.pszText || item.cchTextMax < 1) return;
    item.pszText[0] = 0;
    if (size_t (item.iItem) >= offsets.size ()) return;
    auto text = wide (labels.c_str () + offsets[item.iItem]);
    auto n = std::min (text.size (), size_t (item.cchTextMax - 1));
    if (n && IS_HIGH_SURROGATE (text[n - 1])) --n;
    std::copy_n (text.data (), n, item.pszText);
    item.pszText[n] = 0;
  }

  int selection () const { return ListView_GetNextItem (list, -1, LVNI_SELECTED); }

  void select (int row) const
  {
    if (offsets.empty ()) return;
    row = std::clamp (row, 0, int (offsets.size ()) - 1);
    constexpr UINT state = LVIS_FOCUSED | LVIS_SELECTED;
    ListView_SetItemState (list, row, state, state);
    ListView_EnsureVisible (list, row, FALSE);
  }

  void fit_column () const
  {
    RECT rect;
    GetClientRect (list, &rect);
    if (ListView_GetColumnWidth (list, 0) != rect.right)
      ListView_SetColumnWidth (list, 0, rect.right);
  }

  void layout () const
  {
    RECT rect;
    GetClientRect (hwnd, &rect);
    // Margins and control heights use dialog units, including at high DPI.
    auto place = [&] (int id, int x, int y, int right, int bottom) {
      RECT r {x, y, right, bottom};
      MapDialogRect (hwnd, &r);
      if (x < 0) r.left += rect.right;
      if (y < 0) r.top += rect.bottom;
      r.right += rect.right;
      r.bottom += bottom < 0 ? rect.bottom : 0;
      MoveWindow (GetDlgItem (hwnd, id), r.left, r.top, r.right - r.left, r.bottom - r.top, TRUE);
    };
    place (ID_GUI_INPUT, 9, 8, -9, 22);
    place (ID_GUI_RESULTS, 9, 28, -9, -31);
    place (ID_GUI_COUNT, 9, -21, -127, -9);
    place (IDOK, -118, -23, -66, -9);
    place (IDCANCEL, -61, -23, -9, -9);
    fit_column ();
  }

  bool shortcut (const MSG &msg)
  {
    using namespace desktop;
    if (msg.message == WM_SYSKEYDOWN && (msg.wParam == 'P' || msg.wParam == 'N'))
      action = msg.wParam == 'P' ? previous_pick : next_pick;
    else if (msg.message != WM_KEYDOWN) return false;
    else if (msg.wParam == VK_TAB && GetKeyState (VK_SHIFT) >= 0) action = complete_pick;
    else if ((msg.wParam == VK_RETURN || (msg.wParam == 'J' && GetKeyState (VK_SHIFT) >= 0))
             && GetKeyState (VK_CONTROL) < 0) action = literal_pick;
    else if (msg.wParam == 'G' && GetKeyState (VK_CONTROL) < 0) action = cancel_pick;
    else if (msg.wParam == VK_UP || msg.wParam == VK_DOWN
             || msg.wParam == VK_PRIOR || msg.wParam == VK_NEXT
             || ((msg.wParam == 'P' || msg.wParam == 'N') && GetKeyState (VK_CONTROL) < 0))
      {
        int step = msg.wParam == VK_PRIOR || msg.wParam == VK_NEXT
          ? std::max (1, int (ListView_GetCountPerPage (list)) - 1) : 1;
        if (msg.wParam == VK_UP || msg.wParam == VK_PRIOR || msg.wParam == 'P') step = -step;
        select (selection () + step);
      }
    else return false;
    return true;
  }
};
}
