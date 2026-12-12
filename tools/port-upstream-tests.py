#!/usr/bin/env python3
"""Port upstream engine unit tests into an adapter's integration test crate.

gridcraft and deckcraft test their engines through a `Session` (command id + JSON params).
The grid-dyn and deck-dyn adapters expose the same commands, so most upstream scenarios run
unchanged against our code once `Session` is a thin wrapper over the adapter document.  This
tool copies the applicable test functions out of the upstream checkout into generated modules
and drops what cannot run against the adapter, recording why.

    port-upstream-tests.py CONFIG.json UPSTREAM_ROOT

CONFIG.json (next to the generated modules):
  rev        upstream revision, written into every generated header
  crate      cargo manifest directory of the adapter, relative to CONFIG.json's repository root
  engine_crate  the engine crate's name; upstream `crate::` paths are rewritten to it
  main_file  file name of the generated module list in out_dir (`main.rs`, or `mod.rs`)
  out_dir    directory the generated modules are written to
  prelude    Rust lines every generated module starts with
  provided   top-level upstream names the shared harness supplies (never copied)
  deny       [[regex, reason], ...] source patterns that cannot run against the adapter
  main_header  doc comment lines of the generated test target's main.rs
  modules    [{src, module, inner, exclude: {test: reason}}] upstream files to port; `inner` names
             a `mod` inside the file whose items are the tests

Passes: split the upstream file into top-level items; drop tests matching `deny` or listed in
`exclude`; compile, and drop each test the compiler rejects (reason: the first error); write
`ports.report.json` next to CONFIG.json with a status and reason for every upstream test.
"""

import json
import re
import subprocess
import sys
from pathlib import Path

ITEM_NAME = re.compile(r"\b(?:fn|struct|enum|const|static|type|trait|macro_rules!)\s+(\w+)")


def split_items(src):
    """Top-level items of Rust source as (first_line, last_line, text), 1-based."""
    items, i, n = [], 0, len(src)
    depth, start, line, item_line = 0, None, 1, 1
    while i < n:
        c = src[i]
        if start is None and not c.isspace():
            line_start = src.rfind("\n", 0, i) + 1
            start, item_line = (line_start if not src[line_start:i].strip() else i), line
        if c == "\n":
            line += 1
            i += 1
        elif src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
        elif src.startswith("/*", i):
            level, i = 1, i + 2
            while i < n and level:
                if src.startswith("/*", i):
                    level, i = level + 1, i + 2
                elif src.startswith("*/", i):
                    level, i = level - 1, i + 2
                else:
                    line += src[i] == "\n"
                    i += 1
        elif c == "r" and re.match(r'r#*"', src[i:i + 8]):
            hashes = len(re.match(r"r(#*)", src[i:]).group(1))
            end = src.find('"' + "#" * hashes, i + 2 + hashes)
            end = n if end < 0 else end + 1 + hashes
            line += src.count("\n", i, end)
            i = end
        elif c == '"':
            i += 1
            while i < n and src[i] != '"':
                if src[i] == "\\":
                    i += 1
                line += src[i] == "\n"
                i += 1
            i += 1
        elif c == "'":
            m = re.match(r"'(?:\\.[^']*|[^\\'])'", src[i:i + 12])
            i += m.end() if m else 1
        else:
            if c in "{[(":
                depth += 1
            elif c in "}])":
                depth -= 1
            i += 1
            if depth == 0 and c in "};" and start is not None:
                if c == "}" and re.match(r"(?:pub(?:\([a-z]+\))?\s+)?(?:const|static|type)\b", strip_leading(src[start:i])):
                    continue
                items.append((item_line, line, src[start:i]))
                start = None
    return items


def strip_leading(text):
    """The item text without attributes and comments before it."""
    lines = text.split("\n")
    k = 0
    while k < len(lines) and (not lines[k].strip() or lines[k].lstrip().startswith(("#[", "//", "/*", "*"))):
        k += 1
    return "\n".join(lines[k:])


def item_name(text):
    m = ITEM_NAME.search(strip_leading(text))
    return m.group(1) if m else None


def is_test(text):
    return re.search(r"^\s*#\[test\]", text, re.M) is not None


def referenced(name, text):
    return re.search(r"\b%s\b" % re.escape(name), text) is not None


