extends RefCounted

const JOIN_EPSILON := 0.05
const SPUR_GAP := 1.05

var _edits: Dictionary = {}


func current(f: Fob) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	var roads: Array = link.get("roads", [])
	var path := net.haul_path(f)
	if roads.is_empty() or path.is_empty():
		return {}
	var edit := _edit(f, link)
	var result := {"roads": _copy_roads(roads), "points": edit.get("points", PackedVector2Array()),
			"path": path, "editable_count": maxi(0, _editable_count(link, roads, edit))}
	var owner := _fob_from_id(edit.get("owner", 0))
	if owner != null:
		result["join_owner"] = owner
	return result


func targets(f: Fob) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var net := _network(f)
	if net == null:
		return result
	var gate := _gate_at(net, f)
	if not gate.is_finite():
		return result
	result.append({"at": gate, "to": null})
	for to: Fob in net.fobs:
		if not is_instance_valid(to):
			continue
		var at := _target_at(net, f, to)
		if at.is_finite():
			result.append({"at": at, "to": to})
	return result


func preview_upstream(f: Fob, to: Fob) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var at := _target_at(net, f, to)
	if not at.is_finite():
		return {}
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	var edit := _edit(f, link)
	return _preview(net, f, link, edit, _waypoints(edit), {"upstream": to})


func is_manual(f: Fob) -> bool:
	var net := _network(f)
	if net == null:
		return false
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	return bool(_edit(f, link).get("manual", false))


func preview(f: Fob, points: PackedVector2Array) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	return _preview(net, f, link, _edit(f, link), points)


func can_join(f: Fob, owner: Fob) -> bool:
	var net := _network(f)
	return net != null and _can_join(net, f, owner, {}, {})


func preview_join(f: Fob, points: PackedVector2Array, index: int, owner: Fob,
		at: Vector2) -> Dictionary:
	var net := _network(f)
	if net == null or not is_instance_valid(owner) or not at.is_finite():
		return {}
	if index < 0 or index >= points.size():
		return {}
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	var kept := points.slice(0, index + 1)
	kept[index] = at
	return _preview(net, f, link, _edit(f, link), kept, {"joining": owner.get_instance_id()})


func _preview(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, request: Dictionary = {}) -> Dictionary:
	var target := _edit_target(net, f, link, edit, points, request)
	if target.has("invalid"):
		return {}
	var route := _prepare(net, f, link, edit, points, target)
	if route.is_empty():
		return {}
	var source := _link_ref(link)
	source["network"] = get_instance_id()
	source["fob"] = f.get_instance_id()
	source["manual"] = bool(edit.get("manual", false))
	source["owner"] = edit.get("owner", 0)
	source["request"] = request
	source["wet"] = bool(link.get("wet", false))
	source["points"] = edit.get("points", PackedVector2Array())
	var roads: Array = route.roads
	if route.fresh.is_empty() and not edit.is_empty():
		roads = _copy_roads(roads.slice(0, route.editable_count)) + route.tail
	var result := {"roads": roads, "points": points, "path": route.path,
			"editable_count": route.editable_count, "_source": source, "disconnect_count": 0}
	if target.has("owner"):
		result["join_owner"] = _fob_from_id(target.owner)
	if _route_changed(link, edit, route, target):
		result.disconnect_count = _preview_followers(net, f, route, target, link)
	return result


