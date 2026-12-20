// SPDX-License-Identifier: GPL-3.0-or-later
// Framed stdin/stdout.  ER1 and ER2 operate on one file.  The opt-in
// ER3 workspace supports sequential document and navigation requests.
// Explicit builds and read-only Git queries use a separate --job process.
#include "blake3.h"
#include "buffer.hpp"
#include <optional>
#include <stdexcept>
#include "remote-save.h"

#include <algorithm>
#include <array>
#include <cerrno>
#include <charconv>
#include <chrono>
#include <csignal>
#include <sys/wait.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>
#include <fcntl.h>
#include <string>
#include <memory>
#include <new>
#include <poll.h>
#include <string_view>
#include <unistd.h>

namespace {
constexpr off_t page_size = EMACS_ROPE_BLOCK_BYTES;
constexpr size_t max_query = 4096;
enum Status { ok, protocol, inaccessible, not_regular, changed, invalid_utf8,
              io_error, out_of_range, stale_edit, invalid_edit, save_refused, save_failed };

bool
parse (const char *line, std::string_view prefix, off_t &value)
{
  std::string_view input (line);
  if (!input.starts_with (prefix) || !input.ends_with ('\n'))
    return false;
  input.remove_prefix (prefix.size ());
  input.remove_suffix (1);
  const char *end = input.data () + input.size ();
  auto result = std::from_chars (input.data (), end, value);
  return result.ec == std::errc {} && result.ptr == end && value >= 0;
}

// Consume exactly one unsigned decimal field, even in a binary payload.
bool
field (std::string_view &input, auto &value, char delimiter)
{
  auto end = input.data () + input.size ();
  auto result = std::from_chars (input.data (), end, value);
  if (result.ec != std::errc {} || result.ptr == end || *result.ptr != delimiter)
    return false;
  input.remove_prefix (result.ptr - input.data () + 1);
  return true;
}

// Keep read-ahead visible to the event loop.  stdio can hide a complete
// request from poll, or block on a partial line while the file changes.
class Requests
{
  char buffer[1024];
  size_t pos = 0, used = 0;

public:
  enum Format { header, filename, payload, command };
  Status read_frame (char *dest, size_t limit, Format format,
                     const RemoteWatch *watch = nullptr)
  {
    for (size_t i = 0; i < limit; ++i)
      {
        while (pos == used)
          {
            if (watch)
              switch (watch->wait ())
                {
                case RemoteWatch::failure: return io_error;
                case RemoteWatch::invalidated: return changed;
                case RemoteWatch::recheck:
                  if (!watch->matches ())
                    return changed;
                  continue;
                case RemoteWatch::input: break;
                }
            ssize_t n = read (STDIN_FILENO, buffer, sizeof buffer);
            if (n < 0 && errno == EINTR)
              continue;
            if (n < 0)
              return io_error;
            if (!n)
              {
                dest[0] = 0;
                return !i && (format == command || (watch && format == header))
                  ? ok : protocol;
              }
            pos = 0;
            used = n;
          }
        dest[i] = buffer[pos++];
        if (format != payload && dest[i] == 0)
          return protocol;
        if ((format == header || format == command) && dest[i] == '\n')
          {
            dest[i + 1] = 0;
            return ok;
          }
      }
    dest[limit] = 0;
    return format == header || format == command ? protocol : ok;
  }
};

// One private branch per helper.  Reading a page starts a new base,
// including on a SAME reply.  Revisions never repeat within this pipe.
class PageBranch
{
  static constexpr size_t capacity = EMACS_PAGE_DRAFT_BYTES;
  std::optional<emacs::text::Buffer> buffer;
  off_t first = 0, last = 0;
  bool edited = false;

public:
  void reset (const unsigned char *data, size_t count, off_t offset)
  {
    std::string_view text (reinterpret_cast<const char *> (data), count);
    if (buffer)
      buffer->reset (text);
    else
      buffer.emplace (text, 0);
    first = offset;
    last = offset + count;
    edited = false;
  }

