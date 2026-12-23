extends BuildMask

const Tool = CommandLayer.Tool
const RADIUS_M := 54.0
const BUFFER_M := 8.0
const RECENTER_M := 4.0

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
		return "" if _bf_sampling._sampling.query(_bf_sampling, at) else "NO ROOM"
	return super.ground_error(t, at, side)
"""

var _cursor := Vector2.INF
var _inner_pass := false
var _has_outer := false
var _brush_kind := -1
var _angles
var _ranges
var _scheduler
var _sampling

# Keep the native mask, contour and glow. Fade the final opacity in world space.
func _alloc() -> void:
	super._alloc()
	var material := _mat as ShaderMaterial
	var shader := Shader.new()
	var code := material.shader.code.replace("void fragment() {", """uniform vec3 bp_circle = vec3(0.0);
uniform float bp_feather = 20.0;
uniform sampler2D bp_coverage : filter_linear, repeat_disable;
uniform bool bp_factory = false;
void fragment() {""")
	shader.code = code.replace("ALBEDO = tint;", """ALBEDO = tint;
	if (bp_circle.z > 0.0) {
		float remaining = bp_circle.z - distance(world.xz, bp_circle.xy);
		a *= smoothstep(0.0, bp_feather, remaining);
	}
	if (bp_factory) {
		float fraction = texture(bp_coverage, uv).r;
		ALBEDO *= mix(0.30, 1.0, fraction);
	}""")
	material.shader = shader

func _save_answers() -> void:
	_ranges.save(Vector2i(_tool, _team), _key, _asked, _angles.values if _tool == Tool.FACTORY else null)

func _begin(t: int, side: int) -> void:
	_save_answers()
	if RenderingServer.frame_pre_draw.is_connected(_publish_move):
		RenderingServer.frame_pre_draw.disconnect(_publish_move)
	_mat.set_shader_parameter("bp_circle", Vector3.ZERO)
	_mat.set_shader_parameter("bp_feather", 30.0 if t == Tool.FOB else 20.0)
	if t == Tool.FACTORY and _angles == null:
		_angles = command._bf_placement._coverage.new(self, command._bf_placement)
	if _angles != null:
		_mat.set_shader_parameter("bp_factory", t == Tool.FACTORY)
	super._begin(t, side)

func _new_round(fresh: bool) -> void:
	var slot := Vector2i(_tool, _team)
	var saved: Array = _ranges.answers.get(slot, [])
	_ranges.answers.erase(slot)
	var changes: Array[Rect2] = []
	if _managed(_tool):
		if not _scheduler.started and (not fresh or saved.is_empty() or saved[0] != _key):
			_scheduler.invalidate(slot)
		changes = _ranges.changes(slot)
		if not fresh or saved.is_empty() or saved[0] != _key:
			_scheduler.reset_tiles(slot, changes)
		if not fresh and not changes.is_empty():
			_clear_regions(changes)
			_restore_pixels(_cells)
			_restart_walk()
			return
	super._new_round(fresh)
	if fresh and not saved.is_empty() and (saved[0] == _key or not changes.is_empty()):
		_asked = saved[1]
		if _tool == Tool.FACTORY:
			_angles.values = saved[2]
		_clear_regions(changes)
		_restore_pixels(_cells)
	elif not _scheduler.started and _cursor_range():
		# A cold scan has no anchors yet. Keep provisional green out of _asked.
		_px = _cand.duplicate()
		_dirty = true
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
	if _scheduler.started:
		return
	var fill_unknown := _cursor_range()
	for box: Rect2i in boxes:
		for j in range(box.position.y, box.end.y):
			for i in range(box.position.x, box.end.x):
				var k := j * _n + i
				if _cand[k] == 0:
					continue
				var answer := _asked[k]
				# Invert BuildMask._ask's half-open paint square, finest first.
				if answer == 0:
					answer = _anchor_answer((i + 1) & ~1, (j + 1) & ~1)
					if answer == 0:
						answer = _anchor_answer((i + 2) & ~3, (j + 2) & ~3)
				_px[k] = 255 if answer == 2 or (answer == 0 and fill_unknown) else 0
	_dirty = true

func _anchor_answer(i: int, j: int) -> int:
	if i >= _n or j >= _n:
		return 0
	var k := j * _n + i
	return _asked[k] if _cand[k] != 0 else 0

func _extend(more: Array[Vector3]) -> void:
	var first := _cells.size()
	super._extend(more)
	_restore_pixels(_cells.slice(first))

func tick(delta: float) -> void:
	if _ranges == null:
		var bp = command._bf_placement
		_ranges = bp._range_cache.new()
		_sampling = bp._sampling.new()
		_scheduler = bp._scheduler.new(self, _ranges)
	_scheduler.interrupt(command)
	if _tool == Tool.OUTPOST and command.tool == _tool and _ranges.picked_id(command) != _ranges.selected:
		_key_t = 0.0
	var was_local := _cursor.is_finite()
	_cursor = Vector2.INF
	if command._bf_has_anchor() and command._bf_placement._direction != Vector3.ZERO:
		_active = false
		_fade = 0.0
		_push_fade()
	else:
		# BuildMask shares the staker timer with the free FOB pointer.
		if command.tool == Tool.FOB and _stake_free():
			_men_t = 0.0
		super.tick(delta)
	if not _active and was_local:
		_save_answers()
		_tool = -1
	_scheduler.schedule(command, delta)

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
	_cursor = Vector2(p.x, p.z)
	# Update before the paused mask can sample. BuildMask starts new tools itself.
	var kind := c._brush_kind if c.tool == Tool.TRENCH else -1
	var changed := kind != _brush_kind
	_brush_kind = kind
	if _active and c.tool == _tool and c.team == _team:
		if changed:
			_key = _key_now()
			_new_round(false)
		else:
			_follow(_disc())
	return true

func _disc() -> Vector3:
	var radius := PTR_R if _tool == Tool.FOB else RADIUS_M
	return Vector3(_cursor.x, _cursor.y, radius)

func _sample_disc(view: Vector3) -> Vector3:
	var centre := Vector2(view.x, view.y).snapped(Vector2.ONE * CELL_M)
	return Vector3(centre.x, centre.y, view.z + BUFFER_M)

func _follow(view: Vector3) -> void:
	_mat.set_shader_parameter("bp_circle", view)
	if not _discs.is_empty():
		var d := _discs[0]
		if Vector2(d.x - view.x, d.y - view.y).length_squared() <= RECENTER_M * RECENTER_M:
			return
	_move_region(_sample_disc(view))

func _regions() -> Array[Vector3]:
	if _scheduler.started:
		if _scheduler.global_job(_tool):
			return []
		var discs: Array[Vector3] = _scheduler.regions()
		if not discs.is_empty() or _tool == Tool.OUTPOST:
			return discs
	elif _cursor.is_finite():
		var view := _disc()
		_mat.set_shader_parameter("bp_circle", view)
		return [_sample_disc(view)]
	elif _tool == Tool.FOB and _stake_free():
		var at := _pointer()
		if at.is_finite():
			var view := Vector3(at.x, at.y, PTR_R)
			_mat.set_shader_parameter("bp_circle", view)
			return [_sample_disc(view)]
		return []
	return super._regions()

func _cursor_range() -> bool:
	return _cursor.is_finite() or (_tool == Tool.FOB and _stake_free())

func _restart_walk() -> void:
	_sampling._grid.clear()
	super._restart_walk()
	_inner_pass = _walking and not _scheduler.started and _cursor_range()
	_has_outer = false

# Defer unknown fringe cells until the inner disc has finished all native strides.
# Staker-limited FOB warm-up uses the native walker. It needs answers only.
func _ask(cell: int) -> void:
	if _scheduler.houses != null:
		_asked[cell] = _scheduler.houses.sample(self, cell)
	else:
		super._ask(cell)

func _next_cell() -> int:
	if _scheduler.houses != null and _scheduler.houses.pending >= 0:
		return _scheduler.houses.pending
	var k := super._next_cell()
	if not _inner_pass:
		return k
	var d := _discs[0]
	var radius := d.z - BUFFER_M + RECENTER_M
	while k >= 0:
		var offset := _origin + (Vector2(k % _n, k / _n) + Vector2.ONE * 0.5) * CELL_M - Vector2(d.x, d.y)
		if offset.length_squared() <= radius * radius:
			return k
		_has_outer = true
		k = super._next_cell()
	_inner_pass = false
	if not _has_outer:
		return -1
	super._restart_walk()
	return super._next_cell()

func _cover_pointer() -> void:
	var at := _pointer()
	if at.is_finite():
		_follow(Vector3(at.x, at.y, PTR_R))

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
	_upload()

func _publish_move() -> void:
	RenderingServer.frame_pre_draw.disconnect(_publish_move)
	super._upload()
	super._push_bounds()

# Keep the shader clip rectangle paired with the last uploaded mask, including
# when a native rescan starts between a cursor move and the next upload.
func _push_bounds() -> void:
	if not _cursor.is_finite():
		super._push_bounds()

func _upload() -> void:
	if _scheduler.started:
		_dirty = false
		return
	# Coalesce movement and native idle uploads, regardless of which runs first.
	if _cursor_range():
		if not RenderingServer.frame_pre_draw.is_connected(_publish_move):
			RenderingServer.frame_pre_draw.connect(_publish_move)
		return
	if _tool == Tool.FACTORY:
		_angles.upload()
	super._upload()

func _managed(t: int) -> bool:
	return t in _ranges.BASE or t in _ranges.FOLLOW

func _key_now() -> int:
	if _managed(_tool):
		_ranges.capture(command, _tool)
		return _ranges.key(_tool)
	var key := super._key_now()
	return hash([key, _brush_kind if _cursor.is_finite() else -1, game.trench.works.size(), _ranges.obstacle_key(game.arena)])

func due() -> bool:
	return (_scheduler != null and _scheduler.tool >= 0) or super.due()

func idle_step(paused := false) -> bool:
	if _scheduler.tool >= 0:
		return _scheduler.step(command)
	if _tool != Tool.FACTORY and not _cursor.is_finite():
		return super.idle_step(paused)
	# Input can switch tools between tick() and the game's idle work.
	if not command.build_mode or command.tool != _tool or command.team != _team or not is_instance_valid(command._bf_placement):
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
