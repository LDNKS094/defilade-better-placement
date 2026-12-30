func join_rejoin_slot(route: Dictionary, at: Vector2, shared: bool) -> int:
	var points: PackedVector2Array = route.get("points", PackedVector2Array())
	var indices: PackedInt32Array = route.get("shared_indices", PackedInt32Array())
	for i in points.size():
		if points[i].distance_to(at) <= JOIN_TEST_EPSILON and indices.has(i) == shared:
			return i
	return -1


func join_rejoin_routes(network, net: SupplyNet, incoming: Fob, host: Fob, upstream: Fob, at: Vector2) -> bool:
	var route: Dictionary = network.current(incoming)
	var target: Dictionary = network.current(host)
	var link: Dictionary = net.links[incoming.get_instance_id()]
	return (route.get("join_owner") == host and link.get("to") == upstream
			and net.links[host.get_instance_id()].get("to") == upstream
			and join_rejoin_slot(route, at, true) >= 0 and join_rejoin_slot(target, at, true) >= 0
			and net.haul_path(incoming) == route.path and net.haul_path(host) == target.path
			and join_tail_matches(route, target.roads, at))


func join_rejoin_preview(network, incoming: Fob, host: Fob, x: Vector2) -> Dictionary:
	var source: Dictionary = network.current(incoming)
	var target: Dictionary = network.current(host)
	var source_end := join_waypoint_segment(network, source, join_rejoin_slot(source, x, true))
	var target_end := join_waypoint_segment(network, target, join_rejoin_slot(target, x, true))
	if source_end < 0 or target_end < 0 or not network.can_snap_join(incoming, host, source_end):
		return {}
	# Both segment indices come from the incoming legs before the original split.
	for segment in range(target_end, -1, -1):
		var road: TownPlan.Road = target.roads[segment]
		if road.a.distance_to(road.b) < 2.0:
			continue
		var y: Vector2 = road.a.lerp(road.b, 0.5)
		if y.distance_to(x) < 2.0:
			continue
		var candidate: Dictionary = network.preview_join(incoming, PackedVector2Array([y]), 0, host, y, segment, source_end)
		if not candidate.is_empty():
			return {"at": y, "candidate": candidate, "side": (road.b - road.a).normalized().orthogonal()}
	return {}


func join_rejoin_move(shared, network, net: SupplyNet, source: Fob, at: Vector2, side: Vector2,
		fobs: Array[Fob]) -> Vector2:
	var view: Dictionary = shared.current(source)
	var slot := join_rejoin_slot(view, at, true)
	if slot < 0:
		return Vector2.INF
	var before := join_dependency_state(network, net, fobs)
	for offset: float in [3.0, -3.0, 6.0, -6.0, 10.0, -10.0]:
		var moved := at + side * offset
		var candidate: Dictionary = shared.preview_move(source, view, slot, moved)
		if before != join_dependency_state(network, net, fobs):
			return Vector2.INF
		if not candidate.is_empty():
			return moved if shared.apply(source, candidate) else Vector2.INF
	return Vector2.INF