  Status save (std::string_view request, int fd, const char *path,
               const struct stat &st, const RemoteWatch &watch) const
  {
    if (!edited)
      return stale_edit;
    auto snapshot = buffer->snapshot ();
    unsigned long long revision = snapshot.revision ();
    char digest[65], expected[112];
    snapshot.text ().digest (digest);
    std::snprintf (expected, sizeof expected, "S %s %llu\n", digest, revision);
    if (request != expected)
      return stale_edit;
    using emacs_stage::Save;
    switch (emacs_stage::replace_range (fd, path, st, watch, first, last,
                                       snapshot.text ()))
      {
      case Save::conflict: return changed;
      case Save::refused: return save_refused;
      case Save::failed: return save_failed;
      case Save::saved:
        if (std::printf ("SAVED %llu %s\n", revision, digest) < 0
            || std::fflush (stdout) != 0)
          return io_error;
        return ok;
      }
    return io_error;
  }

  Status edit (std::string_view request, Requests &requests, const RemoteWatch &watch)
  {
    if (!request.starts_with ("E ") || request.size () < 75 || request[66] != ' ')
      return protocol;
    auto known = request.substr (2, 64);
    request.remove_prefix (67);
    unsigned long long expected;
    if (!field (request, expected, ' '))
      return protocol;
    bool batch = request.starts_with ("B ");
    size_t start = 0, end = 0, count, ranges = 1;
    if (batch)
      {
        request.remove_prefix (2);
        if (!field (request, ranges, ' ') || ranges < 2 || ranges > 512)
          return protocol;
      }
    else if (!field (request, start, ' ') || !field (request, end, ' '))
      return protocol;
    if (!field (request, count, '\n') || !request.empty () || count > capacity)
      return protocol;
    if (!buffer || expected != buffer->snapshot ().revision ())
      return stale_edit;
    auto snapshot = buffer->snapshot ();
    char digest[65];
    snapshot.text ().digest (digest);
    if (known != digest)
      return stale_edit;

    std::unique_ptr<char[]> body (new (std::nothrow) char[count + 1]);
    if (!body)
      return io_error;
    auto status = requests.read_frame (body.get (), count, Requests::payload, &watch);
    if (status != ok)
      return status;
    if (!watch.matches ())
      return changed;
    emacs::text::Transaction tx (snapshot);
    std::string_view input (body.get (), count);
    for (size_t i = 0; i < ranges; ++i)
      {
        size_t n = count;
        if (batch && (!field (input, start, ' ') || !field (input, end, ' ')
                      || !field (input, n, '\n') || n > input.size ()))
          return protocol;
        tx.replace (start, end, input.substr (0, n));
        input.remove_prefix (n);
      }
    if (!input.empty ())
      return protocol;
    if (buffer->commit (tx, capacity) != emacs::text::Result::committed)
      return invalid_edit;
    auto next = buffer->snapshot ();
    next.text ().digest (digest);
    if (!watch.matches ())
      return changed;
    edited = true;
    unsigned long long revision = next.revision ();
    if (std::printf ("EDIT %llu %s\n", revision, digest) < 0
        || std::fflush (stdout) != 0)
      return io_error;
    return ok;
  }
};

// A prefix table carries partial matches across pread boundaries.  Reuse
// the page buffer so search space is independent of the file size.
Status
find_literal (int fd, off_t size, off_t from, std::string_view needle,
              unsigned char *data, const RemoteWatch &watch, bool backward, off_t &hit)
{
  std::array<size_t, max_query> prefix;
  prefix[0] = 0;
  for (size_t i = 1, k = 0; i < needle.size (); ++i)
    {
      while (k && needle[i] != needle[k])
        k = prefix[k - 1];
      if (needle[i] == needle[k])
        ++k;
      prefix[i] = k;
    }

  size_t matched = 0;
  while (backward ? from > 0 : from < size)
    {
      if (!watch.matches ())
        return changed;
      // A closed output pipe cancels a long scan even with no results.
      pollfd output {STDOUT_FILENO, POLLOUT, 0};
      if (poll (&output, 1, 0) > 0
          && (output.revents & (POLLHUP | POLLERR | POLLNVAL)))
        return io_error;
      auto want = std::min<off_t> (backward ? from : size - from,
                                   EMACS_PAGE_RANGE_MAX * page_size);
      off_t base = backward ? from - want : from;
      // Short reads must still cover the high end of a backward block.
      for (off_t done = 0; done < want; )
        {
          ssize_t n = pread (fd, data + done, want - done, base + done);
          if (n < 0 && errno == EINTR)
            continue;
          if (n <= 0)
            return n ? io_error : changed;
          done += n;
        }
      if (backward)
        std::reverse (data, data + want);
      std::string_view chunk (reinterpret_cast<const char *> (data), want);
      for (size_t i = 0; i < chunk.size (); ++i)
        {
          if (!matched)
            {
              i = chunk.find (needle.front (), i);
              if (i == chunk.npos)
                break;
            }
          while (matched && chunk[i] != needle[matched])
            matched = prefix[matched - 1];
          if (chunk[i] == needle[matched] && ++matched == needle.size ())
            {
              auto consumed = static_cast<off_t> (i + 1);
              hit = backward ? from - consumed
                             : from + consumed - static_cast<off_t> (matched);
              return ok;
            }
        }
      from = backward ? base : from + want;
    }
  return watch.matches () ? ok : changed;
}

// Offsets are relative to the validated UTF-8 range, never the file.
// Match a fixed prefix and a suffix displaced by the file size change.
// Hash each candidate once.  At most nine split points need comparison.
struct ReusePlan
{
  struct Span { int start = -1, length = 0; };
  using Slots = std::array<Span, EMACS_PAGE_RANGE_MAX>;
  Slots fixed {}, shifted {}, chosen {};
  int saved = 0;
  bool moved = false;

