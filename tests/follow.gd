# EA fixture. Freeze simulation and drive one native mask slice per rendered frame.
const Tool = CommandLayer.Tool
const STAMP := 3
const LINE := 0
const STEP_M := 24.0
const MOVE_FRAMES := 8
const DELTA := 1.0 / 60.0
const EPS := 0.01
const COSTS := [
	&"range_tick", &"range_idle", &"range_upload", &"range_cache", &"range_samples",
	&"invalidation", &"snapshot", &"line_ground", &"line_edge", &"footprints",
	&"edge", &"edge_upload", &"background_review"
]

func follow_path(b) -> String:
	if not b._active:
		return "-"
	if not b._cursor.is_finite():
		return "native-region"
	var path := "cursor-walk"
	if b._visible_atlas != null:
		path = "atlas+large"
	elif b._quick:
		if b._tool == Tool.TRENCH and b._brush_kind == STAMP:
			path = "stamp-slices"
		else:
			path = "large-batch" if b._tool in b._ranges.LARGE else "batch"
	if b._tool == Tool.HMG and MgNest.lip_on and b.command.trench.runs != null:
		path += "+lip"
	if b._projects_cursor():
		path += "+projection"
	return path + ("+edge" if b._detail != null else "")

func follow_case(c, b, monitor, camera: Camera3D, origin: Transform3D, tool: int, brush: int) -> bool:
	await wait_frames(1)
	c.build_mode = false
	b.tick(0.0)
	c.tool = tool
	if tool == Tool.TRENCH:
		c._brush_kind = brush
	c.build_mode = true
	var started := Time.get_ticks_usec()
	var first := 0
	var first_us := 0
	var stop := 0
	var moved := 0
	var hidden := 0
	var stop_hidden := 0
	var overflow := 0
	var error := -1.0
	var total_us := 0
	var peak_us := 0
	var move_us := 0
	var offset := 0.0
	var direction := 1.0
	var start := Vector2.INF
	var previous := Vector2.INF
	for phase in 3:
		# Cold selection, fast translation, then a fixed world-space target.
		var limit: int = [72, MOVE_FRAMES, 36][phase]
		for i in limit:
			await wait_frames(1)
			if phase == 1:
				offset += direction * STEP_M
			camera.global_transform = origin.translated(Vector3.RIGHT * offset)
			camera.force_update_transform()
			var at: Vector3 = c._area_at() if c.area_tool() else c._ground_under_mouse()
			var target := Vector2(at.x, at.z)
			var costs: Dictionary = monitor._costs
			b.tick(DELTA)
			b.idle_step(true)
			await RenderingServer.frame_post_draw
			var us := 0
			for key in COSTS:
				us += int(costs.get(key, 0))
			total_us += us
			peak_us = maxi(peak_us, us)

			var aligned: bool = b._active and b._tool == tool and b._team == c.team and target.is_finite() and b._cursor.distance_to(target) <= EPS
			var visible: bool = aligned and b._published.is_finite() and b._pass.is_visible_in_tree() and b._fade > 0.0
			var centre: Vector2 = b._published
			if visible and c._bf_range_fade:
				var circle: Vector3 = b._mat.get_shader_parameter("bp_circle")
				visible = circle.z == b.RADIUS_M
				centre = Vector2(circle.x, circle.y)
			var deviation := centre.distance_to(target) if visible else INF

			if phase == 0 and visible:
				first = i + 1
				first_us = Time.get_ticks_usec() - started
				start = target
				previous = target
				direction = -1.0 if start.x > 0.0 else 1.0
				break
			if phase > 0 and visible:
				error = maxf(error, deviation)
				if c._bf_range_fade and b._published.distance_to(target) > b.BUFFER_M:
					overflow += 1
			if phase == 1:
				move_us = maxi(move_us, us)
				if aligned and target.distance_to(previous) > 0.05:
					moved += 1
				previous = target
				if not visible:
					hidden += 1
			elif phase == 2:
				if not visible:
					stop_hidden += 1
				var pending: bool = b._walking or (b._detail != null and b._detail.waiting)
				pending = pending or RenderingServer.frame_pre_draw.is_connected(b._publish_move)
				if deviation <= EPS and target.distance_to(previous) <= EPS and not pending:
					stop = i + 1
					break
		if phase == 0 and first == 0:
			break
	var label: String = Tool.find_key(tool)
	if tool == Tool.TRENCH:
		label = "STAMP" if brush == STAMP else "TRENCH_LINE"
	var travel := start.distance_to(previous) if start.is_finite() and previous.is_finite() else 0.0
	var ok: bool = first > 0 and moved == MOVE_FRAMES and travel > b.BUFFER_M * 2.0 and stop > 0 and hidden == 0 and stop_hidden == 0
	if c._bf_range_fade:
		ok = ok and error >= 0.0 and error <= EPS and overflow == 0
	if tool == Tool.TRENCH:
		ok = ok and b._brush_kind == brush and c.brush_active()
	print("PROBE follow %s %s first=%df/%dus move=%d@%.1fm err=%.2fm hide=%d overflow=%d stop=%df hide=%d us=%d/%d/%d%s" %
			[label, follow_path(b), first, first_us, moved, travel, error, hidden, overflow, stop, stop_hidden,
			total_us, peak_us, move_us, "" if ok else " FAIL"])
	return ok

func probe():
	if TrenchBrush.is_line(STAMP) or not TrenchBrush.is_line(LINE) or TrenchBrush.width_of(LINE) <= 0.0:
		return "Unexpected native stamp/line classification"
	var c = g.command
	var b = c.build_mask
	if not b.has_method("_bf_locate"):
		return "Range extension missing"
	var bp = c._bf_placement
	bp._api.set_setting("diagnostics", true)
	var monitor = bp._diagnostics
	if monitor == null:
		return "Range timings unavailable"

	var tree := get_tree()
	var camera: Camera3D = g.camera
	var paused := tree.paused
	var mode := camera.process_mode
	var origin := camera.global_transform
	var original: int = c._brush_kind
	tree.paused = true
	camera.process_mode = Node.PROCESS_MODE_DISABLED
	print("PROBE follow fade=", c._bf_range_fade, " step_m=", STEP_M, " stamp/line=3/0 us=total/peak/move_peak")
	var failed := PackedStringArray()
	for tool in [Tool.HMG, Tool.TOWER, Tool.RADAR, Tool.TANKPIT, Tool.BUNKER_FORT,
			Tool.MINE, Tool.CWALL, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO]:
		if tool == Tool.TOWER and not c.tool_available(Tool.TOWER):
			print("PROBE follow TOWER SKIP tool_available=false (unavailable in this match)")
			continue
		if not await follow_case(c, b, monitor, camera, origin, tool, -1):
			failed.append(Tool.find_key(tool))
	for brush in [STAMP, LINE]:
		if not await follow_case(c, b, monitor, camera, origin, Tool.TRENCH, brush):
			failed.append("STAMP" if brush == STAMP else "TRENCH_LINE")

	await wait_frames(1)
	c.build_mode = false
	b.tick(0.0)
	c._brush_kind = original
	camera.global_transform = origin
	camera.process_mode = mode
	tree.paused = paused
	bp._api.set_setting("diagnostics", false)
	return "" if failed.is_empty() else "Follow coverage failed: " + ", ".join(failed)
