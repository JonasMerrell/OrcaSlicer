# Walls printing order per feature (fork)

`wall_sequence` (Quality → Walls and surfaces → Walls printing order) sets one order for every wall of
an object. The fork adds overrides so holes, the outer contour and small features can each use their
own order. A common setup: holes Outer/Inner, for holes closer to their modelled size, and the rest
Inner/Outer, for better overhangs and outside surface.

| Key | Values | Default |
|---|---|---|
| `wall_sequence_holes` | `inherit`, `inner wall/outer wall`, `outer wall/inner wall`, `inner-outer-inner wall` | `inherit` (= `wall_sequence`) |
| `wall_sequence_contour` | same | `inherit` (= `wall_sequence`) |
| `wall_sequence_small_perimeters` | same | `inherit` (= the hole or contour order) |
| `wall_sequence_small_perimeter_threshold` | mm, ≥ 0 | `10` |

- **Holes** are the inner contours of a layer island: the walls around a hole, including the inner
  walls nested around it.
- **Outer contour** is the outside of each layer island, with its inner walls and thin walls.
- **Small perimeters**: a hole or island whose width (the larger side of its X/Y bounding box, at
  the surface) is at most the threshold. This setting wins over the hole and contour settings. It
  does nothing while it is `inherit` or the threshold is 0.

The first-layer rules of `wall_sequence` apply to each feature: Inner/Outer/Inner starts on the
second layer, and an outer brim puts the outer walls first on the first layer. When the contour is
printed inner wall first the holes come before it, otherwise after it. Precise outer wall still
follows the global `wall_sequence`.

With every override at its default (or equal to `wall_sequence`) the perimeters take the old code
path, so the G-code is unchanged. Both wall generators (Classic and Arachne) support the overrides.
With Arachne the hole or contour of a wall comes from its direction (closed walls only; open walls
count as contour). If the mixed order constraints between neighbouring walls would form a cycle,
that island falls back to one order.

## Command line

All four keys work like any process setting:

```bash
orca-slice part.stl --set "wall_sequence_holes=outer wall/inner wall"
orca-slice part.stl --set "wall_sequence_small_perimeters=outer wall/inner wall" \
    --set wall_sequence_small_perimeter_threshold=12
orca-slice part.stl --set-object "wall_sequence_holes=outer wall/inner wall"   # one object
orca-slicer ... --load-assemble-list job.json   # print_params / range_params, per object or height range
```

They are also per-object, per-modifier and per-height-range settings in the GUI (object list →
Quality) and are saved in presets and 3MF projects.

Tests: `tests/fff_print/test_perimeters.cpp` (`[WallSequencePerFeature]`) and
`ctest -C Release -R cli_wall_sequence_per_feature`.
