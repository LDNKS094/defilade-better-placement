extends RefCounted

const Tool = CommandLayer.Tool

# Installed only for matches with model previews.
const COMMAND_PREVIEW := """
var _bf_grid_checks: Variant
var _bf_models := {}
var _bf_site_model: Node3D
var _bf_lines
var _bf_tint_trench := false

func setup(g: Node) -> void:
	super.setup(g)
	_bf_placement._preview.warm(self, _bf_placement._api)

func _can_place(cell: Vector2i) -> bool:
	if _bf_grid_checks == null:
		return super._can_place(cell)
	if not _bf_grid_checks.has(cell):
		_bf_grid_checks[cell] = _bf_grid_clear(cell)
	return _bf_grid_checks[cell]

func _refresh_ghost() -> void:
	if _bf_lines != null:
		_bf_lines.clear()
	if is_instance_valid(_bf_site_model):
		_bf_site_model.visible = false
		_bf_site_model = null
	# Reuse each cell across the native ghost and the model overlay only.
	if tool in [Tool.MINE, Tool.CWALL] and _bf_placing():
		_bf_grid_checks = {}
	super._refresh_ghost()
	_bf_draw_models()
	_bf_grid_checks = null

func _bf_draw_models() -> void:
	if not _bf_placing():
		return
	if tool in [Tool.CWALL, Tool.MINE] and _hover.x > -9000:
		_bf_line_preview().draw_grid(self)
		_ghost.mesh = null
	elif tool == Tool.TRENCH and _dragging and brush_active() and TrenchBrush.is_line(_brush_kind):
		_bf_line_preview().outline.path(_brush.get("dense", PackedVector2Array()),
				TrenchBrush.width_of(_brush_kind), _brush_keep, budget() >= _brush_cost)

func _bf_line_preview():
	if _bf_lines == null:
		_bf_lines = _bf_placement._preview.new_lines()
		_ghost.add_child(_bf_lines)
	return _bf_lines

var _bf_brush_at := Vector3.INF
var _bf_brush_wait := 0.0

func _brush_tick(delta: float) -> void:
	if not _bf_placing() or old_brush_pace or (tool != Tool.TRENCH and tool not in LINE_TOOLS):
		super._brush_tick(delta)
		return
	# Keep the native redraw cadence at rest and its work budget on long strokes.
	var at := _ground_under_mouse()
	_bf_brush_wait = maxf(0.0, _bf_brush_wait - delta) if _dragging else 0.0
	if at != _bf_brush_at and _bf_brush_wait <= 0.0:
		_brush_t = 0.0
	var redraw := _dragging and _brush_t <= delta
	var start := Time.get_ticks_usec() if redraw else 0
	super._brush_tick(delta)
	if redraw:
		_bf_brush_at = at
		_bf_brush_wait = float(Time.get_ticks_usec() - start) * 0.000001 * BRUSH_SHARE

func _ghost_brush(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if not _dragging:
		_bf_brush_at = _ground_under_mouse()
	_bf_tint_trench = tool == Tool.TRENCH and _bf_preview_active()
	super._ghost_brush(v, n, cl)
	# The idle cursor is a box, not a stroke segment. Leave snap markers untouched.
	if _bf_tint_trench and not _dragging and TrenchBrush.is_line(_brush_kind):
		for i in cl.size():
			var face := cl[i]
			for base: Color in [GRID_COL, GHOST_GAP]:
				var shade := face.v / base.v
				if Color(base * shade, face.a).is_equal_approx(face):
					var tint := NEST_TINT_OK if base == GRID_COL else NEST_TINT_BAD
					cl[i] = Color(tint * shade, face.a)
					break
	_bf_tint_trench = false

func _ghost_seg(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray,
		a: Vector2, b: Vector2, w: float, col: Color) -> void:
	if _bf_tint_trench:
		if col == GRID_COL:
			col = Color(NEST_TINT_OK, col.a)
		elif col in [GRID_BAD, GHOST_GAP, GHOST_ALONG]:
			col = Color(NEST_TINT_BAD, col.a)
	super._ghost_seg(v, n, cl, a, b, w, col)

func _ghost_line(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if tool == Tool.HESCO and _bf_preview_active() and not _erasing:
		# Keep native HescoLine instances. Replace only the generated ground mesh.
		super._ghost_line(PackedVector3Array(), PackedVector3Array(), PackedColorArray())
		_bf_line_preview().draw_path(self, v, n, cl, budget() >= _line_cost)
		return
	if not _bf_preview_active() or not _bf_placement._tools.uses_line(tool):
		super._ghost_line(v, n, cl)
		return
	_bf_line_preview().draw_line_tool(self, v, n, cl)

func _ghost_area(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	_bf_read_pit_preview = true
	super._ghost_area(v, n, cl)
	_bf_read_pit_preview = false
	if cl.is_empty() or not _bf_local_input():
		return
	var preview = _bf_placement._preview
	if _bf_placement._tools.uses_site(tool):
		_bf_site_model = preview.draw_site(self, _area_at(), cl[0], _bf_placement._api)
		if _bf_site_model != null:
			v.clear()
			n.clear()
			cl.clear()

func _bf_clear_models() -> void:
	if is_instance_valid(_bf_lines):
		_bf_lines.free()
		_bf_lines = null
	for model in _bf_models.values():
		model.free()
	_bf_models.clear()
"""

