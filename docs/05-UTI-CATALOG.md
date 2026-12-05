# 05 — UTI-szabály

> A rendszer **élő** állapotából kimérve (macOS 26.5.2, 2026-07).
> Újramérés: `swiftc /tmp/utidump.swift` — a snippet a `## Újramérés` szekcióban.

## ⭐ 0. A PROJEKT LEGFONTOSABB UTI-SZABÁLYA (2026-07-27, méréssel igazolva)

> **A saját exported UTI-nk KIZÁRÓLAG `public.data`-ra conformáljon.**
> És ha a macOS-nek MÁR van beépített (trusted/core) UTI-ja a kiterjesztésre,
> az a kiterjesztés véglegesen elveszett — sem preview, sem thumbnail nem átvehető.

Ez a szabály három független mérésből állt össze (részletek: `99-KNOWN-ISSUES.md`):

| # | Amit blokkol | Miért |
|---|---|---|
| **ISSUE-1/3** | **thumbnail** | Az Apple `.secure` ExtensionKit thumbnail extensionjei (`/System/Library/ExtensionKit/Extensions/*.appex`) **pont-prioritás** szerint nyernek, NEM UTI-specificitás szerint. Egy `public.plain-text`-re conformáló saját típus soha nem kap thumbnail-hívást. |
| **ISSUE-5** | **preview** | A `/System/Library/QuickLook/`-ban **19 aktív legacy `.qlgenerator`** van (a `.qlgenerator` API csak *harmadik fél* számára halott), és a legacy útvonal **elsőbbséget kap** a modern extension pont előtt. |
| **ISSUE-4** | **mindkettő** | Ha a rendszernek már van UTI-ja a kiterjesztésre (`public.mpeg-4`, `org.webmproject.webm`, `public.avi`…), a saját deklarációnk nem nyeri el — a `/tmp/utidump` megmutatja, melyik nyer. |

### Amire NEM szabad conformálni

**Apple `.secure` thumbnail extensionök claimjei:**

| Extension | Claimelt UTI-k |
|---|---|
| TextThumbnailExtension | `public.plain-text`, `public.rtf`, `com.apple.rtfd`, `com.apple.property-list`, `public.xml`, `public.json`, `org.oasis-open.opendocument.text` |
| AudiovisualThumbnailExtension | `public.audiovisual-content` |
| ImageThumbnailExtension | `public.image`, `public.svg-image`, `com.apple.live-photo(-bundle)` |
| OfficeThumbnailExtension | Word/Excel/PowerPoint + OOXML (22 UTI) + **`public.comma-separated-values-text`** |
| PackageThumbnailExtension | `com.apple.package` |
| FontThumbnailExtension | `public.font` |
| CalendarThumbnailExtension | `com.apple.ical.*` (5) |
| ContactThumbnailExtension | `public.vcard`, `com.apple.addressbook.person/.group` |
| ClippingsThumbnailExtension | `com.apple.finder.pictclipping`, `…textclipping` |

**Legacy `.qlgenerator` claimek (preview oldal):** `Text` → `public.plain-text`, `public.rtf`,
`com.apple.rtfd`, `com.apple.property-list`, `public.xml`, `public.json`,
`org.oasis-open.opendocument.text` · `Movie` → `public.movie`, `com.apple.tv.movpkg` ·
`Web` → `com.apple.webarchive`, `public.html`, `public.xhtml`, `public.svg-image` ·
`Audio` → `public.audio` · `Image` → `public.image` · `Package` → `com.apple.package` ·
`PDF` → `com.adobe.pdf` · `Office`, `Font`, `iCal`, `Contact`, `Clippings`, `Security`,
`StandardBundles`, `Icon`, `Illustrator`, `iWork`, `LivePhoto`, `LocPDF`.

### ⭐ A finomítás: a szabály SZŰKEBB mint hittük (mérve 2026-07-27)

A szabály tényleges alakja **nem** „ne conformálj semmire", hanem:

> **Ne conformálj arra a KONKRÉT UTI-ra, amit egy legacy `.qlgenerator` vagy egy
> Apple `.secure` ExtensionKit extension a listájában felsorol.** A conformance-lánc
> feljebbi (általánosabb) tagjai nem számítanak.

Három mérés igazolja:

| Mérés | Eredmény |
|---|---|
| **`.vtt`** → `org.w3.webvtt`, ami **csak `public.text`**-re conformál (nem a szűkebb `public.plain-text`-re) | ✅ `[subtitle.preview] rendered sample.vtt in 8 ms` — **a `public.text`-only conformance NEM blokkol** |
| **`.md`** → `net.daringfireball.markdown`, ami **conformál** `public.plain-text`-re | ✅ `[markdown.preview] rendered sample.md in 12 ms` — **a közvetlen, explicit claim a konkrét UTI-ra NYER** a legacy `Text.qlgenerator` ellen, ami csak az umbrellát (`public.plain-text`) claimeli |
| **`.mp4`** → `public.mpeg-4`, és a `Movie.qlgenerator` a `public.movie` umbrellát claimeli | ❌ nem nyerünk — még akkor sem, ha a `public.mpeg-4`-et **explicit** felvesszük (a preview appex `QLSupportedContentTypes`-át 16→35 típusra bővítettük, hiába) |

