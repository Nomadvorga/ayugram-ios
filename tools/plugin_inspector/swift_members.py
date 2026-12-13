"""Class members of the Swift host, read from its adapter literals without compiling Swift.

The result has the shape of the ``members`` entry of ``runtime.capabilities``. Read the
adapter arguments and the native host's restricted set expressions for each registered
receiver. Leave a class with an unresolved inventory out of the table so the SDK treats
its members as unknown.
"""
from __future__ import annotations

import re
from collections.abc import Iterable
from typing import Any

_TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|""".*?"""|"(?:[^"\\\n]|\\.)*"|[A-Za-z_][A-Za-z0-9_]*|\$[0-9]+|\S', re.S)
_MEMBER = re.compile(r"[A-Za-z][A-Za-z0-9_]*\Z")
_OPEN = {"(": ")", "[": "]", "{": "}"}
_ADAPTER = "AyuBridgeClassAdapter"
_ARGUMENTS = ("constants", "constructor", "staticMethods", "staticFields", "methods", "readableFields", "writableFields",
              "results")
_Bindings = dict[str, tuple[int, int]]
MAX_DEPTH = 6


class _Source:
    """Tokens of one Swift file with matched brackets."""

    def __init__(self, text: str):
        self.tokens = [item for item in _TOKEN.findall(text) if not item.startswith(("//", "/*"))]
        self.match: dict[int, int] = {}
        self.parent: list[int] = []
        self.owners: dict[int, str] = {}
        stack: list[int] = []
        for index, token in enumerate(self.tokens):
            self.parent.append(stack[-1] if stack else -1)
            if token in _OPEN:
                stack.append(index)
            elif token in _OPEN.values():
                if not stack or _OPEN[self.tokens[stack[-1]]] != token:
                    raise ValueError("unbalanced Swift source")
                self.match[stack.pop()] = index
        if stack:
            raise ValueError("unbalanced Swift source")

    def owner(self, position: int) -> str:
        """The enclosing top-level Swift type or extension."""
        block = self.parent[position]
        while block >= 0 and block not in self.owners:
            block = self.parent[block]
        return self.owners.get(block, "")

    def expression(self, start: int, end: int) -> str:
        """Compact spelling of a token range, independent of comments and line breaks."""
        return "".join(self.tokens[start:end])

    def string(self, index: int) -> str | None:
        token = self.tokens[index]
        return token[1:-1] if token.startswith('"') and "\\" not in token else None

    def split(self, start: int, end: int, separator: str = ",") -> list[tuple[int, int]]:
        """Top-level ranges of ``tokens[start:end]`` split at a separator."""
        parts, begin, index = [], start, start
        while index < end:
            token = self.tokens[index]
            if token in _OPEN:
                index = self.match[index]
            elif token == separator:
                parts.append((begin, index))
                begin = index + 1
            index += 1
        if begin < end:
            parts.append((begin, end))
        return parts

    def definition(self, name: str, before: int, static: bool = False) -> tuple[int, int, bool] | None:
        """The initializer range of the nearest enclosing ``let``/``var`` of a name, and whether it is ``let``.

        ``static`` looks at ``static let`` declarations only, as ``Self.name`` does.
        """
        block = self.parent[before]
        while not static:
            index = before - 1
            while index > block:
                if self.tokens[index] in _OPEN.values():
                    # Skip a closed block: its declarations are not in scope.
                    index = self.parent[index]
                elif self.tokens[index] == name and self.tokens[index - 1] in ("let", "var"):
                    start = index + 1
                    while start < len(self.tokens) and self.tokens[start] != "=":
                        if self.tokens[start] in _OPEN:
                            start = self.match[start]
                        elif self.tokens[start] in ("let", "var", "func", "}", "return"):
                            return None
                        start += 1
                    return self._initializer(start + 1, self.tokens[index - 1] == "let")
                index -= 1
            if block < 0:
                break
            before, block = block, self.parent[block]
        # A ``static let`` may be declared after its use.
        for index, token in enumerate(self.tokens):
            if token == name and self.tokens[index - 1] == "let" and self.tokens[index - 2] == "static":
                start = index + 1
                while start < len(self.tokens) and self.tokens[start] != "=":
                    start = self.match[start] + 1 if self.tokens[start] in _OPEN else start + 1
                return self._initializer(start + 1, True)
        return None

    def _initializer(self, start: int, constant: bool) -> tuple[int, int, bool] | None:
        if start >= len(self.tokens):
            return None
        if self.tokens[start] in _OPEN:
            end = self.match[start] + 1
        elif start + 2 < len(self.tokens) and self.tokens[start + 1] == ".":
            end = start + 3
        elif start + 1 < len(self.tokens) and self.tokens[start + 1] == "(":
            end = self.match[start + 1] + 1
        else:
            end = start + 1
        return start, end, constant


