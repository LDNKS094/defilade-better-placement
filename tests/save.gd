const FOUR_WAY = "user://test-four-way"

func probe():
	var file := "user://bp-test.bin"
	if FileAccess.file_exists(file):
		var saved = FileAccess.open(file, FileAccess.READ).get_var()
		var default_free = g.command._bf_free_rotation
		var problem = await SaveGame.load_game(g, saved.id)
		if problem != "":
			return problem
		await wait_frames(700)
		if not is_instance_valid(g.command.get("_bf_placement")):
			return "Placement command missing after load"
		var mode = g.command._bf_free_rotation
		if mode != saved.free or g.get_meta("bp_free_rotation") != mode:
			return "Saved rotation mode changed"
		if g.command._bf_placement._api.get_setting("free_rotation") != default_free:
			return "Loading changed MCM"
		if g.command.has_method("_bf_oblique_pit") != mode or g.map.has_method("_bf_solid") != mode or g.cover.has_method("_bf_hits") != mode:
			return "World and command modes differ"
		if g.command.has_method("_bf_clear_models"): return "Model setting restored from save"
		print("PROBE MCM ", default_free, " saved ", saved.free, " active ", mode)
		if g.supply.facilities.size() != saved.count:
			return "Facility count changed after load"
		for building in g.supply.facilities:
			if building.kind != Facility.Kind.FACTORY or not building.global_position.is_equal_approx(saved.at):
				continue
			if not is_equal_approx(building.rotation.y, saved.yaw):
				return "Factory facing changed"
			if not building.vehicle_exit_point().is_equal_approx(saved.gate):
				return "Factory exit changed"
			var front = building.to_global(Vector3(0,0,19))
			if not Facility.on_lane(building,Rect2(front.x-1,front.z-1,2,2)):
				return "Factory lane missing after load"
			var hook = building.get("_bf_register")
			if building.get_parent() != g.supply or not hook is Callable or not hook.is_valid():
				return "Factory departure hook missing"
			var nav = factory_blocks(building)
			if nav != saved.blocks: return "Factory navigation changed: %s -> %s" % [saved.blocks, nav]
			if saved.has("pit"):
				for check in [check_world(saved), check_pit(saved)]:
					if check != "": return check
				if not FileAccess.file_exists(FOUR_WAY):
					var crossings: Array = saved.get("road_trenches", [])
					var road_check = check_road_trenches(crossings)
					if road_check != "": return road_check
					g.trench.dig_stroke_now(crossings[1].id)
					if not road_trench_has_planks(crossings[1].at):
						return "Restored planned road trench did not lay planks"
			else:
				var ids = building._bf_add_solid(saved.at, building.global_basis, Vector3.ONE, 0.6,
						{"walk": true, "dress": false, "slots": false, "body": false})
				if ids.size() != 1 or not g.arena.boxes[ids[0]].walk: return "New four-way box lost native navigation"
				g.arena.remove_box(ids[0])
			var cmd = g.command
			cmd.build_mode = true
			cmd.tool = CommandLayer.Tool.FACTORY
			var mask = cmd.build_mask
			mask.tick(0.05)
			for i in 200:
				if not mask.due(): break
				mask.idle_step(true)
			if mask.due() or mask.asked == 0 or not mask._asked.has(2):
				return "Factory range missing after load"
			if mask._angles.directions.size() != (64 if mode else 4):
				return "Wrong factory coverage after load"
			var cache = mask._ranges
			var index = g.arena.add_box(Vector3(310, 0, 180), Vector3(3, 2, 3), null,
					{"dress": false, "fixed": true, "slots": false, "body": false})
			cache.capture(cmd, cmd.tool)
			g.arena.remove_box(index)
			cache.capture(cmd, cmd.tool)
			if cache._box_rects[index] != Rect2():
				return "Missed obstacle removal after load"
			print("PROBE restored factory ", saved.at)
			return ""
		return "Factory missing after load"

	var c = g.command
	var bp = c.get("_bf_placement")
	var s = g.supply
	c.build_mode = true
	c.tool = CommandLayer.Tool.FACTORY
	c.build_mask.tick(0.05)
	var centre = c.build_mask._discs[0]
	var place = Vector3.INF
	for i in 625:
		var v = Vector3(centre.x + 3 * (i % 25 - 12), 0, centre.y + 3 * (i / 25 - 12))
		if c._area_error(v) == "":
			place = v
			break
	if not place.is_finite(): return "no location"
	bp._tool = c.tool
	bp._anchor = place
	bp._direction = Vector3.RIGHT
	# Register only a pad so physics cannot hide a wrong lane check.
	var pad = Facility.new()
	s.add_child(pad)
	pad.game = g
	pad.net = s
	pad.kind = Facility.Kind.BARRACKS
	pad.team = c.team
	pad.hp = 100
	pad.built = true
	s.facilities.append(pad)
	pad.global_position = place + Vector3.RIGHT * 19
	if c._area_error(place) != "DOOR BLOCKED":
		return "Rotated factory ignored occupied exit"
	pad.global_position = place + Vector3.BACK * 19
	var count = s.facilities.size()
	c._dragging = true
	bp._commit()
	s.facilities.erase(pad)
	pad.free()
	c.build_mode = false
	if s.facilities.size() != count or g.has_meta("bp_facility_turn"):
		return "Factory commit failed or leaked its direction"
	var fac = s.facilities.back()
	if not is_equal_approx(fac.rotation.y, PI / 2):
		return "Rotated factory setup failed"
	await wait_frames(12)
	if FileAccess.file_exists("user://test-factory-only"):
		fac.on_cell_built(Vector2i.ZERO)
		return await save_factory(file, fac, {})
	var yaw = PI / 4
	var axis = Basis(Vector3.UP, yaw).z
	var pit
	for i in 200:
		var pt = place + Vector3(12 * (i % 10 - 5), 0, -48 - 12 * (i / 10))
		if bp._pit.check_site(c, pt, yaw, bp._collision.solid_boxes) == "":
			pit = bp._pit.new().place(g, c.team, pt, yaw, bp._collision.solid_boxes)
			if not FileAccess.file_exists(FOUR_WAY): pit.finish_now()
			break
	if not pit: return "No pit"
	if not FileAccess.file_exists(FOUR_WAY) and pit._bf_cuts.is_empty(): return "No finished pit"

	# Exercise both native component types without depending on faction purchase limits.
	var groups = 0
	for post in [false, true]:
		var f = Fob.new()
		f.post = post
		bp._tool = CommandLayer.Tool.BUNKER_FORT if post else CommandLayer.Tool.FOB
		s.add_child(f)
		bp._on_added(f, s, axis)
		f.setup(g, s, c.team, place + Vector3(80 if post else -80, 0, -25))
		s.fobs.append(f)
		f.on_cell_built(Vector2i.ZERO)
		if post and not f.dug: return "Bunker setup failed"
		if f.hesco: groups = f.hesco._groups.size()
	if not groups: return "No FOB wall groups"

	fac.on_cell_built(Vector2i.ZERO)
	fac._door_t = 1
	g.spawn_rts_vehicle(c.team, fac.global_position, Vehicle.Kind.TANK, fac)
	var departing = ""
	for v in g.vehicles:
		if v.factory_departing() and v.has_method("_bf_align"):
			departing = str(v.name)
	if departing.is_empty(): return "No departing vehicle"
	var data = {"groups": groups, "pit": pit.global_position,
			"cuts": pit._bf_cuts.size(), "unit": departing}
	if not FileAccess.file_exists(FOUR_WAY):
		var crossings = plan_road_trenches(c)
		if crossings.size() != 2: return "Need two native road crossings"
		c.trench.dig_stroke_now(crossings[0].id)
		var road_check = check_road_trenches(crossings)
		if road_check != "": return road_check
		data["road_trenches"] = crossings
	return await save_factory(file, fac, data)

