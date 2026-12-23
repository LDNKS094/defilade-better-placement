# Appended to defilade-ea-test's fixture. Runs in a disposable match.
const Tool = CommandLayer.Tool
var bp
var failures := []

func check(ok, label):
	if not ok:
		failures.append(label)
		print("PROBE FAIL ", label)

func contracts():
	var methods = {
		CommandLayer: {"_area_error":3, "_commit_area":0, "_ghost_area":3, "ground_error":3, "_can_place":1},
		BuildMask: {"idle_step":1, "tick":1, "_regions":0},
		SupplyNet: {"_road_between":3, "_way_back":3, "build_facility":3},
		Facility: {"setup":5, "register_departure":1, "vehicle_exit_point":0},
		Vehicle: {"_step_factory_departure":1}, TrenchBrush: {"check_line":7},
		TankPit: {"_site_plan":4}, TrenchNet: {"nav_blocks":0, "walkable_rects":0}
	}
	for script in methods:
		var signature = {}
		for m in script.get_script_method_list():
			signature[m.name] = m.args.size()
			if script == BuildMask and m.name == "idle_step":
				check(m.args.size() == 1 and m.args[0].type == TYPE_BOOL and m.default_args == [false], "BuildMask.idle_step(paused=false)")
		for key in methods[script]:
			check(signature.get(key,-1) == methods[script][key], "%s.%s args=%s" % [script.get_global_name(),key,signature.get(key,"missing")])
	for key in ["_pit_face","_pit_press","_dragging","_ghost","_erasing","build_mask"]:
		check(key in g.command, "CommandLayer." + key)
	for k in ["FACTORY","BARRACKS","HELIPAD","RESEARCH","MEDIC_TENT","SILO","DOCKS"]:
		check(bp._tools.facility_kind(Tool[k]) == Facility.Kind[k], "facility mapping " + k)

func combinations():
	var api = bp._api
	var keys = ["free_rotation","building_ghost","placement_range","range_fade"]
	for bits in range(1 << keys.size()):
		for i in keys.size():
			api.set_setting(keys[i], bool(bits & (1 << i)))
		var c = CommandLayer.new()
		bp._attach_command(c)
		check(c.get("_bf_placement") == bp, "command %d" % bits)
		for pair in [["_bf_oblique_pit",1],["_bf_clear_models",2],["_bf_grid_clear",6]]:
			check(c.has_method(pair[0]) == bool(bits & pair[1]), "%d %s" % [bits,pair[0]])
		check(c._bf_free_rotation == bool(bits & 1), "rotation flag %d" % bits)
		check(("_bf_sampling" in c) == bool(bits & 4), "range %d" % bits)
		if bits & 4:
			check(c._bf_range_fade == bool(bits & 8), "range fade %d" % bits)
		c.free()
	print("PROBE checked 16 command configurations")

func paused_range(c):
	c.build_mode = false
	var b = c.build_mask
	if b._scheduler.tool < 0: b._scheduler.tool = Tool.FOB
	get_tree().paused = true
	b.tick(0.016)
	check(not b._scheduler.started and b._scheduler.tool == -1, "paused takeover")
	c.build_mode = true
	for tool in [Tool.FACTORY, Tool.MINE]:
		b._ranges.answers.erase(Vector2i(tool, c.team))
		var before = b.asked
		c.tool = tool
		b.tick(0.016)
		print("PROBE paused tool=", tool, " samples=", b.asked - before)
		check(b._active and b._tool == tool and b.asked > before, "paused samples " + str(tool))
		check(c._bf_sampling == null, "sampling context leaked")
		check(not g.has_meta("bp_facility_turn") and not g.has_meta("bp_mask_buildings"), "facility scope leaked")
	get_tree().paused = false
	c.build_mode = false

func finish_mask(b):
	for i in 200:
		if not b.due(): return
		b.idle_step(true)
	check(not b.due(), "mask did not finish")

func check_full_scan(b):
	var pixels = b._px.duplicate()
	b._new_round(false)
	finish_mask(b)
	check(b._px == pixels, "local update differs from full scan")

