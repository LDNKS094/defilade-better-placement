const Tool = CommandLayer.Tool
const PIT_PREVIEW_ONE := false
const PIT_PREVIEW_FOUR_WAY := false
const PIT_POINTS := [
	Vector3(-149.7, 0, 313.9), Vector3(-107.5, 0, 81.9), Vector3(-312.9, 0, 504.2),
]

func split_setup(api) -> bool:
	return api.where() == "battle"

func _pit_preview_ghost(c: CommandLayer) -> int:
	var v := PackedVector3Array()
	var n := PackedVector3Array()
	var colors := PackedColorArray()
	c._ghost_area(v, n, colors)
	return v.size()

func _pit_preview_clean(c: CommandLayer, batch: bool) -> bool:
	return not c._bf_read_pit_preview and not g.has_meta("bp_pit_preview") and g.arena.plan._batch_on == batch

func _pit_preview_samples(c: CommandLayer, point: Vector3, why: String) -> String:
	g.look_at_ground(point)
	c._test_ground = point
	await wait_frames(8)
	if c._bf_has_anchor() or c._area_at() != point:
		return "PIT fixture did not retain unanchored cursor: " + str(c._area_at())
	var samples: Array[int] = []
	var preflight := c._area_error(point, c._pit_yaw())
	if preflight != why:
		return "PIT native witness changed: %s expected=%s actual=%s" % [point, why, preflight]
	for i in 12:
		var batch: bool = g.arena.plan._batch_on
		c._bf_pit_key.clear()
		var start := Time.get_ticks_usec()
		var vertices := _pit_preview_ghost(c)
		samples.append(Time.get_ticks_usec() - start)
		if vertices == 0 or c._bf_pit_key.is_empty() or c._bf_pit_why != preflight or not _pit_preview_clean(c, batch):
			return "PIT ghost did not match native preflight or leaked preview state: " + str(point)
		await wait_frames(1)
	samples.sort()
	print("PROBE pit preview point=", point, " reason=", why, " samples=", samples.size(),
		" ghost_median_us=", samples[samples.size() / 2], " ghost_peak_us=", samples.back())
	return ""

func _pit_preview_tooltip(c: CommandLayer, state: Dictionary) -> void:
	var point := c._area_at()
	var batch: bool = g.arena.plan._batch_on
	c._bf_pit_key.clear()
	c.set_meta("test_pit_near", 0)
	if _pit_preview_ghost(c) == 0 or c._bf_pit_key.is_empty() or c._bf_pit_why != "" or c.get_meta("test_pit_near") != 1:
		state.error = "Legal ghost did not perform exactly one nearby-box query"
		return
	var key: Array = c._bf_pit_key.duplicate()
	c.set_meta("test_pit_reason_reads", 0)
	c._draw_area_why()
	if c.get_meta("test_pit_reason_reads") != 1 or c.get_meta("test_pit_near") != 1 or c._bf_pit_key != key:
		state.error = "Tooltip did not read and reuse the same-frame ghost verdict"
		return
	var box: int = g.arena.add_box(point + Vector3.UP, Vector3(5, 3, 5), null, {})
	if box < 0:
		state.error = "Could not install PIT preflight obstacle"
		return
	state.box = box
	var blocked := c._area_error(point, c._pit_yaw())
	state.blocked = blocked
	if blocked != "SOMETHING IN THE WAY" or c._bf_pit_why != "" or c._bf_pit_key != key or not _pit_preview_clean(c, batch):
		state.error = "Same-frame formal preflight reused or replaced the cached green verdict: " + blocked