  void select (int width)
  {
    for (int split = width; split >= 0; --split)
      {
        Slots trial {};
        int total = 0, end = 0;
        for (int i = 0; i < width; ++i)
          {
            Span s = i < split ? fixed[i] : shifted[i];
            if (s.start < end)
              continue;
            trial[i] = s;
            end = s.start + s.length;
            total += s.length;
          }
        if (total > saved)
          {
            chosen = trial;
            saved = total;
            moved = split < width;
          }
      }
  }

  Status send (const unsigned char *bytes, int count, off_t page, off_t size,
               off_t start, int width, const int *lengths, int pages) const
  {
    char digest[65];
    emacs_blake3_hex (bytes, count, digest);
    if (std::printf ("%s %lld %lld %lld %d %s", moved ? "MOVE" : "PART",
                     (long long) page, (long long) size, (long long) start,
                     count, digest) < 0)
      return io_error;
    for (int i = 0; i < (moved ? width : pages); ++i)
      {
        int value = moved ? chosen[i].start : lengths[i];
        if (std::printf (" %d", value) < 0)
          return io_error;
      }
    if (std::putchar ('\n') == EOF)
      return io_error;
    int pos = 0;
    for (Span s : chosen)
      if (s.start >= 0)
        {
          size_t gap = s.start - pos;
          if (gap && std::fwrite (bytes + pos, 1, gap, stdout) != gap)
            return io_error;
          pos = s.start + s.length;
        }
    size_t tail = count - pos;
    if ((tail && std::fwrite (bytes + pos, 1, tail, stdout) != tail)
        || std::fflush (stdout) != 0)
      return io_error;
    return ok;
  }
};

// Both the single-file range protocol and the workspace stream use
// identical UTF-8 rounding.  At most three bytes precede the range.
size_t
scalar_start (const unsigned char *data, off_t base, off_t size, off_t pos)
{
  size_t i = pos - base;
  if (pos != size)
    while (i && (data[i] & 0xc0) == 0x80)
      --i;
  return i;
}

Status
read_window (int fd, unsigned char *data, const RemoteWatch &watch,
             off_t base, off_t size, off_t start, off_t end,
             size_t &first, size_t &last)
{
  const size_t need = end - base + (end < size);
  for (size_t done = 0; done < need; )
    {
      ssize_t n = pread (fd, data + done, need - done, base + done);
      if (n < 0 && errno == EINTR)
        continue;
      if (n <= 0)
        return n ? io_error : changed;
      done += n;
    }
  if (!watch.matches ())
    return changed;
  first = scalar_start (data, base, size, start);
  last = scalar_start (data, base, size, end);
  if (end - base - (off_t) last > 3 || last < first || (size && first == last))
    return invalid_utf8;
  return ok;
}

Status
serve (int fd, const char *path, Requests &requests, bool editable)
{
  struct stat st;
  if (fstat (fd, &st) != 0)
    return inaccessible;
  if (!S_ISREG (st.st_mode) || st.st_size < 0)
    return not_regular;
  const off_t size = st.st_size;
  RemoteWatch watch (fd, path, st);
  std::unique_ptr<PageBranch> branch (new (std::nothrow) PageBranch);
  constexpr size_t max_bytes = EMACS_PAGE_RANGE_MAX * page_size;
  std::unique_ptr<unsigned char[]> data (new (std::nothrow) unsigned char[max_bytes + 4]);
  if (!branch || !data)
    return io_error;
  char line[112];
  for (;;)
    {
      Status status = requests.read_frame (line, sizeof line - 1, Requests::header, &watch);
      if (status != ok || !line[0])
        return status;
      if (line[0] == 'S')
        return editable ? branch->save (line, fd, path, st, watch) : save_refused;
      if (line[0] == 'E')
        {
          status = branch->edit (line, requests, watch);
          if (status != ok)
            return status;
          continue;
        }
      off_t page, width = 1, hit = -1;
      std::string_view known;
      char hashes[64 * EMACS_PAGE_RANGE_MAX + 1];
      bool shift = line[0] == 'J';
      bool delta = shift || line[0] == 'D';
      off_t previous = size;
      if (line[0] == 'F' || line[0] == 'R')
        {
          bool backward = line[0] == 'R';
          std::string_view request (line);
          if (request[1] != ' ')
            return protocol;
          request.remove_prefix (2);
          off_t from;
          char needle[max_query + 1];
          size_t length;
          if (!field (request, width, ' ') || width < 1 || width > EMACS_PAGE_RANGE_MAX
              || !field (request, from, ' ') || from < 0 || from > size
              || !field (request, length, '\n') || !request.empty ()
              || !length || length >= sizeof needle)
            return protocol;
          status = requests.read_frame (needle, length, Requests::payload, &watch);
          if (status != ok)
            return status;
          if (!emacs_utf8_valid (reinterpret_cast<unsigned char *> (needle), length))
            return invalid_utf8;
          if (backward)
            std::reverse (needle, needle + length);
          status = find_literal (fd, size, from, {needle, length}, data.get (),
                                 watch, backward, hit);
          if (status != ok)
            return status;
          if (hit < 0)
            {
              if (std::puts ("MISS") < 0 || std::fflush (stdout) != 0)
                return io_error;
              continue;
            }
          page = hit / page_size;
          if (hit % page_size + static_cast<off_t> (length) > page_size)
            width = std::max<off_t> (width, 2);
        }
      else if (delta)
        {
          std::string_view request (line);
          if (request[1] != ' ')
            return protocol;
          request.remove_prefix (2);
          if (!field (request, width, ' ') || width < 2 || width > EMACS_PAGE_RANGE_MAX
              || (shift && (!field (request, previous, ' ') || previous < 0))
              || !parse (request.data (), "", page))
            return protocol;
          status = requests.read_frame (hashes, width * 64, Requests::payload, &watch);
          if (status != ok)
            return status;
          for (int i = 0; i < width; ++i)
            {
              std::string_view hash (hashes + 64 * i, 64);
              if (hash.find_first_not_of ("0123456789abcdef") != hash.npos
                  && hash.find_first_not_of ('-') != hash.npos)
                return protocol;
            }
        }
      else if (line[0] == 'C' || line[0] == 'W')
        {
          std::string_view request (line);
          if (request.starts_with ("C ") && request.size () >= 69 && request[66] == ' ')
            {
              known = request.substr (2, 64);
              if (known.find_first_not_of ("0123456789abcdef") != known.npos)
                return protocol;
              request.remove_prefix (67);
            }
          else if (request.starts_with ("W "))
            request.remove_prefix (2);
          else
            return protocol;
          // C digest page remains the single-page form.
          if (known.empty () || request.contains (' '))
            {
              if (request.size () < 4 || request[1] != ' '
                  || request[0] < '1' || request[0] > '0' + EMACS_PAGE_RANGE_MAX)
                return protocol;
              width = request[0] - '0';
              request.remove_prefix (2);
            }
          if (!parse (request.data (), "", page))
            return protocol;
        }
      else if (!parse (line, "P ", page))
        return protocol;
      if (page > (size ? (size - 1) / page_size : 0))
        return out_of_range;
      if (!watch.matches ())
        return changed;

      // Round each interior page boundary down to the start of its
      // scalar.  Adjacent requests agree even when served out of order.
      const off_t start = page * page_size;
      const off_t end = start + std::min (size - start, width * page_size);
      const off_t base = std::max<off_t> (0, start - 3);
      size_t first, last;
      status = read_window (fd, data.get (), watch, base, size, start, end, first, last);
      if (status != ok)
        return status;
      auto boundary = [&] (off_t pos) {
        return scalar_start (data.get (), base, size, pos);
      };
      size_t count = last - first;
      branch->reset (data.get () + first, count, base + first);
      if (delta && count)
        {
          ReusePlan plan;
          auto matches = [&] (int slot, size_t from, size_t to) {
            char digest[65];
            emacs_blake3_hex (data.get () + from, to - from, digest);
            return std::string_view (hashes + slot * 64, 64) == digest;
          };
          int lengths[EMACS_PAGE_RANGE_MAX], pages = 0;
          for (size_t pos = first; pos < last; )
            {
              off_t next = start + std::min (end - start, (pages + 1) * page_size);
              size_t stop = boundary (next);
              int length = stop - pos;
              bool match = matches (pages, pos, stop);
              if (match)
                plan.fixed[pages] = {int (pos - first), length};
              lengths[pages++] = match ? -length : length;
              pos = stop;
            }
          // Bound the displacement before adding it to any offsets.
          // Work relative to base even when the file size approaches OFF_MAX.
          off_t displacement = size - previous;
          if (displacement && std::abs (displacement) < width * page_size)
            for (int i = 0; i < width; ++i)
              {
                off_t at = (start - base) + i * page_size + displacement;
                if (at < 0 || at >= end - base)
                  continue;
                size_t from = boundary (base + at);
                size_t to = boundary (base + std::min (at + page_size, end - base));
                if (from >= first && from < to && to <= last && matches (i, from, to))
                  plan.shifted[i] = {int (from - first), int (to - from)};
              }
          plan.select (width);
          if (plan.saved)
            {
              status = plan.send (data.get () + first, count, page, size, base + first,
                                  width, lengths, pages);
              if (status != ok)
                return status;
              continue;
            }
        }
      bool same = false;
      if (!known.empty ())
        {
          char digest[65];
          emacs_blake3_hex (data.get () + first, count, digest);
          same = known == digest;
        }
      if (hit >= 0 && std::printf ("HIT %lld\n", (long long) hit) < 0)
        return io_error;
      if (std::printf ("%s %lld %lld %lld %zu\n", same ? "SAME" : "ER1",
                       (long long) page, (long long) size,
                       (long long) (base + first), count) < 0
          || (!same && std::fwrite (data.get () + first, 1, count, stdout) != count)
          || std::fflush (stdout) != 0)
        return io_error;
    }
}

#include "remote-workspace.h"
}

