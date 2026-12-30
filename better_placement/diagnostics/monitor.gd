extends CanvasLayer

# Main-thread wall time, including native calls made inside each measured path.
const LOG_PATH := "user://better_placement_perf.jsonl"
const FRAME_US := 40000
const PATH_US := 8000
const BEFORE := 4
const AFTER := 3
const WINDOW_US := 3000000
const DISPLAY_ERROR_M := 0.01

var _label := Label.new()
var _file: FileAccess
var _last := 0
var _next_hud := 0
var _next_flush := 0
var _costs := {}
var _children: Array[int] = []
var _context := {}
var _history := []
var _peaks := []
var _tail := 0
var _overhead := 0
var _hud_format: String
var _range_mask
var fob_tick_target := Vector2.INF
var _display_tool := -1
var _display := {}
var _display_seen := false
var _display_lag := 0
var _next_display := 0

# Use one scope per function. Locals in the same function can be freed in
# declaration order. Separate function returns unwind in nesting order.
# The stack holds durations only, never a reference back to the scope.
class Scope extends RefCounted:
	var owner: Node
	var key: StringName
	var start: int

	func _init(monitor: Node, category: StringName) -> void:
		owner = monitor
		key = category
		start = Time.get_ticks_usec()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			owner.finish(key, Time.get_ticks_usec() - start)

func measure(category: StringName) -> Scope:
	_children.append(0)
	return Scope.new(self, category)

func finish(category: StringName, elapsed: int) -> void:
	var exclusive: int = elapsed - _children.pop_back()
	_costs[category] = _costs.get(category, 0) + exclusive
	if not _children.is_empty():
		_children[-1] += elapsed

func placement(c: CommandLayer) -> void:
	_range_mask = c.build_mask
	fob_tick_target = Vector2.INF
	if c.build_mode:
		_context.tool = CommandLayer.Tool.find_key(c.tool)
		_context.drag = c._dragging

func background(tool: int) -> void:
	_context.background = CommandLayer.Tool.find_key(tool)

func samples(count: int) -> void:
	_context.new_samples = _context.get("new_samples", 0) + count

# Range work may span hundreds of ordinary frames without triggering a spike.
var _versions := {}
var _waiting := {}

func _event(data: Dictionary) -> void:
	if _file == null:
		return
	if not _context.has("range_events"):
		_context.range_events = []
	_context.range_events.append(data)

func _display_frame(now: int) -> void:
	var fob_target := fob_tick_target
	fob_tick_target = Vector2.INF
	var tool := -1
	if is_instance_valid(_range_mask) and is_instance_valid(_range_mask.command) and _range_mask.command.build_mode:
		tool = _range_mask.command.tool
	if tool != _display_tool:
		_report_display()
		_display_tool = tool
		_display_seen = false
		_display_lag = 0
		_next_display = now + WINDOW_US
	if tool < 0:
		return
	if not _range_mask._sample_display(self, fob_target):
		_display_lag = 0
	if now >= _next_display:
		_report_display()
		_next_display = now + WINDOW_US

func range_display(visible: bool, error_m: float, input_delta_m: float) -> void:
	if _display.is_empty():
		_display = {"kind":"display", "tool":CommandLayer.Tool.find_key(_display_tool),
				"frames":0, "hidden":0, "cold_hidden":0, "max_error_m":0.0, "max_lag_frames":0,
				"max_input_delta_m":0.0, "window_overflow_frames":0}
	_display.frames += 1
	_display.max_input_delta_m = maxf(_display.max_input_delta_m, input_delta_m)
	if visible:
		_display_seen = true
		_display.max_error_m = maxf(_display.max_error_m, error_m)
		if _range_mask.command._bf_range_fade:
			var circle: Vector3 = _range_mask._mat.get_shader_parameter("bp_circle")
			if circle.z > 0.0:
				var published: Vector2 = _range_mask._published
				var buffer_m: float = _range_mask.BUFFER_M
				if not published.is_finite() or published.distance_squared_to(Vector2(circle.x, circle.y)) > buffer_m * buffer_m:
					_display.window_overflow_frames += 1
	else:
		_display.hidden += 1
		if not _display_seen:
			_display.cold_hidden += 1
	if _display_seen and (not visible or error_m > DISPLAY_ERROR_M):
		_display_lag += 1
		_display.max_lag_frames = maxi(_display.max_lag_frames, _display_lag)
	else:
		_display_lag = 0

func _report_display() -> void:
	if not _display.is_empty():
		_event(_display)
		_display = {}

