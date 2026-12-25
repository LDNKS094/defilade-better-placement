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

func probe():
	var c = g.command
	var bp = c._bf_placement
	if bp._diagnostics != null:
		return "Diagnostics enabled by default"
	bp._api.set_setting("diagnostics", true)
	var m = bp._diagnostics
	if m == null or not m.is_inside_tree():
		return "Setting did not start monitor"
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
	var switch_frame := Engine.get_process_frames()
	c.tool = CommandLayer.Tool.FACTORY
	b.tick(0.016)
	await wait_frames(4)
	if not b._active or b._tool != c.tool or b._cursor_range() or not b._pass.visible:
		return "Factory fixed range did not display"
	var fixed_frame := Engine.get_process_frames()
	c.tool = CommandLayer.Tool.WIRE
	b.tick(0.016)
	await wait_frames(1)
	c.build_mode = false
	await wait_frames(3)
	var path = m.LOG_PATH
	bp._api.set_setting("diagnostics", false)
	var text = FileAccess.get_file_as_string(path)
	await wait_frames(3)
	if bp._diagnostics != null or FileAccess.get_file_as_string(path) != text:
		return "Diagnostics wrote after stop"
	var rows = text.strip_edges().split("\n")
	var found_spike := false
	var found_display := false
	for i in rows.size():
		var row = JSON.parse_string(rows[i])
		if not row.has("paths"):
			continue
		for event in row.context.get("range_events", []):
			if event.kind != "display":
				continue
			if event.get("tool") == "FACTORY":
				return "Fixed range produced a display event"
			if event.get("tool") != "MINE":
				continue
			if found_display or row.frame < switch_frame or row.frame >= fixed_frame:
				return "Mine display did not settle once on tool switch"
			var frames = event.get("frames")
			var hidden = event.get("hidden")
			var error_m = event.get("max_error_m")
			if not ((frames is float or frames is int) and (hidden is float or hidden is int)
					and (error_m is float or error_m is int)):
				return "Missing numeric display counters " + str(event)
			if frames < DISPLAY_STEPS or hidden < 0 or hidden >= frames or not is_finite(error_m) or error_m < 0:
				return "Invalid mine display aggregate " + str(event)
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
	return ""
