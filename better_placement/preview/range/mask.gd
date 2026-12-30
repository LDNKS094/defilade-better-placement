extends BuildMask

const Tool = CommandLayer.Tool
const RADIUS_M := 54.0
const BUFFER_M := 8.0
const RECENTER_M := 4.0
# While a large visible window owns the frame, reserve headroom below 4 ms
# for dispatch and texture upload. Background work keeps the native budget.
const VISIBLE_US := 3500

# Four linear reads per sample. Keep the original 2 m kernel on the base grid.
const FILTER := """
uniform sampler2D bp_detail : filter_linear, repeat_disable;
uniform vec3 bp_grid = vec3(0.0);
float bp_filter(sampler2D field, vec2 uv, float step_size, bool detail) {
	vec2 f = fract(uv / step_size - 0.5);
	vec2 l = (1.0 - f) * (1.0 - f);
	vec2 r = f * f;
	l = detail ? l * (1.0 - f) / 6.0 : l * l * 0.125;
	r = detail ? r * f / 6.0 : r * r * 0.125;
	vec2 w = f + l - r;
	vec2 lo = uv - (f + l / (1.0 - w)) * step_size;
	vec2 hi = uv + (1.0 - f + r / w) * step_size;
	return mix(mix(texture(field, lo).r, texture(field, vec2(hi.x, lo.y)).r, w.x),
			mix(texture(field, vec2(lo.x, hi.y)).r, texture(field, hi).r, w.x), w.y);
}
// Keep a minimum 3x3 average even where opposing edges cancel,
// so single-cell tips taper off instead of forming bright spurs.
float bp_smooth_edge(vec2 p, float pixel) {
	float center = bp_filter(bp_detail, p, pixel, true);
	if (center <= 0.0 || center >= 1.0) { return center; }
	float sum = center;
	vec2 gradient = vec2(0.0);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			if (x == 0 && y == 0) { continue; }
			vec2 delta = vec2(float(x), float(y));
			float v = bp_filter(bp_detail, p + delta * pixel, pixel, true);
			sum += v;
			gradient += delta * v;
		}
	}
	gradient /= 3.0;
	float blend = smoothstep(0.0, 0.5, dot(gradient, gradient));
	return mix(center, sum / 9.0, mix(0.55, 1.0, blend));
}
float bp_mask_at(vec2 uv) {
	if (bp_grid.z == 0.0) { return bp_filter(mask, uv, texel, false); }
	vec2 p = ((uv / texel - bp_grid.xy) * 2.0 - 0.5) / bp_grid.z;
	if (any(lessThan(p, vec2(0.0))) || any(greaterThan(p, vec2(1.0)))) { return 0.0; }
	return bp_smooth_edge(p, 1.0 / bp_grid.z);
}
"""

# Installed on CommandLayer only for matches with cursor ranges.
const COMMAND_RANGE := """
var _bf_sampling: BuildMask
var _bf_range_fade: bool

func mask_tool() -> int:
	# Native FOB selection checks the erase flag even after the drag ends.
	var released := tool == Tool.FOB and _erasing and not _dragging and _bf_placing()
	if released:
		_erasing = false
	var native := super.mask_tool()
	if released:
		_erasing = true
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
var _cursor_t := 0.0
var _brush_kind := -1
var _angles
var _ranges
var _scheduler
var _shared_tool := -1
var _background := false
var _idle_frame := -1
var _range_us := 0
var _background_frame := -1
var _background_next := 0
var _sampling
var _nest
var _quick := false
var _facility_extension := false
var _published := Vector2.INF
var _detail
var _next_circle := Vector3.ZERO
var _project_move := false
var _round_slot := Vector2i(-1, -1)
var _round_key := 0
var _round_outpost_selection := 0
var _visible_atlas
var _trench_update
var _visible_houses

func _alloc() -> void:
	if _background:
		# Only the scene mask owns a render pass.
		var half := float(game.arena.half) + 8.0
		_origin = -Vector2.ONE * half
		_n = clampi(ceili(2.0 * half / CELL_M), 64, 1024)
		_cand_img = Image.create_empty(_n, _n, false, Image.FORMAT_R8)
		_asked.resize(_n * _n)
		_px.resize(_n * _n)
		_mat = ShaderMaterial.new()
		return
	super._alloc()
	var material := _mat as ShaderMaterial
	if not command._bf_range_fade:
		command._bf_placement._vanilla_fixes.RampMask.apply(material, Shader.new(), material.shader.code)
		return
	var shader := Shader.new()
	var code := material.shader.code.replace("void fragment() {", FILTER + """uniform vec3 bp_circle = vec3(0.0);
