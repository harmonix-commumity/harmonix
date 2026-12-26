"""Render the harmonix manual and options tree into a static site.

Inputs come from docs/default.nix:
  --tree          JSON written by options-tree.nix
  --manual-dir    the manual's markdown pages
  --manpage-urls  {"foo(5)": "https://..."} for {manpage} roles
  --static-dir    css/js copied as-is
"""

import argparse
import html
import json
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path

from markdown_it import MarkdownIt
from mdit_py_plugins.anchors import anchors_plugin
from mdit_py_plugins.container import container_plugin
from mdit_py_plugins.deflist import deflist_plugin
from pygments import highlight
from pygments.formatters import HtmlFormatter
from pygments.lexers import get_lexer_by_name
from pygments.util import ClassNotFound

ADMONITIONS = ("note", "tip", "important", "warning", "caution")

# Manual pages in sidebar order; others follow alphabetically.
MANUAL_ORDER = [
    ("index.md", "Introduction"),
    ("harmonix-vs-nixos.md", "Comparing harmonix and NixOS"),
    ("FAQ.md", "Frequently Asked Questions"),
    ("installation.md", "Installation"),
    ("configuring.md", "Configuration"),
]

NIX_KEYWORDS = {"if", "then", "else", "assert", "with", "let", "in", "rec", "inherit", "or"}
OLD_OPTIONS_URL = re.compile(r"^https://harmonix-community\.github\.io/harmonix/options\.html(?:#option-(.+))?$")
IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_'-]*$")


# The old ndg site had every option on /options.html#option-<name>. Keep
# those links working by sending them to the option's new page.
OLD_OPTIONS_REDIRECT = """<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><title>Options</title>
<script src="static/search-index.js"></script>
<script>
  const want = decodeURIComponent(location.hash.replace(/^#(option-)?/, ""));
  const norm = (s) => s.replace(/[^A-Za-z0-9.]/g, "").toLowerCase();
  const hit = want && (window.HARMONIX_SEARCH || []).find(([name]) => norm(name) === norm(want));
  location.replace(hit ? hit[1] : "options/index.html");
</script>
</head><body><a href="options/index.html">Options</a></body></html>
"""


def esc(s):
    return html.escape(str(s), quote=True)


# --------------------------------------------------------------------------
# option paths


def show_elem(e):
    """One element of an option path, quoted the way lib.showOption does."""
    if (e.startswith("<") and e.endswith(">")) or e == "*":
        return e
    if IDENT.match(e) and e not in NIX_KEYWORDS:
        return e
    return json.dumps(e)


def show_loc(loc):
    return ".".join(show_elem(e) for e in loc)


def anchor_id(loc):
    """A fragment-safe id for an option path."""
    s = show_loc(loc)
    s = re.sub(r"<([^>]*)>", r"_\1_", s).replace("*", "_").replace('"', "")
    return re.sub(r"[^A-Za-z0-9_.\-]", "-", s)


def count_options(nodes):
    n = 0
    for x in nodes:
        if x["kind"] == "option":
            n += 1
            for v in x["subOptions"]:
                n += count_options(v["children"])
        else:
            n += count_options(x["children"])
    return n


# --------------------------------------------------------------------------
# pages


@dataclass
class Page:
    title: str
    path: str  # output path, relative to the site root
    loc: list = field(default_factory=list)
    nodes: list = field(default_factory=list)  # tree nodes rendered here
    subpages: list = field(default_factory=list)
    parent: "Page | None" = None


def plan_option_pages(tree):
    """One page per namespace: its own options, and links to the namespaces below it."""
    root = Page("Options", "options/index.html")
    pages = [root]

    def fill(page, nodes):
        for node in nodes:
            if node["kind"] == "group":
                sub = Page(show_loc(node["loc"]), f"options/{anchor_id(node['loc'])}.html", node["loc"], parent=page)
                page.subpages.append(sub)
                pages.append(sub)
                fill(sub, node["children"])
            else:
                page.nodes.append(node)

    fill(root, tree)
    return root, pages