var _tools: GDScript
var _hull_size := Vector3.ZERO
var _hull_offset := Vector3.ZERO
var _model_script: GDScript
var _line_script: GDScript
var _model

func _init(tools: GDScript) -> void:
	_tools = tools

func command_methods(api) -> String:
	if _line_script == null:
		_line_script = api.load_script("preview/line_preview.gd")
		_model_script = api.load_script("preview/ghost.gd")
	return COMMAND_PREVIEW

func is_outline(node: WorkFootprint) -> bool:
	return _line_script != null and is_instance_of(node, _line_script.Outline)

func new_lines():
	return _line_script.new(_model_script)

func release(command: CommandLayer, tool: int) -> void:
	var refresh := tool >= 0
	if command.has_method("_bf_clear_models"):
		command._bf_clear_models()
		refresh = refresh or _tools.uses_site(command.tool) or _tools.uses_line(command.tool)
	if refresh:
		command._refresh_ghost()

func _model_tint(face: Color) -> Color:
	# _push_box shades RGB by the face normal. Match channel ratios to recover the state.
	for state: Color in [CommandLayer.AREA_OK, CommandLayer.AREA_NEAR, CommandLayer.AREA_ENEMY, CommandLayer.AREA_BAD]:
		var shaded := state * (face.v / state.v)
		if Color(shaded, face.a).is_equal_approx(face):
			var tint := CommandLayer.NEST_TINT_OK if state == CommandLayer.AREA_OK else state
			return Color(tint, face.a)
	return face

func warm(command: Node, api) -> void:
	for tool in CommandLayer.Tool.values():
		if tool in [Tool.OUTPOST, Tool.SANDBAGS] or not (_tools.rotates(tool) or _tools.uses_site(tool)):
			continue
		if command.tool_available(tool):
			_model_for(command, tool, api)
			if tool in [Tool.DUMP, Tool.SHAFT]:
				_model_for(command, tool, api, true)

func _model_for(command: Node, tool: int, api, in_trench := false, posts := PackedVector3Array()):
	var models: Dictionary = command._bf_models
	var key := Vector3i(command.team, tool, int(in_trench))
	if tool == Tool.SANDBAGS and models.has(key) and models[key].posts != posts:
		models[key].free()
		models.erase(key)
	if not models.has(key):
		var model = _model_script.new()
		model.visible = false
		command._ghost.add_child(model)
		model.build(command, tool, api, in_trench, posts)
		models[key] = model
	return models[key]

