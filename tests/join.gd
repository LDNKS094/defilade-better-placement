const JOIN_TEST_EPSILON := 0.05

# Include join_rejoin.gd


func join_build(bp, net: SupplyNet, at: Vector3) -> Fob:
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


func join_road_shape(roads: Array) -> Array:
	var shape := []
	for road: TownPlan.Road in roads:
		shape.append([road.a, road.b, road.width, road.kind, road.link])
	return shape


func join_snapshot(network, net: SupplyNet, f: Fob) -> Array:
	var link: Dictionary = net.links.get(f.get_instance_id(), {}).duplicate(true)
	link["roads"] = join_road_shape(link.get("roads", []))
	var current: Dictionary = network.current(f).duplicate()
	current["roads"] = join_road_shape(current.get("roads", []))
	return [link, current, network.is_manual(f), net.haul_path(f)]


func join_path_contains(path: PackedVector3Array, point: Vector2) -> bool:
	return join_path_distance(path, point) < JOIN_TEST_EPSILON


func join_path_distance(path: PackedVector3Array, point: Vector2) -> float:
	var distance := INF
	for i in range(1, path.size()):
		var a := Vector2(path[i - 1].x, path[i - 1].z)
		var b := Vector2(path[i].x, path[i].z)
		var nearest := Geometry2D.get_closest_point_to_segment(point, a, b)
		distance = minf(distance, nearest.distance_to(point))
	return distance


func join_path_length(path: PackedVector3Array) -> float:
	var length := 0.0
	for i in range(1, path.size()):
		length += path[i - 1].distance_to(path[i])
	return length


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
		var start: Vector2 = Geometry2D.get_closest_point_to_segment(at, source.a, source.b) if i == count else source.a
		if road.a.distance_to(start) >= JOIN_TEST_EPSILON or road.b.distance_to(source.b) >= JOIN_TEST_EPSILON:
			return false
	return true


func join_covered_tail(route: Dictionary) -> PackedVector2Array:
	var samples := PackedVector2Array()
	var tail: Array = route.roads.slice(route.editable_count)
	for road: TownPlan.Road in tail:
		for t: float in [0.25, 0.5, 0.75]:
			var p := road.a.lerp(road.b, t)
			if g.arena.way.covers(p, 0.0):
				samples.append(p)
	return samples


func join_check_clearance(samples: PackedVector2Array, route: Dictionary, stage: String) -> String:
	var retained := 0
	var tail: Array = route.roads.slice(route.editable_count)
	for p in samples:
		for road: TownPlan.Road in tail:
			var nearest := Geometry2D.get_closest_point_to_segment(p, road.a, road.b)
			if nearest.distance_to(p) > JOIN_TEST_EPSILON:
				continue
			if not g.arena.way.covers(p, 0.0):
				return "%s lost shared road clearance at %s" % [stage, p]
			retained += 1
			break
	return "%s has no retained shared clearance samples" % stage if retained == 0 else ""


func join_preview_midway(network, f: Fob, owner: Fob, roads: Array,
		prefix: PackedVector2Array = PackedVector2Array(), peer: Fob = null, first_segment := 0) -> Dictionary:
	for segment in range(first_segment, roads.size()):
		var road: TownPlan.Road = roads[segment]
		if road.a.distance_to(road.b) < 2.0:
			continue
		for weight: float in [0.5, 0.25, 0.75]:
			var at: Vector2 = road.a.lerp(road.b, weight)
			var points := prefix.duplicate()
			points.append(at)
			var candidate: Dictionary = network.preview_join(f, points, prefix.size(), owner, at, segment)
			if candidate.is_empty():
				continue
			if peer != null and network.preview_join(peer, PackedVector2Array([at]), 0,
					owner, at, segment).is_empty():
				continue
			return {"at": at, "candidate": candidate, "side": (road.b - road.a).normalized().orthogonal()}
	return {}


func join_shared_index(route: Dictionary, at: Vector2) -> int:
	var indices = route.get("shared_indices")
	if not indices is PackedInt32Array or indices.size() != 1:
		return -1
	var points: PackedVector2Array = route.points
	var index: int = indices[0]
	if index < 0 or index >= points.size():
		return -1
	return index if points[index].distance_to(at) <= JOIN_TEST_EPSILON else -1


func join_waypoint_segment(network, route: Dictionary, index: int) -> int:
	var ends: PackedInt32Array = network.waypoint_ends(route.roads, route.points, route.editable_count,
		route.shared_indices, is_instance_valid(route.get("join_owner")))
	return ends[index] if index >= 0 and index < ends.size() else -1


func join_shared_route(route: Dictionary, at: Vector2, ordinary: PackedVector2Array) -> bool:
	var index := join_shared_index(route, at)
	if index < 0:
		return false
	var points: PackedVector2Array = route.points.duplicate()
	var junction: Vector2 = points[index]
	points.remove_at(index)
	return points == ordinary and join_path_contains(route.path, junction)


func join_detached(network, net: SupplyNet, f: Fob, to, points: PackedVector2Array) -> bool:
	var route: Dictionary = network.current(f)
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	return (route.get("join_owner") == null and route.get("points") == points
			and route.get("shared_indices") == PackedInt32Array()
			and link.get("to") == to and not link.has("spur") and network.is_manual(f)
			and net.haul_path(f).size() >= 2 and net.haul_path(f) == route.get("path"))


func join_world(network, net: SupplyNet, fobs: Array[Fob]) -> Array:
	var state := []
	for f in fobs:
		state.append(join_snapshot(network, net, f))
	return state


func join_point_preview(network, f: Fob, roads: Array, points: PackedVector2Array,
		index: int) -> Dictionary:
	for road: TownPlan.Road in roads:
		if road.a.distance_to(road.b) < 2.0:
			continue
		var at: Vector2 = road.a.lerp(road.b, 0.5)
		var edited := points.duplicate()
		edited.insert(index, at)
		var candidate: Dictionary = network.preview(f, edited)
		if not candidate.is_empty():
			return candidate
	return {}


func join_move_preview(network, source: Fob, index: int, at: Vector2, side: Vector2) -> Dictionary:
	for offset: float in [8.0, -8.0, 16.0, -16.0, 24.0, -24.0]:
		var moved := at + side * offset
		var candidate: Dictionary = network.preview_move(source, index, moved)
		if not candidate.is_empty():
			return {"at": moved, "candidate": candidate}
	return {}


func join_matches(network, net: SupplyNet, f: Fob, owner: Fob, at: Vector2,
		ordinary: PackedVector2Array) -> bool:
	var route: Dictionary = network.current(f)
	var owner_route: Dictionary = network.current(owner)
	var branch_index := join_shared_index(route, at)
	var owner_index := join_shared_index(owner_route, at)
	if branch_index < 0 or owner_index < 0:
		return false
	var junction: Vector2 = route.points[branch_index]
	var link: Dictionary = net.links[f.get_instance_id()]
	return (junction == owner_route.points[owner_index] and link.get("spur") == junction
			and route.get("join_owner") == owner and join_shared_route(route, at, ordinary)
			and net.haul_path(f) == route.path and join_tail_matches(route, owner_route.roads, junction)
			and link.get("to") == net.links[owner.get_instance_id()].get("to"))


