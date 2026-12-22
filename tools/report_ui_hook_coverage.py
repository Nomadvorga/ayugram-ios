"""Summarize statically knowable legacy plugin hook demand against the live SDK registry.

Plugin files are read as bounded UTF-8 and parsed with :mod:`ast`; they are never
imported or executed. The SDK's own Xposed table and its static target resolver
are loaded so the report follows the same target-resolution rules as preflight.
No plugin identifiers, paths, source excerpts, or literals are emitted.
"""
from __future__ import annotations

import argparse
import ast
import importlib
import json
import re
import sys
import warnings
from collections import Counter, defaultdict
from dataclasses import dataclass
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[1]
SDK_DIR = ROOT / "submodules" / "AyuPluginBridge" / "Python"
DEFAULT_PLUGIN_DIR = ROOT / "plugins"
DEFAULT_MAPPING_DOC = ROOT / "docs" / "plugins-xposed-hook-mapping.md"
MAX_SOURCE_BYTES = 4 * 1024 * 1024
MAX_AST_NODES = 100_000
MAX_PLUGIN_FILES = 4096

HOOKUTILS_APIS = frozenset({"hook_before", "hook_after", "hook_replace"})
REFLECTION_APIS = frozenset({
    "getDeclaredMethod", "getMethod", "getDeclaredMethods", "getMethods",
    "getDeclaredConstructor", "getConstructor", "getDeclaredConstructors", "getConstructors",
    "get_method", "get_constructor", "find_method", "find_constructor",
})
UI_CLASS_PREFIXES = (
    "org.telegram.ui.", "android.view.", "android.widget.", "android.graphics.",
    "android.webkit.WebView", "android.text.Spannable", "android.text.style.", "com.exteragram.messenger.plugins.ui.",
)
# These points are supplied by bridge-owned lifecycle / picker plumbing. Targets
# with no operation are held as explicit iOS-side behavior, not app call hooks.
BRIDGE_OWNED_POINTS = frozenset({"activity.result", "activity.lifecycle", "account.changed", "plugin.settings.items"})


class CoverageError(ValueError):
    """A generic, non-source-bearing failure while preparing the report."""


@dataclass(frozen=True)
class RegistryTarget:
    label: str
    scope: str
    ui_surface: bool


def _sdk_module():
    """Load only the bridge registry/analyzer, never any file from the plugin corpus."""
    sdk_path = str(SDK_DIR)
    if sdk_path not in sys.path:
        sys.path.insert(0, sdk_path)
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", SyntaxWarning)
            module = importlib.import_module("_ayu_xposed")
    except (ImportError, OSError, ValueError) as error:
        raise CoverageError("Cannot load the bridge hook registry.") from error
    module_path = Path(getattr(module, "__file__", "")).resolve()
    expected_path = (SDK_DIR / "_ayu_xposed.py").resolve()
    if module_path != expected_path:
        raise CoverageError("Unexpected bridge hook registry location.")
    return module


def _target_scope(target: Any) -> str:
    if target.point.name.startswith("python.helper."):
        return "local"
    if target.point.name in BRIDGE_OWNED_POINTS or target.point.operation is None:
        return "owned"
    return "native"


def registry_snapshot(module: Any | None = None) -> tuple[dict[str, tuple[RegistryTarget, ...]], dict[str, Any]]:
    """Take a read-only summary of the actual SDK TARGETS table."""
    module = module or _sdk_module()
    by_label: dict[str, list[RegistryTarget]] = defaultdict(list)
    registry_keys = set()
    overloads = Counter()
    ui_overloads = Counter()
    scope_methods: dict[str, set[str]] = defaultdict(set)

    for (class_name, method), targets in module.TARGETS.items():
        label = f"{class_name}.{method}"
        registry_keys.add(label)
        for target in targets:
            scope = _target_scope(target)
            ui_surface = class_name.startswith(UI_CLASS_PREFIXES)
            item = RegistryTarget(label, scope, ui_surface)
            if item not in by_label[label]:
                by_label[label].append(item)
            overloads["all"] += 1
            overloads[scope] += 1
            if ui_surface:
                ui_overloads["all"] += 1
                ui_overloads[scope] += 1
            scope_methods[scope].add(label)

    summary = {
        "target_methods": len(registry_keys),
        "overloads": overloads["all"],
        "methods_by_scope": {scope: len(scope_methods[scope]) for scope in ("local", "owned", "native")},
        "overloads_by_scope": {scope: overloads[scope] for scope in ("local", "owned", "native")},
        "ui_surface_methods": sum(1 for items in by_label.values() if any(item.ui_surface for item in items)),
        "ui_surface_overloads": ui_overloads["all"],
        "ui_surface_overloads_by_scope": {scope: ui_overloads[scope] for scope in ("local", "owned", "native")},
    }
    return {label: tuple(items) for label, items in by_label.items()}, summary