# Only replace the native area when the game has resolved an actual site.
func draw_site(command: CommandLayer, at: Vector3, tone: Color, api) -> Node3D:
	var tool := int(command.tool)
	var game = command.game
	var orientation := Basis.IDENTITY
	var in_trench := false
	var posts := PackedVector3Array()
	match tool:
		Tool.DOCKS:
			var site := DocksVisual.site_for(game, at)
			if not site.has("at"):
				return null
			at = site.at
			orientation = site.basis
		Tool.SANDBAGS:
			var bags = TrenchNet.PARAPET_SCRIPT
			posts = bags.pack(bags.fit(game, at))
			if posts.is_empty():
				return null
			# The native builder already positions each segment in world space.
			at = Vector3.ZERO
		Tool.SHAFT:
			var site := TunnelEntrance.trench_site(game, at, command.team)
			if site.is_empty():
				var cell := TunnelEntrance.site_cell(game, at, command.team)
				if cell == TrenchNet.NONE:
					return null
				at = command.trench.centre_of(cell)
				at.y = 0.0
			elif site.has("why"):
				return null
			else:
				in_trench = true
				at = site.at
				at.y = -TrenchNet.DEPTH + TunnelEntrance.TRENCH_SILL
				orientation = Basis.looking_at(site.toward, Vector3.UP)
		_:
			var anchor: Dictionary
			in_trench = tool == Tool.DUMP and not command._dump_below(at)
			if in_trench:
				if not command.trench.contains_point(at):
					return null
				anchor = command.trench.dump_anchor(at, command.team)
				at = anchor.at
			else:
				var tunnels: TunnelNet = game.tunnels
				if not game.view_below or tunnels == null:
					return null
				var cell := tunnels.cell_of(at)
				if not tunnels.has(cell):
					return null
				anchor = tunnels.fixture_anchor(cell)
				var centred := tool >= Tool.TRAP_PUNJI and tool <= Tool.TRAP_DEADFALL
				at = tunnels.centre_of(cell) if centred else anchor.at
			orientation = Basis(Vector3.UP, Vector3.RIGHT.signed_angle_to(anchor.dir, Vector3.UP))
	var model = _model_for(command, tool, api, in_trench, posts)
	model.place(at, orientation, _model_tint(tone))
	return model

func clear() -> void:
	if is_instance_valid(_model):
		_model.visible = false
	_model = null

func select_tool(command: Node, tool: int, api) -> void:
	_hull_size = Vector3.ZERO
	_hull_offset = Vector3.ZERO
	if tool < 0 or command.has_method("_bf_clear_models"):
		return
	var kind: int = _tools.facility_kind(tool)
	if kind < 0 or kind == Facility.Kind.HELIPAD:
		return
	var sample := Facility.new()
	sample.kind = kind
	_hull_size = sample.hull_size()
	_hull_offset = sample.call("_hull_at")
	sample.free()
	if _hull_size.x <= 0.0 or _hull_size.z <= 0.0:
		api.log_error("Invalid preview hull tool=%d size=%s" % [tool, _hull_size])

func draw(placement: Node, at: Vector3, held: bool, axis: Vector3, arrow: Vector3) -> void:
	var command: Node = placement._command
	var tool: int = placement._tool
	var ghost: MeshInstance3D = command.get("_ghost")
	if not at.is_finite() or not is_instance_valid(ghost) or not ghost.is_visible_in_tree():
		clear()
		return
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colours := PackedColorArray()
	# The second mesh pass must not process the drag again or add a second arrow.
	var dragging: bool = command._dragging
	command._dragging = false
	command.call("_ghost_area", vertices, normals, colours)
	command._dragging = dragging
	if vertices.is_empty():
		ghost.mesh = null
		clear()
		return
	if tool == Tool.OUTPOST:
		if held:
			_tint_outpost(command, vertices, colours, at)
	else:
		var tone: Color
		var reach: float
		if command.has_method("_bf_clear_models"):
			tone = colours[0]
			var next = _model_for(command, tool, placement._api)
			if next != _model:
				clear()
				_model = next
			reach = _draw_model(command, tool, at, axis, vertices, normals, colours) + 1.0
		else:
			reach = _rotate_preview(command, tool, vertices, normals, colours, at, axis) + 0.6
			tone = colours[0]
		if arrow != Vector3.ZERO:
			_add_arrow(command, vertices, normals, colours, at, arrow, held, reach, tone)
		if vertices.is_empty():
			ghost.mesh = null
			return
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colours
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	ghost.mesh = mesh

