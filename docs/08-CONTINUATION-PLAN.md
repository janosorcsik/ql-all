# 08 — Folytatási terv (2026-07-27)

> **Történeti dokumentum.** A kutatás/tervezés idején készült, és egyes részei
> azóta megváltozott terveket írnak le (pl. Spotlight importer, VidCore/AVPlayer-es
> videó, 13 appex). A jelenlegi állapotot a gyökérben lévő `README.md` írja le.

Ez a dokumentum az **újraindítás utáni** munkamenet belépési pontja. Minden mérés
és döntés, ami a tervhez kellett, itt van — nem kell újra kikutatni.

Kapcsolódó doksik: `05-UTI-CATALOG.md §0` (UTI-conformance szabály),
`06-ARCHITECTURE-PLAN.md` (architektúra), `99-KNOWN-ISSUES.md` (8 platform-akadály).

---

## 0. A felhasználó teendői (újraindítás előtt)

```bash
# 1) Töröld ezeket az appokat:
#    /Applications/Unfold.app
#    /Applications/Book Preview.app
# 2) Ürítsd a Kukát  ← FONTOS: a Kukában lévő appok UTI-deklarációi is élnek
#    (Unfold ×3, Book Preview ×2, PreviewText ×1 másolat van ott)
# 3) Opcionális, de hasznos (ISSUE-7, .mkv Finder item info):
sudo killall mds mds_stores
# 4) Reboot
```

A **Transmission maradhat** — elég letiltani a preview extensionjét:
`pluginkit -e ignore -i org.m0k.transmission.QuickLookExtension`

---

## 1. Első lépés újraindítás után: UTI-újramérés

```bash
/tmp/utidump srt ass ssa sbv sub lrc ttml rar cbz cbr tex latex ltx bib \
             mobi azw azw3 prc epub torrent csv tsv mmd mermaid
lsregister -dump | grep -c "gg.flew.unfold"      # várt: 0
lsregister -dump | grep -c "se.parotid"          # várt: 0
pluginkit -m -v | grep -v "^ *com.apple"
```

⚠️ A saját exported UTI-t **csak a mérés után** szabad beírni, mert a `dyn.*`
azonosítót is fel kell venni a `UTTypeConformsTo`-ba (különben nem nyerünk).
Ha `/tmp/utidump` nincs meg: `swiftc -O /tmp/qlall-logs/utidump.swift -o /tmp/utidump`
(vagy újraírni — `UTType(filenameExtension:)` + `.supertypes`).

---

## 2. Jelenlegi állapot (ami már kész és telepítve van)

| Csoport | Preview | Thumbnail | Motor |
|---|---|---|---|
| Video | ✅ `video.preview` | ✅ `video.thumbnail` | kétsávos: AVPlayerView (.mp4) / VidCore (.mkv) + `VideoTransportBar` |
| NFO | ✅ `nfo.preview` | ✅ `nfo.thumbnail` | CP437 + SAUCE, ASCII art thumbnail |
| Code | ✅ `code.preview` | — | saját `LanguageSpec` tokenizer, SQL + LOG mód, catch-all |
| Markdown | ✅ `markdown.preview` | — | swift-markdown → NSAttributedString |
| Subtitle | ✅ `subtitle.preview` | — | SwiftSubtitles → NSTableView |
| EPUB | ✅ `epub.preview` | — | libarchive + saját OPF/NCX parser |
| Archive | ✅ `archive.preview` | — | libarchive + NSOutlineView |