func range_cache(c):
	c.build_mode = true
	var b = c.build_mask
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	var prior = b.asked
	b._new_round(false)
	c.team ^= 1
	b.idle_step(true)
	c.team ^= 1
	check(b.asked == prior, "stale factory sample after team switch")
	finish_mask(b)
	var initial = b._px.duplicate()
	check(b._asked.has(2), "no valid factory positions")
	check(b._mat.get_shader_parameter("mask") == b._tex, "native texture")
	c.tool = Tool.BARRACKS
	b.tick(0.016)
	finish_mask(b)
	check(not b._ranges.answers.has(Vector2i(Tool.MINE, c.team)), "quick tool retained")
	var start = b.asked
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	check(b.asked == start and b._px == initial, "factory reuse")
	bp._tool = c.tool
	bp._anchor = Vector3.ZERO
	bp._direction = Vector3.RIGHT
	c._dragging = true
	b.tick(0.016)
	check(not b._active and not b.due() and b._fade == 0, "hide rotated range")
	bp._end_drag()
	c._dragging = false
	b.tick(0.016)
	finish_mask(b)
	check(b._active and b.asked == start, "cancel rotation reuse")
	var fac = Facility.new()
	g.supply.add_child(fac)
	fac.game = g
	fac.net = g.supply
	fac.kind = Facility.Kind.BARRACKS
	fac.built = true
	fac.hp = 100
	fac.team = c.team
	var disc = b._discs[0]
	fac.global_position = Vector3(disc.x + 30, 0, disc.y)
	g.supply.facilities.append(fac)
	b.tick(0.31)
	finish_mask(b)
	check(b.asked > start and b.asked - start < b._asked.size() - b._asked.count(0) and b._px != initial, "local build")
	check_full_scan(b)
	c.tool = Tool.BARRACKS
	b.tick(0.016)
	fac.set_meta("bp_tool", Tool.BARRACKS)
	fac.rotation.y = PI / 4
	fac.global_position.x -= 60.0
	c.tool = Tool.FACTORY
	b.tick(0.016)
	finish_mask(b)
	check_full_scan(b)
	g.supply.facilities.erase(fac)
	fac.free()
	b.tick(0.31)
	finish_mask(b)
	check(b._px == initial, "invalidate on removal")
	c._bf_range_fade = false
	c.tool = Tool.MINE
	b.tick(0.016)
	finish_mask(b)
	check(b._mat.get_shader_parameter("bp_feather") == 0.0, "hard edge")
	var shader: String = b._mat.shader.code
	var clip := shader.find("m = min(m,")
	check(clip >= 0 and clip < shader.find("fwidth(m)"), "cursor edge bypassed native outline")
	var origin = b._cursor
	var pixels = b._px.duplicate()
	start = b.asked
	b._cursor = origin + Vector2(16, 0)
	b._follow(b._disc())
	finish_mask(b)
	check(b._mat.get_shader_parameter("bp_circle") == b._disc(), "hard edge did not follow cursor")
	c._bf_range_fade = true
	var moved = b.asked
	b._cursor = origin
	b._follow(b._disc())
	finish_mask(b)
	check(moved > start and moved - start < 1000 and b.asked == moved and b._px == pixels, "cursor cache")
	bp._tool = -1
	c.build_mode = false
	b.tick(0.016)

