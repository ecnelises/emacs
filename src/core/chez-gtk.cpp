// SPDX-License-Identifier: GPL-3.0-or-later
// GTK owns events and preedit. The editor thread drives the main
// context and supplies labels synchronously while a picker is live.
#include "chez-gtk-draw.h"
#include <algorithm>
#include <cmath>

namespace {
using namespace rev::desktop;

struct Window : Input
{
  GtkWidget *window = gtk_window_new (GTK_WINDOW_TOPLEVEL);
  GtkWidget *area = gtk_drawing_area_new ();
  GtkWidget *buffers = gtk_menu_new ();
  GtkIMContext *ime = gtk_im_multicontext_new ();
  GtkAdjustment *scrollbar = gtk_adjustment_new (0, 0, 1, 1, 1, 1);
  Panes<rev::gtk::Surface> panes;
  std::string caption;
  bool adjusting = false, dragging = false, preediting = false;
  bool preedit_key = false;
  int pointer_kind = -1;
  size_t top = 0;
  guint timer = 0, interval = 0;

  ~Window ()
  {
    if (timer) g_source_remove (timer);
    gtk_widget_destroy (window);
    g_object_unref (ime);
  }

  void place_ime ()
  {
    if (!panes.focused) return;
    if (auto rect = panes.focused->cursor_rect ())
      gtk_im_context_set_cursor_location (ime, &*rect);
  }

  void pointer (int kind)
  {
    if (kind == pointer_kind) return;
    pointer_kind = kind;
    constexpr const char *names[] = {"text", "default", "pointer", "ew-resize", "ns-resize"};
    auto *name = names[kind];
    auto *cursor = gdk_cursor_new_from_name (gtk_widget_get_display (area), name);
    gdk_window_set_cursor (gtk_widget_get_window (area), cursor);
    if (cursor) g_object_unref (cursor);
  }

