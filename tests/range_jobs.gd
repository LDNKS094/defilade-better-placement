
const FACILITY_RIVER := false
const FACILITY_SITES := false
# Include range_sites.gd
const FACILITY_SLICES := false
# Include range_facilities.gd

var range_api
const FOB := CommandLayer.Tool.FOB
var _dark_samples := {}
var _recovered_samples := {}

func split_setup(api) -> bool:
	range_api = api
	api.register_battle_action("range_shore", _battle_shore)
	if FACILITY_SITES:
		api.register_battle_action("range_site", _site_action)
	if FACILITY_SLICES:
		api.register_battle_action("range_facility_fixture", _facility_fixture)
	return api.where() == "battle"

func _track_upload(b: BuildMask) -> void:
	if not b._pass.is_visible_in_tree():
		return
	var grid: Vector3 = b._mat.get_shader_parameter("bp_grid")
	var circle: Vector3 = b._mat.get_shader_parameter("bp_circle")
	var data: PackedByteArray = b.get_meta("test_edge_pixels", PackedByteArray())
	for point in [Vector2(-409.4, 340.6), Vector2(-399.4, 340.6), Vector2(-399.4, 352.6), Vector2(-389.4, 340.6), Vector2(-389.4, 352.6)]:
		if point.distance_to(Vector2(circle.x,circle.y)) > circle.z - 2.0:
			continue
		var cell := Vector2i(((point - b._origin) / BuildMask.CELL_M).floor())
		var pixel := (cell - Vector2i(int(grid.x), int(grid.y))) * 2
		var width := int(grid.z)
		var index := pixel.y * width + pixel.x
		if pixel.x < 0 or pixel.y < 0 or pixel.x >= width or pixel.y >= width or index >= data.size():
			continue
		var answer: int = b._asked[cell.y * b._n + cell.x]
		if answer == 0 and data[index] == 0 and not _dark_samples.has(point):
			_dark_samples[point] = Time.get_ticks_usec()
		elif answer == 2 and data[index] == 255 and _dark_samples.has(point) and not _recovered_samples.has(point):
			_recovered_samples[point] = Time.get_ticks_usec() - _dark_samples[point]

func _range_phase(c, start: int, name: String) -> String:
	var b = c.build_mask
	for frame in 1200:
		await RenderingServer.frame_post_draw
		if name == "after_move":
			_track_upload(b)
		var target := Vector2(c._test_ground.x, c._test_ground.z)
		if b._tool == c.tool and b._pass.is_visible_in_tree() and b._published.distance_to(target) <= 8.0 and not b._walking and (b._detail == null or not b._detail.waiting):
			print("PROBE range ", name, " frames=", frame + 1, " us=", Time.get_ticks_usec() - start, " native=", b.get_meta("test_native_asks", 0))
			await get_tree().process_frame
			return ""
		await get_tree().process_frame
	return "FOB range did not settle: " + name

func _move_range(c, at: Vector3, finish: Vector3) -> int:
	var b = c.build_mask
	var started := Time.get_ticks_usec()
	while true:
		var fraction := minf(float(Time.get_ticks_usec() - started) / 450000.0, 1.0)
		c._test_ground = at.lerp(finish, fraction)
		await RenderingServer.frame_post_draw
		_track_upload(b)
		if fraction == 1.0:
			var unknown := 0
			if not b._cells.is_empty():
				var box: Rect2i = b._cells[0]
				for y in range(box.position.y, box.end.y):
					for x in range(box.position.x, box.end.x):
						var k: int = y * b._n + x
						unknown += int(b._cand[k] != 0 and b._asked[k] == 0)
			print("PROBE range move us=", Time.get_ticks_usec() - started, " stop_unknown=", unknown)
			break
		await get_tree().process_frame
	await get_tree().process_frame
	return Time.get_ticks_usec()

func _rect_inside(atlas, id: Vector2i) -> Rect2:
	var box: Rect2i = atlas._bounds(id)
	var at: Vector2 = atlas._at(box.get_center())
	return Rect2(at - Vector2.ONE, Vector2.ONE * 2.0)

