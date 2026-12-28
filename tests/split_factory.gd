const FACTORY_FREE := true
const FACTORY_PREVIEWS := true
const CHECK_ORDINARY := false
const FACTORY_REPORT := "user://factory-"
const Tool = CommandLayer.Tool
var factory_api
var factory_attempt := 0

func split_setup(api) -> bool:
	factory_api = api
	api.register_battle_action("factory_mode", _battle_mode)
	api.register_battle_action("factory_complete", _battle_complete)
	api.register_battle_action("factory_plain", _battle_plain)
	api.register_battle_action("prepare_facilities", _prepare_facilities)
	api.register_battle_action("release_helipad", _battle_release_helipad)
	if api.where() == "battle":
		Engine.set_meta("test_factory_commit", _battle_commit)
		return true
	return false

func _report(name: String, value: Dictionary) -> void:
	var file := FileAccess.open(FACTORY_REPORT + name, FileAccess.WRITE)
	file.store_string(JSON.stringify(value))
	file.close()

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
		"geometry": game.map.has_method("_bf_solid"), "command": "_bf_facility_owner" in game.command})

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
	var state := _collision_state(factory, axis)
	state["error"] = _facility_geometry_error(factory, axis, true)
	state["tool"] = factory.get_meta("bp_tool", -1)
	state["kind"] = factory.kind
	state["yaw"] = factory.rotation.y
	state["cells"] = _encode_cells(Array(factory.pad_cells))
	_report(name, state)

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
	if not factory_api.in_battle("factory_complete", {"id": int(allowed.id), "axis": axis}):
		return "Could not request battle completion"
	var built := await _wait_report("built-" + str(int(allowed.id)))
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
	print("PROBE marked factory id=", allowed.id, " yaw=", rad_to_deg(factory.rotation.y),
		" boxes=", window_built.boxes, " roots=", window_built.roots)
	return await _check_plain(c, base, Facility.Kind.FACTORY)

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
