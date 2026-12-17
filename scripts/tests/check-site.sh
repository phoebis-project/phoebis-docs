#!/usr/bin/env bash
# The backticks inside single quotes are literal Markdown the cases write and match, never expansions.
# shellcheck disable=SC2016
# The two checks have to fail on what they exist to catch: a dangling link, a fragment its page lacks and prose that
# breaks a rule, on a page of a product's folder as on one at the tree's top. Each case runs against a throwaway tree,
# never the real site. The script reads the site's scheme, host, port and path prefix from the configuration of its own
# repository, so the cases run a copy of it inside a throwaway repository that holds one.
set -euo pipefail

here=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL $1" >&2; exit 1; }

mkdir -p "$tmp/repo/scripts"
cp "$here/scripts/check-site.py" "$tmp/repo/scripts/"
printf '[project]\nsite_url = "https://docs.example:443/manual/"\n' > "$tmp/repo/zensical.toml"
check="$tmp/repo/scripts/check-site.py"

mkdir -p "$tmp/site/good" "$tmp/site/assets"
: > "$tmp/site/assets/a.png"
cat > "$tmp/site/index.html" <<'HTML'
<h1 id="top">top</h1><a href="good/">ok</a><a href="#top">ok</a><a href="https://example.com/x">ok</a>
<img src="assets/a.png#only-light"><img src="assets/a.png#only-dark">
HTML
echo '<a href="../">ok</a><a href="/manual/assets/a.png">ok</a>' > "$tmp/site/good/index.html"
python3 "$check" links "$tmp/site" >/dev/null || fail "a site whose links all resolve was refused"
echo '<a href="missing/">gone</a>' >> "$tmp/site/good/index.html"
out=$(python3 "$check" links "$tmp/site" 2>&1) && fail "a dangling link passed"
echo "$out" | grep -q "resolves to nothing" || fail "dangling link did not report resolves to nothing: $out"

# Each case below runs against its own throwaway site so the finding it checks for cannot be satisfied by
# a leftover dangling link from an earlier case.

# A root-relative link missing the site's own prefix must fail even when an unprefixed path of the same name
# exists directly under site/, which is exactly how the built tree is laid out locally.
mkdir -p "$tmp/unprefixed-site/installation"
: > "$tmp/unprefixed-site/installation/index.html"
echo '<a href="/installation/">gone</a>' > "$tmp/unprefixed-site/index.html"
out=$(python3 "$check" links "$tmp/unprefixed-site" 2>&1) && fail "a root-relative link without the site prefix passed"
echo "$out" | grep -q "index.html: /installation/ resolves to nothing" || fail "wrong finding for unprefixed link: $out"

# The same link, carrying the site's own prefix, must resolve.
mkdir -p "$tmp/prefixed-site/installation"
: > "$tmp/prefixed-site/installation/index.html"
echo '<a href="/manual/installation/">ok</a>' > "$tmp/prefixed-site/index.html"
python3 "$check" links "$tmp/prefixed-site" >/dev/null || fail "a root-relative link with the site prefix was refused"

# A call with two paths names two trees, and the check walks one. An arm that walks the first and drops the second
# answers 0 for a tree that nothing read, so the call is a usage error. The case reads the trees of the two cases above
# it, and the first tree of the call passes the check while the second holds a link that resolves to nothing.
status=0
out=$(python3 "$check" links "$tmp/prefixed-site" "$tmp/unprefixed-site" 2>&1) || status=$?
[ "$status" = 2 ] || fail "links with two paths answered $status, where 2 was due: $out"
echo "$out" | grep -q '^usage:' || fail "links with two paths printed no usage line: $out"

# A root-relative link into a directory that has no index.html must not fall back past its own path.
mkdir -p "$tmp/missing-dir-site"
echo '<a href="/manual/x/index.html">gone</a>' > "$tmp/missing-dir-site/index.html"
out=$(python3 "$check" links "$tmp/missing-dir-site" 2>&1) && fail "a link into a missing directory passed"
echo "$out" | grep -q "index.html: /manual/x/index.html resolves to nothing" || fail "wrong finding for missing directory: $out"