int
main (int argc, char **argv)
{
  char line[64], path[16385];
  Requests requests;
  bool jobs = argc == 2 && std::strcmp (argv[1], "--job") == 0;
  if (jobs || (argc == 2 && std::strcmp (argv[1], "--workspace") == 0))
    {
      try { return workspace (requests, jobs); }
      catch (const std::exception &) { return io_error; }
    }
  off_t length;
  bool editable = argc == 2 && std::strcmp (argv[1], "--edit") == 0;
  if (argc != 2 || (!editable && std::strcmp (argv[1], "--stdio") != 0)
      || requests.read_frame (line, sizeof line - 1, Requests::header) != ok)
    return protocol;
  bool capabilities = parse (line, "ER2 ", length);
  if ((!capabilities && !parse (line, "ER1 ", length))
      || !length || length >= (off_t) sizeof path
      || requests.read_frame (path, length, Requests::filename) != ok
      || path[0] != '/'
      || !emacs_utf8_valid (reinterpret_cast<unsigned char *> (path), length))
    return protocol;
  int fd = open (path, O_RDONLY | O_NONBLOCK | O_NOCTTY | O_CLOEXEC);
  if (fd < 0)
    return inaccessible;
  // ER2 adds a single capability line to the first response.  Keep
  // ER1 output byte-for-byte compatible with existing clients.
  Status result = ok;
  if (capabilities
      && std::printf ("CAPS 2 batch find reverse delta shift%s\n", editable ? " save" : "") < 0)
    result = io_error;
  else
    try
      {
        result = serve (fd, path, requests, editable);
      }
    catch (const std::invalid_argument &)
      {
        result = invalid_utf8;
      }
    catch (const std::exception &)
      {
        result = io_error;
      }
  close (fd);
  return result;
}