func join_blue_tail_matches(branch: Dictionary, host: Dictionary, at: Vector2) -> bool:
	var branch_start: int = branch.get("shared_from", -1)
	var host_start: int = host.get("shared_from", -1)
	var branch_count: int = branch.get("editable_count", 0)
	var host_count: int = host.get("editable_count", 0)
	if (branch_start < 0 or branch_start >= branch_count or branch_count > branch.roads.size()
			or host_start < 0 or host_start >= host_count or host_count > host.roads.size()
			or branch_count - branch_start != host_count - host_start):
		return false
	var first: TownPlan.Road = branch.roads[branch_start]
	if first.a.distance_to(at) > JOIN_TEST_EPSILON:
		return false
	for i in range(branch_count - branch_start):
		var a: TownPlan.Road = branch.roads[branch_start + i]
		var b: TownPlan.Road = host.roads[host_start + i]
		if a.a.distance_to(b.a) > JOIN_TEST_EPSILON or a.b.distance_to(b.b) > JOIN_TEST_EPSILON:
			return false
	return true


func join_pointer(c: CommandLayer, at: Vector2, button: MouseButton = MOUSE_BUTTON_NONE,
		pressed := false, mask := 0) -> void:
	c.stage_pointer = at
	var event: InputEventMouse
	if button == MOUSE_BUTTON_NONE:
		event = InputEventMouseMotion.new()
	else:
		var click := InputEventMouseButton.new()
		click.button_index = button
		click.pressed = pressed
		event = click
	event.position = at
	event.global_position = at
	event.button_mask = mask as MouseButtonMask
	c.get_viewport().push_input(event, true)


func join_mouse_drag(editor, network, net: SupplyNet, branch: Fob, host: Fob) -> String:
	var c: CommandLayer = editor.command
	var viewport := c.get_viewport()
	var camera := viewport.get_camera_3d()
	if camera == null:
		return "Mouse join needs the active game camera"
	var playfield := viewport.get_visible_rect().grow(-40.0)
	for attempt in 51:
		join_pointer(c, playfield.get_center())
		if not g._noinput and viewport.gui_get_hovered_control() == null:
			break
		if attempt == 50:
			return "Mouse join input is blocked by the loading overlay or GUI"
		await wait_frames(6)
	if g._intro_t >= 0:
		g._end_intro()
	c.selected_fob = branch
	await wait_frames(2)
	var route: Dictionary = editor.shared.current(branch)
	var host_route: Dictionary = editor.shared.current(host)
	if route.is_empty() or host_route.is_empty():
		return "Mouse join needs two live routes"
	var both: Array[Fob] = [branch, host]
	var before := join_world(network, net, both)
	var empty := PackedVector2Array()
	for segment in host_route.editable_count:
		var road: TownPlan.Road = host_route.roads[segment]
		if road.a.distance_to(road.b) < 2.0:
			continue
		var at: Vector2 = road.a.lerp(road.b, 0.5)
		if network.preview_join(branch, PackedVector2Array([at]), 0, host, at, segment).is_empty():
			continue
		var target: Vector3 = editor._road_world(at)
		g.look_at_ground(target)
		g._apply_camera()
		camera.force_update_transform()
		await wait_frames(2)
		var finish := camera.unproject_position(target)
		if camera.is_position_behind(target) or not playfield.has_point(finish):
			continue
		join_pointer(c, finish)
		if viewport.gui_get_hovered_control() != null:
			continue
		for source: TownPlan.Road in route.roads.slice(0, route.local_count):
			var origin: Vector3 = editor._road_world(source.a.lerp(source.b, 0.5))
			var start := camera.unproject_position(origin)
			if (camera.is_position_behind(origin) or not playfield.has_point(start)
					or start.distance_to(finish) <= editor.JOIN_SNAP_RADIUS):
				continue
			join_pointer(c, start)
			if viewport.gui_get_hovered_control() != null:
				continue
			c.selected_fob = branch
			join_pointer(c, start, MOUSE_BUTTON_LEFT, true, MOUSE_BUTTON_MASK_LEFT)
			if editor._fob != branch or editor._drag_index < 0 or not editor._insert or not editor._snap:
				editor.cancel()
				join_pointer(c, start, MOUSE_BUTTON_LEFT)
				continue
			join_pointer(c, finish, MOUSE_BUTTON_NONE, false, MOUSE_BUTTON_MASK_LEFT)
			await wait_frames(2)
			var candidate: Dictionary = editor._candidate
			if (candidate.get("join_owner") != host or not join_shared_route(candidate, at, empty)):
				editor.cancel()
				join_pointer(c, finish, MOUSE_BUTTON_LEFT)
				continue
			if join_world(network, net, both) != before:
				editor.cancel()
				join_pointer(c, finish, MOUSE_BUTTON_LEFT)
				return "Mouse join preview changed an installed route"
			join_pointer(c, finish, MOUSE_BUTTON_LEFT)
			var joined: Dictionary = editor.shared.current(branch)
			if (not join_matches(network, net, branch, host, at, empty)
					or not join_blue_tail_matches(joined, editor.shared.current(host), at)
					or join_road_shape(joined.roads) != join_road_shape(candidate.roads)):
				return "Mouse join release did not install the previewed host and shared road segments"
			c.selected_fob = null
			print("PROBE join mouse drag committed the shared host and road segments")
			return ""
	return "No mouse drag produced a join at the projected host segment"


