const ORDINARY_FACILITY_NAMES := ["RESEARCH", "HELIPAD", "BARRACKS", "MEDIC_TENT", "SILO"]

func _prepare_facilities(payload: Dictionary) -> void:
	var game: Node = factory_api.get_game()
	var net: SupplyNet = game.supply
	net.credit(int(payload.team), 20000.0, int(payload.force))
	_report("facility-prep", {"balance": net.balance(int(payload.team), int(payload.force)),
		"silo_available": NukeStrike.offered(), "sealed_args": UserArgs.sealed()})

func _ordinary_site(c: CommandLayer, axis: Vector3, kind: int) -> Vector3:
	var checks = c._bf_placement._checks
	for fob in g.supply.fobs:
		if fob.team != c.team:
			continue
		var base: Vector3 = fob.global_position
		for radius in range(16, 113, 4):
			for step in range(-radius, radius + 1, 4):
				for offset in [Vector2(radius, step), Vector2(-radius, step), Vector2(step, radius), Vector2(step, -radius)]:
					c._test_ground = base + Vector3(offset.x, 0, offset.y)
					var at: Vector3 = c._area_at()
					if not checks.begin_sample(g, c.tool, axis):
						return Vector3.INF
					var reason := Facility.placement_error(g, at, c.team, kind)
					g.remove_meta("bp_facility_turn")
					if reason.is_empty():
						return c._test_ground
	return Vector3.INF

func _facility_geometry_error(facility: Facility, axis: Vector3, authoritative: bool) -> String:
	if not facility.global_basis.z.is_equal_approx(axis):
		return "Incorrect facility yaw"
	match facility.kind:
		Facility.Kind.FACTORY:
			return _exit_error(facility, axis)
		Facility.Kind.BARRACKS:
			var z: float = facility._hull_at().z + facility._hull().z * 0.5 + 1.0
			if not facility.spawn_point().is_equal_approx(facility.to_global(Vector3(0, 0, z))):
				return "Incorrect infantry spawn point"
			var source: String = facility.get_script().source_code
			if source.contains("brain.take_order") != authoritative:
				return "Barracks order hook in wrong process"
		Facility.Kind.HELIPAD:
			var registry: Helipad = facility.game.helipad
			if (not is_instance_valid(facility._bf_pad_mark) or registry == null
					or not registry.pads.has(facility._bf_pad_mark) or registry.pads.size() != registry.spots.size()):
				return "Incorrect native helipad mark or landing spot"
		Facility.Kind.RESEARCH:
			if not facility.get("_research_visual") is KitVisual:
				return "Missing research kit"
		Facility.Kind.SILO:
			if not facility.get("_silo_visual") is KitVisual:
				return "Missing silo kit"
	return ""