func save_factory(file, fac, data):
	var blocks = factory_blocks(fac)
	var free = g.command._bf_free_rotation
	if free and blocks <= 0: return "Missing factory navigation before save"
	if not free and (blocks != 0 or not fac._boxes.any(func(b): return b.walk)):
		return "Four-way factory lacks native navigation"
	var id = SaveStore.new_slot_id()
	var result = await SaveGame.save_now(g, id, "Better Placement")
	if not result.ok:
		return "Save failed"
	var out = FileAccess.open(file, FileAccess.WRITE)
	data.merge({"id": id, "count": g.supply.facilities.size(), "at": fac.global_position,
			"blocks": blocks, "free": free, "yaw": fac.rotation.y, "gate": fac.vehicle_exit_point()})
	out.store_var(data)
	out.close()
	print("PROBE saved factory ", fac.global_position)
	return ""

func factory_blocks(fac):
	var count = 0
	var blocks = g.trench.nav_blocks()
	for box in fac._boxes:
		if not box.has("_bf_rects"): continue
		if blocks.count(box._bf_part) != 1: return -1
		count += 1
	return count

func check_world(saved):
	for post in [false, true]:
		var found = false
		for f in g.supply.fobs:
			if f.post != post or not f.has_meta("bp_tool"): continue
			found = true
			if not is_equal_approx(f.rotation.y, PI / 4): return "Base facing changed"
			if post:
				if not f.dug or f.dug.get("_pieces") == null or f.dug._pieces.is_empty():
					return "Bunker geometry missing"
			elif not f.hesco or f.hesco.get("_groups") == null or f.hesco._groups.size() != saved.groups:
				return "FOB wall groups missing"
		if not found: return "Base missing, post=" + str(post)
	for unit in g.vehicles:
		if unit.name != saved.unit: continue
		if not unit.factory_departing() or not unit.has_method("_bf_align"):
			return "Departure lost"
		var start = unit.global_position
		for i in 6: unit._step_factory_departure(0.1)
		var delta = unit.global_position - start
		if delta.x <= 0.01 or absf(delta.z) > 0.01: return "Departure direction changed"
		return ""
	return "Departing vehicle missing"

