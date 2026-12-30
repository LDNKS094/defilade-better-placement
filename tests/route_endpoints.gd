# Player-reported legs on DESERT RUINS, seed 173547560.
const ENDPOINT_LEGS := [
	[Vector2(-293.328, 347.7361), Vector2(-297.5368, 415.5208)],
	[Vector2(-136.073, 247.2763), Vector2(-220.7959, 422.6923)],
	[Vector2(-136.073, 247.2763), Vector2(-187.358, 462.1524)],
	[Vector2(-136.073, 247.2763), Vector2(-187.2702, 460.9302)],
	[Vector2(-293.328, 347.7361), Vector2(-271.0654, 525.7771)],
]

func probe() -> String:
	var net: SupplyNet = g.supply
	var solver = g.command._bf_placement._api.load_script("routes/solver.gd").new()
	var repairs := 0
	for pair: Array in ENDPOINT_LEGS:
		var start: Vector2 = pair[0]
		var finish: Vector2 = pair[1]
		var obstacles := net._obstacles(start, finish)
		var grid: RiverRoads = solver._grid_for(net, start, finish)
		if grid == null or grid != net.rock_roads:
			return "Endpoint fixture expected original rock grid at %s" % [pair]
		var raw: Array = net._grid_road(grid, start, finish, SupplyNet.ROAD_W, obstacles)
		if raw.is_empty():
			return "Endpoint fixture expected native roads at %s" % [pair]
		var raw_end: Vector2 = raw.back().b
		var gap := raw_end.distance_to(finish)
		var result: Dictionary = solver._search_leg(start, finish, net, {}, obstacles, g.arena.half)
		var roads: Array = result.get("roads", [])
		if result.reason != "" or roads.is_empty() or roads.back().b != finish:
			return "Endpoint still missed at %s, native gap %.4fm, %s" % [pair, gap, result.reason]
		if gap <= solver.JOIN_EPSILON:
			if not solver.same_roads(raw, roads):
				return "Already-complete native route changed"
			continue
		if gap >= 2.0 or roads.size() != raw.size() + 1 or not solver.same_roads(raw, roads.slice(0, raw.size())):
			return "Endpoint recovery changed more than the missing last hop"
		if roads.back().a != raw_end or not grid.dry_line(raw_end, finish):
			return "Endpoint recovery did not keep the original clear land hop"
		var mid := raw_end.lerp(finish, 0.75)
		var blocked := obstacles.duplicate()
		blocked.append(Rect2(mid - Vector2.ONE * 0.05, Vector2.ONE * 0.1))
		if SupplyNet._first_hit(raw_end, finish, blocked) == null:
			return "Endpoint fixture did not block the short hop"
		var candidate := raw.duplicate()
		if solver._finish_grid_leg(net, grid, candidate, start, finish, blocked, g.arena.half) or candidate.size() != raw.size():
			return "Endpoint recovery accepted an obstacle in the short hop"
		repairs += 1
		print("PROBE P8 endpoint ", finish, " native_gap=", gap, " recovered=", roads.back().b,
				" original_segments=", raw.size(), " blocked_hop_rejected=true")
	if repairs != 2:
		return "Expected both reproducible native short-hop cases, got %d" % repairs
	return ""