func join_edit_blue_tail(shared, network, net: SupplyNet, branch: Fob, host: Fob, at: Vector2) -> String:
	var branch_route: Dictionary = shared.current(branch)
	var host_route: Dictionary = shared.current(host)
	if not join_blue_tail_matches(branch_route, host_route, at):
		return "Branch and host must expose the same editable blue tail from the junction"
	var branch_points: PackedVector2Array = network.current(branch).points
	var host_points: PackedVector2Array = network.current(host).points
	var host_path: PackedVector3Array = host_route.path
	var branch_path: PackedVector3Array = branch_route.path
	var baseline_length := join_path_length(host_path)
	var start: int = host_route.shared_from
	var end: int = host_route.editable_count
	var segment := start + int((end - start) * 0.45)
	var road: TownPlan.Road = host_route.roads[segment]
	var inserted: Vector2 = road.a.lerp(road.b, 0.5)
	var ends: PackedInt32Array = host_route._waypoint_ends
	if ends.size() != host_points.size():
		return "Could not match host waypoints to the common tail"
	var host_index := 0
	while host_index < ends.size() and ends[host_index] < segment:
		host_index += 1
	var host_start: int = branch_route.get("_host_start", -1)
	if host_start < 0 or host_index < host_start:
		return "The test waypoint is outside the common editable tail"
	var branch_index := int(branch_route.local_size) + host_index - host_start
	var candidate: Dictionary = shared.preview_insert(branch, branch_route, branch_index, inserted)
	if candidate.is_empty() or not shared.apply(branch, candidate):
		return "Could not insert a regular waypoint on the blue tail from the branch"
	var moved := inserted
	var detour_length := 0.0
	var baseline_distance := 0.0
	var side: Vector2 = (road.b - road.a).normalized().orthogonal()
	for action: String in ["insert", "move", "delete"]:
		if action == "move":
			candidate = {}
			for offset: float in [55.0, -55.0, 42.0, -42.0, 68.0, -68.0]:
				moved = inserted + side * offset
				baseline_distance = minf(join_path_distance(host_path, moved), join_path_distance(branch_path, moved))
				if baseline_distance < 25.0:
					continue
				candidate = shared.preview_move(branch, branch_route, branch_index, moved)
				if not candidate.is_empty():
					break
		elif action == "delete":
			candidate = shared.preview_delete(branch, branch_route, branch_index)
		if action != "insert" and (candidate.is_empty() or not shared.apply(branch, candidate)):
			return "Could not %s a regular blue-tail waypoint from the branch" % action
		branch_route = shared.current(branch)
		host_route = shared.current(host)
		var expected := host_points.duplicate()
		if action != "delete":
			expected.insert(host_index, moved)
		var displayed: PackedVector2Array = branch_points.duplicate()
		displayed.append_array(expected.slice(host_start))
		if (network.current(branch).points != branch_points or network.current(host).points != expected
				or branch_route.get("points") != displayed or host_route.get("points") != expected
				or not join_blue_tail_matches(branch_route, host_route, at)):
			return "Blue-tail %s did not update both views from a single host waypoint list" % action
		if (net.haul_path(branch) != branch_route.get("path") or net.haul_path(host) != host_route.get("path")
				or candidate.get("path") != branch_route.get("path")):
			return "Blue-tail %s preview or committed haul paths did not match the route views" % action
		if action == "move":
			detour_length = join_path_length(host_route.path)
			if (join_path_distance(host_route.path, moved) > 1.0
					or join_path_distance(branch_route.path, moved) > 1.0):
				return "Moving a blue-tail waypoint did not make both routes follow the detour"
		elif action == "delete":
			var restored_length := join_path_length(host_route.path)
			var restored_distance := minf(join_path_distance(host_route.path, moved),
				join_path_distance(branch_route.path, moved))
			print("PROBE join shared detour %.1f -> %.1f -> %.1f m, clearance %.1f m" % [
				baseline_length, detour_length, restored_length, restored_distance])
			if (restored_distance < baseline_distance * 0.5 or detour_length - restored_length < 8.0
					or restored_length > baseline_length + maxf(10.0, baseline_length * 0.05)):
				return "Deleting the shared waypoint did not remove the detour"
	return ""


func join_matrix_source(bp, network, net: SupplyNet, c: Fob, fobs: Array[Fob]) -> Fob:
	for base: Fob in net.fobs:
		if (not fobs.has(base) and base.team == c.team and base.built
				and net.links.get(base.get_instance_id(), {}).get("to") == null
				and not network.preview_upstream(c, base).is_empty()):
			return base
	net.credit(c.team, 5000.0)
	var center: Vector3 = fobs[-1].global_position
	for offset: Vector2 in [Vector2(180, 0), Vector2(0, 180), Vector2(-180, 0),
			Vector2(0, -180), Vector2(220, 120), Vector2(-220, 120), Vector2(120, 260)]:
		var site := center + Vector3(offset.x, 0.0, offset.y)
		if not net.can_place(site, c.team):
			continue
		var base := join_build(bp, net, site)
		if base == null:
			continue
		var direct: Dictionary = network.preview_upstream(base, null)
		if not direct.is_empty() and network.apply(base, direct) and not network.preview_upstream(c, base).is_empty():
			return base
		net.on_fob_lost(base, true)
	return null


func join_dependency_state(network, net: SupplyNet, fobs: Array[Fob]) -> Array:
	return [join_world(network, net, fobs), network._revision, join_road_shape(net.game.arena.plan.roads)]


func join_menu_matches(network, f: Fob, source, refusal := "") -> bool:
	for option: Dictionary in network.upstream_options(f):
		if option.get("to") != source:
			continue
		if not refusal.is_empty():
			return option.get("refusal") == refusal
		var at: Vector3 = option.get("at", Vector3.INF)
		return not option.has("refusal") and at.is_finite()
	return false


func join_reselect(network, net: SupplyNet, f: Fob, source, fobs: Array[Fob]) -> bool:
	if not join_menu_matches(network, f, source):
		return false
	var before := join_dependency_state(network, net, fobs)
	var candidate: Dictionary = network.preview_upstream(f, source)
	return (not candidate.is_empty() and before == join_dependency_state(network, net, fobs)
			and network.apply(f, candidate) and net.links[f.get_instance_id()].get("to") == source
			and net.haul_path(f) == candidate.path)


func join_matrix_rollback(network, net: SupplyNet, c: Fob, source: Fob, point: Vector2,
		fobs: Array[Fob]) -> String:
	var before := join_dependency_state(network, net, fobs)
	var candidate: Dictionary = network.preview_upstream(c, source)
	if candidate.is_empty() or before != join_dependency_state(network, net, fobs):
		return "Mixed dependency preview failed or changed the live network"
	var pad := Facility.new()
	net.add_child(pad)
	pad.game = net.game
	pad.net = net
	pad.kind = Facility.Kind.MEDIC_TENT
	pad.team = c.team
	pad.hp = 100
	pad.global_position = Vector3(point.x, 0.0, point.y)
	var center: Vector2 = pad.footprint_rect().get_center()
	pad.global_position += Vector3(point.x - center.x, 0.0, point.y - center.y)
	if not net.facilities.has(pad):
		net.facilities.append(pad)
	var edge: float = net.game.arena.half + 1024.0
	var outside := Vector2.ONE * edge
	var blocked: bool = SupplyNet._in_any(point, net._obstacles(outside, outside))
	var obstructed := join_dependency_state(network, net, fobs)
	var refused: bool = network.preview_upstream(c, source).is_empty()
	var applied: bool = network.apply(c, candidate)
	var unchanged := obstructed == join_dependency_state(network, net, fobs)
	net.facilities.erase(pad)
	pad.queue_free()
	if not blocked or not refused or applied or not unchanged:
		return "An invalid dependent branch preview or commit did not roll back the whole reselection"
	return ""


