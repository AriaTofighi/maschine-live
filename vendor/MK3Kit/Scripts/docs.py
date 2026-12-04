#!/usr/bin/env python3
"""MK3Kit documentation tooling (no dependencies, Python 3.8+).

  python3 Scripts/docs.py tables
      Regenerate the 72-button tables in both Protocol.md files from Sources/MK3Kit/MK3Button.swift.

  python3 Scripts/docs.py check [--only PATH ...]
      Bilingual documentation checks:
        * every English doc has a Simplified Chinese mirror and vice versa
        * structural parity per pair: headings, fenced code blocks, table rows, blockquotes
        * swift / bash code in each pair is identical once comments and string contents are ignored
        * language switcher present and pointing at the counterpart
        * links resolve (relative paths, github.com/chaoyi-ai/MK3Kit blob/tree URLs, <doc:> in DocC)
        * no untranslated Chinese in English docs (inline code, string literals and the generated
          table are allowed); no DocC-only syntax in the GitHub-flavored zh-CN mirror
        * generated button tables are up to date

  python3 Scripts/docs.py check-sources [--base REV] [--only PATH ...]
      Source comments are English, and code is unchanged versus REV (default HEAD) apart from comments.
      Sources/MK3Kit: string literals must also be unchanged (they are runtime strings).
      Demo and tests: string literal contents may change (human-facing messages).

Exit status is non-zero when any check fails.
"""
import argparse
import pathlib
import re
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DOCC = "Sources/MK3Kit/MK3Kit.docc"
ZH = "Documentation/zh-CN"
ARTICLES = ["MK3Kit", "GettingStarted", "Permissions", "Input", "LEDs", "Displays", "Protocol", "Troubleshooting"]
PAIRS = [("README.md", "README.zh-CN.md"), ("CHANGELOG.md", "CHANGELOG.zh-CN.md")] + [
    (f"{DOCC}/{a}.md", f"{ZH}/{a}.md") for a in ARTICLES
]
EN_ONLY = ["CLAUDE.md"]
GITHUB_PREFIXES = (
    "https://github.com/chaoyi-ai/MK3Kit/blob/main/",
    "https://github.com/chaoyi-ai/MK3Kit/tree/main/",
)
TABLE_BEGIN = "<!-- BEGIN GENERATED: button-table (python3 Scripts/docs.py tables) -->"
TABLE_END = "<!-- END GENERATED: button-table -->"
CJK = re.compile(r"[　-〿㐀-鿿豈-﫿＀-￯]")

SRC_STRICT = "Sources/MK3Kit"
SRC_LOOSE = ["Sources/MK3KitDemo", "Tests/MK3KitTests"]

errors = []


def err(path, line, msg):
    loc = f"{path}:{line}" if line else str(path)
    errors.append(f"{loc}: {msg}")


def read(rel):
    return (ROOT / rel).read_text(encoding="utf-8")


# ---------------------------------------------------------------------------
# Swift lexer: separates code, comments and string literals (handles \( ) interpolation)
# ---------------------------------------------------------------------------

