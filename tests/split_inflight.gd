# Include inflight helpers
var trip_api
var trip_deliveries := 0

func split_setup(api) -> bool:
	trip_api = api
	api.register_battle_action("inflight_start", _start_trip)
	return api.where() == "battle"

func _trip_path(key: String) -> String:
	return "user://inflight-" + key

func _trip_report(key: String, value: Dictionary) -> void:
	var path := _trip_path(key)
	var stream := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	stream.store_var(value)
	stream.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		push_error("Could not publish in-flight " + key)

# Battle simulation and window rendering advance at different rates.
func _wait_trip(key: String, timeout_ms := 90000) -> Dictionary:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while Time.get_ticks_msec() < deadline:
		if FileAccess.file_exists(_trip_path(key)):
			return FileAccess.open(_trip_path(key), FileAccess.READ).get_var()
		await wait_frames(1)
	return {}

func _trip_count_delivery(f: Fob, _value: float, base: Fob) -> void:
	if f == base:
		trip_deliveries += 1

func _trip_distance(at: Vector3, path: PackedVector3Array) -> float:
	var pt := Vector2(at.x, at.z)
	var distance := INF
	for i in range(1, path.size()):
		var a := Vector2(path[i - 1].x, path[i - 1].z)
		var b := Vector2(path[i].x, path[i].z)
		distance = minf(distance, pt.distance_to(Geometry2D.get_closest_point_to_segment(pt, a, b)))
	return distance

func _start_trip(_request: Dictionary) -> void:
	g = trip_api.get_game()
	var net: SupplyNet = g.supply
	var f := inflight_house(net, g.command.team, false)
	if f != null and not f.built:
		var cells: Array = [f.site_cell]
		g.trench.works[f.site_cell].done = true
		NetWorks.root(g, g.trench.finish_works.bind(cells), [NetWorks.Ev.DONE, cells])
	if f == null or not f.built or f.house == null or not net.is_live(f):
		_trip_report("base", {"id": 0})
		return
	_trip_report("base", {"id": g.net_game.id_of(f)})
	net.delivered.connect(_trip_count_delivery.bind(f))
	var runs: Array = net._runs.get(f.get_instance_id(), [])
	if runs.is_empty():
		_trip_report("inbound", {"error": "No native house supply run"})
		return
	var run: Dictionary = runs[0]
	var stand := f.delivery_point()
	var gate: Vector3 = net.gates[f.team]
	var entry_path := net.haul_path(f)
	var edits: Array[Dictionary] = []
	var truck_id := 0
	var instance := 0
	var phase := -1
	var leg_start := Vector3.ZERO
	var commit_at := Vector3.ZERO
	var last := Vector3.INF
	var live_path := entry_path
	var leg_path := PackedVector3Array()
	var previous_path := PackedVector3Array()
	var leg_reported := false
	var return_uses_edit := false
	var problem := "Timed out before truck recycling"
	for frame in 10800:
		var truck: Vehicle = run.get("truck")
		if instance != 0 and truck == null and run.state == SupplyNet.Run.WAITING:
			problem = ""
			break
		if is_instance_valid(truck):
			if instance != 0 and (instance != truck.get_instance_id() or truck.dead or run.get("stranded", false)):
				problem = "Truck switched, died or was stranded during the native run"
				break
			instance = truck.get_instance_id()
			var id: int = g.net_game.id_of(truck)
			if truck_id != 0 and id != truck_id:
				problem = "Battle truck network ID changed"
				break
			truck_id = id
			last = truck.global_position
			if run.state != phase:
				phase = run.state
				leg_path = truck._route.duplicate()
				leg_start = last
				leg_reported = false
				if phase == SupplyNet.Run.RETURNING:
					# The native return can add local door points. Check for a detour point in the
					# actual return route that does not belong to the original inbound geometry.
					for point in leg_path:
						if _trip_distance(point, live_path) < 0.5 and _trip_distance(point, entry_path) > 8.0:
							return_uses_edit = true
							break
			if not leg_reported and truck_id > 0 and truck.railed and absf(truck._speed) > 0.5:
				var gap := inflight_distance(last, stand)
				if ((phase == SupplyNet.Run.INBOUND and gap > 105.0 and gap < 175.0)
						or (phase == SupplyNet.Run.RETURNING and gap > 35.0 and gap < 130.0)):
					leg_reported = true
					var key := "inbound" if phase == SupplyNet.Run.INBOUND else "returning"
					_trip_report(key, {"id": truck_id, "at": last, "route": leg_path})
			var haul := net.haul_path(f)
			if haul != live_path:
				live_path = haul
				commit_at = last
				var network = net._bf_route_network
				leg_path = previous_path.duplicate()
				edits.append({"phase": phase, "haul": haul, "points": network.current(f).points,
					"stamp": network.split_stamp(f), "retained": truck._route == leg_path,
					"route_hash": hash(leg_path), "before_m": inflight_distance(leg_start, last),
					"advance_m": 0.0, "near_active_m": 0.0, "new_gap_m": 0.0, "first_change": {}})
				_trip_report("edit-" + str(edits.size()), edits.back())
			if not edits.is_empty() and edits.back().phase == phase:
				var edit: Dictionary = edits.back()
				if truck._route != leg_path and edit.first_change.is_empty():
					edit.first_change = {"after_m": inflight_distance(commit_at, last),
						"stand_m": inflight_distance(stand, last), "gate_m": inflight_distance(gate, last),
						"path_sizes": [leg_path.size(), truck._route.size()],
						"railed": truck.railed, "off_run": truck.off_run}
				edit.advance_m = maxf(edit.advance_m, inflight_distance(commit_at, last))
				var new_gap := _trip_distance(last, live_path)
				if new_gap > edit.new_gap_m:
					edit.new_gap_m = new_gap
					edit.near_active_m = _trip_distance(last, leg_path)
			previous_path = truck._route.duplicate()
		await wait_frames(1)
	# Give the native despawn a few frames to settle after the run releases its truck.
	for frame in 180:
		if not is_instance_valid(g.net_game.obj(truck_id)):
			break
		await wait_frames(1)
	_trip_report("end", {"error": problem, "edits": edits, "id": truck_id, "deliveries": trip_deliveries,
		"return_uses_edit": return_uses_edit, "gate_m": inflight_distance(last, gate),
		"recycled": not is_instance_valid(g.net_game.obj(truck_id))})