# --------------------------------------------------------------------------
# markdown


class Markdown:
    def __init__(self, manpage_urls, option_url):
        self.manpage_urls = manpage_urls
        self.option_url = option_url
        self.formatter = HtmlFormatter(nowrap=True)

        # Option descriptions, and manual pages (which also get heading anchors).
        self.md = self.make_parser(allow_html=False)
        self.md_manual = self.make_parser(allow_html=True).use(anchors_plugin, max_level=6, permalink=True, permalinkSymbol="#")

    def make_parser(self, allow_html):
        md = MarkdownIt("commonmark", {"html": allow_html, "typographer": False, "highlight": self.highlight})
        md.enable(["table", "strikethrough"])
        md.use(deflist_plugin)
        for kind in ADMONITIONS:
            md.use(
                container_plugin,
                name=kind,
                validate=lambda params, kind=kind: params.strip() in (kind, "{." + kind + "}"),
                render=self.render_container(kind),
            )
        md.core.ruler.push("roles", self.roles_rule)
        md.core.ruler.push("alerts", self.alerts_rule)
        md.core.ruler.push("links", self.links_rule)
        return md

    def links_rule(self, state):
        """Point links at the old ndg options page, and at .md files, into this site."""
        for block in state.tokens:
            for tok in block.children or []:
                if tok.type != "link_open":
                    continue
                href = tok.attrs.get("href", "")
                m = OLD_OPTIONS_URL.match(href)
                if m:
                    tok.attrs["href"] = (m.group(1) and self.option_url(m.group(1))) or "/options/index.html"
                elif href.startswith("#"):
                    # Heading slugs are lower case; the manual's links aren't always.
                    tok.attrs["href"] = href.lower()
                elif not re.match(r"^[a-z]+:", href):
                    tok.attrs["href"] = re.sub(r"^(?:\./)?([^/#]+)\.md(#.*)?$", r"/\1.html\2", href)

    def highlight(self, code, lang, _attrs):
        try:
            lexer = get_lexer_by_name(lang or "text")
        except ClassNotFound:
            return ""
        return highlight(code, lexer, self.formatter)

    @staticmethod
    def render_container(kind):
        def render(self, tokens, idx, _options, _env):
            if tokens[idx].nesting == 1:
                return f'<div class="admonition {kind}"><p class="admonition-title">{kind.title()}</p>\n'
            return "</div>\n"

        return render

    def roles_rule(self, state):
        """`{option}`foo.bar``, `{manpage}`ls(1)``, `{file}`...`` and friends."""
        for block in state.tokens:
            if block.type != "inline" or not block.children:
                continue
            children = block.children
            for i in range(len(children) - 1):
                text, code = children[i], children[i + 1]
                if text.type != "text" or code.type != "code_inline":
                    continue
                m = re.search(r"\{(\w+)\}$", text.content)
                if not m:
                    continue
                role = m.group(1)
                text.content = text.content[: m.start()]
                code.type = "html_inline"
                code.content = self.render_role(role, code.content)

    def render_role(self, role, value):
        if role == "option":
            url = self.option_url(value)
            inner = f'<code class="role-option">{esc(value)}</code>'
            return f'<a href="{esc(url)}">{inner}</a>' if url else inner
        if role == "manpage":
            url = self.manpage_urls.get(value)
            inner = f'<code class="role-manpage">{esc(value)}</code>'
            return f'<a href="{esc(url)}">{inner}</a>' if url else inner
        return f'<code class="role-{esc(role)}">{esc(value)}</code>'

    def alerts_rule(self, state):
        """GitHub-style `> [!NOTE]` blockquotes become admonitions."""
        tokens = state.tokens
        for i, tok in enumerate(tokens):
            if tok.type != "blockquote_open" or i + 2 >= len(tokens):
                continue
            inline = tokens[i + 2]
            if inline.type != "inline":
                continue
            m = re.match(r"\s*\[!(\w+)\]\s*", inline.content)
            if not m or m.group(1).lower() not in ADMONITIONS:
                continue
            kind = m.group(1).lower()
            # Find the matching close before retyping anything.
            depth = 0
            for j in range(i, len(tokens)):
                if tokens[j].type == "blockquote_open":
                    depth += 1
                elif tokens[j].type == "blockquote_close":
                    depth -= 1
                    if depth == 0:
                        tokens[j].type = "html_block"
                        tokens[j].content = "</div>\n"
                        break
            tok.type = "html_block"
            tok.content = f'<div class="admonition {kind}"><p class="admonition-title">{kind.title()}</p>\n'
            # Drop the marker from the first text node (and a softbreak after it).
            kids = inline.children or []
            if kids and kids[0].type == "text":
                kids[0].content = re.sub(r"^\s*\[!\w+\]\s*", "", kids[0].content)
                if kids[0].content == "" and len(kids) > 1 and kids[1].type == "softbreak":
                    del kids[:2]

    def render(self, text, env=None):
        return self.md.render(text or "", env or {})

    def render_manual(self, text, env=None):
        env = env if env is not None else {}
        tokens = self.md_manual.parse(text, env)
        headings = []
        for i, t in enumerate(tokens):
            if t.type == "heading_open" and t.tag in ("h2", "h3") and t.attrs.get("id"):
                headings.append((int(t.tag[1]), t.attrs["id"], tokens[i + 1].content))
        title = next((tokens[i + 1].content for i, t in enumerate(tokens) if t.type == "heading_open" and t.tag == "h1"), None)
        return self.md_manual.renderer.render(tokens, self.md_manual.options, env), headings, title