class SwiftLex:
    def __init__(self, src):
        self.src = src
        self.i = 0
        self.strict = []    # code + string contents, comments removed
        self.loose = []     # code with string contents removed, comments removed
        self.comments = []  # (line, text)
        self.strings = []   # (line, text)
        self._code(top=True)

    def line_of(self, idx):
        return self.src.count("\n", 0, idx) + 1

    def emit(self, s, string=False):
        self.strict.append(s)
        if not string:
            self.loose.append(s)

    def _code(self, top):
        src, n = self.src, len(self.src)
        depth = 0
        while self.i < n:
            c = src[self.i]
            if src.startswith("//", self.i):
                end = src.find("\n", self.i)
                end = n if end < 0 else end
                self.comments.append((self.line_of(self.i), src[self.i:end]))
                self.emit(" ")
                self.i = end
            elif src.startswith("/*", self.i):
                start, nest, j = self.i, 0, self.i
                while j < n:
                    if src.startswith("/*", j):
                        nest += 1
                        j += 2
                    elif src.startswith("*/", j):
                        nest -= 1
                        j += 2
                        if nest == 0:
                            break
                    else:
                        j += 1
                self.comments.append((self.line_of(start), src[start:j]))
                self.emit(" ")
                self.i = j
            elif src.startswith('"""', self.i):
                self.i += 3
                self.emit('"""')
                self._string('"""')
            elif c == '"':
                self.i += 1
                self.emit('"')
                self._string('"')
            elif c == "(":
                depth += 1
                self.emit(c)
                self.i += 1
            elif c == ")":
                if depth == 0 and not top:
                    return  # end of interpolation; caller consumes ")"
                depth -= 1
                self.emit(c)
                self.i += 1
            else:
                self.emit(c)
                self.i += 1

    def _string(self, delim):
        src, n = self.src, len(self.src)
        start = self.i
        buf = []
        while self.i < n:
            if src.startswith("\\(", self.i):
                self.emit("".join(buf), string=True)
                buf = []
                self.emit("\\(")
                self.i += 2
                self._code(top=False)
                self.emit(")")
                self.i += 1
            elif src[self.i] == "\\" and self.i + 1 < n:
                buf.append(src[self.i:self.i + 2])
                self.i += 2
            elif src.startswith(delim, self.i):
                self.emit("".join(buf), string=True)
                self.strings.append((self.line_of(start), src[start:self.i]))
                self.emit(delim)
                self.i += len(delim)
                return
            elif delim == '"' and src[self.i] == "\n":
                break  # unterminated single-line string (pseudo-code); stop
            else:
                buf.append(src[self.i])
                self.i += 1
        self.emit("".join(buf), string=True)
        self.strings.append((self.line_of(start), src[start:self.i]))


def squash(parts):
    return " ".join("".join(parts).split())


def strip_bash(line):
    out, quote = [], None
    for ch in line:
        if quote:
            if ch == quote:
                quote = None
            out.append(ch)
        elif ch in "'\"":
            quote = ch
            out.append(ch)
        elif ch == "#":
            break
        else:
            out.append(ch)
    return "".join(out)


def strip_quoted(line):
    return re.sub(r'"[^"]*"', '""', line)


# ---------------------------------------------------------------------------
# Markdown structure
# ---------------------------------------------------------------------------

FENCE = re.compile(r"^\s*(`{3,}|~{3,})\s*([\w+-]*)")


def parse_md(text):
    """Returns (outside, blocks, table_region).
    outside: list of (lineno, line) not inside fenced code.
    blocks: list of dicts {lang, start, lines}.
    table_region: (begin_line, end_line) of the generated table, or None."""
    outside, blocks = [], []
    cur = None
    region = None
    begin = None
    for no, line in enumerate(text.split("\n"), 1):
        if cur is None:
            m = FENCE.match(line)
            if m:
                cur = {"fence": m.group(1), "lang": m.group(2).lower(), "start": no, "lines": []}
                continue
            if line.strip() == TABLE_BEGIN:
                begin = no
            if line.strip() == TABLE_END and begin is not None:
                region = (begin, no)
            outside.append((no, line))
        else:
            if line.strip().startswith(cur["fence"][0] * len(cur["fence"])) and line.strip().strip(cur["fence"][0]) == "":
                blocks.append(cur)
                cur = None
            else:
                cur["lines"].append((no, line))
    if cur is not None:
        blocks.append(cur)
    return outside, blocks, region


def metrics(text):
    outside, blocks, _ = parse_md(text)
    h = {1: 0, 2: 0, 3: 0, 4: 0}
    rows = quotes = 0
    prev_quote = False
    for _, line in outside:
        m = re.match(r"^(#{1,4}) ", line)
        if m:
            h[len(m.group(1))] += 1
        if line.lstrip().startswith("|"):
            rows += 1
        is_quote = line.lstrip().startswith(">")
        if is_quote and not prev_quote:
            quotes += 1
        prev_quote = is_quote
    code = []
    for b in blocks:
        body = "\n".join(l for _, l in b["lines"])
        if b["lang"] == "swift":
            code.append(("swift", squash(SwiftLex(body).loose)))
        elif b["lang"] in ("bash", "sh", "zsh", "shell"):
            code.append(("bash", squash(strip_bash(l) for _, l in b["lines"])))
        else:
            code.append((b["lang"] or "text", None))
    return {"h1": h[1], "h2": h[2], "h3": h[3], "h4": h[4], "rows": rows, "quotes": quotes, "code": code}