  void resize ()
  {
    if (events.empty () || events.back ().kind != refresh) events.push_back ({refresh});
  }
};

std::unique_ptr<Window> editor;

const char *
special_key (guint code)
{
  switch (code)
    {
    case GDK_KEY_Left: case GDK_KEY_KP_Left: return "left";
    case GDK_KEY_Right: case GDK_KEY_KP_Right: return "right";
    case GDK_KEY_Up: case GDK_KEY_KP_Up: return "up";
    case GDK_KEY_Down: case GDK_KEY_KP_Down: return "down";
    case GDK_KEY_Page_Up: case GDK_KEY_KP_Page_Up: return "page-up";
    case GDK_KEY_Page_Down: case GDK_KEY_KP_Page_Down: return "page-down";
    case GDK_KEY_Home: case GDK_KEY_KP_Home: return "home";
    case GDK_KEY_End: case GDK_KEY_KP_End: return "end";
    case GDK_KEY_BackSpace: return "backspace";
    case GDK_KEY_Delete: case GDK_KEY_KP_Delete: return "delete";
    case GDK_KEY_Return: case GDK_KEY_KP_Enter: return "return";
    case GDK_KEY_Tab: case GDK_KEY_ISO_Left_Tab: return "tab";
    case GDK_KEY_Escape: return "escape";
    default: return nullptr;
    }
}

gboolean
meta_key (GtkWidget *window, GdkEventKey *event, Window *w)
{
  // Resolve editor keys before GtkWindow tries menu mnemonics. Leave
  // the usual F10 and Alt+F4 to the desktop outside editor bindings.
  if ((event->state & GDK_MOD5_MASK)
      || w->preediting || gtk_window_get_focus (GTK_WINDOW (window)) != w->area)
    return false;
  bool ctrl = event->state & GDK_CONTROL_MASK, shift = event->state & GDK_SHIFT_MASK;
  auto code = event->keyval;
  if (!(event->state & GDK_MOD1_MASK))
    return code >= GDK_KEY_F1 && code <= GDK_KEY_F12
      && w->function_key (code - GDK_KEY_F1 + 1, ctrl, shift);
  if (code == GDK_KEY_Return || code == GDK_KEY_KP_Enter) w->meta ("RET", ctrl, shift);
  else if (code == GDK_KEY_BackSpace) w->meta ("DEL", ctrl, false);
  else if (ctrl && code == GDK_KEY_space) w->meta ("SPC", true, false);
  else if (code >= GDK_KEY_Left && code <= GDK_KEY_Down) w->meta (special_key (code), ctrl, shift);
  else return w->meta_character (gdk_keyval_to_unicode (code), ctrl, shift);
  return true;
}

gboolean
keyboard (GtkWidget *, GdkEventKey *event, Window *w)
{
  if (event->type == GDK_KEY_RELEASE || w->preediting)
    {
      // GtkIMContextSimple can end preedit before emitting the commit
      // for this very key. Keep the result out of ordinary key bindings.
      bool prior = std::exchange (w->preedit_key, w->preediting);
      auto handled = gtk_im_context_filter_keypress (w->ime, event);
      w->preedit_key = prior;
      return handled;
    }
  guint code = event->keyval;
  bool ctrl = event->state & GDK_CONTROL_MASK, shift = event->state & GDK_SHIFT_MASK;
  bool alt = event->state & GDK_MOD1_MASK;
  auto letter = gdk_keyval_to_lower (code);
  // Let the input method start a Unicode sequence before interpreting
  // Ctrl+Shift+U as an editor binding.
  if (ctrl && shift && !alt && letter == GDK_KEY_u && gtk_im_context_filter_keypress (w->ime, event))
    return true;
  if (ctrl && !alt)
    switch (code)
      {
      case GDK_KEY_equal: case GDK_KEY_plus: case GDK_KEY_KP_Add: w->action ("s-="); return true;
      case GDK_KEY_minus: case GDK_KEY_KP_Subtract: w->action ("s--"); return true;
      case GDK_KEY_0: case GDK_KEY_KP_0: w->action ("s-0"); return true;
      }
  if (alt && !ctrl && code == GDK_KEY_F4) w->events.push_back ({quit});
  else if (alt) return gtk_im_context_filter_keypress (w->ime, event);
  else if (code == GDK_KEY_Insert && (ctrl || shift)) w->action (ctrl ? "copy" : "paste");
  else if (code == GDK_KEY_Delete && shift) w->action ("cut");
  else if (code == GDK_KEY_space && ctrl) w->action ("mark");
  else if (ctrl && !(event->state & GDK_MOD5_MASK)
           && w->control_punctuation (gdk_keyval_to_unicode (code))) return true;
  else if (auto special = special_key (code)) w->action (special, int (shift) | (int (ctrl) << 1));
  else if (ctrl && !alt && letter >= GDK_KEY_a && letter <= GDK_KEY_z)
    {
      char chord[] = {'C', '-', char (shift ? gdk_keyval_to_upper (letter) : letter), 0};
      w->action (chord);
    }
  else return gtk_im_context_filter_keypress (w->ime, event);
  return true;
}

gboolean
button (GtkWidget *area, GdkEventButton *event, Window *w)
{
  if (event->button != GDK_BUTTON_PRIMARY) return false;
  w->dragging = event->type != GDK_BUTTON_RELEASE;
  if (!w->dragging)
    {
      w->panes.resize_drag (event->x, event->y, *w);
      w->panes.divider = {};
      return true;
    }
  gtk_widget_grab_focus (area);
  gtk_im_context_reset (w->ime);
  if (event->type == GDK_BUTTON_PRESS
      && (w->panes.tabs.click (int (event->x), int (event->y), gtk_widget_get_allocated_width (area), *w)
          || w->panes.welcome.click (event->x, event->y, *w)))
    {
      w->dragging = false;
      return true;
    }
  if (w->panes.start_drag (event->x, event->y, *w)) return true;
  w->panes.mouse (event->x, event->y,
                  event->type == GDK_2BUTTON_PRESS ? 2 : int (event->state & GDK_SHIFT_MASK), false, *w);
  return true;
}

gboolean
wheel (GtkWidget *, GdkEventScroll *event, Window *w)
{
  double delta = 0, horizontal = 0;
  if (event->direction == GDK_SCROLL_SMOOTH)
    {
      delta = event->delta_y;
      horizontal = event->delta_x;
    }
  else if (event->direction == GDK_SCROLL_UP) delta = -1;
  else if (event->direction == GDK_SCROLL_DOWN) delta = 1;
  else if (event->direction == GDK_SCROLL_LEFT) horizontal = -1;
  else if (event->direction == GDK_SCROLL_RIGHT) horizontal = 1;
  if (event->state & GDK_CONTROL_MASK)
    {
      w->zoom_by (-delta);
      return true;
    }
  auto *surface = w->panes.at (event->x, event->y);
  if (!surface) surface = w->panes.focused;
  if (!surface) return true;
  if (event->state & GDK_SHIFT_MASK) horizontal += std::exchange (delta, 0.);
  if (horizontal)
    {
      surface->pan (horizontal);
      w->place_ime ();
    }
  auto lines = surface->wheel.take (delta * 3);
  if (lines) w->events.push_back ({scroll, {}, lines, surface->box.id});
  return true;
}

void
drop_files (GtkWidget *, GdkDragContext *context, gint, gint, GtkSelectionData *data,
            guint, guint time, Window *w)
{
  auto **uris = gtk_selection_data_get_uris (data);
  bool accepted = false;
  for (auto **p = uris; p && *p; ++p)
    {
      char *host = nullptr;
      char *file = g_filename_from_uri (*p, &host, nullptr);
      if (file && (!host || !*host || !g_ascii_strcasecmp (host, "localhost"))
          && g_utf8_validate (file, -1, nullptr))
        {
          w->events.push_back ({open_path, file});
          accepted = true;
        }
      g_free (host);
      g_free (file);
    }
  g_strfreev (uris);
  gtk_drag_finish (context, accepted, false, time);
}

GtkWidget *
submenu (GtkWidget *bar, const char *label, GtkWidget *menu = gtk_menu_new ())
{
  auto *item = gtk_menu_item_new_with_mnemonic (label);
  gtk_menu_item_set_submenu (GTK_MENU_ITEM (item), menu);
  gtk_menu_shell_append (GTK_MENU_SHELL (bar), item);
  return menu;
}

void
add_item (GtkWidget *menu, const char *label, const char *action, const char *shortcut = nullptr)
{
  auto *item = gtk_menu_item_new_with_mnemonic (label);
  if (shortcut)
    {
      guint code;
      GdkModifierType mods;
      gtk_accelerator_parse (shortcut, &code, &mods);
      gtk_accel_label_set_accel (GTK_ACCEL_LABEL (gtk_bin_get_child (GTK_BIN (item))), code, mods);
    }
  g_signal_connect (item, "activate", G_CALLBACK (+[] (GtkMenuItem *, const char *name) {
    if (name) editor->action (name);
    else editor->events.push_back ({quit});
  }), const_cast<char *> (action));
  gtk_menu_shell_append (GTK_MENU_SHELL (menu), item);
}

GtkWidget *
menus (Window *w)
{
  auto *bar = gtk_menu_bar_new ();
  auto *file = submenu (bar, "_File");
  add_item (file, "_New buffer", "new", "<Control><Shift>n");
  add_item (file, "_Open…", "open", "<Control>o");
  add_item (file, "_Save", "save", "<Control>s");
  add_item (file, "Save _As…", "save-as", "<Control><Shift>s");
  add_item (file, "_Close buffer", "close-buffer", "<Control>w");
  gtk_menu_shell_append (GTK_MENU_SHELL (file), gtk_separator_menu_item_new ());
  add_item (file, "E_xit", nullptr, "<Alt>F4");
  auto *edit = submenu (bar, "_Edit");
  add_item (edit, "_Undo", "undo", "<Control>z");
  add_item (edit, "_Redo", "redo", "<Control><Shift>z");
  gtk_menu_shell_append (GTK_MENU_SHELL (edit), gtk_separator_menu_item_new ());
  add_item (edit, "Cu_t", "cut", "<Shift>Delete");
  add_item (edit, "_Copy", "copy", "<Control>Insert");
  add_item (edit, "_Paste", "paste", "<Control>v");
  add_item (edit, "Select _All", "select-all", "<Control><Shift>a");
  gtk_menu_shell_append (GTK_MENU_SHELL (edit), gtk_separator_menu_item_new ());
  add_item (edit, "_Kill region", "kill-region", "<Control>w");
  add_item (edit, "Save to kill ring", "kill-ring-save", "<Alt>w");
  add_item (edit, "_Yank", "yank", "<Control>y");
  add_item (edit, "Browse kill ring…", "kill-ring", "<Alt>y");
  gtk_menu_shell_append (GTK_MENU_SHELL (edit), gtk_separator_menu_item_new ());
  add_item (edit, "_Find…", "find", "<Control><Shift>f");
  add_item (edit, "Co_mmands…", "commands", "<Alt>x");
  submenu (bar, "_Buffers", w->buffers);
  auto *view = submenu (bar, "_View");
  add_item (view, "_Workbench", "workbench");
  add_item (view, "Project _terminal", "terminal");
  add_item (view, "Scheme RE_PL", "repl");
  gtk_menu_shell_append (GTK_MENU_SHELL (view), gtk_separator_menu_item_new ());
  add_item (view, "Split _below", "C-x 2");
  add_item (view, "Split ri_ght", "C-x 3");
  add_item (view, "_Next pane", "C-x o");
  add_item (view, "_Close pane", "C-x 0");
  add_item (view, "_Keep only this pane", "C-x 1");
  add_item (view, "Ba_lance panes", "C-c w b");
  gtk_menu_shell_append (GTK_MENU_SHELL (view), gtk_separator_menu_item_new ());
  add_item (view, "Zoom _in", "s-=", "<Control>plus");
  add_item (view, "Zoom _out", "s--", "<Control>minus");
  add_item (view, "_Reset zoom", "s-0", "<Control>0");
  gtk_menu_shell_append (GTK_MENU_SHELL (view), gtk_separator_menu_item_new ());
  add_item (view, "Toggle light or _dark", "s-L");
  return bar;
}

void
connect_input (Window *w)
{
  auto *area = w->area;
  gtk_widget_set_can_focus (area, true);
  g_signal_connect (w->window, "key-press-event", G_CALLBACK (meta_key), w);
  gtk_widget_add_events (area, GDK_BUTTON_PRESS_MASK | GDK_BUTTON_RELEASE_MASK | GDK_POINTER_MOTION_MASK
                         | GDK_LEAVE_NOTIFY_MASK
                         | GDK_SCROLL_MASK | GDK_SMOOTH_SCROLL_MASK | GDK_FOCUS_CHANGE_MASK);
  g_signal_connect (area, "key-press-event", G_CALLBACK (keyboard), w);
  g_signal_connect (area, "key-release-event", G_CALLBACK (keyboard), w);
  g_signal_connect (area, "button-press-event", G_CALLBACK (button), w);
  g_signal_connect (area, "button-release-event", G_CALLBACK (button), w);
  g_signal_connect (area, "motion-notify-event", G_CALLBACK (+[] (GtkWidget *, GdkEventMotion *e, Window *w) -> gboolean {
    auto &start = w->panes.welcome;
    int hover = w->preediting ? -1 : start.hit (e->x, e->y);
    if (std::exchange (start.hover, hover) != hover) gtk_widget_queue_draw (w->area);
    auto divider = w->dragging ? w->panes.divider : w->panes.divider_at (e->x, e->y);
    w->pointer (divider.id ? (divider.vertical ? 3 : 4) : hover >= 0 ? 2 : e->y < header_height ? 1 : 0);
    if (w->dragging && (e->state & GDK_BUTTON1_MASK))
      w->panes.mouse (e->x, e->y, 1, true, *w);
    return true;
  }), w);
  g_signal_connect (area, "leave-notify-event", G_CALLBACK (+[] (GtkWidget *, GdkEventCrossing *, Window *w) -> gboolean {
    if (std::exchange (w->panes.welcome.hover, -1) >= 0) gtk_widget_queue_draw (w->area);
    return false;
  }), w);
  g_signal_connect (area, "scroll-event", G_CALLBACK (wheel), w);
  g_signal_connect (w->scrollbar, "value-changed", G_CALLBACK (+[] (GtkAdjustment *a, Window *w) {
    if (w->adjusting) return;
    auto delta = int64_t (std::llround (gtk_adjustment_get_value (a))) - int64_t (w->top);
    if (delta) w->events.push_back ({scroll, {}, delta});
  }), w);
  gtk_drag_dest_set (area, GTK_DEST_DEFAULT_ALL, nullptr, 0, GDK_ACTION_COPY);
  gtk_drag_dest_add_uri_targets (area);
  g_signal_connect (area, "drag-data-received", G_CALLBACK (drop_files), w);
  g_signal_connect (area, "focus-in-event", G_CALLBACK (+[] (GtkWidget *widget, GdkEventFocus *, Window *w) -> gboolean {
    gtk_im_context_focus_in (w->ime);
    w->place_ime ();
    gtk_widget_queue_draw (widget);
    return false;
  }), w);
  g_signal_connect (area, "focus-out-event", G_CALLBACK (+[] (GtkWidget *widget, GdkEventFocus *, Window *w) -> gboolean {
    gtk_im_context_focus_out (w->ime);
    w->dragging = false;
    w->panes.divider = {};
    gtk_widget_queue_draw (widget);
    return false;
  }), w);
  g_signal_connect (w->ime, "preedit-start", G_CALLBACK (+[] (GtkIMContext *, Window *w) {
    w->preediting = true;
  }), w);
  g_signal_connect (w->ime, "preedit-changed", G_CALLBACK (+[] (GtkIMContext *ime, Window *w) {
    char *text = nullptr;
    int cursor = 0;
    gtk_im_context_get_preedit_string (ime, &text, nullptr, &cursor);
    if (w->panes.focused) w->panes.focused->compose (text ? text : "", cursor);
    g_free (text);
    w->place_ime ();
  }), w);
  g_signal_connect (w->ime, "preedit-end", G_CALLBACK (+[] (GtkIMContext *, Window *w) {
    w->preediting = false;
    if (w->panes.focused) w->panes.focused->compose ("", 0);
  }), w);
  g_signal_connect (w->ime, "commit", G_CALLBACK (+[] (GtkIMContext *, const char *text, Window *w) {
    if (text && *text)
      w->events.push_back ({insert, text, 0, w->preediting || w->preedit_key || g_utf8_strlen (text, -1) > 1});
  }), w);
}
}

