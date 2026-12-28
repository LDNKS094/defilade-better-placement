const Tool = CommandLayer.Tool
const FOUR_WAY_FOB := false
const REPORT := "user://split-fob-"
var split_api

func split_setup(api) -> bool:
	split_api = api
	api.register_battle_action("split_fob_finish", _battle_finish)
	api.register_battle_action("split_fob_outpost", _battle_outpost)
	api.register_battle_action("split_fob_house", _battle_house)
	return api.where() == "battle"

func _write_report(name: String, data: Dictionary) -> void:
	var file := FileAccess.open(REPORT + name, FileAccess.WRITE)
	file.store_var(data)

func _read_report(name: String) -> Dictionary:
	for frame in 420:
		await wait_frames(1)
		if FileAccess.file_exists(REPORT + name):
			var file := FileAccess.open(REPORT + name, FileAccess.READ)
			var data = file.get_var()
			if data is Dictionary:
				return data
	return {}

func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)

func _isolation(game: Node) -> bool:
	return (game.supply._bf_slice.is_valid() and game.supply._bf_route_search == null
		and game.supply._bf_route_network == null and not game.supply.has_method("_bf_publish_route_changes"))

func _snapshot(game: Node, fob: Fob) -> Dictionary:
	var link: Dictionary = game.supply.links.get(fob.get_instance_id(), {})
	var segments := []
	var strips := []
	var wall_groups := 0
	var wall_strips := []
	for road in link.get("roads", []):
		segments.append([road.a, road.b, road.width])
	for box in fob._boxes:
		strips.append([box.center, box.size])
	if fob.hesco != null and "_groups" in fob.hesco:
		wall_groups = fob.hesco._groups.size()
		for group in fob.hesco._groups.values():
			for id: int in group:
				var box: Dictionary = game.arena.boxes[id]
				wall_strips.append([box.center, box.size])
	return {"id": game.net_game.id_of(fob), "axis": fob.global_basis.z, "door": fob._door,
		"delivery": fob.delivery_point(), "roads": segments, "heads": OutpostLink.heads(fob),
		"strips": strips, "wall_groups": wall_groups, "wall_strips": wall_strips,
		"built": fob.built, "pad": fob.pad_cells.duplicate(),
		"rotation": game.command.get("_bf_free_rotation"), "isolation": _isolation(game)}

func _block_doors(game: Node, fob: Fob, obstacles: Array) -> bool:
	var centre := fob.global_position
	var point := fob.delivery_point()
	if not FobDoors.open(game.supply, centre, point, FobDoors._off(game.supply, fob)):
		return false
	game.supply.set_meta("test_fob_obstacles", obstacles)
	return not FobDoors.open(game.supply, centre, point, FobDoors._off(game.supply, fob))

func _battle_finish(payload: Dictionary) -> void:
	var game: Node = split_api.get_game()
	var fob = game.net_game.obj(int(payload.id))
	if not fob is Fob or not fob.has_meta("bp_split_fob"):
		_write_report("finished", {"error": "Battle FOB not marked"})
		return
	var before := _snapshot(game, fob)
	var obstacles: Array = payload.obstacles
	if not obstacles.is_empty() and not _block_doors(game, fob, obstacles):
		_write_report("finished", {"error": "Battle default gate blockage not demonstrated"})
		return
	var tr: TrenchNet = game.trench
	var keys: Array = []
	for cell in fob.pad_cells:
		if tr.works.has(cell):
			tr.works[cell].done = true
			keys.append(cell)
	if keys.is_empty() or not NetWorks.outer(game):
		_write_report("finished", {"error": "No FOB work to finish"})
		return
	NetWorks.root(game, tr.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])
	_write_report("finished", {"error": "", "before": before, "after": _snapshot(game, fob)})

func _battle_outpost(payload: Dictionary) -> void:
	var game: Node = split_api.get_game()
	var base = game.net_game.obj(int(payload.id))
	var report := {"error": "Native OUTPOST unavailable near completed FOB"}
	if base is Fob:
		var ui = game.command.op_place()
		var origin: Vector3 = base.global_position
		var facing := Vector2(1, 2).normalized()
		for ring in range(30, 135, 8):
			for step in range(16):
				var offset := Vector2.RIGHT.rotated(float(step) * TAU / 16.0) * ring
				var point: Vector3 = ui.snap(origin + Vector3(offset.x, 0, offset.y))
				var post: Fob = game.supply.build_outpost(point, base.team, facing, base)
				if not is_instance_valid(post):
					continue
				_write_report("outpost", {"error": "", "id": game.net_game.id_of(post), "facing": post.facing,
					"axis": post.global_basis.z, "marked": post.has_meta("bp_tool")})
				return
	_write_report("outpost", report)