func _ordinary_facilities(c: CommandLayer, axis: Vector3) -> String:
	if not factory_api.in_battle("prepare_facilities", {"team": c.team, "force": c.force}):
		return "Could not supply ordinary facility fixture"
	var prep := await _wait_report("facility-prep")
	if prep.is_empty() or prep.balance <= 0:
		return "Ordinary facility fixture had no supply"
	var attempt := 0
	var helipad_id := 0
	var bp = c._bf_placement
	for name: String in ORDINARY_FACILITY_NAMES:
		var tool: int = Tool[name]
		var kind: int = Facility.Kind[name]
		if (bp._tools.facility_kind(tool) != kind or bp._tools.split_facility_tool(kind) != tool
				or bp._tools.split_facility_tool(Facility.Kind.DOCKS) != -1):
			return "Unexpected split facility mapping: " + name
		if kind == Facility.Kind.SILO:
			if NukeStrike.offered() != prep.silo_available:
				return "SILO availability differs between processes"
			if not NukeStrike.offered() and UserArgs.sealed() and prep.sealed_args:
				print("PROBE SKIP SILO: stock --nuke is unavailable in both sealed game processes")
				continue
		if not c.tool_available(tool):
			return "%s unavailable (tech=%s, silo=%s)" % [name, g.supply.tech_open(c.team), prep.silo_available]
		c.build_mode = true
		c.tool = tool
		var point := _ordinary_site(c, axis, kind)
		if not point.is_finite():
			return "Missing legal site for " + name
		c._test_ground = point
		if not bp._sync():
			return "Could not sync facility input for " + name
		bp._anchor = c._area_at()
		bp._direction = axis
		bp._commit()
		attempt += 1
		var placed := await _wait_report("commit" + str(attempt))
		if (placed.is_empty() or placed.reason != "" or placed.added != 1 or placed.scope_left
				or g.has_meta("bp_facility_turn")
				or not Vector2(placed.axis[0], placed.axis[1]).is_equal_approx(Vector2(axis.x, axis.z))):
			return "Battle creation failed for %s: %s" % [name, placed]
		var facility: Facility
		for frame in 300:
			await wait_frames(1)
			facility = _factory_by_id(g, int(placed.id))
			if facility != null:
				break
		if (facility == null or facility.kind != kind or facility.get_meta("bp_tool", -1) != tool
				or facility.has_method("_bf_on_lane") or facility.get_meta("test_fac_event", []) != [8, true, true]
				or not facility.global_basis.z.is_equal_approx(axis)):
			return "Wrong marked window FAC for " + name
		if not factory_api.in_battle("factory_complete", {"id": int(placed.id), "axis": axis}):
			return "Could not request completion for " + name
		var built := await _wait_report("built-" + str(int(placed.id)))
		if built.is_empty() or built.error != "" or built.tool != tool or built.kind != kind:
			return "Incorrect battle completion for %s: %s" % [name, built]
		for frame in 300:
			if facility.built:
				break
			await wait_frames(1)
		var window := _collision_state(facility, axis)
		var geometry_error := _facility_geometry_error(facility, axis, false)
		if (not window.built or not built.built or geometry_error != ""
				or window.boxes != int(built.boxes) or window.roots != int(built.roots)
				or window.wrong != 0 or built.wrong != 0
				or (kind != Facility.Kind.HELIPAD and (window.boxes <= 0 or (FACTORY_FREE and window.roots <= 0)))
				or not is_equal_approx(float(built.yaw), facility.rotation.y)
				or not _same_cells(built.cells, Array(facility.pad_cells))):
			return "Facility geometry failed for %s: %s / %s / %s" % [name, window, built, geometry_error]
		if kind == Facility.Kind.HELIPAD:
			helipad_id = int(placed.id)
		print("PROBE ordinary ", name, " id=", int(placed.id), " yaw=", rad_to_deg(facility.rotation.y),
			" boxes=", window.boxes, " roots=", window.roots, " FAC=8")
	var error := await _check_plain(c, g.supply.fobs[0].global_position, Facility.Kind.MEDIC_TENT)
	if not error.is_empty():
		return error
	error = await _release_helipad(g, helipad_id)
	if not error.is_empty():
		return "Window helipad release: " + error
	if not factory_api.in_battle("release_helipad", {"id": helipad_id}):
		return "Could not request battle helipad release"
	var released := await _wait_report("released-helipad")
	if released.is_empty() or released.error != "":
		return "Battle helipad release: " + str(released)
	print("PROBE helipad release id=", helipad_id, " removed its pad and spot on both processes")
	return ""

func _battle_release_helipad(payload: Dictionary) -> void:
	var error := await _release_helipad(factory_api.get_game(), int(payload.id))
	_report("released-helipad", {"error": error})

func _release_helipad(game: Node, id: int) -> String:
	var facility := _factory_by_id(game, id)
	if facility == null or not is_instance_valid(facility._bf_pad_mark):
		return "Missing facility pad"
	var registry: Helipad = game.helipad
	var index := registry.pads.find(facility._bf_pad_mark)
	if index < 0 or registry.spots.size() != registry.pads.size():
		return "Missing pad or spot before release"
	var mark_id: int = facility._bf_pad_mark.get_instance_id()
	var pads := Array(registry.pads).duplicate()
	var spots := Array(registry.spots).duplicate()
	pads.remove_at(index)
	spots.remove_at(index)
	facility.release()
	await wait_frames(2)
	if Array(registry.pads) != pads or Array(registry.spots) != spots or is_instance_id_valid(mark_id):
		return "Release did not remove exactly its pad and spot"
	return ""
