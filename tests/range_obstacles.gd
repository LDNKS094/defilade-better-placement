func split_setup(api) -> bool:
	return api.where() == "battle"

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	var c = g.command
	var facility := await _facility_obstacles_case(c)
	var outpost := await _outpost_ring_case(c)
	var fob := await _fob_shut_square_case(c)
	return "\n".join([facility, outpost, fob].filter(func(error): return not error.is_empty()))

func _cell_index(b: BuildMask, p: Vector3) -> int:
	var cell := Vector2i(((Vector2(p.x, p.z) - b._origin) / BuildMask.CELL_M).floor())
	return cell.y * b._n + cell.x

func _outpost_settle(c, at: Vector3) -> String:
	var b: BuildMask = c.build_mask
	var target := Vector2(at.x, at.z)
	for frame in 480:
		await RenderingServer.frame_post_draw
		if b._tool == c.tool and b._pass.is_visible_in_tree() and b._published.distance_to(target) < 4.0 and not b._walking:
			await get_tree().process_frame
			return ""
		await get_tree().process_frame
	return "Outpost did not upload a settled range"

func _facility_obstacles_case(c) -> String:
	# Select the dry fast path in the desert fixture without changing either
	# the facility rules being checked or any saved settings.
	var rock_on := SupplyNet.rock_rule_on
	var trench_on := SupplyNet.trench_rule_on
	SupplyNet.rock_rule_on = false
	SupplyNet.trench_rule_on = false
	var error := await _facility_dry_controls(c)
	SupplyNet.rock_rule_on = rock_on
	SupplyNet.trench_rule_on = trench_on
	return error

func _facility_dry_controls(c) -> String:
	var b: BuildMask = c.build_mask
	if Facility.shed_water_on and g.arena.water != null and g.arena.water.has_water():
		return "Expected dry facility fast path"
	var at := Vector3(-315.4, 0, 490.6)
	g.look_at_ground(at)
	c.tool = CommandLayer.Tool.BARRACKS
	c._test_ground = at
	c.build_mode = true
	var error := await _facility_value(c, at, "", -1, "dry")
	if error != "":
		return error
	var p := Vector2(at.x, at.z)
	var key := b._key
	CapturePoints.SHUT_GROUND.fountain(p)
	error = await _facility_value(c, at, "SOMETHING IN THE WAY", key, "shut")
	key = b._key
	CapturePoints.SHUT_GROUND.fountain_gone()
	if error != "":
		return error
	error = await _facility_value(c, at, "", key, "shut_removed")
	if error != "":
		return error
	key = b._key
	var id: int = g.arena.add_box(at, Vector3(2, 2, 2), null, {})
	if id < 0:
		return "Could not add the controlled stone box"
	var box: Dictionary = g.arena.boxes[id]
	var body = box.get("body")
	box.fixed = true
	box.lift = true
	box.body = null
	error = await _facility_value(c, at, "ON OLD RUINS", key, "stone")
	key = b._key
	box.body = body
	g.arena.remove_box(id)
	if error != "":
		return error
	error = await _facility_value(c, at, "", key, "stone_removed")
	if error != "":
		return error
	key = b._key
	var stroke: int = g.trench.plan_stroke(PackedVector2Array([p - Vector2.RIGHT * 5.0, p + Vector2.RIGHT * 5.0]), 0, Vector2.DOWN, c.team)
	if stroke == 0 or not g.trench.strokes.has(stroke):
		return "Could not stake the controlled facility trench"
	error = await _facility_value(c, at, "ON A TRENCH", key, "staked")
	key = b._key
	g.trench.unplan_stroke(stroke)
	if error != "":
		return error
	return await _facility_value(c, at, "", key, "stake_removed")

func _facility_value(c, at: Vector3, why: String, prior_key: int, label: String) -> String:
	var native := Facility.placement_error(g, at, c.team, Facility.Kind.BARRACKS)
	if native != why:
		return "Facility %s native expected %s, got %s" % [label, why, native]
	var b: BuildMask = c.build_mask
	var k := _cell_index(b, at)
	var start := Time.get_ticks_usec()
	for frame in 480:
		await RenderingServer.frame_post_draw
		if b._tool == CommandLayer.Tool.BARRACKS and b._key != prior_key and b._cand[k] != 0 and not b._walking and b._pass.is_visible_in_tree() and b._asked[k] != 0:
			var expected := 255 if why.is_empty() else 0
			print("PROBE range facility ", label, " native=", native, " pixel=", b._px[k], " us=",Time.get_ticks_usec() - start)
			if b._px[k] != expected:
				return "Facility %s range differs from native" % label
			return ""
		await get_tree().process_frame
	return "No active facility upload for %s: tool=%s cand=%s answer=%s" % [label,b._tool,b._cand[k],b._asked[k]]

