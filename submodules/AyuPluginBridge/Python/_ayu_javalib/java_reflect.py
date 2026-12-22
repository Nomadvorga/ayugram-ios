"""``java.lang.reflect`` over the classes this bridge models.

There is no JVM to reflect on. A ``Field`` or ``Method`` exists for a member the class is known
to have and reads, writes or calls it the way plugin code would by name:

- a Python-local class has the public attributes its provider defines (a definition that only
  raises is not a member) and the instance fields its methods assign;
- a host class has what the host's member table lists for it, plus what the SDK serves on it
  (``HOST_MEMBERS``); a class the host publishes no table for cannot be reflected on.

An explicitly mapped hook method also has a reflected signature once its class has a model;
that alone does not make the method callable or declare a class the host does not provide.

A member outside that model throws ``NoSuchFieldException``/``NoSuchMethodException`` with
Android's message. Deliberate differences: every modelled member is public and accessible
(``setAccessible`` only records the flag), parameter types generally select only their count
(explicit hook targets select the exact Java signature),
field and parameter types are not known, and an inherited instance field is found on the class
that inherits it as well as on the one that declares it.
"""
from __future__ import annotations

import inspect

from . import java_lang as _l

LOOKUPS, REFLECTION = _l.REFLECTION_LOOKUPS, _l.REFLECTION
# What the host answers on every class object besides the class's own static methods.
_HOST_CLASS_METHODS = frozenset({"forName", "getName", "getSimpleName", "getPackageName", "isPrimitive", "isArray",
                                 "isInterface", "isEnum", "getComponentType", "getDeclaredMethod", "getDeclaredMethods"})

InvocationTargetException = _l._throwable("InvocationTargetException", _l.ReflectiveOperationException)
InvocationTargetException.getTargetException = lambda self: self.getCause()


def _runtime():
    from ayu_bridge import runtime
    return runtime


def _members():
    import _ayu_members
    return _ayu_members


def _local_model(cls, declared):
    """``(fields, methods)`` of a Python-local class as ``{name: is static}``; ``declared`` leaves out inherited statics."""
    members = _members()
    table = members.local(cls)
    if table is None:
        raise _l.unsupported("The members of " + _l.java_name(cls) + " cannot be read")
    fields, methods = {}, {}
    for name in table.static:
        value = table.values[name]
        # ``to_bridge`` is the seam's wire hook, not a member of the Java class.
        if declared and name not in vars(cls) or name == "to_bridge":
            continue
        if isinstance(value, (staticmethod, classmethod)):
            methods[name] = True
        elif members._function(value) is not None and not isinstance(value, property):
            methods[name] = False
        elif isinstance(value, property):
            fields[name] = False
        elif not isinstance(value, type) and not hasattr(type(value), "__get__"):
            fields[name] = True
    for name in table.instance - table.static:
        fields[name] = False
    if declared:
        for name in vars(cls).get("__ayu_private_fields__", ()):
            fields[name] = False
    return fields, methods


def _host_model(name, capabilities):
    """``(fields, methods)`` of a host class: the host's table and what the SDK serves on the class."""
    import _ayu_javalib
    capabilities = _runtime().capabilities if capabilities is None else capabilities
    entry = (capabilities.get("members") or {}).get(name)
    if entry is None:
        raise _l.unsupported("The host publishes no members of " + name + " to reflect on")
    fields = dict.fromkeys(entry["fields"], False)
    fields.update(dict.fromkeys(entry["static_fields"], True))
    methods = dict.fromkeys(set(entry["methods"]) - {"getClass"}, False)
    methods.update(dict.fromkeys(set(entry["static_methods"]) - _HOST_CLASS_METHODS, True))
    for member, value in (_ayu_javalib._loaded()[2].get(name) or {}).items():
        # A served ``Class`` lookup answers for the class object; it is not a member of the class.
        if member in fields or member in methods or member in REFLECTION:
            continue
        if isinstance(value, _ayu_javalib.HostField):
            fields[member] = None  # read on the class or on an object, whichever the caller has
        elif callable(value):
            methods[member] = None
        else:
            fields[member] = True
    return fields, methods


