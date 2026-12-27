func merge_xz(at: Vector3) -> Vector2:
	return Vector2(at.x, at.z)


func merge_graph_key(at: Vector2) -> Vector2i:
	return Vector2i(roundi(at.x / 1.5), roundi(at.y / 1.5))


func merge_graph_has(net: SupplyNet, a: Vector2, b: Vector2) -> bool:
	var from := merge_graph_key(a)
	var to := merge_graph_key(b)
	if from == to:
		return false
	for i in net._rg_pts.size():
		if merge_graph_key(net._rg_pts[i]) != from:
			continue
		for edge: Array in net._rg_adj[i]:
			if merge_graph_key(net._rg_pts[int(edge[0])]) == to:
				return true
		return false
	return false


func merge_partial_overlap(net: SupplyNet) -> String:
	var search = net.get("_bf_route_search")
	if search == null:
		return "Missing road search for the partial overlap check"
	var edge := TownPlan.Road.new(Vector2.ZERO, Vector2(48, 0), SupplyNet.ROAD_W)
	var lo := Vector2(12, 0)
	var hi := Vector2(36, 0)
	var claim := TownPlan.Road.new(hi, lo, SupplyNet.ROAD_W)
	# Put the synthetic road after the fixed map prefix without touching the live plan.
	var published := []
	published.resize(net._base_roads)
	published.append(edge)
	var view = search._build(net, published, [edge], [claim])
	var graph: SupplyNet = view._search
	if graph._rg_pts.size() != 2 or not merge_graph_has(graph, lo, hi):
		return "Partially shared road did not retain exactly the shared interval"
	return ""


func merge_covers(candidate: Dictionary, edge: TownPlan.Road) -> bool:
	var roads: Array = candidate.roads
	for weight: float in [0.25, 0.5, 0.75]:
		var at: Vector2 = edge.a.lerp(edge.b, weight)
		var covered := false
		for i in int(candidate.editable_count):
			var road: TownPlan.Road = roads[i]
			if Geometry2D.get_closest_point_to_segment(at, road.a, road.b).distance_to(at) < 0.25:
				covered = true
				break
		if not covered:
			return false
	return true