func _site(command: CommandLayer, centre: Vector3) -> Vector3:
	for radius in range(60, 217, 8):
		for step in range(-radius, radius + 1, 8):
			for shift in [Vector2(step, radius), Vector2(step, -radius), Vector2(radius, step), Vector2(-radius, step)]:
				command._test_ground = centre + Vector3(shift.x, 0, shift.y)
				var at: Vector3 = command._area_at()
				if command._area_error(at).is_empty() and FobHouse.site_of(g, at) == null:
					return at
	return Vector3.INF

func _geometry(fob: Fob, axis: Vector3) -> String:
	if not fob.global_basis.z.is_equal_approx(axis) or not fob.hesco:
		return "FOB yaw or Hesco geometry missing"
	var head: Array = OutpostLink.heads(fob)[0]
	var gate: Vector3 = fob.to_global(fob.hesco.plan.gates[0])
	if head[0].distance_to(_xz(gate) + head[1] * 1.55) >= 0.001:
		return "Outpost head does not match the rotated gate"
	var radius := fob.traffic_rect().size.x * 0.5 + 0.8
	var tip := fob.to_global(Vector3(-radius, 0, -radius))
	var vertices := PackedVector3Array([Vector3.ZERO])
	g.command.op_place()._mark_base(vertices, PackedVector3Array(), PackedColorArray(), fob, Color.WHITE)
	if vertices[0] != Vector3.ZERO or not Array(vertices.slice(1)).any(func(v): return v.distance_to(tip) < 0.5):
		return "Window link marker did not use the rotated footprint"
	if not FOUR_WAY_FOB:
		var centre := fob.traffic_rect().get_center()
		var h := radius - 0.8
		if (not fob._bf_spacing(Rect2(centre + Vector2(h * 1.2, 0), Vector2.ONE * 0.1), 0)
				or fob._bf_spacing(Rect2(centre + Vector2.ONE * h * 0.9, Vector2.ONE * 0.1), 0)):
			return "Rotated occupancy did not match the footprint"
	return ""

func _check_roads(window: Dictionary, battle: Dictionary, blocked: bool) -> String:
	if not window.door.is_equal_approx(battle.door) or not window.delivery.is_equal_approx(battle.delivery):
		return "Door divergence window=%s / %s battle=%s / %s" % [window.door, window.delivery, battle.door, battle.delivery]
	if (not window.built or not battle.built or window.heads != battle.heads
			or window.pad != battle.pad or window.strips != battle.strips
			or window.wall_groups <= 0 or window.wall_groups != battle.wall_groups
			or window.wall_strips != battle.wall_strips):
		return "FOB heads, occupancy or construction differs"
	if window.roads.is_empty() or battle.roads.is_empty():
		return "Missing native connection roads"
	var door := _xz(window.delivery)
	for data in [window, battle]:
		if data.roads.front()[0].distance_to(door) > 0.1:
			return "Connection does not start at its delivery point"
	var different := absi(window.roads.size() - battle.roads.size())
	var max_delta := 0.0
	for i in mini(window.roads.size(), battle.roads.size()):
		var a: Array = window.roads[i]
		var b: Array = battle.roads[i]
		var delta := maxf(a[0].distance_to(b[0]), a[1].distance_to(b[1]))
		max_delta = maxf(max_delta, delta)
		if delta > 0.001 or not is_equal_approx(a[2], b[2]):
			different += 1
	print("PROBE FOB roads window=", window.roads.size(), " battle=", battle.roads.size(),
		" different=", different, " max_delta=", max_delta, " blocked=", blocked, " door=", door,
		" destinations=", window.roads.back()[1], "/", battle.roads.back()[1])
	return ""

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	if not is_instance_valid(g.supply) or g.supply.fobs.size() < 2:
		return "Missing initial FOB replay"
	var c = g.command
	var bp = c._bf_placement
	if not _isolation(g) or bp._route_editor != null or c._bf_free_rotation == FOUR_WAY_FOB:
		return "Unexpected window rotation or route state"
	var known := {}
	var centre := Vector3.INF
	for fob in g.supply.fobs:
		known[g.net_game.id_of(fob)] = true
		if fob.team == c.team:
			centre = fob.global_position
	c.build_mode = true
	c.tool = Tool.FOB
	var at := _site(c, centre)
	if not at.is_finite() or not bp._sync():
		return "No legal empty FOB site"
	var axis := Vector3.RIGHT if FOUR_WAY_FOB else Vector3(1, 0, 1).normalized()
	bp._anchor = at
	c._test_ground = at + axis * 10.0
	bp._update_direction(true)
	if not bp._direction.is_equal_approx(axis) or not c._area_at().is_equal_approx(at):
		return "Window FOB drag did not preserve site or direction"
	bp._commit()
	var fob: Fob
	for frame in 360:
		await wait_frames(1)
		for candidate in g.supply.fobs:
			if not known.has(g.net_game.id_of(candidate)) and candidate.team == c.team and candidate.global_position.distance_to(at) < 6.0:
				fob = candidate
				break
		if fob != null:
			break
	if fob == null or fob.get_meta("test_fob_event", []) != [8, true, true] or not fob.global_basis.z.is_equal_approx(axis):
		return "Window did not receive the marked, rotated FOB"
	var id: int = g.net_game.id_of(fob)
	var before := _snapshot(g, fob)
	var obstacles := []
	if not FOUR_WAY_FOB:
		var point := _xz(fob.delivery_point())
		var radial := (point - _xz(fob.global_position)).normalized()
		var neighbour := point + radial.orthogonal() * 9.0
		obstacles = [Rect2(point - radial * 2.0 - Vector2.ONE * 2.0, Vector2.ONE * 4.0),
			Rect2(neighbour - Vector2.ONE * 1.5, Vector2.ONE * 3.0)]
		if not _block_doors(g, fob, obstacles):
			return "Window default gate blockage not demonstrated"
	if not split_api.in_battle("split_fob_finish", {"id": id, "obstacles": obstacles}):
		return "Could not complete FOB on battle"
	var battle := await _read_report("finished")
	if battle.is_empty() or battle.error != "":
		return "Battle FOB completion: " + str(battle)
	for frame in 360:
		if fob.built:
			break
		await wait_frames(1)
	var after := _snapshot(g, fob)
	if (battle.before.id != id or not battle.before.axis.is_equal_approx(axis)
			or not battle.before.isolation or battle.before.rotation == FOUR_WAY_FOB
			or not battle.before.delivery.is_equal_approx(before.delivery)
			or (not obstacles.is_empty() and after.delivery.is_equal_approx(before.delivery))):
		return "Wrong battle creation state or blocked gate still used"
	var error := _geometry(fob, axis)
	if not error.is_empty():
		return error
	error = _check_roads(after, battle.after, not obstacles.is_empty())
	if not error.is_empty():
		return error
	print("PROBE FOB id=", id, " yaw=", rad_to_deg(fob.rotation.y), " heads=", after.heads.size(), " wall_groups=", after.wall_groups,
		" wall_strips=", after.wall_strips.size())
	if FOUR_WAY_FOB:
		return ""
	if not split_api.in_battle("split_fob_outpost", {"id": id}):
		return "Could not request native OUTPOST"
	var native := await _read_report("outpost")
	if native.is_empty() or native.error != "" or native.marked:
		return "Battle native OUTPOST: " + str(native)
	for frame in 360:
		await wait_frames(1)
		var post = g.net_game.obj(int(native.id))
		if not post is Fob:
			continue
		if (not post.outpost or post.has_meta("bp_tool") or post.facing != native.facing
				or not post.global_basis.z.is_equal_approx(native.axis)
				or post.get_meta("test_fob_event", []) != [8, false, true]):
			return "Native OUTPOST facing or event changed"
		print("PROBE native OUTPOST id=", native.id, " facing=", post.facing)
		return await _house_conversion(c)
	return "Native OUTPOST did not replay"

