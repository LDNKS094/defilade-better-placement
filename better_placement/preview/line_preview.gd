extends Node3D

const Tool = CommandLayer.Tool

# Use a separate construction mesh so preview style never changes active jobs.
class Outline extends WorkFootprint:
	const EDGE_DARKEN := 0.45
	const SIDES := [Vector2i.UP, Vector2i.RIGHT, Vector2i.DOWN, Vector2i.LEFT]

	func _init() -> void:
		setup(null)
		material_override.render_priority = -1

	func _edge(a: Vector2, b: Vector2, na: Vector2, nb: Vector2, ok: bool) -> void:
		var tint := CommandLayer.NEST_TINT_OK if ok else CommandLayer.NEST_TINT_BAD
		_quad(a, b, b + nb * EDGE_W, a + na * EDGE_W, Color(tint.darkened(EDGE_DARKEN), EDGE_A))

	func grid(t: TrenchNet, planned: Dictionary) -> void:
		var size := TrenchNet.CELL
		for cell: Vector2i in planned:
			var centre := t.centre_of(cell)
			var ok: bool = planned[cell]
			for side: Vector2i in SIDES:
				var other := cell + side
				if planned.get(other) == ok:
					continue
				var normal := Vector2(side)
				var mid := Vector2(centre.x, centre.z) + normal * size * 0.5
				var half_edge := normal.orthogonal() * size * 0.5
				_edge(mid - half_edge, mid + half_edge, -normal, -normal, ok)
		_publish()

	func path(points: PackedVector2Array, width: float, keep: PackedByteArray, afford: bool) -> void:
		if points.size() < 2:
			return
		var hw := width * 0.5 + LIP
		var normals := _normals(points)
		var marked := keep.size() == points.size()
		for i in points.size() - 1:
			var ok := afford and marked and keep[i] != 0 and keep[i + 1] != 0
			var a: Vector2 = normals[i]
			var b: Vector2 = normals[i + 1]
			for side: float in [-1.0, 1.0]:
				_edge(points[i] + a * hw * side, points[i + 1] + b * hw * side,
						-a * side, -b * side, ok)
			var along := (points[i + 1] - points[i]).normalized()
			if i == 0:
				_edge(points[i] - a * hw, points[i] + a * hw, along, along, ok)
			if i == points.size() - 2:
				_edge(points[i + 1] - b * hw, points[i + 1] + b * hw, -along, -along, ok)
		_publish()

	func _publish() -> void:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = _v
		arrays[Mesh.ARRAY_COLOR] = _cl
		var surface := ArrayMesh.new()
		surface.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh = surface
		_v = PackedVector3Array()
		_cl = PackedColorArray()
		visible = true


# Build only the mesh, on a private network with no game or physics bodies.
class WallShape extends WallNet:
	func _register(_c: Vector2i, _s: Dictionary, _arms_list: Array, _h: float) -> void:
		pass

var _model_script: GDScript
var _groups := {}
var outline := Outline.new()
var net_hint

func _init(model_script: GDScript) -> void:
	_model_script = model_script
	add_child(outline)

func clear() -> void:
	outline.visible = false
	if net_hint != null:
		net_hint.hide()
		net_hint.set_process(false)
	for group in _groups.values():
		group.visible = false

