# Check cold line previews and the shared index against native desert terrain.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	get_tree().paused = true
	c.build_mode = true
	var rocks
	for tool in [Tool.WIRE, Tool.TRENCH, Tool.TANKTRAP, Tool.HESCO]:
		c.tool = tool
		b.tick(0.31)
		b._cursor = Vector2(320, 4)
		b._asked.fill(0)
		var start := Time.get_ticks_usec()
		b._move_region(b._sample_disc(b._disc()))
		b._publish_move()
		var elapsed := Time.get_ticks_usec() - start
		var index = b._sampling._batch._line_rocks
		if b._tool != tool or b._detail == null or b._detail._recent.is_empty():
			return "Missing highland boundary " + Tool.find_key(tool)
		if index == null or index._tiles.is_empty() or (rocks != null and rocks != index):
			return "Missing shared rock index"
		rocks = index
		print("PROBE highland ", Tool.find_key(tool), " us ", elapsed)
	# Include a radius beyond the common candidate envelope.
	for radius in [0.6, 0.95, 1.5, 2.5]:
		for y in range(-700, 700, 5):
			for x in range(-700, 700, 5):
				var expected := Terraces.rock_near(Vector3(x, 0, y), radius)
				if rocks.near(Vector2(x, y), radius + Terraces.FOOT) != expected:
					return "Rock mismatch at %s radius %s" % [Vector2(x, y), radius]
	var factory_error := factory_rock_probe(c, b)
	get_tree().paused = false
	return factory_error

func factory_rock_reason(checks, at: Vector3, axis: Vector3, parts: Array) -> String:
	checks.turn = checks.geometry.rotation_xz(axis)
	return checks.rock(at, Facility.shed_ground(at, Facility.Kind.FACTORY), parts)

func factory_rock_probe(c: CommandLayer, mask: BuildMask) -> String:
	c.tool = Tool.FACTORY
	mask.tick(0.31)
	var coverage = mask._angles
	var checks = c._bf_placement._checks
	var sites := [Vector3(320, 0, 4), Vector3(355, 0, 24)]
	var exit_case := false
	for top in Terraces.cur.terraces:
		if exit_case:
			break
		var bounds: Rect2 = top.bounds
		for x in range(int(bounds.position.x), int(bounds.end.x), 5):
			if exit_case:
				break
			for z in range(int(bounds.position.y), int(bounds.end.y), 5):
				var pt := Vector2(x, z)
				if Terraces.cur.terrace_at(pt) != top:
					continue
				var at := Vector3(x, 0, z)
				var parts := Facility.top_parts(at, Facility.Kind.FACTORY)
				var axis := Vector3(1, 0, 1).normalized()
				if not factory_rock_reason(checks, at, axis, parts.slice(0, -1)).is_empty():
					continue
				var reason := factory_rock_reason(checks, at, axis, parts)
				if not reason.is_empty():
					sites.append(at)
					print("PROBE rotated factory body clear, exit refused at ", at, " reason=", reason)
					exit_case = true
					break
	if not exit_case:
		return "No oblique factory with legal body and rejected exit"
	var range_yes := false
	var range_no := false
	for at: Vector3 in sites:
		var parts := Facility.top_parts(at, Facility.Kind.FACTORY)
		for axis: Vector3 in [Vector3.BACK, Vector3.RIGHT, Vector3.FORWARD, Vector3.LEFT]:
			var frame: Transform2D = checks.geometry.around(at, checks.geometry.rotation_xz(axis))
			var turned := []
			for part: Array in parts:
				turned.append([frame * part[0], part[1]])
			var ground := Facility.shed_ground(at, Facility.Kind.FACTORY)
			if factory_rock_reason(checks, at, axis, parts) != SupplyNet.rock_error(at, frame * ground, turned):
				return "Cardinal rock check disagrees with native parts"
	for base: Fob in g.supply.fobs:
		if base.team == c.team:
			for offset: Vector3 in [Vector3(42, 0, 0), Vector3(-50, 0, 0), Vector3(0, 0, 70), Vector3(0, 0, -85)]:
				sites.append(base.global_position + offset)
	for at: Vector3 in sites:
		var expected := false
		for face: Vector2 in coverage.directions:
			if not checks.begin_sample(g, Tool.FACTORY, Vector3(face.x, 0, face.y)):
				if g.has_meta("bp_facility_turn"):
					return "Unexpected nested factory preview"
			var why := Facility.placement_error(g, at, c.team, Facility.Kind.FACTORY)
			g.remove_meta("bp_facility_turn")
			if why.is_empty():
				expected = true
				break
		g.set_meta("bp_facility_turn", coverage)
		var actual: bool = coverage.query(at, mask)
		g.remove_meta("bp_facility_turn")
		if actual != expected:
			return "Factory range disagrees with placement at " + str(at)
		range_yes = range_yes or actual
		range_no = range_no or not actual
	print("PROBE factory cardinal parts and range matched at ", sites.size(), " sites, allowed=", range_yes, " refused=", range_no)
	return "" if range_yes and range_no else "Need both allow and refuse range controls"
