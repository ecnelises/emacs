// SPDX-License-Identifier: GPL-3.0-or-later
// One PTY and VT per project. Drain hidden grids without evaluating output.
#include "vt.h"
#include <algorithm>
#include <cstring>
#include <map>
#include <memory>
#include <string>
#ifdef _WIN32
# include "chez-win-process.h"
# include <filesystem>
#else
#include <cerrno>
#include <csignal>
#include <cstdlib>
#include <fcntl.h>
#include <spawn.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <unistd.h>
#include <vector>
#ifdef __APPLE__
# include <crt_externs.h>
#endif
#endif

namespace {
struct Terminal {
  unsigned id = 0;
#ifdef _WIN32
  HPCON console = nullptr;
  rev::win::Handle input, output;
  rev::win::Process child;
#else
  int master = -1;
  pid_t pid = -1;
#endif
  std::unique_ptr<emacs_vt, decltype (&emacs_vt_free)> grid {nullptr, emacs_vt_free};
  std::string pending;
  int painted_offset = 0;
  bool redraw = false;
  bool managed = false;
  bool dead = false;

  int scroll_view (int lines)
  {
    auto before = emacs_vt_state (grid.get ()).offset;
    int next = emacs_vt_scroll_view (grid.get (), lines);
    if (next >= 0 && next != before)
      redraw = true;
    return next;
  }

  ~Terminal ()
  {
#ifdef _WIN32
    stop ();
#else
    if (master >= 0)
      close (master); // Hang up the controlling terminal.
    if (pid > 0)
      {
        kill (-pid, SIGKILL);
        while (waitpid (pid, nullptr, 0) < 0 && errno == EINTR)
          {}
      }
#endif
  }

#ifdef _WIN32
  void stop ()
  {
    child.stop ();
    input.reset ();
    output.reset ();
    if (console) ClosePseudoConsole (std::exchange (console, nullptr));
  }
#endif

  bool resize (int w, int h)
  {
    w = std::clamp (w, 2, 512);
    h = std::clamp (h, 1, 256);
    if (grid)
      {
        auto s = emacs_vt_state (grid.get ());
        if (s.cols == w && s.rows == h)
          return true;
        if (!emacs_vt_resize (grid.get (), w, h))
          return false;
      }
    else
      {
        grid.reset (emacs_vt_new (w, h));
        if (!grid)
          return false;
      }
#ifdef _WIN32
    return SUCCEEDED (ResizePseudoConsole (console, {SHORT (w), SHORT (h)}));
#else
    winsize size {};
    size.ws_col = w;
    size.ws_row = h;
    return ioctl (master, TIOCSWINSZ, &size) == 0;
#endif
  }

