const ROUTE_SAVE_STATE := "user://bp-route-test.bin"


func route_save_build(bp, net: SupplyNet) -> Fob:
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


func route_save_join(network, branch: Fob, host: Fob) -> Dictionary:
	var upstream: Dictionary = network.preview_upstream(branch, host)
	if upstream.is_empty() or not network.apply(branch, upstream):
		return {}
	return route_save_join_candidate(network, branch, host)


func route_save_join_candidate(network, branch: Fob, host: Fob) -> Dictionary:
	var branch_route: Dictionary = network.current(branch)
	var host_route: Dictionary = network.current(host)
	for local: TownPlan.Road in branch_route.roads.slice(0, branch_route.editable_count):
		if local.a.distance_to(local.b) < 2.0:
			continue
		var point: Vector2 = local.a.lerp(local.b, 0.5)
		for segment in host_route.roads.size():
			var road: TownPlan.Road = host_route.roads[segment]
			if road.a.distance_to(road.b) < 2.0:
				continue
			for weight: float in [0.5, 0.25, 0.75]:
				var at: Vector2 = road.a.lerp(road.b, weight)
				var points := PackedVector2Array([point, at])
				var candidate: Dictionary = network.preview_join(branch, points, 1, host, at, segment)
				if not candidate.is_empty():
					return candidate
	return {}


func route_save_position(f: Fob) -> Vector3:
	return f.global_position if is_instance_valid(f) else Vector3.INF


func route_save_snapshot(network, shared, net: SupplyNet, f: Fob) -> Dictionary:
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	var roads := []
	for road: TownPlan.Road in link.get("roads", []):
		roads.append([road.a, road.b, road.width, road.kind, road.link])
	var raw: Dictionary = network.current(f)
	var view: Dictionary = shared.current(f)
	return {
		"at": f.global_position,
		"native": [route_save_position(link.get("to")), link.get("spur"), roads, net.is_live(f)],
		"path": net.haul_path(f),
		"manual": [network.is_manual(f), raw.get("points", PackedVector2Array())],
		"shared": [route_save_position(raw.get("join_owner")), raw.get("shared_indices"),
			view.get("shared_from", -1), view.get("points"), view.get("shared_indices")],
	}


func route_save_published(net: SupplyNet, points: PackedVector2Array) -> bool:
	var way = g.arena.way
	if way == null or points.is_empty():
		return false
	for point in points:
		if not way.covers(point, 0.0) or net.off_supply_road(Vector3(point.x, 0.0, point.y), 0.0):
			return false
	return true


func route_save_same_path(before: PackedVector3Array, after: PackedVector3Array) -> bool:
	if before.size() != after.size():
		return false
	for i in before.size():
		if before[i].distance_to(after[i]) > 0.05:
			return false
	return true


func route_save_edit(network, shared, net: SupplyNet, host: Fob, branch: Fob,
		host_points: PackedVector2Array) -> String:
	var route: Dictionary = shared.current(branch)
	var points: PackedVector2Array = route.points
	var revision: int = network._revision
	var candidate: Dictionary = shared.preview_delete(branch, route, 1)
	if (candidate.is_empty() or candidate.get("points") != points.slice(0, 1)
			or network._revision != revision or shared.current(branch).points != points):
		return "Could not preview deleting the restored shared junction without changing it"
	if not shared.apply(branch, candidate):
		return "Could not commit deletion of the restored shared junction"
	var detached: Dictionary = shared.current(branch)
	var on_host: Dictionary = shared.current(host)
	if (detached.get("points") != points.slice(0, 1) or not detached.shared_indices.is_empty()
			or detached.get("join_owner") != null or on_host.points != host_points
			or not on_host.shared_indices.is_empty() or net.links[branch.get_instance_id()].has("spur")
			or net.haul_path(branch) != candidate.path or not net.is_live(host)):
		return "Editing the restored junction did not detach the branch and preserve its ordinary point"
	print("PROBE restored routes edited shared junction")
	return ""


func route_save_restore() -> String:
	var file := FileAccess.open(ROUTE_SAVE_STATE, FileAccess.READ)
	if file == null:
		return "Could not read saved route expectations"
	var saved: Dictionary = file.get_var()
	file.close()
	var error: String = await SaveGame.load_game(g, saved.id)
	if not error.is_empty():
		return error
	await wait_frames(700)
	return route_save_verify(saved)