extern "C" {
bool
cf_gtk_init (const char *icons)
{
  g_set_prgname ("revemacs");
  g_set_application_name ("Rev Emacs");
  if (!gtk_init_check (nullptr, nullptr)) return false;
  gtk_icon_theme_prepend_search_path (gtk_icon_theme_get_default (), icons);
  gtk_window_set_default_icon_name ("revemacs");
  return true;
}

int
cf_desktop_open () noexcept
try
{
  editor = std::make_unique<Window> ();
  auto *w = editor.get ();
  gtk_window_set_title (GTK_WINDOW (w->window), "Rev Emacs");
  gtk_window_set_default_size (GTK_WINDOW (w->window), 1000, 720);
  gtk_widget_set_size_request (w->window, 430, 265);
  auto *layout = gtk_box_new (GTK_ORIENTATION_VERTICAL, 0);
  auto *row = gtk_box_new (GTK_ORIENTATION_HORIZONTAL, 0);
  gtk_container_add (GTK_CONTAINER (w->window), layout);
  gtk_box_pack_start (GTK_BOX (layout), menus (w), false, false, 0);
  gtk_box_pack_start (GTK_BOX (layout), row, true, true, 0);
  gtk_box_pack_start (GTK_BOX (row), w->area, true, true, 0);
  auto *bar = gtk_scrollbar_new (GTK_ORIENTATION_VERTICAL, w->scrollbar);
  gtk_box_pack_end (GTK_BOX (row), bar, false, true, 0);
  g_signal_connect (w->window, "delete-event", G_CALLBACK (+[] (GtkWidget *, GdkEvent *, Window *w) -> gboolean {
    w->events.push_back ({quit});
    return true;
  }), w);
  g_signal_connect (w->area, "size-allocate", G_CALLBACK (+[] (GtkWidget *, GtkAllocation *, Window *w) {
    w->resize ();
  }), w);
  g_signal_connect (w->area, "draw", G_CALLBACK (+[] (GtkWidget *, cairo_t *cr, Window *w) -> gboolean {
    for (auto &[id, surface] : w->panes.visible)
      surface->paint (cr, w->panes);
    return true;
  }), w);
  connect_input (w);
  gtk_widget_show_all (w->window);
  auto *native = gtk_widget_get_window (w->area);
  gtk_im_context_set_client_window (w->ime, native);
  w->pointer (0);
  gtk_widget_grab_focus (w->area);
  return 1;
}
catch (...) { editor.reset (); return 0; }

void cf_desktop_close () { editor.reset (); }

int
cf_desktop_next (uint8_t *fields, unsigned timeout)
{
  if (timeout != editor->interval)
    {
      if (editor->timer) g_source_remove (editor->timer);
      editor->interval = timeout;
      editor->timer = g_timeout_add (timeout, [] (gpointer p) -> gboolean {
        auto *w = static_cast<Window *> (p);
        if (w->events.empty ()) w->events.push_back ({idle});
        return G_SOURCE_CONTINUE;
      }, editor.get ());
    }
  while (editor->events.empty ()) g_main_context_iteration (nullptr, true);
  return editor->take (fields);
}

int cf_desktop_payload (uint8_t *out, size_t count) { return editor->copy (out, count); }
unsigned cf_desktop_dimensions ()
{
  return dimensions (gtk_widget_get_allocated_width (editor->area), gtk_widget_get_allocated_height (editor->area));
}

int cf_desktop_arrange (unsigned focus, const uint8_t *rects, size_t count) noexcept
try { return editor->panes.arrange (focus, rects, count, editor->area); }
catch (...) { return 0; }

void cf_desktop_pane (unsigned id) { editor->panes.current = editor->panes.find (id); }
unsigned cf_desktop_viewport (unsigned id)
{
  auto *surface = editor->panes.find (id);
  return surface ? surface->viewport () : (24u << 16) | 80;
}
int cf_desktop_composing () { return editor->preediting; }
void cf_desktop_capture_f10 (int capture) { editor->capture_f10 = capture != 0; }

const char *
cf_desktop_font_families ()
{
  PangoFontFamily **families;
  int count;
  pango_context_list_families (gtk_widget_get_pango_context (editor->area), &families, &count);
  editor->payload.clear ();
  for (int i = 0; i < count; ++i)
    {
      editor->payload += pango_font_family_get_name (families[i]);
      editor->payload += '\n';
    }
  g_free (families);
  return editor->payload.c_str ();
}

int
cf_desktop_pane_style (const char *font, int size, int weight, int numbers, int digits,
                       int cursor, int theme, const uint8_t *colors) noexcept
try { editor->panes.current->appearance (font, size, weight, numbers, digits, cursor, theme, colors); return 1; }
catch (...) { return 0; }

void cf_desktop_begin_rows () { editor->panes.current->begin_rows (); }

int
cf_desktop_row (size_t line, size_t from, size_t end, const uint8_t *s, size_t size,
                const uint8_t *faces, size_t count, int flags) noexcept
try { editor->panes.current->add_row (line, from, end, bytes (s, size), faces, count, flags); return 1; }
catch (...) { return 0; }

void
cf_desktop_rows (size_t top, size_t total)
{
  auto &panes = editor->panes;
  panes.current->publish ();
  if (panes.current != panes.focused) return;
  editor->top = top;
  editor->adjusting = true;
  auto lines = std::min (total, size_t (panes.focused->viewport () >> 16));
  gtk_adjustment_configure (editor->scrollbar, top, 0, total, 1, lines, lines);
  editor->adjusting = false;
}

int
cf_desktop_present (size_t p, int64_t m, size_t line, int reveal, int dirty, int empty,
                    const char *name, const char *path,
                    const char *mode, const char *message) noexcept
try
{
  auto &panes = editor->panes;
  panes.current->update (p, m, line, reveal, dirty, name, path, mode, message);
  if (panes.current != panes.focused) return 1;
  panes.welcome.place (empty, panes.focused->box);
  if (!panes.welcome.visible && editor->pointer_kind == 2) editor->pointer (0);
  auto title = std::string (name) + (dirty ? " * — Rev Emacs" : " — Rev Emacs");
  if (title != editor->caption)
    {
      editor->caption = std::move (title);
      gtk_window_set_title (GTK_WINDOW (editor->window), editor->caption.c_str ());
    }
  editor->place_ime ();
  return 1;
}
catch (...) { return 0; }

void
cf_desktop_buffers_begin ()
{
  editor->panes.tabs.clear ();
  auto *items = gtk_container_get_children (GTK_CONTAINER (editor->buffers));
  for (auto *p = items; p; p = p->next) gtk_widget_destroy (GTK_WIDGET (p->data));
  g_list_free (items);
}

void
cf_desktop_buffer (unsigned slot, const char *name, int selected, int dirty) noexcept
try
{
  editor->panes.tabs.add (slot, name, selected, dirty);
  auto *item = gtk_check_menu_item_new_with_label ((std::string (name) + (dirty ? "   ●" : "")).c_str ());
  gtk_check_menu_item_set_draw_as_radio (GTK_CHECK_MENU_ITEM (item), true);
  gtk_check_menu_item_set_active (GTK_CHECK_MENU_ITEM (item), selected);
  g_signal_connect (item, "activate", G_CALLBACK (+[] (GtkMenuItem *, gpointer value) {
    editor->events.push_back ({buffer, {}, GPOINTER_TO_UINT (value)});
  }), GUINT_TO_POINTER (slot));
  gtk_menu_shell_append (GTK_MENU_SHELL (editor->buffers), item);
  gtk_widget_show (item);
}
catch (...) {}

intptr_t
cf_desktop_file (int kind, const char *directory, const char *name)
{
  bool save = kind == 1, folder = kind == 2;
  auto action = folder ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER
    : save ? GTK_FILE_CHOOSER_ACTION_SAVE : GTK_FILE_CHOOSER_ACTION_OPEN;
  auto *dialog = gtk_file_chooser_native_new (folder ? "Open directory" : save ? "Save as" : "Open file",
                                              GTK_WINDOW (editor->window), action,
                                              save ? "_Save" : "_Open", "_Cancel");
  auto *chooser = GTK_FILE_CHOOSER (dialog);
  if (*directory) gtk_file_chooser_set_current_folder (chooser, directory);
  if (save)
    {
      gtk_file_chooser_set_do_overwrite_confirmation (chooser, true);
      if (*name) gtk_file_chooser_set_current_name (chooser, name);
    }
  intptr_t result = -1;
  if (gtk_native_dialog_run (GTK_NATIVE_DIALOG (dialog)) == GTK_RESPONSE_ACCEPT)
    {
      char *path = gtk_file_chooser_get_filename (chooser);
      if (path && g_utf8_validate (path, -1, nullptr))
        {
          editor->payload = path;
          result = intptr_t (editor->payload.size ());
        }
      else result = -2;
      g_free (path);
    }
  g_object_unref (dialog);
  return result;
}

int
cf_desktop_confirm (const char *question)
{
  auto *dialog = gtk_message_dialog_new (GTK_WINDOW (editor->window), GTK_DIALOG_MODAL,
                                         GTK_MESSAGE_QUESTION, GTK_BUTTONS_OK_CANCEL, "%s", question);
  gtk_dialog_set_default_response (GTK_DIALOG (dialog), GTK_RESPONSE_CANCEL);
  int response = gtk_dialog_run (GTK_DIALOG (dialog));
  gtk_widget_destroy (dialog);
  return response == GTK_RESPONSE_OK;
}

int
cf_desktop_save_changes (const char *question)
{
  auto *dialog = gtk_message_dialog_new (GTK_WINDOW (editor->window), GTK_DIALOG_MODAL,
                                         GTK_MESSAGE_QUESTION, GTK_BUTTONS_NONE, "%s", question);
  gtk_window_set_title (GTK_WINDOW (dialog), "Save changes");
  gtk_dialog_add_buttons (GTK_DIALOG (dialog), "_Discard", GTK_RESPONSE_NO, "_Cancel",
                          GTK_RESPONSE_CANCEL, "_Save", GTK_RESPONSE_YES, nullptr);
  gtk_dialog_set_default_response (GTK_DIALOG (dialog), GTK_RESPONSE_YES);
  int response = gtk_dialog_run (GTK_DIALOG (dialog));
  gtk_widget_destroy (dialog);
  return response == GTK_RESPONSE_YES ? 1 : response == GTK_RESPONSE_NO ? 0 : -1;
}

int
cf_desktop_copy (const uint8_t *text, size_t size)
{
  if (size > G_MAXINT || bytes (text, size).find ('\0') != std::string_view::npos) return 0;
  auto *clipboard = gtk_clipboard_get (GDK_SELECTION_CLIPBOARD);
  gtk_clipboard_set_text (clipboard, bytes (text, size).data (), int (size));
  return 1;
}

intptr_t
cf_desktop_paste (int crlf)
{
  char *s = gtk_clipboard_wait_for_text (gtk_clipboard_get (GDK_SELECTION_CLIPBOARD));
  if (!s) return -1;
  auto count = editor->paste (s, crlf);
  g_free (s);
  return count;
}
}

