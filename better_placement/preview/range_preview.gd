extends BuildMask

const Tool = CommandLayer.Tool
const RADIUS_M := 40.0

# Installed on CommandLayer only for matches with cursor ranges.
const COMMAND_RANGE := """
var _bf_sampling: BuildMask

func mask_tool() -> int:
	var native := super.mask_tool()
	if native >= 0 or spectating or not _bf_placing():
		return native
	if build_mask == null or not build_mask.has_method("_bf_locate") or game.view_below:
		return -1
	return tool if _bf_placement._tools.cursor_range(tool) and build_mask._bf_locate() else -1

func ground_error(t: int, at: Vector3, side: int) -> String:
	# Only redirect the mask's idle samples. Placement and native zones use the original query.
	if _bf_sampling != null and t == tool:
		return "" if _bf_sampling._bf_sample(at) else "NO ROOM"
	return super.ground_error(t, at, side)
"""

var _cursor := Vector2.INF
var _brush_kind := -1
var _grid := {}

func tick(delta: float) -> void:
	var was_local := _cursor.is_finite()
	_cursor = Vector2.INF
	super.tick(delta)
	if not _active and was_local:
		_tool = -1

func _bf_locate() -> bool:
	var c: CommandLayer = command
	var p := c._area_at() if c.area_tool() else c._ground_under_mouse()
	if c._nest_tool():
		# The native ghost has already resolved the lip, including rejected snaps.
		if not c._nest_site.is_empty():
			return false
		if c._dragging:
			p = c.trench.centre_of(c._from)
	if not p.is_finite():
		return false
	_cursor = Vector2(p.x, p.z).snapped(Vector2.ONE * CELL_M)
	# Update before the paused mask can sample. BuildMask starts new tools itself.
	var kind := c._brush_kind if c.tool == Tool.TRENCH else -1
	var changed := kind != _brush_kind
	_brush_kind = kind
	if _active and c.tool == _tool and c.team == _team:
		if changed:
			_new_round(false)
		elif _discs[0] != _disc():
			_move_region()
	return true

func _disc() -> Vector3:
	return Vector3(_cursor.x, _cursor.y, RADIUS_M)

func _regions() -> Array[Vector3]:
	if _cursor.is_finite():
		return [_disc()]
	return super._regions()

func _restart_walk() -> void:
	_grid.clear()
	super._restart_walk()

func _move_region() -> void:
	var old := _cells[0]
	_cells.clear()
	_discs.clear()
	_add_region(_disc())
	_refresh_cand()
	for j in range(old.position.y, old.end.y):
		for i in range(old.position.x, old.end.x):
			var cell := j * _n + i
			if _cand[cell] == 0:
				_asked[cell] = 0
				_px[cell] = 0
	_dirty = true
	_restart_walk()

# Keep the shader clip rectangle paired with the last uploaded mask, including
# when a native rescan starts between a cursor move and the next upload.
func _push_bounds() -> void:
	if not _cursor.is_finite():
		super._push_bounds()

func _upload() -> void:
	super._upload()
	if _cursor.is_finite():
		super._push_bounds()

func _key_now() -> int:
	var key := super._key_now()
	if not _cursor.is_finite():
		return key
	return hash([key, game.trench.works.size(), game.arena.boxes.size()])

func idle_step(paused := false) -> bool:
	if not _cursor.is_finite():
		return super.idle_step(paused)
	# Input can switch tools between tick() and the game's idle work.
	if not command.build_mode or command.tool != _tool or not is_instance_valid(command._bf_placement):
		return false
	command._bf_sampling = self
	var worked := super.idle_step(paused)
	command._bf_sampling = null
	return worked

func _bf_sample(at: Vector3) -> bool:
	var c: CommandLayer = command
	var p := Vector2(at.x, at.z)
	if _tool in [Tool.MINE, Tool.CWALL, Tool.HMG]:
		var cell := c.trench.cell_of(at)
		if not _grid.has(cell):
			if _tool == Tool.HMG:
				_grid[cell] = c._can_place(cell) and c._open_nest_ok(cell)
			else:
				_grid[cell] = c._bf_grid_clear(cell)
		return _grid[cell]
	if _tool == Tool.TANKPIT:
		return _pit_clear(at)
	if c.area_tool():
		if _tool == Tool.OUTPOST:
			at = c.op_place().snap(at)
		return c._area_error(at) in ["", "NOT ENOUGH SUPPLY"]

	# Check ground only. The live stroke still owns its path, overlaps and cost.
	if c.brush_active():
		if not TrenchBrush.is_line(_brush_kind):
			return c._stamp_ok(c._stamp_at(p))
		var flags := TrenchBrush.check_line(PackedVector2Array([p]), _brush_kind,
				c.trench, c.trench.runs, c.trench.half)
		return flags[0] == TrenchBrush.Bad.OK
	if c.line_tool_active():
		var handler = c.trench.line_handler(c._line_job())
		if _tool == Tool.TANKTRAP:
			return handler._ground_ok(p, PackedVector3Array(), 0, PackedByteArray())
		return handler.check(PackedVector2Array([p]), c.team)[0] == 0
	return c._can_place(c.trench.cell_of(at))

# Each candidate keeps its automatic heading while the live ghost turns.
func _pit_clear(at: Vector3) -> bool:
	var arena: Arena = game.arena
	var trench: TrenchNet = game.trench
	if absf(at.x) > arena.half - 6.0 or absf(at.z) > arena.half - 6.0:
		return false
	var yaw := TankPit._yaw_for(game, at, _team)
	var dims := TankPit.dims_for(_team, game)
	var foot := TankPit.footprint(at, yaw, dims)
	var rect := foot.grow(1.0)
	var mid := Vector3(rect.get_center().x, 0, rect.get_center().y)
	var radius := maxf(rect.size.x, rect.size.y) * 0.5
	if not CapturePoints.ground_error(game, mid, radius).is_empty():
		return false
	if not arena.ground_free(foot.grow(0.25) if TankPit.easy_place else rect, 0):
		return false
	var way = arena.get("way")
	if way != null and way.live():
		if TankPit.easy_place:
			var hw := minf(foot.size.x, foot.size.y) * 0.5 + 0.6
			var a := foot.position + Vector2.ONE * hw
			var b := foot.end - Vector2.ONE * hw
			var steps := maxi(1, ceili(a.distance_to(b) / 3.0))
			for i in steps + 1:
				if way.covers(a.lerp(b, float(i) / steps), hw):
					return false
		elif way.covers(Vector2(at.x, at.z), radius):
			return false
	if trench.on_carve(at):
		return false
	for pit: TankPit in game.pits:
		if is_instance_valid(pit) and pit.carve.grow(0.5 if TankPit.easy_place else 2.0).intersects(rect):
			return false
	var live := rect.grow(-0.5)
	for id in arena._near_boxes(mid, radius, arena.boxes.size()):
		var box: Dictionary = arena.boxes[id]
		if box.dead:
			continue
		var size := Vector2(box.size.x, box.size.z)
		if live.intersects(Rect2(Vector2(box.center.x, box.center.z) - size * 0.5, size)):
			return false
	# Use facility clearance for the mask. The live pit check also tests excavation cells.
	return not (SupplyNet.trench_rule_on and game.supply._on_trench(rect))