func join_dependency_matrix(bp, network, net: SupplyNet, b: Fob, c: Fob, d: Fob) -> String:
	var fobs: Array[Fob] = [c, b, d]
	var original_fobs := net.fobs.duplicate()
	var a := join_matrix_source(bp, network, net, c, fobs)
	if a == null:
		return "Dependency matrix needs a fourth FOB with a direct route to the entry"
	fobs.append(a)
	var d_source = net.links[d.get_instance_id()].get("to")
	var rejoin_error := join_rejoin_matrix(network, bp._route_editor.shared, net, a, b, c, d, fobs)
	if not rejoin_error.is_empty():
		return rejoin_error
	var empty := PackedVector2Array()
	if (not join_reselect(network, net, c, a, fobs) or not join_reselect(network, net, b, c, fobs)
			or not join_reselect(network, net, d, b, fobs)):
		return "Could not establish D → B → C → A"
	var before := join_dependency_state(network, net, fobs)
	if (not join_menu_matches(network, c, d, "WOULD CREATE A SUPPLY LOOP")
			or not join_menu_matches(network, c, b, "WOULD CREATE A SUPPLY LOOP")
			or not network.preview_upstream(c, d).is_empty() or not network.preview_upstream(c, b).is_empty()
			or before != join_dependency_state(network, net, fobs)):
		return "True transport cycle was allowed or changed the live routes"
	var cycle_road: TownPlan.Road = network.current(b).roads[0]
	var cycle_at: Vector2 = cycle_road.a.lerp(cycle_road.b, 0.5)
	if (network.can_snap_join(c, b, 0)
			or not network.preview_join(c, PackedVector2Array([cycle_at]), 0, b, cycle_at, 0, 0).is_empty()
			or before != join_dependency_state(network, net, fobs)):
		return "Road join was allowed to create a true transport cycle"

	var local: Dictionary = network.current(b)
	var waypoint := join_point_preview(network, b, local.roads.slice(0, local.editable_count), empty, 0)
	if waypoint.is_empty() or not network.apply(b, waypoint):
		return "Dependency matrix needs a branch-exclusive waypoint"
	var prefix: PackedVector2Array = waypoint.points
	before = join_dependency_state(network, net, fobs)
	var first := join_preview_midway(network, b, c, network.current(c).roads, prefix)
	if (first.is_empty() or before != join_dependency_state(network, net, fobs) or not network.apply(b, first.candidate)
			or not join_matches(network, net, b, c, first.at, prefix)
			or net.links[b.get_instance_id()].get("to") != a):
		return "B did not join C → A while retaining its exclusive waypoint"

	var rollback := join_matrix_rollback(network, net, c, d, prefix[0], fobs)
	if not rollback.is_empty():
		return rollback
	if (not join_reselect(network, net, c, d, fobs) or not join_detached(network, net, b, a, prefix)
			or not join_detached(network, net, d, b, empty) or not join_detached(network, net, c, d, empty)):
		return "Mixed D → B join chain did not release only B and retain transport dependencies"
	if (not join_reselect(network, net, c, a, fobs) or not join_reselect(network, net, d, a, fobs)
			or not join_reselect(network, net, b, c, fobs)):
		return "Could not restore independent sources for the nested shared chain"

	before = join_dependency_state(network, net, fobs)
	var mixed := join_preview_midway(network, b, c, network.current(c).roads, prefix)
	if (mixed.is_empty() or before != join_dependency_state(network, net, fobs)
			or not network.apply(b, mixed.candidate)):
		return "Could not restore B's join for the nested shared chain"
	local = network.current(b)
	before = join_dependency_state(network, net, fobs)
	var nested := join_preview_midway(network, d, b, local.roads.slice(0, local.editable_count))
	if (nested.is_empty() or before != join_dependency_state(network, net, fobs)
			or not network.apply(d, nested.candidate)):
		return "D could not join B's exclusive branch"
	var joined: Dictionary = network.current(d)
	if (joined.get("join_owner") != b or not join_shared_route(joined, nested.at, empty)
			or not join_tail_matches(joined, network.current(b).roads, nested.at)
			or net.links[d.get_instance_id()].get("to") != a):
		return "D did not share B's exclusive branch and effective source"
	if not join_reselect(network, net, c, d, fobs):
		return "C could not select D in the nested shared chain"
	var detached: Dictionary = network.current(b)
	if (detached.get("join_owner") != null or net.links[b.get_instance_id()].get("to") != a
			or not join_shared_route(detached, nested.at, prefix)
			or not join_matches(network, net, d, b, nested.at, empty)
			or not join_detached(network, net, c, d, empty)):
		return "Nested reselection did not retain D's join and B's exclusive waypoint"
	if (not join_reselect(network, net, c, a, fobs) or not join_reselect(network, net, d, a, fobs)
			or not join_reselect(network, net, b, c, fobs)):
		return "Could not reset the nested shared chain for the same-point case"

	before = join_dependency_state(network, net, fobs)
	var pair := join_preview_midway(network, b, c, network.current(c).roads, prefix, d)
	if pair.is_empty() or before != join_dependency_state(network, net, fobs) or not network.apply(b, pair.candidate):
		return "Could not join B to C before the shared-point reselection"
	var at: Vector2 = pair.at
	before = join_dependency_state(network, net, fobs)
	var host_route: Dictionary = network.current(c)
	var segment := join_waypoint_segment(network, host_route, join_shared_index(host_route, at))
	if segment < 0:
		return "Could not locate the shared junction on the host road"
	var peer: Dictionary = network.preview_join(d, PackedVector2Array([at]), 0, c, at, segment)
	if (peer.is_empty() or before != join_dependency_state(network, net, fobs) or not network.apply(d, peer)
			or not join_matches(network, net, d, c, at, empty)):
		return "Could not join D to the same anchor as B"
	if (not join_reselect(network, net, c, b, fobs) or not join_detached(network, net, b, a, prefix)
			or not join_shared_route(network.current(c), at, empty)
			or not join_matches(network, net, d, c, at, empty)
			or net.links[d.get_instance_id()].get("to") != b
			or not join_path_contains(net.haul_path(b), prefix[0])):
		return "C → B did not retain B's exclusive waypoint and D's shared anchor"
	before = join_dependency_state(network, net, fobs)
	if (not join_menu_matches(network, b, c, "WOULD CREATE A SUPPLY LOOP")
			or not network.preview_upstream(b, c).is_empty()
			or before != join_dependency_state(network, net, fobs)):
		return "Reselecting C from B after the split was not rejected as a true transport cycle"

	if (not join_reselect(network, net, d, null, fobs) or not join_reselect(network, net, c, null, fobs)
			or not join_reselect(network, net, b, c, fobs)
			or not join_reselect(network, net, d, d_source, fobs)):
		return "Could not restore the original join fixture after the dependency matrix"
	if not original_fobs.has(a):
		net.on_fob_lost(a, true)
	print("PROBE join dependency matrix passed")
	return ""