# --------------------------------------------------------------------------
# site


class Site:
    def __init__(self, args):
        self.args = args
        self.out = Path(args.out)
        self.title = args.title
        self.repo_url = args.repo_url

        self.tree = json.loads(Path(args.tree).read_text())
        self.options_root, self.option_pages = plan_option_pages(self.tree)

        # Every option path -> (page, anchor), for links and search.
        self.option_index = {}
        for page in self.option_pages:
            self.index_nodes(page, page.nodes)

        self.md = Markdown(json.loads(Path(args.manpage_urls).read_text()), self.option_url)

        manual_dir = Path(args.manual_dir)
        files = sorted(p.name for p in manual_dir.glob("*.md"))
        ordered = [name for name, _ in MANUAL_ORDER if name in files] + [f for f in files if f not in dict(MANUAL_ORDER)]
        self.manual = []
        for name in ordered:
            body, headings, h1 = self.md.render_manual((manual_dir / name).read_text())
            title = dict(MANUAL_ORDER).get(name) or h1 or name[:-3]
            out = "index.html" if name == "index.md" else name[:-3] + ".html"
            self.manual.append({"title": title, "path": out, "body": body, "headings": headings})

    def index_nodes(self, page, nodes):
        for x in nodes:
            if x["kind"] == "option":
                self.option_index[show_loc(x["loc"])] = (page, anchor_id(x["loc"]), x)
                for v in x["subOptions"]:
                    self.index_nodes(page, v["children"])
            else:
                self.option_index.setdefault(show_loc(x["loc"]), (page, anchor_id(x["loc"]), x))
                self.index_nodes(page, x["children"])
        for sub in page.subpages:
            self.option_index.setdefault(show_loc(sub.loc), (sub, None, None))

    def option_url(self, name, base=""):
        """URL of an option, or of its closest documented parent."""
        parts = name.split(".")
        for n in range(len(parts), 0, -1):
            hit = self.option_index.get(".".join(parts[:n]))
            if hit:
                page, anchor, _ = hit
                return "/" + page.path + (f"#{anchor}" if anchor else "")
        return None

    # ---- layout ------------------------------------------------------------

    def rel(self, from_path, to_path):
        """Make a site-absolute path ('/x/y.html#z') relative to from_path."""
        depth = from_path.count("/")
        return "../" * depth + to_path.lstrip("/")

    def fix_links(self, page_path, body):
        # Site-absolute hrefs ("/options/..") become relative, so the site
        # works from file:// and under any prefix.
        return re.sub(r'href="/([^"/][^"]*)"', lambda m: f'href="{self.rel(page_path, m.group(1))}"', body)

    def layout(self, path, title, body, nav_active, aside=""):
        r = lambda p: self.rel(path, p)
        manual_links = "".join(
            f'<li><a href="{r(m["path"])}"{" aria-current=page" if m["path"] == path else ""}>{esc(m["title"])}</a></li>'
            for m in self.manual
        )
        option_links = "".join(
            f'<li><a href="{r(p.path)}"{" aria-current=page" if self.page_contains(p, path) else ""}>'
            f'<code>{esc(p.title)}</code></a></li>'
            for p in self.options_root.subpages
        )
        page = f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{esc(title)} · {esc(self.title)}</title>