def model(owner, declared=False, capabilities=None):
    """``(fields, methods)`` of a Python-local class or a host class name (of the current host, or of ``capabilities``)."""
    return _host_model(owner, capabilities) if isinstance(owner, str) else _local_model(owner, declared)


def has_member(owner, kind, name, capabilities=None):
    """Whether a class has the field (``kind`` 0) or method (1) ``name``, for static preflight.

    None when the class has no model, or when the model lacks the name but the class may hold
    members its source does not spell out (fields stored under computed names, ``__getattr__``).
    """
    from ayu_bridge import UnsupportedAPI
    try:
        found = name in model(owner, False, capabilities)[kind]
    except UnsupportedAPI:
        return None
    if not found and kind == 1:
        # A method only a hook point stands for can be looked up, though not called.
        import _ayu_xposed
        found = _ayu_xposed.mapped(_owner_name(owner), name) is not None
    if not found and isinstance(owner, type) and _members().local(owner).open_instance:
        return None
    return found


def _owner_name(owner):
    return owner if isinstance(owner, str) else _l.java_name(owner)


def _class_of(owner):
    """The ``Class`` object of a model's owner: the local mirror, or the host's own object."""
    if isinstance(owner, str):
        return _runtime().jclass("java.lang.Class").forName(owner)
    return _l.Class._of(owner)


def _type_text(value):
    if isinstance(value, _l.Class):
        return value.toString()
    name = getattr(value, "_class_name", None) or getattr(value, "_name", None)
    return "class " + name if isinstance(name, str) else type(value).__name__


class AccessibleObject(_l.Object):
    """Base of ``Field`` and ``Method``: an owner (Python class or host class name), a name and staticness."""

    def __init__(self, *args):
        raise _l.unsupported(_l.java_name(self) + " objects come from java.lang.Class")

    @classmethod
    def _of(cls, owner, name, static):
        member = object.__new__(cls)
        member._owner, member._name, member._static, member._accessible = owner, name, static, False
        return member

    def _receiver(self, target):
        """What the member is read on: the class for a static member, else the checked object."""
        owner = self._owner
        if self._static or self._static is None and target is None:
            return _runtime().jclass(owner) if isinstance(owner, str) else owner
        if target is None:
            raise _l.NullPointerException("null receiver")
        if not (isinstance(target, owner) if isinstance(owner, type) else type(target).__name__ == "RemoteObject"):
            raise _l.IllegalArgumentException("object is not an instance of declaring class")
        return target

    def setAccessible(self, flag):
        self._accessible = bool(flag)

    def isAccessible(self):
        return self._accessible

    def getName(self):
        return self._name

    def getDeclaringClass(self):
        return _class_of(self._owner)

    def getModifiers(self):
        return _l.Modifier.PUBLIC | (_l.Modifier.STATIC if self._static else 0)

    def __eq__(self, other):
        return type(other) is type(self) and (other._owner, other._name) == (self._owner, self._name)

    def __hash__(self):
        return hash((_owner_name(self._owner), self._name))

    def hashCode(self):
        return _l.string_hash(_owner_name(self._owner)) ^ _l.string_hash(self._name)

    def toString(self):
        return "public " + ("static " if self._static else "") + _owner_name(self._owner) + "." + self._name


