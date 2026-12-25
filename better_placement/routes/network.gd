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
	return {"roads": _copy_roads(roads), "points": edit.get("points", PackedVector2Array()),
			"path": path, "editable_count": maxi(0, _editable_count(link, roads, edit))}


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
	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	return _preview(net, f, link, edit, points, {"at": at, "to": to})


func is_manual(f: Fob) -> bool:
	var net := _network(f)
	if net == null:
		return false
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	return bool(_edit(f, link).get("manual", false))


func restore_auto(f: Fob) -> bool:
	var net := _network(f)
	if net == null or Net.puppet() or f.team < 0 or f.team >= net.gates.size():
		return false
	var id := f.get_instance_id()
	var link: Dictionary = net.links.get(id, {})
	if not bool(_edit(f, link).get("manual", false)):
		return false

	# The native grid search selects from live FOBs, including downstream ones.
	var excluded: Array[int] = []
	for to: Fob in net.fobs:
		if (is_instance_valid(to) and to != f and to.team == f.team and net.is_live(to)
				and not _target_at(net, f, to).is_finite()):
			excluded.append(to.get_instance_id())
	for other_id in excluded:
		net._live.erase(other_id)
	var door := f.delivery_point() - f.global_position
	var restored := net._relink_base(f)
	if restored:
		_edits.erase(id)
		net._road_owed.erase(id)
		net._haul_len.clear()
		net._rebake_roads()
		net._rg_built = false
	elif f.house == null and f.delivery_point() - f.global_position != door:
		f.set_door(door)
	net._recompute_live()
	return restored


func preview(f: Fob, points: PackedVector2Array) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var link: Dictionary = net.links.get(f.get_instance_id(), {})
	return _preview(net, f, link, _edit(f, link), points)


func _preview(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, target: Dictionary = {}) -> Dictionary:
	var route := _prepare(net, f, link, edit, points, target)
	if route.is_empty():
		return {}
	var source := _link_ref(link)
	source["network"] = get_instance_id()
	source["fob"] = f.get_instance_id()
	source["manual"] = bool(edit.get("manual", false))
	if not target.is_empty():
		source["upstream"] = target.to
	source["wet"] = bool(link.get("wet", false))
	source["points"] = edit.get("points", PackedVector2Array())
	# Native shared tail segments are read-only to consumers of the preview.
	var roads: Array = route.roads
	if route.fresh.is_empty() and not edit.is_empty():
		# The restored branch may reference the original snapshot.
		roads = _copy_roads(roads.slice(0, route.editable_count)) + route.tail
	return {"roads": roads, "points": points, "path": route.path,
			"editable_count": route.editable_count, "_source": source}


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
			or bool(edit.get("manual", false)) != source.get("manual")):
		return false
	if not candidate.get("points") is PackedVector2Array or not candidate.get("roads") is Array:
		return false
	var points: PackedVector2Array = candidate.points
	var target: Dictionary = {}
	if source.has("upstream"):
		var to = source.upstream
		if (typeof(to) != TYPE_NIL and (typeof(to) != TYPE_OBJECT
				or not is_instance_valid(to) or not to is Fob)) or points != source.points:
			return false
		var at := _target_at(net, f, to)
		if not at.is_finite():
			return false
		target = {"at": at, "to": to}

	var route := _prepare(net, f, link, edit, points, target)
	if (route.is_empty() or candidate.get("path") != route.path
			or candidate.get("editable_count") != route.editable_count
			or not _same_roads(candidate.roads, route.roads)):
		return false

	var old_roads: Array = link.get("roads", [])
	if (not target.is_empty() or not _same_roads(old_roads, route.roads)
			or bool(link.get("wet", false))):
		var updated := link.duplicate() if target.is_empty() else {"to": target.to}
		updated["roads"] = route.roads
		updated["cross"] = net._crossings_of(route.roads)
		updated["wet"] = false
		net.links[id] = updated
		net._road_owed.erase(id)
		net._haul_len.clear()
		net._recompute_live()

		if not route.fresh.is_empty():
			var keep := Fob.PAD * 0.5 + 2.0
			net._grade(route.fresh, [
				{"at": _xz(f.global_position), "r": keep},
				{"at": route.end, "r": SupplyNet.ROAD_W if updated.has("spur") else keep},
			])
		net._rebake_roads()
		net._rg_built = false

	var manual := not target.is_empty() or bool(edit.get("manual", false))
	if points.is_empty() and not manual:
		_edits.erase(id)
	else:
		var original: Array = []
		if points.is_empty():
			original = _copy_roads(route.roads)
		elif target.is_empty():
			original = _copy_roads(old_roads) if edit.is_empty() else edit.original
		_edits[id] = {
			"original": original,
			"applied": _link_ref(net.links[id]),
			"points": points.duplicate(),
			"tail": route.tail,
			"manual": manual,
		}
	return true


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
		points: PackedVector2Array, target: Dictionary = {}) -> Dictionary:
	var roads: Array = link.get("roads", [])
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
	else:
		finish = _xz(target.at)
		link = {"to": target.to}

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

	if points.is_empty() and target.is_empty():
		var original: Array = edit.get("original", roads)
		var previous := original.slice(0, original.size() - tail.size())
		if _clear_branch(net, previous, start, finish, obstacles, half):
			var restored := _candidate(net, f, link, previous + tail, [], tail, finish)
			if not restored.is_empty():
				return restored

	var branch: Array = []
	var at := start
	for i in range(points.size() + 1):
		var goal := finish if i == points.size() else points[i]
		if at.distance_to(goal) < JOIN_EPSILON:
			return {}
		var leg := _leg(net, at, goal, obstacles)
		if not _clear_branch(net, leg, at, goal, obstacles, half):
			return {}
		branch.append_array(leg)
		at = goal
	var combined := branch if tail.is_empty() else branch + tail
	return _candidate(net, f, link, combined, branch, tail, finish)


func _candidate(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
		fresh: Array, tail: Array, finish: Vector2) -> Dictionary:
	var path := _full_path(net, f, link, roads)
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


func _full_path(net: SupplyNet, f: Fob, link: Dictionary, roads: Array) -> PackedVector3Array:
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
		link = net.links.get(id, {})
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
		var segment := TownPlan.Road.new(road.a, road.b, road.width, road.highway, road.link, road.kind)
		segment.reach = road.reach
		segment.drawn = road.drawn
		segment.mapped = road.mapped
		copy.append(segment)
	return copy


func _inside(point: Vector2, half: float) -> bool:
	return point.is_finite() and absf(point.x) <= half and absf(point.y) <= half


func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