func _controlled_jobs(b: BuildMask) -> String:
	var bp = b.command._bf_placement
	var atlas = bp._atlas.new()
	var full: Array[Rect2] = []
	atlas.reset(b, full)
	var active_box: Rect2i = b._cells[0]
	var visible: Vector2i = active_box.get_center() / int(atlas.SIDE)
	var side: int = atlas.SIDE
	var origin: Vector2 = atlas._origin
	var first := visible
	var second := visible + Vector2i.LEFT
	var keep := visible + Vector2i(4, 0)
	var clean_edge := visible + Vector2i(0, 3)
	var worker = bp._range_worker.new()
	var values := PackedByteArray()
	values.resize(side * side)
	values.fill(worker.CLEAR)
	values[0] = worker.ROAD_ONLY
	values[1] = worker.DOOR_ONLY
	worker._ready = {first: values, second: values, keep: values}
	atlas._worker = worker
	atlas._codes = worker.get_script()
	atlas._pending = {first: true, second: true, keep: true}
	var gate := Semaphore.new()
	var entered := Semaphore.new()
	atlas._task = WorkerThreadPool.add_task(func():
		entered.post()
		gate.wait()
	)
	var busy := false
	for i in 120:
		if entered.try_wait():
			busy = not WorkerThreadPool.is_task_completed(atlas._task)
			break
		await wait_frames(1)
	var ticket: RefCounted = atlas.request_edge(first)
	var neighbor: RefCounted = atlas.request_edge(first + Vector2i.LEFT)
	var unaffected: RefCounted = atlas.request_edge(clean_edge)
	var border: Vector2 = origin + Vector2(first * side) * BuildMask.CELL_M
	border.y += 8
	var changed: Array[Rect2] = [Rect2(border, Vector2.ONE)]
	atlas.reset(b, changed)
	atlas.poll()
	var retired_early: bool = atlas._worker == null
	var edge_check: bool = not atlas.publish_edge(first,ticket,PackedByteArray()) and not atlas.publish_edge(first+Vector2i.LEFT,neighbor,PackedByteArray()) and atlas.publish_edge(clean_edge,unaffected,PackedByteArray())
	var second_change: Array[Rect2] = [_rect_inside(atlas, second)]
	atlas.reset(b, second_change)
	gate.post()
	for i in 120:
		atlas.poll()
		if atlas._task < 0:
			break
		await wait_frames(1)
	if not busy or retired_early or not edge_check or atlas._task >= 0 or atlas._ready.size()!=1 or not atlas._ready.has(keep):
		atlas.cancel()
		atlas.close()
		return "Running reset did not reject dirty payloads/tickets and retain the clean result: busy=%s early=%s edges=%s" % [busy, retired_early, edge_check]
	# The foreground owns the next dispatch, with no background step.
	atlas.collect_visible(b)
	var restarted: bool = atlas._task >= 0 and atlas._worker != worker and atlas._pending.has(first)
	var old_payload: PackedByteArray = atlas._ready.get(keep, PackedByteArray())
	var answers := PackedByteArray()
	answers.resize(b._n * b._n)
	var imported: bool = atlas._import_tile(keep, answers)
	var review: PackedByteArray = atlas._review_tiles.get(keep, PackedByteArray())
	var codes_match: bool = imported and old_payload == review and review[0] == worker.ROAD_ONLY and review[1] == worker.DOOR_ONLY
	var close_busy: bool = atlas._task >= 0 and not WorkerThreadPool.is_task_completed(atlas._task)
	atlas.cancel()
	atlas.close()
	if not restarted or not codes_match or atlas._task >= 0 or not atlas._ready.is_empty() or not atlas._pending.is_empty():
		return "Foreground restart, review code ownership or close failed"
	print("PROBE range controlled busy=", busy, " stale_tickets_rejected=2 kept_codes=", codes_match, " close_busy=", close_busy)

	# A completed worker is released while its authorized tile remains consumable.
	atlas = bp._atlas.new()
	atlas.reset(b, full)
	worker = bp._range_worker.new()
	worker._ready = {keep: values}
	worker._scale = 2
	worker._side = b._n * 2
	worker._half = INF
	worker._blocked.resize(worker._side * worker._side)
	worker._house.resize(worker._side * worker._side)
	atlas.detail = bp._edge_warm.new()
	atlas.detail.begin(worker)
	var border_cell := first * side + Vector2i(-1, 4)
	var border_point := border_cell * 2 + Vector2i(2, 1)
	var left := first + Vector2i.LEFT
	var sample_index: int = border_point.y * worker._side + border_point.x
	worker._blocked[sample_index] = 1
	var cold: bool = not atlas.detail.foreground_blocked(left, border_point, side)
	atlas._worker = worker
	atlas._pending = {keep: true}
	atlas._task = WorkerThreadPool.add_task(func(): pass)
	for i in 120:
		atlas.poll()
		if atlas._task < 0:
			break
		await wait_frames(1)
	var detached: bool = atlas._worker == null and atlas._ready.has(keep)
	var warmed: bool = atlas.detail.foreground_blocked(left, border_point, side)
	worker._house[sample_index] = 1
	var review_only: bool = not atlas.detail.foreground_blocked(left, border_point, side)
	worker._house[sample_index] = 0
	var bounds_ok: bool = not atlas.detail.foreground_blocked(left, Vector2i(worker._side, 0), side)
	worker._scale = 1
	var scale_ok: bool = not atlas.detail.foreground_blocked(left, border_point, side)
	worker._scale = 2
	var previous_edge := PackedByteArray()
	previous_edge.resize(side * side)
	var border_index := (border_cell.y % side) * side + border_cell.x % side
	previous_edge[border_index] = atlas.detail.MIXED
	atlas.partial_edges[left] = previous_edge
	atlas.reset(b, changed)
	var border_rejected: bool = atlas.partial_edges[left][border_index] == 0
	border_rejected = border_rejected and not atlas.detail.foreground_blocked(left, border_point, side)
	# Reset the source to isolate the cancellation guard from spatial staleness.
	atlas.detail.begin(worker)
	worker.cancel()
	var cancelled: bool = not atlas.detail.foreground_blocked(left, border_point, side)
	if not (cold and warmed and review_only and bounds_ok and scale_ok and border_rejected and cancelled):
		atlas.close()
		return "FOB foreground snapshot safety failed: %s" % [[cold, warmed, review_only, bounds_ok, scale_ok, border_rejected, cancelled]]
	print("PROBE range FOB fine edge drain, fallback, bounds, neighbor reset and cancellation verified")
	var retained_change: Array[Rect2] = [_rect_inside(atlas, keep)]
	atlas.reset(b, retained_change)
	var revoked: bool = not atlas._pending.has(keep) and not atlas._ready.has(keep)
	atlas.reset(b, full)
	atlas.close()
	if not detached or not revoked:
		return "Completed backlog still held the worker or survived invalidation"
	print("PROBE range completed backlog detached; retained result revoked")
	return ""