<meta name="claude:search" content="Documentation for harmonix, a Nix-based Linux distribution using finit as init. A manual plus a searchable reference of every module option, with sub-options shown nested under the option that holds them. Like the NixOS options search and manual.">
<link rel="icon" href="{r('harmonix-logo.svg')}" type="image/svg+xml">
<link rel="stylesheet" href="{r('static/style.css')}">
<link rel="stylesheet" href="{r('static/pygments.css')}">
<script>document.documentElement.dataset.root = {json.dumps(r(''))};</script>
<script defer src="{r('static/search-index.js')}"></script>
<script defer src="{r('static/site.js')}"></script>
</head>
<body>
<header class="topbar">
  <a class="brand" href="{r('index.html')}"><img src="{r('harmonix-logo.svg')}" alt="" width="24" height="24">{esc(self.title)}</a>
  <nav class="topnav">
    <a href="{r('index.html')}"{' class="active"' if nav_active == 'manual' else ''}>Manual</a>
    <a href="{r('options/index.html')}"{' class="active"' if nav_active == 'options' else ''}>Options</a>
  </nav>
  <div class="search">
    <input id="search" type="search" placeholder="Search options  ( / )" autocomplete="off" aria-label="Search options">
    <ol id="search-results" hidden></ol>
  </div>
</header>
<div class="layout">
  <nav class="sidebar" aria-label="Site">
    <details open><summary>Manual</summary><ul>{manual_links}</ul></details>
    <details open><summary>Options</summary><ul class="namespaces">{option_links}</ul></details>
  </nav>
  <main>{body}</main>
  <aside class="outline" aria-label="On this page">{aside}</aside>