# Drag the private leg onto the displayed common tail, including the case
# where the selected FOB currently owns that tail.
func join_migrate_preview(network, incoming: Fob, peer: Fob, x: Vector2) -> Dictionary:
	var editor = g.command._bf_placement._route_editor
	var view: Dictionary = editor.shared.current(incoming)
	var route: Dictionary = network.current(peer)
	var start := join_waypoint_segment(network, route, join_rejoin_slot(route, x, true)) + 1
	var camera: Camera3D = g.command.get_viewport().get_camera_3d()
	var saved := [editor._fob, editor._current, editor._join_from_segment, editor._snap, editor._insert, editor._drag_index]
	editor._fob = incoming
	editor._current = view
	editor._join_from_segment = 0
	editor._snap = true
	editor._insert = true
	editor._drag_index = 0
	var result := {}
	# Hitting X itself cannot establish a second join. Do not insert an
	# ordinary waypoint even when the drag offset points to open ground.
	var junction: Vector3 = editor._road_world(view.roads[view.shared_from].a)
	g.look_at_ground(junction)
	g._apply_camera()
	camera.force_update_transform()
	var refused: Dictionary = editor._drag_candidate(camera, camera.unproject_position(junction), x)
	for i in range(start, route.roads.size()):
		if not refused.is_empty():
			break
		var road: TownPlan.Road = route.roads[i]
		if road.a.distance_to(road.b) < 2.0:
			continue
		var mid: Vector2 = road.a.lerp(road.b, 0.5)
		if mid.distance_to(x) < 4.0:
			continue
		var world: Vector3 = editor._road_world(mid)
		g.look_at_ground(world)
		g._apply_camera()
		camera.force_update_transform()
		var preview: Dictionary = editor._drag_candidate(camera, camera.unproject_position(world), mid)
		var candidate: Dictionary = preview.get("_root_candidate", {})
		if candidate.is_empty() or preview.get("join_owner") != peer:
			continue
		var y: Vector2 = candidate.points[-1]
		if y.distance_to(mid) > 0.05:
			continue
		var expected := join_road_shape(route.roads)
		var second: Array = expected[i].duplicate()
		expected[i][1] = y
		second[0] = y
		expected.insert(i + 1, second)
		result = {"at": y, "candidate": candidate, "shape": expected}
		break
	editor._fob = saved[0]
	editor._current = saved[1]
	editor._join_from_segment = saved[2]
	editor._snap = saved[3]
	editor._insert = saved[4]
	editor._drag_index = saved[5]
	return result


func join_migrated(network, net: SupplyNet, incoming: Fob, peer: Fob, a: Fob, x: Vector2, moved: Dictionary) -> bool:
	var current: Dictionary = network.current(incoming)
	return (join_rejoin_routes(network, net, incoming, peer, a, moved.at)
			and not current.points.has(x) and current.points[-1] == moved.at
			and join_road_shape(network.current(peer).roads) == moved.shape)