# A relative link must not be allowed to climb out of site/ onto the repository tree. A browser resolves a link against
# the site's address, so a link that climbs above the root names another site's page, also where it comes back in by
# the name of the build's folder.
mkdir -p "$tmp/escape/site"
echo '# Outside the site' > "$tmp/escape/README.md"
echo '<a href="../README.md">gone</a>' > "$tmp/escape/site/index.html"
echo '<a href="../site/">gone</a>' >> "$tmp/escape/site/index.html"
out=$(python3 "$check" links "$tmp/escape/site" 2>&1) && fail "a relative link escaping site/ passed"
echo "$out" | grep -q "index.html: ../README.md resolves to nothing" || fail "wrong finding for escaping link: $out"
echo "$out" | grep -qF "index.html: ../site/ resolves to nothing" \
  || fail "wrong finding for a link that climbs out of the site and comes back in by the folder's name: $out"

# A path that ends with a slash or a dot segment names a folder, and a static host serves no page there where a regular
# file holds the folder's name. The first site's link to assets/a.png is the side that passes.
mkdir -p "$tmp/folder-link-site/assets"
: > "$tmp/folder-link-site/assets/a.png"
echo '<a href="assets/a.png/">gone</a><a href="assets/a.png/x/..">gone</a>' > "$tmp/folder-link-site/index.html"
out=$(python3 "$check" links "$tmp/folder-link-site" 2>&1) && fail "a link that names a folder passed on a regular file"
echo "$out" | grep -qF "index.html: assets/a.png/ resolves to nothing" \
  || fail "wrong finding for a link whose path ends with a slash on a regular file: $out"
echo "$out" | grep -qF "index.html: assets/a.png/x/.. resolves to nothing" \
  || fail "wrong finding for a link whose path ends with a dot segment on a regular file: $out"

# A fragment is read against the ids of the page it lands on: the linked page's for `other/#x`, its own for `#x`.
mkdir -p "$tmp/fragment-site/other"
echo '<h3 id="here">here</h3><a href="other/#there">ok</a><a href="#here">ok</a>' > "$tmp/fragment-site/index.html"
echo '<h2 id="there">there</h2>' > "$tmp/fragment-site/other/index.html"
python3 "$check" links "$tmp/fragment-site" >/dev/null || fail "a site whose fragments all resolve was refused"
echo '<a href="other/#missing">gone</a>' >> "$tmp/fragment-site/index.html"
out=$(python3 "$check" links "$tmp/fragment-site" 2>&1) && fail "a fragment the linked page lacks passed"
echo "$out" | grep -q "index.html: other/#missing names no heading or anchor in other/index.html" \
  || fail "wrong finding for a fragment the linked page lacks: $out"

# A bare fragment stays on its own page, so that page's ids are the ones it must name.
mkdir -p "$tmp/bare-fragment-site"
echo '<h2 id="here">here</h2><a href="#nowhere">gone</a>' > "$tmp/bare-fragment-site/index.html"
out=$(python3 "$check" links "$tmp/bare-fragment-site" 2>&1) && fail "a bare fragment its own page lacks passed"
echo "$out" | grep -q "index.html: #nowhere names no heading or anchor in index.html" \
  || fail "wrong finding for a bare fragment its own page lacks: $out"

# A file that is not a page carries no ids, and a binary one would not decode, so the checker skips its fragment.
mkdir -p "$tmp/asset-fragment-site/assets"
printf '\x89PNG\r\n\x1a\n' > "$tmp/asset-fragment-site/assets/a.png"
echo '<h1 id="top">top</h1><a href="assets/a.png#x">ok</a>' > "$tmp/asset-fragment-site/index.html"
out=$(python3 "$check" links "$tmp/asset-fragment-site" 2>&1) \
  || fail "a fragment on a link to a file that is not a page was read: $out"

