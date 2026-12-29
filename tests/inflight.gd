func inflight_house(net: SupplyNet, team: int, finish := true) -> Fob:
	var gate: Vector3 = net.gates[team]
	var sites: Array[Vector3] = []
	for building in g.arena.buildings:
		if not FobHouse.eligible(building):
			continue
		var center: Vector2 = FobHouse.main_wing(building).get_center()
		var at := Vector3(center.x, 0, center.y)
		if at.distance_to(gate) > 150.0 and FobHouse.site_of(g, at) == building:
			sites.append(at)
	sites.sort_custom(func(a: Vector3, b: Vector3) -> bool:
		return absf(a.distance_to(gate) - 320.0) < absf(b.distance_to(gate) - 320.0))
	for at in sites:
		if net.can_place(at, team):
			var f: Fob = net.build_fob(at, team)
			if f != null:
				if finish:
					f._raise()
				return f
	return null


func inflight_clear_of(roads: Array, at: Vector2, margin: float = 0.0) -> bool:
	for road: TownPlan.Road in roads:
		var nearest := Geometry2D.get_closest_point_to_segment(at, road.a, road.b)
		if at.distance_to(nearest) < road.width * 0.5 + margin:
			return false
	return true


func inflight_detour(network, f: Fob, current: Dictionary, at: Vector2) -> Dictionary:
	var roads: Array = current.roads
	var count: int = current.editable_count
	var start: Vector2 = roads[0].a
	var join: Vector2 = roads[count - 1].b
	var along := (join - start).normalized()
	var sideways := along.orthogonal()
	for offset: float in [48.0, -48.0, 72.0, -72.0, 96.0, -96.0, 128.0, -128.0]:
		var middle := at + sideways * offset
		for span: float in [32.0, 56.0]:
			var points := PackedVector2Array([middle - along * span, middle, middle + along * span])
			var candidate: Dictionary = network.preview(f, points)
			if (not candidate.is_empty() and candidate.path != current.path
					and inflight_clear_of(candidate.roads, at, 6.0)):
				return candidate
	return {}


func inflight_find_detour(network, f: Fob, run: Dictionary, truck: Vehicle) -> Dictionary:
	var net: SupplyNet = f.net
	var current: Dictionary = network.current(f)
	if current.is_empty() or current.editable_count < 1:
		return {}
	var link: Dictionary = net.links[f.get_instance_id()]
	var published: Array = g.arena.plan.roads
	var remaining := published.slice(net._base_roads)
	# Erase one published copy of each editable segment. Keep shared roads and the yard.
	for road in link.roads.slice(0, current.editable_count):
		remaining.erase(road)
	var stand := f.delivery_point()
	for attempt in 20:
		if (not is_instance_valid(truck) or truck.dead or run.get("truck") != truck
				or run.state != SupplyNet.Run.INBOUND):
			break
		var pos := truck.global_position
		if Vector2(pos.x - stand.x, pos.z - stand.z).length() < 32.0:
			break
		var at := Vector2(pos.x, pos.z)
		if not net.off_supply_road(pos, 0.0) and inflight_clear_of(remaining, at, 1.0):
			var candidate := inflight_detour(network, f, current, at)
			if not candidate.is_empty():
				return candidate
		await wait_frames(4)
	return {}


func inflight_trace(label: String, net: SupplyNet, f: Fob, run: Dictionary, truck: Vehicle) -> void:
	var path: PackedVector3Array = net.haul_path(f)
	var line := "PROBE inflight %s net=%s run=%s stranded=%s" % [
		label, [path.size(), hash(path), net.is_live(f)], run.get("state"), run.get("stranded", false)]
	if is_instance_valid(truck):
		line += " truck=%s at=%s route=%s speed=%s railed=%s off_run=%s off_road=%s visible=%s lod=%s" % [
			truck.get_instance_id(), truck.global_position,
			[truck._route.size(), hash(truck._route), truck._leg, truck.dest],
			truck._speed, truck.railed, truck.off_run,
			net.off_supply_road(truck.global_position, 0.0),
			g.camera.is_position_in_frustum(truck.global_position),
			[truck.point_ride, truck.lod_stride, truck.lb_step]]
	print(line)


func inflight_view(truck: Vehicle, near: bool) -> bool:
	var at := truck.global_position
	if not near:
		var edge: float = g.arena.half * 0.85
		at = Vector3(-edge if at.x >= 0.0 else edge, 0, -edge if at.z >= 0.0 else edge)
	g.look_at_ground(at)
	await wait_frames(5)
	return is_instance_valid(truck) and g.camera.is_position_in_frustum(truck.global_position) == near


func inflight_wait_leg(run: Dictionary, stand: Vector3, phase: int,
		same: Vehicle = null) -> Vehicle:
	for attempt in 650:
		var truck: Vehicle = run.get("truck")
		if same != null and (not is_instance_valid(same) or same.dead or truck != same):
			return null
		if run.state == phase and is_instance_valid(truck) and not truck.dead and truck.railed:
			var gap := Vector2(truck.global_position.x - stand.x,
				truck.global_position.z - stand.z).length()
			if gap > 32.0 and gap < 120.0 and absf(truck._speed) > 0.5:
				return truck
		await wait_frames(2)
	return null


