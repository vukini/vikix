#!/usr/bin/env bash
# tests/publish.sh — vikix publish: books from Markdown, EPUB and PDF.
#
#   The test book (tests/publish/: two tables, a listing, Esperanto,
#   Arabic) becomes an EPUB with its tables as row cards, its code without
#   highlighting (readers lose the spaces between spans) and indented, the right-to-left paragraph kept,
#   mimetype first and stored; one epubcheck rejects is kept as .rejected,
#   never as the book; the PDF builds in the face publish.yml names with
#   Amiri for the Arabic, and one Typst warned about (a face that isn't
#   there) is .rejected too; check builds both and leaves out/ alone; the
#   spelling goes to each language's dictionary, code never, and check
#   refuses a misspelt word until it's fixed or kept in words.txt; the
#   links are checked too (a #heading must be in the book, a file or an
#   image beside the text must be there, an address on the web must
#   answer: a local server stands in for the web, one that refuses HEAD
#   is asked with GET, 403 is alive, 404 and no answer are dead, a live
#   answer is kept a week and not asked again, no network leaves the
#   web's for next time) and check refuses a dead one; a build into out/
#   is a dated "published" entry at the top of the project's log.md,
#   committed when the log was clean, left when it wasn't, none for a book
#   that is no project and none with --no-log; the
#   e-ink fix is still the doc-to-epub skill's file when the skill is at
#   hand; vikix publish NAME finds a book in ~/src by its folder or its
#   publish.yml's name, and --send puts it on a Kindle, a Kobo, a BOOX
#   over MTP or adb, or --to a folder (stand-ins for gio and adb); new
#   starts a book that builds at once, adds the make line to a Makefile
#   already there, and never writes over a book; setup
#   refuses an epubcheck or dictionary download whose checksum differs,
#   asks for no sudo when the packages are there, and links the make
#   targets; uninstall takes away only what setup made.
#
# epubcheck and curl are stand-ins (the real one is Java, a minute to
# start; the download is the network). The building needs pandoc, Typst
# and Python's bs4, lxml and yaml: without them that part is skipped.

set -euo pipefail
export VIKIX_SWANK_PORT=9   # never the live desktop's Swank: vikix eval from a test goes nowhere
export EMACS_SOCKET_NAME=/nonexistent/emacs-server   # never the live desktop's Emacs: emacsclient from a test goes nowhere
unset VIKIX_AGENT VIKIX_DIR VIKIX_STATE   # the desktop session's: from an agent's shell they'd point a test at the real ~/vikix and state, and hide the keys
unset XDG_CONFIG_HOME XDG_DATA_HOME XDG_CACHE_HOME XDG_STATE_HOME DISPLAY
here=$(cd "$(dirname "$0")/.." && pwd)
real_home=$HOME   # for the doc-to-epub skill, when it is synced here
t=$(mktemp -d)
srv=""   # the stand-in web server, below
trap '[ -z "$srv" ] || { kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null; }; rm -rf "$t"' EXIT
export HOME="$t/home" VIKIX_STATE="$t/home/.local/state/vikix"
mkdir -p "$t/bin" "$VIKIX_STATE" "$HOME/src/books"
fail=0
check() { "${@:2}" || { echo "FAIL: $1"; fail=1; }; }
calls="$t/calls"; : > "$calls"
build="$here/lib/publish/build"

printf '#!/bin/sh\necho "epubcheck $*" >> %s\necho "No errors or warnings detected."\n' "$calls" > "$t/bin/epubcheck-ok"
printf '#!/bin/sh\necho "ERROR(RSC-005): a made-up error"\nexit 1\n' > "$t/bin/epubcheck-no"
chmod +x "$t/bin/"*

# The book, in a project folder of its own (as ~/src/living-series/NAME).
book="$HOME/src/books/small"
cp -r "$here/tests/publish" "$book"
# A face every machine with Typst has, so the test doesn't need Plex.
face=$(fc-list : family 2>/dev/null | grep -m1 -oE '^DejaVu Serif$|^Noto Serif$|^Liberation Serif$' || true)

# Existing files need no book project or build tools. Each transfer uses
# made-up media and backends; no reader or private document is touched.
real_converter=$(command -v ebook-convert || true)
original_path=$PATH
cat > "$t/bin/ebook-convert" <<'X'
#!/usr/bin/env python3
import os, pathlib, sys
with open(os.environ['CONVERT_CALLS'], 'a') as out:
    out.write(repr(sys.argv[1:]) + '\n')
if os.environ.get('CONVERT_FAIL'):
    pathlib.Path(sys.argv[2]).write_bytes(b'partial')
    sys.exit(1)