func _draw_model(command: Node, tool: int, at: Vector3, axis: Vector3,
		v: PackedVector3Array, n: PackedVector3Array, c: PackedColorArray) -> float:
	var orientation := Basis(Vector3.UP, atan2(axis.x, axis.z))
	_model.place(at, orientation, _model_tint(c[0]))
	v.clear()
	n.clear()
	c.clear()
	if _tools.is_base(tool):
		command.call("_ghost_spacing", v, n, c)
	var front: float = _model.footprint_front
	if front == 0.0:
		front = float(command._area_pad()) * 0.5
	return maxf(front, _model.front_extent)

func _tint_outpost(command: Node, vertices: PackedVector3Array, colours: PackedColorArray, at: Vector3) -> void:
	var gold: Color = command.call("_men_gold")
	var tone := colours[0]
	for index in colours.size():
		var colour := colours[index]
		if not Color(colour, 1.0).is_equal_approx(Color(gold, 1.0)):
			continue
		if vertices[index].distance_to(at) < 17.0:
			colours[index] = Color(tone, colour.a)

func _rotate_preview(command: Node, tool: int, vertices: PackedVector3Array, normals: PackedVector3Array,
		colours: PackedColorArray, at: Vector3, axis: Vector3) -> float:
	var radius := float(command.call("_area_pad")) * 0.5
	if tool == Tool.TANKPIT:
		return radius + TankPit.BERM_T
	var orientation := Basis(Vector3.UP, atan2(axis.x, axis.z))
	if _tools.is_base(tool):
		_draw_base_preview(command, vertices, normals, colours, at, orientation, radius * 2.0)
		return radius
	if _hull_size != Vector3.ZERO:
		var tone := colours[0]
		var centre := at + orientation * _hull_offset
		vertices.clear()
		normals.clear()
		colours.clear()
		command.get("trench").call("_push_box", vertices, normals, colours,
			Vector3(centre.x, 0.1, centre.z), Vector3(_hull_size.x, 0.1, _hull_size.z), tone, orientation)
		return _hull_offset.z + _hull_size.z * 0.5
	for index in vertices.size():
		var relative := vertices[index] - at
		vertices[index] = at + orientation * relative
		normals[index] = orientation * normals[index]
	return radius

func _draw_base_preview(command: Node, vertices: PackedVector3Array, normals: PackedVector3Array,
		colours: PackedColorArray, at: Vector3, orientation: Basis, pad: float) -> void:
	var tone := colours[0]
	vertices.clear()
	normals.clear()
	colours.clear()
	var grid: Node = command.get("trench")
	grid.call("_push_box", vertices, normals, colours, Vector3(at.x, 0.1, at.z),
		Vector3(pad, 0.1, pad), tone, orientation)
	command.call("_ghost_spacing", vertices, normals, colours)
	var thickness := float(TrenchNet.CELL) * 0.9
	var length := float(Fob.RING_CELLS) * float(TrenchNet.CELL) - thickness
	var centre := Vector3(at.x, 0.12, at.z)
	var tint := Color(tone, tone.a * 0.55)
	for side in [-1.0, 1.0]:
		var offset: float = side * length * 0.5
		grid.call("_push_box", vertices, normals, colours, centre + orientation.z * offset,
			Vector3(length, 0.12, thickness), tint, orientation)
		grid.call("_push_box", vertices, normals, colours, centre + orientation.x * offset,
			Vector3(thickness, 0.12, length), tint, orientation)

func _add_arrow(command: Node, vertices: PackedVector3Array, normals: PackedVector3Array,
		colours: PackedColorArray, at: Vector3, axis: Vector3, held: bool, radius: float, tone: Color) -> void:
	var ink := Color(tone, 0.95 if held else 0.6)
	var tail := at + axis * radius + Vector3.UP * 0.14
	var tip := tail + axis * (6.0 if held else 3.8)
	var width := 0.62 if held else 0.46
	var wing := -axis * (2.9 if held else 2.3)
	var grid: Node = command.get("trench")
	for endpoint: Vector3 in [tail, tip + wing.rotated(Vector3.UP, deg_to_rad(34.0)),
			tip + wing.rotated(Vector3.UP, deg_to_rad(-34.0))]:
		var segment := tip - endpoint
		grid.call("_push_box", vertices, normals, colours, (endpoint + tip) * 0.5,
			Vector3(width, 0.06, segment.length()), ink, Basis(Vector3.UP, atan2(segment.x, segment.z)))