func inflight_edit(network, f: Fob, run: Dictionary, truck: Vehicle,
		candidate: Dictionary, near: bool) -> String:
	var net: SupplyNet = f.net
	var phase: int = run.state
	var inbound := phase == SupplyNet.Run.INBOUND
	if not await inflight_view(truck, near):
		return "Could not establish the requested camera view"

	var start := truck.global_position
	await wait_frames(15)
	if (not is_instance_valid(truck) or truck.dead or run.get("truck") != truck or run.state != phase
			or inflight_distance(start, truck.global_position) < 1.0):
		return "Unedited control did not keep moving"
	if inbound:
		candidate = await inflight_find_detour(network, f, run, truck)
		if candidate.is_empty():
			inflight_trace("no removable segment under inbound truck", net, f, run, truck)
			return "No detour cleared the road under the inbound truck"
	if g.camera.is_position_in_frustum(truck.global_position) != near:
		return "Truck left the requested camera view before the edit"

	var at := truck.global_position
	var old_route := truck._route.duplicate()
	var off_before := net.off_supply_road(at, 0.0)
	inflight_trace("before edit", net, f, run, truck)
	if not network.apply(f, candidate) or net.haul_path(f) != candidate.path:
		return "Could not publish the house-FOB route"
	var off_after := net.off_supply_road(truck.global_position, 0.0)
	print("PROBE inflight commit phase=", phase, " waypoints=", candidate.points,
		" off_road=", off_before, " -> ", off_after, " retained_route=", truck._route == old_route)
	if inbound and (off_before or not off_after or inflight_distance(at, truck.global_position) > 0.05):
		return "Inbound edit did not remove the supply road under the truck at the commit point"

	await wait_frames(30)
	if not is_instance_valid(truck) or truck.dead or run.get("truck") != truck:
		return "Truck disappeared after the route edit"
	var primary := inflight_distance(at, truck.global_position)
	inflight_trace("after edit", net, f, run, truck)
	print("PROBE inflight movement phase=", phase, " control_m=", inflight_distance(start, at),
		" primary_m=", primary)

	if run.state == phase:
		var switched: bool = await inflight_view(truck, not near)
		if run.state == phase:
			if not switched:
				return "Could not establish the alternate camera view"
			at = truck.global_position
			await wait_frames(30)
			if not is_instance_valid(truck) or truck.dead or run.get("truck") != truck:
				return "Truck disappeared in the alternate camera view"
			var alternate := inflight_distance(at, truck.global_position)
			print("PROBE inflight alternate phase=", phase, " movement_m=", alternate,
				" visible=", g.camera.is_position_in_frustum(truck.global_position))
			if alternate < 1.0:
				return "Truck advanced less than 1 m in the alternate camera view"
	if primary < 1.0:
		return "Truck advanced less than 1 m after the route edit"
	return ""


func inflight_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


func probe() -> String:
	var net: SupplyNet = g.supply
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing"
	var network = bp._route_network
	if network == null:
		return "Missing Better Placement route network"
	var f := inflight_house(net, g.command.team)
	if f == null or not f.built or f.house == null or not net.is_live(f):
		return "DESERT fixture needs a completed house FOB with a live route"
	var runs: Array = net._runs.get(f.get_instance_id(), [])
	if runs.is_empty():
		return "No native supply run for the house FOB"

	var run: Dictionary = runs[0]
	var delivered := [false]
	net.delivered.connect(func(base: Fob, _value: float) -> void:
		if base == f:
			delivered[0] = true)
	var stand := f.delivery_point()
	Engine.time_scale = 4.0
	print("PROBE inflight house ", f.global_position, " stand=", stand, " speed=", Engine.time_scale)

	var truck: Vehicle = await inflight_wait_leg(run, stand, SupplyNet.Run.INBOUND)
	if truck == null:
		return "No naturally moving inbound supply truck near the house stand"
	var problem: String = await inflight_edit(network, f, run, truck, {}, true)
	if not problem.is_empty():
		return problem

	var returning: Vehicle = await inflight_wait_leg(run, stand, SupplyNet.Run.RETURNING, truck)
	if returning == null or not delivered[0]:
		inflight_trace("inbound incomplete", net, f, run, truck)
		return "Inbound edit: the same truck did not deliver and start its return"
	var restored: Dictionary = network.preview(f, PackedVector2Array())
	if restored.is_empty() or restored.path == net.haul_path(f):
		return "No valid route restore for the returning truck"
	problem = await inflight_edit(network, f, run, truck, restored, false)
	if not problem.is_empty():
		return problem

	var gate: Vector3 = net.gates[f.team]
	if not gate.is_finite():
		return "Return edit: no actual team supply entry"
	var last_gate_distance := INF
	for attempt in 1700:
		if run.state == SupplyNet.Run.WAITING and run.get("truck") == null:
			if last_gate_distance <= 25.0:
				print("PROBE inflight same truck delivered and returned to gate last_gate_m=", last_gate_distance)
				return ""
			break
		if not is_instance_valid(truck) or truck.dead or run.get("truck") != truck:
			break
		last_gate_distance = inflight_distance(truck.global_position, gate)
		await wait_frames(1)
	inflight_trace("return incomplete", net, f, run, truck)
	return "Return edit: the same truck did not return to the gate, last_gate_m=%s" % last_gate_distance