func join_edit_replanned_tail(network, shared, net: SupplyNet, branch: Fob, host: Fob,
		old_count: int, prefix: PackedVector2Array) -> String:
	var id := branch.get_instance_id()
	var link: Dictionary = net.links[id]
	var installed_roads: Array = link.roads
	var route: Dictionary = shared.current(branch)
	var tail: Array = route.roads.slice(old_count)
	if (prefix.is_empty() or tail.is_empty() or not link.has("spur") or route.local_count != route.roads.size()
			or route.shared_from != route.roads.size() or route.points != prefix):
		return "Native host replan kept the old tail locked or lost the branch's independent point"

	var restored = network.get_script().new(network._solver,
			network._constraints.get_script(), network._records.get_script())
	var native: Dictionary = restored.current(branch)
	var native_preview: Dictionary = restored.preview(branch, prefix)
	if (restored.is_manual(branch) or native.editable_count != old_count or native_preview.is_empty()
			or join_road_shape(native_preview.roads.slice(native_preview.editable_count)) != join_road_shape(tail)):
		return "An unmarked native spur did not keep its automatic tail"

	var fobs: Array[Fob] = [branch, host]
	var before := join_dependency_state(network, net, fobs)
	var meta: Dictionary = branch.get_meta(&"bp_route_edit", {})
	restored.restore_records(net)
	if join_snapshot(restored, net, branch) != join_snapshot(network, net, branch):
		return "The detached tail was not editable after restoring its saved record"

	var candidate := {}
	var at := Vector2.INF
	for road: TownPlan.Road in tail:
		if road.a.distance_to(road.b) < 2.0:
			continue
		at = road.a.lerp(road.b, 0.5)
		candidate = shared.preview_insert(branch, route, prefix.size(), at)
		if not candidate.is_empty():
			break
	if candidate.is_empty():
		return "Could not insert an independent point on the old shared tail"
	var points := prefix.duplicate()
	points.append(at)
	var upstream = link.get("to")
	var finish: Vector3 = net.gates[branch.team] if upstream == null else upstream.delivery_point()
	var restored_preview: Dictionary = restored.preview(branch, points)
	if (candidate.points != points or candidate.editable_count != candidate.roads.size()
			or candidate.roads.back().b.distance_to(Vector2(finish.x, finish.z)) > JOIN_TEST_EPSILON
			or restored_preview.get("path") != candidate.path
			or not network._solver.same_roads(restored_preview.get("roads", []), candidate.roads)):
		return "Tail preview did not replan to the original supply source consistently after restore"
	if (before != join_dependency_state(network, net, fobs) or not is_same(net.links[id].roads, installed_roads)
			or branch.get_meta(&"bp_route_edit", {}) != meta):
		return "Preview or record restore changed the installed transport or edit record"

	var host_before := join_snapshot(network, net, host)
	if (not shared.apply(branch, candidate) or not join_detached(network, net, branch, upstream, points)
			or net.haul_path(branch) != candidate.path or join_snapshot(network, net, host) != host_before):
		return "Tail edit did not replace the spur while preserving the branch points and host route"
	var restored_after_commit = network.get_script().new(network._solver,
			network._constraints.get_script(), network._records.get_script())
	restored_after_commit.restore_records(net)
	var restored_route: Dictionary = restored_after_commit.current(branch)
	if (not join_detached(restored_after_commit, net, branch, upstream, points)
			or restored_route.get("editable_count") != candidate.roads.size()
			or restored_route.get("path") != candidate.path
			or not network._solver.same_roads(restored_route.get("roads", []), candidate.roads)):
		return "Restoring the committed record did not preserve the independent route"
	return ""


func join_native_host_replan(network, shared, net: SupplyNet, branch: Fob, host: Fob,
		host_points: PackedVector2Array) -> String:
	var host_id := host.get_instance_id()
	var branch_id := branch.get_instance_id()
	var joined_branch: Dictionary = network.current(branch)
	var branch_points: PackedVector2Array = joined_branch.points
	branch_points = branch_points.slice(0, branch_points.size() - 1)
	var old_count: int = joined_branch.editable_count
	var revision: int = network._revision
	var replacement: Dictionary = net.links[host_id].duplicate()
	var roads: Array = replacement.roads.duplicate()
	replacement["roads"] = roads
	var expected := replacement.duplicate()
	var shape := join_road_shape(roads)
	net.links[host_id] = replacement
	net._rebake_roads()
	await wait_frames(3)

	var recorded: Dictionary = network._edits.get(branch_id, {})
	var current: Dictionary = network.current(branch)
	if (network._revision <= revision or network._edits.has(host_id) or recorded.get("owner", 0) != 0
			or recorded.get("join", 0) != 0 or current.get("join_owner") != null
			or current.get("shared_indices") != PackedInt32Array()):
		return "Native host replanning retained stale ownership or join records"
	var installed: Dictionary = net.links.get(host_id, {})
	if (installed != expected or not is_same(installed.get("roads"), roads)
			or join_road_shape(roads) != shape or not net.is_live(host) or not net.is_live(branch)):
		return "Native host replanning rewrote the replacement link or broke a live route"
	var tail_error := join_edit_replanned_tail(network, shared, net, branch, host, old_count, branch_points)
	if not tail_error.is_empty():
		return tail_error

	# Clear the two independent points introduced by the tail-edit case.
	if not network.apply(branch, network.preview(branch, PackedVector2Array())):
		return "Could not clear the independent points after the tail edit"
	# Recreate the manual upstream as well as its waypoints for the next case.
	if not network.apply(host, network.preview_upstream(host, installed.get("to"))):
		return "Could not reselect the host supply source after native replanning"
	var owner_edit: Dictionary = network.preview(host, host_points)
	if owner_edit.is_empty() or not network.apply(host, owner_edit):
		return "Could not restore host waypoints after native host replanning"
	var joined := join_preview_midway(network, branch, host, network.current(host).roads)
	if (joined.is_empty() or not network.apply(branch, joined.candidate)
			or not join_shared_route(network.current(host), joined.at, host_points)
			or not join_matches(network, net, branch, host, joined.at, PackedVector2Array())):
		return "Could not restore the shared route after native host replanning"
	print("PROBE join native host replan cleared stale records")
	return ""


func join_native_replan(network, net: SupplyNet, branch: Fob, host: Fob, native: Dictionary,
		host_points: PackedVector2Array) -> String:
	var id := branch.get_instance_id()
	var host_id := host.get_instance_id()
	var before_revision: int = network._revision
	var stale: Dictionary = network.preview_upstream(branch, host)
	var host_source = net.links[host_id].get("to")
	var prior_host: Dictionary = network._edits.get(host_id, {})
	if stale.is_empty() or not network._edits.has(id) or prior_host.get("anchors", {}).is_empty():
		return "Need a live join and candidate before native replanning"
	var replacement := native.duplicate()
	replacement["roads"] = native.roads.duplicate()
	net.links[id] = replacement
	net._haul_len.clear()
	net._recompute_live()
	var path := net.haul_path(branch)
	net._rebake_roads()
	await wait_frames(3)
	var host_edit: Dictionary = network._edits.get(host_id, {})
	if (network._revision <= before_revision or network._edits.has(id)
			or host_edit.is_empty() or not host_edit.anchors.is_empty()):
		return "Native replanning did not retire stale branch and anchor records or advance revision"
	var installed: Dictionary = net.links.get(id, {})
	var restored_path := net.haul_path(branch)
	if (installed.get("to") != native.get("to") or installed.get("spur") != native.get("spur")
			or join_road_shape(installed.get("roads", [])) != join_road_shape(native.roads)
			or not net.is_live(branch) or path.size() < 2 or restored_path.size() < 2
			or not restored_path[0].is_equal_approx(path[0]) or not restored_path[-1].is_equal_approx(path[-1])
			or not join_detached(network, net, host, host_source, host_points)):
		return "Native replanning replaced the normal branch or lost the host's ordinary waypoint"
	var fobs: Array[Fob] = [branch, host]
	var current := join_dependency_state(network, net, fobs)
	if network.apply(branch, stale) or current != join_dependency_state(network, net, fobs):
		return "Native replanning did not invalidate the old candidate cleanly"
	print("PROBE join native branch replan cleared stale records")
	return ""