func resume_fob(c):
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.FOB
	b.tick(0.31)
	var disc = b._sample_disc(Vector3(320, 0, BuildMask.PTR_R))
	b._new_round(false)
	b._move_region(disc)
	var anchor = Vector2i((Vector2(disc.x, disc.y) - b._origin) / BuildMask.CELL_M).snapped(Vector2i(4, 4))
	var k = anchor.y * b._n + anchor.x
	b._asked[k] = 2
	b._asked[k + 1] = 1
	b._asked[k + 4] = 1
	c.tool = Tool.MINE
	b.tick(0.016)
	c.tool = Tool.FOB
	b.tick(0.016)
	var before = b.asked
	b._move_region(disc)
	check(b._px[k - 1] == 255 and b._asked[k - 1] == 0, "missing temporary coarse fill")
	check(b._px[k + 1] == 0 and b._asked[k + 1] == 1, "coarse fill overwrote denial")
	check(b._px[k + 3] == 0 and b._asked[k + 3] == 0, "ignored coarse denial")
	check(b._px[k + 8] == 255 and b._asked[k + 8] == 0, "unknown fill polluted answers")
	check(b.asked == before, "restore ran placement checks")
	check(RenderingServer.frame_pre_draw.is_connected(b._publish_move), "missing move upload")
	b._publish_move()
	check(not b._dirty and b._img.get_data() == b._px, "move without idle budget")
	check(b._mat.get_shader_parameter("bp_feather") == 30.0, "FOB fade")
	b._new_round(false)
	b._move_region(disc)
	finish_mask(b)
	var expected = b._px.duplicate()
	check(expected.count(255) > 0, "empty FOB reference")
	b._move_region(Vector3(344, 0, disc.z))
	finish_mask(b)
	b._move_region(disc)
	before = b.asked
	finish_mask(b)
	check(b.asked == before and b._px == expected, "FOB revisit")
	# A supply road changes only nearby answers, including after removal.
	var roads = g.arena.plan.roads
	for add in [true, false]:
		if add:
			roads.append(TownPlan.Road.new(Vector2(320, 0), Vector2(350, 0), 5.0, false, -1))
		else:
			roads.pop_back()
		b._key = b._key_now()
		b._new_round(false)
		check(b._asked[k] == 0 and b._asked[k - 40] != 0, "road invalidation")
		b._move_region(disc)
		finish_mask(b)
	check(b._px == expected, "removed road retained in FOB preview")
	c.build_mode = false
	b.tick(0.016)

func obstacle_removal(c):
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.TANKPIT
	b.tick(0.31)
	# Fixed region avoids relying on the offscreen test window's pointer.
	var centre = Vector2(320, 0)
	b._cursor = centre
	b._new_round(false)
	check(b._px == b._cand and b._asked.count(0) == b._asked.size(), "cold cursor fill")
	finish_mask(b)
	var sample = b._discs[0]
	var before = b.asked
	b._cursor += Vector2(0.375, -0.125)
	b._follow(b._disc())
	check(b._mat.get_shader_parameter("bp_circle") == b._disc(), "subcell cursor snapped")
	check(b._discs[0] == sample and not b._walking and b.asked == before, "small motion rescanned")
	var cell = b._asked.find(2)
	if cell < 0:
		check(false, "no open pit cell")
		return
	var pos = b._origin + (Vector2(cell % b._n, cell / b._n) + Vector2.ONE * 0.5) * BuildMask.CELL_M
	var id = g.arena.add_box(Vector3(pos.x, 0, pos.y), Vector3(3, 2, 3), null,
			{"dress": false, "fixed": true, "slots": false, "sight": false, "body": false})
	for expected in [1, 2]:
		if expected == 2:
			g.arena.remove_box(id)
		b.tick(0.31)
		b._cursor = centre
		b._follow(b._disc())
		finish_mask(b)
		check(b._asked[cell] == expected, "pit cache after obstacle change")
	c.build_mode = false
	b.tick(0.016)

func previews(c):
	c.build_mode = true
	var b = c.build_mask
	check(b.has_method("_bf_locate"), "mask layer")
	check(g.supply.has_method("_bf_near_gate"), "road layer")
	check(g.map.has_method("_bf_solid"), "navigation layer")
	if not c.has_method("_bf_clear_models"): return
	check(not c._bf_models.is_empty(), "model warmup")
	for tool in [Tool.FOB,Tool.FACTORY,Tool.TANKPIT,Tool.CWALL,Tool.MINE,Tool.WIRE,Tool.OUTPOST]:
		c.tool = tool
		b.tick(0.016)
		c._refresh_ghost()
		check(b._active and b._tool == tool, "mask " + str(tool))
		if b._active and tool not in [Tool.FOB,Tool.FACTORY]:
			check(b._mat.get_shader_parameter("bp_circle").z == 54.0 and b._discs[0].z == 62.0, "cursor radius " + str(tool))
			check(b._mat.get_shader_parameter("bp_feather") == 20.0, "cursor fade")
		elif tool == Tool.FACTORY:
			check(b._mat.get_shader_parameter("bp_circle") == Vector3.ZERO, "cursor clipping leaked")
		if tool in [Tool.CWALL, Tool.MINE]:
			for i in 16:
				var cell = c.trench.cell_of(Vector3(i*3,0,0))
				check(c._bf_grid_clear(cell) == c._can_place(cell), "grid " + str(tool) + str(cell))
	c.build_mode = false
	print("PROBE previews models=",c._bf_models.size())

