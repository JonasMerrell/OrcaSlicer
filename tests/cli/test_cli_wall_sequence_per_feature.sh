#!/usr/bin/env bash
# End-to-end check of the per-feature walls order (wall_sequence_holes, wall_sequence_contour,
# wall_sequence_small_perimeters) through the headless CLI.
#
# Slices a 50 x 40 x 2 mm plate with an 8 mm and an 18 mm round hole, 3 walls, with no display, for
# both wall generators, and checks the order of the outer and inner walls of each feature in the G-code:
#  1. defaults (the overrides "inherit", wall_sequence inner/outer): every feature inner wall first.
#  2. wall_sequence_holes = outer/inner: both holes outer wall first, the contour still inner wall first.
#  3. wall_sequence_small_perimeters = outer/inner with a 10 mm threshold: only the 8 mm hole outer wall first.
#  4. wall_sequence_contour = outer/inner, wall_sequence = outer/inner, holes inner/outer.
#  5. A per-object override through --load-assemble-list (print_params): two plates, holes outer/inner
#     on the first only.
#
# usage: test_cli_wall_sequence_per_feature.sh <orca-slicer binary> <python3>
set -u

BIN="${1:-}"
PY="${2:-python3}"
# 77 is the test's SKIP_RETURN_CODE.
[ -x "$BIN" ] || { echo "SKIP: orca-slicer binary not found: $BIN"; exit 77; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/orca-cli-wall-seq.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/datadir"

cat > "$WORK/machine.json" <<'EOF'
{
    "type": "machine",
    "from": "User",
    "name": "CLI wall sequence test printer",
    "printable_area": ["0x0", "200x0", "200x200", "0x200"],
    "printable_height": "100",
    "gcode_flavor": "klipper",
    "layer_change_gcode": "G92 E0"
}
EOF
cat > "$WORK/filament.json" <<'EOF'
{
    "type": "filament",
    "from": "User",
    "name": "CLI wall sequence test filament",
    "filament_diameter": ["1.75"]
}
EOF
process() {
    "$PY" - "$@" <<'EOF'
import json, sys

cfg = {"type": "process", "from": "User", "name": "CLI wall sequence test process",
       "layer_height": "0.2", "initial_layer_print_height": "0.2", "brim_type": "no_brim",
       "enable_arc_fitting": "0", "use_relative_e_distances": "1", "enable_support": "0",
       "gcode_comments": "1", "wall_loops": "3", "sparse_infill_density": "0%",
       "top_shell_layers": "0", "bottom_shell_layers": "0", "only_one_wall_top": "0",
       "only_one_wall_first_layer": "0", "detect_thin_wall": "0", "seam_slope_type": "none"}
for kv in sys.argv[2:]:
    k, v = kv.split("=", 1)
    cfg[k] = v
with open(sys.argv[1], "w") as f:
    json.dump(cfg, f, indent=4)
EOF
}

# The plate as a closed mesh in one ASCII STL: split along x = 20 between the two holes, each half
# a ring of quads from its hole out to its half of the rectangle.
"$PY" - "$WORK/plate.stl" <<'EOF'
import math, sys

N, H = 96, 2.0
holes = [((10.0, 20.0), 4.0), ((35.0, 20.0), 9.0)]    # centre, radius (8 mm and 18 mm holes)
halves = [(0.0, 20.0), (20.0, 50.0)]                   # x ranges of the two halves of the 50 mm plate
tris = []
def quad(a, b, c, d):
    tris.append((a, b, c)); tris.append((a, c, d))
for (c, r), (x0, x1) in zip(holes, halves):
    def outer(t):
        # point on the rectangle x0..x1 x 0..40 in direction t from the hole centre
        dx, dy = math.cos(t), math.sin(t)
        s = min([v for v in [((x1 - c[0]) / dx) if dx > 1e-12 else None, ((x0 - c[0]) / dx) if dx < -1e-12 else None,
                             ((40 - c[1]) / dy) if dy > 1e-12 else None, ((0 - c[1]) / dy) if dy < -1e-12 else None] if v is not None])
        return (c[0] + s * dx, c[1] + s * dy)
    # sample the rectangle at its corners too, so it stays a rectangle
    ts = sorted(set([2 * math.pi * i / N for i in range(N)] +
                    [math.atan2(y - c[1], x - c[0]) % (2 * math.pi) for x in (x0, x1) for y in (0, 40)]))
    for i in range(len(ts)):
        t0, t1 = ts[i], ts[(i + 1) % len(ts)]
        o0, o1 = outer(t0), outer(t1)
        i0 = (c[0] + r * math.cos(t0), c[1] + r * math.sin(t0))
        i1 = (c[0] + r * math.cos(t1), c[1] + r * math.sin(t1))
        quad((*i0, H), (*o0, H), (*o1, H), (*i1, H))            # top
        quad((*i0, 0), (*i1, 0), (*o1, 0), (*o0, 0))            # bottom
        quad((*i1, H), (*i1, 0), (*i0, 0), (*i0, H))            # hole wall
        # outer side, except along the split x = 20, which the other half closes
        if not (abs(o0[0] - 20) < 1e-9 and abs(o1[0] - 20) < 1e-9):
            quad((*o0, 0), (*o1, 0), (*o1, H), (*o0, H))
with open(sys.argv[1], "w") as f:
    f.write("solid plate\n")
    for t in tris:
        f.write("facet normal 0 0 0\nouter loop\n")
        for p in t:
            f.write("vertex %.5f %.5f %.5f\n" % p)
        f.write("endloop\nendfacet\n")
    f.write("endsolid plate\n")
EOF

fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

slice() {
    local out="$WORK/$1"; shift
    mkdir -p "$out"
    env -u DISPLAY -u WAYLAND_DISPLAY timeout 300 "$BIN" --datadir "$WORK/datadir" --outputdir "$out" \
        --load-filaments "$WORK/filament.json" --slice 0 "$@" > "$out/log" 2>&1
    echo $? > "$out/status"
    [ "$(cat "$out/status")" = "0" ] || fail "$1: CLI exited with $(cat "$out/status"): $(tail -n 5 "$out/log")"
    [ -s "$out/plate_1.gcode" ] || fail "$1: no G-code written"
}

# order <tag>: for layer 5 (z 1.0), the wall types of each feature in print order, e.g.
# {"small@A": "OII", "large@A": "IIO", "contour@A": "IIO"}, O = outer wall, I = inner wall. A wall
# loop's feature comes from its size (the 8 mm hole, the 18 mm hole or the 50 mm contour), its
# plate from its side of x SPLIT (A left, B right; the default puts everything in A).
order() {
    "$PY" - "$WORK/$1/plate_1.gcode" "${2:-1e9}" <<'EOF'
import json, re, sys
from collections import defaultdict
z, typ, x, y, loops, cur = 0.0, "", 0.0, 0.0, [], None
for line in open(sys.argv[1]):
    if line.startswith(";Z:"):
        z = round(float(line[3:]), 2)
    elif line.startswith(";TYPE:"):
        typ = line[6:].strip()
        cur = None
    elif line.startswith(("G0 ", "G1 ", "G2 ", "G3 ")):
        c = dict((m[0], float(m[1:])) for m in re.findall(r"[XYE]-?[\d.]+", line.split(";")[0]))
        nx, ny = c.get("X", x), c.get("Y", y)
        ext = c.get("E", 0) > 0 and (nx != x or ny != y)
        if ext and z == 1.0 and typ in ("Outer wall", "Inner wall"):
            if cur is None:
                cur = {"typ": typ, "pts": [(x, y)]}
                loops.append(cur)
            cur["pts"].append((nx, ny))
        elif not ext:
            cur = None
        x, y = nx, ny
out = defaultdict(str)
for lp in loops:
    xs = [p[0] for p in lp["pts"]]; ys = [p[1] for p in lp["pts"]]
    size = max(max(xs) - min(xs), max(ys) - min(ys))
    feature = "small" if size < 13 else "large" if size < 30 else "contour"
    plate = "A" if (min(xs) + max(xs)) / 2 < float(sys.argv[2]) else "B"
    out["%s@%s" % (feature, plate)] += "O" if lp["typ"] == "Outer wall" else "I"
print(json.dumps(out, sort_keys=True))
EOF
}

# expect <name> <json> <key> <wanted>...
expect() {
    local name="$1" json="$2"; shift 2
    "$PY" - "$name" "$json" "$@" <<'EOF' || fails=$((fails + 1))
import json, sys
name, got, want = sys.argv[1], json.loads(sys.argv[2]), dict(zip(sys.argv[3::2], sys.argv[4::2]))
bad = ["%s: %s, want %s" % (k, got.get(k), v) for k, v in want.items() if got.get(k) != v]
if bad:
    print("FAIL: %s: %s (all: %s)" % (name, "; ".join(bad), got))
    sys.exit(1)
print("ok: %s: %s" % (name, got))
EOF
}

for gen in classic arachne; do
    echo "== $gen 1. defaults"
    process "$WORK/def-$gen.json" wall_generator=$gen
    slice def-$gen --load-settings "$WORK/machine.json;$WORK/def-$gen.json" "$WORK/plate.stl"
    expect "$gen defaults" "$(order def-$gen)" small@A IIO large@A IIO contour@A IIO

    echo "== $gen 2. holes outer/inner"
    process "$WORK/holes-$gen.json" wall_generator=$gen "wall_sequence_holes=outer wall/inner wall"
    slice holes-$gen --load-settings "$WORK/machine.json;$WORK/holes-$gen.json" "$WORK/plate.stl"
    expect "$gen holes outer/inner" "$(order holes-$gen)" small@A OII large@A OII contour@A IIO

    echo "== $gen 3. small perimeters outer/inner below 10 mm"
    process "$WORK/small-$gen.json" wall_generator=$gen "wall_sequence_small_perimeters=outer wall/inner wall" \
        wall_sequence_small_perimeter_threshold=10
    slice small-$gen --load-settings "$WORK/machine.json;$WORK/small-$gen.json" "$WORK/plate.stl"
    expect "$gen small outer/inner" "$(order small-$gen)" small@A OII large@A IIO contour@A IIO

    echo "== $gen 4. outer/inner, holes inner/outer"
    process "$WORK/mixed-$gen.json" wall_generator=$gen "wall_sequence=outer wall/inner wall" \
        "wall_sequence_holes=inner wall/outer wall"
    slice mixed-$gen --load-settings "$WORK/machine.json;$WORK/mixed-$gen.json" "$WORK/plate.stl"
    expect "$gen outer/inner, holes inner/outer" "$(order mixed-$gen)" small@A IIO large@A IIO contour@A OII
done

echo "== 5. per-object override through --load-assemble-list"
"$PY" - "$WORK/assemble.json" "$WORK/plate.stl" <<'EOF'
import json, sys

obj = lambda x, params: {"path": sys.argv[2], "count": 1, "filaments": [1], "pos_x": [x], "pos_y": [100.0],
                         "pos_z": [0.0], "print_params": params}
json.dump({"plates": [{"plate_name": "walls", "need_arrange": False,
                       "objects": [obj(55.0, {"wall_sequence_holes": "outer wall/inner wall"}), obj(145.0, {})]}]},
          open(sys.argv[1], "w"), indent=4)
EOF
slice per_object --load-settings "$WORK/machine.json;$WORK/def-classic.json" --load-assemble-list "$WORK/assemble.json"
expect "per-object" "$(order per_object 100)" small@A OII large@A OII contour@A IIO small@B IIO large@B IIO contour@B IIO

if [ "$fails" -ne 0 ]; then
    echo "FAIL: $fails check(s) failed"
    exit 1
fi
echo "PASS: per-feature walls order from the headless CLI: defaults, holes, small perimeters, outer/inner with inner/outer holes, per-object override"