func check_pit(saved):
	for pit in g.pits:
		if not pit.global_position.is_equal_approx(saved.pit): continue
		if not is_equal_approx(pit.rotation.y, PI / 4): return "Pit facing changed"
		if FileAccess.file_exists(FOUR_WAY):
			if pit.built or not g.map.has_method("_bf_solid"):
				return "Unfinished pit or geometry missing after load"
			pit.finish_now()
			if not pit.built or pit._boxes.is_empty() or pit.carve_pieces().is_empty():
				return "Restored oblique pit did not finish"
			return ""
		var cuts = pit.carve_pieces().duplicate()
		if cuts.size() != saved.cuts: return "Pit opening changed"
		for cut in cuts:
			if not g.trench.carves.has(cut): return "Pit carve missing"
		pit.demolish()
		for cut in cuts:
			if g.trench.carves.has(cut): return "Pit carve leaked"
		var bp = g.command._bf_placement
		var next = bp._pit.new().place(g, g.command.team, saved.pit, PI / 4, bp._collision.solid_boxes)
		next.finish_now()
		if next.carve_pieces().size() != saved.cuts: return "Pit rebuild failed"
		return ""
	return "Pit missing"

func plan_road_trenches(c):
	var tr = c.trench
	var ground = OutpostLink.Ground.new(g)
	var crossings = []
	var previous := Rect2()
	for road in g.arena.plan.roads:
		var a: Vector2 = road.a
		var b: Vector2 = road.b
		if a.is_equal_approx(b): continue
		var at := (a + b) * 0.5
		var across := (b - a).normalized().orthogonal() * maxf(8.0, road.width * 0.5 + 4.0)
		var line := PackedVector2Array([at - across, at + across])
		var bounds := Rect2(line[0], line[1] - line[0]).abs().grow(2.0)
		if bounds.intersects(previous): continue
		var spans := OutpostLink.roads_under(ground, line)
		var mid := across.length()
		if spans.size() != 1 or spans[0].x <= 0.0 or spans[0].y >= mid * 2.0:
			continue
		if spans[0].x >= mid or spans[0].y <= mid:
			continue
		var id = tr.plan_stroke(line, FrontWorks.Kind.FIRE, Vector2.DOWN, c.team, {"hand": 1})
		if id == 0: return []
		crossings.append({"id": id, "at": at})
		if crossings.size() == 2: break
		previous = bounds
	return crossings

func check_road_trenches(crossings):
	if crossings.size() != 2: return "Missing saved road trenches"
	var tr = g.trench
	var dug = tr.strokes.get(crossings[0].id)
	var planned = tr.strokes.get(crossings[1].id)
	if dug == null or dug.dug_count() == 0 or not road_trench_has_planks(crossings[0].at):
		return "Dug road trench missing native planks"
	if planned == null or planned.dug_count() != 0 or RoadPlanks.of(g).over(crossings[1].at):
		return "Planned road trench missing or already dug or planked"
	return ""

func road_trench_has_planks(at: Vector2):
	var planks = RoadPlanks.of(g)
	return planks != null and g.arena.runs.planks == planks and planks.over(at)
