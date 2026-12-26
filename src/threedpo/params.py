"""Find the editable parameters in a design's part.py without running it, and write values back.

A parameter is a module-level assignment whose value is a literal: a number, a bool, a string, a
tuple of numbers, or arithmetic on literals. An assignment computed from earlier names is a
derived value, which is shown read-only. A lower-case name is a modelling detail, hidden by default.

The trailing comment is the parameter's hint. A unit in it ("deg", "count", "%") and a range
("1.2..4") are picked out, and a `# --- parameters (mm) ---` header gives the unit for what follows.
"""

import ast
import io
import math
import operator
import re
import tokenize
from dataclasses import dataclass, field

UNIT_WORDS = {
    "mm": "mm", "millimetre": "mm", "millimeter": "mm", "millimetres": "mm", "millimeters": "mm",
    "deg": "deg", "degree": "deg", "degrees": "deg", "°": "deg",
    "%": "%", "percent": "%",
    "count": "count",
    "mm3": "mm3", "mm2": "mm2",
}
UNIT_RE = re.compile(r"(?<![A-Za-z])(mm3|mm2|mm|millimet(?:re|er)s?|deg(?:rees?)?|°|percent|%|count)(?![A-Za-z])", re.I)
RANGE_RE = re.compile(r"(?<![\w.])(-?\d+(?:\.\d+)?)\s*\.\.\s*(-?\d+(?:\.\d+)?)(?![\w.])")
SECTION_RE = re.compile(r"#\s*-{2,}\s*(.*?)\s*-{2,}")
COUNT_NAME = re.compile(r"(^|_)(COUNT|COUNTS|NUM|NUMBER|N|ROWS|COLUMNS|COLS|SEGMENTS|SIDES|TEETH|STEPS|ITEMS)(_|$)")
ANGLE_NAME = re.compile(r"(^|_)(ANGLE|DEG|DEGREES|TILT|DRAFT)(_|$)")
SKIP_NAMES = {"EXPECT", "FRONT", "part", "model"}