class _Unresolved(Exception):
    """A Swift expression outside the inventory reader's grammar."""


class _Declarations:
    """Index type-qualified Swift constants and functions, including ones in other files."""

    def __init__(self, sources: Iterable[_Source]):
        self.values: dict[str, tuple[_Source, int, int]] = {}
        self.functions: dict[str, tuple[_Source, int, int]] = {}
        for source in sources:
            tokens = source.tokens
            for index, token in enumerate(tokens):
                if source.parent[index] == -1 and token in ("class", "struct", "enum", "extension"):
                    brace = index + 2
                    while brace < len(tokens) and tokens[brace] != "{":
                        brace += 1
                    if brace < len(tokens):
                        source.owners[brace] = tokens[index + 1]
                owner = source.owners.get(source.parent[index])
                if not owner or index + 2 >= len(tokens):
                    continue
                key = owner + "." + tokens[index + 1]
                if token == "let" and tokens[index - 1] == "static":
                    start = index + 2
                    while start < len(tokens) and tokens[start] not in ("=", "{", "}", "let", "var", "func"):
                        start = source.match.get(start, start) + 1
                    if start < len(tokens) and tokens[start] == "=":
                        value = source._initializer(start + 1, True)
                        if value and (value[1] == len(tokens) or tokens[value[1]] not in (".", "+", "?", "as", "(", "[")):
                            self.values[key] = (source, value[0], value[1])
                elif token == "func" and tokens[index + 2] == "(":
                    brace = source.match[index + 2] + 1
                    while brace < len(tokens) and tokens[brace] not in ("{", "}", "func"):
                        brace += 1
                    if brace < len(tokens) and tokens[brace] == "{":
                        prefix = "" if tokens[index - 1] == "static" else "instance:"
                        self.functions[prefix + key] = (source, brace + 1, source.match[brace])

    @staticmethod
    def qualify(owner: str, name: str) -> str:
        if name.startswith(("self.", "Self.")):
            name = name[5:]
        return name if "." in name else owner + "." + name

    def string(self, owner: str, expression: str) -> str:
        for _ in range(MAX_DEPTH):
            if re.fullmatch(r'"[A-Za-z0-9_.$\[]+"', expression):
                return expression[1:-1]
            key = self.qualify(owner, expression)
            if key not in self.values:
                break
            source, first, last = self.values[key]
            expression = source.expression(first, last)
            owner = key.split(".")[0]
        raise _Unresolved

    def literal(self, key: str) -> tuple[_Source, int, int]:
        value = self.values.get(key)
        if value is None or value[0].tokens[value[1]] != "[":
            raise _Unresolved
        return value

    def members(self, key: str, keys: bool = False) -> set[str]:
        source, first, last = self.literal(key)
        names = _names(source, first, last, keys, first)
        if names is None:
            raise _Unresolved
        return names

    def strings(self, key: str) -> set[str]:
        source, first, last = self.literal(key)
        owner = key.split(".")[0]
        return {self.string(owner, source.expression(i, j)) for i, j in source.split(first + 1, last - 1)}


