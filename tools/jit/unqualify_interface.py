#!/usr/bin/env python3
"""unqualify_interface.py <file.swiftinterface> <Module>: writes Module.Name as Name (Module.Module.X as Module.X).

Newer compilers write Module::Name for that; those files get the old spelling (Foundation::URL as Foundation.URL).
For modules that contain a type with their own name, where the compiler takes "Module." for that type.
"""
import re
import sys

path, module = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as file:
    lines = file.read().split("\n")
name = re.escape(module)
new_spelling = any(module + "::" in line for line in lines if not line.startswith("//"))


def plain(line):
    if line.startswith(("//", "import ", "@_exported ")):
        return line
    if new_spelling:
        return re.sub(r"(\w)::(?=\w)", r"\1.", re.sub(r"(?<!\w)" + name + "::", "", line))
    return re.sub(r"(?<![\w.])" + name + r"\.(?=[A-Z_])", "", line)


lines = [plain(line) for line in lines]
with open(path, "w", encoding="utf-8") as file:
    file.write("\n".join(lines))
