"""Exact hook signatures must survive reflection over a Python facade with variable arguments."""
import ast
import unittest
from unittest import mock

from pymembers_fixtures import HostCase
import ayu_bridge as bridge
import _ayu_xposed as points
from _ayu_javalib import java_lang, java_reflect


class OverloadTests(HostCase):
    def setUp(self):
        super().setUp()
        self.scope = self.load()

        class Facade(java_lang.Object):
            def run(self, *args):
                return len(args)

        self.facade = Facade
        self.name = java_lang.java_name(Facade)
        point = points.HookPoint("test.overloads", None)
        self.first = points.Target(self.name, "run", ("int",), "int", point)
        self.second = points.Target(self.name, "run", ("java.lang.String",), "int", point)
        self.mirror = java_lang.Class._of(Facade)
        self.mapping = mock.patch.dict(points.TARGETS, {(self.name, "run"): (self.first, self.second)})
        self.mapping.start()
        self.addCleanup(self.mapping.stop)

    def test_lookup_selects_one_overload_and_its_metadata(self):
        with bridge.runtime.context(self.scope):
            integer = self.mirror.getDeclaredMethod("run", java_lang.Integer.TYPE)
            string = self.mirror.getDeclaredMethod("run", java_lang.String)
            self.assertEqual(points._reflected(integer), (self.first,))
            self.assertEqual(points._reflected(string), (self.second,))
            self.assertEqual([value.getName() for value in integer.getParameterTypes()], ["int"])
            self.assertEqual(integer.getParameterCount(), 1)
            self.assertEqual(integer.getReturnType().getName(), "int")
            self.assertNotEqual(integer, string)
            self.assertEqual(integer, self.mirror.getMethod("run", "int"))
            self.assertEqual(integer.invoke(self.facade(), 3), 1)

    def test_wrong_types_and_arity_cannot_fall_back_to_a_variable_arity_facade(self):
        with bridge.runtime.context(self.scope):
            for arguments in ((), (java_lang.Boolean.TYPE,), ("int", "int")):
                with self.subTest(arguments=arguments), self.assertRaises(java_lang.NoSuchMethodException):
                    self.mirror.getDeclaredMethod("run", *arguments)

    def test_listing_keeps_signatures_distinct(self):
        with bridge.runtime.context(self.scope):
            methods = [item for item in self.mirror.getDeclaredMethods() if item.getName() == "run"]
            self.assertEqual(len(set(methods)), 2)
            self.assertTrue(all(isinstance(item, java_reflect.Method) for item in methods))
            self.assertEqual({points._reflected(item)[0] for item in methods}, {self.first, self.second})


class StaticSignatureTests(unittest.TestCase):
    def setUp(self):
        self.owner = "test.Facade"
        point = points.HookPoint("test.signature", None)
        self.first = points.Target(self.owner, "run", ("int",), "void", point)
        self.second = points.Target(self.owner, "run", ("example.Left$Value",), "void", point)
        mapping = mock.patch.dict(points.TARGETS, {(self.owner, "run"): (self.first, self.second)})
        mapping.start()
        self.addCleanup(mapping.stop)

    def inspect(self, parameters):
        source = ("from hook_utils import find_class\nfrom java.lang import Integer, Boolean\n"
                  "from example import Left, Right\n"
                  "class P:\n    def on_plugin_load(self):\n"
                  "        owner = find_class('test.Facade')\n"
                  f"        self.hook_method(owner.getClass().getDeclaredMethod('run'{parameters}), before=lambda param: None)\n")
        return points.static_targets(ast.parse(source))["hook_method"]

    def test_primitive_and_literal_class_arrays_select_the_same_signature(self):
        for parameters in (", Integer.TYPE", ", [Integer.TYPE]", ", ('int',)", ", Left.Value"):
            with self.subTest(parameters=parameters):
                self.assertEqual(self.inspect(parameters), [self.first.label])

    def test_known_wrong_types_and_arity_stay_blocked(self):
        for parameters in ("", ", Boolean.TYPE", ", Integer.TYPE, Integer.TYPE", ", 'example.Right$Value'"):
            with self.subTest(parameters=parameters):
                self.assertIsNone(self.inspect(parameters))