def _names(source: _Source, start: int, end: int, keys: bool, position: int, depth: int = 0,
           bindings: _Bindings | None = None) -> set[str] | None:
    """String keys (or elements) of a literal expression, following ``let`` names; None when not certain."""
    tokens = source.tokens
    if depth > MAX_DEPTH or start >= end:
        return None
    if tokens[start] in ("Set", "Array") and end - start >= 3 and tokens[start + 1] == "(" and source.match[start + 1] == end - 1:
        return _names(source, start + 2, end - 1, keys, position, depth + 1, bindings)
    static = tokens[start] in ("Self", "self") and end - start == 3 and tokens[start + 1] == "."
    if static:
        start += 2
    if tokens[start] == "Dictionary" and end - start > 6 and tokens[start + 1] == "(" and source.match[start + 1] == end - 1:
        # ``Dictionary(uniqueKeysWithValues: table.map { key, ... in (key, ...) })``: the keys of ``table``.
        first = start + 2
        if (tokens[first] == "uniqueKeysWithValues" and tokens[first + 3:first + 6] == [".", "map", "{"]
                and tokens[first + 7] in (",", "in") and tokens[first + 6] != "_"):
            body = tokens[first + 6:source.match[first + 5]]
            pair = body.index("in") + 1 if "in" in body else len(body)
            if body[pair:pair + 3] == ["(", body[0], ","]:
                for keys_first in (True, False):
                    found_names = _names(source, first + 2, first + 3, keys_first, position, depth + 1, bindings)
                    if found_names is not None:
                        return found_names
        return None
    if end - start == 1 and re.match(r"[A-Za-z_]\w*\Z", tokens[start]):
        if not static and bindings and tokens[start] in bindings:
            first, last = bindings[tokens[start]]
            return _names(source, first, last, keys, first, depth + 1)
        found = source.definition(tokens[start], position, static)
        if found is None:
            return _computed_names(source, tokens[start], depth)
        first, last, constant = found
        if not constant or last < len(tokens) and tokens[last] in (".", "+", "?", "as", "(", "["):
            return None
        return _names(source, first, last, keys, first, depth + 1, bindings)
    if tokens[start] != "[" or source.match[start] != end - 1:
        return None
    if end - start == 3 and tokens[start + 1] == ":" or end - start == 2:
        return set()
    result = set()
    for first, last in source.split(start + 1, end - 1):
        name = source.string(first)
        if name is None or not _MEMBER.match(name):
            return None
        if keys != (last - first > 1 and tokens[first + 1] == ":") or not keys and last - first != 1:
            return None
        result.add(name)
    return result


def _computed_names(source: _Source, name: str, depth: int) -> set[str] | None:
    """Keys of ``static var name: [...] { var keys = [:]; for (_, key) in list.enumerated() { keys[key] = ... }; return keys }``."""
    tokens = source.tokens
    for index, token in enumerate(tokens):
        if token != name or tokens[index - 1] != "var" or tokens[index - 2] != "static":
            continue
        brace = index + 1
        while brace < len(tokens) and tokens[brace] not in ("{", "="):
            brace = source.match[brace] + 1 if tokens[brace] in _OPEN else brace + 1
        if brace >= len(tokens) or tokens[brace] != "{":
            return None
        body = tokens[brace + 1:source.match[brace]]
        if body.count("for") != 1 or body[0] != "var" or body[-2] != "return" or body[-1] != body[1] or body.count(body[1]) != 3:
            return None
        loop = body.index("for")
        try:
            source_at = body.index("in", loop) + 1
            block = body.index("{", source_at)
        except ValueError:
            return None
        variables = [item for item in body[loop + 1:source_at - 1] if item not in ("(", ")", ",", "_")]
        iterated = body[source_at:block]
        if iterated[1:] not in ([], [".", "enumerated", "(", ")"]) or body[block + 1:block + 5] != [body[1], "[", variables[-1], "]"]:
            return None
        position = brace + 1 + source_at
        return _names(source, position, position + 1, False, position, depth + 1)
    return None


