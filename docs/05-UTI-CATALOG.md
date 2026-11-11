# 05 — UTI katalógus (szűkített scope)

> A rendszer **élő** állapotából kimérve: macOS 26.5.2, 2026-07-26,
> a telepített Unfold.app / VidPreview.app / BookPreview / QuickNFO UTI-regisztrációival együtt.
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
| **Code** | ✅ **Megoldva, preview-ra nem is kellett trükk.** A 116 UTI-s claim (benne `public.source-code`, `public.plain-text`, `public.text`, `public.data`, `public.json`, `public.yaml`, `org.iso.sql`, `public.log`) **nyer**. A `dyn.*`-os kiterjesztésekre (`go rs cs kt scala lua ex hs zig sol svelte vue astro scss conf env tf nix graphql wasm gradle csproj podspec…) 33 saját `public.data`-only UTI. Thumbnail nincs (§0.2 a 06-ban). |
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

## Scope — a 8 csoport

A felhasználó döntése: *„minden fájlt se kell lefedni, csak amiket használok"*.

| # | Csoport | Formátumok | Preview | Thumbnail |
|---|---|---|---|---|
| 1 | **Video** | mkv, mp4, mov, avi, webm, m4v, ts, wmv, flv… | player + metainfó | frame / cover art |
| 2 | **Markdown** | md, markdown, mdx, rmd, qmd, mkd… | natív rich text | renderelt első oldal |
| 3 | **Code** | ~120 kódfájl + config (json, yaml, toml…) | syntax highlight | első ~40 sor |
| 4 | **NFO** | nfo, diz, asc, ans | CP437 monospace | CP437 első sorok |
| 5 | **Subtitle** | srt, vtt, ass, ssa, sub, sbv, smi, ttml, lrc | cue-tábla | első cue-k |
| 6 | **Archive** | zip, 7z, rar, tar.*, gz, bz2, xz, iso, pkg, cbz, cbr… | fa-nézet | fa-nézet / comic borító |
| 7 | **EPUB** | epub, fb2 | fejezetek + TOC | **borítókép** |

> **🔄 2026-07-27 — a scope bővült.** A felhasználó letörli a többi QuickLook appot
> (Unfold, Book Preview), így felszabadul `srt ass ssa sbv sub lrc ttml rar cbz cbr
> tex latex ltx bib mobi azw azw3 prc`. Új csoportok: **Torrent** (visszakerült),
> **Tabular** (CSV/TSV), **MOBI**. Részletek: `08-CONTINUATION-PLAN.md`.
> ⚠️ Az alábbi UTI-mérések a **bővítés előtti** állapotot rögzítik — újraindítás
> után újra kell mérni (`/tmp/utidump`), mert a felszabadult kiterjesztések
> `dyn.*`-ra esnek vissza, és a saját UTI-nknak arra is conformálnia kell.

---

## ⚠️ 1. A LEGFONTOSABB CSAPDA: `.ts` = MPEG-2 Transport Stream

```
ts   →  public.mpeg-2-transport-stream   [public.movie, public.audiovisual-content]
```

**A macOS a TypeScript fájlokat videónak látja.** Nincs UTI-szintű megoldás — ugyanaz
a UTI a `.ts` videó és a `.ts` TypeScript fájl.

Következmény és döntés:

- A **Code** csoport **NE** claimelje a `public.mpeg-2-transport-stream`-et.
- A **Video** csoport claimelje (a VidPreview is claimeli), de a
  `preparePreviewOfFile` elején **tartalom-szimatolás** kell:
  ha az első 188 bájt nem TS sync byte (`0x47`) mintázat, hanem érvényes UTF-8 szöveg,
  akkor a Video renderer **átdelegál a Code rendererre** (közös frameworkben triviális).
- Ugyanez a thumbnailben is.

### Hasonló ütköző kiterjesztések (a rendszer másra képezi le)

| Ext | Amit a user gondol | Amit a macOS ad | Kezelés |
|---|---|---|---|
| `ts` | TypeScript | `public.mpeg-2-transport-stream` | tartalom-szimat (fent) |
| `r` | R nyelv | `com.apple.rez-source` (Rez) | ok, mindkettő szöveg → Code |
| `fs` | F# | `org.khronos.glsl.fragment-shader` | ok, mindkettő szöveg → Code |
| `exs` | Elixir script | `com.apple.logic.exs` (Logic sampler!) | **bináris** — Code ne claimelje, csak `dyn` |
| `cfg` | INI-szerű config | `public.toml` | ok, Code claimeli a `public.toml`-t |
| `sub` | felirat | `gg.flew.unfold.subtitle-sub` | ok |
| `asc` | ASCII art | `com.nle.nfo` | ok, NFO csoport |

---

## 2. Három mechanizmus a UTI-lefedéshez

### (a) Igazi, rendszer-ismert UTI → egyszerűen listázd
`QLSupportedContentTypes`-be beírod, kész. Pl. `public.swift-source`, `public.zip-archive`.

### (b) Más app UTI-ja → **azt is listázd**
Az Unfold már „elfoglalt" sok kiterjesztést. Pl. `srt` → `gg.flew.unfold.subtitle-srt`.
Ezt a UTI stringet **be kell írni a mi `QLSupportedContentTypes`-unkba** — pontosan ezt
teszi az Unfold is a Typora/iA Writer/RStudio UTI-jaival.

> ⚠️ **De ez törékeny**: ha a user eltávolítja az Unfoldot, a UTI eltűnik és a fájl
> `dyn.*`-ra esik vissza. Ezért **mindig** kell mellé (c) is.

### (c) Ismeretlen kiterjesztés → saját UTI ami a `dyn.*`-ra conformál
A host app `UTImportedTypeDeclarations`-jában:

```xml
<dict>
  <key>UTTypeIdentifier</key>      <string>dev.local.qlall.code.go</string>
  <key>UTTypeDescription</key>     <string>Go Source</string>
  <key>UTTypeConformsTo</key>
  <array>
    <string>dyn.ah62d4rv4ge80s52</string>   <!-- ← a "go" szintetikus UTI-ja -->
    <string>public.source-code</string>
    <string>public.plain-text</string>
  </array>
  <key>UTTypeTagSpecification</key>
  <dict>
    <key>public.filename-extension</key> <array><string>go</string></array>
  </dict>
</dict>
```

A **`dyn.*`-ra conformálás** az a trükk, amitől az igazi UTI „felszívja" a szintetikusat.
Emellé a `dyn.*` stringet **közvetlenül is** beírjuk a `QLSupportedContentTypes`-ba (belt & braces).

### (d) Kiterjesztés nélküli fájlok (`Makefile`, `Dockerfile`, `.env`, `.gitignore`)
UTI-val **nem kifejezhető**. Két lépés:
1. Odajutni: a Code preview extension claimelje a `public.plain-text` + `public.data`-t
   (lásd lent a catch-all szekciót).
2. Nyelvet választani: **basename → nyelv tábla** a shared frameworkben (Unfold is így teszi).

---

## 3. Mért UTI-táblák csoportonként

Jelölés: 🟢 igazi rendszer-UTI · 🟠 másik app UTI-ja (törékeny) · 🔴 csak `dyn.*` (saját deklaráció kell)

### 1. Video

**Ne írd újra.** A teljes ~150 UTI-s, kommentált lista MIT licenc alatt itt van:
```
VidPreview/VidPreviewQuickLook/Info.plist  →  NSExtension.NSExtensionAttributes.QLSupportedContentTypes
```
Kinyerés:
```bash
plutil -extract NSExtension.NSExtensionAttributes.QLSupportedContentTypes json -o - \
  VidPreview/VidPreviewQuickLook/Info.plist | jq -r '.[]'
```
Csoportosítás: `public.movie` (catch-all) + core movie types + QLVideo/Perian + VLC (26) +
MPlayerX + NicePlayer + Blu-ray Player + mpv + Media Inspector + IINA (18) + Infuse (23).

Kulcs UTI-k: 🟢 `public.movie`, `public.avi`, `public.mpeg-4`, `com.apple.quicktime-movie`,
`org.matroska.mkv`, `org.webmproject.webm`, `com.microsoft.windows-media-wmv`,
`com.adobe.flash.video`, `public.mpeg-2-transport-stream` (⚠️ lásd §1).

### 2. Markdown

| Ext | UTI | |
|---|---|---|
| `md`, `markdown` | `net.daringfireball.markdown` | 🟢 |
| `mdown` | `dyn.ah62d4rv4ge8043dts71a` | 🔴 |
| `mkd` | `dyn.ah62d4rv4ge80445e` | 🔴 |
| `mkdn` | `dyn.ah62d4rv4ge80445er2` | 🔴 |
| `mdwn` | `dyn.ah62d4rv4ge8043d1r2` | 🔴 |
| `mdx` | `dyn.ah62d4rv4ge8043d2` | 🔴 |
| `rmd` | `dyn.ah62d4rv4ge81e5pe` | 🔴 |
| `qmd` | `dyn.ah62d4rv4ge81c5pe` | 🔴 |
| `mmd` | `dyn.ah62d4rv4ge8045pe` | 🔴 |
| `mermaid` | `dyn.ah62d4rv4ge8043pwrzu0w3a` | 🔴 |

Érdemes még listázni (más markdown-appok UTI-jai, hogy nyerjünk ha telepítve vannak):
`public.markdown`, `net.ia.markdown`, `io.typora.markdown`, `com.rstudio.rmarkdown`,
`org.quarto.qmarkdown`, `org.textbundle.package`.

### 3. Code — 🟢 igazi UTI-val (ezeket csak listázni kell)

```
public.source-code          ← umbrella, sok nyelv conformál rá
public.script  public.shell-script  public.bash-script  public.zsh-script
public.csh-script  public.ksh-script  public.tcsh-script  public.perl-script
public.python-script  public.ruby-script  public.php-script
public.swift-source  public.objective-c-source  public.objective-c-plus-plus-source
public.c-source  public.c-header  public.c-plus-plus-source  public.c-plus-plus-header
com.sun.java-source  com.microsoft.typescript  com.netscape.javascript-source
org.dartlang.dart  org.julialang.julia  org.iso.sql  com.oracle.sql
public.protobuf-source  org.khronos.glsl-source  org.khronos.glsl.fragment-shader
org.khronos.glsl.vertex-shader  com.apple.rez-source
public.json  org.json5.json5  org.json.jsonc  org.jsonlines.jsonl
public.yaml  public.toml  com.microsoft.ini  public.properties
public.xml  public.html  public.css  public.xml.xsd
com.apple.property-list  com.apple.xml-property-list
com.apple.dt.document.ascii-property-list
com.apple.xcode.entitlements-property-list  com.apple.mobileconfig
com.apple.applescript.text  com.apple.terminal.shell-script
com.apple.xcode.strings-text
public.log  com.apple.log              ← ⭐ log fájlok
org.iso.sql  com.oracle.sql            ← ⭐ SQL
public.patch-file  public.make-source
public.comma-separated-values-text  public.tab-separated-values-text
public.plain-text  public.text  public.utf8-plain-text
```

### 3a-bis. Code — SQL és LOG (explicit felhasználói kérés: „sql meg log fájloknál is legyen syntax highlight")

| Ext | UTI | |
|---|---|---|
| `sql` | `org.iso.sql` | 🟢 |
| | + `com.oracle.sql`, `com.barebones.bbedit.sql-source`, `com.sequel-ace.sequel-ace.sql`, `com.sequelpro.sequelpro.sql`, `org.n8gray.structured-query-language-source` | 🟠 (más SQL-appok) |
| `ddl` | `dyn.ah62d4rv4ge80k3dq` | 🔴 |
| `psql` | `dyn.ah62d4rv4ge81a65vru` | 🔴 |
| `pgsql` | `dyn.ah62d4rv4ge81a35xsf0a` | 🔴 |
| `mysql` | `dyn.ah62d4rv4ge8048pxsf0a` | 🔴 |
| `sqlite` | `dyn.ah62d4rv4ge81g6pqrf4gn` | 🔴 |
| **`log`** | `com.apple.log` | 🟢 |
| | **`public.log`** ← umbrella, a `com.apple.log` erre conformál | 🟢 |
| `out` | `gg.flew.unfold.plain-output-log` | 🟠 |
| `err` | `gg.flew.unfold.plain-error-log` | 🟠 |
| `trace` | `dyn.ah62d4rv4ge81k6xbqrwu` | 🔴 |
| `syslog` | `dyn.ah62d4rv4ge81g8pxrv10s` | 🔴 |

> 💡 **`public.log` claimelése** lefedi a `com.apple.log`-ot és minden más log-UTI-t
> ami rá conformál — ez a legjobb egyetlen belépési pont a log fájlokhoz.
> A `.log.1`, `.log.gz`, `access_log`, `error_log`, `messages` típusú neveket a
> **basename/suffix tábla** kapja el a `public.plain-text` catch-all-on keresztül.

### 3b. Code — 🔴 csak `dyn.*` (saját `UTImportedTypeDeclarations` kell)

| Ext | `dyn.*` |
|---|---|
| `go` | `dyn.ah62d4rv4ge80s52` |
| `rs` | `dyn.ah62d4rv4ge81e62` |
| `kt` | `dyn.ah62d4rv4ge8007a` |
| `kts` | `dyn.ah62d4rv4ge8007dx` |
| `cs` | `dyn.ah62d4rv4ge80g62` |
| `scala` | `dyn.ah62d4rv4ge81g25brvuu` |
| `lua` | `dyn.ah62d4rv4ge8027pb` |
| `jsx` | `dyn.ah62d4rv4ge80y652` |
| `cjs` | `dyn.ah62d4rv4ge80g4xx` |
| `ex` | `dyn.ah62d4rv4ge80n8a` |
| `erl` | `dyn.ah62d4rv4ge80n6xq` |
| `hs` | `dyn.ah62d4rv4ge80u62` |
| `ml` | `dyn.ah62d4rv4ge8045a` |
| `clj` | `dyn.ah62d4rv4ge80g5dn` |
| `el` | `dyn.ah62d4rv4ge80n5a` |
| `vim` | `dyn.ah62d4rv4ge81q4pr` |
| `fish` | `dyn.ah62d4rv4ge80q4pxra` |
| `ps1` | `dyn.ah62d4rv4ge81a63v` |
| `zig` | `dyn.ah62d4rv4ge81y4ph` |
| `sol` | `dyn.ah62d4rv4ge81g55q` |
| `svelte` | `dyn.ah62d4rv4ge81g7xfrv4gn` |
| `vue` | `dyn.ah62d4rv4ge81q7pf` |
| `astro` | `dyn.ah62d4rv4ge80c65ysm1u` |
| `scss` | `dyn.ah62d4rv4ge81g25xsq` |
| `conf` | `dyn.ah62d4rv4ge80g55sq2` |
| `env` | `dyn.ah62d4rv4ge80n5x0` |
| `tf` | `dyn.ah62d4rv4ge81k3u` |
| `tfvars` | `dyn.ah62d4rv4ge81k3x0qf3hg` |
| `hcl` | `dyn.ah62d4rv4ge80u25q` |
| `nix` | `dyn.ah62d4rv4ge8064p2` |
| `graphql` | `dyn.ah62d4rv4ge80s6xbsbyhc5a` |
| `wasm` | `dyn.ah62d4rv4ge81s2pxry` |
| `wgsl` | `dyn.ah62d4rv4ge81s35xru` |
| `dockerfile` | `dyn.ah62d4rv4ge80k55drrw1e3xmrvwu` |
| `makefile` | `dyn.ah62d4rv4ge8042ppqzxgw5df` |
| `cmake` | `dyn.ah62d4rv4ge80g5pbrrwu` |
| `gradle` | `dyn.ah62d4rv4ge80s6xbqv0gn` |
| `csproj` | `dyn.ah62d4rv4ge80g65usm10y` |
| `podspec` | `dyn.ah62d4rv4ge81a55esr2gn22` |

> 💡 A `dyn.*` érték a **kiterjesztésből** determinisztikusan képződik (base32, `?0=6:1=<ext>`),
> tehát stabil — de csak amíg senki nem regisztrál rá igazi UTI-t. Ezért kell a (c) mechanizmus.

### 4. NFO

| Ext | UTI | |
|---|---|---|
| `nfo` | `org.planbnet.nfo` | 🟠 (QuickNFO) |
| `diz`, `asc` | `com.nle.nfo` | 🟠 |
| `ans` | `com.byteproject.ascension.ans` | 🟠 |

Listázni még: `org.nfo`, `org.ansilove.nfo`, `org.ansilove.diz`, `org.ansilove.asc`,
`org.ansilove.ans`, `org.blocktronics.quicklook`.
Saját deklaráció kell mind a 4 kiterjesztésre (mert mind 🟠).

### 5. Subtitle — **mind az Unfold birtokában**

| Ext | UTI | |
|---|---|---|
| `srt` | `gg.flew.unfold.subtitle-srt` | 🟠 |
| `ass` | `gg.flew.unfold.subtitle-ass` | 🟠 |
| `ssa` | `gg.flew.unfold.subtitle-ssa` | 🟠 |
| `sub` | `gg.flew.unfold.subtitle-sub` | 🟠 |
| `sbv` | `gg.flew.unfold.subtitle-sbv` | 🟠 |
| `smi` | `gg.flew.unfold.subtitle-smi` | 🟠 |
| `sami` | `gg.flew.unfold.subtitle-sami` | 🟠 |
| `ttml` | `gg.flew.unfold.subtitle-ttml` | 🟠 |
| `lrc` | `gg.flew.unfold.subtitle-lrc` | 🟠 |
| `vtt` | `org.w3.webvtt` | 🟢 |

Listázni még: `public.srt`, `cz.wz.zuggy.subrip`, `com.firecore.fileformat.srt`,
`com.goodsnooze.srt` (MacWhisper).
**Mind a 9 🟠-ra saját deklaráció kell**, plusz `dyn`: `srt`, `ass`, `vtt`, `sbv`
(az Unfold Info.plist-jéből kinyerhetők, vagy újramérés Unfold nélkül).

### 6. Archive

| Ext | UTI | |
|---|---|---|
| `zip` | `public.zip-archive`, `com.pkware.zip-archive` | 🟢 |
| `7z` | `org.7-zip.7-zip-archive` | 🟢 |
| `rar` | `gg.flew.unfold.rar-archive` | 🟠 + `com.rarlab.rar-archive` |
| `tar` | `public.tar-archive`, `org.gnu.gnu-tar-archive` | 🟢 |
| `gz` | `org.gnu.gnu-zip-archive` | 🟢 |
| `tgz`, `tar.gz` | `org.gnu.gnu-zip-tar-archive` | 🟢 |
| `bz2` | `public.bzip2-archive` | 🟢 |
| `tbz2`, `tbz`, `tar.bz2` | `public.tar-bzip2-archive` | 🟢 |
| `xz` | `org.tukaani.xz-archive` | 🟢 |
| `txz`, `tar.xz` | `org.tukaani.tar-xz-archive` | 🟢 |
| `iso` | `public.iso-image` | 🟢 |
| `pkg` | `com.apple.installer-package-archive` | 🟢 |
| `jar` | `com.sun.java-archive` | 🟢 |
| `xar`/`xip` | `com.apple.xar-archive` / `com.apple.xip-archive` | 🟢 |
| `cpio` | `public.cpio-archive` | 🟢 |
| `deb`/`rpm` | `org.debian.deb-archive` / `com.redhat.rpm-archive` | 🟢 |
| `apk` | `dyn.ah62d4rv4ge80c6dp` | 🔴 |
| `whl` | `dyn.ah62d4rv4ge81s4dq` | 🔴 |
| **`cbz`** | `gg.flew.unfold.cbz-archive` | 🟠 |
| **`cbr`** | `gg.flew.unfold.cbr-archive` | 🟠 |

- **Kész lista átvehető**: `QLArchives/QLPreview/Info.plist` — 43 UTI, permisszív licenc.
  Hiányzik belőle: `cbz`, `cbr` → **nekünk hozzá kell adni**.
- ⚠️ `dmg` → `com.apple.disk-image-udif`: **NE claimeld**, a libarchive nem tud HFS+/APFS
  disk image-et olvasni. Csak a `.cdr` (`com.apple.disk-image-cdr`) megy.
- ⚠️ macOS-en nem működő tömörítések (a rendszer libarchive külső binárist hívna, ami a
  sandboxban nincs): `.lrz`, `.lz4`, `.zst`, `.lzo`, `.grz`. 2026-11-10 óta a `LibArchive.swift`
  csak a folyamaton belüli szűrőket engedi (bzip2, compress, gzip, lzip, lzma, xz, rpm), a
  fentieket pedig az első bájtokból felismeri és érthető üzenettel utasítja el — ez a claimelt
  `.tzst`-re is igaz. A formátumlista is explicit: `mtree` és `warc` nincs benne.

### 7. EPUB

| Ext | UTI | |
|---|---|---|
| `epub` | `org.idpf.epub-container` | 🟢 |
| | `com.apple.ibooks.epub` | 🟢 |
| `fb2` | `gg.flew.unfold.fb2` | 🟠 |

`mobi`/`azw3` → `se.parotid.bookpreview.mobipocket` (BookPreview telepítve). **Nincs a scope-ban.**

### 8. Torrent — ⤴️ visszakerült a scope-ba (2026-07-27)

```
torrent → org.bittorrent.torrent   [public.item, public.data]
lsregister: conforms to: public.data, public.item, com.bittorrent.torrent
            flags: active exported trusted   (a Transmission deklarálja)
```

✅ **SZABAD.** Sem legacy `.qlgenerator`, sem Apple `.secure` thumbnail extension
nem claimeli → **közvetlenül claimelhető, nem kell saját exported UTI**.

Egyetlen konkurens: `org.m0k.transmission.QuickLookExtension` (4.1.3, `+` enabled).
Nem töröljük a Transmissiont — elég `pluginkit -e ignore -i org.m0k.transmission.QuickLookExtension`.

Átemelhető forrás (`torrent-preview/`, README szerint MIT, LICENSE fájl nincs):
`QuickLookTorrentPreviewExtension/BencodeDecoder.swift` (**byte-range tracking**
minden node-on — ez kell az info hashhez), `TorrentParser.swift`, `TorrentMetadata.swift`.
Terv: `08-CONTINUATION-PLAN.md §5.1`.

---

## 4. Catch-all stratégia

### Preview: **igen**, de külön extensionben

A **Code preview extension** claimelje a `public.plain-text` + `public.text` + `public.data`-t.
Ez adja meg a `Makefile` / `Dockerfile` / `.env` / `.gitignore` / ismeretlen szövegfájl
lefedést.

Miért működik, hogy nem eszi meg a többit: a macOS **UTI-specificitás** szerint választ.
Egy `public.swift-source`-t claimelő extension **nyer** a `public.data`-t claimelővel szemben.
Ezért kell 8 külön extension, nem egy monolit.

Runtime kapu a Code extensionben (mert `public.data` = *minden* fájl):
1. Méret-limit (pl. 8 MB) → felette csak az első N KB.
2. **Szöveg-e?** — `NSTask`/`file(1)` **nem használható** sandboxban.
   Beépített megoldás: `Data(mappedIfSafe:)` első 4 KB → `String(data:encoding:.utf8)`,
   ha nil akkor `UTF-16`/`windows-1252`/CP437 próba; ha bináris (0x00 byte-ok, sok
   nem-nyomtatható) → `throw` és a rendszer továbbmegy a következő generátorra.
3. `.DS_Store` és hasonlók kizárása.

### Thumbnail: **NEM**

⚠️ **A thumbnail extensionök SOHA ne claimeljenek `public.data`-t.**
Felülírná az app-ikonokat, képeket, PDF-eket — mindent. Csak konkrét UTI-kat.

---

## 5. Ütközés a telepített appokkal

A felhasználó döntése: *„ne távolíts el semmi telepített alkalmazást, mert a plugint ki lehet kapcsolni"*.

Jelenlegi állapot:

| App | Extension | Állapot |
|---|---|---|
| Unfold.app | 12 db `com.apple.quicklook.preview` | `qltext` **disabled**, `qlsubtitle` **enabled**, többi default |
| VidPreview.app | 1 preview + 1 thumbnail | enabled |

Ha két extension **ugyanazt** a UTI-t claimeli, a macOS választ (kb. nemdeterminisztikusan,
bundle ID / telepítési sorrend szerint). **Nem lehet prioritást beállítani.**

→ Teszteléshez / használathoz **kapcsold ki a konkurens Unfold appexet**:
`System Settings → General → Login Items & Extensions → Quick Look`

Vagy CLI-ből:
```bash
pluginkit -e ignore -i gg.flew.unfolded.qlmarkdown   # kikapcsol
pluginkit -e use    -i gg.flew.unfolded.qlmarkdown   # visszakapcsol
pluginkit -mAvvv -p com.apple.quicklook.preview      # lista (- = disabled, + = enabled)
pluginkit -mAvvv -p com.apple.quicklook.thumbnail
```

> 📌 A gépen **nulla** thumbnail extension van a VidPreview-én kívül → a thumbnail
> oldalon **nincs verseny**, ott azonnal látszik az eredmény.

---

## 6. Újramérés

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

Egy másik app UTI-listájának kinyerése:
```bash
plutil -extract NSExtension.NSExtensionAttributes.QLSupportedContentTypes json -o - \
  /Applications/Unfold.app/Contents/PlugIns/SourceCodeQuickLookPreview.appex/Contents/Info.plist \
  | jq -r '.[]'
```

`dyn.*` dekódolás (base32 ábécé `abcdefghkmnpqrstuvwxyz0123456789`, a vezető `a` levágva) —
`?0=6:1=<ext>` a filename-extension tag class.