namespace {
// A flat model stores only the row count. Fixed-height mode lets GTK
// request strings for visible cells without measuring the other matches.
// The selection is always an index into the current Scheme result vector.
struct RevPickerModel
{
  GObject parent;
  PickerReader reader;
  int count;

  static RevPickerModel *from (GtkTreeModel *model)
  {
    return reinterpret_cast<RevPickerModel *> (model);
  }

  static int index (GtkTreeIter *it) { return GPOINTER_TO_INT (it->user_data); }

  static gboolean set (GtkTreeModel *model, GtkTreeIter *it, int row)
  {
    if (row < 0 || row >= from (model)->count) { it->stamp = 0; return false; }
    *it = {1, GINT_TO_POINTER (row), model, nullptr};
    return true;
  }

  static void init (GtkTreeModelIface *iface)
  {
    iface->get_flags = [] (GtkTreeModel *) {
      return GtkTreeModelFlags (GTK_TREE_MODEL_LIST_ONLY | GTK_TREE_MODEL_ITERS_PERSIST);
    };
    iface->get_n_columns = [] (GtkTreeModel *) { return 2; };
    iface->get_column_type = [] (GtkTreeModel *, int column) -> GType {
      return column == 0 ? G_TYPE_STRING : column == 1 ? G_TYPE_INT : G_TYPE_INVALID;
    };
    iface->get_iter = [] (GtkTreeModel *model, GtkTreeIter *it, GtkTreePath *path) -> gboolean {
      return gtk_tree_path_get_depth (path) == 1 && set (model, it, gtk_tree_path_get_indices (path)[0]);
    };
    iface->get_path = [] (GtkTreeModel *, GtkTreeIter *it) {
      return gtk_tree_path_new_from_indices (index (it), -1);
    };
    iface->get_value = [] (GtkTreeModel *model, GtkTreeIter *it, int column, GValue *value) {
      if (column == 0)
        g_value_set_string (g_value_init (value, G_TYPE_STRING),
                            PickerLabel (from (model)->reader, index (it)).text);
      else g_value_set_int (g_value_init (value, G_TYPE_INT), index (it));
    };
    iface->iter_next = [] (GtkTreeModel *m, GtkTreeIter *it) { return set (m, it, index (it) + 1); };
    iface->iter_previous = [] (GtkTreeModel *m, GtkTreeIter *it) { return set (m, it, index (it) - 1); };
    iface->iter_children = [] (GtkTreeModel *m, GtkTreeIter *it, GtkTreeIter *parent) -> gboolean {
      return !parent && set (m, it, 0);
    };
    iface->iter_has_child = [] (GtkTreeModel *, GtkTreeIter *) -> gboolean { return false; };
    iface->iter_n_children = [] (GtkTreeModel *m, GtkTreeIter *it) { return it ? 0 : from (m)->count; };
    iface->iter_nth_child = [] (GtkTreeModel *m, GtkTreeIter *it, GtkTreeIter *parent, int n) -> gboolean {
      return !parent && set (m, it, n);
    };
    iface->iter_parent = [] (GtkTreeModel *, GtkTreeIter *, GtkTreeIter *) -> gboolean { return false; };
  }
};
struct RevPickerModelClass { GObjectClass parent; };
G_DEFINE_TYPE_WITH_CODE (RevPickerModel, rev_picker_model, G_TYPE_OBJECT,
                         G_IMPLEMENT_INTERFACE (GTK_TYPE_TREE_MODEL, RevPickerModel::init))
void rev_picker_model_class_init (RevPickerModelClass *) {}
void rev_picker_model_init (RevPickerModel *) {}

struct Dialog
{
  GtkWidget *window;
  GtkWidget *entry;
  GtkWidget *list = nullptr;
  GtkWidget *matches = nullptr;
  bool updating = false;
  bool preview = false;
  bool scanning = false;
  int pending = GTK_RESPONSE_NONE;