def _adapters(source: _Source, declarations: _Declarations) -> list[tuple[str, dict[str, Any] | None]]:
    """The adapter expressions, with the application registry's explicit selection applied."""
    tokens = source.tokens
    selected = {}
    for index, token in enumerate(tokens):
        if token == "adding" and tokens[index - 2:index + 3] == ["standard", ".", "adding", "(", "["]:
            selected[source.parent[index]] = {tokens[first] for first, last in source.split(index + 3, source.match[index + 2])
                                              if last == first + 1}
    found = []
    for index, token in enumerate(tokens):
        if token != _ADAPTER or index + 1 >= len(tokens) or tokens[index + 1] != "(":
            continue
        if (source.parent[index] in selected and tokens[index - 3] == "let" and tokens[index - 1] == "="
                and tokens[index - 2] not in selected[source.parent[index]]):
            continue
        arguments = {}
        for first, last in source.split(index + 2, source.match[index + 1]):
            if last - first >= 2 and tokens[first + 1] == ":":
                arguments[tokens[first]] = (first + 2, last)
        if "name" not in arguments:
            continue
        first, last = arguments["name"]
        name = _class_name(source, first, last, index, declarations)
        uses = [(name, {})] if name else []
        if tokens[first:last] == ["$0"] and tokens[index - 4:index] == ["]", ".", "map", "{"]:
            # Primitive class adapters created by mapping a literal list.
            start = source.parent[index - 4]
            uses = [(key, {}) for key in sorted(_names(source, start, index - 3, False, index) or ())]
        elif not name and last == first + 1:
            uses = _factory_calls(source, tokens[first], index, declarations)
        for class_name, bindings in uses:
            entry = _adapter_entry(source, index, arguments, bindings, declarations)
            found.append((class_name, entry))
    return found


def _theme_constants(source: _Source, index: int) -> set[str] | None:
    """Read the bound palette's full Android table, including keys without iOS slots."""
    table = source.definition("androidTable", index, static=True)
    aliases = source.definition("keyAliases", index, static=True)
    constants = source.definition("keyConstants", index, static=True)
    if not table or not aliases or not constants:
        return None
    body = source.expression(*constants[:2])
    if "Dictionary(androidKeys.map" not in body or "inkeyAliases{constants[alias]=constants[name]}" not in body:
        return None
    literal = source.tokens[table[0]]
    if not literal.startswith('"""') or source.tokens[aliases[0]] != "[":
        return None
    names = set()
    for line in literal[3:-3].strip().splitlines():
        row = re.fullmatch(r" *([A-Za-z0-9_]+) +[0-9]+ +[0-9A-F]{8} +[0-9A-F]{8} *", line)
        if not row:
            return None
        names.add("key_" + row[1])
    extra = set()
    for first, last in source.split(aliases[0] + 1, aliases[1] - 1):
        alias = source.string(first)
        if (last - first != 3 or source.tokens[first + 1] != ":" or not alias or not _MEMBER.fullmatch(alias)
                or alias in names or source.string(first + 2) not in names):
            return None
        extra.add(alias)
    return names | extra


def _adapter_entry(source: _Source, index: int, arguments: _Bindings, bindings: _Bindings,
                   declarations: _Declarations) -> dict[str, Any] | None:
    entry: dict[str, Any] = {"conditional": "hiddenMembers" in arguments}
    for label in _ARGUMENTS:
        if label not in arguments:
            entry[label] = False if label == "constructor" else {} if label == "results" else set()
            continue
        first, last = arguments[label]
        if label == "constructor":
            value: Any = _is_closure(source, first, last, index)
        elif label == "results":
            value = _class_map(source, first, last, index, bindings, declarations)
        elif label == "constants" and source.owner(index) == "AyuPluginTheme" and source.expression(first, last) == "Self.keyConstants":
            value = _theme_constants(source, index)
        else:
            value = _names(source, first, last, label not in ("readableFields", "writableFields"), index, bindings=bindings)
        if value is None:
            return None
        entry[label] = value
    return entry


