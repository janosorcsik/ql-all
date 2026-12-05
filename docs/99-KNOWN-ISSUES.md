# 99 — Known issues / nyitott hibák

Élő lista. Minden bejegyzés: tünet → amit kimértünk → amit kizártunk → következő lépés.
A lezárt hibák a végén, áthúzva, hogy a tanulság ne veszjen el.

---

## ✅ ISSUE-1 — A thumbnail extension soha nem indul el — **MEGOLDVA (2026-07-26)**

**Státusz:** LEZÁRVA · **Két önálló gyökér-ok volt.**

```
QLAllNFOThumbnail[47686] [dev.local.qlall:nfo.thumbnail] drew fulcrum-hokum…nfo at 128x128 in 3 ms
```
0 launch failure.

### 🔴 Gyökér-ok A — `public.plain-text` conformance → az Apple `.secure` extension elnyeri

macOS 26-on a thumbnail extension pont **ExtensionKit**-re került, és **három** pont van:

| Pont | `EXExtensionPointIsPublic` | `EXDefaultUserElection` |
|---|---|---|
| `com.apple.quicklook.thumbnail` ← **a miénk** | true | **false** |
| `com.apple.quicklook.thumbnail.highmemory` | false | true |
| `com.apple.quicklook.thumbnail.secure` | false (csak Apple) | true |

Definíciók: `/System/Library/ExtensionKit/ExtensionPoints/*.appexpt`. Mindhárom:
`EXConnectionHandlerClass = QLThumbnailConnectionHandler`, `EXSupportsNSExtensionPlistKeys = true`
(ezért érvényes a legacy `NSExtension` plistünk).

Az Apple `TextThumbnailExtension` (`com.apple.quicklook.thumbnail.TextExtension`) a **privát
`.secure` ponton** fut és claimeli a `public.plain-text`-et. **A secure pont MEGELŐZI a publikus
pontot — pont-prioritás szerint, NEM UTI-specificitás szerint.** Amíg a `dev.local.qlall.nfo`
conformált a `public.plain-text`-re, mindig a `TextExtension` indult el; minket meg sem kérdezett.

**Fix:** `App/Info.plist` → `UTExportedTypeDeclarations` → `dev.local.qlall.nfo` →
`UTTypeConformsTo` = **`[public.data]`** (volt: `[public.plain-text, public.text]`).
⚠️ **SOHA ne kerüljön vissza a `public.plain-text`.**
Ár: a Finder nem sorolja szövegnek a `.nfo`-t (dupla klikkre nem a TextEdit nyílik). A space-bar
preview érintetlen, mert a preview appex explicit `dev.local.qlall.nfo`-t claimel.

### 🔴 Gyökér-ok B — stale LaunchServices regisztráció az xcarchive útvonalra

