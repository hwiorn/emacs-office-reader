#!/usr/bin/env python3
"""Extract formula conformance cases from gridcraft's function tests.

gridcraft checks each spreadsheet function with calls such as

    close(ev("ROUND", vec![n(2.675), n(2.0)]), 2.68);
    is_err(ev("PMT", vec![n(0.1), n(0.0), n(1000.0)]), CellError::Num);
    is_text(ev("LEFT", vec![t("Hello"), n(3.0)]), "Hel");

which is a formula and the value it must show.  This tool turns every such assertion whose
arguments are literals (numbers, text, booleans, errors, array constants of those) into

    {"formula": "=ROUND(2.675,2)", "expect": 2.68, "tol": 1e-9, "source": "...:LINE", "test": "rounding"}

so the adapter's formula path (typed formula, displayed value) can run the same table.  Volatile or
workbook-dependent functions (TODAY, RAND, CELL, ...) are skipped: the upstream tests run them
against a fixed clock and context.  Calls with references, blank arguments, helper closures or computed arguments are skipped and counted
per upstream test, so the inventory can say how much of each test the table covers.

    extract-formula-cases.py GRIDCRAFT_ROOT OUT.json
"""

import importlib.util
import json
import math
import re
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("port", Path(__file__).with_name("port-upstream-tests.py"))
port = importlib.util.module_from_spec(spec)
spec.loader.exec_module(port)

FILES = [
    "crates/functions/src/math/tests.rs",
    "crates/functions/src/stat/tests.rs",
    "crates/functions/src/financial/tests.rs",
    "crates/functions/src/text.rs",
    "crates/functions/src/date.rs",
    "crates/functions/src/lookup.rs",
    "crates/functions/src/info.rs",
    "crates/functions/src/dynamic.rs",
    "crates/functions/src/engineering.rs",
    "crates/functions/src/database.rs",
    "crates/functions/src/lift.rs",
    "crates/functions/src/ets.rs",
]
ERRORS = {"Null": "#NULL!", "Div0": "#DIV/0!", "Value": "#VALUE!", "Ref": "#REF!", "Name": "#NAME?", "Num": "#NUM!", "NA": "#N/A", "Calc": "#CALC!", "Spill": "#SPILL!"}
VOLATILE = {"TODAY", "NOW", "RAND", "RANDBETWEEN", "RANDARRAY", "INFO", "CELL", "SHEET", "SHEETS"}
ASSERTS = ("close_tol", "close", "is_err", "is_text", "assert_eq!")


class Skip(Exception):
    pass


def split_top(text):
    """Split `text` at commas outside brackets and strings."""
    parts, depth, cur, i = [], 0, [], 0
    while i < len(text):
        c = text[i]
        if c == '"':
            j = i + 1
            while text[j] != '"':
                j += 2 if text[j] == "\\" else 1
            cur.append(text[i:j + 1])
            i = j + 1
            continue
        if c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
        if c == "," and depth == 0:
            parts.append("".join(cur).strip())
            cur = []
        else:
            cur.append(c)
        i += 1
    last = "".join(cur).strip()
    if last:
        parts.append(last)
    return parts


def balanced(text, start):
    """Index just past the parenthesis group opening at text[start]."""
    depth, i = 0, start
    while i < len(text):
        c = text[i]
        if c == '"':
            i += 1
            while text[i] != '"':
                i += 2 if text[i] == "\\" else 1
        elif c == "'" and re.match(r"'(?:\\.[^']*|[^\\'])'", text[i:i + 12]):
            i += len(re.match(r"'(?:\\.[^']*|[^\\'])'", text[i:i + 12]).group(0)) - 1
        elif c in "([{":
            depth += 1
        elif c in ")]}":
            depth -= 1
            if depth == 0:
                return i + 1
        i += 1
    raise Skip("unbalanced")


def num_lit(s):
    s = s.strip().replace("_", "")
    m = re.fullmatch(r"(-?)(\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)(?:_?f64)?", s)
    if m:
        return float(s.replace("f64", ""))
    if s in ("f64::NAN",):
        raise Skip("nan")
    raise Skip("number " + s)