func probe():
	for i in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	if g.supply.fobs.size() < 2 or range_api.where() not in ["window", "both"]:
		return "Expected playable command and two initial FOBs"
	var c = g.command
	if FACILITY_RIVER:
		return await _facility_river(c)
	if FACILITY_SITES:
		return await _facility_sites(c)
	if FACILITY_SLICES:
		return await _facility_slices(c)
	var at := Vector3(-453.9282, 0, 387.1094)
	var finish := at + Vector3(34, 0, -22)
	g.look_at_ground(at)
	c._test_ground = at
	var ready := Time.get_ticks_usec()
	var progress := {}
	while Time.get_ticks_usec() - ready < 8000000:
		await wait_frames(1)
		_watch_rotation(c.build_mask, progress)
	var b = c.build_mask
	var warm_us := Time.get_ticks_usec() - ready
	if not progress.get("resumed_with_progress", false) or progress.get("duplicate_owner", false):
		return "A paused walker did not resume with retained answers and make progress: " + str(progress.keys())
	var pit = b._scheduler._maps.get(Vector2i(CommandLayer.Tool.TANKPIT,c.team))
	if pit == null:
		return "TANKPIT opening did not create an atlas"
	pit.poll()
	if pit._task < 0 and pit._pending.is_empty() and pit.levels.is_empty():
		return "TANKPIT opening did not dispatch or warm any tile"
	if pit._task < 0:
		for tile in pit._pending:
			if not pit._ready.has(tile):
				return "TANKPIT retained an import permission without a worker or a result"
	elif pit._worker == null or pit._pending.is_empty():
		return "TANKPIT active task does not own any tile"
	print("PROBE range TANKPIT opening task=",pit._task," completed_or_review=",pit.levels.size()," ready=",pit._ready.size())
	print("PROBE range role=", range_api.where(), " roads=", g.arena.plan.roads.size(), " buildings=", g.arena.buildings.size(), " prewarm_us=", warm_us)
	print("PROBE range rotation tool=", progress.resumed_tool, " exact_before=", progress.before, " exact_after=", progress.after, " max_paused=",progress.max_paused," max_paused_answer_and_pixel_bytes=",progress.max_bytes," sampled_frames=",progress.frames," scoped_elapsed_us=",progress.elapsed," peak_scoped_elapsed_us=",progress.peak)
	_facility_warm_progress(c, pit)
	c.tool = FOB
	c.build_mode = true
	var error := await _range_phase(c, Time.get_ticks_usec(), "first_publish")
	if error != "":
		return error
	if b.get_meta("test_native_asks", 0) > 512:
		return "Warm first publication fell back to too many native FOB queries"
	b.set_meta("test_native_asks", 0)
	var stopped := await _move_range(c, at, finish)
	error = await _range_phase(c, stopped, "after_move")
	if error != "":
		return error
	print("PROBE range dark_recovered_us=", _recovered_samples)
	if b.get_meta("test_native_asks", 0) > 512:
		return "Warm movement fell back to too many native FOB queries"
	error = await _controlled_jobs(b)
	if error != "":
		return error
	for tool in [FOB, CommandLayer.Tool.TANKPIT]:
		error = await _scheduled_jobs(c, tool, at)
		if error != "":
			return error
	error = await _shore_case(c)
	if error != "":
		return error
	error = await _stream_case(c)
	if error != "":
		return error
	error = _water_review_codes(b)
	if error != "":
		return error
	error = _pool_shore_case(b)
	if error != "":
		return error
	error = await _fort_creek_case(c)
	if error != "":
		return error
	return await _fob_tops_case(c)