def _qualified_parts(node: ast.AST) -> tuple[str, ...]:
    parts = []
    current = node
    while isinstance(current, ast.Attribute):
        parts.append(current.attr)
        current = current.value
    if isinstance(current, ast.Name):
        parts.append(current.id)
    return tuple(reversed(parts))


def hook_calls(tree: ast.AST, registry_module: Any) -> list[tuple[str, ast.Call, bool]]:
    """Find normal hook APIs and ZwyLib HookUtils calls; bool marks a helper wrapper."""
    hookutils_roots = {"HookUtils", "hook_utils"}
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom) and node.module:
            for alias in node.names:
                if alias.name in hookutils_roots:
                    hookutils_roots.add(alias.asname or alias.name)
    calls = []
    for node in ast.walk(tree):
        if not isinstance(node, ast.Call) or not isinstance(node.func, ast.Attribute):
            continue
        name = node.func.attr
        if name in registry_module.APIS:
            calls.append((name, node, False))
        elif name in HOOKUTILS_APIS:
            path = _qualified_parts(node.func.value)
            if any(part in hookutils_roots for part in path):
                calls.append(("hook_method", node, True))
    return calls


def _synthetic_hook_method(call: ast.Call) -> ast.Call:
    """Reuse the registry resolver for HookUtils' reflected-member-first wrapper calls."""
    return ast.Call(
        func=ast.Attribute(value=ast.Name(id="self", ctx=ast.Load()), attr="hook_method", ctx=ast.Load()),
        args=list(call.args), keywords=list(call.keywords),
    )


def _bounded_tree(source: str | bytes) -> ast.Module:
    raw = source.encode("utf-8") if isinstance(source, str) else source
    if not isinstance(raw, bytes) or len(raw) > MAX_SOURCE_BYTES:
        raise CoverageError("Plugin source is invalid or exceeds the size limit.")
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("ignore", SyntaxWarning)
            tree = ast.parse(raw.decode("utf-8"), filename="<plugin>")
        count = 0
        for _ in ast.walk(tree):
            count += 1
            if count > MAX_AST_NODES:
                raise CoverageError("Plugin syntax tree exceeds the node limit.")
    except (SyntaxError, UnicodeError, ValueError, RecursionError, MemoryError) as error:
        raise CoverageError("Plugin source cannot be parsed within the static-analysis limits.") from error
    return tree


def analyze_source(source: str | bytes, *, module: Any | None = None) -> dict[str, Any]:
    """Analyze one plugin source string without importing or evaluating it."""
    module = module or _sdk_module()
    tree = _bounded_tree(source)
    calls = hook_calls(tree, module)
    result: dict[str, Any] = {
        "has_hook_calls": bool(calls),
        "hook_call_sites": len(calls),
        "mapped_hook_sites": 0,
        "unresolved_hook_sites": 0,
        "statically_dropped_sites": 0,
        "registry_misses": 0,
        "contract_blocked_target_uses": 0,
        "reflection_lookup_calls": sum(
            1 for node in ast.walk(tree)
            if isinstance(node, ast.Call) and isinstance(node.func, ast.Attribute)
            and node.func.attr in REFLECTION_APIS
        ),
        "scope_sites": {scope: 0 for scope in ("local", "owned", "native")},
        "scope_target_methods": {scope: set() for scope in ("local", "owned", "native")},
        "ui_surface_sites": 0,
        "ui_surface_target_methods": set(),
        "scopes_seen": set(),
        "has_unresolved": False,
        "_scope_target_labels": {scope: set() for scope in ("local", "owned", "native")},
        "_ui_target_labels": set(),
    }
    if not calls:
        result["scope_target_methods"] = {scope: 0 for scope in result["scope_target_methods"]}
        result["ui_surface_target_methods"] = 0
        return result

    inspector = module._Inspector(tree)
    targets_by_label, _ = registry_snapshot(module)
    for api, call, helper_wrapper in calls:
        site_call = _synthetic_hook_method(call) if helper_wrapper else call
        labels = inspector.site(api, site_call)
        if labels is None:
            result["unresolved_hook_sites"] += 1
            result["has_unresolved"] = True
            continue
        if not labels:
            result["statically_dropped_sites"] += 1
            continue

        result["mapped_hook_sites"] += 1
        site_scopes = set()
        site_is_ui = False
        for resolved in labels:
            label, separator, _reason = resolved.partition(": ")
            if separator:
                result["contract_blocked_target_uses"] += 1
            registered = targets_by_label.get(label)
            if not registered:
                result["registry_misses"] += 1
                continue
            for target in registered:
                site_scopes.add(target.scope)
                result["scope_target_methods"][target.scope].add(label)
                result["_scope_target_labels"][target.scope].add(label)
                if target.ui_surface:
                    site_is_ui = True
                    result["ui_surface_target_methods"].add(label)
                    result["_ui_target_labels"].add(label)
        for scope in site_scopes:
            result["scope_sites"][scope] += 1
            result["scopes_seen"].add(scope)
        if site_is_ui:
            result["ui_surface_sites"] += 1

    result["scope_target_methods"] = {
        scope: len(labels) for scope, labels in result["scope_target_methods"].items()
    }
    result["ui_surface_target_methods"] = len(result["ui_surface_target_methods"])
    result["scopes_seen"] = sorted(result["scopes_seen"])
    return result