# The theme writes its skip link as `#__skip` on a page with no heading to point at, so the checker exempts it.
mkdir -p "$tmp/skip-link-site"
echo '<a href="#__skip">skip</a><p>not found</p>' > "$tmp/skip-link-site/404.html"
out=$(python3 "$check" links "$tmp/skip-link-site" 2>&1) || fail "the theme's skip link was refused: $out"

# A lost or misspelled setting brings back the theme's request to Google's font hosts, which hands Google each reader's
# address, and the strict build passes such a page. The first site's link to another host is the side that passes.
mkdir -p "$tmp/font-host-site"
echo '<link rel="stylesheet" href="https://fonts.googleapis.com/css?family=Inter">' > "$tmp/font-host-site/index.html"
out=$(python3 "$check" links "$tmp/font-host-site" 2>&1) && fail "a page that links a font host of Google passed"
echo "$out" | grep -qF "index.html: https://fonts.googleapis.com/css?family=Inter" \
  || fail "wrong finding for a page that links a font host of Google: $out"

# A font file that a style sheet misnames shows the reader a fallback face, and no page's link names that file. A style
# sheet's url() or @import can also load from Google's font hosts with no link to them on a page, and CSS reads URL( as
# it reads url(. The build reads the exit status alone, so each kind of report gets a run in which it is the one
# finding, and a report that prints its line without counting it fails there. The passing run holds the base of the
# read, since a url() read against the site's top refuses it.
mkdir -p "$tmp/style-site/assets/fonts"
: > "$tmp/style-site/index.html"
: > "$tmp/style-site/assets/fonts/a.woff2"
echo '@font-face { font-family: "A"; src: url("fonts/a.woff2") format("woff2"); }' > "$tmp/style-site/assets/site.css"
out=$(python3 "$check" links "$tmp/style-site" 2>&1) || fail "a style sheet whose url() resolves was refused: $out"
echo '@font-face { font-family: "B"; src: url("fonts/b.woff2") format("woff2"); }' >> "$tmp/style-site/assets/site.css"
out=$(python3 "$check" links "$tmp/style-site" 2>&1) && fail "a style sheet that names a missing file passed"
echo "$out" | grep -qF 'assets/site.css: fonts/b.woff2 resolves to nothing' \
  || fail "links did not report the missing file of a style sheet: $out"
{
  echo '@font-face { font-family: "A"; src: url("fonts/a.woff2") format("woff2"); }'
  echo '@font-face { font-family: "C"; src: URL(https://fonts.gstatic.com/s/inter/a.woff2) format("woff2"); }'
  echo '@import "https://fonts.googleapis.com/css?family=Inter";'
} > "$tmp/style-site/assets/site.css"
out=$(python3 "$check" links "$tmp/style-site" 2>&1) && fail "a style sheet that loads from two font hosts passed"
echo "$out" | grep -qF 'assets/site.css: https://fonts.gstatic.com/s/inter/a.woff2' \
  || fail "links did not report the url() at a font host: $out"
echo "$out" | grep -qF 'assets/site.css: https://fonts.googleapis.com/css?family=Inter' \
  || fail "links did not report the @import from a font host: $out"

# urlsplit refuses an address with an unclosed `[`, and such a link at another host names no font host, so the skip
# passes it as another host's link. A host test that lets the refusal through ends the link check with a traceback.
mkdir -p "$tmp/malformed-site"
echo '<a href="https://[x">x</a>' > "$tmp/malformed-site/index.html"
out=$(python3 "$check" links "$tmp/malformed-site" 2>&1) || fail "a link to a malformed address was refused: $out"
[ -z "$out" ] || fail "links printed a line for a link to a malformed address: $out"

# An inline style reaches a browser as a linked sheet does, and neither an href nor a .css file holds its @import. A
# host's name reads the same in each case of its letters.
mkdir -p "$tmp/inline-style-site"
echo '<style>@import url("https://Fonts.GoogleAPIs.com/css?family=Inter");</style>' > "$tmp/inline-style-site/index.html"
out=$(python3 "$check" links "$tmp/inline-style-site" 2>&1) \
  && fail "a page whose inline style imports from a font host of Google passed"
