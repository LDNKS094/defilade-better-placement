const Tool = CommandLayer.Tool
const RANGE_PERFORMANCE_BASELINE := false
const RANGE_PERFORMANCE_ONE := false
const RANGE_PERFORMANCE_LOADING := false
const RANGE_TOOLS := [
	Tool.BUNKER_FORT, Tool.TANKPIT, Tool.FOB, Tool.OUTPOST, Tool.TOWER, Tool.RADAR,
	Tool.TRENCH, Tool.WIRE, Tool.TANKTRAP, Tool.HESCO, Tool.MINE, Tool.CWALL, Tool.HMG,
	Tool.BARRACKS, Tool.FACTORY, Tool.RESEARCH, Tool.HELIPAD, Tool.MEDIC_TENT, Tool.DOCKS, Tool.SILO,
]
const PERF_SHORE := Vector3(-437.8, 0, 182.2)
const PERF_PIT := Vector3(-275, 0, 354)
const PERF_FRAME_P95_US := 4000
const PERF_FRAME_MAX_US := 12000
const PERF_COLD_US := 200000
const PERF_WARM_US := 100000
const PERF_FOLLOW_US := 50000
const PERF_BUFFER_M := 8.0

class RangeClock extends RefCounted:
	var stage := "outside"
	var phases := {}
	var wait_frames := {}
	var pre_draw_us := -1
	var workers := {}
	var edge_jobs := []

	func mark_pre_draw() -> void:
		pre_draw_us = Time.get_ticks_usec()

	func dispatched(worker, tool: int, team: int, tiles: int) -> void:
		workers[str(worker.get_instance_id())] = {"tool": tool, "team": team, "tiles": tiles,
			"dispatch_stage": stage, "dispatch_us": Time.get_ticks_usec(), "path": "unobserved"}

	func returned(worker, path: String, retiring: bool) -> void:
		var entry: Dictionary = workers.get(str(worker.get_instance_id()), {})
		if entry.is_empty():
			return
		if path in ["drain", "empty", "close"]:
			entry.join_us = Time.get_ticks_usec()
			entry.join_stage = stage
			entry.join_path = path
		if entry.path != "unobserved":
			return
		entry.return_us = Time.get_ticks_usec()
		entry.return_stage = stage
		entry.path = path
		entry.retiring = retiring
		entry.start_us = worker.perf_started_us
		entry.ready_us = worker.perf_ready_us

	func balanced() -> bool:
		var totals := {}
		for costs: Dictionary in phases.values():
			for frame in costs:
				totals[frame] = totals.get(frame, 0) + costs[frame].get("total", 0)
		for frame in frames:
			if frames[frame].get("total", 0) != totals.get(frame, 0):
				return false
		return depth == 0

	var frames := {}
	var buckets := {}
	var depth := 0
	var uploads := 0
	var publications := []
	var windows := []

	class Slice extends RefCounted:
		var clock
		var kind: String
		var phase: String
		var root: bool
		var started: int
		var frame: int
		var first_publication: int
		var published_mask: BuildMask

		func _init(owner, label: String, mask: BuildMask) -> void:
			clock = owner
			phase = owner.stage
			kind = label
			published_mask = mask
			first_publication = owner.publications.size()
			root = clock.depth == 0
			clock.depth += 1
			frame = Engine.get_process_frames()
			started = Time.get_ticks_usec()

		func _notification(what: int) -> void:
			if what == NOTIFICATION_PREDELETE:
				clock.finish(frame, kind, Time.get_ticks_usec() - started, root, phase)
				if published_mask != null:
					clock.confirm(published_mask, first_publication)

	func measure(kind: String, mask: BuildMask = null) -> Slice:
		return Slice.new(self, kind, mask)

	func finish(frame: int, kind: String, us: int, root: bool, phase: String) -> void:
		depth -= 1
		_accumulate(frames, frame, kind, us, root)
		_accumulate(phases.get_or_add(phase, {}), frame, kind, us, root)

	func _accumulate(target: Dictionary, frame: int, kind: String, us: int, root: bool) -> void:
		var row: Dictionary = target.get_or_add(frame, {})
		row[kind] = row.get(kind, 0) + us
		row[kind + ".calls"] = row.get(kind + ".calls", 0) + 1
		if root:
			row.total = row.get("total", 0) + us

	func uploaded(mask: BuildMask, detail: bool) -> void:
		uploads += 1
		if mask._discs.is_empty() or mask._background:
			return
		var disc: Vector3 = mask._discs[0]
		publications.append([mask._tool, Engine.get_process_frames(), Time.get_ticks_usec(),
			disc.x, disc.y, detail, mask._walking, false, -1, mask.get_instance_id()])

	func confirm(mask: BuildMask, first: int) -> void:
		if first >= publications.size():
			return
		var visible: bool = mask._active and mask._fade > 0.0 and mask._pass.is_visible_in_tree() and mask.command.tool == mask._tool
		var now := Time.get_ticks_usec()
		for i in range(first, publications.size()):
			var upload: Array = publications[i]
			if upload[9] == mask.get_instance_id():
				upload[7] = visible
				upload[8] = now

	func window(mask: BuildMask, active: int, resolved: int, center: int) -> void:
		var started := Time.get_ticks_usec()
		var disc: Vector3 = mask._discs[0]
		var atlas = mask._visible_atlas
		windows.append([Engine.get_process_frames(), disc.x, disc.y, active, resolved, center, atlas != null,
			atlas._task >= 0 if atlas != null else false])
		cell("pit_window_observer", Time.get_ticks_usec() - started)

	func cell(kind: String, us: int) -> void:
		var bucket: Array = buckets.get_or_add(kind, [0, 0])
		bucket[0] += 1
		bucket[1] += us