def strip_inline_code(line):
    line = re.sub(r"``[^`]+``", "", line)
    return re.sub(r"`[^`]*`", "", line)


LINK = re.compile(r"\]\(([^)\s]+)(?:\s+\"[^\"]*\")?\)")
DOC_LINK = re.compile(r"<doc:([A-Za-z0-9_-]+)(?:#[^>]*)?>")


def check_links(rel, text):
    outside, _, _ = parse_md(text)
    base = (ROOT / rel).parent
    is_docc = rel.startswith(DOCC)
    for no, line in outside:
        scan = re.sub(r"`[^`]*`", "", line)
        for target in LINK.findall(scan):
            if target.startswith("#") or target.startswith("mailto:"):
                continue
            if target.startswith(("http://", "https://")):
                for p in GITHUB_PREFIXES:
                    if target.startswith(p):
                        local = target[len(p):].split("#")[0]
                        if local and not (ROOT / local).exists():
                            err(rel, no, f"GitHub link points at missing path: {local}")
                continue
            if is_docc:
                err(rel, no, f"relative link in DocC article (use <doc:> or an absolute GitHub URL): {target}")
                continue
            path = target.split("#")[0]
            if path and not (base / path).exists():
                err(rel, no, f"broken relative link: {target}")
        for name in DOC_LINK.findall(scan):
            if not is_docc:
                err(rel, no, f"<doc:{name}> outside DocC (GitHub cannot resolve it)")
            elif name not in ARTICLES:
                err(rel, no, f"<doc:{name}> does not match an article")


def check_en_text(rel, text):
    outside, blocks, region = parse_md(text)
    for no, line in outside:
        if region and region[0] <= no <= region[1]:
            continue
        scan = strip_inline_code(line).replace("[简体中文]", "")
        if CJK.search(scan):
            err(rel, no, f"untranslated text: {line.strip()[:80]}")
    for b in blocks:
        if b["lang"] == "swift":
            body = "\n".join(l for _, l in b["lines"])
            lex = SwiftLex(body)
            for cl, c in lex.comments:
                if CJK.search(c):
                    err(rel, b["start"] + cl, f"untranslated code comment: {c.strip()[:80]}")
            if CJK.search("".join(lex.loose)):
                err(rel, b["start"], "Chinese outside string literals in swift block")
        else:
            for no, line in b["lines"]:
                scan = strip_quoted(line)
                if CJK.search(scan):
                    err(rel, no, f"untranslated text in code block: {line.strip()[:80]}")


def check_zh_syntax(rel, text):
    outside, _, _ = parse_md(text)
    for no, line in outside:
        if re.match(r"^\s*>\s*(Note|Tip|Important|Warning|Experiment):", line):
            err(rel, no, "DocC aside in GitHub mirror; use > [!NOTE] / [!TIP] / [!IMPORTANT] / [!WARNING]")
        if re.search(r"``[^`\s][^`]*``", line):
            err(rel, no, "DocC ``symbol`` link in GitHub mirror; use `Type.member`")


def check_docc_syntax(rel, text):
    outside, _, _ = parse_md(text)
    for no, line in outside:
        if re.match(r"^\s*>\s*\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]", line):
            err(rel, no, "GitHub alert syntax in DocC article; use > Note: / Tip: / Important: / Warning:")


def check_switcher(en, zh, en_text, zh_text):
    head_en = "\n".join(en_text.split("\n")[:25])
    head_zh = "\n".join(zh_text.split("\n")[:25])
    m = re.search(r"\[简体中文\]\(([^)]+)\)", head_en)
    if not m:
        err(en, 0, "missing language switcher [简体中文](...) near the top")
    else:
        t = m.group(1)
        expect_abs = GITHUB_PREFIXES[0] + zh
        ok = t == expect_abs or ((ROOT / en).parent / t).resolve() == (ROOT / zh).resolve()
        if not ok:
            err(en, 0, f"switcher should point at {zh}, got {t}")
    m = re.search(r"\[English\]\(([^)]+)\)", head_zh)
    if not m:
        err(zh, 0, "missing language switcher [English](...) near the top")
    else:
        t = m.group(1)
        ok = t == GITHUB_PREFIXES[0] + en or ((ROOT / zh).parent / t).resolve() == (ROOT / en).resolve()
        if not ok:
            err(zh, 0, f"switcher should point at {en}, got {t}")