func join_rejoin_matrix(network, shared, net: SupplyNet, a: Fob, b: Fob, c: Fob, d: Fob,
		fobs: Array[Fob]) -> String:
	var empty := PackedVector2Array()
	for scenario: String in ["same direction", "reverse", "same direction with third branch", "reverse with third branch",
			"tail", "reverse tail", "tail with third branch", "reverse tail with third branch", "nested tail"]:
		for branch: Fob in [d, b, c]:
			if not join_reselect(network, net, branch, a, fobs):
				return "%s rejoin: could not reset the independent routes to A" % scenario
		var old_host: Dictionary = network.current(c)
		var third: Fob = d if scenario.ends_with("third branch") else null
		var start := int(old_host.editable_count * 0.5)
		var initial := join_preview_midway(network, b, c, old_host.roads, empty, third, start)
		if initial.is_empty() or not network.apply(b, initial.candidate):
			return "%s rejoin: could not make the initial two-branch Y" % scenario
		var x: Vector2 = initial.at
		# The old branch feeds A through C's tail, and C feeds A directly.
		if not join_rejoin_routes(network, net, b, c, a, x):
			return "%s rejoin: the initial Y did not share an installed tail" % scenario
		if third != null:
			var host: Dictionary = network.current(c)
			var segment := join_waypoint_segment(network, host, join_rejoin_slot(host, x, true))
			var same_anchor: Dictionary = network.preview_join(d, PackedVector2Array([x]), 0, c, x, segment)
			if same_anchor.is_empty() or not network.apply(d, same_anchor) or not join_rejoin_routes(network, net, d, c, a, x):
				return "Third branch could not join the original X"

		var reverse := scenario.begins_with("reverse")
		var incoming := c if reverse else b
		var host := b if reverse else c
		var before := join_dependency_state(network, net, fobs)
		if scenario == "nested tail":
			var branch: Dictionary = network.current(b)
			var nested := join_preview_midway(network, d, b, branch.roads.slice(0, branch.editable_count))
			if nested.is_empty() or not network.apply(d, nested.candidate):
				return "Could not prepare nested trunk migration"
			var intermediate: Dictionary = network.current(b)
			var original := join_road_shape(intermediate.roads.slice(0, intermediate.editable_count))
			before = join_dependency_state(network, net, fobs)
			var transfer := join_migrate_preview(network, d, c, x)
			if (transfer.is_empty() or before != join_dependency_state(network, net, fobs)
					or not network.apply(d, transfer.candidate)):
				return "Could not move D's merge from B to C's shared tail"
			var after: Dictionary = network.current(b)
			if (not join_migrated(network, net, d, c, a, nested.at, transfer)
					or join_rejoin_slot(after, nested.at, false) < 0 or after.get("join_owner") != c
					or not join_tail_matches(after, network.current(c).roads, x)
					or original != join_road_shape(after.roads.slice(0, after.editable_count))):
				return "Moving D changed the intermediate branch or left a stale tail"
			continue
		if "tail" in scenario:
			var third_shape := []
			if third != null:
				var prior: Dictionary = network.current(third)
				third_shape = join_road_shape(prior.roads.slice(0, prior.editable_count))
			var moved := join_migrate_preview(network, incoming, host, x)
			if moved.is_empty() or before != join_dependency_state(network, net, fobs):
				return "%s: missing or mutating trunk preview" % scenario
			if not network.apply(incoming, moved.candidate) or not join_migrated(network, net, incoming, host, a, x, moved):
				return "%s: migrated junction changed peer geometry or retained X" % scenario
			if third != null:
				var other: Dictionary = network.current(third)
				if (not join_rejoin_routes(network, net, third, host, a, x)
						or third_shape != join_road_shape(other.roads.slice(0, other.editable_count))):
					return "%s: third branch changed or lost X" % scenario
			print("PROBE migration ", scenario, " X=", x, " Y=", moved.at)
			continue
		var rejoined := join_rejoin_preview(network, incoming, host, x)
		if before != join_dependency_state(network, net, fobs):
			return "%s rejoin: preview changed the installed routes" % scenario
		if rejoined.is_empty():
			return "%s rejoin: no preview to the other incoming branch" % scenario
		var y: Vector2 = rejoined.at
		if y.distance_to(x) <= JOIN_TEST_EPSILON or not network.apply(incoming, rejoined.candidate):
			return "%s rejoin: could not commit a separate Y" % scenario
		for step: int in 3:
			if not join_rejoin_routes(network, net, incoming, host, a, y):
				return "%s rejoin: Y is not shared on both installed routes" % scenario
			if third == null:
				for branch: Fob in [b, c]:
					var view: Dictionary = shared.current(branch)
					if join_rejoin_slot(view, x, false) < 0 or not join_path_contains(view.path, x):
						return "%s rejoin: X did not survive as an ordinary waypoint" % scenario
			elif not join_rejoin_routes(network, net, d, host, a, x):
				return "Editing the new Y disturbed the third branch's original join at X"
			if step == 2:
				break
			var source := incoming if step == 0 else host
			var moved := join_rejoin_move(shared, network, net, source, y, rejoined.side, fobs)
			if not moved.is_finite():
				return "%s rejoin: could not move Y from %s" % [scenario, source.name]
			for branch: Fob in [incoming, host]:
				var view: Dictionary = shared.current(branch)
				if join_rejoin_slot(view, y, true) >= 0 or join_rejoin_slot(view, moved, true) < 0:
					return "%s rejoin: a move of Y did not propagate to both editors" % scenario
			y = moved
	print("PROBE join Y rejoin both directions, both editors and third branch passed")
	return ""