func merge_edit_graph(network, net: SupplyNet, f: Fob) -> String:
	var id := f.get_instance_id()
	var link: Dictionary = net.links[id]
	var roads: Array = link.roads
	var published: Array = g.arena.plan.roads
	var base_count: int = net._base_roads
	var other_id := 0
	for other: Fob in net.fobs:
		var other_link: Dictionary = net.links.get(other.get_instance_id(), {})
		if other != f and other.team == f.team and not other_link.get("roads", []).is_empty():
			other_id = other.get_instance_id()
			break
	if other_id == 0:
		return "Need another friendly link to share the old edge"
	var other_link: Dictionary = net.links[other_id]
	var shared_link := other_link.duplicate()
	var shared_roads: Array = other_link.roads.duplicate()
	shared_link.roads = shared_roads
	var old_path := net.haul_path(f)

	# Probe a leg parallel to a laid edge: the road discount can make the offset leg
	# use that edge. Require the same edge to win with each kind of protection.
	for edge: TownPlan.Road in roads:
		var length := edge.a.distance_to(edge.b)
		if edge.width < SupplyNet.ROAD_MIN_W or length < 8.0:
			continue
		if not merge_graph_has(net, edge.a, edge.b):
			continue
		var normal := (edge.b - edge.a).normalized().orthogonal()
		for side: float in [1.0, -1.0]:
			var offset := normal * side * minf(1.75, length * 0.12)
			var start := edge.a + offset
			var finish := edge.b + offset
			if (net.river != null and net.river.covers(start) and net.river.covers(finish)
					or net.rock_roads != null and net.rock_roads.covers(start) and net.rock_roads.covers(finish)):
				continue
			var points := PackedVector2Array([start, finish])
			var private_route: Dictionary = network.preview(f, points)
			if private_route.is_empty():
				continue

			# A second link claims the geometry without publishing a duplicate edge.
			shared_roads.append(TownPlan.Road.new(edge.a, edge.b, edge.width))
			net.links[other_id] = shared_link
			var shared: Dictionary = network.preview(f, points)
			net.links[other_id] = other_link
			shared_roads.pop_back()
			if shared.is_empty() or not merge_covers(shared, edge):
				continue

			# Register the same object in the map prefix as well as the branch.
			published.insert(base_count, edge)
			net._base_roads = base_count + 1
			var base: Dictionary = network.preview(f, points)
			published.remove_at(base_count)
			net._base_roads = base_count
			if base.is_empty() or not merge_covers(base, edge):
				continue
			if net.links[id] != link or net.haul_path(f) != old_path:
				return "Edge ownership previews changed the live branch"
			if not merge_graph_has(net, edge.a, edge.b):
				return "Editor preview removed an edge from the native road graph"
			if not merge_covers(private_route, edge):
				print("PROBE merge excludes the exclusive edge and uses it when shared or native ", edge.a, " -> ", edge.b)
				return ""
	return "Could not find an old edge excluded in the private preview and used in both shared and native previews"


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the merge fixture"
	var net: SupplyNet = g.supply
	var overlap_error := merge_partial_overlap(net)
	if not overlap_error.is_empty():
		return overlap_error
	# Reuse the rotated field FOB site from the SOVIET CITY routes probe.
	var tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(net, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = net.build_fob(Vector3(-300, 0, 0), g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = tool
	if f == null:
		return "Need the SOVIET CITY routes fixture at (-300, 0, 0)"
	f._raise()

	var network = bp._route_network
	if network == null:
		return "Missing Better Placement route network"
	var current: Dictionary = network.current(f)
	if current.is_empty() or current.path.size() < 2:
		return "Need a completed native FOB route"
	var direct: Dictionary = network.preview_upstream(f, null)
	if direct.is_empty() or not network.apply(f, direct):
		return "Could not set the merge fixture's upstream to the supply entry"
	var baseline: PackedVector3Array = direct.path
	# Warm from the current plan after the fixture FOB has published its roads.
	net._rg_built = false
	net._road_graph()

	var door := merge_xz(baseline[-1])
	var entry := merge_xz(baseline[0])
	var side := (entry - door).normalized().orthogonal()
	var near := door.lerp(entry, 0.25) + side * 24.0
	var far := door.lerp(entry, 0.55) + side * 16.0
	var candidate: Dictionary = network.preview(f, PackedVector2Array([near, far]))
	if candidate.is_empty() or candidate.path == baseline:
		return "The fixture did not produce an edited route"

	var acquired: Array[PackedVector2Array] = []
	for road in candidate.roads:
		if (road.width >= SupplyNet.ROAD_MIN_W
				and merge_graph_key(road.a) != merge_graph_key(road.b)
				and not merge_graph_has(net, road.a, road.b)):
			acquired.append(PackedVector2Array([road.a, road.b]))
	if acquired.is_empty() or not network.apply(f, candidate):
		return "Could not apply an edit with an edge absent from the warm graph"
	if net._rg_built:
		return "Editing a route left the native road graph warm"

	# Let the native search rebuild its graph, then inspect the adjacency it uses.
	net._road_way(acquired[0][0], acquired[0][1], PackedFloat64Array())
	if not net._rg_built:
		return "Native road search did not rebuild after the edit"
	var installed: Array[PackedVector2Array] = []
	for edge in acquired:
		if merge_graph_has(net, edge[0], edge[1]):
			installed.append(edge)
	if installed.is_empty():
		return "Native road search did not acquire any of the new edges"
	if net.haul_path(f) != candidate.path:
		return "Native haul path did not use the edited route"

	var graph_problem := merge_edit_graph(network, net, f)
	if not graph_problem.is_empty():
		return graph_problem

	var cleared: Dictionary = network.preview(f, PackedVector2Array())
	if cleared.is_empty() or not cleared.points.is_empty() or not network.apply(f, cleared):
		return "Could not remove the waypoints and publish the recalculated route"
	if net._rg_built:
		return "Removing the waypoints left the native road graph warm"

	net._road_way(installed[0][0], installed[0][1], PackedFloat64Array())
	if not net._rg_built:
		return "Native road search did not rebuild after deleting the waypoints"
	var discarded := PackedVector2Array()
	for edge in installed:
		if not merge_graph_has(net, edge[0], edge[1]):
			discarded = edge
			break
	if discarded.is_empty():
		return "Native road search did not discard any of the abandoned edges"
	var link: Dictionary = net.links[f.get_instance_id()]
	if link.get("to") != null or not network.is_manual(f) or net.haul_path(f) != cleared.path:
		return "Removing the waypoints lost the selected entry or the recalculated haul path"
	print("PROBE merge native road search acquired and discarded edited edge ", discarded)
	return ""
