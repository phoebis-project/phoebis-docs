#!/usr/bin/env python3
"""Read-only checks over the built documentation site.

`links` walks the built site for an internal link or image that resolves to nothing, for a link whose fragment names no
heading or anchor on the page it lands on, and for a style sheet's `url()` or quoted `@import` that resolves to nothing.
It also reports each file of the site that names one of Google's two font hosts, in a link or elsewhere in its text. A
root-relative link carries the path that `site_url` in the repository's zensical.toml publishes the site under, and a
value that names a host is a link into the site where its scheme is `http`, `https` or none and its host, its port and
its path prefix are those of `site_url`, a written port that is its scheme's own counting as none. `prose` holds the
mechanical content rules of the site's prose, over each file it is given and each Markdown file at each depth of a
folder it is given.
"""
import functools
import html.parser
import itertools
import pathlib
import re
import sys
import tomllib
import typing
import urllib.parse

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
SITE = BUILD / "site"

# The schemes of a value that names no file of this site, `about` among them, since `about:blank` names no host and no
# file. A value that names a host is another host's unless its scheme is `http`, `https` or none and its host, its port
# and its path prefix are the site's own, and `link_kind` tests a value for one of Google's font hosts ahead of both.
SKIPPED = frozenset({"about", "data", "http", "https", "javascript", "mailto", "tel"})
# The port that a web scheme names where an address gives none.
DEFAULT_PORTS = {"http": 80, "https": 443}


def explicit_port(scheme, port):
    """The port an address names, or None where it is the scheme's own."""
    return None if port == DEFAULT_PORTS.get(scheme) else port


# The theme asks these two hosts for its faces, which hands Google each reader's address, unless `font = false` in
# zensical.toml switches the request off. The strict build passes a lost or misspelled setting, so the arm reports a
# value at either host where it skips each other host.
FONT_HOSTS = ("fonts.googleapis.com", "fonts.gstatic.com")
# A `url()` with or without quotes, and an `@import` with a quoted address, which loads its sheet as a `url()` does. CSS
# folds the case of ASCII letters alone, so it reads `URL(` and `@IMPORT` as the lower-case forms and does not read
# `@ımport` or `@İmport` as an `@import`. Python's default folding reads `ı` and `İ` as an `i`, so the match folds ASCII
# letters alone, and its `\s` then reads ASCII whitespace, which holds each whitespace character of CSS.
STYLE_LINK = re.compile(
    r"""url\(\s*(?P<quote>["']?)(?P<url>.*?)(?P=quote)\s*\)"""
    r"""|@import\s*(?P<mark>["'])(?P<imported>.*?)(?P=mark)""",
    re.IGNORECASE | re.ASCII,
)
# The theme's skip link points at a page's first heading, and 404.html, built from no Markdown, has none, so the
# theme writes `#__skip` there with nothing carrying that id.
SKIP_LINK = "#__skip"


class Address(typing.NamedTuple):
    """The site's own address as `site_url` gives it: its scheme, its host in lower case, its port where the
    address names one that is not the scheme's own, and the path segments that it publishes the site under."""
    scheme: str
    host: str
    port: int | None
    prefix: tuple[str, ...]


def site_address(config: pathlib.Path) -> Address | None:
    """The site's own address as `site_url` gives it, or None after printing why the configuration names no
    address."""
    with open(config, "rb") as file:
        url = tomllib.load(file).get("project", {}).get("site_url")
    if not url:
        print(f"{config.name}: no site_url under [project]")
        return None
    try:
        parts = urllib.parse.urlsplit(url)
        port = parts.port
    except ValueError as error:
        print(f"{config.name}: site_url under [project] is no address: {error}")
        return None
    return Address(
        scheme=parts.scheme,
        host=parts.hostname or "",
        port=explicit_port(parts.scheme, port),
        prefix=tuple(urllib.parse.unquote(segment) for segment in parts.path.split("/") if segment),
    )