func _watch_rotation(b, result: Dictionary) -> void:
	if b == null or b._scheduler == null:
		return
	var s = b._scheduler
	if result.get("frame", -1) != b._idle_frame:
		result.frame = b._idle_frame
		result.frames = result.get("frames", 0) + 1
		result.elapsed = result.get("elapsed", 0) + b._range_us
		result.peak = maxi(result.get("peak", 0), b._range_us)
	result.max_paused = maxi(result.get("max_paused", 0), s._paused.size())
	var bytes := 0
	for slot: Vector2i in s._paused:
		var job = s._paused[slot]
		bytes += job.mask._asked.size() + job.mask._px.size()
		if s._cache.answers.has(slot) or job.mask == s._mask:
			result.duplicate_owner = true
		if not result.has(slot) and not result.get("resumed_with_progress", false):
			var exact: int = job.mask._asked.size() - job.mask._asked.count(0)
			if exact > 0:
				result[slot] = [job.mask, exact, s._served.get(slot, -1)]
	result.max_bytes = maxi(result.get("max_bytes", 0), bytes)
	if not s.started or result.get("resumed_with_progress", false):
		return
	var active := Vector2i(s.tool, s._mask._team)
	var previous: Array = result.get(active, [])
	if previous.is_empty() or not is_instance_valid(previous[0]):
		result.erase(active)
		return
	if previous[0] == s._mask and s._served.get(active, -1) > previous[2]:
		var exact: int = s._mask._asked.size() - s._mask._asked.count(0)
		if exact > previous[1]:
			result.resumed_with_progress = true
			result.resumed_tool = active.x
			result.before = previous[1]
			result.after = exact

