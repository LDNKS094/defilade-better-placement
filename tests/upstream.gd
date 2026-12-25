func upstream_build(bp, net: SupplyNet, at: Vector3) -> Fob:
	var tool: int = bp._tool
	bp._tool = CommandLayer.Tool.FOB
	var attach: Callable = bp._on_added.bind(net, Basis(Vector3.UP, PI / 4.0).z)
	get_tree().node_added.connect(attach)
	var f: Fob = net.build_fob(at, g.command.team)
	get_tree().node_added.disconnect(attach)
	bp._tool = tool
	if f != null:
		f._raise()
	return f


func upstream_target(network, f: Fob, to: Fob) -> bool:
	for target: Dictionary in network.targets(f):
		if target.has("to") and target.to == to and target.get("at") is Vector3:
			var at: Vector3 = target.at
			if at.is_finite():
				return true
	return false


func upstream_waypoint(network, f: Fob, current: Dictionary) -> Dictionary:
	var roads: Array = current.roads
	var count: int = current.editable_count
	if count < 1:
		return {}
	var start: Vector2 = roads.front().a
	var finish: Vector2 = roads[count - 1].b
	var side := (finish - start).normalized().orthogonal()
	for offset: float in [16.0, -16.0, 28.0, -28.0]:
		var point := start.lerp(finish, 0.35) + side * offset
		var candidate: Dictionary = network.preview(f, PackedVector2Array([point]))
		if not candidate.is_empty() and candidate.path != current.path:
			return candidate
	return {}


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the upstream fixture"
	var script: GDScript = bp._api.load_script("routes/network.gd")
	if script == null:
		return "Missing Better Placement route network"
	var network = script.new()
	var net: SupplyNet = g.supply
	var f := upstream_build(bp, net, Vector3(-300, 0, 0))
	if f == null or not f.built or f.house != null:
		return "Need the completed SOVIET CITY field FOB at (-300, 0, 0)"
	var path := net.haul_path(f)
	if path.size() < 2:
		return "Need a completed native route to the supply entry"
	var entry := path[0]
	var id := f.get_instance_id()
	var original: Dictionary = net.links[id].duplicate(true)
	if network.is_manual(f) or not upstream_target(network, f, null):
		return "Expected an automatic route with an available supply entry"
	var direct: Dictionary = network.preview_upstream(f, null)
	if direct.is_empty():
		return "Could not preview a direct route to the supply entry"
	if network.is_manual(f) or net.links[id] != original or net.haul_path(f) != path:
		return "Supply entry preview changed the live route"
	if not network.apply(f, direct):
		return "Could not commit the supply entry as upstream"
	if net.links[id].get("to") != null or not network.is_manual(f) or net.haul_path(f) != direct.path:
		return "The committed supply entry did not publish a manual direct route"

	var parent: Fob = null
	for target: Dictionary in network.targets(f):
		var other = target.get("to")
		if other is Fob and other != f and other.team == f.team:
			parent = other
			break
	if parent == null:
		return "Targets omitted the other friendly FOB"
	var direct_link: Dictionary = net.links[id].duplicate(true)
	var switched: Dictionary = network.preview_upstream(f, parent)
	if switched.is_empty():
		return "Could not preview a switch to the friendly FOB"
	if not network.is_manual(f) or net.links[id] != direct_link or net.haul_path(f) != direct.path:
		return "Upstream preview changed the live route"
	if not network.apply(f, switched):
		return "Could not commit the upstream switch"
	if net.links[id].get("to") != parent or not network.is_manual(f) or net.haul_path(f) != switched.path:
		return "Upstream switch did not publish the selected FOB and haul path"

	if upstream_target(network, f, f) or not network.preview_upstream(f, f).is_empty():
		return "The selected FOB was allowed as its own upstream"
	if (upstream_target(network, parent, f)
			or not network.preview_upstream(parent, f).is_empty()):
		return "The reverse connection was allowed to form a cycle"

	var waypoint := upstream_waypoint(network, f, network.current(f))
	if waypoint.is_empty() or not network.apply(f, waypoint):
		return "Could not add a waypoint to the manual route"
	if network.current(f).get("points") != waypoint.points or waypoint.points.size() != 1:
		return "The waypoint was not recorded on the manual route"
	var cleared: Dictionary = network.preview(f, PackedVector2Array())
	if cleared.is_empty() or not network.apply(f, cleared):
		return "Could not remove the last waypoint"
	if (network.current(f).get("points") != PackedVector2Array()
			or net.links[id].get("to") != parent or not network.is_manual(f)
			or net.haul_path(f) != cleared.path):
		return "Removing the last waypoint lost the selected upstream or its haul path"

	waypoint = upstream_waypoint(network, f, network.current(f))
	if waypoint.is_empty() or not network.apply(f, waypoint):
		return "Could not add a waypoint before reselecting the supply entry"
	var with_waypoint: Dictionary = net.links[id].duplicate(true)
	var reselected: Dictionary = network.preview_upstream(f, null)
	if reselected.is_empty() or not reselected.points.is_empty():
		return "Reselecting the supply entry did not clear the old waypoint in preview"
	if (network.current(f).get("points") != waypoint.points or net.links[id] != with_waypoint
			or net.haul_path(f) != waypoint.path):
		return "Upstream reselection preview changed the live route"
	if not network.apply(f, reselected):
		return "Could not commit the supply entry reselection"
	if (network.current(f).get("points") != PackedVector2Array() or not network.is_manual(f)
			or net.links[id].get("to") != null or net.haul_path(f) != reselected.path
			or reselected.path[0].distance_to(entry) > 1.0):
		return "Reselecting the entry did not install its route without the old waypoint"

	print("PROBE upstream entry selection, cycle rejection, waypoint removal and reselection passed")
	return ""