class Field(AccessibleObject):
    def _private(self):
        """The reader of a private field a local class models (``__ayu_private_fields__``), else None."""
        owner = self._owner
        return vars(owner).get("__ayu_private_fields__", {}).get(self._name) if isinstance(owner, type) else None

    def getModifiers(self):
        return _l.Modifier.PRIVATE if self._private() is not None else super().getModifiers()

    def get(self, target):
        reader = self._private()
        if reader is None:
            return getattr(self._receiver(target), self._name)
        if not self._accessible:
            raise _l.IllegalAccessException(f"Cannot access private field {_owner_name(self._owner)}.{self._name}")
        return reader(self._receiver(target))

    def set(self, target, value):
        if self._private() is not None:
            raise _l.unsupported(f"{_owner_name(self._owner)}.{self._name} cannot be written through reflection")
        setattr(self._receiver(target), self._name, value)

    def _typed(self, target, accepted, what):
        value = self.get(target)
        if type(value) not in accepted:
            raise _l.IllegalArgumentException(f"Attempt to get {type(value).__name__} field \""
                                              f"{_owner_name(self._owner)}.{self._name}\" with illegal data type conversion to {what}")
        return value

    def getBoolean(self, target):
        return self._typed(target, (bool,), "boolean")

    def getInt(self, target):
        return self._typed(target, (int,), "int")

    def getLong(self, target):
        return self._typed(target, (int,), "long")

    def getFloat(self, target):
        return float(self._typed(target, (int, float), "float"))

    def getDouble(self, target):
        return float(self._typed(target, (int, float), "double"))

    setBoolean = setInt = setLong = setFloat = setDouble = set


class Method(AccessibleObject):
    def __eq__(self, other):
        return (super().__eq__(other) and
                getattr(self, "_ayu_target", None) == getattr(other, "_ayu_target", None))

    __hash__ = AccessibleObject.__hash__

    @classmethod
    def _selected_target(cls, owner, target, static):
        import _ayu_xposed_helpers as helpers
        helper_static = helpers.is_static(target)
        if target.point.name.startswith("python.ui."):
            static = False
        method = cls._of(owner, target.method, static if helper_static is None else helper_static)
        method._ayu_target = target
        return method

    def invoke(self, target, *arguments):
        selected = getattr(self, "_ayu_target", None)
        if selected is not None:
            if selected.point.name.startswith("python.ui."):
                import _ayu_xposed_ui as ui
                from ayu_bridge import NativeMethod
                ui.validate(selected, target, arguments)
                bound = getattr(target, self._name)
                original = bound._invoke if isinstance(bound, NativeMethod) else lambda values: bound(*values)
                try:
                    return ui.invoke(target, self._name, arguments, original, selected)
                except _l.Throwable as error:
                    raise InvocationTargetException(error) from error
            import _ayu_xposed_helpers as helpers
            if helpers.is_static(selected) is not None:
                # The helper keeps this overload even for null or ambiguous array/Iterable values,
                # and dispatches it once. Its static/instance shape precedes generic receiver lookup.
                # Reflection rejects invalid receivers/arguments before entering the target;
                # only a failure of the invoked method is an InvocationTargetException.
                helpers.validate_invocation(selected, target, arguments)
                try:
                    return helpers.invoke(selected, target, arguments)
                except _l.Throwable as error:
                    raise InvocationTargetException(error) from error
        function = getattr(self._receiver(target), self._name)
        try:
            return function(*arguments)
        except _l.Throwable as error:
            # Java reports what the method itself throws wrapped; a bridge refusal is not the method's.
            raise InvocationTargetException(error) from error

    def _signature(self):
        """``(parameter type names, return type name)`` a local function declares as ``__ayu_java_signature__``, or None."""
        target = getattr(self, "_ayu_target", None)
        if target is not None:
            return target.parameters, target.result
        function = getattr(self._owner, self._name, None) if isinstance(self._owner, type) else None
        return getattr(function, "__ayu_java_signature__", None)

    def getParameterCount(self):
        declared = self._signature()
        if declared is not None:
            return len(declared[0])
        if isinstance(self._owner, type):
            try:
                parameters = list(inspect.signature(getattr(self._owner, self._name)).parameters.values())
            except (TypeError, ValueError):
                parameters = None
            # One Python definition with optional or variable arguments stands for several Java overloads.
            if parameters is not None and all(item.kind in (item.POSITIONAL_ONLY, item.POSITIONAL_OR_KEYWORD)
                                              and item.default is item.empty for item in parameters):
                return len(parameters) - (0 if self._static else 1)
        raise _l.unsupported(f"The parameters of {_owner_name(self._owner)}.{self._name} are not known")

    @staticmethod
    def _type(name):
        if name in _l._PRIMITIVES:
            return _l.Class._of(name)
        try:
            return _l.Class.forName(name)
        except _l.ClassNotFoundException:
            # A type of a declared signature that the bridge does not model (an array, an app class): its name.
            return _l.Class._of(name)

    def getParameterTypes(self):
        declared = self._signature()
        if declared is None:
            raise _l.unsupported(f"The parameter types of {_owner_name(self._owner)}.{self._name} are not known")
        return [self._type(name) for name in declared[0]]

    def getReturnType(self):
        declared = self._signature()
        if declared is None:
            raise _l.unsupported(f"The return type of {_owner_name(self._owner)}.{self._name} is not known")
        return self._type(declared[1])

    def toString(self):
        return super().toString() + "()"