def _class_map(source: _Source, start: int, end: int, position: int, bindings: _Bindings,
               declarations: _Declarations) -> dict[str, str] | None:
    """Member result types from literal maps and maps over enum values."""
    tokens = source.tokens
    if (tokens[start:start + 4] == ["Dictionary", "(", "uniqueKeysWithValues", ":"]
            and tokens[end - 3:end] == [")", "}", ")"] and source.match[start + 1] == end - 1):
        first = start + 4
        dot = source.match[first] + 1 if tokens[first] == "(" else first + 1
        if tokens[dot:dot + 6] != [".", "map", "{", "(", "$0", ","] or source.match[dot + 2] != end - 2:
            return None
        if dot == first + 1:
            members = _names(source, first, dot, False, position, bindings=bindings)
        elif (tokens[first:first + 3] == ["(", "Array", "("]
              and tokens[first + 4:first + 8] == [".", "keys", ")", "+"]):
            # (Array(presets.keys) + ["getDefault"]).map { ($0, "java.util.Locale") }
            fields = _names(source, first + 3, first + 4, True, position, bindings=bindings)
            methods = _names(source, first + 8, dot - 1, False, position, bindings=bindings)
            if fields is None or methods is None or fields & methods:
                return None
            members = fields | methods
        else:
            return None
        name = _class_name(source, dot + 6, end - 3, position, declarations, bindings)
        return {member: name for member in sorted(members)} if members is not None and name else None
    if tokens[start] != "[" or source.match[start] != end - 1:
        return None
    if end - start == 3 and tokens[start + 1] == ":":
        return {}
    result = {}
    for first, last in source.split(start + 1, end - 1):
        member = source.string(first)
        if member is None or not _MEMBER.match(member) or last - first <= 2 or tokens[first + 1] != ":":
            return None
        name = _class_name(source, first + 2, last, position, declarations, bindings)
        if not name:
            return None
        result[member] = name
    return result


def _is_closure(source: _Source, start: int, end: int, position: int, depth: int = 0) -> bool | None:
    tokens = source.tokens
    if tokens[start] == "nil" and end - start == 1:
        return False
    if tokens[start] == "{" and source.match[start] == end - 1:
        return True
    if end - start == 1 and depth < MAX_DEPTH:
        found = source.definition(tokens[start], position)
        if found is not None and found[2]:
            return _is_closure(source, found[0], found[1], found[0], depth + 1)
    return None


def _class_name(source: _Source, start: int, end: int, position: int, declarations: _Declarations,
                bindings: _Bindings | None = None) -> str | None:
    """Class name literal, qualified constant or argument of an adapter factory."""
    tokens = source.tokens
    if end - start == 1 and bindings and tokens[start] in bindings:
        start, end = bindings[tokens[start]]
        position = start
    if end - start == 1 and source.string(start) is not None:
        return source.string(start)
    if end - start == 3 and tokens[start + 1] == ".":
        try:
            return declarations.string(source.owner(position), source.expression(start, end))
        except _Unresolved:
            return None
    if end - start != 1:
        return None
    found = source.definition(tokens[start], position)
    return source.string(found[0]) if found and found[2] and found[1] == found[0] + 1 else None


def _factory_calls(source: _Source, parameter: str, position: int,
                   declarations: _Declarations) -> list[tuple[str, _Bindings]]:
    """Bind each call separately. Two classes built by one factory can have different fields."""
    tokens = source.tokens
    block = source.parent[position]
    while block >= 0:
        header = block - 1
        while header > 0 and tokens[header] not in ("{", "}", "func"):
            header -= 1
        if tokens[header] == "func" and tokens[header + 2] == "(":
            parameters = source.split(header + 3, source.match[header + 2])
            if not parameters or parameter not in tokens[parameters[0][0]:parameters[0][1]]:
                return []
            factory, calls = tokens[header + 1], []
            for index, token in enumerate(tokens):
                if token != factory or tokens[index - 1] == "func" or index + 1 >= len(tokens) or tokens[index + 1] != "(":
                    continue
                # ``.factory(`` on anything but the type itself is another API of that name.
                if tokens[index - 1] == "." and tokens[index - 2] not in ("Self", "self"):
                    continue
                arguments = source.split(index + 2, source.match[index + 1])
                if not arguments:
                    continue
                first, last = arguments[0]
                if last - first > 2 and tokens[first + 1] == ":":
                    first += 2
                name = _class_name(source, first, last, index, declarations)
                if name:
                    bindings = {tokens[i]: (i + 2, j) for i, j in arguments[1:] if j - i > 2 and tokens[i + 1] == ":"}
                    bindings[parameter] = (first, last)
                    calls.append((name, bindings))
            return calls
        block = source.parent[block]
    return []