func draw_line_tool(c: CommandLayer, v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if not c._dragging:
		c._remake_line()
	var afford := c.budget() >= c._line_cost
	var traps := []
	var rolls := [[], []]
	for piece: Dictionary in c._line_pieces:
		for item: Dictionary in piece.items:
			var ok: bool = afford and item.get("ok", true)
			if c.tool == Tool.WIRE:
				if item.a.distance_to(item.b) >= 0.05:
					rolls[int(ok)].append(c.trench._wire_lines._roll_xf(item.a, item.b))
			elif c.tool == Tool.TANKTRAP:
				traps.append([item.at, float(item.yaw), ok])
	c._place_line_ghosts(traps)
	c._place_net_ghost()
	if c.tool == Tool.NETTING and c._net_ghost != null and c._net_ghost.visible:
		var tint := CommandLayer.NEST_TINT_OK if afford else CommandLayer.NEST_TINT_BAD
		tint.a = CommandLayer.NET_GHOST_OK.a if afford else CommandLayer.NET_GHOST_BAD.a
		c._net_ghost_mat.set_shader_parameter("ghost_tint", tint)
	if c.tool == Tool.NETTING and not c._dragging and c._line_pieces.is_empty():
		if net_hint == null:
			net_hint = c._bf_placement._vanilla_fixes.NetHint.new(c)
			add_child(net_hint)
		net_hint.refresh()
		return
	if c.tool == Tool.WIRE:
		for i in 2:
			if not rolls[i].is_empty():
				_show_group(c, Vector2i(0, i), rolls[i])
	draw_path(c, v, n, cl, afford)

func draw_path(c: CommandLayer, v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray, afford: bool) -> void:
	var dense: PackedVector2Array = c._line_lay.get("dense", PackedVector2Array())
	if dense.size() < 2:
		return
	var width: float = c.trench.line_handler(c._line_job()).width()
	if c.tool == Tool.TANKTRAP and c._line_rows >= 2:
		width += CommandLayer.TRAP_LINE.ROW_GAP
	outline.path(dense, width, c._brush_keep, afford)
	if not c._dragging:
		return
	for key in ["snap_a", "snap_b"]:
		var point: Vector2 = c._line_lay.get(key, Vector2.INF)
		if point != Vector2.INF:
			c.trench._push_box(v, n, cl, Vector3(point.x, 0.16, point.y), Vector3(1, 0.05, 1),
					CommandLayer.GRID_COL.lightened(0.35))


func draw_grid(c: CommandLayer) -> void:
	var cells := c.trench.line(c._from, c._hover) if c._dragging else [c._hover]
	var cost := int(RtsSettings.cost(c.tool))
	var remaining := c.budget()
	var planned := {}
	for cell: Vector2i in cells:
		planned[cell] = remaining >= cost and c._can_place(cell)
		if planned[cell]:
			remaining -= cost
	outline.grid(c.trench, planned)
	var groups := {}
	for cell: Vector2i in cells:
		if c.tool == Tool.MINE:
			var mine_key := Vector2i(-1, int(planned[cell]))
			if not groups.has(mine_key):
				groups[mine_key] = []
			groups[mine_key].append(Transform3D(c.trench._mine_lie(cell), c.trench.centre_of(cell)))
			continue
		var arms := 0
		for i in WallNet.DIRS.size():
			var neighbour: Vector2i = cell + WallNet.DIRS[i]
			if planned.get(neighbour, false) or c.game.walls.has(neighbour) or c.trench.staked_wall(neighbour):
				arms |= 1 << i
		# Native isolated walls run along X. A single neighbour extends through the cell.
		if arms in [0, 1, 4]:
			arms = 5
		elif arms in [2, 8]:
			arms = 10
		var key := Vector2i(arms, int(planned[cell]))
		if not groups.has(key):
			groups[key] = []
		groups[key].append(Transform3D(Basis.IDENTITY, c.trench.centre_of(cell)))
	for key in groups:
		_show_group(c, key, groups[key])

# Cache one template per shape and state. Repeat the source instances along the stroke.
func _show_group(c: CommandLayer, key: Vector2i, poses: Array) -> void:
	if not _groups.has(key):
		var model = _model_script.new()
		add_child(model)
		var stage := Node3D.new()
		if key.x <= 0:
			var part := MeshInstance3D.new()
			part.mesh = c.trench._mine_mm[0].multimesh.mesh if key.x == -1 else c.trench._wire_lines._roll(0)
			stage.add_child(part)
		else:
			var wall := WallShape.new()
			stage.add_child(wall)
			wall.segs[Vector2i.ZERO] = {"hits": 0, "holder": null}
			for i in WallNet.DIRS.size():
				if key.x & (1 << i):
					wall.segs[WallNet.DIRS[i]] = {}
			wall._rebuild(Vector2i.ZERO)
		model.copy_stage(stage, c._ghost.layers)
		stage.free()
		for part: MultiMeshInstance3D in model.get_children():
			var source: Array[Transform3D] = []
			for i in part.multimesh.instance_count:
				source.append(part.transform * part.multimesh.get_instance_transform(i))
			part.set_meta("source", source)
			part.transform = Transform3D.IDENTITY
		_groups[key] = model
	var group = _groups[key]
	for part: MultiMeshInstance3D in group.get_children():
		var batch := part.multimesh
		var source: Array = part.get_meta("source")
		var total := poses.size() * source.size()
		if batch.instance_count < total:
			batch.instance_count = total
		batch.visible_instance_count = total
		var index := 0
		for pose: Transform3D in poses:
			for local: Transform3D in source:
				batch.set_instance_transform(index, pose * local)
				batch.set_instance_custom_data(index, Color.WHITE)
				index += 1
	group.place(Vector3.ZERO, Basis.IDENTITY, CommandLayer.NEST_TINT_OK if key.y else CommandLayer.NEST_TINT_BAD)