var perf_api
# Include range_performance_facility
var perf_clock := RangeClock.new()
var perf_rows := []
var perf_failures: Array[String] = []
var perf_skips := {}
var perf_fort_coverage: Array[int] = [0, 0, 0, 0, 0, 0]
var perf_ready := {}
var perf_begin_us := 0

func split_setup(api) -> bool:
	perf_api = api
	api.register_battle_action("range_perf_base", _facility_fixture)
	return api.where() == "battle"

func _perf_set_point(c: CommandLayer, at: Vector3) -> void:
	if "_test_ground" in c:
		c._test_ground = at
	else:
		c._ground_kept = at
	g.look_at_ground(at)

func _perf_pct(samples: Array, fraction: float) -> int:
	if samples.is_empty():
		return -1
	var sorted := samples.duplicate()
	sorted.sort()
	return sorted[clampi(ceili(sorted.size() * fraction) - 1, 0, sorted.size() - 1)]

func _perf_observe(c: CommandLayer, target: Vector3) -> Dictionary:
	var b = c.build_mask
	var point := Vector2(target.x, target.z)
	var visible: bool = b._tool == c.tool and b._active and b._fade > 0 and b._pass.is_visible_in_tree()
	var pending: bool = b._walking or b._dirty
	if b.has_method("_publish_move"):
		pending = pending or RenderingServer.frame_pre_draw.is_connected(b._publish_move)
	if "_detail" in b and b._detail != null:
		pending = pending or b._detail.waiting
	var grid = b._mat.get_shader_parameter("bp_grid")
	var circle = b._mat.get_shader_parameter("bp_circle")
	var covered := visible
	if visible and grid is Vector3 and grid.z > 0:
		var rectangle := Rect2(b._origin + Vector2(grid.x, grid.y) * BuildMask.CELL_M,
			Vector2.ONE * grid.z * BuildMask.CELL_M * 0.5)
		covered = rectangle.has_point(point)
		if circle is Vector3 and circle.z > 0:
			covered = covered and point.distance_to(Vector2(circle.x, circle.y)) < circle.z
	var requested := point
	if visible and "_next_circle" in b and b._next_circle.z > 0.0:
		requested = Vector2(b._next_circle.x, b._next_circle.y)
	var published: Vector2 = b._published if "_published" in b else Vector2.INF
	var drift := published.distance_to(requested) if visible and published.is_finite() else -1.0
	var overflow := visible and (drift > PERF_BUFFER_M or not covered)
	var atlas = b._visible_atlas if "_visible_atlas" in b else null
	return {"visible": visible, "covered": covered, "pending": pending, "uploads": perf_clock.uploads,
		"overflow": overflow, "drift_m": drift, "requested": str(requested), "published": str(published),
		"atlas": atlas != null, "detail_wait": b._detail != null and b._detail.waiting if "_detail" in b else false}

