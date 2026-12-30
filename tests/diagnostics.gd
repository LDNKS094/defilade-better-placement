# Isolated profile only. Force a measurable event without relying on host FPS.
func nested(m):
	var _scope = m.measure(&"test_inner")
	OS.delay_usec(12000)

func outer(m):
	var _scope = m.measure(&"test_outer")
	nested(m)

const DISPLAY_STEPS := 8

func move_display_cursor(c, b) -> bool:
	c.build_mode = true
	c.tool = CommandLayer.Tool.MINE
	await wait_frames(2)
	var offset: float = g.camera.h_offset
	var moved := true
	# Shift the ground ray without warping the pointer in the offscreen window.
	for i in DISPLAY_STEPS:
		var previous: Vector2 = b._cursor
		g.camera.h_offset = offset + float(i + 1)
		await wait_frames(1)
		moved = moved and b._active and b._tool == c.tool and b._cursor.is_finite()
		moved = moved and previous.is_finite() and previous.distance_to(b._cursor) > 0.05
	g.camera.h_offset = offset
	return moved

func check_display_window(c, b, m) -> bool:
	var saved_circle: Vector3 = b._mat.get_shader_parameter("bp_circle")
	var saved_cursor: Vector2 = b._cursor
	var saved_published: Vector2 = b._published
	var saved_fade: float = b._fade
	var saved_visible: bool = b._pass.visible
	var saved_range_fade: bool = c._bf_range_fade
	var centre := saved_cursor.round()
	var buffer_m: float = b.BUFFER_M
	var counts := []
	var sampled := []
	var previous: int = m._display.get("window_overflow_frames", 0)
	var previous_error: float = m._display.get("max_error_m", 0.0)
	b._cursor = centre
	b._fade = 1.0
	b._pass.visible = true
	b._mat.set_shader_parameter("bp_circle", Vector3(centre.x, centre.y, 54.0))
	# Keep the shader on target while changing only the published window.
	for offset in [Vector2.ZERO, Vector2(buffer_m, 0.0), Vector2(buffer_m + 1.0, 0.0), Vector2.INF]:
		b._published = centre + offset
		sampled.append(b._sample_display(m))
		counts.append(m._display.get("window_overflow_frames", 0) - previous)
	b._pass.visible = false
	sampled.append(b._sample_display(m))
	counts.append(m._display.get("window_overflow_frames", 0) - previous)
	b._pass.visible = true
	c._bf_range_fade = false
	sampled.append(b._sample_display(m))
	counts.append(m._display.get("window_overflow_frames", 0) - previous)
	c._bf_range_fade = saved_range_fade
	b._cursor = Vector2.INF
	sampled.append(b._sample_display(m))
	counts.append(m._display.get("window_overflow_frames", 0) - previous)
	b._mat.set_shader_parameter("bp_circle", saved_circle)
	b._cursor = saved_cursor
	b._published = saved_published
	b._fade = saved_fade
	b._pass.visible = saved_visible
	return (sampled == [true, true, true, true, true, true, false]
			and counts == [0, 0, 1, 2, 2, 2, 2] and m._display.get("max_error_m") == previous_error)