func _trip_edit(f: Fob, leg: Dictionary, step: int) -> Dictionary:
	var truck_id: int = leg.id
	var ghost: Vehicle
	for frame in 540:
		ghost = g.net_game.obj(truck_id) as Vehicle
		if is_instance_valid(ghost) and inflight_distance(ghost.global_position, leg.at) < 35.0:
			break
		await wait_frames(1)
	if not is_instance_valid(ghost) or inflight_distance(ghost.global_position, leg.at) >= 35.0:
		return {"error": "Window truck did not approach the battle sample on leg %d" % step}
	var window_start := ghost.global_position
	var net: SupplyNet = g.supply
	var network = net._bf_route_network
	var current: Dictionary = network.current(f)
	var channel = g.command._bf_placement._split_routes
	var candidate: Dictionary
	if step == 1:
		candidate = inflight_detour(network, f, current, Vector2(leg.at.x, leg.at.z))
	else:
		candidate = network.preview(f, PackedVector2Array())
	if candidate.is_empty() or candidate.path == current.path or not network.apply(f, candidate):
		return {"error": "Could not submit geometry-changing detour on leg %d" % step}
	var seq: int = channel._waiting_seq
	if seq <= 0:
		return {"error": "Window did not wait for a native battle round trip"}
	var movement := 0.0
	var applied_frame := -1
	for frame in 540:
		if is_instance_valid(ghost):
			movement = maxf(movement, inflight_distance(window_start, ghost.global_position))
		if channel._waiting_seq == 0 and applied_frame < 0:
			applied_frame = frame
		if movement > 3.0 and applied_frame >= 0:
			break
		await wait_frames(1)
	var result := await _wait_trip("edit-" + str(step))
	if (result.is_empty() or channel._waiting_seq != 0 or net.get_meta("bp_route_last_applied", 0) != seq
			or result.haul != net.haul_path(f) or result.stamp != network.split_stamp(f)
			or result.points != network.current(f).points or result.points != candidate.points
			or movement <= 3.0):
		return {"error": "Leg %d: no converged route/feedback and moving window truck; seq=%s wait=%s moved=%s" %
			[step, seq, channel._waiting_seq, movement]}
	print("PROBE split inflight window leg=", step, " seq=", seq, " ack_frames=", applied_frame,
		" truck=", truck_id, " battle_sample_gap_m=", inflight_distance(window_start, leg.at),
		" advance_m=", movement, " haul_points=", result.haul.size(), " stamp_equal=true")
	return result