def check_pair(en, zh):
    for rel in (en, zh):
        if not (ROOT / rel).exists():
            err(rel, 0, "missing file (every doc needs an English original and a zh-CN mirror)")
            return
    en_text, zh_text = read(en), read(zh)
    me, mz = metrics(en_text), metrics(zh_text)
    for k in ("h1", "h2", "h3", "h4", "rows", "quotes"):
        if me[k] != mz[k]:
            err(en, 0, f"parity: {k} en={me[k]} zh={mz[k]} ({zh})")
    if len(me["code"]) != len(mz["code"]):
        err(en, 0, f"parity: code blocks en={len(me['code'])} zh={len(mz['code'])} ({zh})")
    else:
        for idx, ((le, ce), (lz, cz)) in enumerate(zip(me["code"], mz["code"]), 1):
            if le != lz:
                err(en, 0, f"parity: code block #{idx} language en={le} zh={lz}")
            elif ce is not None and ce != cz:
                err(en, 0, f"parity: code block #{idx} ({le}) differs beyond comments/strings\n    en: {ce[:160]}\n    zh: {cz[:160]}")
    check_switcher(en, zh, en_text, zh_text)
    check_links(en, en_text)
    check_links(zh, zh_text)
    check_en_text(en, en_text)
    check_zh_syntax(zh, zh_text)
    if en.startswith(DOCC):
        check_docc_syntax(en, en_text)


# ---------------------------------------------------------------------------
# Button tables
# ---------------------------------------------------------------------------

def parse_buttons():
    src = read("Sources/MK3Kit/MK3Button.swift")
    head = src[: src.index("var name: String")]
    cases = {}
    for m in re.finditer(r"\bcase\s+([^\n]+)", head):
        for part in m.group(1).split(","):
            mm = re.match(r"\s*(\w+)\s*=\s*(\d+)", part)
            if mm:
                cases[mm.group(1)] = int(mm.group(2))

    def block(a, b):
        return src[src.index(a): src.index(b)]

    names = dict(re.findall(r'case \.(\w+): return "([^"]*)"', block("var name: String", "var identifier")))
    white = dict(re.findall(r"case \.(\w+): return (\d+)", block("var whiteLEDAddr", "var indexedLEDAddr")))
    indexed = dict(re.findall(r"case \.(\w+): return (\d+)", block("var indexedLEDAddr", "static let sections")))
    missing = [c for c in cases if c not in names]
    if missing:
        sys.exit(f"docs.py: could not find names for {missing}")
    return [(c, v, names[c], white.get(c), indexed.get(c)) for c, v in sorted(cases.items(), key=lambda kv: kv[1])]


def en_label(ident, name):
    special = {
        "navPush": "4D push", "navUp": "4D up", "navRight": "4D right", "navDown": "4D down",
        "navLeft": "4D left", "navTouch": "4D touch",
        "arrowRight": "▶ (page right)", "arrowLeft": "◀ (page left)",
    }
    if ident in special:
        return special[ident]
    m = re.fullmatch(r"d(\d)", ident)
    if m:
        return f"Display button {m.group(1)}"
    m = re.fullmatch(r"knobTouch(\d)", ident)
    if m:
        return f"Knob {m.group(1)} touch"
    if CJK.search(name):
        sys.exit(f"docs.py: add an English label for {ident} ({name}) in en_label()")
    return name