class Port:
    def __init__(self, cfg, root, mod, repo):
        self.cfg, self.root, self.mod, self.repo = cfg, Path(root), mod, repo
        text = (self.root / mod["src"]).read_text()
        text = text.replace("crate::", cfg["engine_crate"] + "::")
        self.items = split_items(text)
        inner = mod.get("inner")
        if inner:
            self.items = self.inner_items(inner)
        self.status = {}

    def inner_items(self, inner):
        """The items inside the file's `mod INNER { ... }`, with their lines in the whole file."""
        for first, last, text in self.items:
            m = re.search(r"^\s*mod\s+%s\s*\{" % re.escape(inner), text, re.M)
            if m:
                start = text.index("{", m.start()) + 1
                body = text[start:text.rindex("}")]
                offset = first + text.count("\n", 0, start) - 1
                return [(a + offset, b + offset, x) for a, b, x in split_items(body)]
        sys.exit("%s has no mod %s" % (self.mod["src"], inner))

    def classify(self):
        deny = [(re.compile(p), why) for p, why in self.cfg["deny"]]
        provided = set(self.cfg["provided"])
        self.helpers, self.tests = {}, {}
        for first, last, text in self.items:
            name = item_name(text)
            body = strip_leading(text)
            if body.startswith(("use ", "mod ", "pub use ", "pub(crate) use ")):
                continue
            if is_test(text):
                self.tests[name] = (first, text)
            elif name and name not in provided and not re.match(r"impl\b", body):
                self.helpers[name] = text
        for name, (first, text) in self.tests.items():
            self.status[name] = {"line": first, "status": "ported", "reason": ""}
            why = self.mod.get("exclude", {}).get(name)
            if why is None:
                for pat, reason in deny:
                    if pat.search(text):
                        why = reason
                        break
            if why is not None:
                self.status[name].update(status="not applicable", reason=why)

    def drop(self, name, reason):
        self.status[name].update(status="not applicable", reason=reason)

    def kept_tests(self):
        return [n for n, st in self.status.items() if st["status"] == "ported"]

    def helper_closure(self, test_names):
        needed, todo = set(), [self.tests[n][1] for n in test_names]
        while todo:
            text = todo.pop()
            for h, htext in self.helpers.items():
                if h not in needed and referenced(h, text):
                    needed.add(h)
                    todo.append(htext)
        return needed

    def render(self):
        tests = self.kept_tests()
        needed = self.helper_closure(tests)
        header = [
            "//! Ported from %s at rev %s (%s)." % (self.mod["src"], self.cfg["rev"][:8], self.cfg["license"]),
            "//! Generated by tools/port-upstream-tests.py from %s; edit the config, not this file." % self.cfg["config_name"],
            "#![allow(unused_imports, unused_variables, unused_mut, dead_code, clippy::all)]",
            "",
        ] + self.cfg["prelude"] + [""]
        body, self.positions = [], {}
        out_line = len(header)
        for first, last, text in self.items:
            name = item_name(text)
            keep = (name in tests and is_test(text)) or (name in needed and not is_test(text) and name in self.helpers)
            if not keep:
                continue
            chunk = text.strip("\n")
            n_lines = chunk.count("\n") + 1
            self.positions[name] = (out_line, out_line + n_lines - 1)
            body.append(chunk)
            out_line += n_lines + 1
        return "\n".join(header) + "\n\n".join(body) + "\n"

    def path(self):
        return self.repo / self.cfg["out_dir"] / (self.mod["module"] + ".rs")


def compile_errors(cfg, repo):
    cmd = ["cargo", "check", "--release", "--tests", "--message-format=json",
           "--manifest-path", str(repo / cfg["crate"] / "Cargo.toml")]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    errors = []
    for raw in proc.stdout.splitlines():
        try:
            msg = json.loads(raw)
        except ValueError:
            continue
        if msg.get("reason") != "compiler-message":
            continue
        m = msg["message"]
        if m["level"] != "error":
            continue
        spans = [s for s in m["spans"] if s["is_primary"]]
        errors.append((m["message"], [(s["file_name"], s["line_start"]) for s in spans], m["rendered"]))
    return proc.returncode, errors, proc.stderr


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    config_path = Path(args[0]).resolve()
    root = Path(args[1]).expanduser()
    cfg = json.loads(config_path.read_text())
    cfg["config_name"] = config_path.name
    repo = config_path.parent
    while not (repo / "Makefile").exists():
        repo = repo.parent
    ports = [Port(cfg, root, m, repo) for m in cfg["modules"]]
    for p in ports:
        p.classify()
    (repo / cfg["out_dir"] / cfg["main_file"]).write_text(
        "\n".join(cfg["main_header"]) + "\n\nmod common;\n\n"
        + "".join("mod %s;\n" % m["module"] for m in sorted(cfg["modules"], key=lambda m: m["module"])))
    for attempt in range(40):
        for p in ports:
            p.path().parent.mkdir(parents=True, exist_ok=True)
            p.path().write_text(p.render())
        code, errors, stderr = compile_errors(cfg, repo)
        if code == 0:
            break
        progressed = False
        for message, spans, rendered in errors:
            for file_name, line in spans:
                for p in ports:
                    if not file_name.endswith("/" + p.mod["module"] + ".rs"):
                        continue
                    hit = [n for n, (a, b) in p.positions.items() if a <= line <= b]
                    for n in hit:
                        owners = [t for t in p.kept_tests() if t == n]
                        if owners:
                            p.drop(n, "does not compile against the adapter: " + message)
                            progressed = True
                        else:
                            for t in p.kept_tests():
                                if n in p.helper_closure([t]):
                                    p.drop(t, "needs helper `%s`, which does not compile: %s" % (n, message))
                                    progressed = True
        if not progressed:
            sys.stderr.write(stderr[-4000:] + "\n")
            for message, spans, rendered in errors[:5]:
                sys.stderr.write(rendered + "\n")
            sys.exit("compile failed with errors outside any ported item")
    else:
        sys.exit("did not converge")
    report = {}
    for p in ports:
        report[p.mod["module"]] = {"src": p.mod["src"], "tests": p.status}
    (config_path.parent / "ports.report.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    total = sum(len(r["tests"]) for r in report.values())
    ported = sum(1 for r in report.values() for t in r["tests"].values() if t["status"] == "ported")
    print("ported %d of %d upstream tests in %d files" % (ported, total, len(report)))


if __name__ == "__main__":
    main()
