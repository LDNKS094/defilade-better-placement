extends RefCounted

var _orders: Array[Dictionary] = []

func clear() -> void:
	_orders.clear()

func _capture_vehicle(node: Node, candidates: Array[Vehicle]) -> void:
	if node is Vehicle:
		candidates.append(node)

func commit(command: CommandLayer, axis: Vector3, submit: Callable, api) -> void:
	var candidates: Array[Vehicle] = []
	var team: int = command.team
	submit.call(_capture_vehicle.bind(candidates))
	command._refresh_ghost()
	if command.build_mode:
		return
	var matches: Array[Vehicle] = []
	for candidate in candidates:
		if is_instance_valid(candidate) and candidate.team == team and candidate.radar != null:
			matches.append(candidate)
	if matches.size() != 1:
		api.log_error("Radar order expected one new truck, found %d" % matches.size())
		return
	queue_deployment(matches[0], axis)

func queue_deployment(truck: Vehicle, axis: Vector3) -> void:
	var target := atan2(-axis.x, -axis.z)
	_orders.append({"truck": truck, "target": target})

func update() -> void:
	if _orders.is_empty():
		return
	for index in range(_orders.size() - 1, -1, -1):
		var order := _orders[index]
		if not is_instance_valid(order.truck):
			_orders.remove_at(index)
			continue
		var truck: Vehicle = order.truck
		if not truck.is_inside_tree() or truck.dead or truck.radar == null:
			_orders.remove_at(index)
			continue
		match truck.radar.state:
			RadarTruck.State.ARRIVING:
				if not order.has("start"):
					continue
			RadarTruck.State.SETTING_UP:
				if not order.has("start"):
					order.start = truck.global_rotation.y
				var progress: float = truck.radar.setup_fraction()
				truck.global_rotation.y = lerp_angle(order.start, order.target, smoothstep(0.0, 0.35, progress))
				continue
			RadarTruck.State.DEPLOYED:
				truck.global_rotation.y = order.target
		_orders.remove_at(index)

func move_selected(c: CommandLayer) -> bool:
	if not is_instance_valid(c.selected_radar) or c.build_mode or c.spectating or c.out_watching:
		return false
	if c.game == null or c.trench == null or c.net_mouse != null or c.net_says != null or Net.puppet():
		return false
	if c.squad_held or not c.selected_men.is_empty() or not c.selected_vehicles.is_empty():
		return false
	if c._placing != CommandLayer.Placing.NONE or c._picking != null or c._aiming != null or not c._dropping.is_empty():
		return false
	if c._strike or c._nuke or c._drone_aim or (c._sf_aim != null and c._sf_aim.active):
		return false
	if (c.tos_plan != null and c.tos_plan.is_open()) or (c.direct_plan != null and c.direct_plan.is_open()):
		return false
	if c.mount_top_tool != null and c.mount_top_tool.is_open():
		return false
	var truck: Vehicle = c.selected_radar
	if truck.team != c.team or truck.dead or truck.radar == null or not truck.radar.deployed():
		return false
	var ground: Vector3 = c._ground_under_mouse()
	if not ground.is_finite():
		return true
	var destination := Vector3(ground.x, 0.0, ground.z)
	truck.order_to(destination)
	if truck.radar.state in [RadarTruck.State.PACKING, RadarTruck.State.MOVING]:
		c.selected_radar = null
	return true
