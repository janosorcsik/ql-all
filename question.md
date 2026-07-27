# Kérdések és állapot — 2026-07-27 reggel

Végigcsináltam mindent, amit még hátra volt. **Mind a nyolc fázis kész**, a
`/Applications/QLAll.app` telepítve, 10 extension + 1 Spotlight importer engedélyezve.

---

## 1. 🔴 Egy dolog kell tőled: `sudo`

Az `.mkv` fájloknál a Finder „Show item info" sora (a hossz az ikon alatt) még nem
jelenik meg, mert a **Spotlight egy elavult UTI-cache-t tart**: a `.mkv`-t még mindig
a törölt VidPreview típusának (`uk.tarun.vidcore.mkv`) hiszi, pedig a LaunchServices-ben
már nyoma sincs. Az indexelés ki/be kapcsolása (amit lefuttattál) nem ürítette.

Próbáld meg ezt:

```bash
sudo killall mds mds_stores
```

Ha egy perc múlva sem változik, akkor a teljes újraindexelés kell (hosszú, de működik):

```bash
sudo mdutil -E /
```

Utána ellenőrizhető:

```bash
mdls -name kMDItemDurationSeconds ~/Downloads/torrent/<bármelyik>.mkv
```

Az importer maga bizonyítottan működik — `.mk3d` kiterjesztéssel (amit a VidPreview
soha nem deklarált, tehát nincs stale cache) 35 attribútumot ad vissza, benne a
`duration`-t, a felbontást és a kodeket.

---

## 2. Amit közben eldöntöttem helyetted (visszavonható)

### A thumbnail csak két csoportnál van

Ezt mondtad: *„videónál ugye mutatsz egy képet belőle, nfonál a grafikát, epubnál a
könyv borítóját, de a többinél semmi értelme"*.

Az EPUB azóta **kiesett** — lemértem, és az **Apple Books.app** saját thumbnail
extensionje ugyanazon a ponton **24-szer** indult el, a miénk **0-szor**. És pontosan
a könyvborítót rajzolja, amit mi is rajzoltunk volna. Elvehetnénk tőle a típust, de
akkor dupla kattintásra nem nyílna meg Booksban. Ezért kidobtam a mi EPUB
thumbnailünket.

| Csoport | Thumbnail |
|---|---|
| **Video** | ✅ képkocka / cover art |
| **NFO** | ✅ az ASCII art |
| EPUB | ❌ a Books már megcsinálja |
| Subtitle / Markdown / Code / Archive | ❌ a te döntésed |

### Az EPUB-hoz nem használtam külső könyvtárat

Az EPUBKit helyett a rendszer `libarchive`-ját + saját XML parsert írtam. Egy
függőséggel kevesebb, és a `libarchive`-ra az Archive csoport miatt úgyis szükség volt.

### Feliratok: nincs `.smi` / `.sami` / `.idx`

A SwiftSubtitles könyvtárnak nincs olvasója rájuk. Ami megy: **srt, vtt, ass, ssa,
sub, sbv, lrc, ttml**.

### `.mp4`-nél a rendszer playere marad

Ez platform-korlát, nem tudom megkerülni: a macOS beépített `Movie.qlgenerator`-ja
elsőbbséget élvez minden `public.movie`-ra conformáló típuson. Cserébe a `.mkv`
(és mk3d, divx, vob, wtv…) teljesen a miénk — ott van a saját playerünk az AVKit-stílusú
transport barral, és ott van thumbnail is, ami macOS-en eddig soha nem volt.

---

## 3. Amit érdemes végignézned

A `TestFiles/` mappában van mindenből egy minta. Nyisd meg őket Space-szel:

| Fájl | Mit nézz |
|---|---|
| `sample.nfo`, `sample-sauce.nfo` | a CP437 keret varratmentesen összeér-e; a SAUCE-osnál alul a szerző/csoport sor |
| `sample.md` | táblázat igazítása, a `> [!NOTE]` alert, a ```swift blokk színezése |
| `sample.swift`, `sample.sql`, `sample.py` | syntax highlight + sorszámok bal oldalt |
| `sample.log` | log szintek színe (ERROR piros, WARN sárga), stack trace, időbélyegek |
| `Dockerfile` | kiterjesztés nélküli fájl felismerése |
| `sample.epub` | bal oldalt a TOC — kattints egy alfejezetre, oda kell ugrania; és görgethetőnek kell lennie |
| `sample.srt`, `sample.vtt`, `sample.ass` | a felirat-táblázat |
| bármelyik `.mkv` | player + alul a transport bar (tekerés, hangerő, audio/felirat sáv választó) |
| `../QLArchives/test/_.7z`, `_.rar`, `_.deb` | a fa-nézet, mappák előre, méret/jogosultság/dátum |

Ha valamelyik nem stimmel, írd meg és javítom.

---

## 4. A dokumentáció naprakész

- `docs/06-ARCHITECTURE-PLAN.md` — mi hogyan épül fel, csoportonként, a megvalósult
  állapottal (nem a régi tervvel)
- `docs/05-UTI-CATALOG.md §0` — **a projekt legfontosabb szabálya**: mikor kell saját
  UTI-t deklarálni és mikor nem
- `docs/99-KNOWN-ISSUES.md` — **8 platform-akadály** és hogyan oldottam meg őket.
  Ez a legértékesebb fájl, ha valaha újra hozzányúlsz: benne van minden zsákutca is,
  hogy ne kelljen újra végigjárni.