BINARY = {
    ast.Add: operator.add, ast.Sub: operator.sub, ast.Mult: operator.mul, ast.Div: operator.truediv,
    ast.FloorDiv: operator.floordiv, ast.Mod: operator.mod, ast.Pow: operator.pow,
}
FUNCTIONS = {name: getattr(math, name) for name in ("sqrt", "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "radians", "degrees", "hypot", "floor", "ceil")}
FUNCTIONS |= {"min": min, "max": max, "abs": abs, "round": round}
CONSTANTS = {"pi": math.pi, "tau": math.tau}


class ParameterError(Exception):
    """An override names something that is not an editable parameter, or gives it a value of the wrong shape."""

    kind = "request"


@dataclass
class Param:
    name: str
    value: object  # None for a derived value that is more than arithmetic
    type: str  # int, float, bool, str or vec
    line: int
    kind: str  # length, angle, count, number, flag, text or vec
    unit: str | None = None
    range: tuple[float, float] | None = None
    hint: str | None = None
    group: str | None = None  # the comment heading this run of parameters
    derived: bool = False
    internal: bool = False
    depends_on: list[str] = field(default_factory=list)
    span: tuple[int, int, int, int] | None = None  # where the literal sits, for writing a value back


def extract(source: str) -> list[Param]:
    tree = ast.parse(source)
    comments = _comments(source)
    lines = source.splitlines()
    sections = {
        n: SECTION_RE.match(text.strip()).group(1)
        for n, text in comments.items()
        if SECTION_RE.match(text.strip()) and lines[n - 1].lstrip().startswith("#")
    }
    known: dict[str, Param] = {}
    params: list[Param] = []
    group = None
    for node in tree.body:
        if isinstance(node, ast.AnnAssign) and node.value is not None:
            targets, value = [node.target], node.value
        elif isinstance(node, ast.Assign):
            targets, value = node.targets, node.value
        else:
            continue
        if len(targets) != 1 or not isinstance(targets[0], ast.Name):
            continue
        name = targets[0].id
        if name in SKIP_NAMES or name.startswith("_"):
            continue

        section = next((sections[n] for n in sorted(sections, reverse=True) if n < node.lineno), None)
        hint = _hint(comments, lines, sections, node)
        group = _group(lines, sections, node, group)
        unit = _unit(hint) or _unit(section)

        literal = _literal(value)
        if literal is not None:
            found, kind = literal
            typed_kind, unit = _kind(name, kind, unit)
            param = Param(name, found, kind, node.lineno, typed_kind, unit, hint=hint,
                          span=(value.lineno, value.col_offset, value.end_lineno, value.end_col_offset))
            if kind in ("int", "float"):
                param.range = _range(hint)
        else:
            depends_on = sorted({n.id for n in ast.walk(value) if isinstance(n, ast.Name) and n.id in known})
            if not depends_on:
                continue  # a call or expression on nothing known, such as Plane.XY: not a parameter
            found = _evaluate(value, {p.name: p.value for p in known.values()})
            kind = "vec" if isinstance(found, tuple) else "int" if isinstance(found, int) else "float"
            typed_kind, unit = _kind(name, kind, unit)
            param = Param(name, found, kind, node.lineno, typed_kind, unit, hint=hint, derived=True, depends_on=depends_on)
        param.group = group
        param.internal = not name.isupper()
        known[name] = param
        params.append(param)

    # A name assigned more than once has no single literal to edit.
    for param in params:
        if sum(other.name == param.name for other in params) > 1:
            param.derived = True
    return params


def as_json(params: list[Param]) -> list[dict]:
    """The parameters as the worker protocol lists them. A derived value that could not be worked out is left out."""
    return [
        {
            "name": p.name, "value": list(p.value) if isinstance(p.value, tuple) else p.value, "type": p.type,
            "kind": p.kind, "unit": p.unit, "range": list(p.range) if p.range else None, "hint": p.hint,
            "group": p.group, "line": p.line, "derived": p.derived, "internal": p.internal,
        }
        for p in params
        if p.value is not None
    ]


def expect_is_parametric(source: str) -> bool:
    """True when EXPECT is written over the parameters, so it stays right when one of them changes."""
    names = {p.name for p in extract(source)}
    for node in ast.parse(source).body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "EXPECT" for t in node.targets):
            return any(isinstance(n, ast.Name) and n.id in names for n in ast.walk(node.value))
    return False


def apply_overrides(source: str, overrides: dict[str, object]) -> str:
    """Return the source with each named parameter's literal replaced by the given value."""
    editable = {p.name: p for p in extract(source) if not p.derived}
    lines = source.splitlines(keepends=True)
    edits = []
    for name, value in overrides.items():
        if name not in editable:
            raise ParameterError(f"{name} is not an editable parameter.")
        edits.append((editable[name].span, _format(name, value, editable[name].type)))
    # Apply from the end of the file so earlier spans stay valid.
    for (first_line, first_col, last_line, last_col), text in sorted(edits, reverse=True):
        # A column counts the bytes of the line, not its characters, of which "ë" is one with two bytes.
        before = lines[first_line - 1].encode()[:first_col].decode()
        after = lines[last_line - 1].encode()[last_col:].decode()
        lines[first_line - 1 : last_line] = [before + text + after]
    return "".join(lines)


def _format(name: str, value, kind: str) -> str:
    number = isinstance(value, (int, float)) and not isinstance(value, bool)
    if kind == "vec" and isinstance(value, (list, tuple)) and value and all(isinstance(v, (int, float)) for v in value):
        return "(" + ", ".join(repr(v) for v in value) + ")"
    if kind == "int" and number:
        return repr(int(value)) if float(value).is_integer() else repr(value)
    if kind == "float" and number:
        return repr(float(value))
    if (kind == "bool" and isinstance(value, bool)) or (kind == "str" and isinstance(value, str)):
        return repr(value)
    raise ParameterError(f"{name} takes a {kind} value, not {value!r}.")


def _literal(node: ast.AST):
    """(value, type) if the node is a literal or arithmetic on literals, else None."""
    if isinstance(node, ast.Constant) and isinstance(node.value, (int, float, bool, str)):
        value = node.value
        return value, ("bool" if isinstance(value, bool) else type(value).__name__)
    if isinstance(node, (ast.Tuple, ast.List)) and node.elts:
        items = [_literal(item) for item in node.elts]
        if all(item and item[1] in ("int", "float") for item in items):
            return tuple(item[0] for item in items), "vec"
        return None
    if isinstance(node, (ast.BinOp, ast.UnaryOp)):
        value = _evaluate(node, None)
        if value is not None:
            return value, type(value).__name__
    return None


def _evaluate(node: ast.AST, values: dict | None):
    """Work out arithmetic without running anything. None if it is more than arithmetic.

    `values` holds the names that may be used. With None, only literals count.
    """
    try:
        value = _arithmetic(node, values)
    except (ArithmeticError, ValueError, TypeError, KeyError):
        return None
    if isinstance(value, tuple):
        return value if value and all(_is_number(v) for v in value) else None
    return value if _is_number(value) and math.isfinite(value) else None


def _arithmetic(node: ast.AST, values: dict | None):
    def go(child):
        return _arithmetic(child, values)

    if isinstance(node, ast.Constant) and _is_number(node.value):
        return node.value
    if isinstance(node, ast.UnaryOp) and isinstance(node.op, (ast.USub, ast.UAdd)):
        value = go(node.operand)
        return -value if isinstance(node.op, ast.USub) else +value
    if isinstance(node, ast.BinOp) and type(node.op) in BINARY:
        left, right = go(node.left), go(node.right)
        if isinstance(node.op, ast.Pow) and abs(right) > 64:
            raise ValueError("exponent too large to work out here")
        return BINARY[type(node.op)](left, right)
    if values is None:
        raise ValueError("not a literal")
    if isinstance(node, ast.Name):
        value = values[node.id] if node.id in values else CONSTANTS[node.id]
        if value is None:
            raise KeyError(node.id)
        return value
    if isinstance(node, ast.Attribute) and isinstance(node.value, ast.Name) and node.value.id == "math":
        return CONSTANTS[node.attr]
    if isinstance(node, (ast.Tuple, ast.List)):
        return tuple(go(item) for item in node.elts)
    if isinstance(node, ast.Call) and not node.keywords:
        function = node.func
        if isinstance(function, ast.Attribute) and isinstance(function.value, ast.Name) and function.value.id == "math":
            function = function.attr
        elif isinstance(function, ast.Name):
            function = function.id
        return FUNCTIONS[function](*(go(argument) for argument in node.args))
    raise ValueError("not arithmetic")


def _is_number(value) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool)


