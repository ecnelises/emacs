// SPDX-License-Identifier: GPL-3.0-or-later
// Standalone entry point. The editor and its extensions run in one Chez heap.
#include <cstdlib>
#include <filesystem>
#include <iostream>
#include <string_view>
#include <vector>
#include <unistd.h>
#ifdef __APPLE__
# include <mach-o/dyld.h>
#endif
#include "scheme.h"

namespace fs = std::filesystem;

static fs::path
executable (const char *argv0)
{
#ifdef __APPLE__
  uint32_t size = 0;
  _NSGetExecutablePath (nullptr, &size);
  std::vector<char> path (size);
  if (!_NSGetExecutablePath (path.data (), &size))
    return fs::canonical (path.data ());
#elif defined __linux__
  return fs::canonical ("/proc/self/exe");
#endif
  return fs::canonical (argv0);
}

static void
usage (std::ostream &out)
{
  out << "Usage: emacs [-nw | --gui | --batch] [-Q | --scheme-init=FILE] [--recover] [--] [FILE ...]\n"
         "       emacs --script FILE [ARG ...]\n"
         "  -nw, --tty   edit in the current terminal\n"
         "  --gui        open the Cocoa editor on macOS\n"
         "  --batch      read line-oriented Scheme editor commands from stdin\n"
         "  -Q           use the bundled profile only\n"
         "  --recover    reopen matching drafts\n";
}

int
main (int argc, const char **argv)
try
  {
    const auto exe = executable (argv[0]);
    auto dir = exe.parent_path ();
    const bool bundle = dir.filename () == "MacOS";
    const auto root = bundle ? dir.parent_path () / "Resources"
                             : dir / "share" / "chez-emacs";
#ifdef EMACS_DEFAULT_COCOA
    std::string mode = "gui";
#else
    std::string mode = bundle ? "gui" : "tty";
#endif
    const char *profile = nullptr;
    bool recover = false;
    std::vector<const char *> args {argv[0]};
    fs::path script;
    int i = 1;
    for (; i < argc; ++i)
      {
        const std::string_view opt = argv[i];
        if (opt == "--")
          { ++i; break; }
        if (opt == "--version")
          {
            std::cout << "Emacs 31.1 (Chez " VERSION ", " MACHINE_TYPE ")\n";
            return 0;
          }
        if (opt == "-h" || opt == "--help")
          { usage (std::cout); return 0; }
        if (opt == "--script" && i + 1 < argc)
          { script = fs::absolute (argv[++i]); ++i; break; }
        if (opt == "-nw" || opt == "--tty") mode = "tty";
        else if (opt == "--gui") mode = "gui";
        else if (opt == "--batch") mode = "native";
        else if (opt == "--recover") recover = true;
        else if (opt == "-Q") profile = "";
        else if (opt.starts_with ("--scheme-init=") && opt.size () > 14)
          profile = argv[i] + 14;
        else if (bundle && opt.starts_with ("-psn_")) continue;
        else if (!opt.starts_with ("-")) break;
        else
          {
            std::cerr << "Unrecognized option " << opt << '\n';
            usage (std::cerr);
            return 2;
          }
      }
    if (script.empty ())
      {
#ifndef __APPLE__
        if (mode == "gui")
          { std::cerr << "Cocoa requires macOS\n"; return 2; }
#endif
        if (recover && mode == "native")
          { std::cerr << "Recovery requires an interactive editor\n"; return 2; }
        if (profile)
          setenv ("CHEZ_EDITOR_PROFILE", *profile ? profile : (root / "init.ss").c_str (), 1);
        else if (!std::getenv ("CHEZ_EDITOR_PROFILE"))
          {
            const char *xdg = std::getenv ("XDG_CONFIG_HOME");
            const char *home = std::getenv ("HOME");
            if ((xdg && *xdg == '/') || home)
              {
                auto init = (xdg && *xdg == '/' ? fs::path (xdg) : fs::path (home) / ".config")
                            / "emacs" / "init.ss";
                if (fs::exists (init))
                  setenv ("CHEZ_EDITOR_PROFILE", init.c_str (), 1);
              }
          }
        setenv ("EMACS_CHEZ", exe.c_str (), 1);
        script = root / (mode + ".ss");
        args.push_back ("@embedded");
        if (recover) args.push_back ("--recover");
        if (mode != "native") args.push_back ("--");
      }
    args.insert (args.end (), argv + i, argv + argc);
    const auto petite = root / "petite.boot", boot = root / "chez.boot";
    if (!fs::is_regular_file (script) || !fs::is_regular_file (petite)
        || !fs::is_regular_file (boot))
      {
        std::cerr << "Missing script " << script << " or Chez boot images in " << root << '\n';
        return 1;
      }
    Sscheme_init (nullptr);
    Sregister_boot_file (petite.c_str ());
    Sregister_boot_file (boot.c_str ());
    Sbuild_heap (exe.c_str (), nullptr);
    const int result = Sscheme_script (script.c_str (), args.size (), args.data ());
    Sscheme_deinit ();
    return result;
  }
catch (const std::exception &e)
  {
    std::cerr << "emacs: " << e.what () << '\n';
    return 1;
  }