echo "$out" | grep -qF 'index.html: fonts.googleapis.com' \
  || fail "links did not report the font host of an inline style: $out"

# A script reaches a browser from a file of its own, which neither a page's href nor a sheet's url() holds. So the
# search reads each file of the site, and the pages and the sheets alone are not enough.
mkdir -p "$tmp/script-site"
echo '<p>ok</p>' > "$tmp/script-site/index.html"
echo 'load("https://fonts.gstatic.com/s/inter.woff2");' > "$tmp/script-site/app.js"
out=$(python3 "$check" links "$tmp/script-site" 2>&1) \
  && fail "a script file that names a font host of Google passed"
echo "$out" | grep -qF 'app.js: fonts.gstatic.com' \
  || fail "links did not report the font host of a script file: $out"

# A browser reads a scheme in each case of its letters, and a value that starts with `//` takes the page's scheme and
# names a host of its own. A host of another name stays another host under the site's own path prefix.
mkdir -p "$tmp/other-host-site"
echo '<a href="HTTPS://example.com/">ok</a><a href="//example.com/x">ok</a>' > "$tmp/other-host-site/index.html"
echo '<a href="https://example.com/manual/missing/">ok</a>' >> "$tmp/other-host-site/index.html"
out=$(python3 "$check" links "$tmp/other-host-site" 2>&1) \
  || fail "a link to another host was read as a link into the site: $out"

# A mail address carries a scheme and no host, and it names no file of the site. A reader that tests the host alone
# takes it for a link into the site.
mkdir -p "$tmp/mail-site"
echo '<a href="mailto:reader@example.com">write</a>' > "$tmp/mail-site/index.html"
out=$(python3 "$check" links "$tmp/mail-site" 2>&1) \
  || fail "a mail address was read as a link into the site: $out"

# A link written with the site's own address is a link into the site in another spelling, so it has to resolve. A
# browser resolves the dot segments of a path ahead of its request, so a path whose dot segments lead into the prefix is
# one too.
mkdir -p "$tmp/own-address-site/installation"
: > "$tmp/own-address-site/installation/index.html"
echo '<a href="https://docs.example/manual/installation/">ok</a>' > "$tmp/own-address-site/index.html"
python3 "$check" links "$tmp/own-address-site" >/dev/null \
  || fail "a link at the site's own address to a page of the build was refused"
echo '<a href="https://docs.example/manual/missing/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="http://docs.example/manual/missing-http/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="//docs.example/manual/missing-no-scheme/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="https://docs.example:443/manual/missing-port/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="https://docs.example/other/../manual/missing/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="http://docs.example:80/manual/missing/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="https://docs.example/../manual/missing/">gone</a>' >> "$tmp/own-address-site/index.html"
echo '<a href="https://docs.example/./manual/missing/">gone</a>' >> "$tmp/own-address-site/index.html"
out=$(python3 "$check" links "$tmp/own-address-site" 2>&1) \
  && fail "a link at the site's own address to a missing page passed"
echo "$out" | grep -q "index.html: https://docs.example/manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address: $out"
echo "$out" | grep -q "index.html: http://docs.example/manual/missing-http/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address under http: $out"
echo "$out" | grep -q "index.html: //docs.example/manual/missing-no-scheme/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address with no scheme: $out"
echo "$out" | grep -q "index.html: https://docs.example:443/manual/missing-port/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address with its scheme's own port: $out"
echo "$out" | grep -qF "index.html: https://docs.example/other/../manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address whose dot segments lead into the prefix: $out"
echo "$out" | grep -q "index.html: http://docs.example:80/manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address under http with the port 80: $out"
echo "$out" | grep -qF "index.html: https://docs.example/../manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address with a dot segment above the root: $out"
echo "$out" | grep -qF "index.html: https://docs.example/./manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address with a single-dot segment ahead of the prefix: $out"