Amikor az A javítása után a rendszer **végre megpróbálta** indítani (8×):
```
[com.apple.extensionkit:launch] Launch failed with error: Code=5
"Extension `dev.local.qlall.nfo.thumbnail`, URL
`file:///…/ql-all/build/QLAll.xcarchive/…/QLAllNFOThumbnail.appex/` not found in LS database"
```
Az `xcodebuild archive` az `InstallationBuildProductsLocation`-ból regisztrál → a LS DB a
build-útvonalra mutat, nem a `/Applications`-ra.

**Fix:** a régi útvonalak explicit kivezetése (`pluginkit -r` + `lsregister -u`) **és** a
`build/QLAll.xcarchive` törlése telepítés után. Lásd „Build + telepítés" lentebb — minden build
után újra jelentkezik.

**Azóta:** a `make build` már nem `xcodebuild archive`, hanem `xcodebuild install`
(inkrementális, a kész app a `build/Root/Applications/QLAll.app`). A jelenség ugyanaz: build
után a `pluginkit` mind a 11 extensiont a `build/Root` alá oldja fel. Ezért a `make build` a
build végén maga kivezeti a kész appot, a `make install` pedig a `build/Root`-ot törli.

### 🔴 SZABÁLY MINDEN TOVÁBBI CSOPORTRA

Az Apple secure thumbnail extensionjei (`/System/Library/ExtensionKit/Extensions/*.appex`,
`EXAppExtensionAttributes.QLSupportedContentTypes`) az alábbiakat claimelik — **bármi, ami ezekre
conformál, elveszti a thumbnailt**:

| Extension | Claimelt UTI-k |
|---|---|
| **TextThumbnailExtension** | `public.plain-text`, `public.rtf`, `com.apple.rtfd`, `com.apple.property-list`, `public.xml`, `public.json`, `org.oasis-open.opendocument.text` |
| **AudiovisualThumbnailExtension** | `public.audiovisual-content` |
| **ImageThumbnailExtension** | `public.image`, `public.svg-image`, `com.apple.live-photo(-bundle)` |
| **OfficeThumbnailExtension** | Word/Excel/PowerPoint + OOXML (22 UTI) + **`public.comma-separated-values-text`** |
| **PackageThumbnailExtension** | `com.apple.package` |
| **FontThumbnailExtension** | `public.font` |
| **CalendarThumbnailExtension** | `com.apple.ical.*` (5) |
| **ContactThumbnailExtension** | `public.vcard`, `com.apple.addressbook.person/.group` |
| **ClippingsThumbnailExtension** | `com.apple.finder.pictclipping`, `…textclipping` |

→ **A saját exported UTI-nk csak `public.data`-ra conformáljon.** Csoportonkénti hatás:

| Csoport | Helyzet |
|---|---|
| **Code (P6)** | `public.plain-text`/`xml`/`json`/`property-list` blokkolt. `public.source-code` conformál `public.plain-text`-re → valószínűleg szintén. **Mérni kell.** Saját `public.data`-only UTI-k kellenek a thumbnail oldalon. |
| **Markdown (P5)** | `net.daringfireball.markdown` → `public.plain-text` → **blokkolt**, saját UTI kell. |
| **Subtitle (P3)** | `.srt/.vtt/.ass` → `public.plain-text` → **blokkolt**, saját UTI kell. |
| **Video (P2)** | `public.movie` → `public.audiovisual-content` → **blokkolt**, és nem tudunk saját UTI-t deklarálni a rendszer-típusra. Valószínűleg ezért nem látszott soha a VidPreview thumbnailje sem. |
| **Archive (P7)** | `public.archive`/`public.zip-archive` → **NINCS** Apple claim → szabad. (`com.apple.package` viszont blokkolt.) |
| **EPUB (P4)** | `org.idpf.epub-container` → `public.data` + `public.composite-content` → **szabad**. |

---

## ✅ ISSUE-2 — A thumbnail csak a bal alsó negyedet töltötte ki — **MEGOLDVA (2026-07-26)**

**Tünet:** a rajz megjelent, de `@2x`-en pontosan negyed területen, bal alul (CG origó bottom-left).

**Gyökér-ok:** a `QLThumbnailReply(contextSize:)` doksi szerint pontokat vár és a CTM-et
`request.scale`-lel skálázza. Valójában macOS 26-on a **bitmap `contextSize × scale` pixeles, de a
CTM identitáson jön**. Kimérve:
```
drew fix-….nfo at 100x84                    ← contextSize (pont)
context 200x168 px, normalise x2.000000     ← a valódi bitmap, CTM = identitás
```
`@1x`-en (1024-es kérés) a korrekció `x1` → ezért nagy méreteken nem tűnt fel.

**Fix:** `ThumbnailCanvas.normalize(_:logicalSize:)` — a korrekciót **a kontextusból származtatja**,
nem hard-kódolja: `factor = (context.width / logicalSize.width) / sqrt(|det(ctm)|)`, és csak akkor
skáláz, ha a faktor érdemben ≠ 1. Így no-op, ha az Apple valaha a dokumentált viselkedést szállítja,
flip-agnosztikus, és megadja a tile teljes felbontását.
Hívása a **`ThumbnailHostProvider`-ben** van, a plan draw-blokkja előtt → **minden thumbnail extension
automatikusan örökli**.

---

## ✅ ISSUE-3 — A Video (`public.movie`) thumbnail elnyerése — **MEGOLDVA / útvonal kimérve (2026-07-26)**

**A kérdés:** blokkolja-e az Apple `AudiovisualThumbnailExtension` (privát `.secure`
ExtensionKit pont, claim: `public.audiovisual-content`) a mi `public.movie` claimünket?

**Mérés.** A már működő NFO thumbnail appex `QLSupportedContentTypes`-ába ideiglenesen
bekerült `public.movie` + `org.matroska.mkv`, majd `make finder-test F=../QLCodec/QLnairep/sample.mkv`.
A `ThumbnailHostProvider` a log sorát a `makeRenderer()` **előtt** írja ki, tehát a puszta
megjelenése bizonyítja a meghívást (a renderer utána nyugodtan dobhat hibát).

| Próba | `.mkv` UTI | Elindult extension | A miénk meghívódott? |
|---|---|---|---|
| **A** — `public.movie` + `org.matroska.mkv` claim | `uk.tarun.vidcore.mkv` → `[public.movie, public.audiovisual-content, …]` | `AudiovisualExtension` **×19** | ❌ **nulla** mkv sor |
| **B** — saját `dev.local.qlall.probe.matroska`, `UTTypeConformsTo = [public.data]`, tag `.mkv` | `dev.local.qlall.probe.matroska` → `[public.data, public.item]` | `dev.local.qlall.nfo.thumbnail` ×16 | ✅ `drew probe-….mkv at 100x100 in 215 ms` |

**Következtetés (az ISSUE-1 szabály megerősítése, most a videó ágon is):**
- A `.secure` pont **pont-prioritás** szerint nyer, **nem UTI-specificitás** szerint. Az „A"
  próbában a mi claimünk (`public.movie`) *specifikusabb* volt mint az Apple-é
  (`public.audiovisual-content`) — mégis vesztettünk.
- **Az egyetlen működő útvonal:** saját exported UTI, ami **kizárólag `public.data`**-ra
  conformál, a kiterjesztés tag-jével.

**Melléklelet — miért nem működött soha a VidPreview thumbnailje.** A `lsregister -dump`
szerint a VidPreview pontosan ezt a mintát próbálta (`uk.tarun.vidcore.mkv` umbrella UTI,
amire `org.matroska.mkv` / `org.videolan.mkv` / `org.perian.matroska` conformál) — de
`conforms to: public.movie`-val. Ezért az `AudiovisualExtension` mindig elnyerte.

### ⚖️ Az ár, amit a `public.data`-only conformance jelent (döntés a felhasználóé)
Ha `dev.local.qlall.video.matroska` (stb.) veszi át a `.mkv`/`.webm`/`.avi` UTI-t:
- ❌ a fájl **nem számít többé „movie"-nak**: Spotlight `kMDItemContentTypeTree`-ből kiesik a
  `public.movie` → a „Movies" smart folderek/keresések nem találják meg;
- ❌ a Finder „Kind" oszlopa a mi leírásunkat mutatja;
- ❌ a UTI váltása **resetelheti a default alkalmazás-hozzárendelést** (IINA/VLC) — egyszer
  újra be kell állítani;
- ✅ a thumbnail **működik**;
- ✅ a preview érintetlen (a preview appex explicit claim, és a `public.movie` ág is
  megtartható a preview extensionben).
**A felhasználó döntése:** „minden videó formátum" — mind a 14 konténer-családra deklaráltunk
saját `public.data`-only UTI-t (`App/Info.plist`), vállalva az árat.

---

## ✅ ISSUE-4 — Rendszer-UTI-t NEM lehet elnyerni — **KIMÉRVE (2026-07-26)**

Az ISSUE-3 megoldása (saját `public.data`-only exported UTI) **csak akkor működik, ha a
macOS-nek nincs beépített UTI-ja arra a kiterjesztésre.** Ha van, a rendszer típusa nyer,
függetlenül attól, mit deklarálunk a host appban.

Mérés (`/tmp/utidump <ext> ...`, mind a 14 UTI deklarálva és `lsregister -f` után):

| | Kiterjesztések |
|---|---|
| ✅ **A miénkre oldódik** | `mkv mk3d divx m1v vob m2t nsv nuv wtv y4m amv vro tod rec` |
| ❌ **Rendszer-UTI nyer** | `webm`→`org.webmproject.webm` · `avi`→`public.avi` · `mp4`→`public.mpeg-4` · `m4v`→`com.apple.m4v-video` · `mov`/`qt`→`com.apple.quicktime-movie` · `wmv`→`com.microsoft.windows-media-wmv` · `asf`→`com.microsoft.advanced-systems-format` · `flv`/`f4v`→`com.adobe.flash.video` · `rm`→`com.real.realmedia` · `rmvb`→`com.real.realmedia-vbr` · `mpg`/`mpeg`/`mpe`→`public.mpeg` · `m2v`→`public.mpeg-2-video` · `m2ts`/`mts`→`public.avchd-mpeg-2-transport-stream` · `ogv`/`ogm`→`org.xiph.ogv` · `mxf`→`org.smpte.mxf` · `3gp`→`public.3gpp` · `3g2`→`public.3gpp2` |

**Következmény a Video csoportra:**
- **Preview: minden formátumon működik** (a preview appex `public.movie`-ot is claimel, és a
  preview pontnak nincs privát `.secure` párja).
- **Thumbnail: csak a bal oszlop 14 kiterjesztésén.** A jobb oszlop az Apple
  `AudiovisualThumbnailExtension`-jéhez tartozik. `mp4`/`mov`/`m4v`/`3gp` esetén ez rendben
  van (AVFoundation jól rendereli); `avi`/`wmv`/`flv`/`rm`/`mpg`/`ogv`/`mxf` esetén az
  Apple-nek nincs demuxere → **generikus ikon marad**. Ez platform-korlát, nem a mi hibánk.
- A legfontosabb nyereség viszont megvan: **`.mkv`** — épp az, amire eddig soha nem volt
  thumbnail macOS-en.
- A nem-nyerő deklarációk **bent maradnak** az `App/Info.plist`-ben: ártalmatlanok (nem
  nyernek), és más gépen / jövőbeli OS-en, ahol nincs beépített típus, működni fognak.

> **🔄 2026-11-10 — a `mod` kikerült.** A mérés idején a `.mod` is a miénkre oldódott
> (`dev.local.qlall.video.mpeg`), és pont ez volt a baj: a `go.mod` így MPEG videónak
> számított (`mdimport -t go.mod` → `dev.local.qlall.video.mpeg`), a Video preview hibát
> dobott rá, szöveges előnézet nem volt. Ugyanaz az osztály, mint a `.ts`: a kiterjesztés
> sokkal gyakrabban forrásfájl, mint JVC kamerafelvétel. A `mod` ezért kikerült a videó
> típusok közül.
>
> **🔄 2026-11-11 — a `mod` Code típus lett.** A puszta törlés nem volt elég: deklarálatlan
> kiterjesztésként a `.mod` `dyn.*` típus lett, azt pedig a Quick Look **egyetlen
> extensionnek sem** ajánlja fel, a Code preview `public.data` claimje sem éri el (kimérve,
> lásd ISSUE-9). A `mod` ezért most `dev.local.qlall.code.gomod` (Code csoport); a `go.mod`
> élesben a Code preview-t kapja. Ára: minden más `.mod` (Modula-2, JVC kamera) is
> „Go Module File"; a bináris `.mod`-ot a Code preview visszautasítja.

**Általánosítás a többi csoportra:** minden csoportnál előbb `/tmp/utidump`-pal mérni kell,
hogy a saját UTI-nk *tényleg* elnyeri-e a kiterjesztést. Ahol a macOS-nek van beépített
típusa **és** az egy Apple secure-extension claimjére conformál, ott a thumbnail elérhetetlen.

**Ellenőrzött, hogy MŰKÖDIK (`make finder-test F=../QLCodec/QLnairep/sample.mkv`):**
```
QLAllVideoThumbnail [video.thumbnail] thumbnail probe-….mkv max 100x100 @2.000000x
QLAllVideoThumbnail [video.thumbnail] drew probe-….mkv at 100x56 in 38 ms
QLAllVideoThumbnail [video.thumbnail] context 200x112 px, normalise x2.000000
QLAllVideoPreview   [video.preview]   rendered probe-….mkv in 240 ms
```
0 launch failure. A `100x56` a helyes 16:9 arány, a `normalise x2` az ISSUE-2 korrekciója.

---

## ✅ ISSUE-5 — A legacy `.qlgenerator`-ok élnek és MEGELŐZIK a modern extensiont — **KIMÉRVE (2026-07-26)**

### Tünet
`qlmanage -p <mkv>` → a mi preview appexünk fut (`[video.preview] rendered sample.mkv in 110 ms`).
`qlmanage -p <mp4>` → **nulla saját sor**. Még akkor sem, amikor a preview appex
`QLSupportedContentTypes`-át 16-ról 35 típusra bővítettem és **explicit** felvettem a
`public.mpeg-4`, `com.apple.quicktime-movie`, `public.avi`, `org.webmproject.webm` stb.
rendszer-UTI-kat. Az explicit claim sem elég.

### Gyökér-ok
A `.qlgenerator` API **csak harmadik fél számára halott** macOS 15+ alatt. Az Apple sajátjai
tovább futnak a `/System/Library/QuickLook/`-ból, **és a legacy generator útvonal
elsőbbséget kap a modern `com.apple.quicklook.preview` extension pont előtt.**

19 aktív generator (`CFBundleDocumentTypes.0.LSItemContentTypes`):

| Generator | Claimelt UTI-k |
|---|---|
| **Movie** | `public.movie`, `com.apple.tv.movpkg` |
| **Text** | `public.plain-text`, `public.rtf`, `com.apple.rtfd`, `org.oasis-open.opendocument.text`, `com.apple.property-list`, `public.xml`, `public.json` |
| **Web** | `com.apple.webarchive`, `public.html`, `public.xhtml`, `public.svg-image` |
| **Audio** | `public.audio` |
| **Image** | `public.image` |
| **Package** | `com.apple.package` |
| **PDF** | `com.adobe.pdf` |
| **Office** | Word/Excel/PowerPoint bináris + OOXML |
| **Font** | `public.font` |
| **iCal** | `com.apple.ical.*` (5) |
| **Contact** | `public.vcard`, `com.apple.addressbook.person`, `…group` |
| **Clippings** | `com.apple.finder.textclipping`, `…pictclipping`, `com.apple.pict`, `com.apple.internet-location` |
| **Security** | `public.x509-certificate`, `public.x509-printable-encoded-archive`, `com.rsa.pkcs-12`, `com.apple.keychain` |
| **StandardBundles** | `com.apple.application`, `com.apple.systempreference.prefpane` |
| **Icon** | `com.apple.iconset` |
| **Illustrator** | `com.adobe.illustrator.ai-image` |
| **iWork** | `com.apple.iwork.numbers.numbers` |
| **LivePhoto** | `com.apple.private.live-photo-bundle` |
| **LocPDF** | `com.apple.localized-pdf-bundle` |

### ⭐ EGYESÍTETT SZABÁLY (ez a projekt legfontosabb platform-tanulsága)

> **A saját exported UTI-nk KIZÁRÓLAG `public.data`-ra conformáljon.**
> Ez egyszerre kerüli el (a) a legacy `.qlgenerator`-okat a **preview** oldalon (ISSUE-5)
> és (b) az Apple `.secure` ExtensionKit extensionjeit a **thumbnail** oldalon (ISSUE-1/3).
> **És ha a macOS-nek MÁR van beépített UTI-ja a kiterjesztésre (ISSUE-4), akkor
> sem preview, sem thumbnail nem átvehető — az a kiterjesztés véglegesen elveszett.**

Ez egységesen magyarázza minden korábbi leletet:
- `.mkv` → `dev.local.qlall.video.matroska` (csak `public.data`) → egyik legacy generator sem match-el → **mi futunk** ✅
- `.mp4` → `public.mpeg-4` → conformál `public.movie`-ra → **`Movie.qlgenerator` nyer** ❌
- `.nfo` `public.plain-text`-tel → `Text.qlgenerator` nyert volna (ez volt az ISSUE-1 A-része); a `public.data`-only fix épp ezt kerülte meg.

### Csoportonkénti hatás (VÉGLEGES)

| Csoport | Helyzet |
|---|---|
| **Video** | `Movie` (`public.movie`) útban. ✅ a 14 saját-UTI-s ext (`mkv mk3d divx m1v vob m2t nsv nuv wtv y4m amv vro tod rec`) · ❌ a 23 rendszer-UTI-s (`mp4 mov m4v avi webm wmv flv rm rmvb mpg mpeg mpe m2v ogv ogm mxf 3gp 3g2 m2ts mts asf f4v qt`) |
| **NFO** | `Text` útban → megoldva `public.data`-only UTI-val ✅ |
| **Code** | `Text` (`public.plain-text`/`xml`/`json`/`property-list`) + `Web` (`public.html`/`xhtml`/`svg-image`) útban → **saját `public.data`-only UTI kötelező minden kiterjesztésre**, és előbb `/tmp/utidump`-pal mérni kell melyiket nyerjük el |
| **Markdown** | `net.daringfireball.markdown` → `public.plain-text` → `Text` útban → saját UTI kell |
| **Subtitle** | `.srt/.vtt/.ass/…` → `public.plain-text` → `Text` útban → saját UTI kell |
| **Archive** | **NINCS legacy generator archívum-típusokra → SZABAD** ✅ (kivéve `com.apple.package`) |
| **EPUB** | **NINCS → SZABAD** ✅ |

### `.mp4` — mit lát a felhasználó
A `Movie.qlgenerator` fut, ami AVKit-alapú playert ad — a mi contact sheetünk helyett.
**Platform-korlát, nem javítható.** A contact sheet így csak a 14 saját-UTI-s konténeren él.

### `.json` — macOS 27-en már a miénk (2026-11-10)

macOS 27.2.1-en a `.json` fájlra a QLAll Code preview jön be (felhasználói megfigyelés a
Quick Look panelen), holott a fenti tábla szerint a `Text` generator claimeli a
`public.json`-t. A legacy generatorok elsőbbsége tehát legalább erre a típusra már nem áll.
A tábla többi sora macOS 27-en **nincs újramérve** — a Code appex `public.plain-text` /
`public.xml` / `public.json` claimjei ezért maradnak.

### `.csv` — ugyanez a jelenség, harmadik variáns (2026-07-27)

`qlmanage -m plugins | grep csv` → `public.comma-separated-values-text -> /System/Library/QuickLook/Office.qlgenerator (48 - loaded)`.
Fejléc-egyezés is megvan: `plutil -p Office.qlgenerator/Contents/Info.plist` →
`CFBundleDocumentTypes[22].LSItemContentTypes` tartalmazza pontosan ezt a UTI-t.
Headless bizonyíték: `qlmanage -p -x -o <dir> industry_sic.csv` → a generált
`Preview.html` az Office generátor nyers `<table>` dumpja, a `dev.local.qlall`
subsystem log **nulla sort** ír eközben → a mi extension-ünk **soha nem is fut le**
erre a UTI-ra.

Ez egy **harmadik variáns** a `.md`/`.mp4` mellett: itt a legacy generátor nem egy
ernyő-típust (`public.movie`, `public.plain-text`) claimel, hanem **pontosan
ugyanazt a konkrét UTI-t**, amit mi (`public.comma-separated-values-text` —
ez maga is egy már létező *rendszer*-UTI, nem a miénk, tehát a "saját UTI legyen
`public.data`-only" trükk itt nem alkalmazható: nincs saját UTI-nk, amit deklarálhatnánk,
a kiterjesztés már véglegesen a rendszer UTI-jára van kötve, ISSUE-4 értelmében).

**Platform-korlát, nem javítható** — pontosan ugyanaz az osztály, mint `.mp4`/`.avi`/`.webm`.
Két független külső projekt (`~/Developer/quicklook/csvql`, `~/Developer/quicklook/better-ql`
környezetében vizsgálva) ugyanerre a következtetésre jutott: a `csvql` README/AGENTS.md
szó szerint így fogalmaz: "System `.qlgenerator` plugins unconditionally win over
third-party `.appex` extensions for the same UTI. No plist key, API, or priority
setting can override this. SIP protects the system generator from modification."
A `.tsv` (`public.tab-separated-values-text`) azért működik, mert **egyetlen** legacy
generátor sem claimeli — nem a mi kódunk jobb, egyszerűen nincs versenytársa.

A korábbi CRLF/grapheme-cluster parse-hiba a `TabularDocument.swift`-ban valós és
helyes fix volt (Unicode.Scalar iteráció Character helyett — a `\r\n` egyetlen
grapheme-clusterré olvad össze Character-szinten), és megmarad, mert TSV-nél és
minden jövőbeli, ténylegesen lefutó code path-nál számít — de a CSV-láthatósági
problémát sosem ez okozta, hiszen a renderer-ünk itt eleve soha nem fut le.

### `.svg` — negyedik variáns, a "nagyon kicsi" preview nem is a miénk (2026-07-27)

Regresszió-visszajelzés: "SVG — a thumbnail jó, de a preview nagyon kicsire renderel."
`/tmp/utidump svg` → `public.svg-image [public.content, public.data, public.image,
public.item, public.text, public.xml]`. `qlmanage -m plugins | grep -i svg` →
`public.svg-image -> /System/Library/QuickLook/Web.qlgenerator (1018.5.5)`.

Headless bizonyíték (ugyanaz a technika, mint a CSV-nél): `qlmanage -p -x -o <dir>
sample-1.svg` párhuzamos `/usr/bin/log stream --predicate 'subsystem ==
"dev.local.qlall"'` capture-rel → `produced a preview with a URL of type public.html`,
**nulla** `dev.local.qlall` log sor. A `CodePreview` appex `Info.plist`-je egyébként sem
deklarálja a `public.svg-image` típust (csak az ős `public.xml`-t), tehát a mi
kódunk ehhez a fájlhoz **soha nem is fut le** — a `Web.qlgenerator` (WebKit) rajzolja,
100%-ban Apple oldalon.

A "nagyon kicsi" tünet oka: a teszt-SVG (`sample-1.svg`, egy Bootstrap Icons "bicycle"
glyph) fájlban explicit `width="16" height="16"` szerepel a gyökér `<svg>` elemen — a
`Web.qlgenerator` a fájl saját, natív pixelméretében rajzolja, nem nyújtja ki a preview
panel méretére. Ez **kizárólag Apple-oldali WebKit-viselkedés**, semmi közünk hozzá.

Megvizsgálva, hogy érdemes-e saját SVG-renderert írni: ugyanaz a mechanizmus, mint a
CSV-nél — a `Web.qlgenerator` egy **legacy generátor, ami a pontosan ugyanazt a konkrét
UTI-t** (`public.svg-image`) igényelné, amit egy saját appexnek is deklarálnia kellene.
A már háromszor megerősített szabály szerint (CSV/Office, video/Movie, és az általános
ISSUE-5 mechanizmus) egy ilyen egyezés esetén a legacy generátor gyakorlatilag mindig
nyer — tehát még egy teljesen új, méretre-igazított SVG-renderer megírása sem hozná el
a győzelmet. **Platform-korlát, nem javítható, nem is érdemes megpróbálni.**

### `.avi` / `.webm` — újramérve (2026-07-27), AVI és WebM NEM egyforma tünetet ad

Regresszió-visszajelzés után újramértük mindkettőt `qlmanage -p -x -o <dir>` +
párhuzamos `/usr/bin/log show --predicate 'subsystem == "dev.local.qlall"'` capture-rel
(ugyanaz a headless technika, mint a CSV-nél). `/tmp/utidump avi webm mkv mp4` megerősíti:
`avi → public.avi` és `webm → org.webmproject.webm`, mindkettő conformál `public.movie`-ra
(ugyanaz az ernyő, amit a `Movie.qlgenerator` claimel — lásd fent az EGYESÍTETT SZABÁLY-t),
míg `mkv → dev.local.qlall.video.matroska` (saját, `public.data`-only) — ezért fut a miénk MKV-n.

A két rendszer-UTI-s formátum **nem ugyanúgy** bukik el, ez fontos different:
- **AVI**: `qlmanage` szerint "produced a preview with a URL of type public.avi" — tehát
  *valami* (feltehetően egy Apple-natív, URL-alapú AV-lejátszó/preview út) tényleg ad vissza
  valamit, csak nem a miénket. A `dev.local.qlall` subsystem log **nulla sort** ír — a mi
  extension-ünk meg sem próbálja.
- **WebM**: `qlmanage` szerint "did not produce any preview" — **semmi** nem jön létre,
  annak ellenére, hogy a `QLAllVideoPreview.appex` XPC folyamat fut (`ps aux` igazolja), és
  hogy explicit claimeljük az `org.webmproject.webm` UTI-t a saját
  `QLSupportedContentTypes`-unkban. A `dev.local.qlall` subsystem log itt is **nulla sort**
  ír — még a `PreviewHostController.preparePreviewOfFile`'s belépési `log.debug("preparing
  …")` sora sem fut le soha —, ami azt jelenti, hogy a mi `preparePreviewOfFile`
  metódusunkat a rendszer **meg sem hívja** erre a fájlra. `/usr/bin/log show` a `qlmanage`
  folyamatra szűrve megerősíti, hogy a `public.movie` ernyő-priority-verseny már a
  PlugInKit discovery szintjén eldől — a `dev.local.qlall.video.preview` extension
  fel van sorolva a discovery-listában, de a tényleges tartalom-generálásra sosem kerül
  sor nála, mert a versenyt a natív AV-útvonal nyeri (ugyanaz az arbitráció, mint MP4-nél).

**Magyarázat**: mindkettő ugyanaz a platform-korlát (a `public.movie` ernyőt az Apple-féle
natív/`Movie.qlgenerator`-szerű útvonal nyeri, a miénk sosem kap esélyt) — csak AVI esetén
a "nyertes" út tud valamit renderelni (playable natívan AVFoundation-nel), WebM esetén
(VP8/VP9 + Opus kodekek, amiket a natív macOS keretrendszerek nem támogatnak) a "nyertes"
út **lefut, de nem tud semmit produkálni**, és mivel a verseny már eldőlt, nálunk sincs
fallback-lehetőség — innen az, hogy a felhasználó számára WebM-nél *szó szerint semmi*
nem jelenik meg (sem preview, sem — feltehetően — thumbnail), míg AVI-nál legalább
valamilyen generikus/natív lejátszó felugrik. **Egyik sem javítható a mi oldalunkon —
platform-korlát, ugyanaz az osztály, mint a `.mp4`/`.csv` fent.** Nincs új workaround-kísérlet
(a felhasználó explicit döntése szerint: csak újra-ellenőrzés, nem új trükk).

---

## 🗑 ISSUE-6 / ISSUE-7 — Spotlight importer — **TÁRGYTALAN, az importer nincs a projektben**

Mindkettő a `QLAllVideoMetadata.mdimporter`-ről szólt (a videók Finder „Show item info"
sora). Az importer nincs a `project.yml`-ben és a telepített appban sem, így a betöltési
hibája (ISSUE-6) és a Spotlight elavult `.mkv` UTI-cache-e (ISSUE-7) sem él többé. A számok
megmaradnak, mert a régebbi doksik (`06`, `08`) hivatkoznak rájuk.

Az egyetlen tanulság, ami a projekten túl is érvényes:

> ⭐ **Minden plug-in bundle-nél (`.mdimporter`, és általában bármi, amit `CFPlugIn`/`dlopen`
> tölt be egy idegen processzbe) `@loader_path` kell az rpath-ban, soha `@executable_path`**
> — az utóbbi a *betöltő* processz binárisára oldódik. Ezt sem a build, sem a `codesign`,
> sem az `otool` nem jelzi. Az appexek önálló processzek, náluk az `@executable_path` helyes.

---

## ✅ ISSUE-8 — Egy másik app is elnyerheti a thumbnailt UGYANAZON a publikus ponton — **KIMÉRVE (2026-07-27)**

Az ISSUE-1/3 arról szólt, hogy az Apple **`.secure`** (privát) ExtensionKit pontja
pont-prioritással veri a publikusat. Az ISSUE-8 más: **két harmadik feles / Apple app
extension ugyanazon a `com.apple.quicklook.thumbnail` publikus ponton**, ugyanarra a UTI-ra.
Ott a győztes **nemdeterminisztikus, és nem befolyásolható.**

> **🔄 2026-07-27 kiegészítés.** A felhasználó letörli a `Book Preview.app`-ot, de az
> Apple **Books.app** rendszer-app marad. A `BooksThumbnail.appex` claimje (mérve):
> `com.apple.ibooks, com.apple.ibooks.epub, org.idpf.epub-folder, org.idpf.epub-container,
> com.apple.ibooks-container, com.apple.ibooks-folder`.
> → Az **EPUB thumbnail továbbra sem a miénk lesz** (és nem is baj, a Books a borítót rajzolja).
> → A **`mobipocket` (mobi/azw/azw3/prc) viszont NINCS a listában** → a Book Preview törlése
> után **szabad**, tehát a tervezett MOBI thumbnail (borítókép) működni fog.

### A mérés (EPUB)

A `QLAllEPUBThumbnail` appex `QLSupportedContentTypes = [org.idpf.epub-container,
com.apple.ibooks.epub]`, `pluginkit`-ben `+` (enabled). `make finder-test F=<egy .epub>`:

```
rtk grep -aoE "bundleID: [a-zA-Z0-9._-]+" build/finder-test.log | sort | uniq -c
  24 bundleID: com.apple.iBooksX.BooksThumbnail
  10 bundleID: com.apple.quicklook.thumbnail.TextExtension
grep -c "epub.thumbnail" build/finder-test.log → 0
```

**24 : 0** az Apple Books.app javára, 0 launch failure. A Books extensionje ugyanazt a
publikus pontot használja, mint mi — nem `.secure` —, mégis mindig ő nyer.

### A döntés: az EPUB thumbnail appex TÖRÖLVE

A Books pontosan azt rajzolja, amit mi rajzoltunk volna (a könyvborítót), tehát a miénk
tiszta duplikáció volt. Az egyetlen mód a nyerésre az lett volna, hogy saját
`public.data`-only exported UTI-val **elvesszük a típust** a Books-tól — de az elrontaná
a dupla-kattintásos megnyitást Booksban, nulla látható nyereségért.

Törölve: `Extensions/Thumbnail/EPUBThumbnail/`, `QLAllKit/Groups/EPUB/EPUBThumbnailRenderer.swift`,
a `project.yml` targetje és a host app dependency-je (a helyükön magyarázó komment maradt).

### Az általános szabály

**Mielőtt thumbnail extensiont írsz egy típusra, mérd meg, hogy fut-e már valaki más rajta:**

```bash
make finder-test F=<fájl>
rtk grep -aoE "bundleID: [a-zA-Z0-9._-]+" build/finder-test.log | sort | uniq -c
```

Ha egy Apple- vagy harmadik feles bundleID sokszor megjelenik és a miénk nulla,
a versenyt nem lehet megnyerni a publikus ponton. Ilyenkor kérdezd meg:
*az, ami már fut, ugyanazt mutatja, amit én mutatnék?* Ha igen → ne írj sajátot.

### Hol számít még

| Típus | Ki fut | Van értelme sajátnak? |
|---|---|---|
| `.epub` | `com.apple.iBooksX.BooksThumbnail` (borító) | ❌ ugyanaz |
| `.mp4` / `.mov` / `.avi` | `com.apple.quicklook.thumbnail.AudiovisualExtension` (`.secure`) | ❌ nem is jutunk szóhoz (ISSUE-3/4) |
| plain text | `com.apple.quicklook.thumbnail.TextExtension` (`.secure`) | ❌ csak `public.data`-only UTI-val (ISSUE-1) |
| `.mkv`, `.nfo` | **senki** | ✅ ezért működik a miénk |

---

## ⚖️ ISSUE-9 — A `public.data`-only ár a kód / felirat / markdown típusokon — **KIMÉRVE (2026-11-10)**

Az ISSUE-3 az árat csak a videóra írja le. Ugyanez a csere a szöveges csoportokon is megvan:
amit saját `public.data`-only UTI-ra veszünk át, az a rendszer szemében **nem szöveg többé**.

Mérés (macOS 27.2.1, `mdimport -t -d1 <fájl>`):

| Fájl | Típus | Spotlight importer |
|---|---|---|
| `probe.txt` | `public.plain-text` | `/System/Library/Spotlight/RichText.mdimporter` |
| `probe.go` | `dev.local.qlall.code.go` | **with no plugIn** |
| `probe.zzqq` (ismeretlen) | `dyn.*` | with no plugIn |

Következmény a 36 saját kód-UTI-ra (go, rs, cs, kt, lua, zig, vue, scss, tf, proto, tex…),
a felirat- és a markdown-variáns típusokra:
- ❌ a tartalmukat a Spotlight **nem indexeli** (nincs importer);
- ❌ nem `public.source-code` / `public.plain-text`, tehát az „Open With" és a típusra szűrő
  keresések nem szövegként kezelik őket;
- ⚠️ a veszteség csak ott valós, ahol egy másik app (pl. Xcode) egyébként szövegként
  deklarálná a kiterjesztést — egy sehol nem deklarált kiterjesztés (`dyn.*`) ugyanígy
  importer nélkül marad;
- ✅ ahol a rendszernek saját típusa van, ott az nyer (ISSUE-4), pl. `cfg` → `public.toml`.

Az ár tudatos: `public.plain-text` conformance-szel a preview és a thumbnail is elveszne
(ISSUE-1/5). Egy kiterjesztés visszaadásához a hozzá tartozó blokkot kell törölni az
`App/Info.plist`-ből, majd `make install`.

**Kapcsolódó csapda — kétértelmű kiterjesztések.** Egy kiterjesztés egyetlen típusra oldódik,
ezért amit videónak deklarálunk, az minden ilyen nevű fájlra igaz lesz. Így lett a `go.mod`
MPEG videó (lásd ISSUE-4), és ezért nincs a listán a `.ts` sem. Új videó-kiterjesztés
felvétele előtt nézd meg, nem forrásfájl-kiterjesztés-e.

### A `dyn.*` típus nem jut el a `public.data` claimig — KIMÉRVE (2026-11-11)

A Code preview `public.data`-t is claimel, de ez **csak deklarált típusú** fájlt fog meg.
Amit senki nem deklarál, az `dyn.*` típus, és arra a Quick Look meg sem kérdez extensiont.

Mérés (macOS 27.2.1, `qlmanage -p <fájl>` + `log stream`, a `got displayBundleID` sor):

| Fájl | Típus | Megjelenítő | Code preview |
|---|---|---|---|
| `probe.go` | `dev.local.qlall.code.go` | `com.apple.qldisplay.Extensions` | ✅ `rendered` |
| `Makefile` | rendszertípus | `com.apple.qldisplay.Extensions` | ✅ `rendered` |
| `go.mod` (deklarálatlanul) | `dyn.*` | `com.apple.qldisplay.Generic` | ❌ meg sem kapja |
| `probe.zzqq` | `dyn.*` | `com.apple.qldisplay.Generic` | ❌ meg sem kapja |

- Egy kiterjesztés csak akkor kap Code preview-t, ha az `App/Info.plist` típust deklarál rá
  (`dev.local.qlall.code.*`), és a Code preview plistje claimeli. Így lett a `mod`
  `code.gomod`; utána a `go.mod` → `Extensions` → `rendered go.mod`.
- A `go.sum` és a `go.work` ma is `dyn.*`, tehát az általános nézetet kapják.
- A `qlmanage -p -x` és a `qlmanage -t` macOS 27-en **nem** érvényes próba (az előbbi appex
  nélkül fut, az utóbbi lefagy); csak a valódi `qlmanage -p` + log.

---

## 🔶 ISSUE-10 — Egy `.mkv` a rendszer videó-thumbnailerénél kötött ki — **RÉSZBEN KIMÉRVE (2026-11-11)**

**Tünet:** újraindítás (15:11) után a videóknál nem volt thumbnail; később
"kezdtek lenni", de egy fájl (11 GB-os HDR10 `.mkv`) üres maradt, miközben a
mellette lévő `sample.mkv` kapott képet.

**Ami kimérve:**

- 15:25-kor, amikor a mappa először megnyílt, a ThumbnailsAgent az Apple
  `com.apple.quicklook.thumbnail.AudiovisualExtension`-jét indította el, és az
  `AVFoundationErrorDomain -11828`-cal (ismeretlen formátum) bukott. Tehát a
  `.mkv` a rendszer videó-thumbnaileréhez ment, nem hozzánk (ISSUE-3 útvonal).
- A mi extensionünk ugyanarra a fájlra hibátlan: `QLThumbnailGenerator`-ral
  69 ms, és a fájl APFS-klónja és hard linkje más útvonalon a Finderben is
  azonnal képet kapott (`drew … at 100x50 in 15–17 ms`).
- Az eredeti útvonalra a Finder többé nem kér thumbnailt: a kudarcot
  útvonalanként, memóriában megjegyzi. **A Finder újraindítása kell hozzá**
  (`killall Finder`); a `make reload` egyedül nem elég.
- A `.mkv`-ért ma már ketten versenyeznek: a mi exportált
  `dev.local.qlall.video.matroska`-nk és a **Stoic Player** importált
  `org.matroska.mkv`-je (`public.movie`). Rendes állapotban a miénk nyer
  (`UTType.types(tag:)` elsőként adja), és akkor minden működik.

**Ami NINCS kimérve:** miért ment 15:25-kor rossz helyre. Jelöltek: boot után a
Launch Services még nem a mi típusunkat adta a `.mkv`-re; vagy a hetekig
regisztrálva maradt régi Debug-build (`build/DD/…/QLAll.app`, "untrusted"
másodtulajdonosa minden exportált típusnak — a `make install` most már ezt is
kiregisztrálja). Újraindítás nélkül nem reprodukálható.

**Ha megint előjön:** `mdls -name kMDItemContentType <fájl>` — ha nem
`dev.local.qlall.video.matroska`, akkor a típus a hibás; `make reload`, majd
Finder újraindítás.

---

## 📜 ISSUE-1 nyomozás — történeti jegyzet (tömörítve)

A gyökér-ok megtalálása előtt hét hipotézis dőlt meg, mindegyik **kizárva**:
UTI-ütközés a QuickNFO-val · hiányzó `QLThumbnailMinimumDimension` (a QuickNFO-nak sem volt) ·
`UTImportedTypeDeclarations` vs `UTExportedTypeDeclarations` · „a rendszer text-thumbnailere
mindig nyer" (a QuickNFO ugyanezzel a conformance-szel *működött*) · „a preview claim elnyomja
a thumbnailt" (a preview letiltva sem indult a thumbnail) · érvénytelen UTI a listában ·
dyld-hiba a `QLAllKit.framework` betöltésekor (a bináris közvetlen futtatása
`An XPC Service cannot be run directly`-t ad → a `main()` lefutott).

Ellenőrizve és RENDBEN volt közben: `pluginkit -mvvv -i` (`+`, helyes SDK/Path/Parent Bundle),
a teljes `Info.plist`, ad-hoc `codesign`, `LC_RPATH`, UTI-feloldás, `nm` öröklési lánc
(`ThumbnailProvider` → `ThumbnailHostProvider` → `QLThumbnailProvider`), nincs crash report.
Kontroll-teszt: a `QuickNFO` **ad-hoc** buildje sem indult el → nem az aláírás volt a gond.
A `@objc(ThumbnailProvider)` + bare `NSExtensionPrincipalClass` kísérlet visszavonva.

## 🔧 Eszköz-tanulságok (fontos, ne ismételjük)

| Eszköz | Verdikt |
|---|---|
| `qlmanage -t -s 512` | ❌ **NEM alkalmas** thumbnail extension tesztelésére. macOS 26-on mindig „produced one thumbnail"-t írt és a **rendszer** renderjét adta; macOS 27.2.1-en pedig **lefagy** minden olyan fájlon, amire a rendszernek nincs saját thumbnailje (`.go`, `.mkv`, ismeretlen kiterjesztés — mérve, 10 s után ki kellett lőni). A dark mode-os fekete hátterű kimenet félrevezető — nem a mi renderünk. Bizonyíték: a `fittingSize` + stem-darkening javítás után a PNG-k **bit-azonosak** maradtak (47258 / 27038 bájt). |
| `QLThumbnailGenerator.generateBestRepresentation` (saját `/tmp/thumbtest`, `/tmp/ThumbTest.app`) | ❌ Harmadik feles thumbnail providert **nem hív**. A QuickNFO-t sem hívta, a VidPreview-ra `Code 102`. Mindig **44979 bájt** = a rendszer text-thumbnailer aláírása 512px-en. |
| **Finder ikon-nézet + `pgrep` + `log stream`** | ✅ **Az egyetlen érvényes tesztelő.** |
| `screencapture` | ❌ Nincs Screen Recording jogosultság → nem tudok screenshotot készíteni. A vizuális ellenőrzés a felhasználón. |
| `pluginkit -m -v -p com.apple.quicklook.thumbnail` | ⚠️ `(no matches)`-t ad **akkor is, ha van** regisztrált extension. ID szerint kell kérdezni: `pluginkit -mvvv -i <id>`. |
| `lsregister -kill` | ❌ Eltávolítva ebből az OS-ből. Csak `lsregister -f <path>`. |
| `timeout` | ❌ Nincs a rendszeren → háttérbe indítás + `sleep` + `kill`. |
| `log stream` predikátum `&&`-elt zsh egysorosban | ❌ `zsh:log:2: too many arguments` → külön `.sh` scriptbe. |
| `rtk err` xcodebuild kimeneten | ❌ Hamis „no errors". Használd: `grep -E "error:\|ARCHIVE\|BUILD"`. |
| plist szerkesztés szöveges kereséssel | ❌ Elhasal az indentálás miatt → `plutil -replace <keypath> -json '...' <file>`. |
| **`python3 -c "import ctypes; ctypes.CDLL('<bináris>')"`** | ⭐ Azonnali dyld-diagnosztika bármilyen bundle/dylib binárisra. A hibaüzenet **felsorolja az ÖSSZES kipróbált rpath utat** → így derült ki egy `@executable_path` vs `@loader_path` hiba (ISSUE-6), amit sem a build, sem a `codesign`, sem az `otool` nem jelzett. |
| `mdimport -t -d1\|-d3 <file>` | ✅ Megmutatja, milyen UTI-t lát a **Spotlight** a fájlon (nem mindig ugyanazt, mint a LaunchServices), és hogy van-e rá importer: `with plugIn <path>` vagy `with no plugIn`. `-d3` a maximum (nem `-d4`). |
| Apple doksi `webfetch`-csel | ❌ JS-renderelt („This page requires JavaScript"). Helyette: `curl https://developer.apple.com/tutorials/data/documentation/<path>.json`. |
| `rtk grep -n "a\|b"` | ⚠️ A kiterjesztett `|` alternatíva nem működik → `\|` escape-elt forma. Log-fájlokhoz `rtk grep -a`, pontos tartalomhoz `sed -n 'N,Mp' \| cut -c1-200`. |

---

## 📋 Újrahasználható eljárások

A kézi receptek helyett a `Makefile` a mérvadó — a targetek kommentjei leírják, mit miért
csinálnak (stale LaunchServices regisztrációk kivezetése, az archive törlése telepítés után,
`ThumbnailsAgent` újraindítása).

| Cél | Parancs |
|---|---|
| Build + telepítés | `make build && make install` |
| Preview egy fájlra | `make preview F=<fájl>` |
| Thumbnail a Finder ikon-nézetében (az egyetlen érvényes teszt) | `make finder-test F=<fájl>` |
| Élő log | `make logs` |
| Regisztrált / engedélyezett extensionök | `make status` |