func route_save_verify(saved: Dictionary) -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null or bp._route_network == null or bp._route_editor == null or bp._route_editor.shared == null:
		return "Missing route editor after load"
	var net: SupplyNet = g.supply
	var links_ok := true
	var paths_ok := true
	var points_ok := true
	var shared_ok := true
	var restored: Array[Fob] = []
	for expected: Dictionary in saved.routes:
		var f: Fob = null
		for base: Fob in net.fobs:
			if base.team == saved.team and base.global_position.distance_to(expected.at) <= 0.05:
				f = base
				break
		if f == null:
			return "Could not find saved route FOB at %s" % expected.at
		restored.append(f)
		var actual := route_save_snapshot(bp._route_network, bp._route_editor.shared, net, f)
		links_ok = links_ok and actual.native == expected.native
		paths_ok = paths_ok and route_save_same_path(expected.path, actual.path)
		points_ok = points_ok and actual.manual == expected.manual
		shared_ok = shared_ok and actual.shared == expected.shared
		if expected.has("group"):
			shared_ok = shared_ok and f.get_meta("bp_route_edit", {}) == expected.group
	var published := route_save_published(net, saved.witnesses)
	print("PROBE restored routes native=", links_ok, " haul=", paths_ok, " published=", published,
		" manual=", points_ok, " shared=", shared_ok)
	if not (links_ok and paths_ok and published and points_ok and shared_ok):
		return "Save round trip changed route state; see restored routes flags"
	return route_save_edit(bp._route_network, bp._route_editor.shared, net, restored[0], restored[1],
		saved.get("host_points", PackedVector2Array()))


func probe() -> String:
	if FileAccess.file_exists(ROUTE_SAVE_STATE):
		return await route_save_restore()
	var bp = g.command.get("_bf_placement")
	if bp == null or bp._route_network == null or bp._route_editor == null or bp._route_editor.shared == null:
		return "Missing active route editor"
	var network = bp._route_network
	var shared = bp._route_editor.shared
	var net: SupplyNet = g.supply
	net.credit(g.command.team, 5000.0)
	var branch := route_save_build(bp, net)
	if branch == null or not branch.built or branch.house != null or net.haul_path(branch).size() < 2:
		return "Need the completed Soviet City field FOB"
	var host: Fob = null
	for target: Dictionary in network.targets(branch):
		if target.to is Fob and target.to != branch and net.haul_path(target.to).size() >= 2:
			host = target.to
			break
	if host == null:
		return "Need a second friendly FOB for the shared route"
	var direct: Dictionary = network.preview_upstream(host, null)
	if direct.is_empty() or not network.apply(host, direct):
		return "Could not connect the host directly to the entry"
	var candidate := route_save_join(network, branch, host)
	if candidate.is_empty() or not network.apply(branch, candidate):
		return "Could not commit the branch waypoint and road join"
	await wait_frames(2)
	var host_state := route_save_snapshot(network, shared, net, host)
	var branch_state := route_save_snapshot(network, shared, net, branch)
	var witnesses := PackedVector2Array(candidate.points)
	if (witnesses.size() != 2 or branch_state.manual != [true, witnesses]
			or host_state.manual != [true, PackedVector2Array([witnesses[1]])]
			or branch_state.shared[0] != host.global_position or host_state.shared[2] < 0
			or branch_state.shared[2] < 0 or branch_state.shared[1] != PackedInt32Array([1])
			or host_state.shared[1] != PackedInt32Array([0])
			or not host_state.native[3] or not branch_state.native[3] or not route_save_published(net, witnesses)):
		return "Incomplete native, manual, or shared route fixture before save"
	var id = SaveStore.new_slot_id()
	var result = await SaveGame.save_now(g, id, "Better Placement route round trip")
	if not result.ok:
		return "Route fixture save failed"
	var file := FileAccess.open(ROUTE_SAVE_STATE, FileAccess.WRITE)
	if file == null:
		return "Could not write saved route expectations"
	file.store_var({"id": id, "team": branch.team, "routes": [host_state, branch_state], "witnesses": witnesses})
	file.close()
	print("PROBE saved routes two FOBs, one ordinary waypoint and one shared junction")
	return ""