pathlib.Path(sys.argv[2]).write_bytes(pathlib.Path(sys.argv[1]).read_bytes())
X
chmod +x "$t/bin/ebook-convert"
export CONVERT_CALLS="$t/conversions"
: > "$CONVERT_CALLS"
media="$t/file-media"
mkdir -p "$t/files" "$t/file-reader" "$media/KINDLE/documents" "$media/KINDLE/system" "$t/conversion-tmp"
printf 'made-up EPUB contents' > "$t/files/a book [draft].EPUB"
printf 'made-up PDF contents' > "$t/files/paper.pdf"
printf '#!/bin/sh\nexit 0\n' > "$t/bin/gio"
printf '#!/bin/sh\necho "List of devices attached"\n' > "$t/bin/adb"
chmod +x "$t/bin/gio" "$t/bin/adb"
sendfile() {
  PATH="$t/bin:$original_path" TMPDIR="$t/conversion-tmp" VIKIX_MEDIA="$media" \
    VIKIX_GIO="$t/bin/gio" VIKIX_ADB="$t/bin/adb" bash "$here/bin/vikix-publish" "$@" 2>&1
}
original=$(sha256sum "$t/files/"*)
out=$(sendfile "$t/files/a book [draft].EPUB" --send) || true
check "an existing EPUB becomes AZW3 on a mounted Kindle: $out" cmp "$t/files/a book [draft].EPUB" "$media/KINDLE/documents/a book [draft].azw3"
check "conversion temporary files are removed" test -z "$(ls -A "$t/conversion-tmp")"
out=$(sendfile "$t/files/paper.pdf" --send) || true
check "Kindle keeps an existing PDF unchanged: $out" cmp "$t/files/paper.pdf" "$media/KINDLE/documents/paper.pdf"
check "only EPUB required conversion" test "$(wc -l < "$CONVERT_CALLS")" = 1
rm -rf "$media/KINDLE"
mkdir -p "$media/KOBO/.kobo"
out=$(sendfile "$t/files/a book [draft].EPUB" --send) || true
check "Kobo keeps the original format: $out" cmp "$t/files/a book [draft].EPUB" "$media/KOBO/a book [draft].EPUB"
check "Kobo did not convert" test "$(wc -l < "$CONVERT_CALLS")" = 1
out=$(sendfile "$t/files/paper.pdf" --to "$t/file-reader" --format epub) || true
check "explicit output format converts before copying: $out" cmp "$t/files/paper.pdf" "$t/file-reader/paper.epub"
check "original files are unchanged" test "$original" = "$(sha256sum "$t/files/"*)"
rm -f "$t/file-reader/paper.epub"
out=$(CONVERT_FAIL=1 sendfile "$t/files/paper.pdf" --to "$t/file-reader" --format epub) && fail=1
check "conversion failure never sends a partial book: $out" test ! -e "$t/file-reader/paper.epub"
check "failed conversion cleans temporary files" test -z "$(ls -A "$t/conversion-tmp")"
rm -rf "$media/KOBO"
mkdir -p "$media/KINDLE/documents" "$media/KINDLE/system"
out=$(CONVERT_FAIL=1 sendfile "$t/files/a book [draft].EPUB" --send) && fail=1
check "a detected reader's conversion error is reported: $out" grep -q 'reader found, but conversion or transfer failed' <<<"$out"
check "conversion failure does not fall through to no-reader" bash -c '! grep -q "no reader found" <<<"$1"' _ "$out"
out=$(VIKIX_EBOOK_CONVERT="$t/no-such-converter" sendfile "$t/files/a book [draft].EPUB" --send) && fail=1
check "missing Calibre explains how to install it: $out" grep -q 'conversion needs Calibre' <<<"$out"
rm -rf "$media/KINDLE"
out=$(sendfile "$t/files/paper.pdf" --send) && fail=1
check "existing files report a missing reader: $out" grep -q 'no reader found' <<<"$out"
cat > "$t/bin/gio" <<X
#!/bin/sh
echo "gio \$*" >> "$calls"
case "\$1 \$2" in
  "mount -li") echo "  activation_root=mtp://Onyx_BOOX_123/" ;;
  "list mtp://Onyx_BOOX_123/") echo "Internal shared storage" ;;
esac
exit 0
X
out=$(sendfile "$t/files/paper.pdf" --send) || true
check "existing PDF goes to MTP without a build: $out" grep -q '^gio copy -- .*paper.pdf mtp://Onyx_BOOX_123/Internal shared storage/Books/$' "$calls"
printf '#!/bin/sh\nexit 0\n' > "$t/bin/gio"
cat > "$t/bin/adb" <<X
#!/bin/sh
echo "adb \$*" >> "$calls"
[ "\$1" = devices ] && printf 'List of devices attached\nABC123\tdevice\n'
exit 0
X
out=$(sendfile "$t/files/paper.pdf" --send) || true
check "existing PDF goes to adb without a build: $out" grep -q '^adb push .*paper.pdf /sdcard/Books/$' "$calls"
printf '#!/bin/sh\necho "List of devices attached"\n' > "$t/bin/adb"
out=$(sendfile "$t/files/missing.epub" --send) && fail=1
check "missing input is reported: $out" grep -q 'no readable file' <<<"$out"
out=$(sendfile "$t/files/paper.pdf" --format nope --send) && fail=1
check "unknown output format is refused: $out" grep -q -- '--format needs' <<<"$out"
out=$(sendfile "$t/files/paper.pdf") && fail=1
check "existing files require an explicit transfer action: $out" grep -q 'needs --send or --to' <<<"$out"
out=$(sendfile "$t/files/paper.pdf" --send check) && fail=1
check "build actions cannot silently ignore existing files: $out" grep -q 'cannot use build or spell' <<<"$out"
out=$(DRY_RUN=1 sendfile "$t/files/paper.pdf" --to "$t/file-reader" --format epub) || true
check "dry-run sends nothing: $out" test ! -e "$t/file-reader/paper.epub"
check "dry-run creates no conversion folder" test -z "$(ls -A "$t/conversion-tmp")"