func apply(f: Fob, candidate: Dictionary) -> bool:
	var net := _network(f)
	if net == null or Net.puppet():
		return false
	var id := f.get_instance_id()
	var link: Dictionary = net.links.get(id, {})
	var edit := _edit(f, link)
	var source = candidate.get("_source")
	if not source is Dictionary or source.get("network") != get_instance_id() or source.get("fob") != id:
		return false
	if (not _same_link(link, source) or bool(link.get("wet", false)) != source.get("wet")
			or edit.get("points", PackedVector2Array()) != source.get("points")
			or bool(edit.get("manual", false)) != source.get("manual")
			or edit.get("owner", 0) != source.get("owner")):
		return false
	if (not candidate.get("points") is PackedVector2Array or not candidate.get("roads") is Array
			or not source.get("request") is Dictionary):
		return false
	var points: PackedVector2Array = candidate.points
	var request: Dictionary = source.request
	if request.has("upstream") and points != _waypoints(edit):
		return false
	var target := _edit_target(net, f, link, edit, points, request)
	if target.has("invalid"):
		return false
	var route := _prepare(net, f, link, edit, points, target)
	if (route.is_empty() or candidate.get("path") != route.path
			or candidate.get("editable_count") != route.editable_count
			or not _same_roads(candidate.roads, route.roads)):
		return false

	if _route_changed(link, edit, route, target):
		var followers := _followers(net, f)
		_install(net, f, link, route, target)
		_save_edit(net, f, link, edit, route, target, points)
		_update_followers(net, followers)
		net._haul_len.clear()
		net._recompute_live()
		_rebake(net)
	else:
		_save_edit(net, f, link, edit, route, target, points)
	return true


func _route_changed(link: Dictionary, edit: Dictionary, route: Dictionary,
		target: Dictionary) -> bool:
	return (bool(link.get("wet", false)) or not _same_roads(link.get("roads", []), route.roads)
			or (not target.is_empty() and (target.to != link.get("to")
			or target.get("owner", 0) != edit.get("owner", 0)
			or (target.at if target.has("owner") else null) != link.get("spur"))))


func _route_link(link: Dictionary, route: Dictionary, target: Dictionary) -> Dictionary:
	var updated := link.duplicate() if target.is_empty() else {"to": target.to}
	if target.has("owner"):
		updated["spur"] = target.at
	updated["roads"] = route.roads
	updated["wet"] = false
	return updated


func _install(net: SupplyNet, f: Fob, link: Dictionary, route: Dictionary,
		target: Dictionary) -> void:
	var id := f.get_instance_id()
	var updated := _route_link(link, route, target)
	updated["cross"] = net._crossings_of(route.roads)
	net.links[id] = updated
	net._road_owed.erase(id)
	if not route.fresh.is_empty():
		var keep := Fob.PAD * 0.5 + 2.0
		net._grade(route.fresh, [
			{"at": _xz(f.global_position), "r": keep},
			{"at": route.end, "r": SupplyNet.ROAD_W if updated.has("spur") else keep},
		])


func _save_edit(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		route: Dictionary, target: Dictionary, points: PackedVector2Array) -> void:
	var id := f.get_instance_id()
	var manual := not target.is_empty() or bool(edit.get("manual", false))
	if points.is_empty() and not manual:
		_edits.erase(id)
		return
	var original: Array = []
	if points.is_empty():
		original = _copy_roads(route.roads)
	elif target.is_empty():
		original = _copy_roads(link.get("roads", [])) if edit.is_empty() else edit.original
	_edits[id] = {
		"original": original,
		"applied": _link_ref(net.links[id]),
		"points": points.duplicate(),
		"tail": route.tail,
		"manual": manual,
		"owner": target.get("owner", 0),
	}


func _rebake(net: SupplyNet) -> void:
	net._rebake_roads()
	net._rg_built = false


func _network(f: Fob) -> SupplyNet:
	if not is_instance_valid(f) or not f.built or f.hp <= 0:
		return null
	var net := f.net as SupplyNet
	if not is_instance_valid(net) or not is_instance_valid(net.game):
		return null
	var arena = net.game.arena
	if arena == null or arena.plan == null or arena.field == null:
		return null
	if f.team != net._ours() or not net.fobs.has(f):
		return null
	return net


func _edit(f: Fob, link: Dictionary) -> Dictionary:
	var edit: Dictionary = _edits.get(f.get_instance_id(), {})
	if not edit.is_empty() and _same_link(link, edit.applied):
		return edit
	return {}


func _waypoints(edit: Dictionary) -> PackedVector2Array:
	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	return points if edit.get("owner", 0) == 0 else points.slice(0, points.size() - 1)


func _fob_from_id(id: int) -> Fob:
	return instance_from_id(id) as Fob if is_instance_id_valid(id) else null