A `.md` és a `.mp4` közti különbség nem UTI-szintű: a `Movie.qlgenerator` a
`QLPreviewGenerationExtension`-nel együtt más, magasabb prioritású ágon fut az
audiovizuális tartalomra. Gyakorlati tanulság: **próbáld ki, ne feltételezd** —
a közvetlen claim gyakran nyer, és akkor nem kell saját UTI-t deklarálni.

**Sorrend amit követni kell egy új típusnál:**
1. `/tmp/utidump <ext>` → mi a jelenlegi UTI és mire conformál?
2. Ha nincs rá rendszer-UTI (`dyn.*`) → **saját exported UTI, `public.data`-only**. Biztos nyerés.
3. Ha van rendszer-UTI → **előbb próbáld közvetlenül claimelni** és mérd le
   (`qlmanage -p` a previewre, `make finder-test` a thumbnailre).
4. Csak ha veszítesz, és a nyereség megéri az árat → saját `public.data`-only UTI
   ugyanarra a kiterjesztésre (ez elveszi a típust a rendszertől).
5. Ha a rendszer-UTI **trusted/core** (`lsregister -dump` → `apple-internal core trusted`),
   a 4. lépés sem megy — az a kiterjesztés véglegesen elveszett (ISSUE-4).

### Csoportonkénti hatás

| Csoport | Helyzet |
|---|---|
| **Video** | 14 kiterjesztés saját UTI-val ✅ (`mkv mk3d divx m1v vob m2t nsv nuv wtv y4m amv vro tod rec`; a `mod` 2026-11-10-én kikerült, mert a `go.mod`-ot is videónak vette; azóta Code típus, `code.gomod` — 99 ISSUE-4), 23 rendszer-UTI-s ❌ (`mp4 mov m4v avi webm wmv flv rm mpg ogv mxf 3gp m2ts…`). Preview mindegyiken megy (a preview appex `public.movie`-ot is claimel), thumbnail csak a 14-en. |
| **Code** | ✅ **Megoldva, preview-ra nem is kellett trükk.** A 121 UTI-s claim (benne `public.source-code`, `public.plain-text`, `public.text`, `public.data`, `public.json`, `public.yaml`, `org.iso.sql`, `public.log`) **nyer**. A `dyn.*`-os kiterjesztésekre (`go rs cs kt scala lua ex hs zig sol svelte vue astro scss conf env tf nix graphql wasm gradle csproj podspec…) 39 saját `public.data`-only UTI. Thumbnail nincs. |
| **Markdown** | ✅ **Megoldva.** A `net.daringfireball.markdown` közvetlen claimje nyer (mérve). A `dyn.*`-os `mdown mdwn mkd mkdn mdx rmd qmd`-re 5 saját UTI. |
| **Subtitle** | ✅ **Megoldva.** 6 saját UTI (`srt ass/ssa sub sbv lrc ttml`) — mind elnyerve. A `.vtt` (`org.w3.webvtt`, Apple core) nem vehető át, de közvetlen claimmel **nyer**, mert csak `public.text`-re conformál. |
| **NFO** | ✅ **Megoldva**: `dev.local.qlall.nfo` csak `public.data`-ra conformál → preview + thumbnail is működik. |
| **Archive** | **NINCS** Apple claim archive típusokra → szabad ✅ (kivéve `com.apple.package`). |
| **EPUB** | Preview ✅ szabad (`org.idpf.epub-container` → `public.data` + `public.composite-content`). Thumbnail ❌ — nem a conformance miatt, hanem mert az **Apple Books** `com.apple.iBooksX.BooksThumbnail` ugyanazon a **publikus** ponton nyer (24:0 mérés, docs/99 ISSUE-8). |

### Az ár, amit vállalunk

Ha saját `public.data`-only UTI veszi át egy kiterjesztést:
- ❌ kiesik a szemantikus umbrella a Spotlight `kMDItemContentTypeTree`-ből (pl. a „Movies"
  smart folderek nem találják),
- ❌ a Finder „Kind" oszlopa a mi leírásunkat mutatja,
- ❌ a default alkalmazás-hozzárendelés resetelődhet (egyszer újra be kell állítani),
- ✅ cserébe a thumbnail és a preview a miénk.

A Video csoportnál a felhasználó ezt kifejezetten vállalta („minden videó formátum").

## Újramérés

```swift
// /tmp/utidump.swift  —  swiftc -O /tmp/utidump.swift -o /tmp/utidump
import Foundation
import UniformTypeIdentifiers
for e in CommandLine.arguments.dropFirst() {
    if let t = UTType(filenameExtension: String(e)) {
        let dyn = t.identifier.hasPrefix("dyn.") ? "  DYN" : ""
        let sup = t.supertypes.map(\.identifier).filter { !$0.hasPrefix("dyn.") }
        print("\(e)\t\(t.identifier)\t[\(sup.joined(separator: ","))]\(dyn)")
    } else { print("\(e)\t<none>") }
}
```

Használat: `/tmp/utidump go rs kt swift ts md srt`

`dyn.*` dekódolás (base32 ábécé `abcdefghkmnpqrstuvwxyz0123456789`, a vezető `a` levágva) —
`?0=6:1=<ext>` a filename-extension tag class.