func join_drain_road_work() -> bool:
	for tick in 120:
		if not g.raise_owed.owed():
			break
		await wait_frames(1)
	await wait_frames(2)
	return not g.raise_owed.owed()


func join_split_clearance(network, net: SupplyNet, host: Fob, peer: Fob) -> String:
	var host_source = net.links[host.get_instance_id()].get("to")
	var peer_source = net.links[peer.get_instance_id()].get("to")
	var peer_manual: bool = network.is_manual(peer)
	var fobs: Array[Fob] = [host, peer]
	if not join_reselect(network, net, host, null, fobs):
		return "Could not prepare the direct route for the road split"
	var way: WayField = net.game.arena.way
	var host_roads: Array = network.current(host).roads
	var roads := host_roads.duplicate()
	roads.sort_custom(func(a: TownPlan.Road, b: TownPlan.Road) -> bool:
		return a.a.distance_squared_to(a.b) > b.a.distance_squared_to(b.b))
	var problem := "Could not find a covered road to split"
	for road: TownPlan.Road in roads:
		if road.a.distance_to(road.b) < 7.0:
			continue
		var first: Vector2 = road.a.lerp(road.b, 0.25)
		var mid: Vector2 = road.a.lerp(road.b, 0.5)
		var second: Vector2 = road.a.lerp(road.b, 0.75)
		if not way.covers(first, 0.0) or not way.covers(second, 0.0):
			continue
		var segment := host_roads.find(road)
		var candidate: Dictionary = network.preview_join(peer, PackedVector2Array([mid]), 0, host, mid, segment)
		if candidate.is_empty():
			continue
		if not network.apply(peer, candidate) or not join_matches(network, net, peer, host, mid, PackedVector2Array()):
			problem = "Could not commit the midpoint road split"
			break
		var drained := await join_drain_road_work()
		if not drained:
			problem = "Road work queue did not drain after splitting the road"
		elif not way.covers(first, 0.0) or not way.covers(second, 0.0):
			problem = "Splitting the road lost old coverage on one side of the join"
		else:
			problem = ""
		break

	if (not join_reselect(network, net, peer, peer_source, fobs)
			or not join_reselect(network, net, host, host_source, fobs)):
		return "Could not restore the original sources after the road split"
	if not peer_manual:
		network.release_fob(peer)
	var restored := await join_drain_road_work()
	if not restored:
		return "Road work queue did not drain after restoring the join fixture"
	var peer_route: Dictionary = network.current(peer)
	if (not join_detached(network, net, host, host_source, PackedVector2Array())
			or net.links[peer.get_instance_id()].get("to") != peer_source or network.is_manual(peer) != peer_manual
			or peer_route.is_empty() or peer_route.get("join_owner") != null or not peer_route.shared_indices.is_empty()):
		return "Road split cleanup changed the original dependency state"
	return problem


func join_waypoint_matches(network, net: SupplyNet) -> String:
	var crossing := Vector2.ZERO
	var north_west := Vector2(-4, 4)
	var line := PackedVector2Array([
		Vector2(-4, -4), crossing, Vector2(4, 4), north_west, crossing, Vector2(4, -4),
	])
	var roads: Array[TownPlan.Road] = []
	for i in range(1, line.size()):
		roads.append(TownPlan.Road.new(line[i - 1], line[i], SupplyNet.ROAD_W))

	var ordered := PackedVector2Array([crossing, north_west, crossing])
	var ends: PackedInt32Array = network.waypoint_ends(roads, ordered, roads.size())
	if ends != PackedInt32Array([0, 2, 3]):
		return "Self-crossing waypoints did not match their ordered road ends"
	var ordinary := PackedVector2Array([crossing])
	if network.waypoint_ends(roads, ordinary, roads.size()) != PackedInt32Array([0]):
		return "Ordinary self-crossing waypoint did not take the earliest road end"
	if not network.waypoint_ends(roads, ordinary, roads.size(), PackedInt32Array([0])).is_empty():
		return "Ambiguous self-crossing host anchor was accepted"
	var final_point: Vector2 = line[-1]
	var mixed := PackedVector2Array([crossing, final_point])
	if network.waypoint_ends(roads, mixed, roads.size(), PackedInt32Array([1])) != PackedInt32Array([0, 4]):
		return "Ambiguous ordinary waypoint prevented a unique host anchor from matching"
	var out_of_order := PackedVector2Array([north_west, line[2]])
	if not network.waypoint_ends(roads, out_of_order, roads.size()).is_empty():
		return "Waypoints matched road ends in reverse order"

	# X appears twice, and the published tail continues after the editable branch.
	var branch := PackedVector2Array([crossing, crossing])
	var branch_shared := PackedInt32Array([1])
	var count := roads.size() - 1
	if network.waypoint_ends(roads, ordinary, count, PackedInt32Array([0]), true) != PackedInt32Array([count - 1]):
		return "Branch terminal waypoint chose the first crossing instead of the final road end"
	if network.waypoint_ends(roads, branch, count, branch_shared, true) != PackedInt32Array([0, count - 1]):
		return "Branch terminal waypoint did not match the final editable road end"
	if not network.waypoint_ends(roads, branch, roads.size(), branch_shared, true).is_empty():
		return "Branch terminal waypoint matched an earlier crossing despite the wrong endpoint"

	var fixture_id := -1
	var state := {fixture_id: {"points": ordered, "markers": PackedInt32Array([0, 0, 0])}}
	net.links[fixture_id] = {"roads": roads}
	var constraints = network._constraints
	var first: Dictionary = constraints._join_site(net, state, fixture_id, crossing, 0)
	var second: Dictionary = constraints._join_site(net, state, fixture_id, crossing, 3)
	net.links.erase(fixture_id)
	if first.get("slot") != 0 or second.get("slot") != 2:
		return "Explicit join segments did not select distinct self-crossing waypoints"
	return ""