  bool start (const char *dir, int w, int h, const char *argv, size_t size)
  {
#ifdef _WIN32
    using namespace rev::win;
    auto args = parse_argv (argv, size);
    if (args.empty ()) return false;
    auto program = wide (args.front ());
    if (!std::filesystem::path (program).is_absolute ()) return false;
    Handle reader, writer;
    if (!input_pipe (reader, input) || !output_pipe (output, writer)) return false;
    w = std::clamp (w, 2, 512);
    h = std::clamp (h, 1, 256);
    if (FAILED (CreatePseudoConsole ({SHORT (w), SHORT (h)}, reader.value, writer.value, 0, &console)))
      return false;
    grid.reset (emacs_vt_new (w, h));
    if (!grid) return false;
    Attributes attributes;
    if (!attributes.set (PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, sizeof console)) return false;
    STARTUPINFOEXW startup {};
    // Explicit empty handles let the console host initialize all three
    // streams from this ConPTY. Otherwise CreateProcess can copy the
    // editor's redirected input (including EOF) into the child.
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    startup.lpAttributeList = attributes.list;
    return child.start (program, command_line (args.data ()), dir, startup, false, 0);
#elif defined POSIX_SPAWN_SETSID
    master = posix_openpt (O_RDWR | O_NOCTTY | O_NONBLOCK);
    if (master < 0 || fcntl (master, F_SETFD, FD_CLOEXEC) < 0
        || grantpt (master) || unlockpt (master))
      return false;
    const char *slave = ptsname (master);
    // Darwin rejects TIOCSWINSZ until the slave has been opened.
    struct Slave {
      int fd;
      ~Slave () { if (fd >= 0) close (fd); }
    } held {slave ? open (slave, O_RDWR | O_NOCTTY | O_CLOEXEC) : -1};
    if (held.fd < 0 || !resize (w, h))
      return false;
    // Scheme chooses the backend and argv. Only the constant wrapper
    // below is shell code. Neither the working directory nor arguments
    // are evaluated by the local shell.
    std::vector<const char *> args = {
      "sh", "-c", "unset CDPATH LINES COLUMNS; export TERM=xterm; cd \"$1\" && shift && exec \"$@\"",
      "chez-terminal", dir};
    if (!argv || !size || !*argv || argv[size - 1] || size > 65536)
      return false;
    for (size_t i = 0; i < size; ++i)
      if (!i || !argv[i - 1])
        args.push_back (argv + i);
    args.push_back (nullptr);
#ifdef __APPLE__
    char **env = *_NSGetEnviron ();
    constexpr short flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT;
#else
    char **env = environ;
    constexpr short flags = POSIX_SPAWN_SETSID;
#endif
    posix_spawnattr_t attr;
    if (posix_spawnattr_init (&attr))
      return false;
    posix_spawn_file_actions_t actions;
    bool init = posix_spawn_file_actions_init (&actions) == 0;
    pid_t child;
    bool ok = init && posix_spawnattr_setflags (&attr, flags) == 0
      && posix_spawn_file_actions_addopen (&actions, 0, slave, O_RDWR, 0) == 0
      && posix_spawn_file_actions_adddup2 (&actions, 0, 1) == 0
      && posix_spawn_file_actions_adddup2 (&actions, 0, 2) == 0
      && posix_spawn (&child, "/bin/sh", &actions, &attr,
                      const_cast<char **> (args.data ()), env) == 0;
    if (init)
      posix_spawn_file_actions_destroy (&actions);
    posix_spawnattr_destroy (&attr);
    if (ok)
      pid = child;
    return ok;
#else
    return false;
#endif
  }

  bool enqueue (const char *s, size_t n)
  {
    if (n > 1024 * 1024 - pending.size ())
      return false;
    pending.append (s, n);
    return true;
  }

  int pump ()
  {
    if (!pending.empty ())
      {
#ifdef _WIN32
        int n = rev::win::write_available (input.value, pending.data (), pending.size ());
        if (n < 0) return -1;
        pending.erase (0, n);
#else
        ssize_t n = write (master, pending.data (), pending.size ());
        if (n > 0)
          pending.erase (0, n);
        else if (n < 0 && errno != EAGAIN && errno != EINTR)
          return -1;
#endif
      }
    int changed = 0;
    for (int i = 0; i < 8; ++i)
      {
        unsigned char bytes[8192];
#ifdef _WIN32
        int n = rev::win::read_available (output.value, bytes, sizeof bytes);
        if (n <= 0) break;
#else
        ssize_t n = read (master, bytes, sizeof bytes);
        if (n <= 0)
          {
            if (n < 0 && (errno == EINTR || errno == EAGAIN))
              break;
            if (!changed)
              return -1;
            break;
          }
#endif
        emacs_vt_feed (grid.get (), bytes, n);
        const char *reply;
        size_t len = emacs_vt_take_replies (grid.get (), &reply);
        if (len && !enqueue (reply, len))
          return -1;
        changed = 1;
      }
#ifdef _WIN32
    if (!changed && child.exited ())
      {
        stop ();
        return -1;
      }
#else
    if (!changed && waitpid (pid, nullptr, WNOHANG) == pid)
      {
        pid = -1;
        return -1;
      }
#endif
    if (redraw)
      {
        redraw = false;
        return 1;
      }
    return changed;
  }
};

std::map<std::string, std::unique_ptr<Terminal>> shells;
Terminal *shell = nullptr;
unsigned next_id = 1;

Terminal *
session (unsigned id)
{
  for (const auto &entry : shells)
    if (entry.second->id == id)
      return entry.second.get ();
  return nullptr;
}

// Only emit escape sequences constructed here. Filter control scalars even
// if a malformed child stream is recovered into a printable VT cell.
void
glyph (std::string &out, unsigned c)
{
  if (c < 32 || (c >= 127 && c <= 159))
    c = ' ';
  if (c < 128)
    { out += char (c); return; }
  if (c >= 65536)
    { out += char (0xf0 | (c >> 18)); out += char (0x80 | ((c >> 12) & 63)); }
  else if (c >= 2048)
    out += char (0xe0 | (c >> 12));
  if (c >= 2048)
    out += char (0x80 | ((c >> 6) & 63));
  else
    out += char (0xc0 | (c >> 6));
  out += char (0x80 | (c & 63));
}

void
style (std::string &s, unsigned attr, const char *paper)
{
  // Restore the editor's default ink and paper for any channels the
  // application did not specify. Explicit ANSI colors still win.
  s += "\033[0m";
  s += paper;
  if (!attr) return;
  s += "\033[22";
  if (attr & 65536) s += ";1";
  if (attr & 131072) s += ";4";
  if (attr & 262144) s += ";7";
  for (unsigned i : {0, 8})
    if (unsigned color = (attr >> i) & 255)
      s += ";" + std::to_string ((i ? 40 : 30) + (color > 8 ? 60 : 0) + (color - 1) % 8);
  s += 'm';
}
}