def resolve_dots(segments):
    """Decoded path segments with their `.` and `..` segments resolved, as a browser resolves them ahead of its request
    (RFC 3986, section 5.2.4): a `.` drops, and a `..` takes off the segment ahead of it. A `..` with no segment ahead
    of it stays, so the list holds a run of leading `..` and no other `..`."""
    resolved = []
    for segment in segments:
        if segment == ".." and resolved and resolved[-1] != "..":
            resolved.pop()
        elif segment != ".":
            resolved.append(segment)
    return resolved


def below_prefix(path, own):
    """The decoded segments of a raw path below the site's prefix, or None where the path does not start with it. The
    path is split on its slashes ahead of the decode, as a browser splits it, so an escaped slash separates nothing and
    stays inside its segment. The `.` and `..` segments resolve next, and a path cannot climb above its root, so a
    leading run of `..` drops."""
    written = [urllib.parse.unquote(segment) for segment in path.lstrip("/").split("/")]
    segments = list(itertools.dropwhile(lambda segment: segment == "..", resolve_dots(written)))
    if written[-1] in (".", ".."):
        # A dot segment at the end names its folder, as a trailing slash does.
        segments.append("")
    if tuple(segments[: len(own.prefix)]) == own.prefix:
        return segments[len(own.prefix) :]
    return None


def link_kind(raw, own):
    """The kind of a page's or a style sheet's value: "font" at a font host of Google, None for another host's value
    that the check skips and "site" for one that has to resolve. A scheme reads the same in upper and in lower case, the
    name behind a leading `//` is a host, and a value that names a host is another host's unless its scheme is `http`,
    `https` or none and its host, its port and its path prefix are the site's own."""
    try:
        parts = urllib.parse.urlsplit(raw)
        port = parts.port
    except ValueError:
        # A malformed address, such as one with an unclosed `[` or a port that is no number, names no font host and
        # no file of the site.
        return None
    if parts.hostname in FONT_HOSTS:
        return "font"
    if parts.netloc:
        scheme = parts.scheme or own.scheme
        if (
            scheme in DEFAULT_PORTS
            and parts.hostname == own.host
            and explicit_port(scheme, port) == own.port
            and below_prefix(parts.path, own) is not None
        ):
            return "site"
        return None
    if parts.scheme in SKIPPED:
        return None
    return "site"


class Links(html.parser.HTMLParser):
    """The hrefs and srcs a page carries and the ids the site build gave its headings and anchors."""

    def __init__(self):
        super().__init__()
        self.values = []
        self.ids = set()

    def handle_starttag(self, tag, attrs):
        for name, value in attrs:
            if name in ("href", "src") and value:
                self.values.append((name, value))
            if name == "id" and value:
                self.ids.add(value)


@functools.cache
def parsed(page):
    parser = Links()
    parser.feed(page.read_text(encoding="utf-8"))
    return parser


def target_of(site, own, page, raw):
    """The file a link lands on, a directory read as its `index.html`, a path that names a folder never as a regular
    file and a link without a path as `page` itself unless it names a host, or None when the link resolves to nothing.
    A path is split on its slashes ahead of the decode, and a segment that holds a slash behind its decode names no
    file. `site` arrives resolved, since the containment test reads it against a resolved target."""
    parts = urllib.parse.urlsplit(raw)
    path = parts.path
    if "\0" in urllib.parse.unquote(path):
        # No file name holds a null character, and the filesystem refuses one with a ValueError.
        return None
    if not path:
        if not parts.netloc:
            return page
        # A full address with no path names the host's root, where a bare fragment names the page itself.
        path = "/"
    # A path that ends with a slash or a dot segment names a folder, and a host serves no regular file under it.
    folder = urllib.parse.unquote(path.split("/")[-1]) in ("", ".", "..")
    if path.startswith("/"):
        # A root-relative link must carry the prefix site_url publishes this site under. A browser resolves
        # it against the host root, not against site/, so a link missing the prefix is dangling regardless
        # of whether some other path happens to exist under site/.
        rest = below_prefix(path, own)
        if rest is None:
            return None
        if any("/" in segment for segment in rest):
            # No file name holds a slash, and the join would read such a segment as two.
            return None
        target = site / "/".join(rest)
    else:
        # The dot segments resolve ahead of the slash test, so a `..` can take a segment with an escaped slash off the
        # path. A leading `..` stays for the join and for resolve.
        segments = resolve_dots(urllib.parse.unquote(part) for part in path.split("/"))
        if any("/" in segment for segment in segments):
            return None
        # A link that climbs above the site's root names a page outside the site, also where its path comes back in by
        # the name of the build's folder.
        if segments.count("..") > len(page.parent.relative_to(site).parts):
            return None
        target = page.parent.joinpath(*segments)
    target = target.resolve()
    if not target.is_relative_to(site):
        return None
    if target.is_file():
        return None if folder else target
    if target.is_dir() and (target / "index.html").is_file():
        return target / "index.html"
    return None