func _perf_wait(c: CommandLayer, point: Vector3, stage: String, limit: int) -> Dictionary:
	perf_clock.stage = stage
	var begin := Time.get_ticks_usec()
	var first := -1
	var settled := -1
	var first_frame := Engine.get_process_frames()
	var last_draw := first_frame
	var initial := perf_clock.uploads
	var seen := {}
	var previous := begin
	var intervals := []
	var samples := []
	var resumed := begin
	while Time.get_ticks_usec() - begin < 2400000:
		await RenderingServer.frame_post_draw
		last_draw = Engine.get_process_frames()
		seen = _perf_observe(c, point)
		var now := Time.get_ticks_usec()
		var elapsed := now - begin
		intervals.append(now - previous)
		# The first interval starts at wait entry, subsequent ones at process_frame.
		var pre := perf_clock.pre_draw_us
		samples.append([last_draw, resumed, pre if pre >= resumed else -1, now])
		previous = now
		if seen.covered and first < 0:
			first = elapsed
		if seen.covered and not seen.pending and (RANGE_PERFORMANCE_BASELINE or stage.ends_with("_stop") or perf_clock.uploads > initial):
			settled = elapsed
			break
		await get_tree().process_frame
		resumed = Time.get_ticks_usec()
	perf_clock.wait_frames[stage] = samples
	var data := _perf_result(stage, first_frame, last_draw)
	data.merge({"first_us": first, "complete_us": settled, "state": seen,
		"wall_p95_us": _perf_pct(intervals, 0.95), "wall_peak_us": _perf_pct(intervals, 1.0)}, true)
	if settled < 0 and not RANGE_PERFORMANCE_BASELINE:
		_perf_fail(stage + " did not publish a complete view", data)
	elif settled > limit and not RANGE_PERFORMANCE_BASELINE:
		_perf_fail(stage + " complete view exceeded %d us" % limit, data)
	return data

func _perf_result(stage: String, first_frame: int, last: int, continuous := false) -> Dictionary:
	perf_clock.stage = "outside"
	var costs := []
	var fort := {}
	for frame in range(first_frame, last + 1):
		var sample: Dictionary = perf_clock.frames.get(frame, {})
		if sample.has("total"):
			costs.append(sample.total)
		for label in ["fort_base", "fort_edge"]:
			if sample.has(label):
				var detail: Array = fort.get_or_add(label, [0, 0, 0])
				detail[0] += sample[label + ".calls"]
				detail[1] += sample[label]
				detail[2] = maxi(detail[2], sample[label])
	var result := {"stage": stage, "first_frame": first_frame, "last_frame": last,
		"main_p95_us": _perf_pct(costs, 0.95),
		"main_peak_us": _perf_pct(costs, 1.0),
		"main_sample_frames": costs.size(), "p95_gated": continuous and costs.size() >= 20, "fort_slices": fort}
	if not RANGE_PERFORMANCE_BASELINE and costs.is_empty():
		_perf_fail(stage + " has no range timing hooks", result)
	if not RANGE_PERFORMANCE_BASELINE and ((result.p95_gated and result.main_p95_us > PERF_FRAME_P95_US) or result.main_peak_us > PERF_FRAME_MAX_US):
		_perf_fail(stage + " main-thread range cost exceeded budget", result)
	return result

func _perf_fail(reason: String, data: Dictionary) -> void:
	perf_failures.append(reason)
	var summary := data.duplicate()
	summary.erase("samples")
	summary.erase("inputs")
	print("PROBE range-performance RED ", reason, " ", JSON.stringify(summary))

func _perf_witness(c: CommandLayer, near: Vector3, want := -1) -> Vector2i:
	var b = c.build_mask
	var centre := Vector2i(((Vector2(near.x, near.z) - b._origin) / BuildMask.CELL_M).floor())
	for dy in range(-7, 8, 2):
		for dx in range(-7, 8, 2):
			var cell := centre + Vector2i(dx, dy)
			if not Rect2i(0, 0, b._n, b._n).has_point(cell):
				continue
			var k: int = cell.y * b._n + cell.x
			if b._cand[k] and b._asked[k] and (want < 0 or b._asked[k] == want):
				return cell
	return Vector2i(-1, -1)