func _facility_warm_progress(c, pit) -> void:
	var s = c.build_mask._scheduler
	for tool: int in s._cache.base_tools:
		var slot := Vector2i(tool, c.team)
		var answers := PackedByteArray()
		if s.started and s.tool == tool:
			answers = s._mask._asked
		elif s._paused.has(slot):
			answers = s._paused[slot].mask._asked
		elif s._cache.answers.has(slot):
			answers = s._cache.answers[slot][1]
		var index := answers.find(2)
		var legal := Vector3.INF
		for attempt in 64:
			if index < 0:
				break
			var at: Vector2 = pit._at(Vector2i(index % pit._side, index / pit._side))
			var point := Vector3(at.x, 0.0, at.y)
			if Facility.placement_error(g, point, c.team, CommandLayer.TOOL_FACILITY[tool]).is_empty():
				legal = point
				break
			index = answers.find(2, index + 1)
		var nearby := 0
		if legal.is_finite():
			var cell := Vector2i(index % pit._side, index / pit._side)
			for y in range(maxi(cell.y - 5, 0), mini(cell.y + 6, pit._side)):
				for x in range(maxi(cell.x - 5, 0), mini(cell.x + 6, pit._side)):
					nearby += int(answers[y * pit._side + x] != 0)
		print("PROBE range facility warm tool=",tool," exact=",answers.size()-answers.count(0)," legal=",legal," known_within_10m=",nearby," complete=",s._warmed.has(slot))
	var edges := 0
	for value in pit.edges.values():
		edges += int(value is PackedByteArray)
	print("PROBE range follow warm tankpit_base=",pit.levels.size()," tankpit_edges=",edges," automatic_outpost_available=",s._eligible(c,CommandLayer.Tool.OUTPOST))

func _cell_index(b: BuildMask, p: Vector3) -> int:
	var cell := Vector2i(((Vector2(p.x, p.z) - b._origin) / BuildMask.CELL_M).floor())
	return cell.y * b._n + cell.x

func _scheduled_jobs(c, tool: int, origin: Vector3) -> String:
	var b = c.build_mask
	var scheduler = b._scheduler
	c.tool = tool
	var far := origin + Vector3(140, 0, -112)
	for at in [far, origin]:
		c._test_ground = at
		var error := await _range_phase(c, Time.get_ticks_usec(), "warm_sites")
		if error != "":
			return error
	var slot := Vector2i(tool,c.team)
	var atlas = scheduler._maps.get(slot)
	var home_index := _cell_index(b,origin)
	var far_index := _cell_index(b,far)
	if atlas == null or b._asked[home_index] == 0 or b._asked[far_index] == 0:
		return "Scheduler fixture did not warm both sites"
	for i in 720:
		if atlas._task < 0:
			break
		await wait_frames(1)
	if atlas._task >= 0:
		return "Previous atlas worker still running"

	# Retain the actual warm answers, and start from an empty scheduling queue.
	# A gated work item controls only retirement timing. Normal ticks own dispatch and consumption.
	scheduler.finish(false)
	scheduler._warmed[slot] = b._key
	atlas._queue.clear()
	atlas._pending.clear()
	atlas._ready.clear()
	var previous = c._bf_placement._range_worker.new()
	var gate := Semaphore.new()
	atlas._worker = previous
	atlas._task = WorkerThreadPool.add_task(gate.wait)
	var home := Vector2(origin.x,origin.z)
	var next := Vector2(far.x,far.z)
	var changes: Array[Rect2] = [Rect2(home-Vector2.ONE*2,Vector2.ONE*4),Rect2(next-Vector2.ONE*2,Vector2.ONE*4)]
	b._asked[home_index] = previous.BLOCKED
	b._asked[far_index] = previous.BLOCKED
	atlas.reset(b, changes)
	scheduler.invalidate(slot)
	b._clear_regions(changes)
	var cleared: bool = b._asked[home_index] == 0 and b._asked[far_index] == 0
	b._restart_walk()
	b._restore_pixels(b._cells)
	var foreground_ready := false
	for i in 420:
		if not b._walking and b._asked[home_index] != 0:
			foreground_ready = true
			break
		await wait_frames(1)
	var far_waiting: bool = b._asked[far_index] == 0
	var held: bool = atlas._worker == previous and atlas._task >= 0 and not WorkerThreadPool.is_task_completed(atlas._task)
	gate.post()
	if not cleared or not foreground_ready or not far_waiting or not held:
		return "Expected warm foreground and unseen invalidated site while old worker retired: tool=%d cleared=%s foreground=%s far=%s retiring=%s" % [tool,cleared,foreground_ready,far_waiting,held]
	for i in 120:
		if atlas._worker != previous:
			break
		await wait_frames(1)
	c._test_ground = far
	var far_slot := Vector2i(((next - b._origin) / (BuildMask.CELL_M * atlas.SIDE)).floor())
	var submitted := false
	for i in 840:
		await wait_frames(1)
		if not c.build_mode or c.tool != tool:
			return "Build mode changed while moving to the invalidated site"
		submitted = submitted or (atlas._worker != previous and (atlas._pending.has(far_slot) or atlas.levels.has(far_slot)))
		if submitted and b._asked[far_index] != 0 and not b._walking and (b._detail == null or not b._detail.waiting):
			print("PROBE range live scheduler tool=", tool, " empty_queue=true blocked_cleared=", cleared, " foreground_before_release=", foreground_ready, " offscreen_requeued=", submitted, " settled_frames=", i + 1)
			return ""
	return "Live scheduler did not dispatch and settle offscreen invalidation: tool=%d dispatched=%s answer=%d" % [tool,submitted,b._asked[far_index]]