  explicit Dialog (const char *title, bool multiline = false)
  {
    window = gtk_dialog_new_with_buttons (title, GTK_WINDOW (editor->window), GTK_DIALOG_MODAL,
                                           "_Cancel", GTK_RESPONSE_CANCEL, "_OK", GTK_RESPONSE_OK, nullptr);
    auto *body = gtk_dialog_get_content_area (GTK_DIALOG (window));
    gtk_container_set_border_width (GTK_CONTAINER (body), 12);
    gtk_box_set_spacing (GTK_BOX (body), 8);
    if (multiline)
      {
        entry = gtk_text_view_new ();
        gtk_text_view_set_monospace (GTK_TEXT_VIEW (entry), true);
        gtk_text_view_set_wrap_mode (GTK_TEXT_VIEW (entry), GTK_WRAP_WORD_CHAR);
        auto *scroll = gtk_scrolled_window_new (nullptr, nullptr);
        gtk_widget_set_size_request (scroll, -1, 140);
        gtk_container_add (GTK_CONTAINER (scroll), entry);
        gtk_box_pack_start (GTK_BOX (body), scroll, true, true, 0);
        g_signal_connect (entry, "key-press-event", G_CALLBACK (+[] (GtkWidget *, GdkEventKey *e, Dialog *d) -> gboolean {
          if ((e->keyval != GDK_KEY_Return && e->keyval != GDK_KEY_KP_Enter)
              || (e->state & GDK_SHIFT_MASK)) return FALSE;
          d->respond (GTK_RESPONSE_OK);
          return TRUE;
        }), this);
      }
    else
      {
        entry = gtk_entry_new ();
        gtk_box_pack_start (GTK_BOX (body), entry, false, true, 0);
        gtk_entry_set_activates_default (GTK_ENTRY (entry), true);
      }
    gtk_dialog_set_default_response (GTK_DIALOG (window), GTK_RESPONSE_OK);
    gtk_window_set_default_size (GTK_WINDOW (window), 480, -1);
    gtk_widget_grab_focus (entry);
  }
  RevPickerModel *model () const
  {
    auto *m = list ? gtk_tree_view_get_model (GTK_TREE_VIEW (list)) : nullptr;
    return m ? RevPickerModel::from (m) : nullptr;
  }
  ~Dialog ()
  {
    // GTK accessibility or a pending redraw can retain the model.
    if (auto *old = model ()) old->reader = nullptr;
    gtk_widget_destroy (window);
  }
  const char *text () const { return gtk_entry_get_text (GTK_ENTRY (entry)); }
  void respond (int action) { gtk_dialog_response (GTK_DIALOG (window), action); }