func probe() -> String:
	var bp = g.command.get("_bf_placement")
	if bp == null:
		return "Better Placement is missing from the join fixture"
	var network = bp.get("_route_network")
	if network == null:
		return "Missing active Better Placement route network"
	for method: StringName in [&"preview_join", &"can_join", &"preview_move", &"preview_delete", &"release_fob"]:
		if not network.has_method(method):
			return "Join probe needs network.%s" % method

	var net: SupplyNet = g.supply
	var match_problem := join_waypoint_matches(network, net)
	if not match_problem.is_empty():
		return match_problem

	var f := join_build(bp, net, Vector3(-300, 0, 0))
	if f == null or not f.built or f.house != null or net.haul_path(f).size() < 2:
		return "Need the completed SOVIET CITY field FOB at (-300, 0, 0) with a native route"

	var native_branch: Dictionary = net.links[f.get_instance_id()].duplicate()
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
	var editor = bp.get("_route_editor")
	if editor == null or editor.shared == null:
		return "Join probe needs the route editor's shared route interface"
	var mouse_error := await join_mouse_drag(editor, network, net, f, owner)
	if not mouse_error.is_empty():
		return mouse_error
	via_owner = network.preview_upstream(f, owner)
	var no_points := PackedVector2Array()
	if (via_owner.is_empty() or not network.apply(f, via_owner)
			or not join_detached(network, net, f, owner, no_points)
			or not join_detached(network, net, owner, null, no_points)):
		return "Could not reset the branch after the mouse join"
	net.credit(f.team, 5000.0)
	var peer := join_build(bp, net, Vector3(-420, 0, -220))
	if peer == null:
		return "Could not build the second branch FOB at (-420, 0, -220)"
	if not network.can_join(peer, owner):
		return "The second branch FOB at (-420, 0, -220) cannot join the target route"

	var split_error := await join_split_clearance(network, net, f, peer)
	if not split_error.is_empty():
		return split_error

	var dependency_error := join_dependency_matrix(bp, network, net, f, owner, peer)
	if not dependency_error.is_empty():
		return dependency_error

	var fobs: Array[Fob] = [owner, f, peer]
	var empty := PackedVector2Array()
	var owner_roads: Array = network.current(owner).roads
	var owner_edit := join_point_preview(network, owner, owner_roads, empty, 0)
	if owner_edit.is_empty() or not network.apply(owner, owner_edit):
		return "Could not commit an ordinary owner waypoint"
	var ordinary: PackedVector2Array = owner_edit.points
	var before := join_world(network, net, fobs)
	if not network.can_join(f, owner):
		return "A live friendly route to the entry must allow a midway road join"
	var midway := join_preview_midway(network, f, owner, network.current(owner).roads)
	if before != join_world(network, net, fobs):
		return "Join eligibility or preview changed a live route"
	if midway.is_empty():
		return "Could not preview a join in the interior of a target road"
	var at: Vector2 = midway.at
	var candidate: Dictionary = midway.candidate
	if (candidate.get("join_owner") != owner or not join_shared_route(candidate, at, empty)
			or candidate.editable_count >= candidate.roads.size()):
		return "Join preview did not expose the fixed junction and target tail"
	var covered_tail := join_covered_tail(candidate)
	if (not network.apply(f, candidate) or not join_matches(network, net, f, owner, at, empty)
			or net.haul_path(f) != candidate.path or net.haul_path(f) == via_owner.path
			or not join_shared_route(network.current(owner), at, ordinary)):
		return "Committed join did not publish the same junction on both routes"

	var clearance_error := join_check_clearance(covered_tail, network.current(f), "Joining")
	if not clearance_error.is_empty():
		return clearance_error

	var shared_error := join_edit_blue_tail(editor.shared, network, net, f, owner, at)
	if not shared_error.is_empty():
		return shared_error

	before = join_world(network, net, fobs)
	var joined: Dictionary = network.current(f)
	var branch_edit := join_point_preview(network, f, joined.roads.slice(0, joined.editable_count), joined.points, 0)
	if before != join_world(network, net, fobs):
		return "Ordinary waypoint preview changed a live route"
	if branch_edit.is_empty() or not network.apply(f, branch_edit):
		return "Could not add an ordinary branch waypoint before the shared point"
	var prefix := PackedVector2Array([branch_edit.points[0]])
	if not join_matches(network, net, f, owner, at, prefix):
		return "Adding an ordinary branch waypoint lost the shared point"

	for source: Fob in [owner, f]:
		before = join_world(network, net, fobs)
		var index := join_shared_index(network.current(source), at)
		var move := join_move_preview(network, source, index, at, midway.side)
		if before != join_world(network, net, fobs):
			return "Shared move preview changed a live route"
		var source_points := ordinary if source == owner else prefix
		if move.is_empty() or not join_shared_route(move.candidate, move.at, source_points):
			return "Could not preview the shared move from %s" % source.name
		if not network.apply(source, move.candidate):
			return "Could not commit the shared move from %s" % source.name
		at = move.at
		if (not join_shared_route(network.current(owner), at, ordinary)
				or not join_matches(network, net, f, owner, at, prefix)):
			return "Shared move from %s did not update both routes" % source.name

	before = join_world(network, net, fobs)
	var owner_index := join_shared_index(network.current(owner), at)
	var branch_index := join_shared_index(network.current(f), at)
	var outside: Vector2 = Vector2.ONE * (g.arena.half + 1024.0)
	# Moving the junction here would make it coincide with the branch's preceding waypoint.
	if (not network.preview_move(owner, owner_index, prefix[0]).is_empty()
			or not network.preview_move(f, branch_index, outside).is_empty()
			or not network.preview_delete(f, -1).is_empty()):
		return "A conflicting or out-of-range shared edit was accepted"
	if before != join_world(network, net, fobs):
		return "An invalid shared edit changed a live route"

	var on_owner: Dictionary = network.current(owner)
	var editable: PackedVector2Array = on_owner.points.duplicate()
	editable.remove_at(editable.find(ordinary[0]))
	var trimmed: Dictionary = network.preview(owner, editable)
	if before != join_world(network, net, fobs):
		return "Ordinary owner waypoint deletion preview changed a live route"
	covered_tail = join_covered_tail(network.current(f))
	if (trimmed.is_empty() or not join_shared_route(trimmed, at, empty)
			or not network.apply(owner, trimmed)
			or not join_matches(network, net, f, owner, at, prefix)):
		return "Deleting an ordinary owner waypoint did not keep the fixed junction"
	clearance_error = join_check_clearance(covered_tail, network.current(f), "Host edit")
	if not clearance_error.is_empty():
		return clearance_error
	covered_tail = join_covered_tail(network.current(f))
	owner_edit = network.preview(owner, on_owner.points)
	if owner_edit.is_empty() or not network.apply(owner, owner_edit):
		return "Could not restore the ordinary owner waypoint"

	clearance_error = join_check_clearance(covered_tail, network.current(f), "Host restore")
	if not clearance_error.is_empty():
		return clearance_error

	before = join_world(network, net, fobs)
	var joined_upstream = net.links[f.get_instance_id()].get("to")
	var deleted: Dictionary = network.preview_delete(f, branch_index)
	if before != join_world(network, net, fobs):
		return "Branch-side shared deletion preview changed a live route"
	if (deleted.get("points") != prefix or not network.apply(f, deleted)
			or not join_detached(network, net, f, joined_upstream, prefix)
			or not join_detached(network, net, owner, joined_upstream, ordinary)
			or not join_path_contains(net.haul_path(f), prefix[0])):
		return "Branch-side shared deletion lost a waypoint or changed the effective upstream"

	for delete_group: bool in [true, false]:
		var pair := join_preview_midway(network, f, owner, network.current(owner).roads, prefix, peer)
		if pair.is_empty() or not network.apply(f, pair.candidate):
			return "Could not rejoin the first branch for the multi-user check"
		var first_join: Dictionary = network.current(f)
		var index := join_shared_index(first_join, pair.at)
		if index < 0:
			return "The first branch did not publish its committed junction"
		at = first_join.points[index]
		var host_route: Dictionary = network.current(owner)
		var segment := join_waypoint_segment(network, host_route, join_shared_index(host_route, at))
		if segment < 0:
			return "Could not locate the shared junction on the host road"
		var second: Dictionary = network.preview_join(peer, PackedVector2Array([at]), 0, owner, at, segment)
		if (second.is_empty() or not network.apply(peer, second)
				or not join_shared_route(network.current(owner), at, ordinary)
				or not join_matches(network, net, f, owner, at, prefix)
				or not join_matches(network, net, peer, owner, at, empty)):
			return "Two branches could not use the same owner waypoint"
		if delete_group:
			before = join_world(network, net, fobs)
			deleted = network.preview_delete(owner, join_shared_index(network.current(owner), at))
			if before != join_world(network, net, fobs):
				return "Owner-side shared deletion preview changed a live route"
			if (deleted.get("points") != ordinary or not network.apply(owner, deleted)
					or not join_detached(network, net, f, joined_upstream, prefix)
					or not join_detached(network, net, peer, joined_upstream, empty)
					or not join_detached(network, net, owner, joined_upstream, ordinary)):
				return "Owner-side shared deletion did not detach both branches"

	before = join_world(network, net, fobs)
	var switched: Dictionary = network.preview_upstream(f, owner)
	if before != join_world(network, net, fobs):
		return "Upstream reselection preview changed a live route"
	if (switched.get("points") != empty or not network.apply(f, switched)
			or not join_detached(network, net, f, owner, empty)
			or net.haul_path(f) != switched.path
			or not join_shared_route(network.current(owner), at, ordinary)
			or not join_matches(network, net, peer, owner, at, empty)):
		return "Switching upstream did not release just the first branch"
	var selected := join_snapshot(network, net, f)
	var selected_path: PackedVector3Array = selected[3]
	net.on_fob_lost(peer, true)
	if net.fobs.has(peer) or not join_detached(network, net, owner, joined_upstream, ordinary):
		return "Quiet removal of the last branch did not clean up the automatic waypoint"
	var current_path: PackedVector3Array = net.haul_path(f)
	if (selected[0] != join_snapshot(network, net, f)[0]
			or not join_detached(network, net, f, owner, empty)
			or current_path[0].distance_to(selected_path[0]) > JOIN_TEST_EPSILON
			or current_path[-1].distance_to(selected_path[-1]) > JOIN_TEST_EPSILON):
		return "Quiet removal changed the independent branch link or its haul path endpoints"

	at = ordinary[0]
	var ordinary_route: Dictionary = network.current(owner)
	var ordinary_segment := join_waypoint_segment(network, ordinary_route, 0)
	if ordinary_segment < 0:
		return "Could not locate the ordinary waypoint on the host road"
	var existing: Dictionary = network.preview_join(f, PackedVector2Array([at]), 0, owner, at, ordinary_segment)
	if (existing.is_empty() or not network.apply(f, existing)
			or not join_shared_route(network.current(owner), at, empty)
			or not join_matches(network, net, f, owner, at, empty)):
		return "Could not share the owner's existing ordinary waypoint"
	network.release_fob(f)
	if not join_detached(network, net, owner, joined_upstream, ordinary):
		return "Releasing the last branch removed the owner's original waypoint"

	var next_join := join_preview_midway(network, f, owner, network.current(owner).roads, prefix)
	if (next_join.is_empty() or at.distance_to(next_join.at) <= JOIN_TEST_EPSILON
			or not network.apply(f, next_join.candidate)
			or not join_shared_route(network.current(owner), next_join.at, ordinary)
			or not join_matches(network, net, f, owner, next_join.at, prefix)):
		return "Released branch could not rejoin at a new junction with a valid spur and haul path"
	var host_replan_error := await join_native_host_replan(network, editor.shared, net, f, owner, ordinary)
	if not host_replan_error.is_empty():
		return host_replan_error
	var replan_error := await join_native_replan(network, net, f, owner, native_branch, ordinary)
	if not replan_error.is_empty():
		return replan_error
	next_join = join_preview_midway(network, f, owner, network.current(owner).roads)
	if next_join.is_empty() or not network.apply(f, next_join.candidate):
		return "Could not rejoin after native replanning for the owner loss check"
	var old_owner_id := owner.get_instance_id()
	var site := Vector3(owner.global_position.x, 0.0, owner.global_position.z)
	net.on_fob_lost(owner, false)
	if net.fobs.has(owner) or not join_detached(network, net, f, joined_upstream, empty):
		return "Destroying the owner did not detach its surviving branch"

	await wait_frames(3)
	var survivor := join_snapshot(network, net, f)
	net.credit(f.team, 5000.0)
	var rebuilt := join_build(bp, net, site)
	if rebuilt == null or rebuilt.get_instance_id() == old_owner_id or not rebuilt.built:
		return "Could not rebuild the destroyed owner at its original site"
	await wait_frames(3)
	var rebuilt_at := Vector2(rebuilt.global_position.x, rebuilt.global_position.z)
	var route: Dictionary = network.current(rebuilt)
	if (rebuilt_at.distance_to(Vector2(site.x, site.z)) > JOIN_TEST_EPSILON
			or network._edits.has(old_owner_id) or route.is_empty() or route.get("join_owner") != null
			or route.get("points") != empty or not route.shared_indices.is_empty()
			or not net.is_live(rebuilt) or not net.is_live(f) or join_snapshot(network, net, f) != survivor):
		return "Rebuilding the owner restored old route state or changed the surviving branch"
	var edit := join_point_preview(network, rebuilt, route.roads.slice(0, route.editable_count), empty, 0)
	if (edit.is_empty() or not network.apply(rebuilt, edit)
			or network.current(rebuilt).get("points") != edit.points or not edit.shared_indices.is_empty()
			or net.haul_path(rebuilt) != edit.path or not net.is_live(f)
			or join_snapshot(network, net, f) != survivor):
		return "Editing the rebuilt base failed or touched the surviving branch"
	print("PROBE join rebuilt owner accepts independent edits")

	print("PROBE join fixed junction, two-sided edits, shared users and FOB release passed")
	return ""