func _edit_target(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, request: Dictionary) -> Dictionary:
	if request.has("upstream"):
		var to = request.upstream
		if (typeof(to) != TYPE_NIL and (typeof(to) != TYPE_OBJECT
				or not is_instance_valid(to) or not to is Fob)):
			return {"invalid": true}
		var at := _target_at(net, f, to)
		return {"at": at, "to": to} if at.is_finite() else {"invalid": true}
	var owner_id: int = request.get("joining", edit.get("owner", 0))
	if owner_id == 0:
		return {}
	var old_points: PackedVector2Array = edit.get("points", PackedVector2Array())
	if request.has("joining") or (not points.is_empty() and points[-1] == old_points[-1]):
		if points.is_empty() or not points[-1].is_finite():
			return {"invalid": true}
		var target := _join_target(net, f, owner_id, points[-1], {}, {}, false)
		return target if not target.is_empty() else {"invalid": true}
	# Removing the junction keeps the selected upstream, but restores its delivery point as the end.
	var to = link.get("to")
	if typeof(to) != TYPE_NIL and not is_instance_valid(to):
		return {"invalid": true}
	var at := _target_at(net, f, to)
	return {"at": at, "to": to} if at.is_finite() else {"invalid": true}


func _can_join(net: SupplyNet, f: Fob, owner: Fob, links: Dictionary, owners: Dictionary) -> bool:
	if owner == f or _network(owner) != net:
		return false
	if not _dependency_open(net, f, owner, links, owners):
		return false
	var link := _link_at(net, owner.get_instance_id(), links)
	var path := _full_path(net, owner, link, link.get("roads", []), links)
	return not path.is_empty() and not net._route_cut(path)


func _link_at(net: SupplyNet, id: int, links: Dictionary) -> Dictionary:
	return links.get(id, net.links.get(id, {}))


func _dependency_open(net: SupplyNet, f: Fob, upstream: Fob,
		links: Dictionary, owners: Dictionary) -> bool:
	var seen: Dictionary = {f.get_instance_id(): true}
	var walk = upstream
	while typeof(walk) != TYPE_NIL:
		if not is_instance_valid(walk) or _network(walk) != net:
			return false
		var id: int = walk.get_instance_id()
		if seen.has(id):
			return false
		seen[id] = true
		var link := _link_at(net, id, links)
		if link.get("roads", []).is_empty() or bool(link.get("wet", false)):
			return false
		var owner: int = owners[id] if owners.has(id) else _edit(walk, link).get("owner", 0)
		if owner != 0:
			walk = _fob_from_id(owner)
			if walk == null:
				return false
		else:
			walk = link.get("to")
	return true


func _join_target(net: SupplyNet, f: Fob, owner_id: int, at: Vector2, links: Dictionary,
		owners: Dictionary, follow: bool) -> Dictionary:
	var owner := _fob_from_id(owner_id)
	if not _can_join(net, f, owner, links, owners):
		return {}
	var link := _link_at(net, owner_id, links)
	var roads: Array = link.roads
	var nearest := INF
	var point := Vector2.INF
	var index := -1
	for i in roads.size():
		var road: TownPlan.Road = roads[i]
		var projection := Geometry2D.get_closest_point_to_segment(at, road.a, road.b)
		var distance := at.distance_squared_to(projection)
		if distance < nearest:
			nearest = distance
			point = projection
			index = i
	if index < 0 or (not follow and nearest > JOIN_EPSILON * JOIN_EPSILON):
		return {}
	# The editor already supplies a projection. Preserve it through preview and release.
	if not follow:
		point = at
	var first: TownPlan.Road = roads[index]
	var tail := _copy_roads(roads.slice(index + 1))
	if point != first.b:
		tail.push_front(_copy_road(first, point))
	return {"at": point, "to": link.get("to"), "owner": owner_id, "tail": tail}