def _baseline(doc_path: Path) -> dict[str, int]:
    try:
        with doc_path.open("rb") as stream:
            raw = stream.read(MAX_SOURCE_BYTES + 1)
        if len(raw) > MAX_SOURCE_BYTES:
            raise CoverageError("The documented hook baseline exceeds the size limit.")
        text = raw.decode("utf-8")
    except (OSError, UnicodeError) as error:
        raise CoverageError("Cannot read the documented hook baseline.") from error
    hook = re.search(r"\| Plugins that call .*?\|\s*(\d+)\s+of\s+(\d+)[^|]*\|", text)
    ui = re.search(
        r"\| Plugins with at least one hook that mutates views, draws, or hooks draw/layout/touch\s*"
        r"\|\s*(\d+)\s*\(\s*(\d+)\s+of them have nothing else\s*\)\s*\|",
        text,
    )
    unmappable = re.search(
        r"\| Plugins with at least one view, Android-OS or unresolvable hook .*?\|\s*(\d+)\s*\|",
        text,
    )
    if hook is None or ui is None or unmappable is None:
        raise CoverageError("The documented hook baseline format was not recognized.")
    return {
        "hook_plugins": int(hook.group(1)),
        "corpus_plugins": int(hook.group(2)),
        "ui_hook_plugins": int(ui.group(1)),
        "ui_only_hook_plugins": int(ui.group(2)),
        "view_os_or_unresolvable_plugins": int(unmappable.group(1)),
    }


def _sum_source_results(results: list[dict[str, Any]], *, source_files: int, parse_failures: int) -> dict[str, Any]:
    hook_results = [item for item in results if item["has_hook_calls"]]
    counters = Counter()
    scopes = {scope: {"plugins": 0, "sites": 0, "target_methods": set()} for scope in ("local", "owned", "native")}
    ui_plugins = 0
    for item in results:
        for key in (
            "hook_call_sites", "mapped_hook_sites", "unresolved_hook_sites", "statically_dropped_sites",
            "registry_misses", "contract_blocked_target_uses", "reflection_lookup_calls", "ui_surface_sites",
            "ui_surface_target_methods",
        ):
            counters[key] += item[key]
        if item["ui_surface_target_methods"]:
            ui_plugins += 1
        if item["has_unresolved"]:
            counters["plugins_with_unresolved_sites"] += 1
        for scope in scopes:
            scopes[scope]["sites"] += item["scope_sites"][scope]
            if item["scope_target_methods"][scope]:
                scopes[scope]["plugins"] += 1
            # Source results retain only a count; unique target methods are collected from the registry demand below.
            counters[f"{scope}_plugin_target_method_sum"] += item["scope_target_methods"][scope]
    return {
        "plugin_files": source_files,
        "parsed_source_files": len(results),
        "parse_failures": parse_failures,
        "hook_plugins": len(hook_results),
        "hook_call_sites": counters["hook_call_sites"],
        "mapped_hook_sites": counters["mapped_hook_sites"],
        "unresolved_hook_sites": counters["unresolved_hook_sites"],
        "plugins_with_unresolved_sites": counters["plugins_with_unresolved_sites"],
        "statically_dropped_sites": counters["statically_dropped_sites"],
        "registry_misses": counters["registry_misses"],
        "contract_blocked_target_uses": counters["contract_blocked_target_uses"],
        "reflection_lookup_calls": counters["reflection_lookup_calls"],
        "ui_surface_candidate_plugins": ui_plugins,
        "ui_surface_candidate_sites": counters["ui_surface_sites"],
        "ui_surface_target_method_uses": counters["ui_surface_target_methods"],
        "scope": {
            scope: {
                "plugins_with_demand": scopes[scope]["plugins"],
                "mapped_sites": scopes[scope]["sites"],
                "target_method_uses": counters[f"{scope}_plugin_target_method_sum"],
            }
            for scope in scopes
        },
    }