Plusz: `QLAllVideoMetadata.mdimporter` (Finder „Show item info"),
`QLAllVideoSpotlight` (CSImportExtension, passzív).

`make status` → 10 appex `+`.

---

## 3. Bugfixek

### B1 — Code preview: csak a sorszámok látszanak 🔴
**Gyökér-ok megtalálva.** `Groups/Code/CodePreviewRenderer.swift:145`
→ `textView.isRichText = false`, majd a 169. sorban
`textView.textStorage?.setAttributedString(attributed)`.
Az `NSTextView` `isRichText = false` állapotban **elveti az `NSAttributedString`
összes attribútumát** (Apple doksi: „Setting this property to false removes all
attributes from the text storage") → nincs szín, nincs font.

**Fix:** a 145. sor törlése.

Ellenpélda a helyes mintára: `Rendering/MonospaceTextView.swift` (NFO) előbb
`NSTextStorage(attributedString:)`-t épít és **azzal együtt** hozza létre a text
view-t (37. sor), csak utána állítja `isRichText = false`-ra (40. sor) — üres
storage-on az ártalmatlan.

### B2 — Archive: nincsenek ikonok
`Groups/Archive/ArchivePreviewRenderer.swift` — a `cell(_:monospaced:colour:alignment:)`
(134–153. sor) csak `NSTextField`-et rak az `NSTableCellView`-ba, `imageView` sehol.

**Fix:** a Name kolumna cellájába 16pt `imageView`:
- mappa → `NSImage(named: NSImage.folderName)`
- symlink → `NSImage.link`
- fájl → `NSImage(contentsOfFile: "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/GenericDocumentIcon.icns")`

Referenciák: `QLArchives/Common/CellFormatter.swift:18-25`,
`glance/QLPlugin/Views/PreviewVCs/OutlinePreviewVC.swift:92-111` (`IconTransformer`).

### B3 — EPUB olvashatóság
A görgetés / TOC-horgony / TOC-kinyitás **már javítva van**, csak az Unfold nyerte
a `.epub`-ot, ezért nem látszott. Ami még kell:
- alap betűméret 14 → **16pt** (`XHTMLAttributedBuilder`)
- sorköz 1.25 → **1.4**
- `textContainerInset` 24×20 → **32×24**, és max szövegszélesség ~700pt (centrálva)
- fejezet-váltásnál görgetés a tetejére, ha nincs fragment

### B4 — Log renderelés egyszerűsítése (felhasználói kérés)
`Groups/Code/LogHighlighter.swift` — a 12 szabályból **kettő marad**:

| Elem | Megjelenés |
|---|---|
| **Időbélyeg** | teal (ISO-8601, syslog `Jul 27 14:32:01`, `[14:32:01]`, epoch) |
| **Log szint** | `FATAL`/`CRITICAL`/`PANIC` piros bold · `ERROR` piros · `WARN`/`WARNING` sárga · `INFO` kék · `DEBUG` szürke · `TRACE` halvány szürke |
| minden más | alap szövegszín, semmi kiemelés |

Törlendő szabályok: exception osztálynév, stack frame sorok, HTTP metódus +
státuszkód, `[logger]` név, idézett stringek, URL/útvonal, IP:port, UUID/hex,
mértékegységek (`142ms`, `3.4 MB`), logfmt `key=`, számok, beágyazott JSON.

**Sorszámok maradnak** (`LineNumberGutter`, `NSRulerView`).
Mellékhaszon: 12 `NSRegularExpression` helyett 2, és nem kell az átfedés-elnyomó rendezés.

---

## 4. UTI-visszahódítás (a mérés után)

Ezek most az Unfold / Book Preview kezében vannak; törlés után `dyn.*`-ra esnek.

| Csoport | Kiterjesztések | Jelenlegi tulaj |
|---|---|---|
| Subtitle | `srt ass ssa sbv sub lrc ttml` | Unfold (`gg.flew.unfold.subtitle-*`) |
| Archive | `rar cbz cbr` | Unfold (`gg.flew.unfold.rar-archive`) + Book Preview (`se.parotid.bookpreview.comic-{zip,rar}`) |
| Code | `tex latex ltx bib` | Unfold (`gg.flew.unfold.latex-source`) |
| MOBI (új) | `mobi azw azw3 prc` | Book Preview (`se.parotid.bookpreview.mobipocket`) |

**Két lépés csoportonként:**
1. `App/Info.plist` → új `UTExportedTypeDeclarations`, `UTTypeConformsTo = [public.data]`
   **+ a mért `dyn.*` azonosító** (ez abszorbeálja a dinamikus típust).
2. **Öv és nadrágtartó:** a régi `gg.flew.unfold.*` / `se.parotid.bookpreview.*`
   típusneveket is beírni a megfelelő appex `QLSupportedContentTypes` listájába.
   Ha valaha visszakerül valamelyik app, akkor is mi nyerünk — a közvetlen claim
   bizonyítottan üt (`.md` és `.vtt` méréssel igazolva).

---

## 5. Új csoportok

### 5.1 Torrent — `dev.local.qlall.torrent.preview` (preview only)

**UTI szabad:** `torrent → org.bittorrent.torrent [public.item, public.data]`.
Sem legacy `.qlgenerator`, sem Apple `.secure` thumbnail extension nem claimeli
→ közvetlenül claimeljük, **nem kell saját UTI**.
Egyetlen konkurens: `org.m0k.transmission.QuickLookExtension` (4.1.3) → letiltani.

**Átemelhető forrás** (`torrent-preview/`, README szerint MIT, LICENSE fájl nincs):
- `QuickLookTorrentPreviewExtension/BencodeDecoder.swift` (152 sor) —
  **byte-range tracking** minden node-on, ez kell az info hashhez (a nyers
  `info` dict bájtjait SHA-1-ezzük, nem újrakódolva)
- `TorrentParser.swift` (150) — `announce`, `announce-list`, `piece length`,
  single-file (`length`) és multi-file (`files[].path/.length`), per-fájl piece span
- `TorrentMetadata.swift` (36)

**Megjelenítés:** ugyanaz az `NSOutlineView` mint az Archive-nál (Name ikonokkal /
Size), **valódi könyvtárfa** a lapos `path` komponens-listákból szintetizálva
(a `torrent-preview` csak lapos listát adott). Az `ArchiveDocument.Node` +
`buildTree` mintája újrahasználható.

**Fejléc-sáv:** `név · N fájl · 4.2 GB` + info hash (SHA-1, CryptoKit `Insecure.SHA1`)
+ **magnet link** + tracker lista + piece size + creation date + created by +
comment + private flag. (A `torrent-preview`-ból ezek hiányoztak.)

### 5.2 Tabular — CSV / TSV táblázat-nézet

Új `TabularDocument` + `TabularPreviewRenderer` (`NSTableView`, dinamikus oszlopok).

**Automatikus fejléc-detektálás** (felhasználói kérés: „akkor jelenjen meg ha van
tényleg fejléc"): az első sor akkor fejléc, ha
(a) nincs benne szám-szerű cella, de a 2–4. sorban van, **vagy**
(b) az első sor minden cellája egyedi és rövidebb az átlagos cellahossznál.
Ha nincs fejléc → `1, 2, 3…` oszlopnevek.

RFC-4180 idézőjel-kezelés (`""` escape), `,` / `;` / `\t` auto-elválasztó felismerés.
50 000 sor limit.

**Nem kell új appex** — a Code appex már claimeli a
`public.comma-separated-values-text` és `public.tab-separated-values-text`
típusokat; csak a routing kell a `CodePreviewRenderer` helyett.

Teszt-anyag: `~/Downloads/sample-1.tsv` (36 sor, max **27 oszlop**, sok üres
cellával — jó stressz-teszt), `~/.Trash/claims.csv` (valódi fejléces CSV).

### 5.3 MOBI / AZW / AZW3 — saját Swift parser (felhasználói döntés)

**Nem libmobi** — minimál saját parser, ~400 sor, nulla függőség.

1. **Palm Database (PDB) header** (78 bájt) → rekord-tábla (`numRecords`,
   offsetek) → 0. rekord = PalmDOC header + MOBI header + EXTH.
2. **EXTH metadata**: 100 szerző, 101 kiadó, 103 leírás, 104 ISBN, 105 tárgy,
   106 kiadás dátuma, **201 cover offset**, **203 thumbnail offset**.
3. **Thumbnail = a borítókép** → `firstImageIndex + coverOffset` rekord → ImageIO.
   Itt **lesz** thumbnail: a Book Preview törlése után senki nem versenyez.
   ✅ Ellenőrizve: az Apple `Books.app` `BooksThumbnail.appex` claimje csak
   `com.apple.ibooks*` + `org.idpf.epub-*` — a mobipocket **nincs** benne.
4. **Szöveg**: PalmDOC LZ77 kicsomagolás (~60 sor) → HTML → a meglévő
   `XHTMLAttributedBuilder`.
5. **AZW3 (KF8)**: a belseje EPUB-szerű rekord-szerkezet; ha nem sikerül,
   a metadata + borító akkor is megjelenik.
6. **HUFF/CDIC tömörítés vagy DRM** → metadata + borító + „a tartalom nem
   olvasható" üzenet (nem crash, nem throw).

**Referencia:** `QLMobi/` (legacy `.qlgenerator`, GPL-3+, **nem másolható kód**,
csak a formátum-ismeret és a UTI-deklaráció mintája):
```
net.fabiszewski.mobi → [public.data, public.composite-content]
extensions: mobi, azw, azw3, azw4, prc, pdb
dyn.* : dyn.ah62d4rv4ge80455cre, ...80c8x1, ...80c8x1gq, ...80c8x1gu, ...81a6xd, ...81a3dc
```
⚠️ A `.pdb` **ne** kerüljön bele — túl általános Palm konténer.

### 5.4 Mermaid — CSAK Markdown fenced blokkokban (felhasználói döntés)

**SPM:** `https://github.com/lukilabs/beautiful-mermaid-swift` from 1.0.0,
product `BeautifulMermaid`. MIT, **natív** (nincs WKWebView, nincs JavaScriptCore,
nincs hálózat), macOS 12+. Egyetlen függősége: `lukilabs/elk-swift` from 1.0.2
(EPL-2.0 — gyenge copyleft; saját használatnál, terjesztés nélkül rendben).

**Bekötés — egyetlen hely:**
`Groups/Markdown/MarkdownAttributedBuilder.swift`, az
`append(codeText:language:to:indent:)` metódus (134–167. sor). Ha a nyelv
`mermaid` vagy `mmd`:
```swift
let image = try MermaidRenderer.renderImage(source: codeText)   // NSImage macOS-en
let attachment = NSTextAttachment()
attachment.image = image
```
→ `NSTextAttachment` a szövegfolyamba. Hibás diagram vagy nem támogatott típus
→ **visszaesik a mostani forráskód-blokkra** (`highlight(...)` ág).

Támogatott: flowchart (`graph TD/LR/BT/RL`), `stateDiagram-v2`, sequence, class,
ER, `xychart-beta`. 17 beépített téma (`.tokyoNight`, `.dracula`, `.nord`,
`.catppuccinMocha`, `.githubDark`…).
Korlátok: nincs HTML a node-címkékben, nincs click callback, nincs FontAwesome,
nincs `<br>` többsoros címke.

A `.mmd` / `.mermaid` fájlok **maradnak a Code csoportban** forrásként (a `Languages`
táblában nincs `mmd` spec, tehát nyers monospace).

---

## 6. Amit NEM lehet megoldani (platform-korlát)

| | Miért |
|---|---|
| `.avi`, `.webm`, `.mp4`, `.mov`, `.m4v` | `public.movie`-ra conformálnak → legacy `Movie.qlgenerator` (preview) + Apple `AudiovisualThumbnailExtension` (`.secure` pont, thumbnail). Explicit `public.mpeg-4` claimmel is mérve — nem nyerhető. Lásd ISSUE-3/4/5. |
| `.ts` (TypeScript) | `public.mpeg-2-transport-stream`-nek látja a rendszer. A Video csoport 188-bájtos `0x47` sync-szimattal adja vissza a Code-nak, ha nem valódi TS. |
| `.stl` | 3D model (`public.standard-tesselated-geometry-format`) — felhasználói döntés: kihagyjuk. |

---

## 7. Végrehajtási sorrend

1. **Felhasználó**: app-törlés + Kuka ürítés + reboot ✅
2. UTI-újramérés (§1)
3. **B1 + B2 + B3 + B4** bugfix → `make build install` → gyors `qlmanage -p` kör
4. UTI-visszahódítás (§4)
5. **Tabular** (CSV/TSV) — §5.2
6. **Torrent** csoport — §5.1
7. **MOBI** csoport — §5.3
8. **Mermaid** — §5.4
9. Teljes regressziós kör: `~/Downloads/` sample fájlok + `TestFiles/`
10. Doksik: `05-UTI-CATALOG.md`, `06-ARCHITECTURE-PLAN.md`, `99-KNOWN-ISSUES.md`

**Végállapot: 9 csoport, 13 appex** — Video (preview + thumbnail + spotlight),
NFO (preview + thumbnail), MOBI (preview + thumbnail), Code, Markdown, Subtitle,
EPUB, Archive, Torrent (mind preview) + `QLAllVideoMetadata.mdimporter`.

---

## 8. Emlékeztetők a munkamenethez

```bash
cd ql-all
make build            # xcodegen + xcodebuild install → build/Root (inkrementális)
make install          # + lsregister purge + pluginkit + open/quit (ExtensionKit election!)
make status           # pluginkit -mvvv minden appexre
make preview F=<file> # qlmanage -p
make finder-test F=<file>   # az EGYETLEN érvényes thumbnail-teszt
make logs
```

**Vasszabályok:**
- `qlmanage -t` és `QLThumbnailGenerator` **nem hívja** a harmadik feles thumbnail
  providert — mindig a rendszer renderét adja. Csak `make finder-test` érvényes.
- A thumbnail daemon **`com.apple.quicklook.ThumbnailsAgent`** (nem `thumbnaild`),
  csak `pkill -9 -f` öli meg.
- A thumbnail cache **tartalom-hash** alapú → minden teszthez egyedi tartalmú fájl.
- `make install` végén **kötelező** `open -a QLAll` + `quit` — ez tartja fenn az
  ExtensionKit user electiont.
- A thumbnail appex `NSExtensionPointIdentifier`-ét **SOHA ne módosítsd** — az
  election elvesztése kézi felhasználói beavatkozást igényel.
- Saját exported UTI **csak `public.data`**-ra conformáljon (+ a mért `dyn.*`-ra).
- Plist szerkesztés: `plutil -replace <kulcs> -json '...'`. A `plistlib` **kitörli
  a kommenteket** → előtte backup.
- `rtk grep`: `|` helyett `\|`, log-fájlhoz `-a`. Build-hibához:
  `make build > /tmp/qlall-logs/build.log 2>&1; grep -E "error:|INSTALL (SUCCEEDED|FAILED)" ...`

**Nyitott, felhasználóra váró:** ISSUE-7 — `.mkv` Spotlight stale UTI-cache
(`uk.tarun.vidcore.mkv`). `sudo killall mds mds_stores`, ha nem elég
`sudo mdutil -E /`. Az importer bizonyítottan jó: `.mk3d`-n 35 attribútum,
`duration=5`, 854×480.

---

# 9. VÉGLEGES DÖNTÉSEK (2026-07-27, interjú lezárva)

Ez a fejezet **felülírja** a fentiek egyes részeit. Ha ellentmondás van,
**ez a fejezet nyer**.

## 9.0 Alapszabály — SEMMIT NEM TÖRLÜNK 🔴

> „semmit se töröljonk" · „Ezeket is hagyjuk békén — semmi törlés" ·
> „amiket eddig támogattunk azt ne töröljük, vond vissza ezeket"

Minden hátralévő munka **kizárólag additív**. Konkrétan:

- `Languages.swift` **100%-ban marad** — mind a ~19 `LanguageSpec` (a `java` és
  `perl` is), és minden `byExtension` / `byBasename` / `byLanguageName` bejegyzés.
- `App/Info.plist` **mind a 69 saját UTI-ja marad** — beleértve a „nem használt"
  nyelvekét is (astro, clojure, elixir, erlang, fish, graphql, haskell, jsonnet,
  kotlin, nix, ocaml, podspec, prisma, proto, rust, scala, solidity, sqlscript,
  svelte, vim, wasm, zig, gradle) és a `markdown.*` (md, mdx, mdown, mkd, qmd, rmd).
- Video (mind a 20 `video.*` UTI), Subtitle (mind a 6 + teljes SwiftSubtitles kör),
  Archive / NFO / EPUB / Code / Markdown — **teljes szélességben marad**.

A korábbi „szűkítés / trim" ág **érvénytelen**.

## 9.1 Állapot-korrekciók a fenti fejezetekhez

- **§0 elavult:** az Unfold.app és a Book Preview.app **már törölve van**
  a `/Applications`-ből, és **nincs a Kukában sem**. Csak elavult LaunchServices
  DB-bejegyzések maradtak. A 12 db `gg.flew.unfold` találat mind
  `gg.flew.unfold**ed**` (nem kapcsolódó OAuth napló-app); a plugin subtitle/comic
  UTI-neveire **nulla** találat. A `/Volumes/Unfold` útvonalak árva hivatkozások
  (csak a Macintosh HD van csatolva).
- **§4 elavult:** a „Jelenlegi tulaj" oszlop már nem érvényes — ezek a
  kiterjesztések most `dyn.*`-ra esnek. A visszahódítás **1. lépése** (saját
  exported UTI a mért `dyn.*`-szal) kell; a 2. lépés (öv és nadrágtartó)
  opcionális, de ártalmatlan.
- **Takarítás rebootnál (Döntés 1):** teljes LaunchServices újraépítés kell.
  ⚠️ A `-kill` kapcsolót az újabb macOS **eltávolította**
  („The -kill option has been removed because it was dangerous and no longer
  useful"), és a `-domain` sem létező kapcsoló. A mai megfelelő a **`-delete`**:
  ```bash
  /System/Library/Frameworks/CoreServices.framework/Frameworks/\
  LaunchServices.framework/Support/lsregister -delete
  ```
  → „Delete the Launch Services database file. You must then reboot!"
  utána **reboot**. Az adatbázis a bootnál nulláról épül újra.

  A `lsregister` mai érvényes kapcsolói: `-delete -seed -lint -lazy n -r -R -f
  -u -v -gc -dump [table] -h`; a domainek az `-apps` / `-libs` / `-all`
  kapcsolókkal adhatók meg (`system`, `local`, `network`, `user`).

## 9.2 Bugfixek — véglegesített forma

| | Döntés |
|---|---|
| **B1** 🔴 | `CodePreviewRenderer.swift:145` **törlés** (`textView.isRichText = false`). A 169. sori `setAttributedString` előtt fut → minden attribútumot elvet. |
| **B2** | Archive Name-cella: 16pt `NSImageView`. Mappa → SF Symbol `folder.fill` (accent). Symlink → link glyph. Fájl → **`NSWorkspace.shared.icon(forFileType:)`** kiterjesztés szerint (valódi rendszer-ikon fájltípusonként). |
| **B3** | Mind: alap 14→**16pt** (`XHTMLAttributedBuilder.swift:222`), `lineHeightMultiple` 1.25→**1.4** (266. sor), `textContainerInset` 24×20→**32×24** (`EPUBPreviewRenderer.swift:150`), max ~**700pt** centrált oszlop, fejezetnyitáskor **görgetés a tetejére**, ha nincs fragment (`scroll(to:)`, 233. sor). A fejlécek a 16pt alapról skálázódnak. |
| **B4** | **Kettőre** csökkentés: időbélyeg = teal; szint = FATAL/CRITICAL/PANIC piros bold · ERROR piros · WARN/WARNING sárga · INFO kék · DEBUG szürke · TRACE halvány szürke. A többi ~14 szabály törlendő. Sorszám-gutter marad. |

> Megjegyzés B4-hez: a fájl jelenleg **~16** szabályt futtat (nem 12) —
> `LogHighlighter.swift` 108–158. sor.

## 9.3 Döntés 6 — Config csoport: NINCS külön appex

A `plist` / `ini` / `cfg` / `conf` / `env` **marad a Code csoportban**.
Indok: a `cfg`/`conf` már a `dev.local.qlall.code.conf`, az `env` a
`dev.local.qlall.code.dotenv` UTI alatt működik, az `ini`/`plist` pedig a Code
catch-all + `toml`/`markup` spec révén már színezve jelenik meg. Külön appex
UTI-átköltöztetést igényelne (= szűkítés, tilos) érdemi haszon nélkül.

## 9.4 Döntés 7 — AsciiDoc (`.adoc`): marad plain text

Nincs parser, nincs spec, nincs mapping. A Code catch-all már olvashatóan
megjeleníti monospace-ben. Nincs érett natív Swift AsciiDoc lib, és nem szerepel
a felhasználó profiljában.

## 9.5 Döntés 8 — MS-ökoszisztéma syntax highlight (additív)

Mindegyik **már most is** megjelenik plain textként; ez csak színezést ad hozzá.

| Kiterjesztés | Saját UTI | Spec |
|---|---|---|
| `xaml` | **új** `dev.local.qlall.code.xaml` | meglévő `markup` (XML) |
| `cshtml` | **új** `dev.local.qlall.code.cshtml` | meglévő `markup` (HTML-dominás; a `@`-kódszigetek színtelenek maradnak — elfogadva) |
| `razor` | **új** `dev.local.qlall.code.razor` | meglévő `markup` |
| `bicep` | **új** `dev.local.qlall.code.bicep` | **új** könnyű `bicep` spec |
| `ps1` | **már létezik** (`dev.local.qlall.code.powershell`) | **új** könnyű `powershell` spec |

- **bicep spec:** kulcsszavak `param var resource module output targetScope if for
  func type import metadata existing`; `//` sor- és `/* */` blokk-komment;
  `'...'` string; típusok `string int bool object array`.
- **powershell spec:** kulcsszavak `function param if foreach while switch return
  begin process end`; `$` sigil változók; `#` sor- és `<# #>` blokk-komment;
  `"..."` és `'...'` string.

Saját UTI sablon (a meglévő `vue` deklaráció mintájára):
`UTTypeConformsTo = [public.data]` · `UTTypeIdentifier = dev.local.qlall.code.<név>` ·
`UTTypeTagSpecification → public.filename-extension = [<ext>]`.

## 9.6 Döntés 9 — LaTeX (`.tex` / `.latex` / `.ltx`)

**Nincs új appex.** Új `dev.local.qlall.code.tex` UTI (`public.data`), és a Code
appexen **belüli** routing egy új `LaTeXDocument` + `LaTeXPreviewRenderer` felé.
Ha az értelmezés bármiért elhasal → **visszaesés sima monospace forrásra**
(sosem üres / törött nézet).

**Kutatási eredmény (végleges, két külön mélyfúrás):** nincs olyan natív
Swift/ObjC lib, ami **teljes** LaTeX dokumentumot renderelne NSView-ba WebView/JS
nélkül — minden natív opció **csak matek-mód**. Ezért saját **LaTeX-részhalmaz
interpreter** készül, a matek pedig **SwaTex**-szel.

- **SwaTex** — `https://github.com/PhraseHQ/SwaTex.git` from `0.5.0`, MIT
  (fontok SIL OFL 1.1), macOS 15+ (a projekt célja 26.0, tehát nem korlát),
  tiszta Swift 6, **nincs JS / WebView / DOM**, ~99.9% KaTeX-lefedettség.

**Interpreter hatóköre** (a felhasználó valódi CV-mintája alapján:
`~/Downloads/test/xml.tex`, 183 sor, `\documentclass[11pt]{article}`):

- **Preambulum eldobása:** `\documentclass`, `\usepackage`, `\input`,
  `\pdfgentounicode`, `\titleformat`, `\titlerule`, `\renewcommand`, `\setlist`,
  `\labelitemi`, `\pagestyle`, `\raggedright`, `\geometry`. Csak a
  `\begin{document}` belseje renderelődik.
- **Struktúra:** `\section*` / `\section` → bold + nagy fejléc + vízszintes vonal;
  `itemize` + `\item` → felsorolás; üres sor → bekezdés.
- **Inline:** `\textbf` / `\textit` / `\emph` / `\texttt`; `\Huge`…`\tiny`
  méretskála (csoport-hatókörű); `\centerline` / `\begin{center}` → középre;
  `\href{url}{szöveg}` és `\url` → kék aláhúzott link; `\\` / `\newline` → sortörés;
  `\hfill` → jobbra igazítás / tab-stop; `\vspace{n}` → függőleges rés (negatív
  levágva); `\# \% \& \_ \$ \{ \} \~ \^` → literál; `~` → nbsp; `%` → komment a
  sor végéig.
- **Matek:** `$...$`, `$$...$$`, `\[...\]`, `\begin{equation|align}` → SwaTex
  `NSImage` `NSTextAttachment`-ként (hiba esetén az adott részlet monospace forrása).
- **Ismeretlen parancs:** `\foo{arg}` → az `arg` renderelődik, a parancs eldobva;
  `\foo` → eldobva.
- **Vállalt korlátok v1-ben:** nincs `tabular` / táblázat, float, bibliográfia,
  tetszőleges makró. (`\hfill` oszlopok **vannak**.)

## 9.7 Döntés 10 — Tabular (CSV / TSV)

A §5.2 marad, egy pontosítással: **routing a Code appexen belül** (a
`public.comma-separated-values-text` és `public.tab-separated-values-text`
típusokat a Code appex már claimeli — `CodePreview/Info.plist:106-107`), tehát
**nincs plist-módosítás és nincs új appex**. Minta az `NSTableView`-hoz:
`SubtitlePreviewRenderer.swift` (tábla: 29. sor, `numberOfRows`: 121,
`viewFor`: 125, `heightOfRow = 22`: 144). Parse-hiba → monospace fallback.

Teszt: `~/Downloads/test/Administrator_accessKeys.csv`, `~/Downloads/test/sample-1.tsv`.

## 9.8 Döntés 11+12 — Torrent

- **Saját új appex:** `QLAllTorrentPreview` (új `project.yml` target +
  `Extensions/Preview/TorrentPreview/{Info.plist,.entitlements}`, bundle id
  `dev.local.qlall.torrent.preview`), ami a `QLSupportedContentTypes`-ban
  **`org.bittorrent.torrent`**-et claimeli. **Nem kell saját UTI** — mérve:
  ez valódi, rendszer-szinten *exported* UTI (nem `dyn.*`), a Transmission
  bundle birtokolja, szabadon claimelhető.
- **Konkurens:** `org.m0k.transmission.QuickLookExtension` (4.1.3) **engedélyezve
  van** → `pluginkit -e ignore -i org.m0k.transmission.QuickLookExtension`.
  ⚠️ A Transmissionnek **legacy `.qlgenerator`-a is** van ugyanerre a típusra —
  teszteléskor figyelni kell rá.
- Indok az új appexre (szemben a LaTeX/Tabular „appexen belüli routing"
  döntéssel): a torrent típus **idegen** a Code-tól, és így marad a
  „családonként egy, külön kapcsolható appex" architektúra.
- **Nézet (Döntés 11):** dedikált `TorrentDocument` + `TorrentPreviewRenderer`
  saját AppKit outline view-val és gazdag fejléccel. **Csak logikát** veszünk át:
  a bencode parsert (`BencodeDecoder` + `TorrentParser` + `TorrentMetadata` a
  `torrent-preview/`-ból, MIT — az `L10n.tr` hívásokat sima stringre cserélve),
  és az `ArchiveDocument.buildTree` fa-szintetizáló **megközelítését**.
  Az **Archive kódjához nem nyúlunk** (az outline datasource/delegate közvetlenül
  `ArchiveDocument.Node`-ra kasztol — nem absztrakt, ezért nem újrahasználható).
  ~150 sor boilerplate duplikáció vállalva.
- Teszt-pár: `~/Downloads/test/single-file.torrent` (nincs `files` lista) és
  `multiple-file.torrent` (One Piece S2, 8 db `.mkv`, `piece length` 1 MiB,
  100+ tracker).

## 9.9 Döntés 13 — MOBI / AZW / AZW3

1. **Preview: a MEGLÉVŐ EPUB appexbe routolva** — a mobipocket UTI-t felvesszük
   az EPUB appex `QLSupportedContentTypes` listájába, és újrahasználjuk az
   `XHTMLAttributedBuilder`-t. Nincs új preview target. (Az appex fogalmilag
   „Books" lesz; a bundle id maradhat `dev.local.qlall.epub.preview`.)
2. **Thumbnail: ÚJ dedikált appex** az `Extensions/Thumbnail/` alatt
   (NFOThumbnail / VideoThumbnail minta másolása), borító ImageIO-val.
   ✅ **Megnyerhető:** az Apple `com.apple.iBooksX.BooksThumbnail` **csak**
   EPUB/iBooks típusokat claimel, a rendszeren **senki** nem claimel mobipocket
   típust, ezek a kiterjesztések most `dyn.*`-ra esnek.
   (Ellentétben az EPUB-bal, ahol a Books nyer — ezért nincs EPUB thumbnail,
   lásd `project.yml:341-343`.)
3. **Saját UTI:** `dev.local.qlall.book.mobipocket`, `UTTypeConformsTo =
   [public.data]`, kiterjesztések `mobi azw azw3 prc` — a `.pdb` **kimarad**.

A parser terve változatlan (§5.3). Teszt: `~/Downloads/test/sample-1.azw3`.

## 9.10 Mermaid — csak Markdownban

A §5.4 marad. Bekötési pont pontosítva: `MarkdownAttributedBuilder.swift`
**165. sor**, közvetlenül a meglévő `highlight(...)` hívás előtt. Ha a nyelv
`mermaid` / `mmd` → `BeautifulMermaid` `NSImage` → `NSTextAttachment`;
**bármilyen hiba esetén visszaesés** a mostani, szintaxis-színezett forrásblokkra.
(Ma ezek a blokkok amúgy is plain monospace-ként esnek át: a `highlight()` a
178–179. sorban ismeretlen nyelvnél korán visszatér.)

Az önálló `.mmd` / `.mermaid` fájlok **maradnak** a Code csoportban forrásként.

## 9.11 App ikon

Jelenleg **nincs** ikon: se `.xcassets`, se `.icns`, se `CFBundleIcon` /
`AppIcon` hivatkozás sehol (mérve). Döntés: **programozott ikon** — kis
Swift/AppKit script rajzol egy egyszerű lapos jelet → `sips` / `iconutil` →
`Assets.xcassets/AppIcon.appiconset`, és `CFBundleIconName` bekötése a
`project.yml`-be. Reprodukálható a Makefile-ból, nincs kézzel commitolt bináris.

## 9.12 Új SPM függőségek

| Lib | Cél | Licenc |
|---|---|---|
| `PhraseHQ/SwaTex` from 0.5.0 | LaTeX matek | MIT (fontok OFL 1.1) |
| `lukilabs/beautiful-mermaid-swift` from 1.0.0 (`BeautifulMermaid`) | Mermaid | MIT (+ `elk-swift` EPL-2.0) |

---

# 10. VÉGREHAJTÁSI SORREND (végleges — a §7 helyett)

1. **Felhasználó:** LaunchServices újraépítés (§9.1) + **reboot**
2. **UTI-újramérés** — §1 parancsa
3. **B1 + B2 + B3 + B4** (§9.2) → `make build` → `make install`
4. **UTI-kiegészítések:** xaml / cshtml / razor / bicep / tex /
   book.mobipocket saját UTI-k + a §4 visszahódítás 1. lépése
5. **Tabular** (CSV/TSV) — §9.7
6. **Torrent** — §9.8
7. **MOBI** — §9.9
8. **Mermaid** — §9.10
9. **LaTeX** + SwaTex — §9.6
10. **App ikon** — §9.11
11. **Regresszió** a `~/Downloads/test` teljes anyagán + doksi-frissítés
    (`05`, `06`, `08`, `99`)

**Célállapot:** minden meglévő csoport érintetlenül + új Torrent appex +
MOBI preview az EPUB appexben + MOBI thumbnail appex + Tabular és LaTeX routing
a Code appexen belül + Mermaid a Markdownban + új bicep/powershell spec +
új saját UTI-k (xaml, cshtml, razor, bicep, tex, book.mobipocket).

---

# 11. TESZT-ANYAG — `~/Downloads/test`

| Csoport | Fájlok |
|---|---|
| Video | `!sample.mkv` (195M), `sample-1.avi` (81M), `sample-1.webm` (22M), `sample-1.vob` (41M), `…[givinggreengyrfalcon].mp4` (11M), **`sample_960x540.ts`** (845K — *valódi* TS videó) |
| Code | `sample-1.{css,go,html,js,swift,svg}` |
| Markdown | `1.md` (16K) |
| Subtitle | `Obsession.2025.hun.srt` (108K), `subtitlewise_sample.{ass,sub,vtt}` |
| EPUB | `Animal Farm -- George Orwell.epub`, `Örökölt Sors -- Orvos-Tóth Noémi.epub` |
| Archive | `catalyst-ui-kit.zip`, `sample-1.{7z,rar,tar}` |
| Log | `Hadoop_2k.log`, `Mac_2k.log`, `Windows_2k.log` |
| NFO | `ACME-NFO.NFO`, `AYL-BUR.NFO`, `AYL-SWE.NFO`, `CPN-BP.NFO`, `CPN-LGC.NFO` |
| **Új munka** | `xml.tex` (LaTeX CV), `single-file.torrent`, `multiple-file.torrent`, `Administrator_accessKeys.csv`, `sample-1.tsv`, `sample-1.azw3` |
| Hatókörön kívül | `README.adoc` (plain text), `sample-1.webp` (Apple natív), `.DS_Store` (elutasítva) |

⚠️ **`.ts` elfogadási kritérium (a felhasználó 4× hangsúlyozta):** a `.ts`
**mindig TypeScript**, soha nem videó. A `sample_960x540.ts` viszont *valódi*
transport stream — ennek a **Video** csoportba kell mennie a 188-bájtos `0x47`
sync-szimat alapján. Ez a két eset együtt a `TransportStreamGuard` tesztje.