func probe():
	var c = g.command
	var bp = c._bf_placement
	if bp._diagnostics != null:
		return "Diagnostics enabled by default"
	bp._api.set_setting("diagnostics", true)
	var m = bp._diagnostics
	if m == null or not m.is_inside_tree():
		return "Setting did not start monitor"
	var manual := Vector2i(CommandLayer.Tool.OUTPOST, -c.team - 1)
	var changes: Array[Rect2] = []
	var states := {}
	states[manual] = [0, {}, {}, {}]
	var cache := {"states": states, "_geometry": 0, "_obstacles": 0, "_world": 0, "selected": 17}
	m.round_started({"_round_slot": manual, "_team": c.team, "_tool": manual.x, "_ranges": cache, "_background": false}, true, false, false, changes)
	if not m._versions.has(manual) or m._versions[manual].rules != 17:
		return "Diagnostics missed the selected outpost slot %s: %s" % [manual, m._versions.get(manual)]
	await wait_frames(7)
	c.build_mode = true
	c.tool = CommandLayer.Tool.WIRE
	var b = c.build_mask
	b.tick(0.31)
	OS.delay_usec(42000)
	b._cursor = Vector2.ZERO
	b._move_region(b._sample_disc(b._disc()))
	b._publish_move()
	c.tool = CommandLayer.Tool.FACTORY
	c._refresh_ghost()
	outer(m)
	if not m._children.is_empty() or m._costs.get(&"test_inner", 0) < 11000:
		return "Unbalanced or premature scope"
	if m._costs.get(&"test_outer", -1) < 0 or m._costs.test_outer >= m._costs.test_inner:
		return "Nested duration counted twice"
	c.build_mode = false
	await wait_frames(7)
	if not "FPS" in m._label.text:
		return "HUD did not update"
	if not await move_display_cursor(c, b):
		return "Mine cursor did not move on each test frame"
	if not check_display_window(c, b, m):
		return "Incorrect published window overflow samples"
	var switch_frame := Engine.get_process_frames()
	c.tool = CommandLayer.Tool.FACTORY
	b.tick(0.016)
	await wait_frames(4)
	if not b._active or b._tool != c.tool or b._cursor_range() or not b._pass.visible:
		return "Factory fixed range did not display"
	var fixed_frame := Engine.get_process_frames()
	c.tool = CommandLayer.Tool.WIRE
	b.tick(0.016)
	await wait_frames(3)
	var closing_frames: int = m._display.get("frames", 0)
	if m._display.get("tool") != "WIRE" or closing_frames == 0 or Time.get_ticks_usec() >= m._next_display:
		return "No short wire display aggregate before stop"
	m.pending(b, false)
	var events_before_stop: int = m._context.get("range_events", []).size()
	b._stop_range()
	b._stop_range()
	var events: Array = m._context.get("range_events", [])
	if not m._waiting.is_empty() or events.size() != events_before_stop + 1:
		return "Mask stop did not settle pending exactly once"
	if events.back().kind != "cancelled" or events.back().tool != "WIRE":
		return "Mask stop did not cancel the pending wire range"
	m.pending(b, false)
	m.range_step()
	var stop_frame := Engine.get_process_frames()
	var path = m.LOG_PATH
	bp._api.set_setting("diagnostics", false)
	if not m._waiting.is_empty():
		return "Stop left pending range work"
	c.build_mode = false
	var text = FileAccess.get_file_as_string(path)
	await wait_frames(3)
	if bp._diagnostics != null or FileAccess.get_file_as_string(path) != text:
		return "Diagnostics wrote after stop"
	var rows = text.strip_edges().split("\n")
	var found_spike := false
	var found_display := false
	var found_close := false
	var closing_cancel := {}
	for i in rows.size():
		var row = JSON.parse_string(rows[i])
		if not row.has("paths"):
			continue
		for event in row.context.get("range_events", []):
			if event.kind == "cancelled" and event.tool == "WIRE" and row.frame == stop_frame:
				closing_cancel = event
			if event.kind != "display":
				continue
			if event.get("tool") == "FACTORY":
				return "Fixed range produced a display event"
			if event.get("tool") == "WIRE" and row.frame == stop_frame:
				if found_close or event.get("frames") != closing_frames:
					return "Stop did not log the wire aggregate exactly once"
				found_close = true
			if event.get("tool") != "MINE":
				continue
			if found_display or row.frame < switch_frame or row.frame >= fixed_frame:
				return "Mine display did not settle once on tool switch"
			var frames = event.get("frames")
			var hidden = event.get("hidden")
			var error_m = event.get("max_error_m")
			var overflow = event.get("window_overflow_frames")
			if not ((frames is float or frames is int) and (hidden is float or hidden is int)
					and (error_m is float or error_m is int) and (overflow is float or overflow is int)):
				return "Missing numeric display counters " + str(event)
			if frames < DISPLAY_STEPS or hidden < 0 or hidden >= frames or not is_finite(error_m) or error_m < 0:
				return "Invalid mine display aggregate " + str(event)
			if overflow < 2 or overflow > frames - hidden:
				return "Invalid mine window overflow counter " + str(event)
			found_display = true
		var total = 0
		for key in row.paths:
			if row.paths[key] < 0:
				return "Negative scope duration " + key
			total += row.paths[key]
		if total != row.bp_us:
			return "Wrong frame sum"
		if not row.paths.has("test_inner"):
			continue
		if not row.spike or i < 5 or i + 3 >= rows.size():
			return "Missing spike context"
		for key in ["range_tick", "range_samples", "edge", "range_upload"]:
			if not row.paths.has(key):
				return "Missing timing " + key
		var kinds = []
		for event in row.context.get("range_events", []):
			kinds.append(event.kind)
		if not "round" in kinds or not "published" in kinds:
			return "Missing range events " + str(row.context)
		print("PROBE event ", rows[i])
		found_spike = true
	if not found_spike:
		return "No spike logged"
	if not found_display:
		return "No mine display aggregate"
	if not found_close:
		return "No wire display aggregate logged on stop"
	if closing_cancel.get("steps") != 1:
		return "No pending wire cancellation logged on stop"
	return ""
