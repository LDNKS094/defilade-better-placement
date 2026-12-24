# Isolated profile only. Force a measurable event without relying on host FPS.
func nested(m):
	var _scope = m.measure(&"test_inner")
	OS.delay_usec(12000)

func outer(m):
	var _scope = m.measure(&"test_outer")
	nested(m)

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
	var path = m.LOG_PATH
	bp._api.set_setting("diagnostics", false)
	var text = FileAccess.get_file_as_string(path)
	await wait_frames(3)
	if bp._diagnostics != null or FileAccess.get_file_as_string(path) != text:
		return "Diagnostics wrote after stop"
	var rows = text.strip_edges().split("\n")
	for i in rows.size():
		var row = JSON.parse_string(rows[i])
		if not row.has("paths"):
			continue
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
		return ""
	return "No spike logged"