extern "C" {
unsigned
cf_term_start (const char *dir, int w, int h, const char *argv, size_t size) noexcept
try
  {
    if (!dir || !argv || !size || size > 65536)
      return 0;
    std::string key = std::string (dir) + '\0' + std::string (argv, size);
    if (auto it = shells.find (key); it != shells.end ())
      {
        if (!it->second->resize (w, h))
          return 0;
        shell = it->second.get ();
        return shell->id;
      }
    auto t = std::make_unique<Terminal> ();
    if (!next_id || !t->start (dir, w, h, argv, size))
      return 0;
    t->id = next_id++;
    shell = shells.emplace (key, std::move (t)).first->second.get ();
    return shell->id;
  }
catch (...) { return 0; }

// A stale buffer-list row must never start a new process or select a
// different shell, even if the same project has already been reopened.
int cf_term_exists (unsigned id) { return session (id) != nullptr; }
int cf_term_resume (unsigned id, int w, int h)
{
  auto *t = session (id);
  if (!t || !t->resize (w, h))
    return 0;
  shell = t;
  return 1;
}

int cf_term_size (int w, int h) { return shell && shell->resize (w, h); }
int cf_term_live () { return !shells.empty (); }
void cf_term_close_all () { shell = nullptr; shells.clear (); }
void cf_term_close ()
{
  for (auto it = shells.begin (); it != shells.end (); ++it)
    if (it->second.get () == shell)
      {
        shell = nullptr;
        shells.erase (it);
        return;
      }
}
emacs_vt *cf_term_grid () { return shell ? shell->grid.get () : nullptr; }
int cf_term_scroll (int pages)
{
  if (!shell)
    return -1;
  auto state = emacs_vt_state (shell->grid.get ());
  // One overlapping row keeps the page boundary easy to follow.
  return shell->scroll_view (std::clamp (pages, -512, 512) * std::max (1, state.rows - 1));
}
int cf_term_send (const char *p, size_t n) noexcept
try
  {
    if (!shell || !shell->enqueue (p, n))
      return 0;
    if (n)
      shell->scroll_view (0);
    return 1;
  }
catch (...) { return 0; }
int cf_term_pump () noexcept
try
  {
    for (auto it = shells.begin (); it != shells.end (); )
      if (it->second.get () != shell && !it->second->managed && it->second->pump () < 0)
        it = shells.erase (it);
      else
        ++it;
    return shell ? shell->pump () : 0;
  }
catch (...) { return -1; }

unsigned
cf_term_start_id (const char *dir, int w, int h, const char *argv, size_t size, int unique) noexcept
try
  {
    if (!dir || !argv || !size || size > 65536)
      return 0;
    std::string key = std::string (dir) + '\0' + std::string (argv, size);
    if (!unique)
      {
        if (auto it = shells.find (key); it != shells.end () && !it->second->dead)
          {
            if (!it->second->resize (w, h))
              return 0;
            return it->second->id;
          }
      }
    else
      {
        key += '\0';
        key += std::to_string (next_id);
      }
    auto t = std::make_unique<Terminal> ();
    if (!next_id || !t->start (dir, w, h, argv, size))
      return 0;
    t->id = next_id++;
    t->managed = true;
    unsigned id = t->id;
    shells.emplace (std::move (key), std::move (t));
    return id;
  }
catch (...) { return 0; }

int cf_term_resize_id (unsigned id, int w, int h)
{
  auto *t = session (id);
  return t && !t->dead && t->resize (w, h);
}

int cf_term_send_id (unsigned id, const char *p, size_t n) noexcept
try
  {
    auto *t = session (id);
    if (!t || t->dead || !t->enqueue (p, n))
      return 0;
    if (n)
      t->scroll_view (0);
    return 1;
  }
catch (...) { return 0; }

int cf_term_close_id (unsigned id)
{
  for (auto it = shells.begin (); it != shells.end (); ++it)
    if (it->second->id == id)
      {
        if (shell == it->second.get ())
          shell = nullptr;
        shells.erase (it);
        return 1;
      }
  return 0;
}

int cf_term_paste_mode_id (unsigned id)
{
  auto *t = session (id);
  if (!t || !t->grid)
    return 0;
  return emacs_vt_state (t->grid.get ()).paste ? 1 : 0;
}

int
cf_term_pump_all (unsigned *changed, size_t cap, unsigned *exited, size_t exit_cap,
                  size_t *out_changed, size_t *out_exited) noexcept
try
  {
    size_t nc = 0, ne = 0;
    for (auto &entry : shells)
      {
        Terminal *t = entry.second.get ();
        if (!t->managed || t->dead)
          continue;
        int rc = t->pump ();
        if (rc > 0 && nc < cap)
          changed[nc++] = t->id;
        else if (rc < 0)
          {
            t->dead = true;
            if (ne < exit_cap)
              exited[ne++] = t->id;
          }
      }
    if (out_changed) *out_changed = nc;
    if (out_exited) *out_exited = ne;
    return 1;
  }
catch (...) { return 0; }

size_t
cf_term_snapshot (unsigned id, char *out, size_t cap, int *cursor_out) noexcept
try
  {
    auto *t = session (id);
    if (!t || !t->grid)
      {
        if (cursor_out) *cursor_out = 0;
        return 0;
      }
    const auto s = emacs_vt_state (t->grid.get ());
    const int first = s.alternate ? 0 : -s.history;
    std::string text;
    text.reserve (size_t (s.rows - first) * size_t (s.cols + 1));
    size_t scalars = 0;
    size_t cursor = 0;
    for (int r = first; r < s.rows; ++r)
      {
        if (r > first)
          {
            text += '\n';
            ++scalars;
          }
        auto row = emacs_vt_row (t->grid.get (), r, false);
        int end = s.cols;
        while (end > 0 && (!row || (!row[end - 1].count && !row[end - 1].style)))
          --end;
        const bool is_cursor_row = (r == s.y);
        const int target_x = std::clamp (s.x, 0, s.cols);
        if (is_cursor_row && target_x > end)
          end = target_x;
        bool placed = false;
        for (int x = 0; x < end; ++x)
          {
            if (is_cursor_row && !placed && x >= target_x)
              {
                cursor = scalars;
                placed = true;
              }
            if (!row)
              {
                text += ' ';
                ++scalars;
                continue;
              }
            const auto &cell = row[x];
            if (!cell.width)
              continue;
            if (!cell.count)
              {
                text += ' ';
                ++scalars;
              }
            else
              {
                for (int j = 0; j < cell.count; ++j)
                  {
                    unsigned c = cell.text[j];
                    if (c < 32 || (c >= 127 && c <= 159))
                      c = ' ';
                    glyph (text, c);
                    ++scalars;
                  }
              }
          }
        if (is_cursor_row && !placed)
          cursor = scalars;
      }
    if (cursor_out) *cursor_out = int (cursor);
    if (out && cap > 0)
      {
        size_t n = std::min (cap, text.size ());
        memcpy (out, text.data (), n);
      }
    return text.size ();
  }
catch (...) { return 0; }

namespace {
unsigned
term_style_to_face (unsigned attr)
{
  if (!attr) return 0;
  unsigned fg = attr & 255;
  unsigned bg = (attr >> 8) & 255;
  bool bold = (attr & 65536) != 0;
  bool underline = (attr & 131072) != 0;
  bool inverse = (attr & 262144) != 0;
  unsigned face = 0;
  if (fg > 0)
    {
      static const unsigned map[8] = {3, 0x800, 0x600, 0x400, 0x100, 0x500, 0x200, 0};
      face = map[(fg - 1) % 8];
    }
  if (bold || fg > 8) face |= 32;
  if (underline) face |= 8;
  if (inverse || bg != 0) face |= 16;
  return face;
}
}

size_t
cf_term_snapshot_spans (unsigned id, uint32_t *spans, size_t cap) noexcept
try
  {
    auto *t = session (id);
    if (!t || !t->grid) return 0;
    const auto s = emacs_vt_state (t->grid.get ());
    const int first = s.alternate ? 0 : -s.history;
    std::vector<uint32_t> all;
    size_t scalars = 0;
    size_t cur_start = 0;
    unsigned cur_face = 0;
    auto flush = [&] () {
      if (cur_face && scalars > cur_start)
        {
          all.push_back (uint32_t (cur_start));
          all.push_back (uint32_t (scalars));
          all.push_back (cur_face);
        }
      cur_face = 0;
    };
    for (int r = first; r < s.rows; ++r)
      {
        if (r > first)
          {
            flush ();
            ++scalars;
          }
        auto row = emacs_vt_row (t->grid.get (), r, false);
        int end = s.cols;
        while (end > 0 && (!row || (!row[end - 1].count && !row[end - 1].style)))
          --end;
        const bool is_cursor_row = (r == s.y);
        const int target_x = std::clamp (s.x, 0, s.cols);
        if (is_cursor_row && target_x > end)
          end = target_x;
        for (int x = 0; x < end; ++x)
          {
            unsigned face = 0;
            size_t adv = 1;
            if (row)
              {
                const auto &cell = row[x];
                if (!cell.width) continue;
                face = term_style_to_face (cell.style);
                adv = cell.count ? size_t (cell.count) : 1;
              }
            if (face != cur_face)
              {
                flush ();
                if (face)
                  {
                    cur_start = scalars;
                    cur_face = face;
                  }
              }
            scalars += adv;
          }
        flush ();
      }
    size_t total = all.size () / 3;
    if (!total) return 0;
    size_t count = cap > 0 ? std::min (total, cap) : total;
    if (spans && cap > 0)
      {
        size_t offset = (total - count) * 3;
        memcpy (spans, all.data () + offset, count * 3 * sizeof (uint32_t));
      }
    return count;
  }
catch (...) { return 0; }

int
cf_term_draw (int full, const char *paper) noexcept
try
  {
    emacs_vt *vt = cf_term_grid ();
    if (!vt)
      return 0;
    const auto state = emacs_vt_state (vt);
    // Dirty rows describe the live grid only. History is a different
    // viewport, including the transition back to the current screen.
    full = full || state.offset || shell->painted_offset != state.offset;
    std::string s = "\033[?25l\033[0m";
    s += paper;
    s += state.paste ? "\033[?2004h" : "\033[?2004l";
    for (int y = 0; y < state.rows; ++y)
      if (auto row = emacs_vt_row (vt, y - state.offset, !full && !state.scroll))
        {
          s += "\033[" + std::to_string (y + 1) + ";1H\033[2K";
          unsigned attr = 0;
          int end = state.cols;
          while (end && !row[end - 1].count && !row[end - 1].style)
            --end;
          for (int x = 0; x < end; ++x)
            {
              const auto &cell = row[x];
              if (!cell.width) continue;
              if (cell.style != attr) style (s, attr = cell.style, paper);
              if (!cell.count) s += ' ';
              for (int j = 0; j < cell.count; ++j)
                glyph (s, cell.text[j]);
            }
          if (attr) style (s, 0, paper);
        }
    if (full)
      {
        std::string hint = state.offset
          ? " History " + std::to_string (state.offset) + "/" + std::to_string (state.history)
            + "   Shift+PgDn newer   type to resume"
          : " Terminal   C-] editor   exit closes shell   Shift+PgUp history";
        s += "\033[" + std::to_string (state.rows + 1) + ";1H\033[2K\033[7m"
             + hint.substr (0, state.cols) + "\033[0m";
      }
    if (state.visible)
      s += "\033[" + std::to_string (state.y + 1) + ";" + std::to_string (state.x + 1)
           + "H\033[?25h";
#ifdef _WIN32
    if (!rev::win::write_all (GetStdHandle (STD_OUTPUT_HANDLE), s.data (), s.size ())) return 0;
#else
    size_t at = 0;
    while (at < s.size ())
      {
        ssize_t n = write (1, s.data () + at, s.size () - at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return 0;
        at += n;
      }
#endif
    shell->painted_offset = state.offset;
    emacs_vt_ack (vt);
    return 1;
  }
catch (...) { return 0; }
}