func _perf_ground(c: CommandLayer, cell: Vector2i) -> Vector3:
	var b = c.build_mask
	var p: Vector2 = b._origin + (Vector2(cell) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	return Vector3(p.x, 0, p.y)

func _perf_verify(c: CommandLayer, cell: Vector2i, expected: int, stage: String) -> void:
	if RANGE_PERFORMANCE_BASELINE:
		return
	if cell.x < 0:
		_perf_fail(stage + " has no resolved correctness witness", {})
		return
	var at := _perf_ground(c, cell)
	var b = c.build_mask
	var yaw := TankPit._yaw_for(g, at, c.team) if c.tool == Tool.TANKPIT else INF
	var why := c._area_error(at, yaw)
	var answer: int = 2 if why in ["", "NOT ENOUGH SUPPLY"] else 1
	var actual: int = b._asked[cell.y * b._n + cell.x]
	var grid = b._mat.get_shader_parameter("bp_grid")
	var texture: Texture2D = b._mat.get_shader_parameter("bp_detail" if grid is Vector3 and grid.z > 0 else "mask")
	var pixel: Vector2i = (cell - Vector2i(grid.x, grid.y)) * 2 if grid is Vector3 and grid.z > 0 else cell
	var image := texture.get_image() if texture != null else null
	var uploaded := -1
	if image != null and Rect2i(Vector2i.ZERO, image.get_size()).has_point(pixel):
		uploaded = 2 if image.get_pixelv(pixel).r > 0.0 else 1
	if answer != actual or answer != uploaded or (expected > 0 and answer != expected):
		_perf_fail(stage + " native, resolved and uploaded witnesses differ",
			{"at": str(at), "native": why, "resolved": actual, "uploaded": uploaded, "expected": expected})

func _perf_outpost_ring(c: CommandLayer) -> void:
	var b = c.build_mask
	var sampler = b._sampling
	var box: Rect2i = sampler._outpost_area
	var marks: PackedByteArray = sampler._outpost_ring_water
	var checked := 0
	var shore := 0
	var allowed := 0
	var differences := 0
	var first := ""
	var texture: Texture2D = b._mat.get_shader_parameter("mask")
	var image := texture.get_image() if texture != null else null
	if image == null or not sampler._outpost_auto:
		_perf_fail("Missing automatic outpost mask", {})
		return
	# Check the whole disc independently of the candidate index, including unmarked dry cells.
	for window: Rect2i in b._cells:
		for y in range(window.position.y, window.end.y):
			for x in range(window.position.x, window.end.x):
				var k: int = y * b._n + x
				if not b._cand[k]:
					continue
				var cell := Vector2i(x, y)
				var at := _perf_ground(c, cell)
				var why := c._area_error(at)
				var ok := why in ["", "NOT ENOUGH SUPPLY"]
				checked += 1
				if box.has_point(cell) and not marks.is_empty() and marks[(y - box.position.y) * box.size.x + x - box.position.x]:
					shore += 1
					allowed += int(ok)
				if b._asked[k] != (2 if ok else 1) or b._px[k] != (255 if ok else 0) or (image.get_pixelv(cell).r > 0.0) != ok:
					differences += 1
					if first.is_empty():
						first = "%s %s" % [at, why]
	var stats := {"stage": "outpost_ring_parity", "checked": checked, "shore": shore, "shore_allowed": allowed, "differences": differences, "first": first}
	_perf_record(stats)
	if allowed == 0 or allowed == shore or differences != 0:
		_perf_fail("Automatic outpost shore comparison failed", stats)

func _perf_fort_parity(c: CommandLayer, near: Vector3, stage: String) -> void:
	var b = c.build_mask
	if RANGE_PERFORMANCE_BASELINE:
		return
	var terrain = b._sampling._large._fort_water if b._sampling != null and b._sampling._large != null else null
	if terrain == null or not terrain.has_method("ground_rock"):
		_perf_fail(stage + " has no fort rock snapshot", {})
		return
	var grid: Vector3 = b._mat.get_shader_parameter("bp_grid")
	var texture: Texture2D = b._mat.get_shader_parameter("bp_detail")
	if grid.z <= 0 or texture == null:
		_perf_fail(stage + " has no published half-grid for the fort comparison", {})
		return
	var image := texture.get_image()
	var origin := Vector2i(grid.x, grid.y)
	var centre := Vector2i(((Vector2(near.x, near.z) - b._origin) / BuildMask.CELL_M).floor())
	var radius := FobBunker.REACH + 0.4
	var foot := Rect2(-radius, -radius, radius * 2, radius * 2)
	var hits := [0, 0, 0, 0, 0, 0]
	var mismatches := []
	for dy in range(-8, 9, 2):
		for dx in range(-8, 9, 2):
			var cell := centre + Vector2i(dx, dy)
			if not Rect2i(0, 0, b._n, b._n).has_point(cell):
				continue
			var k: int = cell.y * b._n + cell.x
			if b._cand[k] == 0:
				continue
			for half in [Vector2i.ZERO, Vector2i.ONE]:
				var pixel: Vector2i = (cell - origin) * 2 + half
				if not Rect2i(Vector2i.ZERO, image.get_size()).has_point(pixel):
					continue
				var at := _perf_ground(c, cell) + Vector3(half.x, 0, half.y)
				var rect := Rect2(foot.position + Vector2(at.x, at.z), foot.size)
				var wet := OasisPool.in_way(rect, 0.5)
				var rock := Terraces.rect_on_rock(rect, 0.5)
				var fast_rock: bool = terrain.ground_rock(rect)
				var why := c._area_error(at)
				var legal := why in ["", "NOT ENOUGH SUPPLY"]
				var uploaded := image.get_pixelv(pixel).r > 0.0
				var layer := int(half != Vector2i.ZERO)
				hits[layer] += 1
				hits[2 + int(wet)] += 1
				hits[4 + int(rock)] += 1
				var base_diff: bool = layer == 0 and b._asked[k] != (2 if legal else 1)
				if fast_rock != rock or uploaded != legal or base_diff:
					mismatches.append([str(at), layer, wet, rock, fast_rock, why, uploaded, b._asked[k]])
	var result := {"stage": stage, "counts_base_half_dry_wet_no_rock_rock": hits,
		"differences": mismatches.size(), "first": mismatches.slice(0, 6)}
	_perf_record(result)
	for i in hits.size():
		perf_fort_coverage[i] += hits[i]
	if hits[0] == 0 or hits[1] == 0 or not mismatches.is_empty():
		_perf_fail(stage + " fort raster/rock comparison lacked coverage or differed", result)

func _perf_record(data: Dictionary) -> void:
	perf_rows.append(data)
	var summary := data.duplicate()
	summary.erase("samples")
	summary.erase("inputs")
	print("PROBE range-performance phase ", JSON.stringify(summary))

func _perf_move(c: CommandLayer, targets: Array[Vector3], stage: String) -> Dictionary:
	perf_clock.stage = stage
	var first_frame := Engine.get_process_frames()
	var late := []
	var walls := []
	var samples := []
	var inputs := []
	var first_upload := perf_clock.publications.size()
	var last_draw := first_frame
	var gap := 0
	var hidden := 0
	var overflow := 0
	var previous := Time.get_ticks_usec()
	var start := previous
	var first_visible := -1
	var hidden_us := 0
	for point in targets:
		var input_at := Time.get_ticks_usec()
		var input_frame := Engine.get_process_frames()
		var before := _perf_observe(c, point)
		var mask = c.build_mask
		var previous_centre: Vector2 = mask._published if "_published" in mask else Vector2.INF
		_perf_set_point(c, point)
		var requested := c._area_at() if c.area_tool() else point
		if not requested.is_finite():
			requested = point
		inputs.append([input_at, input_frame, requested.x, requested.z,
			before.visible and before.covered and previous_centre.distance_to(Vector2(requested.x, requested.z)) <= PERF_BUFFER_M])
		await RenderingServer.frame_post_draw
		var now := Time.get_ticks_usec()
		last_draw = Engine.get_process_frames()
		var seen := _perf_observe(c, point)
		var dt := now - previous
		previous = now
		walls.append(dt)
		hidden += int(not seen.visible)
		overflow += int(seen.overflow)
		if not seen.visible:
			hidden_us += dt
		elif first_visible < 0:
			first_visible = now - start
		if first_visible >= 0 or not stage.contains("cold"):
			gap = gap + dt if not seen.visible or seen.overflow else 0
			late.append(gap)
		samples.append([Engine.get_process_frames(), str(point), seen])
		if samples.size() == targets.size():
			perf_clock.stage = "outside"
		await get_tree().process_frame
	var data := _perf_result(stage, first_frame, last_draw, not stage.contains("cold"))
	data.merge({"follow_p95_us": _perf_pct(late, 0.95), "follow_max_us": _perf_pct(late, 1.0),
		"wall_p95_us": _perf_pct(walls, 0.95), "wall_span_us": previous - start, "first_visible_us": first_visible,
		"hidden_us": hidden_us, "hidden_frames": hidden, "overflow_frames": overflow, "samples": samples,
		"inputs": inputs, "first_upload": first_upload, "motion_end_us": previous,
		"overflow_fraction": float(overflow) / maxi(1, samples.size() - hidden)}, true)
	_perf_record(data)
	return data

func _perf_pair(pan: Dictionary, tool: int) -> void:
	if RANGE_PERFORMANCE_BASELINE:
		return
	var durations := []
	var unresolved := 0
	var cold := 0
	var one_frame := 0
	var after_motion := 0
	var transition := []
	var pairs := []
	var first_visible: int = pan.first_visible_us
	var first_input: int = pan.inputs.front()[0]
	for request: Array in pan.inputs:
		var requested := Vector2(request[2], request[3])
		var delay := 0 if request[4] else -1
		var frame_delta := 0 if request[4] else -1
		var draw := -1
		if delay < 0:
			for i in range(pan.first_upload, perf_clock.publications.size()):
				var upload: Array = perf_clock.publications[i]
				if upload[0] != tool or upload[2] < request[0] or not upload[7]:
					continue
				if requested.distance_to(Vector2(upload[3], upload[4])) <= PERF_BUFFER_M:
					delay = upload[8] - request[0]
					frame_delta = upload[1] - request[1]
					draw = i
					break
		pairs.append([request, delay, frame_delta, draw])
		if pan.stage.contains("cold") and (first_visible < 0 or request[0] - first_input < first_visible):
			cold += 1
			if delay >= 0:
				transition.append(delay)
		elif delay < 0:
			unresolved += 1
		else:
			durations.append(delay)
			one_frame += int(frame_delta == 1)
			after_motion += int(request[0] + delay > pan.motion_end_us)
	var result := {"stage": pan.stage + "_paired", "p95_us": _perf_pct(durations, 0.95),
		"max_us": _perf_pct(durations, 1.0), "cold_inputs": cold, "unresolved_inputs": unresolved,
		"one_frame_inputs": one_frame, "after_motion": after_motion, "count": durations.size(),
		"cold_matched": transition.size(), "cold_max_us": _perf_pct(transition, 1.0), "visible_during_motion": first_visible >= 0}
	pan["upload_pairs"] = pairs
	_perf_record(result)
	if tool == Tool.TANKPIT:
		var percentages := []
		var centres := [0, 0, 0]
		var no_atlas := 0
		var below_gate := 0
		for window: Array in perf_clock.windows:
			if window[0] < pan.first_frame or window[0] > pan.last_frame:
				continue
			var percent: int = roundi(float(window[4]) * 100 / maxi(1, window[3]))
			percentages.append(percent)
			centres[clampi(window[5], 0, 2)] += 1
			no_atlas += int(not window[6])
			below_gate += int(window[3] == 0 or window[4] * 4 < window[3] * 3)
		_perf_record({"stage": pan.stage + "_gate_observations", "n": percentages.size(),
			"resolved_min_pct": _perf_pct(percentages, 0.0), "resolved_median_pct": _perf_pct(percentages, 0.5),
			"resolved_max_pct": _perf_pct(percentages, 1.0), "centre_unknown_blocked_clear": centres,
			"below_75_pct": below_gate, "without_atlas": no_atlas})
	if first_visible < 0 or durations.is_empty():
		_perf_fail(result.stage + " never reached measurable visible follow", result)
	elif unresolved > 0 or result.p95_us > PERF_FOLLOW_US:
		_perf_fail(result.stage + " input-to-covering-upload latency exceeded limit", result)

func _perf_tool(c: CommandLayer, tool: int, point: Vector3) -> bool:
	if not c.tool_available(tool):
		var name = Tool.find_key(tool)
		perf_skips[name] = "native tool_available returned false"
		print("PROBE range-performance SKIP ", name, " ", perf_skips[name])
		if not RANGE_PERFORMANCE_BASELINE and tool in [Tool.BUNKER_FORT, Tool.TANKPIT]:
			_perf_fail("Priority range tool unavailable: " + str(name), {})
		return false
	c.tool = tool
	c.build_mode = true
	_perf_set_point(c, point)
	return true

func _perf_gate_mark(name: String, passing: bool) -> void:
	if passing and not perf_ready.has(name):
		perf_ready[name] = [Engine.get_process_frames(), Time.get_ticks_usec() - perf_begin_us]

func _perf_input_clear(viewport: Viewport) -> bool:
	var at := viewport.get_visible_rect().get_center()
	g.command.stage_pointer = at
	var event := InputEventMouseMotion.new()
	event.position = at
	event.global_position = at
	viewport.push_input(event, true)
	return viewport.gui_get_hovered_control() == null

func _perf_setup() -> String:
	var role := "both" if RANGE_PERFORMANCE_ONE else "window"
	var viewport := get_viewport()
	var deadline := perf_begin_us + 150000000
	var next_replay_check := 0
	var replay_logged := false
	while Time.get_ticks_usec() < deadline:
		var scene: bool = not g._menu_backdrop and not g.match_over and is_instance_valid(g.command) and is_instance_valid(g.camera) and g.camera.is_current()
		var initial: bool = is_instance_valid(g.supply) and g.supply.fobs.size() >= 2
		if scene and initial:
			_perf_gate_mark("scene", scene)
			var loading := g.get_node_or_null("Loading") as CanvasLayer
			var outgoing := g.get_node_or_null("LoadingGoing") as CanvasLayer
			var clear := not (loading != null and loading.visible) and not (outgoing != null and outgoing.visible)
			var unlocked: bool = not g._noinput and not get_tree().paused
			var fobs := {}
			for fob: Fob in g.supply.fobs:
				if is_instance_valid(fob) and fob.built:
					fobs[fob.team] = true
			var bases := fobs.has(0) and fobs.has(1)
			var local: bool = perf_api.where() == "both"
			var net = g.net_game
			var peer: bool = local or (net != null and net.catch_secs > 0.0 and not net.catching_up())
			if not local and not peer and clear and unlocked and bases:
				# NetGame's live flag can disagree with the window's completed replay.
				# Each retained fixture has its own log. Only inspect it before timing.
				var now := Time.get_ticks_usec()
				if now >= next_replay_check:
					next_replay_check = now + 20000
					var log := FileAccess.get_file_as_string(OS.get_environment("APPDATA").path_join("test.log"))
					replay_logged = log.contains("[net] live") and log.contains("[net] caught up:")
				peer = replay_logged
			perf_ready["replay_check"] = {"logged": replay_logged, "live": net.is_live() if net != null else false,
				"catching_up": net.catching_up() if net != null else false, "catch_secs": net.catch_secs if net != null else -1.0}
			_perf_gate_mark("loading_clear", clear)
			_perf_gate_mark("input_unlocked", unlocked)
			_perf_gate_mark("initial_bases", bases)
			_perf_gate_mark("live_not_replaying", peer)
			if RANGE_PERFORMANCE_LOADING or (clear and unlocked and bases and peer and _perf_input_clear(viewport)):
				perf_ready.merge({"mode": "loading_pressure" if RANGE_PERFORMANCE_LOADING else "first_playable",
					"role": perf_api.where(), "frame": Engine.get_process_frames(),
					"elapsed_us": Time.get_ticks_usec() - perf_begin_us, "loading_clear_now": clear,
					"input_unlocked_now": unlocked, "live_now": peer})
				print("PROBE range-performance ready ", JSON.stringify(perf_ready))
				if not RANGE_PERFORMANCE_BASELINE and (perf_api.where() != role or not g.command.has_method("_bf_has_anchor")):
					return "Missing attached Better Placement range for role " + role
				return ""
		await get_tree().process_frame
	return "Range fixture did not reach its requested starting gate: " + str(perf_ready)

func probe():
	var problem := await _perf_setup()
	if problem != "":
		return problem
	for tool in CommandLayer.TOOL_FACILITY.size():
		if CommandLayer.TOOL_FACILITY[tool] >= 0 and tool not in RANGE_TOOLS:
			return "Missing native facility tool " + str(Tool.find_key(tool))
	var c: CommandLayer = g.command
	Engine.set_meta("bp_range_perf_clock", perf_clock)
	RenderingServer.frame_pre_draw.connect(perf_clock.mark_pre_draw)
	if _perf_tool(c, Tool.BUNKER_FORT, PERF_SHORE):
		var cold := await _perf_wait(c, PERF_SHORE, "fort_shore_cold", PERF_COLD_US)
		_perf_record(cold)
		if cold.complete_us >= 0 and not RANGE_PERFORMANCE_BASELINE:
			_perf_verify(c, _perf_witness(c, PERF_SHORE), -1, "fort_shore_cold")
			_perf_fort_parity(c, PERF_SHORE, "fort_shore_parity")
		print("PROBE range-performance fort buckets ", JSON.stringify(perf_clock.buckets))

	if _perf_tool(c, Tool.TANKPIT, PERF_PIT):
		var route: Array[Vector3] = []
		for i in 34:
			var t := float(i) / 33.0
			route.append(PERF_PIT + Vector3(-145.0 * t, 0, -272.0 * t))
		var pan := await _perf_move(c, route, "pit_cold_pan")
		var stop := await _perf_wait(c, route.back(), "pit_stop", PERF_COLD_US)
		_perf_record(stop)
		_perf_pair(pan, Tool.TANKPIT)
		var first_visible: int = pan.first_visible_us
		if first_visible < 0 and stop.first_us >= 0:
			first_visible = pan.wall_span_us + stop.first_us
		var cold_pan := {"stage": "pit_cold_pan_first_visible", "wall_us": first_visible, "hidden_move_us": pan.hidden_us}
		_perf_record(cold_pan)
		if not RANGE_PERFORMANCE_BASELINE and (first_visible < 0 or first_visible > PERF_COLD_US):
			_perf_fail("pit cold pan first visible exceeded cold-open limit", cold_pan)
		if stop.complete_us >= 0 and not RANGE_PERFORMANCE_BASELINE:
			_perf_verify(c, _perf_witness(c, route.back()), -1, "pit_stop")
		var slow: Array[Vector3] = []
		for i in 24:
			slow.append(route.back().lerp(route.front(), float(i) / 23.0 * 0.45))
		var following := await _perf_move(c, slow, "pit_follow")
		_perf_record(await _perf_wait(c, slow.back(), "pit_follow_stop", PERF_WARM_US))
		_perf_pair(following, Tool.TANKPIT)

	if not RANGE_PERFORMANCE_BASELINE and _perf_tool(c, Tool.BUNKER_FORT, PERF_SHORE):
		var pan: Array[Vector3] = []
		for i in 18:
			pan.append(PERF_SHORE + Vector3(2, 0, 1) * i)
		var fort_pan := await _perf_move(c, pan, "fort_shore_pan")
		var moved := await _perf_wait(c, pan.back(), "fort_shore_pan_stop", PERF_WARM_US)
		_perf_record(moved)
		_perf_pair(fort_pan, Tool.BUNKER_FORT)
		if moved.complete_us >= 0:
			_perf_fort_parity(c, pan.back(), "fort_shore_pan_parity")

	var base := Vector3(-190, 0, 280)
	var request := {"at": base}
	if perf_api.where() == "both":
		_facility_fixture(request)
	elif not perf_api.in_battle("range_perf_base", request):
		_perf_fail("Facility fixture request failed", {})
	for frame in 600:
		var complete: Array = g.supply.fobs.filter(func(f): return f.team == c.team and f.built)
		if complete.size() >= 2:
			break
		await get_tree().process_frame
	for tool in RANGE_TOOLS:
		if tool in [Tool.BUNKER_FORT, Tool.TANKPIT]:
			continue
		if _perf_tool(c, tool, base):
			var opened := await _perf_wait(c, base, str(Tool.find_key(tool)).to_lower() + "_open", PERF_COLD_US)
			_perf_record(opened)
			if tool == Tool.OUTPOST and opened.complete_us >= 0 and not RANGE_PERFORMANCE_BASELINE:
				_perf_outpost_ring(c)
	if _perf_tool(c, Tool.BUNKER_FORT, PERF_SHORE):
		var reopened := await _perf_wait(c, PERF_SHORE, "fort_warm_reopen", PERF_WARM_US)
		_perf_record(reopened)
		if reopened.complete_us >= 0 and not RANGE_PERFORMANCE_BASELINE:
			_perf_fort_parity(c, PERF_SHORE, "fort_warm_reopen_parity")

	if not RANGE_PERFORMANCE_BASELINE and _perf_tool(c, Tool.TANKPIT, PERF_PIT):
		var dynamic := await _perf_wait(c, PERF_PIT, "pit_warm_reopen", PERF_WARM_US)
		_perf_record(dynamic)
		var witness := _perf_witness(c, PERF_PIT, 2) if not RANGE_PERFORMANCE_BASELINE else Vector2i(-1, -1)
		var at := _perf_ground(c, witness) if witness.x >= 0 else PERF_PIT
		if not RANGE_PERFORMANCE_BASELINE:
			_perf_verify(c, witness, 2, "pit_before_obstacle")
		var obstacle: int = g.arena.add_box(at + Vector3.UP, Vector3(10, 4, 10), null, {})
		if obstacle < 0:
			_perf_fail("Could not install the range obstacle", {})
		else:
			var added := await _perf_wait(c, PERF_PIT, "pit_obstacle_added", PERF_WARM_US)
			_perf_record(added)
			if added.complete_us >= 0:
				_perf_verify(c, witness, 1, "pit_obstacle_added")
			g.arena.remove_box(obstacle)
			var removed := await _perf_wait(c, PERF_PIT, "pit_obstacle_removed", PERF_WARM_US)
			_perf_record(removed)
			if removed.complete_us >= 0:
				_perf_verify(c, witness, 2, "pit_obstacle_removed")
				# The earlier reopen returns from a different window. Also measure
				# reuse of the exact view after a completed local invalidation.
				c.build_mode = false
				await get_tree().process_frame
				await RenderingServer.frame_post_draw
				await get_tree().process_frame
				if c.build_mask._active:
					_perf_fail("Tank pit preview stayed active after close", {})
				elif _perf_tool(c, Tool.TANKPIT, PERF_PIT):
					var same := await _perf_wait(c, PERF_PIT, "pit_same_view_reopen", PERF_WARM_US)
					_perf_record(same)
					if same.complete_us >= 0:
						_perf_verify(c, witness, 2, "pit_same_view_reopen")
	if perf_fort_coverage[0] > 0 and perf_fort_coverage.has(0):
		_perf_fail("Fort shore windows lacked wet/dry or rock/non-rock coverage", {"counts": perf_fort_coverage})
	c.build_mode = false
	RenderingServer.frame_pre_draw.disconnect(perf_clock.mark_pre_draw)
	Engine.remove_meta("bp_range_perf_clock")
	if not perf_clock.balanced():
		_perf_fail("Unbalanced range timing scopes", {})
	var file := FileAccess.open("user://range-performance.json", FileAccess.WRITE)
	file.store_string(JSON.stringify({"phases": perf_rows, "skips": perf_skips, "failures": perf_failures,
		"wait_frames": perf_clock.wait_frames, "stage_costs": perf_clock.phases, "worker_returns": perf_clock.workers, "edge_jobs": perf_clock.edge_jobs,
		"frame_costs": perf_clock.frames, "fort_buckets": perf_clock.buckets, "unclosed_scopes": perf_clock.depth,
		"playability": perf_ready, "publications": perf_clock.publications, "pit_windows": perf_clock.windows}))
	file.close()
	return "" if perf_failures.is_empty() else "%d performance/correctness failures, first: %s" % [perf_failures.size(), perf_failures.front()]
