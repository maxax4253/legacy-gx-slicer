"""Reference resolver for Cura setting formulas, using real Python eval().

Writes the fully resolved settings for a set of overrides as JSON, so the Swift resolver
(Sources/JustPrintCore/CuraSettings.swift) can be checked against it.

usage: python3 scripts/cura_settings_reference.py DEFINITIONS_DIR OVERRIDES.json OUT.json
Overrides: {"key": value} or {"key": "=formula"}.
"""
import json, math, sys

defs_dir, overrides_path, out_path = sys.argv[1:4]
S = {}
def walk(tree):
    for k, v in tree.items():
        if not isinstance(v, dict):
            continue
        if v.get("type") and v["type"] != "category":
            S[k] = v
        if "children" in v:
            walk(v["children"])
for f in ("fdmprinter.def.json", "fdmextruder.def.json"):
    walk(json.load(open(f"{defs_dir}/{f}"))["settings"])

overrides = json.load(open(overrides_path))
memo, visiting = {}, set()

def coerce(v, t):
    if t == "float":
        return float(v) if isinstance(v, (int, float, bool)) else v
    if t in ("int", "extruder", "optional_extruder"):
        try:
            return int(float(v))
        except (TypeError, ValueError):
            return v
    if t == "bool":
        if isinstance(v, str):
            return v in ("True", "true")
        return bool(v)
    return v

def value(key):
    if key in memo:
        return memo[key]
    d = S[key]
    if key in visiting:
        raise RuntimeError("loop at " + key)
    visiting.add(key)
    if key in overrides:
        o = overrides[key]
        raw = evaluate(o[1:]) if isinstance(o, str) and o.startswith("=") else o
    elif isinstance(d.get("value"), str):
        raw = evaluate(d["value"])
    elif "value" in d:
        raw = d["value"]
    else:
        raw = d.get("default_value")
    visiting.discard(key)
    memo[key] = coerce(raw, d["type"])
    return memo[key]

class Env(dict):
    def __missing__(self, name):
        return value(name)

def evaluate(src):
    env = Env(math=math, abs=abs, int=int, float=float, round=round, max=max, min=min, sum=sum,
              len=len, any=any, all=all, map=lambda f, l: list(map(f, l)),
              resolveOrValue=value, extruderValue=lambda e, k: value(k),
              extruderValues=lambda k: [value(k)],
              defaultExtruderPosition=lambda: "0", anyExtruderWithMaterial=lambda k: "0")
    return eval(src, {"__builtins__": {}}, env)

def engine_string(v):
    if isinstance(v, bool):
        return "True" if v else "False"
    if isinstance(v, float) and v.is_integer() and abs(v) < 1e15:
        return str(int(v))
    if isinstance(v, list):
        return "[" + ",".join(engine_string(x) for x in v) + "]"
    if v is None:
        return "None"
    return str(v)

out = {k: engine_string(value(k)) for k in S}
json.dump(out, open(out_path, "w"), indent=0, sort_keys=True)
print(f"resolved {len(out)} settings")