def _kind(name: str, kind: str, unit: str | None) -> tuple[str, str | None]:
    """(kind, unit) from the comment's unit first, then from the name."""
    if kind == "bool":
        return "flag", None
    if kind == "str":
        return "text", None
    if kind == "vec":
        return "vec", unit
    if unit == "count" and kind != "int":
        unit = None  # "count" in a comment on a length is a word, not a unit
    upper = name.upper()
    if unit == "count" or (kind == "int" and unit != "deg" and COUNT_NAME.search(upper)):
        return "count", "count"
    if unit == "deg" or ANGLE_NAME.search(upper):
        return "angle", "deg"
    if unit == "%":
        return "number", "%"
    if unit in ("mm", None):
        return "length", unit
    return "number", unit


def _comments(source: str) -> dict[int, str]:
    return {
        token.start[0]: token.string
        for token in tokenize.generate_tokens(io.StringIO(source).readline)
        if token.type == tokenize.COMMENT
    }


def _comment_text(line: str) -> str:
    return line.strip().lstrip("#").strip()


def _is_comment_line(lines: list[str], number: int, sections: dict) -> bool:
    return 1 <= number <= len(lines) and lines[number - 1].lstrip().startswith("#") and number not in sections


def _hint(comments: dict, lines: list[str], sections: dict, node: ast.AST) -> str | None:
    """The trailing comment, joined with comment-only lines that carry it on up to a blank line."""
    comment = comments.get(node.end_lineno)
    if not comment:
        return None
    hint = _comment_text(comment)
    number = node.end_lineno + 1
    more = []
    while _is_comment_line(lines, number, sections):
        more.append(_comment_text(lines[number - 1]))
        number += 1
    if more and (number > len(lines) or not lines[number - 1].strip()):
        hint = " ".join([hint, *more])
    return hint or None


def _group(lines: list[str], sections: dict, node: ast.AST, current: str | None) -> str | None:
    """Comment lines directly above a parameter, after a blank line, label the run that starts there."""
    number = node.lineno - 1
    above = []
    while _is_comment_line(lines, number, sections):
        above.insert(0, _comment_text(lines[number - 1]))
        number -= 1
    if above and (number < 1 or not lines[number - 1].strip()):
        return " ".join(above)
    if above or node.lineno == 1 or not lines[node.lineno - 2].strip() or (node.lineno - 1) in sections:
        return None  # a blank line, a section header or a hint's continuation ends the run
    return current  # the line above is code from the same run


def _unit(text: str | None) -> str | None:
    match = UNIT_RE.search(text) if text else None
    return UNIT_WORDS[match.group(1).lower()] if match else None


def _range(hint: str | None) -> tuple[float, float] | None:
    match = RANGE_RE.search(hint) if hint else None
    if not match:
        return None
    low, high = float(match.group(1)), float(match.group(2))
    return (low, high) if low <= high else None