func round_started(mask, fresh: bool, reuse: bool, local: bool, changes: Array[Rect2]) -> void:
	var cache = mask._ranges
	var slot: Vector2i = mask._round_slot
	var state: Array = cache.states[slot]
	var parts := {"rules": state[0], "geometry": cache._geometry, "boxes": cache._obstacles,
			"facilities": hash(state[1]), "links": hash(state[2]), "posts": hash(state[3])}
	if mask._tool == CommandLayer.Tool.FOB:
		parts.geometry = cache._fob_geometry
		parts.erase("boxes")
	elif mask._tool == CommandLayer.Tool.OUTPOST:
		parts.rules = cache.selected
		parts.world = cache._world
	if state.size() > 4:
		for k in ["lines", "works", "road_blocks", "pits"]:
			parts[k] = hash(state[4][k])
	var changed := []
	var previous: Dictionary = _versions.get(slot, {})
	for k in parts:
		if previous.has(k) and previous[k] != parts[k]:
			changed.append(k)
	_versions[slot] = parts
	var mode := "reuse" if reuse else "full"
	var area := 0.0
	if not reuse and local:
		mode = "local"
		for rect in changes:
			area += rect.get_area()
	_event({"kind":"round", "tool":CommandLayer.Tool.find_key(mask._tool), "background":mask._background,
			"fresh":fresh, "mode":mode, "changed":changed, "rects":changes.size(), "sum_m2":roundi(area)})

func pending(mask, move: bool) -> void:
	if mask._background:
		return
	if _waiting.is_empty():
		_waiting = {"tool":CommandLayer.Tool.find_key(mask._tool), "start":Time.get_ticks_usec(),
				"moves":0, "restarts":0, "steps":0}
	elif move:
		_waiting.moves += 1
	else:
		_waiting.restarts += 1

func range_step() -> void:
	if not _waiting.is_empty():
		_waiting.steps += 1

func resolved(published: bool) -> void:
	if _waiting.is_empty():
		return
	_waiting.wait_us = Time.get_ticks_usec() - _waiting.start
	_waiting.kind = "published" if published else "cancelled"
	if _waiting.wait_us >= FRAME_US or _waiting.restarts or not published:
		_event(_waiting)
	_waiting = {}

func _ready() -> void:
	layer = 110
	_hud_format = get_parent()._locale.text(get_parent()._locale.PERF_HUD)
	_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label.position = Vector2(16, 100)
	_label.add_theme_font_size_override("font_size", 15)
	_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_label.add_theme_constant_override("outline_size", 5)
	_label.text = "Better Placement"
	add_child(_label)
	_file = FileAccess.open(LOG_PATH, FileAccess.READ_WRITE if FileAccess.file_exists(LOG_PATH) else FileAccess.WRITE)
	if _file == null:
		push_error("Better Placement cannot open %s (%s)" % [LOG_PATH, FileAccess.get_open_error()])
		return
	_file.seek_end()
	_file.store_line(JSON.stringify({"session": Time.get_datetime_string_from_system(), "units": "us",
			"frame_threshold": FRAME_US, "path_threshold": PATH_US, "before": BEFORE, "after": AFTER}))
	_file.flush()
	_last = Time.get_ticks_usec()
	RenderingServer.frame_post_draw.connect(_frame)

func _exit_tree() -> void:
	if RenderingServer.frame_post_draw.is_connected(_frame):
		RenderingServer.frame_post_draw.disconnect(_frame)
	resolved(false)
	if _file != null:
		_report_display()
		if _context.has("range_events"):
			_frame(true)
		_file.close()

func _frame(closing := false) -> void:
	var now := Time.get_ticks_usec()
	var interval := now - _last
	_last = now
	if not closing:
		_display_frame(now)
	var total := 0
	var hottest := ""
	var longest := 0
	for key in _costs:
		total += _costs[key]
		if _costs[key] > longest:
			longest = _costs[key]
			hottest = key
	var spike := not closing and (interval >= FRAME_US or total >= PATH_US)
	var row := {"frame": Engine.get_process_frames(), "time": now, "frame_us": interval,
			"bp_us": total, "paths": _costs, "context": _context, "spike": spike, "monitor_us": _overhead}
	var event := _context.has("range_events")
	if spike or event:
		row.clock = Time.get_time_string_from_system()
	_costs = {}
	_context = {}
	if spike or event or _tail > 0:
		for previous in _history:
			_file.store_line(JSON.stringify(previous))
		_history.clear()
		_file.store_line(JSON.stringify(row))
		_tail = AFTER if spike else maxi(0, _tail - 1)
		if (_tail == 0 and not event) or now >= _next_flush:
			_file.flush()
			_next_flush = now + 1000000
	else:
		_history.append(row)
		if _history.size() > BEFORE:
			_history.pop_front()
	if closing:
		return
	_peaks.append([now, interval, total, hottest])
	while not _peaks.is_empty() and now - _peaks[0][0] > WINDOW_US:
		_peaks.pop_front()
	if now >= _next_hud:
		_next_hud = now + 200000
		var peak_frame := 0
		var peak_bp := 0
		var hotspot := "-"
		for sample: Array in _peaks:
			peak_frame = maxi(peak_frame, sample[1])
			if sample[2] > peak_bp:
				peak_bp = sample[2]
				hotspot = sample[3]
		_label.text = _hud_format % [
				Engine.get_frames_per_second(), interval / 1000.0, total / 1000.0, peak_frame / 1000.0, peak_bp / 1000.0, hotspot]
	_overhead = Time.get_ticks_usec() - now