def build_report(plugin_dir: Path | str = DEFAULT_PLUGIN_DIR,
                 mapping_doc: Path | str = DEFAULT_MAPPING_DOC) -> dict[str, Any]:
    """Read a flat plugin corpus and produce aggregate-only coverage data."""
    plugin_dir = Path(plugin_dir)
    mapping_doc = Path(mapping_doc)
    try:
        resolved_plugin_dir = plugin_dir.resolve()
        if not resolved_plugin_dir.is_dir():
            raise CoverageError("Plugin source directory is unavailable.")
        files = []
        for path in resolved_plugin_dir.glob("*.plugin"):
            if path.is_file() and path.resolve().is_relative_to(resolved_plugin_dir):
                files.append(path)
            if len(files) > MAX_PLUGIN_FILES:
                raise CoverageError("Plugin source directory exceeds the file-count limit.")
        files.sort(key=lambda path: path.name)
    except OSError as error:
        raise CoverageError("Cannot enumerate the plugin source directory.") from error

    module = _sdk_module()
    _target_index, registry = registry_snapshot(module)
    source_results = []
    parse_failures = 0
    for path in files:
        try:
            with path.open("rb") as stream:
                raw = stream.read(MAX_SOURCE_BYTES + 1)
            if len(raw) > MAX_SOURCE_BYTES:
                parse_failures += 1
                continue
            source_results.append(analyze_source(raw, module=module))
        except (OSError, CoverageError, RecursionError, MemoryError):
            parse_failures += 1

    current = _sum_source_results(source_results, source_files=len(files), parse_failures=parse_failures)
    # Distinct methods are measured from a union, not by summing per-plugin duplicates.
    corpus_methods: dict[str, set[str]] = {scope: set() for scope in ("local", "owned", "native")}
    ui_methods: set[str] = set()
    for item in source_results:
        for scope in corpus_methods:
            corpus_methods[scope].update(item["_scope_target_labels"][scope])
        ui_methods.update(item["_ui_target_labels"])
    current["unique_target_methods_by_scope"] = {
        scope: len(labels) for scope, labels in corpus_methods.items()
    }
    current["ui_surface_unique_target_methods"] = len(ui_methods)
    return {
        "historical_documented_baseline": _baseline(mapping_doc),
        "current_static_inventory": current,
        "runtime_registry": registry,
        "classification": {
            "local": "Python-local helper targets (python.helper.*); these do not intercept native app calls.",
            "owned": "Plugin-owned UI calls (python.ui.*, local opt-in), settings rows, bridge picker/lifecycle/account points and held behavior.",
            "native": "Other named app points raised by the native application integration.",
            "ui_surface": "A class-name heuristic for Telegram UI, plugin settings, Android views, widgets, graphics, text and WebView; not callback-behavior classification.",
        },
        "limitations": [
            "Historical UI counts are copied from the documented earlier static classification; callback behavior is not reclassified here.",
            "Current demand includes only hook calls whose statically resolvable labels are in the current registry; unresolved sites may hide additional targets.",
            "Reflection and literal loops are resolved only to the extent supported by the SDK's bounded AST resolver; dynamic names, aliases outside its model, and runtime-generated calls remain unknown.",
            "UI-surface counts use target class names, not proof that a callback draws or mutates a view; they are not directly comparable to the historical 191-plugin callback classification.",
            "Static registration coverage does not validate runtime behavior, host operation declarations, device behavior, or the rest of a plugin's compatibility blockers.",
        ],
        "plugin_source_executed": False,
        "execution_verified": False,
        "runtime_validation_required": True,
    }


