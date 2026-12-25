const JOIN_TEST_EPSILON := 0.05


func join_build(bp, net: SupplyNet) -> Fob:
	var tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(net, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = net.build_fob(Vector3(-300, 0, 0), g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = tool
	if f != null:
		f._raise()
	return f


func join_road_shape(roads: Array) -> Array:
	var shape := []
	for road: TownPlan.Road in roads:
		shape.append([road.a, road.b, road.width, road.kind, road.link])
	return shape


func join_snapshot(network, net: SupplyNet, f: Fob) -> Array:
	var link: Dictionary = net.links.get(f.get_instance_id(), {}).duplicate(true)
	link["roads"] = join_road_shape(link.get("roads", []))
	var current: Dictionary = network.current(f)
	current["roads"] = join_road_shape(current.get("roads", []))
	return [link, current, network.is_manual(f), net.haul_path(f)]


func join_path_contains(path: PackedVector3Array, point: Vector2) -> bool:
	for i in range(1, path.size()):
		var a := Vector2(path[i - 1].x, path[i - 1].z)
		var b := Vector2(path[i].x, path[i].z)
		if Geometry2D.get_closest_point_to_segment(point, a, b).distance_to(point) < JOIN_TEST_EPSILON:
			return true
	return false


func join_tail_matches(route: Dictionary, owner_roads: Array, at: Vector2) -> bool:
	var roads: Array = route.roads
	var count: int = route.editable_count
	if count < 1 or count >= roads.size():
		return false
	var first := owner_roads.size() - (roads.size() - count)
	if first < 0:
		return false
	var branch_end: Vector2 = roads[count - 1].b
	var tail_start: Vector2 = roads[count].a
	if branch_end.distance_to(at) >= JOIN_TEST_EPSILON or tail_start.distance_to(at) >= JOIN_TEST_EPSILON:
		return false
	for i in range(count, roads.size()):
		var road: TownPlan.Road = roads[i]
		var source: TownPlan.Road = owner_roads[first + i - count]
		var start := Geometry2D.get_closest_point_to_segment(at, source.a, source.b) if i == count else source.a
		if road.a.distance_to(start) >= JOIN_TEST_EPSILON or road.b.distance_to(source.b) >= JOIN_TEST_EPSILON:
			return false
	return true


func join_preview_midway(network, f: Fob, owner: Fob, roads: Array) -> Dictionary:
	for road: TownPlan.Road in roads:
		if road.a.distance_to(road.b) < 2.0:
			continue
		for weight: float in [0.5, 0.25, 0.75]:
			var at := road.a.lerp(road.b, weight)
			var candidate: Dictionary = network.preview_join(f, PackedVector2Array([at]), 0, owner, at)
			if not candidate.is_empty():
				return {"at": at, "candidate": candidate, "side": (road.b - road.a).normalized().orthogonal()}
	return {}


func join_nearest(roads: Array, at: Vector2) -> Vector2:
	var best := Vector2.INF
	var distance := INF
	for road: TownPlan.Road in roads:
		var projected := Geometry2D.get_closest_point_to_segment(at, road.a, road.b)
		var score := at.distance_squared_to(projected)
		if score < distance:
			best = projected
			distance = score
	return best


func join_reroute(network, owner: Fob, at: Vector2, side: Vector2) -> Dictionary:
	for offset: float in [16.0, -16.0, 28.0, -28.0, 40.0, -40.0]:
		var candidate: Dictionary = network.preview(owner, PackedVector2Array([at + side * offset]))
		if candidate.is_empty():
			continue
		var projected := join_nearest(candidate.roads, at)
		if projected.is_finite() and projected.distance_to(at) > 1.0:
			return candidate
	return {}


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the join fixture"
	var script: GDScript = bp._api.load_script("routes/network.gd")
	if script == null:
		return "Missing Better Placement route network"
	var network = script.new()
	if not network.has_method("preview_join") or not network.has_method("can_join"):
		return "Join probe needs network.preview_join and network.can_join"

	var net: SupplyNet = g.supply
	var f := join_build(bp, net)
	if f == null or not f.built or f.house != null or net.haul_path(f).size() < 2:
		return "Need the completed SOVIET CITY field FOB at (-300, 0, 0) with a native route"

	var owner: Fob = null
	for target: Dictionary in network.targets(f):
		var other = target.get("to")
		if other is Fob and other != f and other.team == f.team and net.haul_path(other).size() >= 2:
			owner = other
			break
	if owner == null:
		return "Need another friendly FOB with a live route in SOVIET CITY"
	var direct: Dictionary = network.preview_upstream(owner, null)
	if direct.is_empty() or not network.apply(owner, direct):
		return "Could not set the target route to the supply entry"
	var via_owner: Dictionary = network.preview_upstream(f, owner)
	if via_owner.is_empty() or not network.apply(f, via_owner):
		return "Could not set the branch upstream to the target FOB"

	var owner_before := join_snapshot(network, net, owner)
	var branch_before := join_snapshot(network, net, f)
	var owner_roads: Array = network.current(owner).roads
	if not network.can_join(f, owner):
		return "A live friendly route to the entry must allow a midway road join"
	var midway := join_preview_midway(network, f, owner, owner_roads)
	if owner_before != join_snapshot(network, net, owner) or branch_before != join_snapshot(network, net, f):
		return "Join eligibility or preview changed a live route"
	if midway.is_empty():
		return "Could not preview a join in the interior of a target road"
	var at: Vector2 = midway.at
	var candidate: Dictionary = midway.candidate
	var points := PackedVector2Array([at])
	if (candidate.get("join_owner") != owner or candidate.get("points") != points
			or not join_tail_matches(candidate, owner_roads, at)):
		return "Join preview did not expose the branch and the shared target tail"
	if not network.apply(f, candidate):
		return "Could not commit the midway join"
	var joined: Dictionary = network.current(f)
	var joined_path := net.haul_path(f)
	if (joined.get("join_owner") != owner or joined.get("points") != points
			or not join_tail_matches(joined, owner_roads, at)
			or net.links[f.get_instance_id()].get("to") != net.links[owner.get_instance_id()].get("to")
			or joined_path != candidate.path or joined_path == via_owner.path
			or not join_path_contains(joined_path, at)):
		return "Committed join did not publish the target upstream and actual haul path through the junction"

	branch_before = join_snapshot(network, net, f)
	var reverse_a: Vector2 = joined.roads[0].a
	var reverse_b: Vector2 = joined.roads[0].b
	var reverse_at := reverse_a.lerp(reverse_b, 0.5)
	var retained: Dictionary = network.preview(f, points)
	if (retained.is_empty() or retained.get("join_owner") != owner
			or retained.get("points") != points or not join_tail_matches(retained, owner_roads, at)
			or not join_path_contains(retained.path, at)):
		return "Preview with the same final point lost the join"
	if (network.can_join(owner, f)
			or not network.preview_join(owner, PackedVector2Array([reverse_at]), 0, f, reverse_at).is_empty()):
		return "Reverse road join was allowed to create a dependency cycle"

	var rerouted := join_reroute(network, owner, at, midway.side)
	if owner_before != join_snapshot(network, net, owner) or branch_before != join_snapshot(network, net, f):
		return "Retain, cycle rejection or upstream reroute preview changed a live route"
	if rerouted.is_empty():
		return "Could not preview an upstream edit that moves the expected junction"
	if rerouted.get("disconnect_count") != 0:
		return "Upstream preview did not report zero disconnections for a reachable branch"
	if not network.apply(owner, rerouted) or net.haul_path(owner) != rerouted.path:
		return "Could not publish the upstream reroute"
	owner_roads = network.current(owner).roads
	var expected := join_nearest(owner_roads, at)
	var followed: Dictionary = network.current(f)
	var followed_points: PackedVector2Array = followed.get("points", PackedVector2Array())
	var followed_path := net.haul_path(f)
	if (followed.get("join_owner") != owner or followed_points.size() != 1
			or followed_points[0].distance_to(expected) >= JOIN_TEST_EPSILON
			or not join_tail_matches(followed, owner_roads, expected)
			or followed_path == joined_path or followed_path != followed.path
			or not join_path_contains(followed_path, expected)):
		return "The branch haul path did not follow the upstream edit to the closest point on the new road"

	# Insert a waypoint before the junction so deletion has another constraint to keep.
	var prefix := Vector2.INF
	for road: TownPlan.Road in followed.roads.slice(0, followed.editable_count):
		var middle := road.a.lerp(road.b, 0.5)
		if middle.distance_to(expected) < 5.0:
			continue
		var with_prefix := PackedVector2Array([middle, expected])
		var longer: Dictionary = network.preview_join(f, with_prefix, 1, owner, expected)
		if not longer.is_empty() and network.apply(f, longer):
			prefix = middle
			break
	if not prefix.is_finite():
		return "Could not commit a waypoint before the junction"

	var id := f.get_instance_id()
	var joined_upstream = net.links[id].get("to")
	if joined_upstream == owner:
		return "Need a join whose effective upstream differs from the original manual FOB"
	owner_before = join_snapshot(network, net, owner)
	branch_before = join_snapshot(network, net, f)
	var kept := PackedVector2Array([prefix])
	var cleared: Dictionary = network.preview(f, kept)
	if owner_before != join_snapshot(network, net, owner) or branch_before != join_snapshot(network, net, f):
		return "Deleting the join point in preview changed a live route"
	if cleared.is_empty() or cleared.get("join_owner") != null or cleared.get("points") != kept:
		return "Deleting just the junction did not preserve the preceding waypoint"
	if not network.apply(f, cleared):
		return "Could not commit deletion of the join point"
	var detached: Dictionary = network.current(f)
	var detached_path := net.haul_path(f)
	if (detached.is_empty() or detached.get("join_owner") != null
			or detached.get("points") != kept or not network.is_manual(f)
			or net.links[id].get("to") != joined_upstream or net.links[id].has("spur")
			or detached_path.size() < 2 or detached_path != cleared.path
			or not join_path_contains(detached_path, prefix)
			or owner_before != join_snapshot(network, net, owner)):
		return "Deleting the junction did not keep the effective upstream and preceding waypoint"

	var rejoined: Dictionary = network.preview_join(f, PackedVector2Array([prefix, expected]), 1, owner, expected)
	if rejoined.is_empty() or not network.apply(f, rejoined):
		return "Could not rejoin before testing a new upstream selection"
	branch_before = join_snapshot(network, net, f)
	var switched: Dictionary = network.preview_upstream(f, owner)
	if switched.is_empty() or switched.get("join_owner") != null or not switched.points.is_empty():
		return "Selecting a new upstream did not clear the join and both old waypoints"
	if branch_before != join_snapshot(network, net, f) or owner_before != join_snapshot(network, net, owner):
		return "Upstream reselection preview changed a live route"
	if not network.apply(f, switched):
		return "Could not commit the upstream reselection"
	var selected: Dictionary = network.current(f)
	if (selected.is_empty() or selected.get("join_owner") != null or not selected.points.is_empty()
			or not network.is_manual(f) or net.links[id].get("to") != owner or net.links[id].has("spur")
			or net.haul_path(f) != switched.path or owner_before != join_snapshot(network, net, owner)):
		return "Upstream reselection did not publish the new constraints and haul path"

	print("PROBE join midway, cycle rejection, follower reroute, junction deletion and upstream reselection passed")
	return ""