def render_table(lang):
    rows = []
    if lang == "en":
        rows += ["| case | rawValue | byte.bit | Control | LED |", "|---|---|---|---|---|"]
    else:
        rows += ["| case | 编号 | 字节.位 | 丝印 | LED |", "|---|---|---|---|---|"]
    for ident, v, name, w, ix in parse_buttons():
        if w:
            led = f"white @{w}" if lang == "en" else f"白光 @{w}"
        elif ix:
            led = f"indexed @{ix}" if lang == "en" else f"索引色 @{ix}"
        else:
            led = "—"
        label = en_label(ident, name) if lang == "en" else name
        rows.append(f"| `{ident}` | {v} | {v // 8 + 1}.{v % 8} | {label} | {led} |")
    return "\n".join(rows)


def with_table(text, lang):
    b, e = text.find(TABLE_BEGIN), text.find(TABLE_END)
    if b < 0 or e < 0 or e < b:
        return None
    return text[: b + len(TABLE_BEGIN)] + "\n\n" + render_table(lang) + "\n\n" + text[e:]


TABLE_FILES = [(f"{DOCC}/Protocol.md", "en"), (f"{ZH}/Protocol.md", "zh")]


def cmd_tables():
    for rel, lang in TABLE_FILES:
        text = read(rel)
        new = with_table(text, lang)
        if new is None:
            sys.exit(f"{rel}: generated table markers not found")
        (ROOT / rel).write_text(new, encoding="utf-8")
        print(f"updated {rel}")


def check_tables(only):
    for rel, lang in TABLE_FILES:
        if only and rel not in only:
            continue
        if not (ROOT / rel).exists():
            continue
        text = read(rel)
        new = with_table(text, lang)
        if new is None:
            err(rel, 0, "generated table markers missing")
        elif new != text:
            err(rel, 0, "button table is stale; run: python3 Scripts/docs.py tables")


# ---------------------------------------------------------------------------
# Sources
# ---------------------------------------------------------------------------

def git_show(rev, rel):
    r = subprocess.run(["git", "-C", str(ROOT), "show", f"{rev}:{rel}"], capture_output=True, text=True)
    return r.stdout if r.returncode == 0 else None


def cmd_check_sources(base, only):
    files = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / SRC_STRICT).glob("*.swift"))
    loose = []
    for d in SRC_LOOSE:
        loose += sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / d).glob("*.swift"))
    for rel in files + loose:
        if only and rel not in only:
            continue
        text = read(rel)
        lex = SwiftLex(text)
        for line, c in lex.comments:
            if CJK.search(c):
                err(rel, line, f"comment not in English: {c.strip()[:80]}")
        old = git_show(base, rel)
        if old is None:
            continue
        old_lex = SwiftLex(old)
        strict = rel in files
        a = squash(old_lex.strict if strict else old_lex.loose)
        b = squash(lex.strict if strict else lex.loose)
        if a != b:
            i = next((k for k in range(min(len(a), len(b))) if a[k] != b[k]), min(len(a), len(b)))
            what = "code or string literals" if strict else "code"
            err(rel, 0, f"{what} changed vs {base} (only comments may change)\n    was: …{a[max(0, i - 60): i + 60]}\n    now: …{b[max(0, i - 60): i + 60]}")


# ---------------------------------------------------------------------------

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("tables")
    c = sub.add_parser("check")
    c.add_argument("--only", nargs="*", default=[])
    s = sub.add_parser("check-sources")
    s.add_argument("--base", default="HEAD")
    s.add_argument("--only", nargs="*", default=[])
    args = ap.parse_args()

    if args.cmd == "tables":
        cmd_tables()
        return 0
    if args.cmd == "check":
        only = set(args.only)
        for en, zh in PAIRS:
            if only and en not in only and zh not in only:
                continue
            check_pair(en, zh)
        for rel in EN_ONLY:
            if only and rel not in only:
                continue
            text = read(rel)
            check_links(rel, text)
            check_en_text(rel, text)
        zh_dir = ROOT / ZH
        if zh_dir.exists() and not only:
            for p in zh_dir.glob("*.md"):
                if p.stem not in ARTICLES:
                    err(p.relative_to(ROOT), 0, "zh-CN article without an English DocC original")
        check_tables(only)
    if args.cmd == "check-sources":
        cmd_check_sources(args.base, set(args.only))

    if errors:
        print("\n".join(errors))
        print(f"\n{len(errors)} problem(s)")
        return 1
    print("ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