class _MethodReader:
    """Read the set-building subset of ``methods(for:)`` and ``staticMethods(for:)``.

    Only the chosen branches contribute. In particular a name in a subtraction, a helper
    table, or a different class's return statement is no evidence of support.
    """

    def __init__(self, declarations: _Declarations, owner: str, name: str, adapter: bool):
        self.declarations = declarations
        self.owner = owner
        self.name = name
        self.adapter = adapter
        self.locals: dict[str, set[str]] = {}

    def _condition(self, expression: str) -> bool:
        d = self.declarations
        if expression == "self.classRegistry.adapters[name]!=nil":
            return self.adapter
        if expression.startswith(("name==", "name!=")):
            return (self.name == d.string(self.owner, expression[6:])) == (expression[4:6] == "==")
        if expression.startswith("name.hasSuffix(") and expression.endswith(")"):
            return self.name.endswith(d.string(self.owner, expression[15:-1]))
        negate = expression.startswith("!")
        test = expression.removeprefix("!")
        if test.endswith(".contains(name)"):
            target = test.removesuffix(".contains(name)")
            if target.startswith("[") and target.endswith("]"):
                names = {d.string(self.owner, s) for s in target[1:-1].split(",") if s}
            else:
                names = d.strings(d.qualify(self.owner, target))
        elif test.endswith("(name)"):
            # Class predicates such as isEditTextClass and isPickerClass are disjunctions
            # of exact names. Resolve Self relative to the predicate's declaring type.
            key = d.qualify(self.owner, test[:-6])
            if key not in d.functions:
                raise _Unresolved
            source, start, end = d.functions[key]
            checks = source.expression(start, end).removeprefix("return").split("||")
            if not all(check.startswith("name==") for check in checks):
                raise _Unresolved
            names = {d.string(key.split(".")[0], check[6:]) for check in checks}
        else:
            raise _Unresolved
        return (self.name in names) != negate

    def _unavailable(self, owner: str) -> set[str]:
        """The view member table maps each restricted member to the classes that have it."""
        source, first, last = self.declarations.literal(owner + ".classes")
        unavailable = set()
        for start, end in source.split(first + 1, last - 1):
            member = source.string(start)
            if not member or source.tokens[start + 1:start + 3] != [":", "["] or source.match[start + 2] != end - 1:
                raise _Unresolved
            allowed = {self.declarations.string(owner, source.expression(i, j))
                       for i, j in source.split(start + 3, end - 1)}
            if self.name not in allowed:
                unavailable.add(member)
        return unavailable

    def _filter(self, expression: str) -> set[str]:
        """Match the arity and dictionary filters against the widget's own member tables."""
        d = self.declarations
        match = re.fullmatch(r'(\w+)\.filter\{(\w+)\.(.+)!=nil\}', expression)
        if not match or match[1] not in self.locals:
            raise _Unresolved
        collection, owner, lookup = match.groups()
        if lookup == "members[$0]":
            allowed = d.members(owner + ".members", keys=True)
        elif lookup in ("arity(of:$0)", "arity(of:$0,className:name)") and owner + ".arity" in d.functions:
            source, first, last = d.functions[owner + ".arity"]
            body = source.expression(first, last).removeprefix("return")
            arity = re.fullmatch(r'self\.(\w+)\[method\](?:\?\?\(className==self\.(\w+)\?self\.(\w+)\[method\]:nil\))?', body)
            if not arity:
                raise _Unresolved
            allowed = d.members(owner + "." + arity[1], keys=True)
            if arity[2] and self.name == d.string(owner, arity[2]):
                allowed.update(d.members(owner + "." + arity[3], keys=True))
        else:
            raise _Unresolved
        return self.locals[collection] & allowed

    def _set(self, source: _Source, start: int, end: int, depth: int = 0) -> set[str]:
        if start >= end or depth > MAX_DEPTH:
            raise _Unresolved
        tokens = source.tokens
        if tokens[start] == "[" and source.match[start] == end - 1:
            names = _names(source, start, end, False, start)
            if names is None:
                raise _Unresolved
            return names
        if tokens[end - 1] == ")":
            call = source.parent[end - 1]
            if call > start + 2 and tokens[call - 2] == "." and tokens[call - 1] in ("union", "subtracting"):
                base = self._set(source, start, call - 2, depth + 1)
                other = self._set(source, call + 1, end - 1, depth + 1)
                return base | other if tokens[call - 1] == "union" else base - other
        parts = source.split(start, end, "?")
        if len(parts) == 2:
            choices = source.split(*parts[1], ":")
            if len(choices) != 2:
                raise _Unresolved
            choice = 0 if self._condition(source.expression(*parts[0])) else 1
            return self._set(source, *choices[choice], depth + 1)
        expression = source.expression(start, end)
        if expression in self.locals:
            return self.locals[expression].copy()
        if expression.endswith(".unavailable(for:name)"):
            return self._unavailable(expression.split(".")[0])
        if ".filter{" in expression:
            return self._filter(expression)
        key = self.declarations.qualify(self.owner, expression.removesuffix(".keys"))
        return self.declarations.members(key, keys=expression.endswith(".keys"))

    def _block(self, source: _Source, start: int, end: int, depth: int = 0) -> set[str] | None:
        if depth > MAX_DEPTH:
            raise _Unresolved
        tokens = source.tokens
        index = start
        while index < end:
            token = tokens[index]
            if token == ";":
                index += 1
            elif token == "return":
                return self._set(source, index + 1, end)
            elif token in ("guard", "if"):
                taken = False
                while True:
                    brace = tokens.index("{", index, end)
                    if tokens[index] == "{":  # final else
                        active = not taken
                    else:
                        guard = tokens[index] == "guard"
                        test_end = brace - 1 if guard else brace
                        tests = source.split(index + 1, test_end)
                        active = not taken and (all(self._condition(source.expression(*part)) for part in tests) != guard)
                    index = source.match[brace] + 1
                    if active:
                        returned = self._block(source, brace + 1, index - 1, depth + 1)
                        if returned is not None:
                            return returned
                        taken = True
                    if index >= end or tokens[index] != "else":
                        break
                    index += 1
            elif token in ("var", "let"):
                first = tokens.index("=", index, end) + 1
                value = source._initializer(first, True)
                if not value:
                    raise _Unresolved
                last = value[1]
                while tokens[last:last + 3] == [".", "union", "("]:
                    last = source.match[last + 2] + 1
                self.locals[tokens[index + 1]] = self._set(source, first, last)
                index = last
            elif token == "result" and tokens[index + 1] == "." and tokens[index + 3] == "(":
                action, last = tokens[index + 2], source.match[index + 3]
                if action in ("insert", "remove") and last == index + 5 and source.string(index + 4):
                    members = {source.string(index + 4)}
                elif action in ("formUnion", "subtract"):
                    members = self._set(source, index + 4, last)
                else:
                    raise _Unresolved
                if action in ("insert", "formUnion"):
                    self.locals["result"].update(members)
                else:
                    self.locals["result"].difference_update(members)
                index = last + 1
            else:
                raise _Unresolved
        return None

    def read(self, static: bool, adapter_methods: set[str]) -> set[str]:
        key = "instance:" + self.owner + ".staticMethods" if static else self.owner + ".methods"
        if static and key not in self.declarations.functions:
            return adapter_methods
        source, first, last = self.declarations.functions[key]
        self.locals.clear()
        if static and source.tokens[first:first + 5] == ["let", "adapterMethods", "=", "Set", "("]:
            self.locals["adapterMethods"] = adapter_methods
            first = source.match[first + 4] + 1
        methods = self._block(source, first, last)
        if methods is None:
            raise _Unresolved
        return methods

    def fields(self, layout: bool, constants: set[str]) -> set[str]:
        """Apply per-class field additions and replacements from classMembers()."""
        d = self.declarations
        fields = d.members(self.owner + ".layoutFields") if layout else set()
        body = d.functions.get("instance:" + self.owner + ".classMembers")
        if body:
            source, first, last = body
            for index in range(first, last):
                if source.tokens[index:index + 4] != ["if", "name", "=", "="]:
                    continue
                brace = source.tokens.index("{", index, last)
                if not self._condition(source.expression(index + 1, brace)):
                    continue
                change = source.expression(brace + 1, source.match[brace])
                added = re.fullmatch(r'(fields|staticFields)\.insert\("(\w+)"\)', change)
                if added:
                    (fields if added[1] == "fields" else constants).add(added[2])
                elif change.startswith("fields="):
                    fields = d.members(d.qualify(self.owner, change[7:]))
                else:
                    raise _Unresolved
        return fields