def fmt_num(x):
    if not math.isfinite(x):
        raise Skip("non-finite")
    if x == int(x) and abs(x) < 1e15:
        return str(int(x))
    return repr(x)


def str_lit(s):
    s = s.strip()
    if not (s.startswith('"') and s.endswith('"')):
        raise Skip("string " + s[:20])
    body = s[1:-1]
    if "\\u" in body or "\\x" in body:
        body = re.sub(r"\\u\{([0-9a-fA-F]+)\}", lambda m: chr(int(m.group(1), 16)), body)
    body = body.replace('\\"', '"').replace("\\\\", "\\").replace("\\n", "\n").replace("\\t", "\t")
    if "\\" in body:
        raise Skip("escape")
    return body


def formula_text(s):
    return '"' + s.replace('"', '""') + '"'


def value_elem(s):
    """An element of an array literal: nv(1.0), tv("x"), Value::Bool(true), Value::Error(..)."""
    s = s.strip()
    m = re.fullmatch(r"nv\((.*)\)", s)
    if m:
        return fmt_num(num_lit(m.group(1)))
    m = re.fullmatch(r"tv\((.*)\)", s)
    if m:
        return formula_text(str_lit(m.group(1)))
    m = re.fullmatch(r"Value::Number\((.*)\)", s)
    if m:
        return fmt_num(num_lit(m.group(1)))
    m = re.fullmatch(r"Value::Bool\((true|false)\)", s)
    if m:
        return m.group(1).upper()
    m = re.fullmatch(r"Value::Error\((?:CellError::)?(\w+)\)", s)
    if m and m.group(1) in ERRORS:
        return ERRORS[m.group(1)]
    raise Skip("array element " + s[:30])


def array_literal(s):
    s = s.strip()
    m = re.fullmatch(r"(row|col)\(&\[(.*)\]\)", s, re.S)
    if m:
        nums = [fmt_num(num_lit(x)) for x in split_top(m.group(2))]
        return "{" + (",".join(nums) if m.group(1) == "row" else ";".join(nums)) + "}"
    m = re.fullmatch(r"arr\(vec!\[(.*)\]\)", s, re.S)
    if m:
        rows = []
        for r in split_top(m.group(1)):
            mm = re.fullmatch(r"vec!\[(.*)\]", r, re.S)
            if not mm:
                raise Skip("array row")
            rows.append(",".join(value_elem(e) for e in split_top(mm.group(1))))
        return "{" + ";".join(rows) + "}"
    raise Skip("array " + s[:30])


def arg_text(s):
    s = s.strip()
    m = re.fullmatch(r"n\((.*)\)", s, re.S)
    if m:
        return fmt_num(num_lit(m.group(1)))
    m = re.fullmatch(r"t\((.*)\)", s, re.S)
    if m:
        return formula_text(str_lit(m.group(1)))
    m = re.fullmatch(r"b\((true|false)\)", s)
    if m:
        return m.group(1).upper()
    m = re.fullmatch(r"e\((?:CellError::)?(\w+)\)", s)
    if m and m.group(1) in ERRORS:
        return ERRORS[m.group(1)]
    m = re.fullmatch(r"(?:av|rf)\((.*)\)", s, re.S)
    if m:
        lit = array_literal(m.group(1))
        if s.startswith("rf(") and re.search(r'"|TRUE|FALSE|#', lit):
            raise Skip("reference with text")
        return lit
    raise Skip("argument " + s[:30])


def call_text(call):
    call = call.strip()
    m = re.fullmatch(r'ev([12]?)\("([A-Z0-9._]+)",\s*(.*)\)', call, re.S)
    if not m:
        raise Skip("not ev")
    kind, name, rest = m.groups()
    if kind:
        args = [fmt_num(num_lit(a)) for a in split_top(rest)]
    else:
        mm = re.fullmatch(r"vec!\[(.*)\]", rest.strip(), re.S)
        if not mm:
            raise Skip("args")
        args = [arg_text(a) for a in split_top(mm.group(1))]
    return "=" + name + "(" + ",".join(args) + ")"