const SHORE_REPORT := "user://range-shore.dat"

func _shore_verdict(game, point: Vector3, team: int) -> Array:
	var ground: String = game.command.ground_error(FOB, point, team)
	var why: String = ground if not ground.is_empty() else game.supply.stake_error(point, team)
	var footprint: Rect2 = game.supply.base_ground(point, team)
	return [why, OasisPool.in_way(footprint)]

func _battle_shore(data: Dictionary) -> void:
	var game: Node = range_api.get_game()
	var rows := []
	for point: Vector3 in data.points:
		if data.name == "fort":
			rows.append([game.supply.post_error(point, data.team), OasisPool.in_way(_fort_foot(point), 0.5)])
		else:
			rows.append(_shore_verdict(game, point, data.team))
	var report: String = SHORE_REPORT + str(data.name)
	var temporary := report + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	file.store_var(rows)
	file.flush()
	file.close()
	if DirAccess.rename_absolute(temporary, report) != OK:
		push_error("Cannot publish battle shore receipt")

func _shore_case(c) -> String:
	var site := Vector3(-381.4, 0, 182.6)
	var points: Array[Vector3] = [site, site + Vector3(0, 0, -2)]
	var rows := [_shore_verdict(g, points[0], c.team), _shore_verdict(g, points[1], c.team)]
	if rows != [["IN THE WATER", true], ["IN THE WATER", true]]:
		return "FOB shore witness changed: " + str(rows)
	# Find a nearby native-legal base sample, without assuming the dry side.
	for distance in range(2, 27, 2):
		for step: Vector3 in [Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD, Vector3.BACK]:
			var candidate := site + step * distance
			if _shore_verdict(g, candidate, c.team) == ["", false]:
				points.append(candidate)
				break
		if points.size() == 3:
			break
	if points.size() != 3:
		return "No nearby legal dry FOB control"
	rows.append(["", false])
	return await _check_water_upload(c, points, rows, "shore")

func _stream_case(c) -> String:
	var points: Array[Vector3] = [Vector3(-489.4, 0, -153.4), Vector3(-497.4, 0, -153.4)]
	var rows := [_shore_verdict(g, points[0], c.team), _shore_verdict(g, points[1], c.team)]
	if rows != [["IN THE WATER", true], ["", false]]:
		return "FOB stream witness changed: " + str(rows)
	return await _check_water_upload(c, points, rows, "stream")

