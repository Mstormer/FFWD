#!/usr/bin/env python3
"""Collects every L("…") in Player/*.swift into Player/Localization/en.lproj/Localizable.strings.
Run after adding or changing a user-visible string; translators copy the file to <lang>.lproj and translate the values."""
import re, glob, os
keys = {}
for f in sorted(glob.glob(os.path.join(os.path.dirname(__file__), "..", "Player", "*.swift"))):
    code = "\n".join(l for l in open(f).read().split("\n") if not l.lstrip().startswith("//"))
    for m in re.finditer(r'\bL\(', code):
        depth, i, instr = 1, m.end(), False
        start = i
        while i < len(code) and depth:                       # find the matching parenthesis, skipping string contents
            c = code[i]
            if instr:
                if c == "\\": i += 1
                elif c == '"': instr = False
            elif c == '"': instr = True
            elif c == "(": depth += 1
            elif c == ")": depth -= 1
            i += 1
        for lit in re.finditer(r'"((?:[^"\\]|\\.)*)"', code[start:i - 1]): keys[lit.group(1)] = True
    for m in re.finditer(r'\bdynamic\(\w+, "([^"]+)"\)', code): keys[m.group(1)] = True   # submenus: L(title) inside
    # names in tables, translated where they show (L(p.name), L(r.0)): equalizer presets and the picture sliders
    for m in re.finditer(r'EQPreset\(name: "([^"]+)", gains|\("([A-Z][a-z]+)", \d+, \\\.', code): keys[m.group(1) or m.group(2)] = True
out = os.path.join(os.path.dirname(__file__), "..", "Player", "Localization", "en.lproj", "Localizable.strings")
os.makedirs(os.path.dirname(out), exist_ok=True)
with open(out, "w") as o:
    for k in sorted(keys): o.write('"%s" = "%s";\n' % (k, k))
print(len(keys), "strings")