if command -v pandoc >/dev/null && command -v typst >/dev/null && python3 -c 'import bs4, lxml, yaml' 2>/dev/null; then
  # The spelling (tested below), with a stand-in hunspell and small dictionaries: which
  # words reach which dictionary is Vikix's part (code never; the marked
  # Esperanto and Arabic to their own), and so are the words skipped (a
  # digit in them, one letter), words.txt, --keep and check refusing.
  dicts="$t/dicts"; mkdir -p "$dicts"
  cat > "$t/bin/hunspell" <<'X'
#!/usr/bin/env python3
import os, re, sys
a = sys.argv[1:]
d = a[a.index("-d") + 1]
with open(os.environ["SPELL_CALLS"], "a") as log:
    log.write("hunspell " + os.path.basename(d) + "\n")
known = {w.strip().lower() for w in open(d + ".dic", encoding="utf-8") if w.strip()}
if "-p" in a:
    known |= {w.strip().lower() for w in open(a[a.index("-p") + 1], encoding="utf-8") if w.strip()}
for w in re.findall(r"\w[\w']*", sys.stdin.read()):
    if w.lower() not in known:
        print(w)
X
  chmod +x "$t/bin/hunspell"
  printf '%s\n' a and arabic create command esperanto languages meaning since tables the what word are around \
    book boxes collapses does draws e every face in inch indentation ink it kind letters listing lists must of \
    one part read reader results screen second shows six smaller statements survive table this to uses whose has \
    typo > "$dicts/en_GB.dic"
  printf '%s\n' kaj la legas legi libro libron manĝas pri ĉiuĵaŭde ĉokoladon ĝardeno ŝi > "$dicts/eo.dic"
  printf '%s\n' الكتاب على الطاولة وأنا أقرأ كل يوم > "$dicts/ar.dic"
  : > "$dicts/en_GB.aff"; : > "$dicts/eo.aff"; : > "$dicts/ar.aff"
  export VIKIX_DICTS="$dicts" SPELL_CALLS="$t/spell-calls"

  cd "$book"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" python3 "$build" epub 2>&1) || true
  epub="$book/out/small-test-book.epub"
  check "the EPUB is built: $out" test -f "$epub"
  check "and epubcheck was asked" grep -q "^epubcheck .*\.epub" "$calls"
  python3 - "$epub" <<'PY' || fail=1