def resolves(site, own, page, raw):
    return target_of(site, own, page, raw) is not None


def fragment_missing_from(site, own, page, raw):
    """The page whose ids lack a link's fragment: the page itself for a bare `#x`, the resolved target for
    `page/#x`. None when the fragment is among them or there is none to check."""
    fragment = urllib.parse.unquote(urllib.parse.urlsplit(raw).fragment)
    if not fragment or raw == SKIP_LINK:
        return None
    target = target_of(site, own, page, raw)
    # A link that lands nowhere is the path check's finding, and an image or a file other than a page has no ids.
    if target is None or target.suffix != ".html":
        return None
    return None if fragment in parsed(target).ids else target


def check_links(site, own):
    # Resolved first, so a page and the target a link resolves to share one root for the paths a finding prints.
    site = site.resolve()
    pages = sorted(site.rglob("*.html"))
    if not pages:
        print(f"no pages under {site}. Build the site first.")
        return 1
    findings = 0
    named = set()

    def report(path, raw, reason):
        nonlocal findings
        print(f"{path.relative_to(site)}: {raw} {reason}")
        findings += 1

    for page in pages:
        parser = parsed(page)
        kinds = [(name, raw, link_kind(raw, own)) for name, raw in parser.values]
        for _, raw, kind in kinds:
            if kind == "font":
                report(page, raw, "names a font host of Google")
                named.add(page)
        for _, raw, kind in kinds:
            if kind == "site" and not resolves(site, own, page, raw):
                report(page, raw, "resolves to nothing")
        for name, raw, kind in kinds:
            # A `src` fragment is the theme's light and dark switch on an image, not a place on a page, so only an
            # `href` has its fragment checked.
            if kind == "site" and name == "href":
                target = fragment_missing_from(site, own, page, raw)
                if target is not None:
                    report(page, raw, f"names no heading or anchor in {target.relative_to(site)}")
    # A browser reads a style sheet's value against the sheet's folder, whichever page loads the sheet.
    for sheet in sorted(site.rglob("*.css")):
        for match in STYLE_LINK.finditer(sheet.read_text(encoding="utf-8")):
            raw = match["url"] if match["imported"] is None else match["imported"]
            kind = link_kind(raw, own)
            if kind == "font":
                report(sheet, raw, "names a font host of Google")
                named.add(sheet)
            elif kind == "site" and not resolves(site, own, sheet, raw):
                report(sheet, raw, "resolves to nothing")
    # A browser also reads an inline style, a script's output and a `style` attribute, and the two reads above know a
    # page's `href` and `src` and a sheet's `url()` and `@import` alone. So each file they reported no font host for
    # is searched for the two names as text. `bytes.lower` folds ASCII letters alone, as a host name does.
    for file in sorted(path for path in site.rglob("*") if path.is_file()):
        if file in named:
            continue
        text = file.read_bytes().lower()
        for host in FONT_HOSTS:
            if host.encode() in text:
                report(file, host, "is a font host of Google, named in the file")
    return 1 if findings else 0


