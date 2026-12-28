var routes_api

func split_setup(api) -> bool:
	routes_api = api
	api.register_battle_action("routes_fixture", _route_fixture)
	api.register_battle_action("routes_snapshot", _route_snapshot)
	return api.where() == "battle"

func _route_fixture(_request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var from := Vector3(-300, 0, 0)
	var f: Fob = world.supply.build_fob(from, world.command.team)
	if not is_instance_valid(f):
		push_error("Could not build test FOB")
		return
	var keys: Array = [f.site_cell]
	world.trench.works[f.site_cell].done = true
	NetWorks.root(world, world.trench.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])

func _route_snapshot(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var f := world.net_game.obj(request.id) as Fob
	var result := _route_state(world, f)
	var history: Array = world.net_game.get("_log")
	var replies := []
	for ev in history:
		if ev is Array and ev.size() == 4 and ev[0] == NetWorks.Ev.CROSSINGS and ev[1] == "bp_route_points_v1":
			replies.append(var_to_bytes(ev).size())
	result["messages"] = replies
	var path := "user://split-route-" + str(request.step)
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	file.store_var(result)
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		push_error("Could not publish route snapshot")

func _route_state(world: Node, f: Fob) -> Dictionary:
	var net: SupplyNet = world.supply
	var network = net._bf_route_network
	return {"stamp": network.split_stamp(f), "points": network.current(f).points,
		"way": world.arena.way.segs.size(), "paint": world.arena.plan.roads.size()}

func _compare(f: Fob, step: int, count: int) -> bool:
	if not routes_api.in_battle("routes_snapshot", {"step": step, "id": g.net_game.id_of(f)}):
		return false
	var path := "user://split-route-" + str(step)
	for frame in 360:
		if FileAccess.file_exists(path):
			var result: Dictionary = FileAccess.open(path, FileAccess.READ).get_var()
			var messages: Array = result.get("messages", [])
			result.erase("messages")
			var local := _route_state(g, f)
			print("PROBE split routes step=", step, " equal=", result == local, " history bytes=", messages,
				" window=", local, " battle=", result)
			return result == local and messages.size() == count
		await wait_frames(1)
	return false

func _wait_reply(channel) -> bool:
	for frame in 360:
		if channel._pending.is_empty():
			return true
		await wait_frames(1)
	return false

func _candidate(network, f: Fob, along: float, side: float) -> Dictionary:
	var current: Dictionary = network.current(f)
	for i in range(1, int(current.editable_count) - 1):
		var road = current.roads[i]
		var at: Vector2 = road.a.lerp(road.b, along) + (road.b - road.a).normalized().orthogonal() * side
		var result: Dictionary = network.preview(f, PackedVector2Array([at]))
		if not result.is_empty() and result.points != current.points:
			return result
	return {}

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	var known: Array = g.supply.fobs.duplicate()
	if not routes_api.in_battle("routes_fixture", {}):
		return "Fixture request failed"
	var f: Fob
	for frame in 600:
		for candidate: Fob in g.supply.fobs:
			if not known.has(candidate) and candidate.built:
				f = candidate
				break
		if f != null:
			break
		await wait_frames(1)
	var owner = g.command._bf_placement
	var channel = owner._split_routes
	var network = owner._route_network
	if f == null or network == null or not network.split_editable(g.supply, f):
		return "Independent FOB missing"
	var candidate := _candidate(network, f, 0.5, 9)
	if candidate.is_empty() or not await _compare(f, 0, 0):
		return "Preview or initial parity failed"
	if not network.apply(f, candidate) or not await _wait_reply(channel) or not await _compare(f, 1, 1):
		return "Waypoint insert failed"
	var points: PackedVector2Array = candidate.points
	if network.current(f).points != points:
		return "Inserted point absent"
	var before := _route_state(g, f)
	var current: Dictionary = network.current(f)
	var ends: PackedInt32Array = network.waypoint_ends(current.roads, points, current.editable_count, PackedInt32Array(), false)
	if ends.size() != 1:
		return "Missing inserted waypoint end"
	var no_change := {}
	for i in range(int(current.editable_count) - 1):
		var at: Vector2 = current.roads[i].b
		if at in points:
			continue
		var next := points.duplicate()
		next.insert(0 if i < ends[0] else 1, at)
		var preview: Dictionary = network.preview(f, next)
		if not preview.is_empty() and network._solver.same_roads(current.roads, preview.roads):
			no_change = preview
			break
	if no_change.is_empty():
		return "No distinct point edit preserving the route geometry"
	if not network.apply(f, no_change) or not await _wait_reply(channel) or not await _compare(f, 2, 2):
		return "No-geometry edit failed"
	var after := _route_state(g, f)
	if after.way != before.way or after.paint != before.paint or after.points != no_change.points:
		return "No-geometry edit changed map or lost points"
	before = after
	if not channel.request(f, {"points": PackedVector2Array([Vector2(99999, 99999)])}):
		return "Could not request rejection"
	var active: int = channel._pending.seq
	channel.receive({"seq": active - 1, "reason": "old"}, g.supply)
	if channel._pending.get("seq") != active:
		return "Old reply cleared pending request"
	if not await _wait_reply(channel) or not await _compare(f, 3, 3) or _route_state(g, f) != before:
		return "Rejected request changed route"
	var moved := {}
	var moved_points: PackedVector2Array = no_change.points.duplicate()
	for offset: Vector2 in [Vector2(8, 0), Vector2(-8, 0), Vector2(0, 8), Vector2(0, -8)]:
		moved_points[0] = no_change.points[0] + offset
		moved = network.preview(f, moved_points)
		if not moved.is_empty():
			break
	if moved.is_empty() or not network.apply(f, moved) or not await _wait_reply(channel) or not await _compare(f, 4, 4):
		return "Waypoint move failed"
	if network.current(f).points != moved.points:
		return "Moved point absent"
	var remaining: PackedVector2Array = moved.points.slice(1)
	var removed: Dictionary = network.preview(f, remaining)
	if not network.apply(f, removed) or not await _wait_reply(channel) or not await _compare(f, 5, 5):
		return "Waypoint delete failed"
	return "" if network.current(f).points == remaining else "Incorrect remaining points after delete"