func _followers(net: SupplyNet, f: Fob) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var by_parent: Dictionary = {}
	for base: Fob in net.fobs:
		if _network(base) != net:
			continue
		var id := base.get_instance_id()
		var link: Dictionary = net.links.get(id, {})
		var edit := _edit(base, link)
		var owner: int = edit.get("owner", 0)
		var upstream = link.get("to")
		var parent := owner
		if parent == 0 and is_instance_valid(upstream):
			parent = upstream.get_instance_id()
		if parent == 0:
			continue
		if not by_parent.has(parent):
			by_parent[parent] = []
		by_parent[parent].append({"fob": base, "link": link, "edit": edit, "owner": owner})

	# Ordinary upstream links relay changes to joins farther down the chain.
	var queue: Array[int] = [f.get_instance_id()]
	var seen := {f.get_instance_id(): true}
	var head := 0
	while head < queue.size():
		for child: Dictionary in by_parent.get(queue[head], []):
			var id: int = child.fob.get_instance_id()
			if seen.has(id):
				continue
			seen[id] = true
			queue.append(id)
			if child.owner != 0:
				result.append(child)
		head += 1
	return result


func _preview_followers(net: SupplyNet, f: Fob, route: Dictionary, target: Dictionary,
		link: Dictionary) -> int:
	var followers := _followers(net, f)
	if followers.is_empty():
		return 0
	var links := {f.get_instance_id(): _route_link(link, route, target)}
	var owners := {f.get_instance_id(): target.get("owner", 0)}
	for child: Dictionary in followers:
		links[child.fob.get_instance_id()] = {}
	var lost := 0
	for child: Dictionary in followers:
		var plan := _follow(net, child, links, owners)
		if plan.is_empty():
			lost += 1
		else:
			var id: int = child.fob.get_instance_id()
			links[id] = _route_link({}, plan.route, plan.target)
			owners[id] = child.owner
	return lost


func _follow(net: SupplyNet, child: Dictionary, links: Dictionary, owners: Dictionary) -> Dictionary:
	var f: Fob = child.fob
	if _network(f) != net:
		return {}
	var points: PackedVector2Array = child.edit.points.duplicate()
	var target := _join_target(net, f, child.owner, points[-1], links, owners, true)
	if target.is_empty():
		return {}
	points[-1] = target.at
	var route := _prepare(net, f, child.link, child.edit, points, target, links)
	return {} if route.is_empty() else {"target": target, "route": route, "points": points}


func _update_followers(net: SupplyNet, followers: Array[Dictionary]) -> void:
	# A native relink must not select an unresolved descendant from the old live set.
	for child: Dictionary in followers:
		var id: int = child.fob.get_instance_id()
		net.links.erase(id)
		net._road_owed.erase(id)
		_edits.erase(id)
	for child: Dictionary in followers:
		var f: Fob = child.fob
		if _network(f) != net:
			continue
		var plan := _follow(net, child, {}, {})
		if plan.is_empty():
			_recover(net, f)
		else:
			_install(net, f, {}, plan.route, plan.target)
			_save_edit(net, f, {}, child.edit, plan.route, plan.target, plan.points)


func _recover(net: SupplyNet, f: Fob) -> void:
	net._haul_len.clear()
	net._recompute_live()
	_rebake(net)
	net._relink_base(f, false)
	var id := f.get_instance_id()
	var link: Dictionary = net.links.get(id, {})
	var path := _full_path(net, f, link, link.get("roads", []))
	if (bool(link.get("wet", false)) or path.is_empty() or net._route_cut(path)
			or not _dependency_open(net, f, link.get("to"), {}, {})):
		net.links.erase(id)
		net._road_owed.erase(id)


func _gate_at(net: SupplyNet, f: Fob) -> Vector3:
	if f.team < 0 or f.team >= net.gates.size():
		return Vector3.INF
	return net.gates[f.team]


func _target_at(net: SupplyNet, f: Fob, to: Fob) -> Vector3:
	var gate := _gate_at(net, f)
	if not gate.is_finite() or typeof(to) == TYPE_NIL:
		return gate
	if (not is_instance_valid(to) or to == f or to.team != f.team
			or not to.built or to.hp <= 0 or not net.is_live(to)):
		return Vector3.INF

	if not _dependency_open(net, f, to, {}, {}):
		return Vector3.INF
	var seen: Dictionary = {f.get_instance_id(): true}
	var walk = to
	while typeof(walk) != TYPE_NIL:
		if not is_instance_valid(walk):
			return Vector3.INF
		var id: int = walk.get_instance_id()
		if seen.has(id):
			return Vector3.INF
		seen[id] = true
		var link: Dictionary = net.links.get(id, {})
		if link.is_empty():
			return Vector3.INF
		walk = link.get("to")
	return to.delivery_point()