def expectation(kind, rest):
    if kind in ("close", "close_tol"):
        exp = num_lit(rest[0])
        tol = num_lit(rest[1]) if kind == "close_tol" else 1e-9
        return {"expect": exp, "tol": tol}
    if kind == "is_err":
        m = re.fullmatch(r"(?:CellError::)?(\w+)", rest[0])
        if not m or m.group(1) not in ERRORS:
            raise Skip("error kind")
        return {"expect": ERRORS[m.group(1)], "error": True}
    if kind == "is_text":
        return {"expect": str_lit(rest[0])}
    m = re.fullmatch(r"Value::(?:from|text)\((.*)\)", rest[0], re.S)
    if m:
        return {"expect": str_lit(m.group(1))}
    m = re.fullmatch(r"Value::Number\((.*)\)", rest[0])
    if m:
        return {"expect": num_lit(m.group(1)), "tol": 1e-12}
    m = re.fullmatch(r"Value::Bool\((true|false)\)", rest[0])
    if m:
        return {"expect": m.group(1) == "true", "bool": True}
    m = re.fullmatch(r"Value::Error\((?:CellError::)?(\w+)\)", rest[0])
    if m and m.group(1) in ERRORS:
        return {"expect": ERRORS[m.group(1)], "error": True}
    raise Skip("expectation")


def main():
    root = Path(sys.argv[1]).expanduser()
    cases, per_test = [], {}
    for rel in FILES:
        src = (root / rel).read_text()
        items = port.split_items(src)
        line_starts = [0]
        for m in re.finditer("\n", src):
            line_starts.append(m.end())
        tests = []
        for first, last, text in items:
            tests.extend(inner_tests(first, text))
        for kind in ASSERTS:
            for m in re.finditer(r"(?<![\w.])" + re.escape(kind) + r"\(", src):
                start = m.end() - 1
                line = src.count("\n", 0, m.start()) + 1
                owner = next((n for n, a, b in tests if a <= line <= b), None)
                if owner is None:
                    continue
                key = (rel, owner)
                stats = per_test.setdefault(key, {"asserts": 0, "extracted": 0})
                try:
                    end = balanced(src, start)
                except Skip:
                    continue
                inner = split_top(src[start + 1:end - 1])
                if kind == "assert_eq!":
                    pass
                if not inner or not re.match(r"ev[12]?\(", inner[0]):
                    continue
                stats["asserts"] += 1
                try:
                    case = {"formula": call_text(inner[0])}
                    case.update(expectation(kind, inner[1:]))
                except (Skip, ValueError, IndexError):
                    continue
                if len(case["formula"]) > 400:
                    continue
                if VOLATILE & set(re.findall(r"([A-Z][A-Z0-9.]*)\(", case["formula"])):
                    stats["volatile"] = stats.get("volatile", 0) + 1
                    continue
                case.update(source="%s:%d" % (rel, line), test=owner)
                stats["extracted"] += 1
                cases.append(case)
    seen, unique = set(), []
    for c in cases:
        key = (c["formula"], json.dumps(c["expect"]))
        if key not in seen:
            seen.add(key)
            unique.append(c)
    unique.sort(key=lambda c: (c["source"].split(":")[0], int(c["source"].split(":")[1])))
    out = {"cases": unique, "tests": [{"file": f, "test": t, **s} for (f, t), s in sorted(per_test.items())]}
    Path(sys.argv[2]).write_text(json.dumps(out, ensure_ascii=False, indent=0) + "\n")
    print("%d cases (%d before de-duplication) from %d tests" % (len(unique), len(cases), sum(1 for s in per_test.values() if s["extracted"])))


def inner_tests(first, text):
    """(name, first_line, last_line) of each `#[test]` fn in an item, descending into mods."""
    lines = text.split("\n")
    out = []
    body = port.strip_leading(text)
    if re.match(r"(?:pub\s+)?mod\s+\w+\s*\{", body):
        start = text.index("{") + 1
        inner = text[start:text.rindex("}")]
        offset = first + text.count("\n", 0, start)
        for a, b, t in port.split_items(inner):
            out.extend(inner_tests(a + offset - 1, t))
        return out
    if port.is_test(text):
        out.append((port.item_name(text), first, first + len(lines) - 1))
    return out


if __name__ == "__main__":
    main()