class Constructor(_l.Object):
    """The public no-argument constructor of a Python-local class, as ``Class.getConstructor()`` finds it.

    Constructors with parameters are not modelled: one Python ``__init__`` stands for all of a class's
    Java overloads, so which parameter types exist cannot be answered and asking for them is refused,
    except for a class that lists Android's constructors itself (``__ayu_java_constructors__``, what
    ``Class.getConstructors()`` answers): each of those takes as many arguments as it has parameters.
    """

    def __init__(self, *args):
        raise _l.unsupported("java.lang.reflect.Constructor comes from Class.getConstructor()")

    @classmethod
    def _of(cls, owner, declared):
        if not isinstance(owner, type):
            raise _l.unsupported("The constructors of a host class are not known to Python-local reflection")
        try:
            inspect.signature(owner).bind()
            callable_without_arguments = True
        except TypeError:
            callable_without_arguments = False
        except ValueError:
            callable_without_arguments = True
        if not callable_without_arguments:
            raise _l.NoSuchMethodException(_owner_name(owner) + ".<init> []")
        found = object.__new__(cls)
        found._owner, found._accessible, found._types = owner, False, ()
        return found

    @classmethod
    def _declared(cls, owner, types):
        """One of the constructors a local class lists as ``__ayu_java_constructors__`` (parameter type names)."""
        found = object.__new__(cls)
        found._owner, found._accessible, found._types = owner, False, tuple(types)
        return found

    def newInstance(self, *arguments):
        if len(arguments) != len(self._types):
            raise _l.IllegalArgumentException("wrong number of arguments")
        try:
            return self._owner(*arguments)
        except _l.Throwable as error:
            raise InvocationTargetException(error) from error

    def setAccessible(self, flag):
        self._accessible = bool(flag)

    def isAccessible(self):
        return self._accessible

    def getDeclaringClass(self):
        return _class_of(self._owner)

    def getName(self):
        return _owner_name(self._owner)

    def getParameterCount(self):
        return len(self._types)

    def getParameterTypes(self):
        return [Method._type(name) for name in self._types]

    def getModifiers(self):
        return _l.Modifier.PUBLIC

    def __eq__(self, other):
        return type(other) is Constructor and other._owner is self._owner and other._types == self._types

    def __hash__(self):
        return hash(_owner_name(self._owner))

    def toString(self):
        return "public " + _owner_name(self._owner) + "(" + ",".join(name.replace("$", ".") for name in self._types) + ")"


def constructor(owner, parameter_types, declared):
    """``Class.getConstructor``/``getDeclaredConstructor`` for a Python-local class."""
    if parameter_types:
        raise _l.unsupported("Constructors with parameters are not known to Python-local reflection")
    return Constructor._of(owner, declared)


