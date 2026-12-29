# QLAll

Press space in Finder on an MKV, a README, a log, an NFO, a ZIP or an EPUB and
see what is inside, without opening anything. QLAll adds Quick Look previews
and Finder thumbnails for macOS 26 (Tahoe) for the file types the system
handles badly or not at all.

Everything is native: Swift, AppKit, TextKit and CoreGraphics, no WebKit.
Every preview uses the same small design system (`QLAllKit/Core/Design.swift`):
system fonts and colours, a 4-point spacing grid, one material header bar, so
it looks like part of macOS. Personal use: ad-hoc signed and not notarized.

## What it covers

| Group | Formats | Preview | Thumbnail |
|---|---|:---:|:---:|
| Video | mkv, webm, avi, wmv, flv, vob, m2t… (own FFmpeg build) | contact sheet | frame or cover art |
| Markdown | md, markdown, mdx, rmd, qmd… (GFM, Mermaid, local images) | ✓ | – |
| Code | ~200 extensions, configs, logs, CSV/TSV as a table; also the catch-all for unclaimed text | ✓ | – |
| NFO | nfo, diz (CP437 art, SAUCE) | ✓ | ✓ |
| Subtitles | srt, vtt, ass, ssa, sub, sbv, ttml, lrc | ✓ | – |
| Archive | zip, 7z, rar, tar.*, gz, bz2, xz, iso, pkg, deb, rpm, apk, whl, cbz, cbr… | ✓ | – |
| Torrent | torrent | ✓ | – |
| Books | epub, mobi, azw, azw3, prc | ✓ | MOBI/AZW cover (Books.app already draws EPUB covers) |

That is 11 app extensions: 8 preview and 3 thumbnail (NFO, Video, MOBI).

## Layout

```
App/              host app: exports the UTIs, carries the extensions;
                  AppIcon.icon is the Icon Composer icon (`make icon`)
Extensions/       one tiny shim per extension (Info.plist + a few lines)
QLAllKit/         every non-video renderer and parser (framework)
QLAllVideoKit/    video, statically linking Vendor/FFmpeg (framework)
Tests/            parser unit tests (malformed and hostile input)
Scripts/          FFmpeg build, install.sh for `make dist`
docs/             the UTI rule and the known-issues log (Hungarian)
```

The Xcode project is generated from `project.yml` by XcodeGen and is not
committed.

## Build and install

Requirements: macOS 26 on Apple Silicon, Xcode 26, and
`brew install xcodegen nasm meson ninja pkg-config`.

```bash
make bootstrap   # build the project's FFmpeg once (~5 min)
make test        # parser unit tests; builds no app, registers nothing
make build       # xcodegen + incremental Release build, ad-hoc signed
make install     # copy to /Applications, purge stale registrations, enable
make status      # which extensions are registered and enabled
make logs        # stream the extensions' logs
```

After a first install, enable the extensions in System Settings › General ›
Login Items & Extensions › Quick Look if they are not already on. `make dist`
packages the build as a zip with an `install.sh` for another Mac. `install`
and `dist` each delete the built app, so for both run
`make build install build dist`.

`make enable` (which `make install` runs) also disables Transmission's
Quick Look extension, which claims `.torrent` too.

## Testing a change

- Preview: `make preview F=path/to/file`
- Thumbnail: `make finder-test F=path/to/file`. It shows what Finder itself
  draws. `qlmanage -t` is not a substitute: it never calls third-party
  thumbnail extensions.

## Rules that are easy to break

- **Exported UTIs conform to `public.data` only.** Apple's own thumbnail
  extensions and the legacy system generators win against anything that
  conforms to `public.plain-text`, `public.movie` and the like, by priority
  rather than by specificity. Details: `docs/05-UTI-CATALOG.md` §0 and
  `docs/99-KNOWN-ISSUES.md`.
- **Never claim `public.data` in a thumbnail extension.** It would replace half
  of Finder's icons.
- **`.ts` is not claimed as video.** macOS maps it to MPEG-TS, but it is far
  more often TypeScript. The video preview sniffs the sync bytes instead
  (`TransportStreamGuard`).
- **An exported UTI is keyed on the extension alone.** Declaring `.mod` as
  MPEG video turned every `go.mod` into a video, so it is a Code type now.
  Check what else uses an extension before adding it to `App/Info.plist`.
- **An extension nobody declares never reaches an extension.** Its type is
  `dyn.*`, and Quick Look shows the generic view without asking, whatever the
  Code preview claims. To preview one, declare a type for it first.
- **Parse off the main actor.** Renderers build documents through
  `parseOffMain`. Every parser reads files someone else wrote, so every
  size, count and offset from a file is bounded or clamped.

## Docs

Both are in Hungarian. `docs/05-UTI-CATALOG.md` is the rule for which UTI an
extension may claim and how to measure one. `docs/99-KNOWN-ISSUES.md` records
the platform obstacles that were hit and their workarounds.

## Third-party

NFO previews and thumbnails use the bundled *More Perfect DOS VGA* font (free
for all use; terms in `QLAllKit/Resources/MorePerfectDOSVGA-LICENSE.txt`).