# Another site can share the host under another first segment, and its pages are no files of this site, also where the
# path reaches that segment through dot segments behind the prefix. An escaped slash separates nothing, so the address
# whose `..` stands between two escaped slashes names a page outside the site.
mkdir -p "$tmp/sibling-site"
echo '<a href="https://docs.example/other/page/">ok</a>' > "$tmp/sibling-site/index.html"
echo '<a href="https://docs.example/manual/../other/page/">ok</a>' >> "$tmp/sibling-site/index.html"
echo '<a href="https://docs.example/other%2F..%2Fmanual/missing/">ok</a>' >> "$tmp/sibling-site/index.html"
out=$(python3 "$check" links "$tmp/sibling-site" 2>&1) \
  || fail "a link at the site's host under another first segment was refused: $out"

# Another server can answer on the site's host, under another port or another scheme, and its pages are no files of
# this site. A port that is another scheme's own, such as 80 under https, is another port too.
mkdir -p "$tmp/other-server-site"
echo '<a href="https://docs.example:8443/manual/missing/">ok</a>' > "$tmp/other-server-site/index.html"
echo '<a href="ftp://docs.example/manual/missing/">ok</a>' >> "$tmp/other-server-site/index.html"
echo '<a href="https://docs.example:80/manual/missing/">ok</a>' >> "$tmp/other-server-site/index.html"
out=$(python3 "$check" links "$tmp/other-server-site" 2>&1) \
  || fail "a link at the site's host under another port or scheme was refused: $out"

# `about:blank` carries a scheme and no host, and it names no file of the site.
mkdir -p "$tmp/about-site"
echo '<iframe src="about:blank"></iframe>' > "$tmp/about-site/index.html"
out=$(python3 "$check" links "$tmp/about-site" 2>&1) || fail "about:blank was read as a link into the site: $out"

# A `%00` decodes to a null character, which no file name holds and which the filesystem refuses. A check that hands it
# on ends its walk in a traceback, with no finding line and no read of the later links.
mkdir -p "$tmp/null-site"
echo '<a href="/manual/a%00b/">gone</a>' > "$tmp/null-site/index.html"
out=$(python3 "$check" links "$tmp/null-site" 2>&1) && fail "a link whose path holds a null character passed"
echo "$out" | grep -qF "index.html: /manual/a%00b/ resolves to nothing" \
  || fail "wrong finding for a link whose path holds a null character: $out"

# A browser splits a path on its slashes ahead of the decode, so an escaped slash separates nothing: the server is asked
# for one segment, and no file of the site holds a slash in its name. Each other escape decodes inside its segment.
mkdir -p "$tmp/escaped-site/a/b" "$tmp/escaped-site/a b"
: > "$tmp/escaped-site/a/b/index.html"
: > "$tmp/escaped-site/a b/index.html"
echo '<a href="/manual/a%20b/">ok</a><a href="a%20b/">ok</a>' > "$tmp/escaped-site/index.html"
python3 "$check" links "$tmp/escaped-site" >/dev/null || fail "a link whose segment holds an escaped space was refused"
# A dot segment resolves ahead of the request, so it takes the segment with the escaped slash off the path.
echo '<a href="a%2Fb/../a%20b/">ok</a>' >> "$tmp/escaped-site/index.html"
python3 "$check" links "$tmp/escaped-site" >/dev/null \
  || fail "a relative link whose escaped slash a dot segment removes was refused"
echo '<a href="/manual/a%2Fb/">gone</a><a href="a%2Fb/">gone</a>' >> "$tmp/escaped-site/index.html"
echo '<a href="https://docs.example/manual/a%2Fb/">gone</a>' >> "$tmp/escaped-site/index.html"
out=$(python3 "$check" links "$tmp/escaped-site" 2>&1) && fail "a link whose segment holds an escaped slash passed"
echo "$out" | grep -qF "index.html: /manual/a%2Fb/ resolves to nothing" \
  || fail "wrong finding for a root-relative link whose segment holds an escaped slash: $out"
