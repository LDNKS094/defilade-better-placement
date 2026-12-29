const FACTORY_NATURAL := false
const FACTORY_SAVE := false
const FACTORY_FREE := true
const FACTORY_PREVIEWS := true
const CHECK_ORDINARY := false
const FACTORY_REPORT := "user://factory-"
const Tool = CommandLayer.Tool
var factory_api
var factory_attempt := 0
var factory_worker: Soldier

func split_setup(api) -> bool:
	factory_api = api
	api.register_battle_action("factory_mode", _battle_mode)
	api.register_battle_action("factory_complete", _battle_complete)
	if FACTORY_NATURAL:
		api.register_battle_action("factory_stage_worker", _battle_stage_worker)
		api.register_battle_action("factory_natural", _battle_natural)
		api.register_battle_action("factory_produce", _battle_produce)
	api.register_battle_action("factory_plain", _battle_plain)
	api.register_battle_action("prepare_facilities", _prepare_facilities)
	api.register_battle_action("release_helipad", _battle_release_helipad)
	if api.where() == "battle":
		Engine.set_meta("test_factory_commit", _battle_commit)
		return true
	return false

func _report(name: String, value: Dictionary) -> void:
	var path := FACTORY_REPORT + name
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if file == null:
		push_error("Cannot write factory receipt: " + name)
		return
	file.store_string(JSON.stringify(value))
	file.flush()
	file.close()
	var result := DirAccess.rename_absolute(path + ".tmp", path)
	if result != OK:
		push_error("Cannot publish factory receipt %s: %s" % [name, error_string(result)])

func _wait_report(name: String, frames := 300) -> Dictionary:
	var file := FACTORY_REPORT + name
	for frame in frames:
		await wait_frames(1)
		if FileAccess.file_exists(file):
			var value = JSON.parse_string(FileAccess.get_file_as_string(file))
			if value is Dictionary:
				return value
	return {}

func _battle_mode(_payload: Dictionary) -> void:
	var game = factory_api.get_game()
	_report("mode", {"role": factory_api.where(), "rotation": game.command.get("_bf_free_rotation"),
		"geometry": game.map.has_method("_bf_solid"), "command": "_bf_facility_owner" in game.command,
		"has_saved_mode": game.has_meta("bp_free_rotation"),
		"saved_mode": game.get_meta("bp_free_rotation") if game.has_meta("bp_free_rotation") else null})

func _battle_commit(game: Node, axis: Vector3, reason: String, count: int) -> void:
	factory_attempt += 1
	var facilities = game.supply.facilities
	_report("commit" + str(factory_attempt), {"axis": [axis.x, axis.z], "reason": reason,
		"added": facilities.size() - count, "scope_left": game.has_meta("bp_facility_turn"),
		"id": game.net_game.id_of(facilities.back()) if facilities.size() > count else 0})

func _collision_state(factory: Facility, axis: Vector3) -> Dictionary:
	var roots := 0
	var wrong := 0
	var boxes: Array = factory.get("_boxes")
	for box in boxes:
		if box.has("_bf_rects"):
			roots += 1
		if FACTORY_FREE and factory.kind != Facility.Kind.HELIPAD and (not box.has("_bf_part") or not box._bf_part.basis.z.is_equal_approx(axis)):
			wrong += 1
	return {"built": factory.built, "boxes": boxes.size(), "roots": roots, "wrong": wrong}

func _factory_by_id(game: Node, id: int) -> Facility:
	for facility in game.supply.facilities:
		if game.net_game.id_of(facility) == id:
			return facility
	return null

func _battle_complete(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var id := int(payload.id)
	var name := "built-" + str(id)
	var factory := _factory_by_id(game, id)
	if factory == null or not factory.has_meta("bp_tool"):
		_report(name, {"error": "Missing BP facility on battle process"})
		return
	var axis: Vector3 = payload.axis
	var tr = game.trench
	var keys: Array = [factory.site_cell]
	if not tr.works.has(factory.site_cell) or not NetWorks.outer(game):
		_report(name, {"error": "Missing completion context"})
		return
	tr.works[factory.site_cell].done = true
	NetWorks.root(game, tr.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])
	_report(name, _battle_built_state(factory, axis))