</div>
<footer>Generated from the harmonix module tree &middot; <a href="{esc(self.repo_url)}">harmonix repository</a></footer>
</body>
</html>
"""
        return self.fix_links(path, page)

    def page_contains(self, page, path):
        return page.path == path or any(self.page_contains(s, path) for s in page.subpages)

    def write(self, path, content):
        target = self.out / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content)

    # ---- option rendering --------------------------------------------------

    def render_value(self, value):
        if value is None:
            return ""
        if isinstance(value, dict) and value.get("_type") == "literalMD":
            return self.md.render(value["text"])
        text = value["text"] if isinstance(value, dict) else str(value)
        code = highlight(text, get_lexer_by_name("nix"), self.md.formatter).rstrip("\n")
        return f'<pre class="value"><code>{code}</code></pre>'

    def render_name(self, loc, parent_len):
        """The full path, with the part above the parent dimmed."""
        shown = [show_elem(e) for e in loc]
        head = ".".join(shown[:parent_len])
        tail = ".".join(shown[parent_len:])
        head_html = f'<span class="path-head">{esc(head)}.</span>' if head else ""
        tail_html = re.sub(r"(&lt;[^&]*&gt;|\*)", r'<span class="placeholder">\1</span>', esc(tail))
        return f"<code>{head_html}<span class=\"path-tail\">{tail_html}</span></code>"

    def render_declarations(self, decls):
        links = []
        for d in decls:
            name = esc(d["name"]) + (f":{d['line']}" if d.get("line") else "")
            links.append(f'<a href="{esc(d["url"])}">{name}</a>' if d.get("url") else f"<span>{name}</span>")
        return "<br>".join(links)

    def render_option(self, opt, parent_len, depth):
        oid = anchor_id(opt["loc"])
        n_sub = sum(count_options(v["children"]) for v in opt["subOptions"])
        badges = ""
        if opt.get("readOnly"):
            badges += '<span class="badge">read-only</span>'
        if n_sub:
            badges += f'<span class="badge sub">{n_sub} sub-option{"s" if n_sub != 1 else ""}</span>'

        meta = [("Type", f'<code class="type">{esc(opt["type"])}</code>')]
        if "default" in opt and opt["default"] is not None:
            meta.append(("Default", self.render_value(opt["default"])))
        if "example" in opt and opt["example"] is not None:
            meta.append(("Example", self.render_value(opt["example"])))
        if opt["declarations"]:
            meta.append(("Declared in", self.render_declarations(opt["declarations"])))
        meta_html = "".join(f"<dt>{k}</dt><dd>{v}</dd>" for k, v in meta)

        subs = ""
        for v in opt["subOptions"]:
            loc_text = esc(show_loc(v["loc"]))
            via = f' <span class="via">when given as {esc(" / ".join(v["via"]))}</span>' if v["via"] else ""
            children = self.render_nodes(v["children"], len(v["loc"]), depth + 1)
            count = count_options(v["children"])
            # Deep trees start folded, so a page doesn't open as a wall of text.
            open_attr = " open" if depth < 2 else ""
            subs += (
                f'<details class="variant"{open_attr}><summary>Options of <code>{loc_text}</code>{via}'
                f' <span class="count">{count}</span></summary><div class="children">{children}</div></details>'
            )

        return (
            f'<section class="option depth-{min(depth, 6)}" id="{oid}">'
            f'<div class="option-head"><a class="option-name" href="#{oid}">{self.render_name(opt["loc"], parent_len)}</a>{badges}</div>'
            f'<div class="option-desc">{self.md.render(opt.get("description") or "")}</div>'
            f'<dl class="option-meta">{meta_html}</dl>'
            f"{subs}</section>"
        )

    def render_group(self, group, parent_len, depth):
        gid = anchor_id(group["loc"])
        inner = self.render_nodes(group["children"], len(group["loc"]), depth)
        return (
            f'<section class="group" id="{gid}"><h2 class="group-name"><a href="#{gid}">'
            f'{self.render_name(group["loc"], parent_len)}</a></h2>{inner}</section>'
        )

    def render_nodes(self, nodes, parent_len, depth):
        out = []
        for x in nodes:
            out.append(self.render_option(x, parent_len, depth) if x["kind"] == "option" else self.render_group(x, parent_len, depth))
        return "".join(out)

    def outline(self, nodes, parent_len, depth=0):
        """The nested "on this page" tree."""
        items = []
        for x in nodes:
            label = ".".join(show_elem(e) for e in x["loc"][parent_len:])
            link = f'<a href="#{anchor_id(x["loc"])}">{esc(label)}</a>'
            if x["kind"] == "group":
                kids = [(x["children"], len(x["loc"]))]
            else:
                kids = [(v["children"], len(v["loc"])) for v in x["subOptions"]]
            inner = "".join(self.outline(c, pl, depth + 1) for c, pl in kids)
            if inner:
                open_attr = " open" if depth < 1 else ""
                items.append(f"<li><details{open_attr}><summary>{link}</summary>{inner}</details></li>")
            else:
                items.append(f"<li>{link}</li>")
        return f"<ul>{''.join(items)}</ul>" if items else ""

    def breadcrumbs(self, page):
        chain = []
        p = page
        while p:
            chain.append(p)
            p = p.parent
        chain.reverse()
        parts = [f'<a href="/{c.path}">{esc(c.title)}</a>' for c in chain[:-1]] + [f"<span>{esc(chain[-1].title)}</span>"]
        return f'<nav class="breadcrumbs">{" / ".join(parts)}</nav>'

    def render_option_page(self, page):
        own = count_options(page.nodes)
        below = sum(self.page_count(s) for s in page.subpages)
        lede = f'{own} option{"s" if own != 1 else ""}' if own else "No options of its own"
        if below:
            lede += f", {below} in the namespaces below"
        if any(x["subOptions"] for x in page.nodes):
            lede += '. <button class="toggle-all" type="button">Expand all</button>'
        else:
            lede += "."
        subpage_list = ""
        if page.subpages:
            rows = "".join(
                f'<li><a href="/{s.path}"><code>{esc(s.title)}</code></a> <span class="count">{self.page_count(s)}</span></li>'
                for s in page.subpages
            )
            subpage_list = f'<h2 class="subpages-title">Namespaces</h2><ul class="subpages">{rows}</ul>'
        title = f"<code>{esc(page.title)}</code>" if page.loc else esc(page.title)
        crumbs = self.breadcrumbs(page) if page.parent else ""
        body = (
            f'{crumbs}<h1>{title}</h1><p class="lede">{lede}</p>'
            f"{subpage_list}{self.render_nodes(page.nodes, len(page.loc), 0)}"
        )
        aside = self.outline(page.nodes, len(page.loc))
        if aside:
            aside = "<h2>On this page</h2>" + aside
        return self.layout(page.path, page.title, body, "options", aside)

    def page_count(self, page):
        return count_options(page.nodes) + sum(self.page_count(s) for s in page.subpages)

    # ---- output ------------------------------------------------------------

    def search_index(self):
        entries = []
        for name, (page, anchor, node) in self.option_index.items():
            if not node or node["kind"] != "option":
                continue
            desc = re.sub(r"\s+", " ", re.sub(r"[`*_\[\]{}]|\(http[^)]*\)", "", node.get("description") or "")).strip()
            entries.append([name, page.path + "#" + anchor, desc[:140]])
        entries.sort()
        return "window.HARMONIX_SEARCH = " + json.dumps(entries, separators=(",", ":")) + ";\n"

    def build(self):
        self.out.mkdir(parents=True, exist_ok=True)
        static = self.out / "static"
        static.mkdir(exist_ok=True)
        # copyfile, not copytree: it would keep the store's read-only modes.
        for f in Path(self.args.static_dir).iterdir():
            shutil.copyfile(f, static / f.name)
        (static / "pygments.css").write_text(
            HtmlFormatter(style="friendly", nobackground=True).get_style_defs(["pre"])
            + "\n@media (prefers-color-scheme: dark) {\n"
            + HtmlFormatter(style="monokai", nobackground=True).get_style_defs([":root:not([data-theme=light]) pre"])
            + "\n}\n"
            + HtmlFormatter(style="monokai", nobackground=True).get_style_defs([":root[data-theme=dark] pre"])
        )
        (static / "search-index.js").write_text(self.search_index())
        if self.args.logo:
            shutil.copyfile(self.args.logo, self.out / "harmonix-logo.svg")

        for m in self.manual:
            toc = "".join(
                f'<li class="h{lvl}"><a href="#{esc(hid)}">{esc(text)}</a></li>' for lvl, hid, text in m["headings"]
            )
            aside = f"<h2>On this page</h2><ul>{toc}</ul>" if toc else ""
            self.write(m["path"], self.layout(m["path"], m["title"], f'<article class="prose">{m["body"]}</article>', "manual", aside))

        self.write("options.html", OLD_OPTIONS_REDIRECT)
        for page in self.option_pages:
            self.write(page.path, self.render_option_page(page))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tree", required=True)
    ap.add_argument("--manual-dir", required=True)
    ap.add_argument("--manpage-urls", required=True)
    ap.add_argument("--static-dir", required=True)
    ap.add_argument("--logo")
    ap.add_argument("--title", default="harmonix")
    ap.add_argument("--repo-url", default="https://github.com/harmonix-community/harmonix")
    ap.add_argument("--out", required=True)
    Site(ap.parse_args()).build()


if __name__ == "__main__":
    main()