FENCE = re.compile(r"^\s*(`{3,}|~{3,})")
CODE_SPAN = re.compile(r"(`+)(.+?)\1")
BACKTICK_RUN = re.compile(r"`+")
HTML_COMMENT = re.compile(r"<!--.*?-->")
DASHES = ("—", "–")
# The words of a working document that a reference page does not use. "commit", "lane", "plan" and "review" have a
# product sense (a committed stream, the fast lane, the plan meter, auto mode's review) and stay off the list. "shape"
# with a capital letter is case-sensitive, since "the shape a client sends" is prose.
VOCABULARY = re.compile(
    r"\b(sub-projects?|subprojects?|rulings?|tasks?|findings?|worktrees?|workstreams?|item [0-9]+|option [0-9])\b",
    re.IGNORECASE,
)
SHAPE_LETTER = re.compile(r"\bshape [A-Z]\b")
BARE_API_KEY = re.compile(r"\bapi_key\b")


def prose_files(paths: list[pathlib.Path]) -> list[pathlib.Path]:
    """Each file as it is given and each folder as its `*.md` files at each depth, sorted. With no path: the pages of
    the build tree and the repository's README."""
    files: list[pathlib.Path] = []
    for path in paths or [BUILD / "docs", ROOT / "README.md"]:
        files += sorted(path.rglob("*.md")) if path.is_dir() else [path]
    return files


def check_prose(files):
    """The mechanical content rules over a page's prose: fenced blocks dropped (a fence closes only on a bare fence
    line of its own character, at least as long), code spans removed with an open span carried across lines until a
    blank line or a fence ends its paragraph, HTML comments removed from each remaining line, the column count read
    on the original line."""
    findings = 0
    for path in files:
        if not path.is_file():
            print(f"{path} is missing")
            findings += 1
            continue
        shown = path.relative_to(ROOT) if path.is_relative_to(ROOT) else path
        fence, spanned = None, None
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            marker = FENCE.match(line)
            if fence is not None:
                # A shorter fence line, or one with an info string (a three-backtick `sh` line inside a three- or
                # four-backtick block), is content, not the close.
                run = marker.group(1) if marker else None
                if run and line.strip() == run and run[0] == fence[0] and len(run) >= len(fence):
                    fence = None
                continue
            if marker or not line.strip():
                # A code span never crosses a paragraph, so a backtick left open ends at a blank line or a fence.
                spanned = None
            if marker:
                fence = marker.group(1)
                continue
            if len(line) > 120 and not line.lstrip().startswith("|"):
                print(f"{shown}:{number}: columns: {len(line)}")
                findings += 1
            text = line
            if spanned:
                # The previous line opened a span, and only a backtick run of the opening run's length closes it, so
                # the text up to that run is code.
                closing = next((run for run in BACKTICK_RUN.finditer(text) if run.group() == spanned), None)
                if closing is None:
                    text = ""
                else:
                    text, spanned = text[closing.end() :], None
            text = CODE_SPAN.sub("", text)
            opening = BACKTICK_RUN.search(text)
            if opening:
                # A backtick run that no run of its length closes on the line opens a span that wraps onto the next
                # line.
                text, spanned = text[: opening.start()], opening.group()
            text = HTML_COMMENT.sub("", text)
            hits = (
                ("semicolon", ";" in text),
                ("dash", any(dash in text for dash in DASHES)),
                ("vocabulary", bool(VOCABULARY.search(text) or SHAPE_LETTER.search(text))),
                ("api_key", bool(BARE_API_KEY.search(text))),
            )
            for rule, hit in hits:
                if hit:
                    print(f"{shown}:{number}: {rule}: {text.strip()}")
                    findings += 1
    return 1 if findings else 0


USAGE = "usage: check-site.py links [SITE_DIR] | prose [PATH...]"


def main(argv: list[str]) -> int:
    if len(argv) in (2, 3) and argv[1] == "links":
        own = site_address(ROOT / "zensical.toml")
        if own is None:
            return 1
        return check_links(pathlib.Path(argv[2]) if len(argv) > 2 else SITE, own)
    if len(argv) >= 2 and argv[1] == "prose":
        return check_prose(prose_files([pathlib.Path(p) for p in argv[2:]]))
    print(USAGE)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