func probe():
	for i in 1800:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and is_instance_valid(g.command) and g.command.has_method("_bf_has_anchor"):
			break
		await wait_frames(1)
	var c: CommandLayer = g.command
	var role := "LOCAL" if PIT_PREVIEW_ONE else "WINDOW"
	if not is_instance_valid(c) or c.get_meta("test_role", "") != role or g.supply.fobs.size() < 2:
		return "PIT preview missing role " + role
	if c._bf_free_rotation == PIT_PREVIEW_FOUR_WAY:
		return "PIT preview loaded the wrong rotation setting"
	print("PROBE pit preview role=", role, " four_way=", PIT_PREVIEW_FOUR_WAY)
	c.build_mode = true
	c.tool = Tool.TANKPIT
	for i in PIT_POINTS.size():
		var expected := "SOMETHING IN THE WAY" if i == 2 else ""
		var error := await _pit_preview_samples(c, PIT_POINTS[i], expected)
		if error != "":
			return error

	var point: Vector3 = PIT_POINTS[0]
	g.look_at_ground(point)
	c._test_ground = point
	await wait_frames(8)
	var state := {"error": "", "box": -1, "blocked": ""}
	var overlay: CanvasItem = c._ui_overlay
	var draw := _pit_preview_tooltip.bind(c, state)
	overlay.draw.connect(draw, CONNECT_ONE_SHOT)
	overlay.queue_redraw()
	await RenderingServer.frame_post_draw
	if overlay.draw.is_connected(draw):
		overlay.draw.disconnect(draw)
	if state.box < 0:
		return state.error if state.error != "" else "PIT tooltip draw callback did not run"
	if state.error != "":
		g.arena.remove_box(state.box)
		return state.error
	await wait_frames(1)
	_pit_preview_ghost(c)
	var updated: bool = c._bf_pit_why == state.blocked
	g.arena.remove_box(state.box)
	c.remove_meta("test_pit_near")
	c.remove_meta("test_pit_reason_reads")
	if not updated:
		return "PIT ghost retained the prior-frame green verdict after obstacle addition"
	await wait_frames(1)
	_pit_preview_ghost(c)
	if c._bf_pit_why != "":
		return "PIT ghost did not recover after removing the obstacle"

	c.tool = Tool.WIRE
	await wait_frames(3)
	c.tool = Tool.TANKPIT
	await wait_frames(3)
	if _pit_preview_ghost(c) == 0 or c._bf_pit_why != "":
		return "PIT did not recover after tool re-entry"

	var bp = c._bf_placement
	var control := InputEventKey.new()
	control.keycode = KEY_CTRL
	control.pressed = true
	Input.parse_input_event(control)
	var left := InputEventMouseButton.new()
	left.button_index = MOUSE_BUTTON_LEFT
	left.pressed = true
	left.ctrl_pressed = true
	Input.parse_input_event(left)
	Input.flush_buffered_events()
	bp._anchor = point
	c._dragging = true
	c._pit_press = point
	c._test_ground = point + Vector3(10, 0, 10)
	_pit_preview_ghost(c)
	var yaw: float = c._pit_yaw()
	var oblique: bool = is_finite(yaw) and not is_zero_approx(sin(yaw)) and not is_zero_approx(cos(yaw))
	var drag_at := c._area_at()
	var actual := c._area_error(drag_at, yaw)
	var matched: bool = c._bf_pit_why == actual
	c._dragging = false
	bp._end_drag()
	c._pit_press = Vector3.INF
	c.build_mode = false
	var release := left.duplicate() as InputEventMouseButton
	release.pressed = false
	Input.parse_input_event(release)
	var control_up := control.duplicate() as InputEventKey
	control_up.pressed = false
	Input.parse_input_event(control_up)
	Input.flush_buffered_events()
	if not is_finite(yaw) or oblique == PIT_PREVIEW_FOUR_WAY:
		return "PIT drag did not follow configured rotation mode: " + str(yaw)
	if not matched:
		return "Dragged PIT ghost disagrees with formal preflight"
	print("PROBE pit preview tooltip_reused=true fresh_preflight=", state.blocked,
		" fresh_ghost=true recovered=true reentered=true drag_yaw=", yaw, " drag_reason=", actual)
	return ""
