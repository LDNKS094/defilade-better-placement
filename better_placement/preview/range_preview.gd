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
	if _bf_sampling != null and t == _bf_sampling._tool and _bf_sampling._custom_sample():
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
var _ranges

func _save_answers() -> void:
	if _tool >= 0 and _tool not in _ranges.QUICK:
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
	if _managed(_tool):
		if not _warm_started and (not fresh or saved.is_empty() or saved[0] != _key):
			_ranges.warmed.erase(slot)
		changes = _ranges.changes(slot)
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
				if _tool == Tool.FACTORY:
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
	if _ranges == null:
		_ranges = command._bf_placement._range_cache.new()
	if _warm_tool >= 0 and (command.build_mode or command.spectating or get_tree().paused
			or (_warm_started and command.team != _team)):
		_finish_warm(false)
	if _tool == Tool.OUTPOST and command.tool == _tool and _ranges.picked_id(command) != _ranges.selected:
		_key_t = 0.0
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
	if _warm_started:
		var discs: Array[Vector3] = _ranges.warm_regions(_tool, _warm_centre, PTR_R + RADIUS_M if _tool == Tool.FOB else RADIUS_M * 2.0)
		if not discs.is_empty() or _tool == Tool.OUTPOST:
			return discs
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
	if _warm_started:
		_dirty = false
		return
	if _tool == Tool.FACTORY:
		_angles.upload()
	super._upload()
	if _cursor.is_finite() or (_tool == Tool.FOB and _stake_free()):
		super._push_bounds()

func _managed(t: int) -> bool:
	return t in _ranges.BASE or t in _ranges.FOLLOW

func _key_now() -> int:
	if _managed(_tool):
		_ranges.capture(command, _tool)
		return _ranges.key(_tool)
	var key := super._key_now()
	return hash([key, _brush_kind if _cursor.is_finite() else -1, game.trench.works.size(), game.arena.boxes.size()])

# Share the native walker only while it has no visible work. Re-entering
# build mode saves the partial answers and starts the player's own regions.
var _warm_tool := -1
var _warm_started := false
var _warm_timer := KEY_EVERY
var _warm_centre := Vector2.ZERO
var _warm_signature := 0

func _finish_warm(complete: bool) -> void:
	if _warm_started:
		if complete:
			_ranges.warmed[Vector2i(_tool, _team)] = _warm_signature
		_save_answers()
		_tool = -1
		_walking = false
	_warm_started = false
	_warm_tool = -1

func _schedule_warm(delta: float) -> void:
	if _warm_tool >= 0 or _active or _fade > 0.0 or command.build_mode or command.spectating or get_tree().paused:
		return
	_warm_timer -= delta
	if _warm_timer > 0.0:
		return
	_warm_timer = KEY_EVERY
	var cam: Camera3D = game.camera
	var eye := cam.global_position
	var back := cam.global_basis.z
	var focus := eye - back * (eye.y / back.y)
	_warm_centre = Vector2(focus.x, focus.z).snapped(Vector2.ONE * RADIUS_M)
	var men := _merge(game.supply.stakers(command.team), (MEN_PAD - 0.5) * 0.7) if not _stake_free() else PackedVector2Array()
	_warm_tool = _ranges.next_tool(command, _warm_centre, men)

func due() -> bool:
	return _warm_tool >= 0 or super.due()

func _warm_step() -> bool:
	if command.build_mode or get_tree().paused or game._idle_spent():
		return false
	if not _warm_started:
		if _n <= 0:
			_alloc()
		_warm_started = true
		_begin(_warm_tool, command.team)
		var men := _men_centres() if _tool == Tool.FOB and not _stake_free() else PackedVector2Array()
		_warm_signature = _ranges.signature(_tool, _key, _warm_centre, men)
		if game._idle_spent():
			return true
	_active = true
	var worked := _sample_step(false)
	_active = false
	if not _walking:
		_finish_warm(true)
	return worked

func idle_step(paused := false) -> bool:
	if _warm_tool >= 0:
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

func _custom_sample() -> bool:
	return _cursor.is_finite() or _tool in [Tool.FACTORY, Tool.TANKPIT, Tool.OUTPOST]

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
	if _tool == Tool.OUTPOST:
		return _ranges.outpost_clear(c, at)
	if c.area_tool():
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