func _outpost_ring_case(c) -> String:
	const OUTPOST := CommandLayer.Tool.OUTPOST
	var net: SupplyNet = g.supply
	var at := Vector3.INF
	for y in range(-32, 33, 4):
		for x in range(-32, 33, 4):
			var candidate := Vector3(-499.4 + x, 0, -143.4 + y)
			if Outpost.ruin_at(g, candidate, c.team) != null or not net.outpost_error(candidate, c.team).is_empty():
				continue
			var points: PackedVector2Array = net._ring_points(candidate, OutpostPlan.PIT_MAX - 0.6)
			var centre := points[2] # Native ordering is centre, mid-ring, outer ring.
			DesertStream.lay_brook(PackedVector2Array([centre, centre + Vector2.RIGHT * 2.0]), PackedVector2Array([Vector2(0.8, 0.5), Vector2(0.8, 0.5)]), true)
			var hit: bool = g.trench.blocked_at(Vector3(centre.x, 0, centre.y), 0.6)
			if hit and not OasisPool.by(candidate, 0.6 + TrenchNet.DRY) and net.outpost_error(candidate, c.team) == "NO ROOM HERE":
				at = candidate
				break
			DesertStream.brooks.pop_back()
		if at.is_finite():
			break
	if not at.is_finite():
		return "No isolated wet-ring outpost control without a ruin"
	g.look_at_ground(at)
	c.tool = OUTPOST
	c._op_base = null
	c._test_ground = at
	c.build_mode = true
	var error := await _outpost_settle(c, at)
	if error != "":
		DesertStream.brooks.pop_back()
		return error
	var b: BuildMask = c.build_mask
	var route: int = b._sampling._open_ground(b, Vector2(at.x, at.z))
	var why: String = c.op_place().why(at)
	DesertStream.brooks.pop_back()
	if not b._sampling._outpost_auto or b._ranges.selected != 0:
		return "Outpost used the linked rather than automatic range path"
	var k := _cell_index(b, at)
	if route != b._sampling.GroundResult.WATER_RING or why in ["", "NOT ENOUGH SUPPLY"] or b._px[k] != 0:
		return "Controlled outpost ring differed: route=%s why=%s pixel=%s" % [route, why, b._px[k]]
	print("PROBE range automatic outpost ring rejects with a dry centre")
	return ""

func _fob_shut_square_case(c) -> String:
	var at := Vector3(-363.4, 0, 182.6)
	var b: BuildMask = c.build_mask
	var net: SupplyNet = g.supply
	c.tool = CommandLayer.Tool.FOB
	c._test_ground = at
	g.look_at_ground(at)
	c.build_mode = true
	var error := await _fob_shut_value(c, at, "", -1)
	if error != "":
		return error
	var key: int = b._round_key
	CapturePoints.SHUT_GROUND.fountain(Vector2(at.x + 12.0, at.z))
	if not CapturePoints.SHUT_GROUND.error(net.base_ground(at, c.team)).is_empty():
		CapturePoints.SHUT_GROUND.fountain_gone()
		return "FOB square control also intersects base_ground"
	error = await _fob_shut_value(c, at, "SOMETHING IN THE WAY", key)
	key = b._round_key
	CapturePoints.SHUT_GROUND.fountain_gone()
	if error != "":
		return error
	return await _fob_shut_value(c, at, "", key)

func _fob_shut_value(c, at: Vector3, why: String, prior_key: int) -> String:
	var native: String = g.supply.placement_error(at, c.team)
	if native != why:
		return "FOB square control expected %s, got %s" % [why, native]
	var b: BuildMask = c.build_mask
	var k := _cell_index(b, at)
	var point := Vector2(at.x, at.z)
	for frame in 600:
		await RenderingServer.frame_post_draw
		if b._tool == c.tool and b._round_key != prior_key and b._published.distance_to(point) < 4.0 and not b._walking and b._pass.is_visible_in_tree() and (b._detail == null or not b._detail.waiting):
			var expected := 255 if why.is_empty() else 0
			print("PROBE range FOB shut square native=", native, " pixel=", b._px[k], " frames=", frame + 1)
			return "" if b._px[k] == expected else "FOB square range differs from native"
		await get_tree().process_frame
	return "FOB square did not upload a settled range"