func facility_checks():
	var c = g.command
	var pos = Vector3.ZERO
	c.build_mode = true
	for tool in [Tool.FACTORY, Tool.BARRACKS, Tool.MEDIC_TENT]:
		c.tool = tool
		bp._tool = tool
		bp._anchor = pos
		bp._direction = Basis(Vector3.UP,PI/4).z
		check(bp._checks.begin(c), "facility scope %d" % tool)
		var kind = CommandLayer.TOOL_FACILITY[tool]
		var h = Facility.PAD[kind]*0.5
		var block = {"fallen":false,"rect":Rect2(h*1.3,0,0.25,0.25)}
		g.set_meta("bp_mask_buildings",[block])
		check(Facility.shed_ground_error(g,pos,kind) == "ON A BUILDING", "rotated tip %d" % tool)
		block.rect = Rect2(h-0.3,h-0.3,0.25,0.25)
		check(Facility.shed_ground_error(g,pos,kind) != "ON A BUILDING", "old corner %d" % tool)
		g.remove_meta("bp_mask_buildings")
		g.remove_meta("bp_facility_turn")
	bp._end_drag()
	bp._tool = -1
	c.build_mode = false

func factory():
	var f = Facility.new()
	g.supply.add_child(f)
	f.game = g
	f.net = g.supply
	f.kind = Facility.Kind.FACTORY
	f.team = g.command.team
	f.hp = 100
	f.built = true
	f._door_t = 1
	f.global_position = Vector3(10,0,15)
	bp._tool = Tool.FACTORY
	bp._on_added(f,g.supply,Vector3.RIGHT)
	if not f.has_method("_bf_begin_setup"):
		check(false, "factory setup")
		f.free()
		return
	for angle in [0,90,45]:
		f._bf_direction = Basis(Vector3.UP, deg_to_rad(angle)).z
		f._bf_begin_setup()
		var exit_at = f.vehicle_exit_point()
		var local = f.to_local(exit_at)
		check(is_equal_approx(local.z,Facility.FAC_D*0.5+7.5), "exit %d" % angle)
		if angle == 90:
			var front = Rect2(f.global_position.x+18,f.global_position.z-1,2,2)
			var old = Rect2(f.global_position.x-1,f.global_position.z+18,2,2)
			check(Facility.on_lane(f,front) and not Facility.on_lane(f,old), "rotated factory lane")
		var unit = Vehicle.new()
		g.add_child(unit)
		unit.game = g
		unit.map = g.map
		unit.global_position = f.global_position
		unit.begin_factory_departure(f,exit_at)
		f.register_departure(unit)
		for i in 6: unit._step_factory_departure(0.1)
		var moved = f.to_local(unit.global_position)
		check(moved.is_finite() and absf(moved.x)<0.001 and moved.z>0, "departure %d" % angle)
		unit.free()
	f.free()
	bp._tool = -1

func collision():
	var centre = Vector3(7,0,13)
	var dims = Vector3(4,2,10)
	var turn = Basis(Vector3.UP, PI/4)
	var boxes = bp._collision.solid_boxes(centre, Basis(Vector3.UP,PI/2), dims)
	check(boxes.size()==1 and boxes[0].size.is_equal_approx(Vector3(10,2,4)), "quarter-turn footprint")
	boxes = bp._collision.solid_boxes(centre,turn,dims)
	for offset in [Vector3.ZERO,Vector3(1,0,4),Vector3(-1,0,-4)]:
		var point = centre + turn * offset
		check(boxes.any(func(box): return box.has_point(point)), "diagonal coverage")
	var outside = centre + turn.x * 4.0
	check(not boxes.any(func(box): return box.has_point(outside)), "diagonal clearance")