echo "$out" | grep -qF "index.html: a%2Fb/ resolves to nothing" \
  || fail "wrong finding for a relative link whose segment holds an escaped slash: $out"
echo "$out" | grep -qF "index.html: https://docs.example/manual/a%2Fb/ resolves to nothing" \
  || fail "wrong finding for a link at the site's own address whose segment holds an escaped slash: $out"

# A prefix can hold an escaped slash, which is one segment for a browser. The prefix and a link are split the same way,
# so a link under such a prefix resolves.
mkdir -p "$tmp/escaped-prefix/scripts" "$tmp/escaped-prefix-site"
cp "$here/scripts/check-site.py" "$tmp/escaped-prefix/scripts/"
printf '[project]\nsite_url = "https://docs.example/a%%2Fb/"\n' > "$tmp/escaped-prefix/zensical.toml"
echo '<a href="/a%2Fb/">ok</a><a href="./">ok</a>' > "$tmp/escaped-prefix-site/index.html"
python3 "$tmp/escaped-prefix/scripts/check-site.py" links "$tmp/escaped-prefix-site" >/dev/null \
  || fail "a root-relative or a relative link under a prefix that holds an escaped slash was refused"

# The prose rules: each rule fires outside a code span and a fenced block and stays quiet inside them, a fence
# closes only on its own character and length, and a span wrapped across two lines is code on both.
mkdir -p "$tmp/prose"
{
  echo '# A page'
  echo
  echo 'A `code; span`, an `api_key` in a span, a `task` in a span and the shape a client sends all pass.'
  printf '| %s |\n' "$(printf 'x%.0s' $(seq 1 117))"
  echo '<!-- a comment; with a semicolon and a task -->'
  echo
  echo '```sh'
  echo 'echo "a fenced line; with a semicolon, an em-dash — and a task"'
  echo '```'
  echo '````markdown'
  echo '```sh'
  echo 'a line; inside a four-backtick block, with a task'
  echo '```'
  echo '````'
  echo 'A span that wraps `git'
  echo 'worktree list; with a semicolon` and ends.'
  echo 'A span of two backticks that wraps ``echo a; ls'
  echo 'more`` and ends.'
  echo 'A second span of two backticks wraps ``echo a'
  echo 'and holds a lone ` ahead of; its close`` and ends.'
} > "$tmp/prose/pass.md"
[ "$(sed -n 4p "$tmp/prose/pass.md" | wc -c)" = 122 ] || fail "the table row case is not 121 columns"
python3 "$check" prose "$tmp/prose/pass.md" >/dev/null || fail "prose refused a page that obeys every rule"
{
  echo 'A prose line; with a semicolon.'
  printf '%s\n' "$(printf 'x%.0s' $(seq 1 121))"
  echo 'An em-dash — here.'
  echo 'An en-dash – here.'
  echo 'An api_key account.'
  echo 'A span that wraps `git status;'
  echo 'worktree list` and then; a semicolon after the close.'
  echo 'A line; that opens a span `git'
  echo 'log` and ends.'
} > "$tmp/prose/fail.md"
out=$(python3 "$check" prose "$tmp/prose/fail.md" 2>&1) && fail "prose passed a page that breaks the rules"
echo "$out" | grep -q 'fail.md:1: semicolon:' || fail "prose did not report the semicolon of line 1: $out"
echo "$out" | grep -q 'fail.md:2: columns: 121' || fail "prose did not report the 121 columns of line 2: $out"
echo "$out" | grep -q 'fail.md:3: dash:' || fail "prose did not report the em-dash of line 3: $out"
echo "$out" | grep -q 'fail.md:4: dash:' || fail "prose did not report the en-dash of line 4: $out"
echo "$out" | grep -q 'fail.md:5: api_key:' || fail "prose did not report the bare api_key of line 5: $out"
echo "$out" | grep -q 'fail.md:7: semicolon:' || fail "prose did not report the semicolon behind a wrapped span: $out"
echo "$out" | grep -q 'fail.md:6:' && fail "prose reported the line that opens a wrapped span: $out"
echo "$out" | grep -q 'fail.md:8: semicolon:' || fail "prose did not report the semicolon ahead of a wrapped span: $out"
# A word from each of the two vocabulary patterns, a working document's word and a shape letter. The code span that
# exempts such a word is pass.md's `task`.
echo 'The task is named here.' > "$tmp/prose/word.md"
out=$(python3 "$check" prose "$tmp/prose/word.md" 2>&1) && fail "prose passed the word task in prose"
echo "$out" | grep -q 'word.md:1: vocabulary:' || fail "prose did not report the word task as vocabulary: $out"
echo 'The shape B is named here.' > "$tmp/prose/letter.md"
out=$(python3 "$check" prose "$tmp/prose/letter.md" 2>&1) && fail "prose passed the words shape B in prose"
echo "$out" | grep -q 'letter.md:1: vocabulary:' || fail "prose did not report the words shape B as vocabulary: $out"
# A span left open ends with its paragraph: a blank line or a fence line closes it, so the prose after either is read.
{
  echo 'A span opened here `and never closed'
  echo
  echo 'A prose line after the blank; with a semicolon.'
} > "$tmp/prose/open-span.md"
out=$(python3 "$check" prose "$tmp/prose/open-span.md" 2>&1) && fail "prose passed the semicolon after a span left open before a blank line"
echo "$out" | grep -q 'open-span.md:3: semicolon:' || fail "prose did not report the line after a blank that ends an open span: $out"
{
  echo 'A span opened here `and never closed'
  echo '```sh'
  echo 'echo fenced'
  echo '```'
  echo 'A prose line after the block; with a semicolon.'
} > "$tmp/prose/open-span-fence.md"
out=$(python3 "$check" prose "$tmp/prose/open-span-fence.md" 2>&1) && fail "prose passed the semicolon after a span left open before a fence"
echo "$out" | grep -q 'open-span-fence.md:5: semicolon:' || fail "prose did not report the line after a block that ends an open span: $out"
# A fence line with an info string inside an open block is content, so only a bare fence line closes the block.
{
  echo '```markdown'
  echo '```sh'
  echo 'a line inside the block'
  echo '```'
  echo 'A prose line after the block; with a semicolon.'
} > "$tmp/prose/inner-fence.md"
out=$(python3 "$check" prose "$tmp/prose/inner-fence.md" 2>&1) && fail "prose passed the prose after a block holding a fence line with an info string"
echo "$out" | grep -q 'inner-fence.md:5: semicolon:' || fail "prose did not report the line after the block's bare closing fence: $out"