  int index () const
  {
    auto *selected = gtk_tree_view_get_selection (GTK_TREE_VIEW (list));
    GtkTreeIter it;
    GtkTreeModel *model;
    if (!gtk_tree_selection_get_selected (selected, &model, &it)) return -1;
    int i;
    gtk_tree_model_get (model, &it, 1, &i, -1);
    return i;
  }

  void select (int i)
  {
    auto *model = gtk_tree_view_get_model (GTK_TREE_VIEW (list));
    if (!model) return;
    int n = gtk_tree_model_iter_n_children (model, nullptr);
    if (!n) return;
    auto *path = gtk_tree_path_new_from_indices (std::clamp (i, 0, n - 1), -1);
    gtk_tree_view_set_cursor (GTK_TREE_VIEW (list), path, nullptr, false);
    gtk_tree_view_scroll_to_cell (GTK_TREE_VIEW (list), path, nullptr, false, 0, 0);
    gtk_tree_path_free (path);
  }

  void picker ()
  {
    auto *body = gtk_dialog_get_content_area (GTK_DIALOG (window));
    auto *scroll = gtk_scrolled_window_new (nullptr, nullptr);
    gtk_box_pack_start (GTK_BOX (body), scroll, true, true, 0);
    list = gtk_tree_view_new ();
    gtk_tree_view_set_headers_visible (GTK_TREE_VIEW (list), false);
    gtk_tree_view_set_enable_search (GTK_TREE_VIEW (list), false);
    auto *label = gtk_cell_renderer_text_new ();
    g_object_set (label, "ellipsize", PANGO_ELLIPSIZE_END, nullptr);
    gtk_tree_view_insert_column_with_attributes (GTK_TREE_VIEW (list), -1, "", label, "text", 0, nullptr);
    auto *column = gtk_tree_view_get_column (GTK_TREE_VIEW (list), 0);
    gtk_tree_view_column_set_sizing (column, GTK_TREE_VIEW_COLUMN_FIXED);
    gtk_tree_view_column_set_expand (column, true);
    gtk_tree_view_set_fixed_height_mode (GTK_TREE_VIEW (list), true);
    gtk_container_add (GTK_CONTAINER (scroll), list);
    matches = gtk_label_new ("");
    gtk_label_set_xalign (GTK_LABEL (matches), 0);
    gtk_box_pack_start (GTK_BOX (body), matches, false, true, 0);
    gtk_window_set_default_size (GTK_WINDOW (window), 670, 430);
    // While scanning there is no gtk_dialog_run to catch the response
    // or prevent the window manager from destroying the dialog.
    g_signal_connect (window, "response", G_CALLBACK (+[] (GtkDialog *, int id, Dialog *d) {
      if (d->scanning && (id < 0 || id == literal_pick)) d->pending = id;
    }), this);
    g_signal_connect (window, "delete-event", G_CALLBACK (+[] (GtkWidget *, GdkEvent *, Dialog *d) -> gboolean {
      if (!d->scanning) return false;
      d->pending = GTK_RESPONSE_CANCEL;
      return true;
    }), this);
    g_signal_connect (list, "row-activated", G_CALLBACK (+[] (GtkTreeView *, GtkTreePath *,
                                                              GtkTreeViewColumn *, Dialog *d) {
      d->respond (GTK_RESPONSE_OK);
    }), this);
    g_signal_connect (gtk_tree_view_get_selection (GTK_TREE_VIEW (list)), "changed",
                      G_CALLBACK (+[] (GtkTreeSelection *, Dialog *d) {
      if (d->preview && !d->updating && d->index () >= 0) d->respond (highlight_pick);
    }), this);
    g_signal_connect (entry, "changed", G_CALLBACK (+[] (GtkEditable *, Dialog *d) {
      if (!d->updating) d->respond (edit_pick);
    }), this);
    g_signal_connect (entry, "key-press-event", G_CALLBACK (+[] (GtkWidget *, GdkEventKey *e, Dialog *d) -> gboolean {
      switch (e->keyval)
        {
        case GDK_KEY_Up: d->select (d->index () - 1); break;
        case GDK_KEY_Down: d->select (d->index () + 1); break;
        case GDK_KEY_Page_Up: d->select (d->index () - 10); break;
        case GDK_KEY_Page_Down: d->select (d->index () + 10); break;
        case GDK_KEY_Tab: d->respond (complete_pick); break;
        case GDK_KEY_g:
          if (!(e->state & GDK_CONTROL_MASK)) return false;
          d->respond (GTK_RESPONSE_CANCEL);
          break;
        case GDK_KEY_j:
          if (e->state & (GDK_MOD1_MASK | GDK_SHIFT_MASK | GDK_SUPER_MASK)) return false;
          [[fallthrough]];
        case GDK_KEY_Return:
          if (!(e->state & GDK_CONTROL_MASK)) return false;
          d->respond (literal_pick);
          break;
        case GDK_KEY_p: case GDK_KEY_n:
          if (!(e->state & GDK_MOD1_MASK)) return false;
          d->respond (e->keyval == GDK_KEY_p ? previous_pick : next_pick);
          break;
        default: return false;
        }
      return true;
    }), this);
  }
};
std::unique_ptr<Dialog> picker;
}