import re, sys, zipfile
z = zipfile.ZipFile(sys.argv[1])
first = z.infolist()[0]
assert first.filename == "mimetype" and first.compress_type == zipfile.ZIP_STORED, "mimetype isn't first and stored"
pages = "".join(z.read(n).decode() for n in z.namelist() if n.startswith("EPUB/text/"))
assert "<table" not in pages, "a table is left: e-ink readers collapse them"
assert pages.count('class="row-card"') == 5, f"row cards: {pages.count('class=\"row-card\"')}, not 5"
assert 'class="field-label">Since<' in pages, "the column's name isn't on its field"
assert 'dir="rtl"' in pages and "الكتاب" in pages, "the Arabic paragraph lost its direction"
assert "Ĉiuĵaŭde" in pages, "the Esperanto letters"
code = re.findall(r"<pre[^>]*><code[^>]*>(.*?)</code></pre>", pages, re.S)
assert code and all("<span" not in c for c in code), "code is highlighted: e-ink readers and FBReader lose its spaces"
assert "\n        if row:\n            return" in code[0], "the listing lost its indentation"
css = "".join(z.read(n).decode() for n in z.namelist() if n.endswith(".css"))
assert "pre code" in css and "pre-wrap" in css, "the stylesheet doesn't keep code's spaces"
PY
  rm -f "$epub"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-no" python3 "$build" epub 2>&1) && fail=1
  check "one epubcheck rejects isn't the book: $out" test ! -e "$epub" -a -f "$epub.rejected"
  check "and it says why" grep -q "RSC-005" <<<"$out"
  rm -f "$epub.rejected"

  if [ -n "$face" ]; then
    printf 'mainfont: %s\n' "$face" >> publish.yml
    out=$(python3 "$build" pdf 2>&1) || true
    pdf="$book/out/small-test-book.pdf"
    check "the PDF is built: $out" test -f "$pdf"
    if fc-list : family | grep -qx Amiri && command -v pdffonts >/dev/null; then
      check "the Arabic is set in Amiri: $(pdffonts "$pdf" | awk 'NR>2{print $1}' | tr '\n' ' ')" grep -q Amiri <<<"$(pdffonts "$pdf")"
    fi
    sed -i 's/^mainfont: .*/mainfont: No Such Face Anywhere/' publish.yml
    rm -f "$pdf"
    out=$(python3 "$build" pdf 2>&1) && fail=1
    check "a PDF Typst warned about isn't the book: $out" test ! -e "$pdf" -a -f "$pdf.rejected"
    sed -i "s/^mainfont: .*/mainfont: $face/" publish.yml
    rm -rf out
    out=$(PATH="$t/bin:$PATH" VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" python3 "$build" check 2>&1) || true
    check "check builds both: $out" grep -q "^check: small-test-book builds" <<<"$out"
    check "and leaves out/ alone" test ! -e out
  fi

  : > "$SPELL_CALLS"
  out=$(PATH="$t/bin:$PATH" python3 "$build" spell 2>&1)
  check "a book spelt right passes: $out" grep -q "^spelling: every word is known" <<<"$out"
  check "its Esperanto and Arabic went to their own dictionaries: $(sort -u "$SPELL_CALLS" | tr '\n' ' ')" \
    test "$(sort -u "$SPELL_CALLS" | tr '\n' ' ')" = "hunspell ar hunspell en_GB hunspell eo "
  printf '\nThis has a typo: sentance, in FTS5 and part V.\n' >> chapters/01-tables.md
  out=$(PATH="$t/bin:$PATH" python3 "$build" spell 2>&1) && fail=1
  check "a misspelt word is named, with its chapter: $out" grep -qE "^  sentance +01-tables$" <<<"$out"
  check "and only it (no code, no FTS5, no V)" test "$(grep -c '^  ' <<<"$out")" = 1
  out=$(PATH="$t/bin:$PATH" VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" python3 "$build" check 2>&1) && fail=1
  check "check refuses a book with a misspelt word: $out" grep -q "the spelling above wants a look" <<<"$out"
  out=$(PATH="$t/bin:$PATH" python3 "$build" spell --keep 2>&1) || fail=1
  check "--keep puts the word in words.txt: $(cat words.txt 2>/dev/null)" grep -qx sentance words.txt
  out=$(PATH="$t/bin:$PATH" python3 "$build" spell 2>&1) || true
  check "and then it is known: $out" grep -q "^spelling: every word is known" <<<"$out"
  rm -f words.txt; sed -i '/sentance/d' chapters/01-tables.md

  # The links: a server of the test's own stands in for the web (a free
  # port, as every test must), with a page, one that refuses HEAD, one
  # that says 403 to a script, and one that is gone; a port nobody listens
  # on is no answer.
  cat > "$t/server.py" <<'X'
import http.server, sys
log = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self):
        with open(log, "a") as f: f.write(f"{self.command} {self.path}\n")
        if self.path == "/gone": self.send_response(404)
        elif self.path == "/nohead" and self.command == "HEAD": self.send_response(405)
        elif self.path == "/private": self.send_response(403)
        else: self.send_response(200)
        self.end_headers()
    do_HEAD = do_GET = answer
s = http.server.HTTPServer(("127.0.0.1", 0), H)
print(s.server_port, flush=True)
s.serve_forever()
X
  : > "$t/hits"
  python3 "$t/server.py" "$t/hits" > "$t/port" 2>/dev/null &
  srv=$!
  for _ in $(seq 50); do [ -s "$t/port" ] && break; sleep 0.1; done
  port=$(cat "$t/port")
  if [ -n "$port" ]; then
    web="http://127.0.0.1:$port"
    cat >> chapters/02-languages.md <<X

See [the tables](#tables), [a missing heading](#nowhere), [the site]($web/ok),
[no head]($web/nohead), [private]($web/private), [gone]($web/gone),
[nobody](http://127.0.0.1:1/x), [a file](../publish.yml), [no file](../missing.txt),
[mail](mailto:x@example.com).

![a picture](../pic.png)
X
    out=$(python3 "$build" links 2>&1) && fail=1
    check "the links not found are named, with the chapter and why: $out" test "$(grep -c '^  ' <<<"$out")" = 5
    check "a heading that isn't in the book" grep -q '^  #nowhere  02-languages: no heading or id' <<<"$out"
    check "a file that isn't there" grep -q '^  ../missing.txt  02-languages: no such file' <<<"$out"
    check "and an image" grep -q '^  ../pic.png  02-languages: no such image' <<<"$out"
    check "a page that is gone" grep -q "^  $web/gone  02-languages: gone (404)" <<<"$out"
    check "an address nobody answers" grep -q '^  http://127.0.0.1:1/x  02-languages: no answer' <<<"$out"
    check "a server that refuses HEAD is asked with GET: $(tr '\n' ' ' < "$t/hits")" grep -q '^GET /nohead$' "$t/hits"
    check "and 403 to a script is still there" bash -c '! grep -q private <<<"$1"' _ "$out"
    out=$(PATH="$t/bin:$PATH" VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" python3 "$build" check 2>&1) && fail=1
    check "check refuses a book with a dead link: $out" grep -q "the links above want a look" <<<"$out"
    : > "$t/hits"
    python3 "$build" links >/dev/null 2>&1 || true
    check "a live answer is kept, and not asked again: $(tr '\n' ' ' < "$t/hits")" bash -c '! grep -q "/ok" "$1" && grep -q "/gone" "$1"' _ "$t/hits"
    check "in the cache under ~/.cache" test -f "$HOME/.cache/vikix/publish-links.json"
    printf 'Iface\tDestination\tGateway\tFlags\n' > "$t/routes"
    rm -f "$HOME/.cache/vikix/publish-links.json"; : > "$t/hits"
    out=$(VIKIX_NET_ROUTES="$t/routes" python3 "$build" links 2>&1) && fail=1
    check "with no network the web's links are left for next time, and said: $out" grep -q "no network, so 5 on the web are left" <<<"$out"
    check "and nothing was asked" test ! -s "$t/hits"
    check "while the book's own are still checked" test "$(grep -c '^  ' <<<"$out")" = 3
    sed -i '/^See \[the tables\]/,$d' chapters/02-languages.md
    printf '\nSee [the tables](#tables), [the site](%s/ok) and [the file](../publish.yml).\n' "$web" >> chapters/02-languages.md
    out=$(python3 "$build" links 2>&1) || fail=1
    check "a book whose links are all found passes: $out" grep -q "^links: 3 in the text, all found (1 on the web, 1 to headings, 1 to files)" <<<"$out"
    sed -i '/^See \[the tables\]/,$d' chapters/02-languages.md
    kill "$srv" 2>/dev/null || true; wait "$srv" 2>/dev/null || true; srv=""
  else
    echo "(publish: the stand-in server didn't start: the web's links aren't tried)"; fail=1
  fi

  # vikix publish NAME: by the folder's name, by publish.yml's, and not
  # one that isn't there.
  cd "$t"
  : > "$calls"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" small epub 2>&1) || true
  check "vikix publish NAME finds ~/src/*/NAME: $out" test -f "$book/out/small-test-book.epub"
  rm -rf "$book/out"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" small-test-book epub 2>&1) || true
  check "and by the name in its publish.yml: $out" test -f "$book/out/small-test-book.epub"
  # --send: a Kindle mounted as a drive takes it in documents/, a Kobo at
  # the top; with no drive, an MTP reader (a BOOX) in its storage's Books,
  # then one adb device; nothing plugged in is said; --to names a folder.
  media="$t/media"; mkdir -p "$media/KINDLE/documents" "$media/KINDLE/system"
  sendit() { PATH="$t/bin:$PATH" VIKIX_MEDIA="$media" VIKIX_GIO="$t/bin/gio" VIKIX_ADB="$t/bin/adb" \
    VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" small "$@" 2>&1; }
  printf '#!/bin/sh\nexit 0\n' > "$t/bin/gio"; printf '#!/bin/sh\necho "List of devices attached"\n' > "$t/bin/adb"
  chmod +x "$t/bin/gio" "$t/bin/adb"
  out=$(sendit --send) || true
  check "--send puts it on a Kindle, in documents/: $out" test -f "$media/KINDLE/documents/small-test-book.azw3"
  if [ -n "$real_converter" ]; then
    mkdir -p "$t/real-reader"
    out=$(PATH="$original_path" timeout --kill-after=5s 180s bash "$here/bin/vikix-publish" \
      "$book/out/small-test-book.epub" --to "$t/real-reader" --format azw3 2>&1) || true
    check "real Calibre converts the test EPUB to AZW3: $out" test -s "$t/real-reader/small-test-book.azw3"
  else
    echo "SKIP: publish: Calibre not installed; real EPUB to AZW3 conversion skipped"
  fi
  check "after building just the EPUB" test ! -e "$book/out/small-test-book.pdf"
  rm -rf "$media/KINDLE"; mkdir -p "$media/KOBOeReader/.kobo"
  out=$(sendit --send) || true
  check "on a Kobo, at the top: $out" test -f "$media/KOBOeReader/small-test-book.epub"
  rm -rf "$media/KOBOeReader"
  cat > "$t/bin/gio" <<X
#!/bin/sh
echo "gio \$*" >> "$calls"
case "\$1 \$2" in
  "mount -li") echo "Volume(0): BOOX"; echo "  activation_root=mtp://Onyx_BOOX_123/" ;;
  "list mtp://Onyx_BOOX_123/") echo "Internal shared storage" ;;
esac
exit 0
X
  : > "$calls"
  out=$(sendit --send) || true
  check "a BOOX over MTP, into its Books folder: $out" grep -q "^gio copy -- .*small-test-book.epub mtp://Onyx_BOOX_123/Internal shared storage/Books/$" "$calls"
  printf '#!/bin/sh\nexit 0\n' > "$t/bin/gio"
  cat > "$t/bin/adb" <<X
#!/bin/sh
echo "adb \$*" >> "$calls"
[ "\$1" = devices ] && printf 'List of devices attached\nABC123\tdevice\n'
exit 0
X
  : > "$calls"
  out=$(sendit --send) || true
  check "one with USB debugging, over adb: $out" grep -q "^adb push .*small-test-book.epub /sdcard/Books/$" "$calls"
  printf '#!/bin/sh\necho "List of devices attached"\n' > "$t/bin/adb"
  out=$(sendit --send) && fail=1
  check "nothing plugged in is said: $out" grep -q "no reader found" <<<"$out"
  mkdir -p "$t/reader"
  out=$(sendit --to "$t/reader") || true
  check "--to puts it in that folder: $out" test -f "$t/reader/small-test-book.epub"
  rm -rf "$book/out"

  # vikix publish new: a book that builds at once, the make line added to a
  # Makefile already there (its own lines kept), out/ ignored, a title with
  # quotes still YAML, and never over a book that's there.
  fresh="$HOME/src/books/fresh"; mkdir -p "$fresh"
  printf 'all:\n\techo mine\n' > "$fresh/Makefile"
  out=$(bash "$here/bin/vikix-publish" new "$fresh" --title 'The "First" Book' 2>&1) || fail=1
  check "new makes publish.yml: $out" test -f "$fresh/publish.yml"
  check "with the title, quotes and all" test "$(python3 -c 'import sys, yaml; print(yaml.safe_load(open(sys.argv[1]))["title"])' "$fresh/publish.yml")" = 'The "First" Book'
  check "the Makefile keeps its own lines" grep -q 'echo mine' "$fresh/Makefile"
  check "and gets the make targets" grep -qxF -- '-include $(HOME)/.local/share/vikix/publish/publish.mk' "$fresh/Makefile"
  check "out/ is ignored" grep -qx 'out/' "$fresh/.gitignore"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" fresh epub 2>&1) || true
  check "and it builds as it is: $out" test -f "$fresh/out/fresh.epub"
  echo "mine" > "$fresh/chapters/01-start.md"
  out=$(bash "$here/bin/vikix-publish" new "$fresh" 2>&1) && fail=1
  check "new never writes over a book: $out" test "$(cat "$fresh/chapters/01-start.md")" = mine
  bash "$here/bin/vikix-publish" new "$t/fresh2" >/dev/null 2>&1 || true
  bash "$here/bin/vikix-publish" new "$t/fresh2" >/dev/null 2>&1 || true
  check "nor adds the make line twice" test "$(grep -c 'publish.mk' "$t/fresh2/Makefile")" = 1

  # In a git repository, what the command writes it commits, those files
  # alone: a new book's first files, the words spell --keep adds. What else
  # is changed or staged stays as it was; a words.txt with changes of yours
  # waiting is left to you; --no-commit leaves git alone.
  repo="$HOME/src/series"; mkdir -p "$repo"
  git -C "$repo" init -q; git -C "$repo" config user.name Test; git -C "$repo" config user.email test@example.com
  echo other > "$repo/other.txt"; git -C "$repo" add other.txt; git -C "$repo" commit -q -m first
  echo changed >> "$repo/other.txt"; echo staged > "$repo/staged.txt"; git -C "$repo" add staged.txt
  out=$(bash "$here/bin/vikix-publish" new "$repo/book-a" 2>&1) || fail=1
  check "in a git repository, new commits what it wrote: $out" \
    test "$(git -C "$repo" log -1 --format=%s)" = "book-a: a book for vikix publish (publish.yml, a first chapter, words.txt)"
  check "those files alone: $(git -C "$repo" show --name-only --format= HEAD | LC_ALL=C sort | tr '\n' ' ')" \
    test "$(git -C "$repo" show --name-only --format= HEAD | LC_ALL=C sort | tr '\n' ' ')" = "book-a/.gitignore book-a/Makefile book-a/chapters/01-start.md book-a/publish.yml book-a/words.txt "
  check "what else was changed or staged stays as it was: $(git -C "$repo" status --porcelain | tr '\n' '|')" \
    test "$(git -C "$repo" status --porcelain | tr '\n' '|')" = " M other.txt|A  staged.txt|"
  check "and it says so: $out" grep -q 'committed: .*words.txt.*your next push takes it' <<<"$out"
  printf '\nA sentance.\n' >> "$repo/book-a/chapters/01-start.md"
  out=$(PATH="$t/bin:$PATH" bash "$here/bin/vikix-publish" "$repo/book-a" spell --keep 2>&1) || fail=1
  check "spell --keep commits the words it added: $(git -C "$repo" log -1 --format=%s)" \
    grep -qE '^book-a: [0-9]+ words? the spell check keeps \(words.txt\)$' <<<"$(git -C "$repo" log -1 --format=%s)"
  check "words.txt alone: the chapter you're writing stays yours: $(git -C "$repo" status --porcelain | tr '\n' '|')" \
    test "$(git -C "$repo" show --name-only --format= HEAD) $(git -C "$repo" status --porcelain -- book-a | tr '\n' '|')" = "book-a/words.txt  M book-a/chapters/01-start.md|"
  before=$(git -C "$repo" rev-parse HEAD)
  echo mine >> "$repo/book-a/words.txt"; printf '\nAnother wrod.\n' >> "$repo/book-a/chapters/01-start.md"
  out=$(PATH="$t/bin:$PATH" bash "$here/bin/vikix-publish" "$repo/book-a" spell --keep 2>&1) || fail=1
  check "a words.txt with changes of yours waiting isn't committed" test "$(git -C "$repo" rev-parse HEAD)" = "$before"
  check "it is left to you, and said: $(tail -1 <<<"$out")" grep -q 'left for you to commit' <<<"$out"
  check "with the new words in it all the same" grep -qx wrod "$repo/book-a/words.txt"
  git -C "$repo" add book-a; git -C "$repo" commit -q -m mine -- book-a
  before=$(git -C "$repo" rev-parse HEAD)
  out=$(bash "$here/bin/vikix-publish" new "$repo/book-b" --no-commit 2>&1) || fail=1
  check "--no-commit leaves git alone" test "$(git -C "$repo" rev-parse HEAD)" = "$before" -a -f "$repo/book-b/publish.yml"
  out=$(VIKIX_PUBLISH_COMMIT=0 bash "$here/bin/vikix-publish" new "$repo/book-c" 2>&1) || fail=1
  check "and so does VIKIX_PUBLISH_COMMIT=0" test "$(git -C "$repo" rev-parse HEAD)" = "$before"

  # A build into out/ is noted in the project's log: a dated "published"
  # entry at the top of log.md (vikix project's shape), committed when the
  # log was clean, left to you when it wasn't; a book that is no project
  # (no log.md) gets none, and neither does --no-log.
  check "a book that is no project gets no log" test ! -e "$book/log.md"
  printf '# Log: book-a\n\n**Status**: writing\n\n## 2026-10-01 (Vid)\n\nStarted.\n' > "$repo/book-a/log.md"
  git -C "$repo" add book-a/log.md; git -C "$repo" commit -q -m log -- book-a/log.md
  out=$(VIKIX_TODAY=2026-10-10 VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" "$repo/book-a" epub 2>&1) || fail=1
  check "a build into out/ is an entry in the project's log: $out" grep -q "noted in $repo/book-a/log.md" <<<"$out"
  check "dated, published, at the top, with the file and its size: $(sed -n 5,7p "$repo/book-a/log.md" | tr '\n' '|')" \
    bash -c 'sed -n 5p "$1" | grep -qx "## 2026-10-10 · published" && sed -n 7p "$1" | grep -qE "^Built by vikix publish: out/book-a.epub \([0-9]+ KB, passed epubcheck\)\.$"' _ "$repo/book-a/log.md"
  check "the earlier entry still below it" grep -q '^## 2026-10-01 (Vid)$' "$repo/book-a/log.md"
  check "and committed, that file alone: $(git -C "$repo" log -1 --format=%s)" \
    test "$(git -C "$repo" log -1 --format=%s) $(git -C "$repo" show --name-only --format= HEAD)" = "book-a: published (log.md) book-a/log.md"
  echo "mine" >> "$repo/book-a/log.md"
  before=$(git -C "$repo" rev-parse HEAD)
  out=$(VIKIX_TODAY=2026-10-11 VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" "$repo/book-a" epub 2>&1) || fail=1
  check "a log with changes of yours waiting gets the entry but no commit: $out" \
    bash -c 'grep -q "^## 2026-10-11 · published" "$1" && grep -qx mine "$1"' _ "$repo/book-a/log.md"
  check "and it is said" grep -q 'log.md had changes of yours waiting' <<<"$out"
  check "with HEAD as it was" test "$(git -C "$repo" rev-parse HEAD)" = "$before"
  out=$(VIKIX_TODAY=2026-10-12 VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" "$repo/book-a" epub --no-log 2>&1) || fail=1
  check "--no-log writes none: $out" bash -c '! grep -q "2026-10-12" "$1"' _ "$repo/book-a/log.md"
  out=$(VIKIX_TODAY=2026-10-12 PATH="$t/bin:$PATH" VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" "$repo/book-a" check 2>&1) || true
  check "and check, which keeps nothing, notes nothing: $out" bash -c '! grep -q "2026-10-12" "$1"' _ "$repo/book-a/log.md"

  # A Word document as the text (chapters: [../x.docx]), as the skill says.
  word="$t/word"; mkdir -p "$word/book"
  pandoc "$here/tests/publish/chapters/01-tables.md" -o "$word/INPUT.docx"
  printf 'title: "From Word"\nlang: en-GB\nchapters: [../INPUT.docx]\n' > "$word/book/publish.yml"
  out=$(VIKIX_EPUBCHECK="$t/bin/epubcheck-ok" bash "$here/bin/vikix-publish" "$word/book" epub 2>&1) || true
  check "a .docx is a book's text too: $out" test -f "$word/book/out/book.epub"
  out=$(PATH="$t/bin:$PATH" bash "$here/bin/vikix-publish" "$word/book" spell 2>&1) || true
  check "and is spell-checked: $out" grep -q "^spelling" <<<"$out"

  out=$(bash "$here/bin/vikix-publish" no-such-book 2>&1) && fail=1
  check "a book that isn't there is said: $out" grep -q "no book called no-such-book" <<<"$out"
else
  echo "(publish: no pandoc, Typst, or bs4/lxml/yaml: the building isn't tried)"
fi

# The cloud skill is made from this pipeline (vikix publish skill): the zip
# holds its SKILL.md and the same fix-tables.py and epub.css. The skill
# synced from claude.ai, once it is the uploaded one, must still be them.
bash "$here/bin/vikix-publish" skill "$t/skill.zip" >/dev/null 2>&1 || true
check "vikix publish skill makes the zip" test -f "$t/skill.zip"
python3 - "$t/skill.zip" "$here/lib/publish" <<'PY' || fail=1
import sys, zipfile
z = zipfile.ZipFile(sys.argv[1]); src = sys.argv[2]
for inside, here in (("doc-to-epub/SKILL.md", "skill/SKILL.md"),
                     ("doc-to-epub/scripts/fix_tables.py", "fix-tables.py"),
                     ("doc-to-epub/references/epub.css", "epub.css")):
    assert z.read(inside) == open(f"{src}/{here}", "rb").read(), f"{inside} isn't lib/publish/{here}"
md = z.read("doc-to-epub/SKILL.md").decode()
assert md.startswith("---\nname: doc-to-epub\n"), "the skill's front matter"
assert "--no-highlight" in md, "the skill doesn't say --no-highlight"
PY
synced=$(find "$real_home"/.claude/skills -path '*doc-to-epub/SKILL.md' 2>/dev/null | head -1 || true)
if [ -n "$synced" ]; then
  d=$(dirname "$synced")
  check "fix-tables.py is still the skill's ($d)" cmp -s "$d/scripts/fix_tables.py" "$here/lib/publish/fix-tables.py"
  if grep -q 'vikix publish skill' "$synced"; then
    check "the synced skill is this pipeline's: epub.css" cmp -s "$d/references/epub.css" "$here/lib/publish/epub.css"
    check "and SKILL.md (vikix publish skill, then upload it)" cmp -s "$synced" "$here/lib/publish/skill/SKILL.md"
  fi
fi

# setup: the packages are there (no sudo); a download that isn't epubcheck
# is refused; the make targets linked. uninstall takes only what it made.
printf '#!/bin/sh\nexit 0\n' > "$t/bin/xbps-query"
printf '#!/bin/sh\necho "sudo $*" >> %s\n' "$calls" > "$t/bin/sudo"
printf '#!/bin/sh\nwhile [ $# -gt 1 ]; do [ "$1" = -o ] && { echo not-epubcheck > "$2"; exit 0; }; shift; done\n' > "$t/bin/curl"
chmod +x "$t/bin/"*
: > "$calls"
out=$(PATH="$t/bin:$PATH" VIKIX_CURL="$t/bin/curl" bash "$here/bin/vikix-publish" setup 2>&1) && fail=1
check "a download whose checksum differs is refused: $out" grep -q "checksum differs" <<<"$out"
mkdir -p "$HOME/.local/share/vikix/epubcheck"
: > "$HOME/.local/share/vikix/epubcheck/epubcheck.jar"
sed -n 's/^EPUBCHECK_VERSION=//p' "$here/bin/vikix-publish" > "$HOME/.local/share/vikix/epubcheck/.vikix-version"
out=$(PATH="$t/bin:$PATH" VIKIX_CURL="$t/bin/curl" bash "$here/bin/vikix-publish" setup 2>&1) && fail=1
check "so is a dictionary whose checksum differs: $out" grep -q "en_GB.aff isn't the one it should be" <<<"$out"
check "and no dictionary is installed" test ! -e "$HOME/.local/share/vikix/hunspell"
rm -rf "$HOME/.local/share/vikix/epubcheck"
check "and nothing is installed" test ! -e "$HOME/.local/share/vikix/epubcheck"
check "no sudo when the packages are there" test -z "$(grep '^sudo' "$calls" || true)"
# As if the right release were already there: setup links the targets.
mkdir -p "$HOME/.local/share/vikix/epubcheck"
: > "$HOME/.local/share/vikix/epubcheck/epubcheck.jar"
sed -n 's/^EPUBCHECK_VERSION=//p' "$here/bin/vikix-publish" > "$HOME/.local/share/vikix/epubcheck/.vikix-version"
mkdir -p "$HOME/.local/share/vikix/hunspell"
sed -n 's/^DICTS_COMMIT=//p' "$here/bin/vikix-publish" > "$HOME/.local/share/vikix/hunspell/.vikix-commit"
out=$(PATH="$t/bin:$PATH" VIKIX_CURL="$t/bin/curl" bash "$here/bin/vikix-publish" setup 2>&1) || true
check "setup links the make targets: $out" test -f "$HOME/.local/share/vikix/publish/publish.mk"
check "and records the feature" grep -qx publish "$HOME/.config/vikix/features"
check "make epub runs the build from a project's Makefile" grep -q 'python3 $(VIKIX_PUBLISH)/build $@' "$HOME/.local/share/vikix/publish/publish.mk"
mkdir -p "$HOME/src/books/mine"; echo "keep" > "$HOME/src/books/mine/book.md"
PATH="$t/bin:$PATH" bash "$here/bin/vikix-publish" uninstall >/dev/null 2>&1 || true
check "uninstall takes the link, epubcheck and the dictionaries" test ! -e "$HOME/.local/share/vikix/publish" -a ! -e "$HOME/.local/share/vikix/epubcheck" -a ! -e "$HOME/.local/share/vikix/hunspell"
check "and leaves your books" test -f "$HOME/src/books/mine/book.md" -a -f "$book/publish.yml"
check "and the feature" bash -c '! grep -qx publish "$1"' _ "$HOME/.config/vikix/features"

[ "$fail" = 0 ] && echo "publish: the test book as an EPUB with row cards for e-ink and its Arabic right to left, a PDF with Amiri, rejected ones kept apart, check leaving out/ alone, books found by name, the spelling by language with words.txt and --keep, the links (headings, files, a stand-in web, kept a week, left when there's no network), the published entry in the project's log, --send to a Kindle, a Kobo, a BOOX over MTP or adb, existing EPUB/PDF files, automatic Kindle AZW3 conversion, explicit formats, failed conversion cleanup, real Calibre when installed, new books started, a .docx as the text, the cloud skill made from the same files, the downloads' checksums checked"
exit "$fail"