func _check_water_upload(c, points: Array[Vector3], rows: Array, name: String, tool := FOB, verify_battle := true) -> String:
	var b: BuildMask = c.build_mask
	g.look_at_ground(points[0])
	c.tool = tool
	c._test_ground = points[0]
	c.build_mode = true
	var error := await _range_phase(c, Time.get_ticks_usec(), name)
	if error != "":
		return error
	var grid: Vector3 = b._mat.get_shader_parameter("bp_grid")
	var circle: Vector3 = b._mat.get_shader_parameter("bp_circle")
	var pixels: PackedByteArray = b.get_meta("test_edge_pixels", PackedByteArray())
	var width := int(grid.z)
	var coverage := []
	for i in points.size():
		var point := Vector2(points[i].x, points[i].z)
		var half := point - b._origin - Vector2.ONE
		var cell := Vector2i(half.round())
		var texel := cell - Vector2i(int(grid.x), int(grid.y)) * 2
		if not Vector2(cell).is_equal_approx(half) or not Rect2i(0, 0, width, width).has_point(texel) or pixels.size() != width * width or point.distance_to(Vector2(circle.x, circle.y)) >= circle.z - 2.0:
			return "Water witness outside the stable upload: " + str(point)
		var displayed := pixels[texel.y * width + texel.x]
		coverage.append(displayed)
		if displayed != (255 if rows[i][0] == "" else 0):
			return "Water upload differs from native: %s %s" % [point, displayed]
	if verify_battle and range_api.where() == "window":
		if not range_api.in_battle("range_shore", {"points": points, "team": c.team, "name": name}):
			return "Battle shore request rejected"
		for frame in 420:
			await wait_frames(1)
			if FileAccess.file_exists(SHORE_REPORT + name):
				break
		var report := FileAccess.open(SHORE_REPORT + name, FileAccess.READ)
		if report == null or report.get_var() != rows:
			return "Battle and window water preflight differ"
	print("PROBE range ", name, " points=", points, " uploads=", coverage, " native=", rows, " pools=", OasisPool.all.size(), " stream=", DesertStream.here != null, " canal=", CityCanal.here != null, " cuts=", g.arena.canal_cuts.size())
	return ""

func _fort_foot(at: Vector3) -> Rect2:
	var radius := FobBunker.REACH + 0.4
	return Rect2(Vector2(at.x, at.z) - Vector2.ONE * radius, Vector2.ONE * radius * 2.0)

func _fort_creek_case(c) -> String:
	const FORT := CommandLayer.Tool.BUNKER_FORT
	var rock := Vector3(-489.4, 0, -153.4)
	c.tool = FORT
	var rock_why: String = c._area_error(rock)
	if rock_why != "ON THE ROCK" or rock_why != g.supply.post_error(rock, c.team):
		return "Fort rock preflight changed: " + rock_why
	var wet := Vector3.INF
	var dry := Vector3.INF
	for radius in range(2, 45, 2):
		for step in range(-radius, radius + 1, 2):
			for delta: Vector2 in [Vector2(radius, step), Vector2(-radius, step), Vector2(step, radius), Vector2(step, -radius)]:
				var point := rock + Vector3(delta.x, 0, delta.y)
				if point.distance_to(rock) > 48.0:
					continue
				var why: String = c._area_error(point)
				if not wet.is_finite() and why == "IN THE WATER" and OasisPool.in_way(_fort_foot(point), 0.5):
					wet = point
				elif not dry.is_finite() and why.is_empty() and not OasisPool.in_way(_fort_foot(point), 0.5):
					dry = point
				if wet.is_finite() and dry.is_finite():
					break
			if wet.is_finite() and dry.is_finite():
				break
		if wet.is_finite() and dry.is_finite():
			break
	if not wet.is_finite() or not dry.is_finite():
		return "No comparable fort water and dry controls: %s %s" % [wet, dry]
	var points: Array[Vector3] = [rock, wet, dry]
	var rows := [[rock_why, OasisPool.in_way(_fort_foot(rock), 0.5)], ["IN THE WATER", true], ["", false]]
	return await _check_water_upload(c, points, rows, "fort", FORT)

func _fob_tops_case(c) -> String:
	var cliff_pair: Array[Vector3] = [Vector3(-573.4, 0, -185.4), Vector3(-571.4, 0, -219.4)]
	var error := await _fob_witnesses(c, cliff_pair, ["", "TOO NEAR THE CLIFF EDGE"], "tops")
	if error != "":
		return error
	var ramp: Array[Vector3] = [Vector3(-471.4, 0, 190.6)]
	error = await _fob_witnesses(c, ramp, ["BLOCKS THE WAY UP"], "ramp")
	if error != "":
		return error
	var house: Array[Vector3] = [Vector3(16.6, 0, -391.4)]
	if FobHouse.site_of(g, house[0]) == null:
		return "FOB house conversion witness missing"
	error = await _fob_witnesses(c, house, [""], "house")
	if error != "":
		return error
	return await _fob_stone_case(c)