# A walk that reads a folder's top level alone passes a tree whose product pages, one folder down, all break a rule,
# and a walk that reads below the top alone passes the start page. Both pages here break a rule.
mkdir -p "$tmp/tree/router"
echo 'A top line; with a semicolon.' > "$tmp/tree/index.md"
echo 'A nested line; with a semicolon.' > "$tmp/tree/router/page.md"
out=$(python3 "$check" prose "$tmp/tree" 2>&1) && fail "prose passed a tree whose top page and nested page break a rule"
echo "$out" | grep -q 'router/page.md:1: semicolon:' || fail "prose did not report the page one folder below the top: $out"
echo "$out" | grep -q 'tree/index.md:1: semicolon:' || fail "prose did not report the page at the tree's top: $out"

# A prefix read that expects one path segment refuses each root-relative link of a site whose address has no path,
# such as one on a domain of its own.
mkdir -p "$tmp/bare/scripts" "$tmp/bare-site/installation"
cp "$here/scripts/check-site.py" "$tmp/bare/scripts/"
printf '[project]\nsite_url = "https://docs.example/"\n' > "$tmp/bare/zensical.toml"
: > "$tmp/bare-site/installation/index.html"
echo '<a href="/installation/">ok</a>' > "$tmp/bare-site/index.html"
python3 "$tmp/bare/scripts/check-site.py" links "$tmp/bare-site" >/dev/null \
  || fail "a root-relative link of a site without a path prefix was refused"