func _battle_house(payload: Dictionary) -> void:
	var game: Node = split_api.get_game()
	var house = game.net_game.obj(int(payload.id))
	if not house is Fob:
		_write_report("house", {"error": "Battle house conversion not found"})
		return
	_write_report("house", {"error": "", "converted": house.house_b != null,
		"marked": house.has_meta("bp_tool"), "axis": house.global_basis.z})

func _house_conversion(command: CommandLayer) -> String:
	var known := {}
	for fob in g.supply.fobs:
		known[g.net_game.id_of(fob)] = true
	command.build_mode = true
	command.tool = Tool.FOB
	var site := Vector3.INF
	for building in g.arena.buildings:
		if not FobHouse.eligible(building):
			continue
		var centre: Vector2 = FobHouse.main_wing(building).get_center()
		command._test_ground = Vector3(centre.x, 0, centre.y)
		var at := command._area_at()
		if FobHouse.site_of(g, at) == building and command._area_error(at).is_empty():
			site = at
			break
	if not site.is_finite():
		return "No legal native house conversion site"
	if command._bf_placement._sync():
		return "Window did not yield the house conversion to native input"
	command._test_ground = site
	# Force a nonzero native payload to exercise the battle-side house guard.
	command._pit_face = Vector3(1, 0, 1).normalized()
	command._net_commit()
	for frame in 360:
		await wait_frames(1)
		for house in g.supply.fobs:
			var id: int = g.net_game.id_of(house)
			if known.has(id) or house.team != command.team or house.global_position.distance_to(site) > 8.0:
				continue
			if (house.house_b == null or house.has_meta("bp_tool")
					or house.get_meta("test_fob_event", []) != [7, false, true]):
				return "House conversion used BP FOB extension"
			if not split_api.in_battle("split_fob_house", {"id": id}):
				return "Could not request battle house state"
			var battle := await _read_report("house")
			if (battle.is_empty() or battle.error != "" or not battle.converted or battle.marked
					or not house.global_basis.z.is_equal_approx(battle.axis)):
				return "Battle house conversion did not keep native facing: " + str(battle)
			print("PROBE native house FOB id=", id, " axis=", house.global_basis.z, " event=7")
			return ""
	return "Native house conversion did not replay"
