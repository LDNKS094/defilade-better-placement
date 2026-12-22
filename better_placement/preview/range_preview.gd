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
	if _bf_sampling != null and t == _bf_sampling._tool:
		return "" if _bf_sampling._bf_sample(at) else "NO ROOM"
	return super.ground_error(t, at, side)
"""

var _cursor := Vector2.INF
var _brush_kind := -1
var _grid := {}

# Keep exact answers by tool and team. _px also contains coarse provisional
# fills, so only _asked survives a tool switch.
var _answers := {}
var _angles

func _save_answers() -> void:
	if _tool >= 0:
		var coverage = _angles.values if _tool == Tool.FACTORY else null
		_answers[Vector2i(_tool, _team)] = [_key, _asked.duplicate(), coverage]

func _begin(t: int, side: int) -> void:
	_save_answers()
	if t == Tool.FACTORY and _angles == null:
		_angles = command._bf_placement._coverage.new(self, command._bf_placement)
	if _angles != null:
		_mat.set_shader_parameter("bp_factory", t == Tool.FACTORY)
	super._begin(t, side)

func _new_round(fresh: bool) -> void:
	var slot := Vector2i(_tool, _team)
	var saved: Array = _answers.get(slot, [])
	_answers.erase(slot)
	var changes: Array[Rect2] = []
	if _tool == Tool.FACTORY:
		changes = _angles.changes(_team)
		if not fresh and not changes.is_empty():
			_clear_regions(changes)
			_restart_walk()
			return
	super._new_round(fresh)
	if fresh and not saved.is_empty() and (saved[0] == _key or not changes.is_empty()):
		_asked = saved[1]
		if _tool == Tool.FACTORY:
			_angles.values = saved[2]
			_clear_regions(changes)
		_restore_pixels(_cells)
	elif _tool == Tool.FACTORY:
		_angles.values = PackedByteArray()
		_angles.values.resize(_n * _n)
		_dirty = true

func _clear_regions(regions: Array[Rect2]) -> void:
	for rect in regions:
		var lo := Vector2i(((rect.position - _origin) / CELL_M).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((rect.end - _origin) / CELL_M).ceil()).min(Vector2i(_n, _n))
		for j in range(lo.y, hi.y):
			for i in range(lo.x, hi.x):
				var k := j * _n + i
				_asked[k] = 0
				_px[k] = 0
				_angles.values[k] = 0
	_dirty = true

func _restore_pixels(boxes: Array) -> void:
	for box: Rect2i in boxes:
		for j in range(box.position.y, box.end.y):
			for i in range(box.position.x, box.end.x):
				var k := j * _n + i
				if _cand[k] != 0 and _asked[k] == 2:
					_px[k] = 255
	_dirty = true

func _extend(more: Array[Vector3]) -> void:
	var first := _cells.size()
	super._extend(more)
	_restore_pixels(_cells.slice(first))

func tick(delta: float) -> void:
	_warm = false
	var was_local := _cursor.is_finite()
	_cursor = Vector2.INF
	if command._bf_has_anchor() and command._bf_placement._direction != Vector3.ZERO:
		_active = false
		_fade = 0.0
		_push_fade()
	else:
		super.tick(delta)
	if not _active and was_local:
		_save_answers()
		_tool = -1
	_schedule_warm(delta)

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
			_key = _key_now()
			_new_round(false)
		elif _discs[0] != _disc():
			_move_region(_disc())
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

# Native free-stake FOB normally accumulates pointer discs along the drag.
func _cover_pointer() -> void:
	var at := _pointer().snapped(Vector2.ONE * CELL_M)
	if at.is_finite():
		var disc := Vector3(at.x, at.y, PTR_R)
		if _discs.is_empty() or _discs[0] != disc:
			_move_region(disc)

func _move_region(disc: Vector3) -> void:
	var old := _cells[0] if not _cells.is_empty() else Rect2i()
	_cells.clear()
	_discs.clear()
	_add_region(disc)
	_refresh_cand()
	for j in range(old.position.y, old.end.y):
		for i in range(old.position.x, old.end.x):
			var cell := j * _n + i
			if _cand[cell] == 0:
				_px[cell] = 0
	_restore_pixels(_cells)
	_restart_walk()

# Keep the shader clip rectangle paired with the last uploaded mask, including
# when a native rescan starts between a cursor move and the next upload.
func _push_bounds() -> void:
	if not _cursor.is_finite():
		super._push_bounds()

func _upload() -> void:
	if _tool == Tool.FACTORY:
		_angles.upload()
	super._upload()
	if _cursor.is_finite() or (_tool == Tool.FOB and _stake_free()):
		super._push_bounds()

func _key_now() -> int:
	if _tool == Tool.FACTORY:
		return _angles.cache_key(_team)
	var key := super._key_now()
	return hash([key, _brush_kind if _cursor.is_finite() else -1, game.trench.works.size(), game.arena.boxes.size()])

# Reuse the native idle queue and its per-slice budget. Never change player input.
var _warm := false
var _warm_timer := KEY_EVERY

func _schedule_warm(delta: float) -> void:
	if _active or _fade > 0.0 or command.build_mode or command.spectating or get_tree().paused:
		return
	_warm_timer -= delta
	if _warm_timer <= 0.0:
		_warm_timer = KEY_EVERY
		if not command.tool_available(Tool.FACTORY):
			return
		if _tool != Tool.FACTORY or command.team != _team:
			_warm = true
			return
		var key := _key_now()
		if key != _key:
			_key = key
			_new_round(false)
	_warm = _tool == Tool.FACTORY and _walking

func due() -> bool:
	return _warm or super.due()

func _warm_step() -> bool:
	if command.build_mode or get_tree().paused or game._idle_spent():
		return false
	if _n <= 0:
		_alloc()
	if _tool != Tool.FACTORY or _team != command.team:
		_begin(Tool.FACTORY, command.team)
	_active = true
	var worked := _sample_step(false)
	_active = false
	_warm = _walking
	return worked

func idle_step(paused := false) -> bool:
	if _warm:
		return _warm_step()
	if _tool != Tool.FACTORY and not _cursor.is_finite():
		return super.idle_step(paused)
	# Input can switch tools between tick() and the game's idle work.
	if not command.build_mode or command.tool != _tool or not is_instance_valid(command._bf_placement):
		return false
	return _sample_step(paused)

func _sample_step(paused: bool) -> bool:
	command._bf_sampling = self
	if _tool == Tool.FACTORY:
		game.set_meta("bp_facility_turn", _angles)
	var worked := super.idle_step(paused)
	if _tool == Tool.FACTORY:
		game.remove_meta("bp_facility_turn")
	command._bf_sampling = null
	return worked

func _bf_sample(at: Vector3) -> bool:
	if _tool == Tool.FACTORY:
		_dirty = true
		return _angles.query(at, self)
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
