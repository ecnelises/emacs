# macOS document icons

The bundle builder calls `catalog.py` before signing. It adds document
types ahead of the generic text entry, renders ICNS resources with
`xcrun swift`, and copies the Seti license. Rendering uses AppKit and
Core Text with a private copy of the MIT-licensed Seti UI font. It needs
no network access or system font installation.

Each row in `types.txt` has five pipe-separated fields.

1. Display name.
2. Space-separated extensions. The first is the stable icon filename key
   and the label at larger sizes. Aliases share that label.
3. Space-separated type identifiers. Use the canonical type first, then
   any other existing text identifiers. A dash generates a fallback
   identifier under the calling bundle identifier.
4. Seti glyph code without its leading E, or an equals sign and a short
   monogram. Shape overrides live in `render.swift`.
5. Six-digit RGB ink color.

The first non-system identifier gets an imported declaration with its
extension tags. System identifiers keep their system-defined tags.
Only add aliases that describe editable text. A type can represent more
than one suffix, and a suffix can resolve to different types. For example,
`.ts` may resolve to MPEG transport stream, `.el` to generic Lisp, and
`.pl` to Perl. Use `.prolog` for unambiguous Prolog samples. Bare names
such as Dockerfile and dotfiles without an extension may bypass the
mapping. A type declaration does not add syntax highlighting.

The app registers as an alternate editor. It never changes defaults or
sets custom icons on user files. Finder can prioritize content previews
and icons supplied by other applications. Test with an installed app
outside the temporary directory, turn off icon previews in a test folder,
and compare the file type and Open With selection in Get Info. A custom
icon applied to a sample tests rendering only.

Run the daily preset target `check-emacs-package` for bundle validation.
