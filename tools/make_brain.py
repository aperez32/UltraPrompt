"""The psychic's brain, generated (no outside model): two hemispheres with a
fissure between them, a cerebellum and a brainstem. The folds are the zero
lines of a band-limited random field (a sum of plane waves): those curves
wander and branch the way sulci do, so carving a groove along them reads as
a brain even at terminal resolution.

  python make_brain.py <out_dir> [seed]

Writes brain.obj (front is +z, top is +y).
"""
import sys
import numpy as np
import trimesh

out = sys.argv[1]
rng = np.random.default_rng(int(sys.argv[2]) if len(sys.argv) > 2 else 7)


def field(p, n=14, freq=5.0):
    """random plane waves, roughly unit variance"""
    k = rng.normal(size=(n, 3))
    k = k / np.linalg.norm(k, axis=1)[:, None] * freq * rng.uniform(0.8, 1.2, size=(n, 1))
    ph = rng.uniform(0, 2 * np.pi, size=n)
    return np.sin(p @ k.T + ph).sum(axis=1) / np.sqrt(n / 2)


def hemisphere(side):
    m = trimesh.creation.icosphere(subdivisions=5)
    v = m.vertices.copy()
    # base shape: long front to back, flat-ish inner wall, lower at the back
    v *= [0.40, 0.56, 0.86]
    v[:, 0] = np.where(v[:, 0] * side < 0, v[:, 0] * 0.45, v[:, 0])  # flatten the inner (fissure) wall
    v[:, 1] -= 0.10 * np.clip(-v[:, 2], 0, None)                      # occipital lobe droops
    v[:, 1] = np.where(v[:, 1] < -0.15, -0.15 + (v[:, 1] + 0.15) * 0.65, v[:, 1])  # flatter base
    # temporal lobe: a bulge low on the outer side, toward the front
    t = np.exp(-(((v[:, 1] + 0.22) / 0.2) ** 2 + ((v[:, 2] - 0.05) / 0.45) ** 2))
    v[:, 0] += side * 0.07 * t * (v[:, 0] * side > 0)
    v[:, 0] += side * 0.38  # move out from the midline: leaves the fissure
    # folds: grooves along the zero lines of the field, ridges between them
    n = field(v / [0.4, 0.56, 0.86])
    groove = np.exp(-(n / 0.3) ** 2)
    normals = trimesh.Trimesh(v, m.faces, process=False).vertex_normals
    inner = np.clip((v[:, 0] * side - 0.2) / 0.1, 0, 1)  # keep the fissure wall smooth
    v -= normals * (0.15 * groove - 0.012)[:, None] * inner[:, None]
    return trimesh.Trimesh(v, m.faces, process=False)


def cerebellum():
    m = trimesh.creation.icosphere(subdivisions=5)
    v = m.vertices.copy() * [0.52, 0.2, 0.28]
    v += [0, -0.33, -0.55]
    normals = trimesh.Trimesh(v, m.faces, process=False).vertex_normals
    folia = np.abs(np.sin((v[:, 1] + 0.33) * 70))  # fine horizontal stripes
    v -= normals * (0.02 * (1 - folia))[:, None]
    return trimesh.Trimesh(v, m.faces, process=False)


def brainstem():
    m = trimesh.creation.cylinder(radius=0.12, height=0.55, sections=24)
    v = m.vertices.copy()
    v = v[:, [0, 2, 1]]  # cylinder along y
    v[:, 2] -= 0.12 * (v[:, 1] + 0.27)  # leans back as it goes down
    v += [0, -0.5, -0.22]
    return trimesh.Trimesh(v, m.faces, process=False)


brain = trimesh.util.concatenate([hemisphere(-1), hemisphere(1), cerebellum(), brainstem()])
brain.export(out + '/brain.obj')
print('brain.obj: %d faces' % len(brain.faces))