func _fob_witnesses(c, points: Array[Vector3], expected: Array, label: String, verify_battle := true) -> String:
	var rows := []
	for i in points.size():
		var row := _shore_verdict(g, points[i], c.team)
		if row[0] != expected[i]:
			return "FOB %s preflight at %s changed: %s" % [label, points[i], row[0]]
		rows.append(row)
	return await _check_water_upload(c, points, rows, label, FOB, verify_battle)

func _fob_stone_case(c) -> String:
	var point := Vector3(-601.4, 0, -637.4)
	var stone: Array[Vector3] = [point]
	var error := await _fob_witnesses(c, stone, ["ON OLD RUINS"], "stone")
	if error != "":
		return error
	var b: BuildMask = c.build_mask
	var foot: Rect2 = b._ranges.stone_foot
	foot.position += Vector2(point.x, point.z)
	var boxes := []
	for index: int in g.arena.box_indices_in(foot):
		var box: Dictionary = g.arena.boxes[index]
		if OldStones.is_stone(box):
			var size := Vector2(box.size.x, box.size.z)
			var centre := Vector2(box.center.x, box.center.z)
			if foot.intersects(Rect2(centre - size * 0.5, size)):
				boxes.append(box)
	if boxes.is_empty():
		return "FOB stone footprint has no live stone boxes"
	# Controlled local deletion at the end of the probe. Battle keeps its original world.
	var key: int = b._key
	for box: Dictionary in boxes:
		g.arena._kill_box(box)
	for frame in 240:
		if b._key != key:
			break
		await wait_frames(1)
	if b._key == key:
		return "Stone deletion did not invalidate the FOB range"
	for box: Dictionary in boxes:
		if b._ranges.stone_rects.has(box.id):
			return "Dead stone persisted in the FOB snapshot"
	return await _fob_witnesses(c, stone, [""], "stone_removed", false)

func _pool_shore_case(b: BuildMask) -> String:
	var terrain = b.command._bf_placement._range_terrain.new(b, false)
	for pool: OasisPool in OasisPool.all:
		if pool.basin:
			continue
		var axis := pool._c()
		var data := [pool.mid, pool.half, axis, pool.basin, pool.bay, 0.0]
		var actual := []
		for rho: float in [0.0, 0.0005, 0.001, 0.0015]:
			var p: Vector2 = pool.mid + axis * (pool.half.x * rho)
			var snapshot: float = terrain._pool_shore(p, data)
			var native := pool.shore(p)
			if not is_equal_approx(snapshot, native):
				return "FOB pool shore differs at rho=%s: snapshot=%s native=%s" % [rho, snapshot, native]
			actual.append(snapshot)
		print("PROBE range non-basin pool shore center/inside/threshold/outside=", actual)
		return ""
	return "No non-basin pool for shore regression"

func _water_review_codes(b: BuildMask) -> String:
	var bp = b.command._bf_placement
	var worker = bp._range_worker.new()
	worker._terrain = bp._range_terrain.new(b, false)
	worker._scale = 2
	worker._cell = BuildMask.CELL_M * 0.5
	worker._side = 2
	worker._origin = Vector2(-0.5, -0.5)
	worker._half = INF
	worker._blocked = PackedByteArray([0, 0, 0, 0])
	worker._house = PackedByteArray([0, 1, 0, 0])
	worker._review = PackedByteArray([worker.WATER | worker.SOUTH, worker.WATER | worker.SOUTH, 0, 0])
	worker._terrain._canal_cuts.append(Rect2(0.0, -1.0, 3.0, 3.0))
	# An independent cut boundary at a half-grid point needs full native review.
	if worker.edge_answer(Vector2i.ZERO) != worker.REVIEW:
		return "Water boundary with SOUTH did not request full review"
	if worker.edge_answer(Vector2i.RIGHT) != worker.REVIEW:
		return "Water fast path overrode a conversion site"
	worker._house[1] = 0
	if worker.edge_answer(Vector2i.RIGHT) != worker.BLOCKED:
		return "Independent cut interior was not rejected"
	print("PROBE range half-grid water boundary, SOUTH, conversion and cut interior checked")
	return ""