func probe() -> String:
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	if trip_api.where() != "window" or not trip_api.in_battle("inflight_start", {}):
		return "Could not start split house logistics fixture"
	var base := await _wait_trip("base")
	if base.get("id", 0) <= 0:
		return "No valid house FOB ID in the battle fixture"
	var f: Fob
	for frame in 600:
		f = g.net_game.obj(base.id) as Fob
		if is_instance_valid(f) and f.built and f.house != null and g.supply.is_live(f):
			break
		await wait_frames(1)
	if not is_instance_valid(f) or not f.built or f.house == null or not g.supply.is_live(f):
		return "Battle house FOB did not replay"
	var inbound := await _wait_trip("inbound")
	if inbound.get("id", 0) <= 0:
		return "Missing moving inbound supply truck: %s" % inbound
	var added := await _trip_edit(f, inbound, 1)
	if added.has("error"):
		return added.error
	var returning := await _wait_trip("returning")
	if returning.get("id", 0) != inbound.id:
		return "The inbound truck did not return with the same nonzero ID"
	var restored := await _trip_edit(f, returning, 2)
	if restored.has("error"):
		return restored.error
	var end := await _wait_trip("end", 150000)
	if end.is_empty() or end.error != "" or end.edits.size() != 2:
		return "Battle trip incomplete: %s (commits=%d gate_m=%s)" % [
			end.get("error", "no report"), end.get("edits", []).size(), end.get("gate_m")]
	for i in 2:
		var edit: Dictionary = end.edits[i]
		print("PROBE split inflight battle leg=", edit.phase, " route_hash=", edit.route_hash,
			" retained=", edit.retained, " before_m=", edit.before_m, " after_m=", edit.advance_m,
			" active_path_gap_m=", edit.near_active_m, " new_path_gap_m=", edit.new_gap_m,
			" first_active_path_change=", edit.first_change)
		var expected_phase := SupplyNet.Run.INBOUND if i == 0 else SupplyNet.Run.RETURNING
		if edit.phase != expected_phase or not edit.retained or edit.advance_m < 6.0 or edit.new_gap_m < 8.0 or edit.near_active_m > 5.0:
			return "Battle did not continue on its active leg after commit %d" % (i + 1)
	var retire_frames := 0
	while retire_frames < 600 and is_instance_valid(g.net_game.obj(inbound.id)):
		retire_frames += 1
		await wait_frames(1)
	var window_recycled := not is_instance_valid(g.net_game.obj(inbound.id))
	print("PROBE split inflight completed truck=", end.id, " deliveries=", end.deliveries,
		" return_used_detour=", end.return_uses_edit, " gate_m=", end.gate_m,
		" battle_recycled=", end.recycled, " window_recycled=", window_recycled,
		" window_retire_wait_frames=", retire_frames)
	if (end.id != inbound.id or end.deliveries != 1 or not end.return_uses_edit
			or end.gate_m > 25.0 or not end.recycled or not window_recycled):
		return "Same-truck delivery, rerouted turnaround or recycling check failed"
	return ""
