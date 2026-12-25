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


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the merge fixture"
	var net: SupplyNet = g.supply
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

	var script: GDScript = bp._api.load_script("routes/network.gd")
	if script == null:
		return "Missing Better Placement route network"
	var network = script.new()
	var current: Dictionary = network.current(f)
	if current.is_empty() or current.path.size() < 2:
		return "Need a completed native FOB route"
	var original: Array = current.roads
	var baseline: PackedVector3Array = current.path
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

	var witness := PackedVector2Array()
	for road in candidate.roads:
		if (road.width >= SupplyNet.ROAD_MIN_W
				and merge_graph_key(road.a) != merge_graph_key(road.b)
				and not merge_graph_has(net, road.a, road.b)):
			witness = PackedVector2Array([road.a, road.b])
			break
	if witness.is_empty() or not network.apply(f, candidate):
		return "Could not apply an edit with an edge absent from the warm graph"
	if net._rg_built:
		return "Editing a route left the native road graph warm"

	# Let the native search rebuild its graph, then inspect the adjacency it uses.
	net._road_way(witness[0], witness[1], PackedFloat64Array())
	if not net._rg_built or not merge_graph_has(net, witness[0], witness[1]):
		return "Native road search did not acquire the edited edge"
	if net.haul_path(f) != candidate.path:
		return "Native haul path did not use the edited route"

	var restored: Dictionary = network.preview(f, PackedVector2Array())
	if restored.is_empty() or not network.apply(f, restored):
		return "Could not remove the waypoints and restore the original route"
	if net._rg_built:
		return "Restoring a route left the native road graph warm"

	net._road_way(witness[0], witness[1], PackedFloat64Array())
	if not net._rg_built or merge_graph_has(net, witness[0], witness[1]):
		return "Native road search did not discard the edited edge"
	var link: Dictionary = net.links[f.get_instance_id()]
	if not network._same_roads(original, link.roads) or net.haul_path(f) != baseline:
		return "Restored native roads or haul path differ from the original route"
	print("PROBE merge native road search acquired and discarded edited edge ", witness)
	return ""