extern "C" {
intptr_t
cf_desktop_prompt (const char *title, int multiline)
{
  Dialog dialog (title, multiline);
  gtk_widget_show_all (dialog.window);
  if (gtk_dialog_run (GTK_DIALOG (dialog.window)) != GTK_RESPONSE_OK) return -1;
  if (multiline)
    {
      GtkTextBuffer *buffer = gtk_text_view_get_buffer (GTK_TEXT_VIEW (dialog.entry));
      GtkTextIter start, end;
      gtk_text_buffer_get_bounds (buffer, &start, &end);
      auto *text = gtk_text_buffer_get_text (buffer, &start, &end, true);
      editor->payload = text;
      g_free (text);
    }
  else editor->payload = dialog.text ();
  return intptr_t (editor->payload.size ());
}

int
cf_desktop_pick_begin (const char *title)
{
  picker = std::make_unique<Dialog> (title);
  picker->picker ();
  return 1;
}

intptr_t
cf_desktop_pick_scan (const char *title)
{
  auto &d = *picker;
  if (!*title)
    {
      d.scanning = true;
      if (!gtk_widget_get_visible (d.window)) gtk_widget_show_all (d.window);
      // A busy event stream must not starve the file scan.
      for (int i = 0; i < 32 && d.pending == GTK_RESPONSE_NONE; ++i)
        if (!g_main_context_iteration (nullptr, false)) break;
      return d.pending < 0 && d.pending != GTK_RESPONSE_NONE && d.pending != GTK_RESPONSE_OK ? -1 : 0;
    }
  d.scanning = false;
  gtk_window_set_title (GTK_WINDOW (d.window), title);
  editor->payload = d.text ();
  return intptr_t (editor->payload.size ());
}

int
cf_desktop_pick_model (PickerReader reader, size_t count, size_t total)
{
  if (!reader || count > G_MAXINT) return 0;
  auto &d = *picker;
  gtk_label_set_text (GTK_LABEL (d.matches), match_count (count, total).c_str ());
  if (auto *old = d.model ())
    {
      if (old->count == int (count))
        {
          old->reader = reader;
          gtk_widget_queue_draw (d.list);
          return 1;
        }
      old->reader = nullptr;
    }
  auto *model = static_cast<RevPickerModel *> (g_object_new (rev_picker_model_get_type (), nullptr));
  model->reader = reader;
  model->count = int (count);
  gtk_tree_view_set_model (GTK_TREE_VIEW (d.list), GTK_TREE_MODEL (model));
  g_object_unref (model);
  return 1;
}

// Return on edits as well as acceptance. Scheme owns filtering and history.
int
cf_desktop_pick (const char *query, int selected, bool preview, uint8_t *fields)
{
  auto &d = *picker;
  d.preview = preview;
  d.updating = true;
  if (std::strcmp (query, d.text ()))
    {
      gtk_entry_set_text (GTK_ENTRY (d.entry), query);
      gtk_editable_set_position (GTK_EDITABLE (d.entry), -1);
    }
  gtk_widget_show_all (d.window);
  d.select (selected);
  d.updating = false;
  int response = d.pending;
  d.pending = GTK_RESPONSE_NONE;
  if (response == GTK_RESPONSE_NONE) response = gtk_dialog_run (GTK_DIALOG (d.window));
  int action = response == GTK_RESPONSE_OK ? accept_pick : response < 0 ? cancel_pick : response;
  return editor->picker_reply (fields, action, d.index (), d.text ());
}

void cf_desktop_pick_end () { picker.reset (); }
}