uniform float bp_feather = 20.0;
void fragment() {""")
	code = code.replace("float m = mask_at(uv);", "float m = bp_mask_at(uv);")
	code = code.replace("ALBEDO = tint;", """ALBEDO = tint;
	if (bp_circle.z > 0.0) {
		float remaining = bp_circle.z - distance(world.xz, bp_circle.xy);
		a *= smoothstep(0.0, bp_feather, remaining);
	}""")
	command._bf_placement._vanilla_fixes.RampMask.apply(material, shader, code)
	material.set_shader_parameter("bp_feather", 20.0)
	material.set_shader_parameter("bp_grid", Vector3.ZERO)

func _save_answers() -> void:
	_trench_update = null
	if not _background:
		_scheduler.release_visible()
		if command._bf_placement._diagnostics != null:
			command._bf_placement._diagnostics.resolved(false)
	if _tool >= 0:
		_ranges.save(_round_slot, _round_key, _asked)
		# Only the last completed fort window has exact local midpoint answers.
		if not _background and _round_slot.x == Tool.BUNKER_FORT and _detail != null and not _detail._recent.is_empty():
			_ranges.answers[_round_slot].append(_detail._recent)

func _begin(t: int, side: int) -> void:
	_save_answers()
	_round_slot = Vector2i(-1, -1)
	if RenderingServer.frame_pre_draw.is_connected(_publish_move):
		RenderingServer.frame_pre_draw.disconnect(_publish_move)
	if command._bf_range_fade:
		_mat.set_shader_parameter("bp_circle", Vector3.ZERO)
	if t == Tool.FACTORY and _angles == null:
		_angles = command._bf_placement._coverage.new(self, command._bf_placement)
	_quick = t in _ranges.QUICK or (not _background and (t in _ranges.LARGE or CommandLayer.TOOL_FACILITY[t] >= 0))
	super._begin(t, side)
	if not _background:
		_push_fade()

func _new_round(fresh: bool) -> void:
	var held_window: bool = not _background and _tool in _ranges.LARGE and _round_slot.x == _tool and _round_slot.y == _team and _sampling.windows_pending()
	if not held_window:
		_sampling.cancel_windows()
	_facility_extension = false
	var _timing = command._bf_placement._measure(&"invalidation")
	_trench_update = null
	_visible_houses = null
	if not _background and _tool == Tool.FOB and FobHouse.enabled:
		_visible_houses = command._bf_placement._house_range.new()
	var slot: Vector2i = _ranges.slot_for(_tool, _team)
	if not _background:
		_scheduler._discard_paused(slot, true)
	if _tool == Tool.OUTPOST and _round_slot.x == Tool.OUTPOST and slot != _round_slot:
		_ranges.save(_round_slot, _round_key, _asked)
		fresh = true
	var same_round := not fresh and slot == _round_slot and _key == _round_key
	_round_slot = slot
	_round_key = _key
	_round_outpost_selection = _ranges.selected if _tool == Tool.OUTPOST else 0
	if _tool == Tool.OUTPOST:
		_sampling.reset_outpost(self)
	var saved: Array = _ranges.answers.get(slot, [])
	_ranges.answers.erase(slot)
	var changes: Array[Rect2] = []
	var reuse: bool = fresh and not saved.is_empty() and saved[0] == _key
	if _managed(_tool):
		if not fresh and not _background and _tool == Tool.TANKPIT:
			_clip_pit_boxes(slot)
		changes = _ranges.changes(slot)
		if not reuse:
			if _tool == Tool.FOB:
				if not fresh and not _background and _ranges.only_new_spans and _stake_free():
					_trench_update = command._bf_placement._trench_update.new(_ranges._main)
				_ranges.invalidate_houses(_team, changes)
			if not _background and (_tool in _ranges.base_tools or _tool in _ranges.FOLLOW):
				_scheduler.release_visible()
				if slot.y == _team and (not fresh or not saved.is_empty()):
					_scheduler.invalidate(slot)
			_scheduler.reset_tiles(self, slot, changes)
	if _tool == Tool.FOB:
		command._bf_placement._atlas.mark_spacing(self)
	var local := not changes.is_empty() and (not fresh or not saved.is_empty())
	var projection_tool := _tool in [Tool.FOB, Tool.OUTPOST]
	var full_change := not reuse and not local and not same_round
	if projection_tool and not reuse and not same_round:
		_scheduler.reset_projection(slot, local, _n * _n)
	# An explicit rescan of the same rules can keep the displayed world window.
	var clear_window := (fresh and (_cursor_range() or _detail != null)) or (projection_tool and full_change)
	if not _background and clear_window:
		_project_move = false
		_published = Vector2.INF
		_pass.visible = false
		if _detail != null:
			_detail = null
			_mat.set_shader_parameter("bp_grid", Vector3.ZERO)
	var monitor = command._bf_placement._diagnostics
	if monitor != null and _managed(_tool):
		monitor.round_started(self, fresh, reuse, local, changes)
	if clear_window and not _background and _tool == Tool.BUNKER_FORT and command._bf_range_fade and saved.size() == 3 and (reuse or local):
		_detail = command._bf_placement._edge_view.new()
		_detail._recent = saved[2]
		if not reuse:
			_detail.invalidate(changes, _origin)
	elif _detail != null:
		_detail.invalidate(changes if local else [], _origin)
	var current: PackedByteArray = saved[1] if fresh and not saved.is_empty() else _asked
	if local and not fresh and CommandLayer.TOOL_FACILITY[_tool] < 0 and (_tool != Tool.OUTPOST or _cursor.is_finite()):
		var visible_change := _clear_regions(changes)
		if held_window and _tool == Tool.TANKPIT and not visible_change:
			visible_change = _sampling.pit_dependencies_changed(self, changes)
		if not visible_change:
			if held_window and _visible_atlas != null:
				_visible_atlas.bind_pit_view(self)
				_visible_atlas.retrack_pit_view(_cells)
			return
		if held_window:
			_sampling.cancel_windows()
		_restart_walk()
	else:
		if held_window:
			_sampling.cancel_windows()
		if local and not fresh:
			current = _asked.duplicate()
		super._new_round(fresh)
		if reuse or local:
			_asked = current
			_clear_regions(changes)
	if _detail != null:
		_detail.reset()
	if monitor != null and not _background:
		monitor.pending(self, false)
	_restore_pixels(_cells)
	# An obstacle refresh can replace the move queue before pre-draw.
	if not fresh and _published.is_finite() and _tool in _ranges.LARGE and _projects_cursor():
		_queue_projection(_discs[0])

# Only edit the image already on screen. A move can have a different draft
# window and a partially sampled buffer while this image is still visible.
func _clip_pit_boxes(slot: Vector2i) -> void:
	var ids: Dictionary = _ranges.pit_box_changes(slot)
	if ids.is_empty() or not _published.is_finite() or not _pass.visible:
		return
	var image: Image = _img
	var texture: ImageTexture = _tex
	var first := _origin + Vector2.ONE * (CELL_M * 0.5)
	var step: float = CELL_M
	if _detail != null:
		image = _detail.pit_image
		texture = _detail._texture
		first += Vector2(_detail.pit_origin) * CELL_M
		step *= 0.5
	if image == null or texture == null:
		return
	var view := Rect2(first, Vector2(image.get_size()) * step)
	if _detail == null:
		view = view.intersection(Rect2(_published, Vector2.ZERO).grow(RADIUS_M + CELL_M))
	var dims := TankPit.dims_for(_team, game)
	# The ramp offsets the footprint. All four headings swap or reflect its extents.
	var foot := TankPit.footprint(Vector3.ZERO, 0.0, dims).grow(0.5)
	var extent := foot.position.abs().max(foot.end.abs())
	var reach := maxf(extent.x, extent.y) + 0.001
	var changed := false
	for id: int in ids:
		var solid: Rect2 = _ranges._box_rects[id]
		if not solid.has_area():
			continue
		var area := view.intersection(solid.grow(reach))
		if not area.has_area():
			continue
		var lo := Vector2i(((area.position - first) / step).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((area.end - first) / step).ceil()).min(image.get_size())
		for y in range(lo.y, hi.y):
			for x in range(lo.x, hi.x):
				if image.get_pixel(x, y).r8 == 0:
					continue
				var p := first + Vector2(x, y) * step
				var at := Vector3(p.x, 0, p.y)
				var yaw := TankPit._yaw_for(game, at, _team)
				var live := TankPit.footprint(at, yaw, dims).grow(1.0).grow(-0.5)
				if live.intersects(solid):
					image.set_pixel(x, y, Color.BLACK)
					changed = true
	if changed:
		texture.update(image)

func _clear_regions(regions: Array[Rect2]) -> bool:
	var previous: PackedByteArray = _scheduler.previous_cells(_round_slot)
	var keep_previous := not previous.is_empty()
	var clipped: Array[Rect2i] = []
	var area := 0
	var visible := false
	for rect in regions:
		var lo := Vector2i(((rect.position - _origin) / CELL_M).floor()).max(Vector2i.ZERO)
		var hi := Vector2i(((rect.end - _origin) / CELL_M).ceil()).min(Vector2i(_n, _n))
		if lo.x >= hi.x or lo.y >= hi.y:
			continue
		var cells := Rect2i(lo, hi - lo)
		clipped.append(cells)
		area += cells.get_area()
		if not visible:
			for box: Rect2i in _cells:
				if box.intersects(cells):
					visible = true
					break

	# Count visited cells, including overlaps, against the cost of copying the full grid.
	if (not keep_previous and _trench_update == null and _asked.size() == _n * _n
			and area >= maxi(4096, _asked.size() >> 5)):
		var image := Image.create_from_data(_n, _n, false, Image.FORMAT_R8, _asked)
		for cells in clipped:
			image.fill_rect(cells, Color.BLACK)
		_asked = image.get_data()
		return visible

	for cells in clipped:
		var last := cells.end
		for y in range(cells.position.y, last.y):
			var first := y * _n + cells.position.x
			for k in range(first, first + cells.size.x):
				var old := _asked[k]
				if old == 0:
					continue
				if keep_previous:
					previous[k] = old
				if _trench_update != null:
					_trench_update.cells[k] = old
				_asked[k] = 0
	return visible

func _restore_pixels(boxes: Array) -> void:
	var _timing = command._bf_placement._measure(&"range_cache")
	if _background:
		if _tool in _ranges.base_tools:
			_sampling.queue_windows(boxes)
			_walking = _sampling.windows_pending()
		return
	_project_move = false
	_visible_atlas = _scheduler.import_visible(self, boxes)
	if _tool == Tool.TANKPIT and _visible_atlas != null:
		_visible_atlas.bind_pit_view(self)
	if CommandLayer.TOOL_FACILITY[_tool] >= 0 or _tool in _ranges.LARGE:
		_sampling.queue_windows(boxes)
		_walking = _sampling.windows_pending()
		_dirty = true
		_upload()
		return
	if _quick:
		# Finish each disc before collecting the next so overlaps reuse answers.
		_walking = false
		for box in boxes:
			_sampling.prepare(self, box)
		_dirty = true
		_upload()
		return
	var previous: PackedByteArray = _scheduler.previous_cells(_round_slot)
	var missing := false
	var unknown := false
	var spacing: bool = _tool == Tool.FOB and not _ranges.circles.is_empty()
	var track_missing: bool = (_tool == Tool.OUTPOST and _sampling._outpost_auto
			and _cells.size() == 1 and boxes.size() == 1)
	var left := _n
	var right := -1
	var top := _n
	var bottom := -1
	for box: Rect2i in boxes:
		for j in range(box.position.y, box.end.y):
			for i in range(box.position.x, box.end.x):
				var k := j * _n + i
				if _cand[k] == 0:
					continue
				if spacing and _ranges.excluded[k] != 0:
					_asked[k] = 1
				var answer := _asked[k]
				if answer == 0:
					missing = true
					if track_missing:
						left = mini(left, i)
						right = maxi(right, i)
						top = mini(top, j)
						bottom = j
					# Previous values share the world grid and only feed the display.
					if not previous.is_empty():
						answer = previous[k]
					unknown = unknown or answer == 0
				_px[k] = 255 if answer == 2 else 0
	if _tool == Tool.OUTPOST:
		_sampling._outpost_missing = Rect2i(left, top, right - left + 1, bottom - top + 1) if bottom >= top else Rect2i()
	_dirty = true
	_walking = missing
	if _projects_cursor():
		var centre := Vector2(_discs[0].x, _discs[0].y)
		_project_move = centre != _published and (_published.is_finite() or (not unknown and not previous.is_empty()))
		if missing:
			# Native coarse passes can paint over unresolved cells in the display buffer.
			_exact_walk()
			if _project_move and not RenderingServer.frame_pre_draw.is_connected(_publish_move):
				RenderingServer.frame_pre_draw.connect(_publish_move)
	if missing:
		_push_fade()
	else:
		_upload()

func _extend(more: Array[Vector3]) -> void:
	var first := 0 if _walking and not _sampling.windows_pending() else _cells.size()
	if not _background and _tool >= 0 and CommandLayer.TOOL_FACILITY[_tool] >= 0 and not _walking:
		_facility_extension = _pass.is_visible_in_tree()
	super._extend(more)
	_restore_pixels(_cells.slice(first))

func _release_pit_view() -> void:
	if not _background and _visible_atlas != null and _tool == Tool.TANKPIT:
		_visible_atlas.release_pit_view()
		if _detail != null:
			_detail._clear_pit_test()

func _stop_range() -> void:
	_release_pit_view()
	_facility_extension = false
	if _sampling != null:
		_sampling.cancel_windows()
	if not _background and command._bf_placement._diagnostics != null:
		command._bf_placement._diagnostics.resolved(false)
	_active = false
	if RenderingServer.frame_pre_draw.is_connected(_publish_move):
		RenderingServer.frame_pre_draw.disconnect(_publish_move)
	if is_instance_valid(_pass):
		_pass.visible = false

func tick(delta: float) -> void:
	if _scheduler != null and _scheduler.closed:
		return
	if not command.build_mode or command.tool != _tool or command.team != _team:
		_release_pit_view()
	var start := Time.get_ticks_usec()
	var _timing = command._bf_placement._measure(&"range_tick")
	var monitor = command._bf_placement._diagnostics
	if monitor != null:
		monitor.placement(command)
	if _ranges == null:
		var bp = command._bf_placement
		_ranges = bp._range_cache.new()
		_sampling = bp._sampling.new()
		_nest = bp._nest_range.new()
		_scheduler = bp._scheduler.new(self, _ranges)
	var schedule: bool = _scheduler.begin_tick(command, delta)
	if schedule and command.build_mode:
		_shared_tool = command.tool
	if command.tool == _tool and _outpost_selection_changed():
		_key_t = 0.0
	_cursor = Vector2.INF
	if command._bf_has_anchor() and command._bf_placement._direction != Vector3.ZERO:
		_active = false
		_fade = 0.0
		_push_fade()
	else:
		# BuildMask shares the staker timer with the free FOB pointer.
		if not command._bf_range_fade:
			_cursor_t -= delta
		elif command.tool == Tool.FOB and _stake_free():
			_men_t = 0.0
		if monitor != null and not _background and command.build_mode and command.tool == Tool.FOB and _stake_free():
			monitor.fob_tick_target = _pointer()
		super.tick(delta)
	if not _active and _tool >= 0:
		_release_pit_view()
		_facility_extension = false
		_sampling.cancel_windows()
		_save_answers()
		_tool = -1
	if schedule:
		_shared_tool = -1
		_scheduler.schedule(command)
	_spent(start)

# Called after rendering, once pending pre-draw publications have run.
func _sample_display(monitor, fob_tick_target := Vector2.INF) -> bool:
	if _background or not _active or command.tool != _tool or command.team != _team:
		return false
	if command.spectating or game.view_below or not command._bf_placing():
		return false
	if command._bf_has_anchor() and command._bf_placement._direction != Vector3.ZERO:
		return false
	var target := _cursor
	var free_fob := _tool == Tool.FOB and _stake_free()
	if free_fob:
		target = fob_tick_target
	if not target.is_finite():
		return false
	var input_delta_m := 0.0
	if free_fob:
		var post_draw_target := _pointer()
		if post_draw_target.is_finite():
			input_delta_m = target.distance_to(post_draw_target)
	var visible := is_instance_valid(_pass) and _pass.is_visible_in_tree() and _fade > 0.0
	var centre := _published
	if visible and command._bf_range_fade:
		var circle: Vector3 = _mat.get_shader_parameter("bp_circle")
		if circle.z > 0.0:
			centre = Vector2(circle.x, circle.y)
	monitor.range_display(visible, centre.distance_to(target) if visible and centre.is_finite() else 0.0, input_delta_m)
	return true

func _bf_locate() -> bool:
	var c: CommandLayer = command
	var p := c._area_at() if c.area_tool() else c._ground_under_mouse()
	if c._nest_tool() and c._dragging:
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
			_new_round(true)
		elif command._bf_range_fade or _cursor_t <= 0.0:
			_follow(_disc())
	return true

func _disc() -> Vector3:
	return Vector3(_cursor.x, _cursor.y, RADIUS_M)

func _sample_disc(view: Vector3) -> Vector3:
	if not command._bf_range_fade:
		return view
	var centre := Vector2(view.x, view.y).snapped(Vector2.ONE * CELL_M)
	return Vector3(centre.x, centre.y, view.z + BUFFER_M)

func _follow(view: Vector3) -> void:
	if not command._bf_range_fade:
		_cursor_t = MEN_EVERY
		if _discs.is_empty() or _discs[0] != view:
			_move_region(view)
		return
	_track_circle(view)
	if not _discs.is_empty():
		var d := _discs[0]
		var threshold := RECENTER_M
		if _tool in _ranges.LARGE and _sampling.windows_pending():
			threshold = BUFFER_M
		if Vector2(d.x - view.x, d.y - view.y).length_squared() <= threshold * threshold:
			return
	_move_region(_sample_disc(view))

func _track_circle(view: Vector3) -> void:
	_next_circle = view
	if _projects_cursor() or (not _quick and _detail == null) or _published.distance_squared_to(Vector2(view.x, view.y)) <= BUFFER_M * BUFFER_M:
		_mat.set_shader_parameter("bp_circle", view)

func _cursor_regions(view: Vector3) -> Array[Vector3]:
	if command._bf_range_fade:
		_track_circle(view)
	else:
		_cursor_t = MEN_EVERY
	return [_sample_disc(view)]

func _regions() -> Array[Vector3]:
	if _background:
		if _scheduler.global_job(_tool):
			return []
		var discs: Array[Vector3] = _scheduler.regions()
		if not discs.is_empty() or _tool == Tool.OUTPOST:
			return discs
	elif _cursor.is_finite():
		return _cursor_regions(_disc())
	elif _tool == Tool.FOB and _stake_free():
		var at := _pointer()
		if at.is_finite():
			return _cursor_regions(Vector3(at.x, at.y, RADIUS_M))
		return []
	return super._regions()

func _cursor_range() -> bool:
	return _cursor.is_finite() or (_tool == Tool.FOB and _stake_free())

func _projects_cursor() -> bool:
	var point_cursor := not _background and _cursor.is_finite() and _tool in [Tool.TOWER, Tool.RADAR]
	return not _discs.is_empty() and (
		(_tool == Tool.FOB and _stake_free()) or (_tool == Tool.OUTPOST and _cursor.is_finite())
		or (_tool in _ranges.LARGE and _cursor.is_finite() and command._bf_range_fade) or point_cursor)

func _restart_walk() -> void:
	if _quick:
		return
	super._restart_walk()
	if _walking:
		_exact_walk()

func _exact_walk() -> void:
	_level = STRIDES.size() - 1
	_row = _cells[0].position.y
	_col = _cells[0].position.x

func _ask(cell: int) -> void:
	if not _background and _tool == Tool.FOB:
		var value: int = _visible_atlas.finish_ground(self, Vector2i(cell % _n, cell / _n)) if _visible_atlas != null else 0
		if not value and _visible_houses != null:
			value = _visible_houses.sample(self, cell, true)
			if value == 0:
				return
		if value > 0:
			_asked[cell] = value
			_px[cell] = 255 if value == 2 else 0
			_dirty = true
			return
	if _quick:
		_sampling.resolve(self, cell)
	elif _background and _scheduler.houses != null:
		_asked[cell] = _scheduler.houses.sample(self, cell)
	else:
		super._ask(cell)

func _next_cell() -> int:
	if _visible_houses != null and _visible_houses.pending >= 0:
		var cell: int = _visible_houses.pending
		if _cand[cell] and not _asked[cell]:
			return cell
		_visible_houses.pending = -1
	if _quick:
		return _sampling.next()
	if _background and _scheduler.houses != null and _scheduler.houses.pending >= 0:
		return _scheduler.houses.pending
	return super._next_cell()

func _cover_pointer() -> void:
	var at := _pointer()
	if at.is_finite():
		_follow(Vector3(at.x, at.y, RADIUS_M))

func _move_region(disc: Vector3) -> void:
	if _tool in _ranges.LARGE:
		_sampling.cancel_windows()
	if command._bf_placement._diagnostics != null:
		command._bf_placement._diagnostics.pending(self, true)
	if _detail != null:
		_detail.reset()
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
	_restart_walk()
	_restore_pixels(_cells)
	if _tool in _ranges.LARGE and _projects_cursor():
		_queue_projection(disc)

func _queue_projection(disc: Vector3) -> void:
	# A moving window can cross the buffer before its next idle slice. Project
	# current answers only; leave the queued exact pass and dirty flag intact.
	_project_move = Vector2(disc.x, disc.y) != _published
	if _project_move and not RenderingServer.frame_pre_draw.is_connected(_publish_move):
		RenderingServer.frame_pre_draw.connect(_publish_move)

func _project_window_cells() -> bool:
	# Never resurrect invalidated pixels or move the display to a mostly
	# unknown window. A cold start must also have answers around the cursor.
	var box: Rect2i = _cells[0]
	var disc: Vector3 = _discs[0]
	var center := Vector2i(((Vector2(disc.x, disc.y) - _origin) / CELL_M).floor())
	center = center.clamp(box.position, box.end - Vector2i.ONE)
	var active := 0
	var resolved := 0
	var missing := PackedInt32Array()
	for y in range(box.position.y, box.end.y):
		var row := y * _n
		for k in range(row + box.position.x, row + box.end.x):
			if not _cand[k]:
				continue
			active += 1
			var answer := _asked[k]
			_px[k] = 255 if answer == 2 else 0
			if answer:
				resolved += 1
			elif _tool == Tool.TANKPIT:
				missing.append(k)
	if not missing.is_empty():
		var start := Time.get_ticks_usec()
		resolved += _fill_pit_projection(missing, center, ceili(active * 0.75) - resolved, start + IDLE_US / 2)
		_spent(start)
	return active > 0 and resolved * 4 >= active * 3 and _asked[center.y * _n + center.x] != 0

# During a fast pan the next move may replace the queue before idle runs.
# Resolve the cursor first, then finish snapshot answers to bridge
# a small coverage gap. The normal walk skips these exact answers.
func _fill_pit_projection(missing: PackedInt32Array, center: Vector2i, needed: int, until: int) -> int:
	var k := center.y * _n + center.x
	var filled := 0
	if not _asked[k] and _cand[k]:
		var p := _origin + (Vector2(center) + Vector2.ONE * 0.5) * CELL_M
		var plan: TownPlan = game.arena.plan
		var opened := plan != null and not plan._batch_on
		if opened:
			plan.batch_begin()
		var clear: bool = _sampling._pit_clear(self, Vector3(p.x, 0, p.y), _team)
		if opened:
			plan.batch_end()
		_asked[k] = 2 if clear else 1
		_px[k] = 255 if clear else 0
		filled += 1
	if filled < needed and _visible_atlas != null:
		var ready: bool = _visible_atlas.prepare_pit_base_view(self)
		for cell in missing:
			if Time.get_ticks_usec() >= until:
				break
			if cell == k:
				continue
			var code: int = _visible_atlas.pit_base_code(cell) if ready else 0
			if (_visible_atlas._codes != null and code == _visible_atlas._codes.DIG_ONLY) or (code == 0 and _visible_atlas.pit_dig_only(self, cell)):
				var at := _origin + (Vector2(cell % _n, cell / _n) + Vector2.ONE * 0.5) * CELL_M
				code = 2 if _sampling.dig_clear(self, Vector3(at.x, 0, at.y)) else 1
			if code == 1 or code == 2:
				_asked[cell] = code
				_px[cell] = 255 if code == 2 else 0
				filled += 1
				if filled >= needed:
					break
	asked += filled
	return filled

func _publish_move() -> void:
	var _timing = command._bf_placement._measure(&"range_upload")
	RenderingServer.frame_pre_draw.disconnect(_publish_move)
	var moving := _project_move
	_project_move = false
	if not _active or command.tool != _tool or command.team != _team or (_walking and not moving):
		return
	if _tool == Tool.TRENCH and command._brush_kind != _brush_kind:
		return
	if command._bf_range_fade and not _cells.is_empty() and (_visible_atlas != null or _sampling.local_edges(self)):
		if _detail == null:
			_detail = command._bf_placement._edge_view.new()
			# Defer once at creation so the first complete view cannot starve.
			if (not moving and not _published.is_finite() and (_tool == Tool.TANKPIT or _tool in _ranges.QUICK)
					and _idle_frame == Engine.get_process_frames() and _range_us >= IDLE_US):
				RenderingServer.frame_pre_draw.connect(_publish_move)
				return
		if moving and _tool in _ranges.LARGE and _walking and not _project_window_cells():
			_project_move = true # Retry when the base pass finishes.
			return
		if moving and _detail.snapshot(self, _visible_atlas):
			# Refresh once with all base cells before refining the last edges.
			if _walking and _tool in _ranges.LARGE:
				_project_move = true
			elif not _walking:
				RenderingServer.frame_pre_draw.connect(_publish_move)
			_show_window()
			_push_fade()
			return
		if not _detail.publish(self, _visible_atlas):
			_push_fade()
			RenderingServer.frame_pre_draw.connect(_publish_move)
			return
	_show_window()
	if _walking:
		# The native upload expects a stopped walk. Keep exact sampling pending.
		_walking = false
		super._upload()
		_walking = true
		_dirty = true
	else:
		_publish_range()
	_push_fade()

func _show_window() -> void:
	if not _discs.is_empty():
		_published = Vector2(_discs[0].x, _discs[0].y)
		if command._bf_range_fade:
			_mat.set_shader_parameter("bp_circle", _disc() if _cursor.is_finite() else _next_circle)
	super._push_bounds()

func _push_fade() -> void:
	if _facility_extension and _walking and _active:
		return
	if _walking or (_detail != null and _detail.waiting):
		if _projects_cursor() and _published.is_finite() and _active:
			super._push_fade()
		elif _detail == null or not _published.is_finite() or not _active:
			_pass.visible = false
	elif not _cursor_range() or _published.is_finite():
		super._push_fade()

# Keep the shader clip rectangle paired with the last uploaded mask, including
# when a native rescan starts between a cursor move and the next upload.
func _push_bounds() -> void:
	if not _facility_extension and not _cursor.is_finite() and _detail == null:
		super._push_bounds()

func _upload() -> void:
	if _background:
		_dirty = false
		return
	if _walking or not _dirty:
		return
	if _facility_extension:
		_facility_extension = false
		_push_bounds()
	# Coalesce movement and native idle uploads, regardless of which runs first.
	if _cursor_range():
		if not RenderingServer.frame_pre_draw.is_connected(_publish_move):
			RenderingServer.frame_pre_draw.connect(_publish_move)
		return
	_publish_range()
	_push_fade()

func _publish_range() -> void:
	super._upload()
	if command._bf_placement._diagnostics != null:
		command._bf_placement._diagnostics.resolved(true)

func _managed(t: int) -> bool:
	return t in _ranges.FOLLOW or t in _ranges.QUICK or t in _ranges.LARGE or CommandLayer.TOOL_FACILITY[t] >= 0

func _key_now() -> int:
	if _managed(_tool):
		if _tool != _shared_tool:
			_ranges.capture(command, _tool)
		var stamp: int = _ranges.key(_tool)
		if _tool == Tool.HMG and MgNest.lip_on and command.trench.runs != null:
			_nest.refresh(command, _ranges, stamp)
		return stamp
	var key := super._key_now()
	return hash([key, _brush_kind if _cursor.is_finite() else -1, game.trench.works.size(), _ranges.obstacle_key(game.arena), CommandLayer.DEFEND_LINE.plane(game, _team)])

func _spent(start: int) -> void:
	var frame := Engine.get_process_frames()
	if frame != _idle_frame:
		_idle_frame = frame
		_range_us = 0
	_range_us += Time.get_ticks_usec() - start

func _background_due() -> bool:
	if _background or _scheduler == null or command.spectating or game.get_tree().paused:
		return false
	# Input can change before tick installs the new foreground tool.
	if _active and command.build_mode and command.tool != _tool:
		return false
	var frame := Engine.get_process_frames()
	if _background_frame == frame or (_idle_frame == frame and _range_us >= IDLE_US):
		return false
	# The visible edge pass consumes the idle budget just before drawing.
	if _active and not _walking and RenderingServer.frame_pre_draw.is_connected(_publish_move):
		return false
	return _scheduler.sites.pending() or _scheduler.tool >= 0 or _nest.pending() or _scheduler.edge_slot(command).x >= 0

func due() -> bool:
	if _scheduler != null and _scheduler.closed:
		return false
	return (_sampling != null and _sampling.windows_pending()) or super.due() or _background_due()

func idle_step(paused := false) -> bool:
	if _scheduler != null and _scheduler.closed:
		return false
	var _timing = command._bf_placement._measure(&"range_idle")
	var start := Time.get_ticks_usec()
	if _sampling != null and _sampling.windows_pending():
		var budget := VISIBLE_US if _tool in _ranges.LARGE and not _background else IDLE_US
		var until := start + budget - (_range_us if _idle_frame == Engine.get_process_frames() else 0)
		if (not paused and game._idle_spent()) or start >= until:
			return false
		if not command.build_mode or command.tool != _tool or command.team != _team:
			return false
		if _tool == Tool.TANKPIT and _visible_atlas != null:
			_visible_atlas.collect_pit_ready(self, until, paused)
		_sampling.step_windows(self, until, paused)
		if not _sampling.windows_pending():
			var current := _key_now()
			if current != _key:
				_key = current
				_new_round(false)
			else:
				_walking = false
				_upload()
		_spent(start)
		return true
	if super.due():
		var worked := _foreground_step(paused)
		_spent(start)
		return worked
	if paused or not _background_due() or game._idle_spent():
		return false
	var frame := Engine.get_process_frames()
	var until := start + IDLE_US - (_range_us if _idle_frame == frame else 0)
	var edge: Vector2i = _scheduler.edge_slot(command)
	var ready := [_scheduler.tool >= 0, _nest.pending(), edge.x >= 0, _scheduler.sites.pending()]
	if Time.get_ticks_usec() >= until or game._idle_spent():
		_spent(start)
		return false
	# Give each ready background queue a turn when the foreground leaves time.
	for offset in ready.size():
		var lane := (_background_next + offset) % ready.size()
		if not ready[lane]:
			continue
		_background_frame = frame
		_background_next = (lane + 1) % ready.size()
		var worked := true
		match lane:
			0: worked = _scheduler.step(command, until)
			1: _nest.warm(command)
			2: _scheduler.edge_step(command, edge, until)
			3: _scheduler.sites.step(self, until)
		_spent(start)
		return worked
	return false

func _outpost_selection_changed() -> bool:
	return _tool == Tool.OUTPOST and _ranges.picked_id(command) != _round_outpost_selection

func _foreground_step(paused: bool) -> bool:
	if _outpost_selection_changed():
		return false
	if not _background and command._bf_placement._diagnostics != null:
		command._bf_placement._diagnostics.range_step()
	if not paused and _visible_atlas != null:
		_visible_atlas.collect_visible(self)
	if _tool != Tool.FACTORY and not _cursor.is_finite():
		return super.idle_step(paused)
	# Input can switch tools or brushes between tick() and idle work.
	if not command.build_mode or command.tool != _tool or command.team != _team or not is_instance_valid(command._bf_placement):
		return false
	if _tool == Tool.TRENCH and command._brush_kind != _brush_kind:
		return false
	return _sample_step(paused)

func _sample_step(paused: bool) -> bool:
	command._bf_sampling = self
	if _tool == Tool.FACTORY:
		game.set_meta("bp_facility_turn", _angles)
	elif _tool == Tool.OUTPOST:
		game.set_meta("bp_range_outpost", _sampling)
	var plan: TownPlan = game.arena.plan
	var opened := _tool == Tool.OUTPOST and plan != null and not plan._batch_on
	if opened:
		plan.batch_begin()
	var worked := super.idle_step(paused)
	if opened:
		plan.batch_end()
	if _tool == Tool.FACTORY:
		game.remove_meta("bp_facility_turn")
	elif _tool == Tool.OUTPOST:
		game.remove_meta("bp_range_outpost")
	command._bf_sampling = null
	return worked

func _custom_sample() -> bool:
	return _cursor.is_finite() or _tool in [Tool.FACTORY, Tool.TANKPIT, Tool.OUTPOST]