func _prepare(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, target: Dictionary, links: Dictionary = {}) -> Dictionary:
	var roads: Array = link.get("roads", [])
	var path_link := link
	var start := _xz(f.delivery_point())
	var finish: Vector2
	var tail: Array = []
	if target.is_empty():
		if roads.is_empty():
			return {}
		finish = link.get("spur", roads.back().b)
		var count := _editable_count(link, roads, edit)
		if count < 0:
			return {}
		if count < roads.size():
			tail = edit.tail if edit.has("tail") else roads.slice(count)
	elif target.has("owner"):
		finish = target.at
		tail = target.tail
		path_link = {"to": target.to, "spur": finish}
	else:
		finish = _xz(target.at)
		path_link = {"to": target.to}

	# Query with finite coordinates so the rotation extension leaves door caches alone.
	var half: float = net.game.arena.half
	var outside := Vector2.ONE * (half + 1024.0)
	var all_obstacles := net._obstacles(outside, outside)
	var obstacles := net._obstacles(start, finish)
	if not _inside(start, half) or not _inside(finish, half):
		return {}
	for point in points:
		if not _inside(point, half) or SupplyNet._in_any(point, all_obstacles):
			return {}

	# Preserve a valid laid branch even if the current road graph favors a different path.
	if (target.has("owner") and target.owner == edit.get("owner", 0)
			and target.to == link.get("to") and finish == link.get("spur")
			and points == edit.get("points")):
		var count := _editable_count(link, roads, edit)
		if count > 0:
			var laid := roads.slice(0, count)
			if _clear_branch(net, laid, start, finish, obstacles, half):
				var retained := _candidate(net, f, path_link, laid + tail, [], tail, finish, links)
				if not retained.is_empty():
					return retained

	if points.is_empty() and target.is_empty():
		var original: Array = edit.get("original", roads)
		var previous := original.slice(0, original.size() - tail.size())
		if _clear_branch(net, previous, start, finish, obstacles, half):
			var restored := _candidate(net, f, path_link, previous + tail, [], tail, finish, links)
			if not restored.is_empty():
				return restored

	var branch: Array = []
	var at := start
	var legs := points.size() if target.has("owner") else points.size() + 1
	for i in legs:
		var goal := finish if i == points.size() else points[i]
		if at.distance_to(goal) < JOIN_EPSILON:
			return {}
		var leg := _leg(net, at, goal, obstacles)
		if not _clear_branch(net, leg, at, goal, obstacles, half):
			return {}
		branch.append_array(leg)
		at = goal
	var combined := branch if tail.is_empty() else branch + tail
	return _candidate(net, f, path_link, combined, branch, tail, finish, links)


func _candidate(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
		fresh: Array, tail: Array, finish: Vector2, links: Dictionary) -> Dictionary:
	var path := _full_path(net, f, link, roads, links)
	if path.is_empty() or net._route_cut(path):
		return {}
	return {"roads": roads, "path": path, "fresh": fresh, "tail": tail, "end": finish,
			"editable_count": roads.size() - tail.size()}


func _editable_count(link: Dictionary, roads: Array, edit: Dictionary) -> int:
	if not link.has("spur"):
		return roads.size()
	if edit.has("tail"):
		return roads.size() - edit.tail.size()
	return _spur_split(roads, link.spur)


func _spur_split(roads: Array, join: Vector2) -> int:
	for i in range(roads.size() - 1, -1, -1):
		if (roads[i].b as Vector2).distance_to(join) <= JOIN_EPSILON:
			if i + 1 == roads.size() or (roads[i + 1].a as Vector2).distance_to(join) <= SPUR_GAP:
				return i + 1
	return -1


func _leg(net: SupplyNet, start: Vector2, finish: Vector2, obstacles: Array) -> Array:
	var grid := _grid_for(net, start, finish)
	if grid != null:
		return net._grid_road(grid, start, finish, SupplyNet.ROAD_W, obstacles)

	var roads: Array = []
	var at := start
	for goal: Vector2 in net._route(start, finish, 0, obstacles):
		if at.distance_to(goal) >= 2.0:
			roads.append_array(net._bowed(at, goal, SupplyNet.ROAD_W, obstacles,
					Callable(), net._route_flat.has(goal)))
		elif at != goal:
			roads.append(TownPlan.Road.new(at, goal, SupplyNet.ROAD_W))
		at = goal
	return roads