func base_exits():
	var supply = g.supply
	for post in [false, true]:
		var f = Fob.new()
		f.post = post
		bp._tool = Tool.BUNKER_FORT if post else Tool.FOB
		supply.add_child(f)
		bp._on_added(f, supply, Basis(Vector3.UP, PI/4).z)
		f.setup(g, supply, g.command.team, Vector3(80 if post else -80, 0, -25))
		supply.fobs.append(f)
		f.on_cell_built(Vector2i.ZERO)
		if not post:
			compare_facility_samples(g.command)
			outpost_range(g.command, f)
		var head = OutpostLink.heads(f)[0]
		if post:
			var tip = f.dug._pieces[4][0][-1]
			check(head[0].distance_to(tip - head[1]*0.4) < 0.001, "bunker exit")
		else:
			var gate = f.to_global(f.hesco.plan.gates[0])
			check(head[0].distance_to(Vector2(gate.x,gate.z) + head[1]*1.55) < 0.001, "FOB exit")
		var h = f.traffic_rect().size.x * 0.5
		# Outpost link brackets are separate from the dashed spacing square.
		var vertices := PackedVector3Array([Vector3.ZERO])
		g.command.op_place()._mark_base(vertices, PackedVector3Array(), PackedColorArray(), f, Color.WHITE)
		var radius = h + 0.8
		var tip = f.to_global(Vector3(-radius, 0, -radius))
		check(vertices[0] == Vector3.ZERO and Array(vertices.slice(1)).any(func(v): return v.distance_to(tip) < 0.5), "link brackets")
		var centre = f.traffic_rect().get_center()
		check(f._bf_spacing(Rect2(centre + Vector2(h*1.2,0), Vector2.ONE*0.1), 0), "rotated tip")
		check(not f._bf_spacing(Rect2(centre + Vector2.ONE*h*0.9, Vector2.ONE*0.1), 0), "old corner")
	bp._tool = -1

func compare_facility_samples(c):
	var b = c.build_mask
	for t in [Tool.BARRACKS, Tool.MEDIC_TENT]:
		c.build_mode = true
		c.tool = t
		b.tick(0.31)
		b._new_round(false)
		finish_mask(b)
		var expected = b._px.duplicate()
		c.build_mode = false
		c.tool = Tool.MINE
		b._new_round(false)
		var before = b.asked
		b.idle_step(true)
		check(b.asked == before, "stale facility sample after input switch")
		for i in 200:
			if not b._walking: break
			b._sample_step(true)
		check(not b._walking and b._px == expected, "facility samples depend on player tool")
	c.build_mode = false
	b.tick(0.016)

func outpost_range(c, f):
	var b = c.build_mask
	c.build_mode = true
	c.tool = Tool.OUTPOST
	b.tick(0.31)
	var near = f.global_position + Vector3(0, 0, -60)
	check(b._ranges.reachable(near), "missing outpost parent")
	c._op_base = f
	b.tick(0.016)
	check(b._ranges.selected == f.get_instance_id(), "manual parent selection")
	c._op_base = null
	b.tick(0.016)
	check(b._ranges.selected == 0, "automatic parent selection")
	for dz in range(-40, 41, 4):
		var at = near + Vector3(0, 0, dz)
		var expected = c._area_error(c.op_place().snap(at)) in ["", "NOT ENOUGH SUPPLY"]
		check(b._sampling.query(b, at) == expected, "outpost prefilter")
	c.build_mode = false
	b.tick(0.016)

func probe():
	bp = g.command.get("_bf_placement")
	if not is_instance_valid(bp): return "Missing Better Placement command layer"
	contracts()
	if failures.is_empty():
		combinations()
		paused_range(g.command)
		range_cache(g.command)
		previews(g.command)
		collision()
		facility_checks()
		factory()
		base_exits()
		resume_fob(g.command)
		obstacle_removal(g.command)
	return ", ".join(failures)
