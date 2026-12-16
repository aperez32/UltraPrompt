"""DAEMON's face: MediaPipe's canonical face mesh (Apache-2.0, a generic
average face, not a real person), posed to loom over you: head pitched down,
brows drawn into a frown, heavy eyelids. The jaw opens for talking.

  python make_face.py <canonical_face_model.obj> <out_dir> [pitch_deg]

Writes face_t<0..2>.obj (jaw closed..open), normalized the way
3d-ascii-viewer normalizes models, plus face.json with the eye openings and
inner-mouth outline in that same space, so Neovim can make exactly those
cells glow.
"""
import json
import sys
import numpy as np
import trimesh

src, out = sys.argv[1], sys.argv[2]
PITCH = float(sys.argv[3]) if len(sys.argv) > 3 else 16.0
mesh = trimesh.load(src, process=False)
faces = np.asarray(mesh.faces)
v0 = np.asarray(mesh.vertices, dtype=float).copy()

# MediaPipe 468-point topology
EYE_R = [33, 7, 163, 144, 145, 153, 154, 155, 133, 173, 157, 158, 159, 160, 161, 246]
EYE_L = [263, 249, 390, 373, 374, 380, 381, 382, 362, 398, 384, 385, 386, 387, 388, 466]
LID_R, LID_L = [157, 158, 159, 160, 161, 246, 173], [384, 385, 386, 387, 388, 466, 398]
BROW_R, BROW_L = [70, 63, 105, 66, 107, 46, 53, 52, 65, 55], [300, 293, 334, 296, 336, 276, 283, 282, 295, 285]
MOUTH_IN = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95]
LIP_LO, CHIN = 14, 152

size = np.ptp(v0, axis=0).max()
eye_h = np.ptp(v0[EYE_R, 1])

def soft(ids, sigma):
    """weight per vertex: 1 at the given landmarks, falling off with distance"""
    d = np.min(np.linalg.norm(v0[:, None, :] - v0[ids][None, :, :], axis=2), axis=1)
    return np.exp(-(d / sigma) ** 2)

# frown: brows down, inner ends lower (towards the nose) than outer ends
v = v0.copy()
for brow in (BROW_R, BROW_L):
    w = soft(brow, 0.03 * size)
    inner = np.clip(1 - np.abs(v0[:, 0]) / (0.25 * size), 0, 1)  # closer to center
    v[:, 1] -= w * (0.35 + 0.65 * inner) * 0.9 * eye_h
    v[:, 2] += w * 0.25 * eye_h  # brow ridge pushes forward, shading the eyes
# heavy upper lids: drop them most of the way down
for lid in (LID_R, LID_L):
    v[lid, 1] -= 0.45 * eye_h
posed = v

mouth_y = v0[LIP_LO, 1]
chin_drop = v0[LIP_LO, 1] - v0[CHIN, 1]
face_w = np.ptp(v0[:, 0])

def open_jaw(v, amount):
    v = v.copy()
    below = np.clip((mouth_y - v0[:, 1]) / (0.08 * chin_drop) + 0.02, 0, 1)
    width = np.exp(-(v0[:, 0] / (0.38 * face_w)) ** 2)
    v[:, 1] -= amount * 0.20 * chin_drop * below * width
    v[:, 2] -= amount * 0.05 * chin_drop * below * width
    return v

# pitch the head down (towards the viewer below it)
rot = trimesh.transformations.rotation_matrix(np.radians(PITCH), [1, 0, 0])[:3, :3]

meta = {}
for t, amount in enumerate([0.0, 0.5, 1.0]):
    vt = open_jaw(posed, amount) @ rot.T
    m = trimesh.Trimesh(vt, faces, process=False).subdivide_loop(iterations=2)
    c = (m.vertices.min(axis=0) + m.vertices.max(axis=0)) / 2
    s = 1 / np.linalg.norm(m.vertices - c, axis=1).max()
    m.vertices = (m.vertices - c) * s
    m.export(f'{out}/face_t{t}.obj')
    nv = (vt - c) * s
    meta[t] = {
        'xz_rad': round(float(np.hypot(m.vertices[:, 0], m.vertices[:, 2]).max()), 4),
        'eyes': [nv[EYE_R].round(4).tolist(), nv[EYE_L].round(4).tolist()],
        'mouth': nv[MOUTH_IN].round(4).tolist(),
    }
json.dump(meta, open(f'{out}/face.json', 'w'))
print('face frames written, pitch', PITCH)