func _grid_for(net: SupplyNet, a: Vector2, b: Vector2) -> RiverRoads:
	if net.river != null and net.river.covers(a) and net.river.covers(b):
		return net.river
	if net.rock_roads != null and net.rock_roads.covers(a) and net.rock_roads.covers(b):
		return net.rock_roads
	return null


func _clear_branch(net: SupplyNet, roads: Array, start: Vector2, finish: Vector2,
		obstacles: Array, half: float) -> bool:
	var previous := start
	for road: TownPlan.Road in roads:
		if not _inside(road.a, half) or not _inside(road.b, half):
			return false
		if previous.distance_to(road.a) > JOIN_EPSILON:
			return false
		if SupplyNet._first_hit(road.a, road.b, obstacles) != null:
			return false
		if road.link != RiverRoads.DECK_LINK:
			var grid := _grid_for(net, road.a, road.b)
			if grid != null and not grid.dry_line(road.a, road.b):
				return false
		previous = road.b
	return not roads.is_empty() and previous.distance_to(finish) <= JOIN_EPSILON


func _full_path(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
		links: Dictionary = {}) -> PackedVector3Array:
	var path := PackedVector3Array()
	var seen: Dictionary = {f.get_instance_id(): true}
	while true:
		if roads.is_empty() or not _crossings_open(net, roads):
			return PackedVector3Array()
		net._append_road_points(path, roads)
		var upstream = link.get("to")
		if typeof(upstream) == TYPE_NIL:
			break
		if not is_instance_valid(upstream) or not upstream.built or upstream.hp <= 0:
			return PackedVector3Array()
		var id: int = upstream.get_instance_id()
		if seen.has(id) or upstream.team != f.team or not net.fobs.has(upstream):
			return PackedVector3Array()
		seen[id] = true
		link = _link_at(net, id, links)
		if bool(link.get("wet", false)):
			return PackedVector3Array()
		roads = link.get("roads", [])
	path.reverse()
	return path if path.size() >= 2 else PackedVector3Array()


func _crossings_open(net: SupplyNet, roads: Array) -> bool:
	for road: TownPlan.Road in roads:
		if road.link != RiverRoads.DECK_LINK:
			continue
		if net.river == null:
			return false
		var bridge = net.river.bridge_at((road.a + road.b) * 0.5)
		if not is_instance_valid(bridge) or not RiverRoads.lorry_ok(bridge):
			return false
	return true


func _link_ref(link: Dictionary) -> Dictionary:
	return {"to": link.get("to"), "spur": link.get("spur"), "roads": link.get("roads")}


func _same_link(link: Dictionary, source: Dictionary) -> bool:
	return (link.get("to") == source.get("to") and link.get("spur") == source.get("spur")
			and is_same(link.get("roads"), source.get("roads")))


func _same_roads(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		var x := a[i] as TownPlan.Road
		var y := b[i] as TownPlan.Road
		if x == null or y == null:
			return false
		if (x.a != y.a or x.b != y.b or x.width != y.width or x.link != y.link
				or x.kind != y.kind or x.highway != y.highway or x.reach != y.reach
				or x.drawn != y.drawn or x.mapped != y.mapped):
			return false
	return true


func _copy_roads(roads: Array) -> Array:
	var copy: Array = []
	for road: TownPlan.Road in roads:
		copy.append(_copy_road(road, road.a))
	return copy


func _copy_road(road: TownPlan.Road, start: Vector2) -> TownPlan.Road:
	var segment := TownPlan.Road.new(start, road.b, road.width, road.highway, road.link, road.kind)
	segment.reach = road.reach
	segment.drawn = road.drawn
	segment.mapped = road.mapped
	return segment


func _inside(point: Vector2, half: float) -> bool:
	return point.is_finite() and absf(point.x) <= half and absf(point.y) <= half


func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