def constructors(owner):
    """``Class.getConstructors()``: the constructors a local class lists, else its no-argument one."""
    if not isinstance(owner, type):
        raise _l.unsupported("The constructors of a host class are not known to Python-local reflection")
    listed = vars(owner).get("__ayu_java_constructors__")
    if listed is not None:
        return [Constructor._declared(owner, types) for types in listed]
    try:
        return [Constructor._of(owner, False)]
    except _l.NoSuchMethodException:
        raise _l.unsupported("The constructors of " + _owner_name(owner) + " are not known to Python-local reflection") from None


def _accepts(cls, name, static, count):
    """Whether a local method can be called with ``count`` arguments (what its parameter types can select)."""
    try:
        method = getattr(cls, name)
        declared = getattr(method, "__ayu_java_signature__", None)
        if declared is not None:
            return len(declared[0]) == count
        signature = inspect.signature(method)
        signature.bind(*([None] * (count + (0 if static else 1))))
    except TypeError:
        return False
    except ValueError:
        return True
    return True


def reflect(owner, member, arguments):
    """``Class.<member>(*arguments)`` for a Python-local class or a host class name."""
    declared = "Declared" in member
    fields, methods = model(owner, declared)
    if member in ("getDeclaredFields", "getFields", "getDeclaredMethods", "getMethods"):
        if arguments:
            raise TypeError(f"Class.{member} takes no arguments")
        found, kind = (fields, Field) if member.endswith("Fields") else (methods, Method)
        if kind is Method:
            import _ayu_xposed
            class_name = _owner_name(owner)
            class_name = _ayu_xposed.HOST_CLASSES.get(class_name, class_name)
            found = dict(found)
            # Include the hook-only methods lookup accepts, after requiring the class's model.
            for (target_class, name), targets in _ayu_xposed.TARGETS.items():
                if target_class == class_name and targets:
                    found.setdefault(name, True)
        result = []
        for name in sorted(found):
            targets = None
            if kind is Method:
                targets = _ayu_xposed.mapped(_owner_name(owner), name)
            if targets:
                for target in targets:
                    result.append(Method._selected_target(owner, target, found[name]))
            else:
                result.append(kind._of(owner, name, found[name]))
        return result
    if not arguments or not isinstance(arguments[0], str):
        raise _l.NullPointerException("name == null")
    name = arguments[0]
    if member.endswith("Field"):
        if len(arguments) != 1:
            raise TypeError(f"Class.{member} takes the field name")
        if name not in fields:
            raise _l.NoSuchFieldException(name)
        return Field._of(owner, name, fields[name])
    types = arguments[1:]
    if len(types) == 1 and isinstance(types[0], (list, tuple)):
        types = tuple(types[0])
    # A hook selects one exact overload for both local and host owners. Neither a facade's
    # variable arguments nor a host's name-only member table can select all hook overloads.
    import _ayu_xposed
    targets = _ayu_xposed.mapped(_owner_name(owner), name)
    if targets:
        found = _ayu_xposed.overload(_owner_name(owner), name, types)
        if found is None:
            raise _l.NoSuchMethodException(f"{_owner_name(owner)}.{name} [{', '.join(map(_type_text, types))}]")
        return Method._selected_target(owner, found, methods.get(name, True))
    if name not in methods or isinstance(owner, type) and not _accepts(owner, name, methods[name], len(types)):
        raise _l.NoSuchMethodException(f"{_owner_name(owner)}.{name} [{', '.join(map(_type_text, types))}]")
    return Method._of(owner, name, methods[name])


CLASSES = _l.register({
    "java.lang.reflect.AccessibleObject": AccessibleObject,
    "java.lang.reflect.Field": Field,
    "java.lang.reflect.Method": Method,
    "java.lang.reflect.Constructor": Constructor,
    "java.lang.reflect.InvocationTargetException": InvocationTargetException,
})