echo '<a href="/missing/">gone</a>' >> "$tmp/bare-site/index.html"
out=$(python3 "$tmp/bare/scripts/check-site.py" links "$tmp/bare-site" 2>&1) && fail "a dangling root-relative link passed without a prefix"
echo "$out" | grep -q "index.html: /missing/ resolves to nothing" || fail "wrong finding without a prefix: $out"

# A full address with no path names the host's root, where a bare fragment names the page itself.
mkdir -p "$tmp/bare-root-site/nested"
echo '<h1 id="intro">Intro</h1>' > "$tmp/bare-root-site/index.html"
echo '<a href="https://docs.example#intro">home</a>' > "$tmp/bare-root-site/nested/index.html"
out=$(python3 "$tmp/bare/scripts/check-site.py" links "$tmp/bare-root-site" 2>&1) \
  || fail "a full address with no path was read as the linking page: $out"
echo '<a href="https://docs.example#missing">gone</a>' >> "$tmp/bare-root-site/nested/index.html"
out=$(python3 "$tmp/bare/scripts/check-site.py" links "$tmp/bare-root-site" 2>&1) \
  && fail "a full address with no path whose fragment the root page lacks passed"
echo "$out" | grep -qF "nested/index.html: https://docs.example#missing names no heading or anchor in index.html" \
  || fail "wrong finding for a full address with no path and a missing fragment: $out"

# A port that is no number is a fault of the configuration, so the check owes one line that names the file and the key.
# A read that lets the error through ends in a traceback, whose last line names neither.
mkdir -p "$tmp/port-word/scripts"
cp "$here/scripts/check-site.py" "$tmp/port-word/scripts/"
printf '[project]\nsite_url = "https://docs.example:port/manual/"\n' > "$tmp/port-word/zensical.toml"
status=0
out=$(python3 "$tmp/port-word/scripts/check-site.py" links "$tmp/prefixed-site" 2>&1) || status=$?
[ "$status" = 1 ] || fail "links answered $status under a site_url whose port is no number: $out"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] || fail "links printed more than one line for a port that is no number: $out"
echo "$out" | grep -q 'zensical.toml.*site_url' || fail "the line for a port that is no number names no site_url: $out"

# An address that cannot be split, such as one with an unclosed bracket, is a fault of the configuration too, and the
# check owes the same one line for it.
mkdir -p "$tmp/bracket/scripts"
cp "$here/scripts/check-site.py" "$tmp/bracket/scripts/"
printf '[project]\nsite_url = "https://[docs.example/manual/"\n' > "$tmp/bracket/zensical.toml"
status=0
out=$(python3 "$tmp/bracket/scripts/check-site.py" links "$tmp/prefixed-site" 2>&1) || status=$?
[ "$status" = 1 ] || fail "links answered $status under a site_url that cannot be split: $out"
[ "$(printf '%s\n' "$out" | wc -l)" = 1 ] \
  || fail "links printed more than one line for a site_url that cannot be split: $out"
echo "$out" | grep -q 'zensical.toml.*site_url' \
  || fail "the line for a site_url that cannot be split names no site_url: $out"

# A site can publish under a port that is not its scheme's own, and a link at that port is a link into the site.
mkdir -p "$tmp/port/scripts" "$tmp/port-site"
cp "$here/scripts/check-site.py" "$tmp/port/scripts/"
printf '[project]\nsite_url = "https://docs.example:8443/manual/"\n' > "$tmp/port/zensical.toml"
echo '<a href="https://docs.example:8443/manual/missing/">gone</a>' > "$tmp/port-site/index.html"
out=$(python3 "$tmp/port/scripts/check-site.py" links "$tmp/port-site" 2>&1) \
  && fail "a dangling link at the port of the site's own address passed"
echo "$out" | grep -q "index.html: https://docs.example:8443/manual/missing/ resolves to nothing" \
  || fail "wrong finding for a link at the port of the site's own address: $out"

echo "check-site: ok"
