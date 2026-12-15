"""Writes small test STLs into samples/: a 20 mm cube, a torus, and one too big for the bed."""
import math, struct, sys, pathlib

def write(path, tris):
    with open(path, "wb") as f:
        f.write(b"Legacy GX Slicer sample".ljust(80, b"\0"))
        f.write(struct.pack("<I", len(tris)))
        for a, b, c in tris:
            f.write(struct.pack("<12fH", 0, 0, 0, *a, *b, *c, 0))

def box(sx, sy, sz):
    p = [(x, y, z) for z in (0, sz) for y in (0, sy) for x in (0, sx)]
    p = [p[0], p[1], p[3], p[2], p[4], p[5], p[7], p[6]]
    f = [(0,2,1),(0,3,2),(4,5,6),(4,6,7),(0,1,5),(0,5,4),(1,2,6),(1,6,5),(2,3,7),(2,7,6),(3,0,4),(3,4,7)]
    return [tuple(p[i] for i in t) for t in f]

def torus(R=25, r=9, n=96, m=48):
    def pt(i, j):
        u, v = 2 * math.pi * i / n, 2 * math.pi * j / m
        return ((R + r * math.cos(v)) * math.cos(u), (R + r * math.cos(v)) * math.sin(u), r + r * math.sin(v))
    t = []
    for i in range(n):
        for j in range(m):
            a, b, c, d = pt(i, j), pt(i + 1, j), pt(i + 1, j + 1), pt(i, j + 1)
            t += [(a, b, c), (a, c, d)]
    return t

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "samples")
out.mkdir(exist_ok=True)
write(out / "cube_20mm.stl", box(20, 20, 20))
write(out / "torus.stl", torus())
write(out / "too_big_160mm.stl", box(160, 40, 10))
print("wrote", *sorted(p.name for p in out.glob("*.stl")))

def tee():
    """A 40 mm "T": an 8 mm post holding a 40 x 12 x 4 mm bar. The bar's underside overhangs."""
    post = [t for t in box(8, 8, 30) if not all(v[2] == 30 for v in t)]   # no hidden top face
    bar = [tuple((v[0] - 16, v[1] - 2, v[2] + 30) for v in t) for t in box(40, 12, 4)]
    return post + bar

write(out / "tee_overhang.stl", tee())

def write_obj(path, tris):
    verts, faces = [], []
    for t in tris:
        base = len(verts)
        verts += t
        faces.append((base + 1, base + 2, base + 3))
    with open(path, "w") as f:
        f.write("# Legacy GX Slicer sample\n")
        f.writelines(f"v {x} {y} {z}\n" for x, y, z in verts)
        f.writelines(f"f {a} {b} {c}\n" for a, b, c in faces)

def pyramid(s=30, h=25):
    a, b, c, d, top = (0, 0, 0), (s, 0, 0), (s, s, 0), (0, s, 0), (s / 2, s / 2, h)
    return [(a, c, b), (a, d, c), (a, b, top), (b, c, top), (c, d, top), (d, a, top)]

write_obj(out / "pyramid.obj", pyramid())

def write_3mf(path, objects):
    """objects: list of (name, tris, (dx, dy)) written as separate build items."""
    import zipfile
    res, items = [], []
    for i, (name, tris, (dx, dy)) in enumerate(objects, start=1):
        vs = [v for t in tris for v in t]
        vx = "".join(f'<vertex x="{x}" y="{y}" z="{z}"/>' for x, y, z in vs)
        tx = "".join(f'<triangle v1="{3*k}" v2="{3*k+1}" v3="{3*k+2}"/>' for k in range(len(tris)))
        res.append(f'<object id="{i}" name="{name}" type="model"><mesh><vertices>{vx}</vertices><triangles>{tx}</triangles></mesh></object>')
        items.append(f'<item objectid="{i}" transform="1 0 0 0 1 0 0 0 1 {dx} {dy} 0"/>')
    model = ('<?xml version="1.0" encoding="UTF-8"?>\n<model unit="millimeter" xml:lang="en-US" '
             'xmlns="http://schemas.microsoft.com/3dmanufacturing/core/2015/02">'
             f'<resources>{"".join(res)}</resources><build>{"".join(items)}</build></model>')
    rels = ('<?xml version="1.0" encoding="UTF-8"?>\n<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Target="/3D/3dmodel.model" Id="rel0" Type="http://schemas.microsoft.com/3dmanufacturing/2013/01/3dmodel"/></Relationships>')
    types = ('<?xml version="1.0" encoding="UTF-8"?>\n<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
             '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
             '<Default Extension="model" ContentType="application/vnd.ms-package.3dmanufacturing-3dmodel+xml"/></Types>')
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", types)
        z.writestr("_rels/.rels", rels)
        z.writestr("3D/3dmodel.model", model)

write_3mf(out / "three_parts.3mf", [("cube", box(20, 20, 20), (0, 0)), ("pyramid", pyramid(), (35, 0)), ("tee", tee(), (0, 40))])
