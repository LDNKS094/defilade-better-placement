extends RefCounted

# Keep the optional terrace rules isolated. Quarter turns still use rock_error.
static func check(at: Vector3, ground: Rect2, frame: Transform2D, geometry: GDScript) -> String:
	var ts: TerraceSet = Terraces.cur
	if not SupplyNet.rock_rule_on or ts == null:
		return ""
	if is_zero_approx(frame.x.x) or is_zero_approx(frame.x.y):
		return SupplyNet.rock_error(at, frame * ground)
	var terrace = ts.terrace_at(Vector2(at.x,at.z))
	var cells := Vector2i((ground.size / 3.0).ceil())
	var step := ground.size / Vector2(cells)
	if terrace == null:
		var pad := 0.5 + Terraces.FOOT
		if not ts.rock_near(frame * ground.get_center(), pad + ground.size.length()*0.5):
			return ""
		if UserArgs.args.has("--oldrockrect"):
			return "AGAINST THE CLIFF"
		for j in cells.y:
			for i in cells.x:
				var mid := ground.position + Vector2(i+0.5,j+0.5)*step
				if ts.rock_near(frame * mid, pad + step.length()*0.5):
					return "AGAINST THE CLIFF"
		return ""
	if not ts.reachable(terrace):
		return "NO ROAD UP THIS HILL"
	for j in cells.y + 1:
		for i in cells.x + 1:
			var point := frame * (ground.position + Vector2(i,j)*step)
			if (ts.byte_at(point) & TerraceSet.B_LEVEL) != terrace.level or not ts.top_roomy(point):
				return "TOO NEAR THE CLIFF EDGE"
			for ri: int in terrace.ramps:
				if RiverRoads.road_lane(ts.ramps[ri], point):
					return "BLOCKS THE WAY UP"
	for site in ts.sites:
		if site.terrace == terrace.id and geometry.intersects(frame, ground, site.rect().grow(2.0)):
			return "ON THE RUINS"
	return ""