func _battle_built_state(factory: Facility, axis: Vector3) -> Dictionary:
	var state := _collision_state(factory, axis)
	state["error"] = _facility_geometry_error(factory, axis, true)
	state["tool"] = factory.get_meta("bp_tool", -1)
	state["kind"] = factory.kind
	state["yaw"] = factory.rotation.y
	state["cells"] = _encode_cells(Array(factory.pad_cells))
	return state

func _encode_cells(cells: Array) -> Array:
	var encoded := []
	for cell: Vector2i in cells:
		encoded.append([cell.x, cell.y])
	return encoded

func _same_cells(encoded: Variant, cells: Array) -> bool:
	if not encoded is Array or encoded.size() != cells.size():
		return false
	for index in cells.size():
		var pair = encoded[index]
		if not pair is Array or pair.size() != 2:
			return false
		for coordinate in pair:
			if not (coordinate is int or coordinate is float) or coordinate != int(coordinate):
				return false
		if Vector2i(int(pair[0]), int(pair[1])) != cells[index]:
			return false
	return true

func _battle_plain(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var kind := int(payload.kind)
	for z in range(-56, 57, 4):
		for x in range(-56, 57, 4):
			var at: Vector3 = payload.base + Vector3(x, 0, z)
			if Facility.placement_error(game, at, payload.team, kind) != "":
				continue
			var factory: Facility = game.supply.build_facility(at, payload.team, kind)
			if is_instance_valid(factory):
				_report("plain", {"id": game.net_game.id_of(factory), "cells": _encode_cells(Array(factory.pad_cells)),
					"yaw": factory.rotation.y, "marked": factory.has_meta("bp_tool")})
				return
	_report("plain", {"error": "No legal original facility site"})

func _exit_error(factory: Facility, axis: Vector3) -> String:
	if not factory.global_basis.z.is_equal_approx(axis):
		return "Incorrect yaw"
	var offset := factory.vehicle_exit_point() - factory.global_position
	offset.y = 0
	if not offset.normalized().is_equal_approx(axis) or absf(offset.length() - 15.6) > 0.01:
		return "Incorrect vehicle exit"
	var at := factory.global_position + axis * 19.0
	var old := factory.global_position + Vector3.BACK * 19.0
	if (not Facility.on_lane(factory, Rect2(Vector2(at.x, at.z) - Vector2.ONE, Vector2(2, 2)))
			or Facility.on_lane(factory, Rect2(Vector2(old.x, old.z) - Vector2.ONE, Vector2(2, 2)))):
		return "Incorrect factory lane"
	return ""

func _find_sites(c: CommandLayer, axis: Vector3) -> Dictionary:
	var checks = c._bf_placement._checks
	var base: Vector3 = g.supply.fobs[0].global_position
	var sites := {}
	for z in range(-56, 57, 4):
		for x in range(-56, 57, 4):
			c._test_ground = base + Vector3(x, 0, z)
			var at: Vector3 = c._area_at()
			var plain := Facility.placement_error(g, at, c.team, Facility.Kind.FACTORY)
			if not checks.begin_sample(g, Tool.FACTORY, axis):
				return {}
			var turned := Facility.placement_error(g, at, c.team, Facility.Kind.FACTORY)
			g.remove_meta("bp_facility_turn")
			if plain.is_empty() and not turned.is_empty():
				sites["reject"] = at
			elif not plain.is_empty() and turned.is_empty():
				sites["allow"] = at
			if sites.size() == 2:
				return sites
	return sites

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	if not is_instance_valid(g.supply) or g.supply.fobs.size() < 2:
		return "Initial FOB replay missing"
	var c = g.command
	if (factory_api.where() != "window" or c.get("_bf_free_rotation") != FACTORY_FREE
			or g.map.has_method("_bf_solid") != FACTORY_FREE):
		return "Wrong window factory mode"
	if c.has_method("_bf_draw_models") != FACTORY_PREVIEWS or ("_bf_sampling" in c) != FACTORY_PREVIEWS:
		return "Wrong preview configuration"
	if not factory_api.in_battle("factory_mode", {}):
		return "Could not request battle mode"
	var mode := await _wait_report("mode")
	if (mode.is_empty() or mode.role != "battle" or mode.rotation != FACTORY_FREE
			or mode.geometry != FACTORY_FREE or not mode.command):
		return "Wrong battle factory mode: " + str(mode)
	print("PROBE factory mode window=", c._bf_free_rotation, " battle=", mode.rotation, " previews=", FACTORY_PREVIEWS)
	if CHECK_ORDINARY:
		return await _ordinary_facilities(c, Vector3(1, 0, 1).normalized())
	var bp = c._bf_placement
	var base: Vector3 = g.supply.fobs[0].global_position
	c.build_mode = true
	c.tool = Tool.FACTORY
	c._test_ground = base
	if not bp._sync():
		return "BP factory input is inactive"
	bp._anchor = c._area_at()
	c._test_ground = bp._anchor + Vector3(12, 0, 10)
	bp._update_direction(true)
	var axis: Vector3 = Vector3(12, 0, 10).normalized() if FACTORY_FREE else Vector3.RIGHT
	if not bp._direction.is_equal_approx(axis):
		return "Wrong Ctrl drag result"
	bp._end_drag()
	axis = Vector3(1, 0, 1).normalized() if FACTORY_FREE else Vector3.RIGHT
	var sites := _find_sites(c, axis)
	if sites.size() != 2:
		return "Missing opposite preflight sites"
	# Bypass the window's check here to verify the authoritative process refuses it.
	c._test_ground = sites.reject
	c._pit_face = axis
	c._net_commit()
	var rejected := await _wait_report("commit1")
	if (rejected.is_empty() or rejected.reason.is_empty() or rejected.added != 0
			or rejected.scope_left or g.has_meta("bp_facility_turn")):
		return "Factory should be rejected on battle: " + str(rejected)
	if FACTORY_NATURAL:
		if not factory_api.in_battle("factory_stage_worker", {"at": sites.allow, "axis": axis}):
			return "Could not request worker staging"
		var staged := await _wait_report("staged-worker", 2300)
		if staged.is_empty() or staged.error != "":
			return "Could not stage a native worker: " + str(staged)
		print("PROBE factory worker staged ", staged)
	c.build_mode = true
	c.tool = Tool.FACTORY
	c._test_ground = sites.allow
	if not bp._sync():
		return "Could not resync factory tool"
	bp._anchor = c._area_at()
	bp._direction = axis
	bp._commit()
	var allowed := await _wait_report("commit2")
	if (allowed.is_empty() or not allowed.reason.is_empty() or allowed.added != 1
			or allowed.scope_left or g.has_meta("bp_facility_turn")
			or not Vector2(allowed.axis[0], allowed.axis[1]).is_equal_approx(Vector2(axis.x, axis.z))):
		return "Factory should be allowed on battle: " + str(allowed)
	print("PROBE factory preflight rejected=", rejected.reason, " allowed_id=", allowed.id, " axis=", axis)
	var factory: Facility
	for frame in 300:
		await wait_frames(1)
		factory = _factory_by_id(g, int(allowed.id))
		if factory != null:
			break
	if factory == null or not factory.has_method("_bf_on_lane") or factory.get_meta("test_fac_event", []) != [8, true, true]:
		return "Window factory missing from marked FAC"
	var error := _exit_error(factory, axis)
	if not error.is_empty():
		return "Window: " + error
	if FACTORY_NATURAL:
		return await _natural_factory(factory, axis, int(allowed.id))
	if not factory_api.in_battle("factory_complete", {"id": int(allowed.id), "axis": axis}):
		return "Could not request battle completion"
	var built := await _wait_report("built-" + str(int(allowed.id)))
	error = await _check_factory_built(factory, axis, int(allowed.id), built)
	if not error.is_empty():
		return error
	if FACTORY_SAVE:
		return await _roundtrip_split_factory(factory, axis, mode)
	return await _check_plain(c, base, Facility.Kind.FACTORY)

func _check_factory_built(factory: Facility, axis: Vector3, id: int, built: Dictionary) -> String:
	if built.is_empty() or built.error != "":
		return "Invalid battle result: " + str(built)
	for frame in 300:
		if factory.built:
			break
		await wait_frames(1)
	var window_built := _collision_state(factory, axis)
	if (not window_built.built or not built.built or built.boxes <= 0 or built.wrong != 0
			or window_built.boxes != int(built.boxes) or window_built.roots != int(built.roots) or window_built.wrong != int(built.wrong)
			or (FACTORY_FREE and built.roots <= 0) or not is_equal_approx(float(built.yaw), factory.rotation.y)
			or not _same_cells(built.cells, Array(factory.pad_cells))):
		return "Factory completion mismatch: %s / %s" % [window_built, built]
	print("PROBE marked factory id=", id, " yaw=", rad_to_deg(factory.rotation.y),
		" boxes=", window_built.boxes, " roots=", window_built.roots)
	return ""

func _check_plain(c: CommandLayer, base: Vector3, kind: int) -> String:
	if not factory_api.in_battle("factory_plain", {"base": base, "team": c.team, "kind": kind}):
		return "Could not request original FAC"
	var plain := await _wait_report("plain")
	if plain.is_empty() or plain.has("error") or plain.marked or not is_zero_approx(plain.yaw):
		return "Expected unmarked battle factory: " + str(plain)
	var native: Facility
	for frame in 300:
		await wait_frames(1)
		native = _factory_by_id(g, int(plain.id))
		if native != null:
			break
	if (native == null or native.kind != kind or native.has_meta("bp_tool") or native.has_method("_bf_on_lane")
			or native.get_meta("test_fac_event", []) != [7, false, true]
			or not is_zero_approx(native.rotation.y) or not _same_cells(plain.cells, Array(native.pad_cells))):
		return "Original FAC receipt mismatch"
	print("PROBE FAC 8 -> 7 with made last, original kind=", kind, " id=", plain.id)
	return ""

# Include split_facilities.gd

# Sample around the actual door plane. The window may interpolate at different
# frames, so compare crossings in factory space instead of frame by frame.
func _sample_departure(trace: Dictionary, factory: Facility, vehicle: Vehicle, network_id: int) -> void:
	var ids: Array = trace.net_ids
	if ids.is_empty() or ids.back() != network_id:
		ids.append(network_id)
	var point := factory.to_local(vehicle.global_position)
	var facing := (-vehicle.global_basis.z).dot(factory.global_basis.z)
	var door_z := Facility.FAC_D * 0.5
	if not trace.has("first"):
		trace.first = [point.x, point.z, facing]
	var last: Vector3 = trace.get("last", point)
	if not trace.has("cross") and last.z < door_z and point.z >= door_z:
		var weight := (door_z - last.z) / (point.z - last.z)
		trace.cross = [lerpf(last.x, point.x, weight), door_z, minf(trace.last_facing, facing), point.distance_to(last)]
	var outside_z := door_z + 6.0
	if not trace.has("outside") and last.z < outside_z and point.z >= outside_z:
		var weight := (outside_z - last.z) / (point.z - last.z)
		trace.outside = [lerpf(last.x, point.x, weight), outside_z,
			lerpf(trace.last_facing, facing, weight), point.distance_to(last)]
	trace.last = point
	trace.last_facing = facing

func _departure_error(trace: Dictionary) -> String:
	if float(trace.get("door", 0.0)) < 0.97:
		return "Factory door did not open"
	if not trace.has("first") or absf(trace.first[1]) >= Facility.FAC_D * 0.5:
		return "First vehicle sample was outside the factory"
	if not trace.has("cross") or not trace.has("outside"):
		return "Missing door crossing or position outside"
	var cross: Array = trace.cross
	if absf(cross[0] - Facility.DOOR_X) >= 1.5 or cross[2] < 0.98 or cross[3] > 3.0:
		return "Wrong door crossing x/z/forward dot/sample gap"
	var outside: Array = trace.outside
	if absf(outside[0] - Facility.DOOR_X) >= 1.5 or outside[2] < 0.98 or outside[3] > 3.0:
		return "Wrong exit lane x/z/forward dot/sample gap"
	return ""

func _battle_stage_worker(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var command: CommandLayer = game.command
	var at: Vector3 = payload.at
	var axis: Vector3 = payload.axis
	var side := Vector3.UP.cross(axis)
	var target := Vector3.INF
	var best := INF
	for offset in [-axis * 11.0, side * 9.0, -side * 9.0]:
		var here: Vector3 = at + offset
		if not game.map.covers(here) or game.map.is_solid_world(here):
			continue
		for soldier: Soldier in game.soldiers:
			if not is_instance_valid(soldier) or soldier.team != command.team or not command._can_crew(soldier.brain):
				continue
			var distance := soldier.global_position.distance_squared_to(here)
			if distance < best:
				factory_worker = soldier
				target = here
				best = distance
	if not is_instance_valid(factory_worker):
		_report("staged-worker", {"error": "No available opening soldier or clear staging point"})
		return
	var previous := command.selected_men.duplicate()
	command.selected_men.assign([factory_worker.brain])
	command._order_men_to(target)
	command.selected_men.assign(previous)
	for frame in 1700:
		if not is_instance_valid(factory_worker) or factory_worker.dead:
			break
		var gap := factory_worker.global_position - target
		if Vector2(gap.x, gap.z).length() < 2.5:
			_report("staged-worker", {"error": "", "worker": str(factory_worker.name),
				"walked_from_m": sqrt(best), "site_gap_m": factory_worker.global_position.distance_to(at)})
			return
		await wait_frames(1)
	_report("staged-worker", {"error": "Opening soldier did not reach staging point",
		"target": str(target), "worker_at": str(factory_worker.global_position) if is_instance_valid(factory_worker) else "lost"})

func _battle_natural(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var id := int(payload.id)
	var axis: Vector3 = payload.axis
	var factory := _factory_by_id(game, id)
	if factory == null or not factory.has_meta("bp_tool") or factory.built or not game.trench.works.has(factory.site_cell):
		_report("natural-built", {"error": "Expected unfinished battle factory and registered work"})
		return
	var command: CommandLayer = game.command
	if not is_instance_valid(factory_worker) or not command._can_crew(factory_worker.brain):
		_report("natural-built", {"error": "Staged worker cannot take the site order"})
		return
	var previous := command.selected_men.duplicate()
	command.selected_men.assign([factory_worker.brain])
	command._crew_site(factory.site_cell)
	command.selected_men.assign(previous)
	var started := Time.get_ticks_msec()
	var initial: Dictionary = game.trench.works[factory.site_cell]
	var initial_done := float(initial.get("done", 0))
	var peak_done := initial_done
	var peak_crew := 0
	for frame in 6200:
		if factory.built:
			break
		var work: Dictionary = game.trench.works.get(factory.site_cell, {})
		peak_done = maxf(peak_done, float(work.get("done", 0)))
		var crew: Array = work.get("crew", [])
		peak_crew = maxi(peak_crew, crew.size())
		await wait_frames(1)
	if not factory.built:
		_report("natural-built", {"error": "Factory did not finish naturally",
			"site": str(factory.site_cell), "progress": [initial_done, peak_done], "crew": peak_crew, "work_present": game.trench.works.has(factory.site_cell)})
		return
	var state := _battle_built_state(factory, axis)
	state["ms"] = Time.get_ticks_msec() - started
	state["progress"] = [initial_done, peak_done]
	state["crew"] = peak_crew
	_report("natural-built", state)

func _battle_produce(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var factory := _factory_by_id(game, int(payload.id))
	var command: CommandLayer = game.command
	var tool := -1
	for name in ["TANK", "BMP", "APC", "BTR", "STRYKER"]:
		var candidate: int = Tool.get(name, -1)
		if candidate >= 0 and command.tool_available(candidate) and CommandLayer.TOOL_TRAINER[candidate] == Facility.Kind.FACTORY:
			tool = candidate
			break
	if tool < 0 or factory == null or factory.team != command.team:
		_report("natural-vehicle", {"error": "No available factory vehicle tool for the player factory"})
		return
	var kind: int = CommandLayer.TOOL_UNIT[tool]
	var cost := command.price_of(tool)
	var existing: Array = game.vehicles.duplicate()
	var emitted := []
	factory.produced.connect(func(_who, category, unit): emitted.append([category, unit]), CONNECT_ONE_SHOT)
	if not game.supply.train_at(command.team, factory, kind, cost):
		_report("natural-vehicle", {"error": "Native train_at refused order", "kind": kind, "cost": cost})
		return
	print("PROBE factory order train_at tool=", Tool.find_key(tool), " kind=", kind, " cost=", cost, " queue=", factory.queue)
	var vehicle: Vehicle
	for frame in 3600:
		for candidate: Vehicle in game.vehicles:
			if (is_instance_valid(candidate) and candidate.team == factory.team and not existing.has(candidate)
					and candidate.factory_departing() and candidate._factory_gate != null
					and candidate._factory_gate.get_ref() == factory):
				vehicle = candidate
				break
		if vehicle != null:
			break
		await wait_frames(1)
	if vehicle == null or emitted != [[Facility.Kind.FACTORY, kind]]:
		_report("natural-vehicle", {"error": "No departing vehicle from native production", "produced": emitted,
			"queue": factory.queue})
		return
	_report("natural-vehicle", {"error": "", "kind": vehicle.kind, "team": vehicle.team,
		"slot": game.vehicles.find(vehicle)})
	var trace := {"door": 0.0, "begin_ms": Time.get_ticks_msec(),
		"net_ids": []}
	for frame in 1800:
		trace.door = maxf(trace.door, factory._door_t)
		_sample_departure(trace, factory, vehicle, game.net_game.id_of(vehicle))
		if not vehicle.factory_departing():
			trace["end_ms"] = Time.get_ticks_msec()
			break
		await wait_frames(1)
	_report("natural-departure", trace)

func _natural_factory(factory: Facility, axis: Vector3, id: int) -> String:
	if factory.built or not factory_api.in_battle("factory_natural", {"id": id, "axis": axis}):
		return "Expected unfinished window factory and battle observer"
	var built := await _wait_report("natural-built", 7200)
	var error := await _check_factory_built(factory, axis, id, built)
	if not error.is_empty():
		return error
	if built.progress[1] <= built.progress[0] or int(built.crew) <= 0:
		return "No active crew or natural work progress before factory completion: " + str(built)
	print("PROBE factory natural build work-to-built battle ms=", built.ms, " progress=", built.progress, " crew=", built.crew)
	var existing: Array = g.vehicles.duplicate()
	if not factory_api.in_battle("factory_produce", {"id": id}):
		return "Could not request native production order"
	var made := await _wait_report("natural-vehicle", 4500)
	if made.is_empty() or made.error != "":
		return "Native factory production: " + str(made)
	var vehicle: Vehicle
	var trace := {"door": 0.0, "net_ids": []}
	for frame in 2100:
		trace.door = maxf(trace.door, factory._door_t)
		if vehicle == null:
			for candidate: Vehicle in g.vehicles:
				if (not is_instance_valid(candidate) or existing.has(candidate)
						or candidate.team != int(made.team) or candidate.kind != int(made.kind)):
					continue
				var local := factory.to_local(candidate.global_position)
				if (absf(local.x - Facility.DOOR_X) < 1.5 and absf(local.z) < Facility.FAC_D * 0.5):
					if vehicle != null:
						return "Multiple new matching vehicles inside the factory"
					vehicle = candidate
		if vehicle != null:
			_sample_departure(trace, factory, vehicle, g.net_game.id_of(vehicle))
			if trace.has("outside"):
				break
		await wait_frames(1)
	var battle := await _wait_report("natural-departure", 1800)
	print("PROBE factory vehicle kind=", made.kind, " slots=", made.slot, "/", g.vehicles.find(vehicle),
		" battle=", battle, " window=", trace)
	if not is_instance_valid(vehicle):
		return "Produced vehicle replay missing or wrong kind"
	if not battle.has("end_ms"):
		return "Battle departure did not finish"
	for role in ["battle", "window"]:
		error = _departure_error(battle if role == "battle" else trace)
		if not error.is_empty():
			return role + ": " + error
	var battle_id := _stable_vehicle_id(battle.net_ids)
	var window_id := _stable_vehicle_id(trace.net_ids)
	if battle_id <= 0 or window_id <= 0:
		return "Missing stable positive vehicle network ID: battle=%s window=%s" % [battle.net_ids, trace.net_ids]
	if battle_id != window_id:
		return "Stable vehicle network IDs differ"
	return ""

func _stable_vehicle_id(ids: Array) -> int:
	# A new hull can start at 0 before the native stream assigns its ID.
	var assigned: Array = ids.filter(func(id): return int(id) > 0)
	return int(assigned[0]) if assigned.size() == 1 and int(ids.back()) > 0 else 0

# Include split_factory_save.gd