def render_markdown(report: dict[str, Any]) -> str:
    baseline = report["historical_documented_baseline"]
    current = report["current_static_inventory"]
    registry = report["runtime_registry"]
    rows = [
        "# UI hook coverage (static inventory)",
        "",
        "Plugin sources were parsed as AST only; no plugin code was imported or executed.",
        "",
        "## Earlier documented baseline",
        "",
        "| Measure | Documented count |",
        "|---|---:|",
        f"| Hook-using plugins | {baseline['hook_plugins']} / {baseline['corpus_plugins']} |",
        f"| UI/view-behavior hook plugins | {baseline['ui_hook_plugins']} |",
        f"| UI-only hook plugins | {baseline['ui_only_hook_plugins']} |",
        f"| View, Android-OS or unresolvable hook plugins | {baseline['view_os_or_unresolvable_plugins']} |",
        "",
        "## Current checkout",
        "",
        "| Measure | Static count |",
        "|---|---:|",
        f"| Plugin files discovered | {current['plugin_files']} |",
        f"| Plugin files parsed | {current['parsed_source_files']} |",
        f"| Files with recognized hook calls | {current['hook_plugins']} |",
        f"| Recognized hook call sites | {current['hook_call_sites']} |",
        f"| Sites statically resolving to a current registry target | {current['mapped_hook_sites']} |",
        f"| Unresolved target sites | {current['unresolved_hook_sites']} |",
        f"| Plugins with at least one unresolved target site | {current['plugins_with_unresolved_sites']} |",
        f"| Statically dropped / no-op sites | {current['statically_dropped_sites']} |",
        f"| Resolved targets rejected by callback contract | {current['contract_blocked_target_uses']} |",
        f"| Plugins with a mapped UI-surface target (class heuristic) | {current['ui_surface_candidate_plugins']} |",
        f"| Sites with a mapped UI-surface target | {current['ui_surface_candidate_sites']} |",
        f"| UI-surface unique target methods | {current['ui_surface_unique_target_methods']} |",
        f"| Parse/read failures | {current['parse_failures']} |",
        "",
        "### Current target demand by scope",
        "",
        "| Scope | Plugins with demand | Mapped sites | Unique target methods in registry | Registry methods | Registry overloads |",
        "|---|---:|---:|---:|---:|---:|",
    ]
    for scope in ("local", "owned", "native"):
        demand = current["scope"][scope]
        rows.append(
            f"| {scope} | {demand['plugins_with_demand']} | {demand['mapped_sites']} | "
            f"{current['unique_target_methods_by_scope'][scope]} | "
            f"{registry['methods_by_scope'][scope]} | {registry['overloads_by_scope'][scope]} |"
        )
    rows.extend([
        "",
        "Reflection/member-lookup calls seen in parsed source: "
        f"{current['reflection_lookup_calls']}; target coverage counts use the SDK resolver for statically knowable reflection.",
        "",
        "## Scope meanings and limitations",
        "",
    ])
    for scope in ("local", "owned", "native", "ui_surface"):
        rows.append(f"- **{scope}:** {report['classification'][scope]}")
    rows.extend(f"- {item}" for item in report["limitations"])
    rows.extend([
        "- Registry snapshot: "
        f"{registry['target_methods']} target methods / {registry['overloads']} overloads.",
        "- Static evidence is not runtime validation.",
    ])
    return "\n".join(rows) + "\n"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--plugin-dir", type=Path, default=DEFAULT_PLUGIN_DIR,
                        help="flat directory of .plugin source files (default: repository plugins/)")
    parser.add_argument("--mapping-doc", type=Path, default=DEFAULT_MAPPING_DOC,
                        help="document containing the historical hook baseline")
    parser.add_argument("--format", choices=("markdown", "json"), default="markdown")
    parser.add_argument("--output", type=Path, help="write report to a file instead of stdout")
    args = parser.parse_args(argv)
    try:
        report = build_report(args.plugin_dir, args.mapping_doc)
        output = render_markdown(report) if args.format == "markdown" else json.dumps(
            report, ensure_ascii=False, indent=2, sort_keys=True
        ) + "\n"
        if args.output:
            args.output.write_text(output, encoding="utf-8")
        else:
            sys.stdout.write(output)
    except (CoverageError, OSError, UnicodeError, RecursionError, MemoryError):
        sys.stderr.write("Coverage report could not be completed.\n")
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