def _builtin_classes(declarations: _Declarations, owner: str) -> dict[str, set[str] | None]:
    """Only keys of the host's classes dictionary register built-ins, including array classes."""
    classes = {}
    source, first, last = declarations.literal(owner + ".classes")
    for start, end in source.split(first + 1, last - 1):
        name = source.string(start)
        if name and source.tokens[start + 1] == ":":
            classes[name] = _names(source, start + 2, end, True, start)
    return classes


def scrape_registry(sources: dict[str, str]) -> tuple[set[str], dict[str, Any]]:
    """Return registered classes separately from their statically resolvable member tables."""
    adapters: dict[str, dict[str, Any] | None] = {}
    disabled: set[str] = set()
    parsed = {}
    for name, text in sorted(sources.items()):
        try:
            parsed[name] = _Source(text)
        except ValueError:
            continue
    declarations = _Declarations(parsed.values())
    owner = next((key.split(".")[0] for key in declarations.values if key.endswith(".reflectionMethods")), None)
    if owner is None:
        owner = next((key.split(".")[0] for key in declarations.values if key.endswith(".proxyInterfaces")), "")
    try:
        builtin = _builtin_classes(declarations, owner)
    except _Unresolved:
        builtin = {}
    for source in parsed.values():
        if _ADAPTER not in source.tokens:
            continue
        # ``let enabled: Set<String> = [...]`` filters the adapters of its file.
        enabled = None
        for index, token in enumerate(source.tokens):
            if token == "enabled" and source.tokens[index - 1] == "let":
                found = source.definition("enabled", index + 2)
                if found is not None and source.tokens[found[0]] == "[":
                    values = [source.string(first) for first, last in source.split(found[0] + 1, found[1] - 1)]
                    enabled = None if None in values else set(values)
        for class_name, entry in _adapters(source, declarations):
            if enabled is not None and class_name not in enabled:
                disabled.add(class_name)
                continue
            # Two adapter expressions for the same name do not give a certain table.
            adapters[class_name] = None if class_name in adapters else entry
    registered = set(builtin) | set(adapters)
    table: dict[str, dict[str, Any]] = {}
    upper: set[str] = set()
    for name in sorted(registered):
        reader = _MethodReader(declarations, owner, name, name in adapters)
        try:
            reflection = declarations.members(owner + ".reflectionMethods")
            if name in adapters:
                adapter = adapters[name]
                if adapter is None:
                    continue
                constructor = adapter["constructor"]
                methods = adapter["methods"] | {"getClass"}
                static = reader.read(True, adapter["staticMethods"])
                constants = adapter["constants"] | adapter["staticFields"]
                fields, writable = adapter["readableFields"], adapter["writableFields"]
                results = {key: value for key, value in adapter["results"].items() if value in registered}
                if adapter["conditional"]:
                    upper.add(name)
            else:
                constants = builtin[name]
                if constants is None:
                    continue
                layout = name.endswith("$LayoutParams")
                constructor = layout or name in declarations.strings(owner + ".viewClasses")
                methods, static = reader.read(False, set()), reader.read(True, set())
                fields = writable = reader.fields(layout, constants)
                results = {}
        except (_Unresolved, ValueError, KeyError, IndexError):
            # Don't publish a partial inventory as an exhaustive one.
            continue
        table[name] = {"constructor": constructor, "methods": sorted(methods), "fields": sorted(fields),
                       "writable_fields": sorted(writable & fields), "static_methods": sorted(reflection | static),
                       "static_fields": sorted(constants), "results": results}
    return registered, {"table": {"version": 1, "classes": table}, "disabled": sorted(disabled - registered),
                        "upper_bound": sorted(upper)}


def scrape_members(sources: dict[str, str]) -> dict[str, Any]:
    """``{"table": members entry, "disabled": class names, "upper_bound": class names}``."""
    return scrape_registry(sources)[1]
