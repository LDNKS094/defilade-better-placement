extends RefCounted

const JOIN_EPSILON := 0.05
const SPUR_GAP := 1.05
const BOW_MIN_SPAN := 2.0

var _route_warning_at: Dictionary = {}


func link_at(net: SupplyNet, id: int, links: Dictionary) -> Dictionary:
	return links.get(id, net.links.get(id, {}))


func indices_from_markers(markers: PackedInt32Array) -> PackedInt32Array:
	var indices := PackedInt32Array()
	for i in markers.size():
		if markers[i] != 0:
			indices.append(i)
	return indices


func edit_waypoint_ends(roads: Array, edit: Dictionary, count: int) -> PackedInt32Array:
	return waypoint_ends(roads, edit.get("points", PackedVector2Array()), count,
			indices_from_markers(edit.get("markers", PackedInt32Array())), edit.get("join", 0) != 0)


func waypoint_ends(roads: Array, points: PackedVector2Array, count: int,
		shared_indices: PackedInt32Array = PackedInt32Array(), branch: bool = false) -> PackedInt32Array:
	var ends := PackedInt32Array()
	if count < points.size() or count > roads.size():
		return ends
	var limit := count - int(branch)
	var slots := points.size() - int(branch)
	if branch:
		if points.is_empty():
			return ends
		var last: TownPlan.Road = roads[limit]
		if not (last.b.distance_to(points[-1]) <= JOIN_EPSILON):
			return ends

	var endpoint := 0
	for slot in slots:
		while endpoint < limit:
			var road: TownPlan.Road = roads[endpoint]
			if road.b.distance_to(points[slot]) <= JOIN_EPSILON:
				break
			endpoint += 1
		if endpoint == limit:
			return PackedInt32Array()
		ends.append(endpoint)
		endpoint += 1

	# Each host anchor must have the same endpoint in the earliest and latest
	# ordered matches. A branch's final join already has a reserved endpoint.
	if shared_indices.size() > int(branch):
		endpoint = limit - 1
		for slot in range(slots - 1, -1, -1):
			while endpoint > ends[slot]:
				var road: TownPlan.Road = roads[endpoint]
				if road.b.distance_to(points[slot]) <= JOIN_EPSILON:
					break
				endpoint -= 1
			if shared_indices.has(slot) and endpoint != ends[slot]:
				return PackedInt32Array()
			endpoint -= 1
	if branch:
		ends.append(limit)
	return ends


func retain_branch(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		target: Dictionary,
		links: Dictionary) -> Dictionary:
	# During loss handling, removing a constraint can leave a perfectly usable
	# installed branch even when the remaining waypoints cannot be replanned.
	if bool(link.get("wet", false)):
		return {}
	var roads: Array = link.get("roads", [])
	var count := editable_count(link, roads, edit)
	if count <= 0:
		return {}
	var branch := roads.slice(0, count)
	var tail := roads.slice(count)
	var path_link := link
	if not target.is_empty():
		if target.at != link.get("spur"):
			return {}
		tail = target.tail
		path_link = {"to": target.to, "spur": target.at}
	return _candidate(net, f, path_link, branch + tail, [], tail, branch.back().b, links)


func pin_route(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		target: Dictionary,
		links: Dictionary, site: Dictionary) -> Dictionary:
	var roads: Array = link.get("roads", [])
	var count := editable_count(link, roads, edit)
	if site.segment < 0 or site.segment >= count or count > roads.size():
		return {}
	var branch := roads.slice(0, count)
	var tail: Array = roads.slice(count) if target.is_empty() else target.tail
	var at: Vector2 = site.at
	var half: float = net.game.arena.half
	var outside := Vector2.ONE * (half + 1024.0)
	if (bool(link.get("wet", false)) or not _inside(at, half)
			or SupplyNet._in_any(at, net._obstacles(outside, outside))):
		return {}
	var road: TownPlan.Road = branch[site.segment]
	var fresh: Array = []
	if not site.existing and road.a != at and road.b != at:
		if road.link == RiverRoads.DECK_LINK:
			return {}
		var first := _copy_road(road, road.a, at)
		var second := _copy_road(road, at)
		branch[site.segment] = first
		branch.insert(site.segment + 1, second)
		fresh = [first, second]
	var combined := branch + tail
	var path_link := link if target.is_empty() else {"to": target.to, "spur": target.at}
	return _candidate(net, f, path_link, combined, fresh, tail, branch.back().b, links)


func prepare(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, target: Dictionary, links: Dictionary = {}, filter: Dictionary = {}) -> Dictionary:
	var roads: Array = link.get("roads", [])
	var old_count := editable_count(link, roads, edit)
	var path_link := link
	var start := xz(f.delivery_point())
	var finish: Vector2
	var tail: Array = []
	if target.is_empty():
		if roads.is_empty():
			return fail_route(f, start, start, "missing installed road")
		finish = link.get("spur", roads.back().b)
		if old_count < 0:
			return fail_route(f, start, finish, "missing installed branch boundary")
		tail = roads.slice(old_count)
	elif target.has("owner"):
		finish = target.at
		tail = target.tail
		path_link = {"to": target.to, "spur": finish}
	else:
		finish = xz(target.at)
		path_link = {"to": target.to}

	# Query with finite coordinates so the rotation extension leaves door caches alone.
	var half: float = net.game.arena.half
	if not _inside(start, half) or not _inside(finish, half):
		return fail_route(f, start, finish, "endpoint outside map")
	var outside := Vector2.ONE * (half + 1024.0)
	var all_obstacles := net._obstacles(outside, outside)
	var obstacles := net._obstacles(start, finish)
	var previous := start
	for point in points:
		if not _inside(point, half) or SupplyNet._in_any(point, all_obstacles):
			return fail_route(f, previous, point, "waypoint outside map or inside obstacle")
		previous = point

	var id := f.get_instance_id()
	var search_state := filter if not filter.is_empty() else {
		"id": id, "roads": roads, "count": old_count, "reuse": links.is_empty() and net.links.has(id)}
	var search := _search_leg.bind(net, search_state, obstacles, half)
	var upstream = path_link.get("to")
	var can_reuse: bool = old_count > 0 and old_count <= roads.size() and not link.get("wet", false)
	var can_arrive: bool = (can_reuse and not path_link.has("spur")
		and (not link.has("spur") or detached_spur(link, edit))
		and is_instance_valid(upstream) and upstream == link.get("to")
		and xz(upstream.delivery_point()).distance_to(finish) <= JOIN_EPSILON)
	var branch: Array = []
	var fresh: Array = []
	var recovery := {}
	var kept_start := 0
	var at := start
	var legs := points.size() if target.has("owner") else points.size() + 1
	for i in legs:
		var goal := finish if i == points.size() else points[i]
		var leg: Dictionary = search.call(at, goal)
		var reason: String = leg.reason
		if (can_reuse and (reason == "no path" or reason == "road hits obstacle")
				and (i == 0 or (i == legs - 1 and can_arrive))):
			if recovery.is_empty():
				recovery = _delivery_obstacles(net, f.team, obstacles)
			if not recovery.soft.is_empty():
				var prefix: Array = []
				var suffix: Array = []
				if i == 0:
					# Stop at the old editable branch. An active join keeps its anchor as a waypoint.
					var limit := old_count - int(link.has("spur") and path_link.has("spur"))
					prefix = _delivery_stub(net, roads, limit, at, goal, recovery, half)
				if i == legs - 1 and can_arrive:
					suffix = _delivery_stub(net, roads, old_count, goal, at, recovery, half, true)
				var rescued := _retry_delivery_leg(search, at, goal, prefix, suffix,
						old_count - kept_start)
				if not rescued.is_empty():
					# Complete installed segments keep their existing grading records.
					branch.append_array(rescued.prefix)
					branch.append_array(rescued.roads)
					branch.append_array(rescued.suffix)
					fresh.append_array(rescued.roads)
					kept_start += rescued.prefix.size()
					at = goal
					continue
		if not reason.is_empty():
			return fail_route(f, at, goal, reason)
		branch.append_array(leg.roads)
		fresh.append_array(leg.roads)
		at = goal
	var combined := branch if tail.is_empty() else branch + tail
	return _candidate(net, f, path_link, combined, fresh, tail, finish, links, true)


func _search_leg(start: Vector2, finish: Vector2, net: SupplyNet, state: Dictionary,
		obstacles: Array, half: float) -> Dictionary:
	if start.distance_to(finish) < JOIN_EPSILON:
		return {"reason": "endpoints too close"}
	var grid := _grid_for(net, start, finish)
	var roads: Array
	if grid != null:
		roads = net._grid_road(grid, start, finish, SupplyNet.ROAD_W, obstacles)
	else:
		if not state.has("view"):
			if not net.has_method("_bf_route_view"):
				return {"reason": "missing road graph"}
			state.view = net.call("_bf_route_view", state)
		if state.view == null:
			return {"reason": "missing road graph"}
		roads = _leg(net, state.view, start, finish, obstacles)
	var reason := _branch_failure(net, roads, start, finish, obstacles, half)
	if grid != null and reason == "road misses endpoint":
		if _finish_grid_leg(net, grid, roads, start, finish, obstacles, half):
			reason = _branch_failure(net, roads, start, finish, obstacles, half)
	return {"roads": roads, "reason": reason}


func _finish_grid_leg(net: SupplyNet, grid: RiverRoads, roads: Array,
		start: Vector2, finish: Vector2, obstacles: Array, half: float) -> bool:
	var tail: TownPlan.Road = roads.back()
	var gap := tail.b.distance_to(finish)
	if gap <= JOIN_EPSILON or gap >= BOW_MIN_SPAN:
		return false
	# _grid_road can lose its final land hop because _bowed omits spans under 2 m.
	# Recover only a real land destination and apply the same native segment checks.
	var legs: Array = grid.route(start, finish, obstacles)
	if legs.is_empty():
		return false
	var land: PackedVector2Array = legs.back().get("land", PackedVector2Array())
	if land.size() < 2 or land[-1] != finish or not _inside(finish, half):
		return false
	if not grid.dry_line(tail.b, finish) or SupplyNet._hits(tail.b, finish, SupplyNet._unpack(obstacles)):
		return false
	var keep = net.road_keep
	if keep != null and keep.asks(grid) and not keep.clear(tail.b, finish):
		return false
	roads.append(TownPlan.Road.new(tail.b, finish, SupplyNet.ROAD_W, false, -1))
	return true


func _delivery_obstacles(net: SupplyNet, team: int, obstacles: Array) -> Dictionary:
	var hard := obstacles.duplicate()
	var soft: Array = []
	var footprints: Array = []
	for facility: Facility in net.facilities:
		if not is_instance_valid(facility) or facility.team != team or facility.kind == Facility.Kind.DOCKS:
			continue
		var footprint: Rect2 = facility.footprint_rect()
		var padded: Array = [footprint.grow(SupplyNet.BASE_CLEAR)]
		var solid: Array = [footprint]
		if (net.has_method("_bf_obstacle") and net.game.map.has_method("_bf_solid")
				and facility.has_method("_bf_begin_setup")):
			net.call("_bf_obstacle", padded, padded[0], facility)
			net.call("_bf_obstacle", solid, footprint, facility)
		var found := false
		for rect in padded:
			var index := hard.find(rect)
			if index >= 0:
				soft.append(rect)
				hard.remove_at(index)
				found = true
		if found:
			footprints.append_array(solid)
	hard.append_array(footprints)
	return {"hard": hard, "soft": soft, "all": obstacles}


func _delivery_stub(net: SupplyNet, roads: Array, count: int, door: Vector2, goal: Vector2,
		obstacles: Dictionary, half: float, reverse := false) -> Array:
	var stub: Array = []
	var at := door
	for i in count:
		var road: TownPlan.Road = roads[count - 1 - i if reverse else i]
		var from: Vector2 = road.b if reverse else road.a
		var to: Vector2 = road.a if reverse else road.b
		if i == 0 and SupplyNet._first_hit(from, to, obstacles.soft) == null:
			return []
		if (at.distance_to(from) > JOIN_EPSILON or not _inside(from, half) or not _inside(to, half)
				or road.link == RiverRoads.DECK_LINK
				or SupplyNet._first_hit(from, to, obstacles.hard) != null):
			return []
		if (to.distance_to(goal) > JOIN_EPSILON
				and Geometry2D.get_closest_point_to_segment(goal, from, to).distance_to(goal) <= JOIN_EPSILON):
			return []
		var grid := _grid_for(net, from, to)
		if grid != null and not grid.dry_line(from, to):
			return []
		if reverse:
			stub.push_front(road)
		else:
			stub.append(road)
		if not SupplyNet._in_any(to, obstacles.all):
			return stub
		at = to
	return []


func _retry_delivery_leg(search: Callable, start: Vector2, finish: Vector2, prefix: Array,
		suffix: Array, budget: int) -> Dictionary:
	for use in [Vector2i(1, 0), Vector2i(0, 1), Vector2i(1, 1)]:
		if (use.x != 0 and prefix.is_empty()) or (use.y != 0 and suffix.is_empty()):
			continue
		if use.x * prefix.size() + use.y * suffix.size() > budget:
			continue
		var at: Vector2 = start if use.x == 0 else prefix.back().b
		var goal: Vector2 = finish if use.y == 0 else suffix.front().a
		var leg: Dictionary = search.call(at, goal)
		if use.x + use.y == 1 and at.distance_to(goal) <= JOIN_EPSILON:
			leg = {"roads": [], "reason": ""}
		if leg.reason.is_empty():
			return {"roads": leg.roads, "prefix": prefix if use.x != 0 else [],
				"suffix": suffix if use.y != 0 else []}
	return {}


func fail_route(f: Fob, start: Vector2, finish: Vector2, reason: String) -> Dictionary:
	var now := Time.get_ticks_msec()
	var id := f.get_instance_id()
	if now >= _route_warning_at.get(id, 0):
		_route_warning_at[id] = now + 4000
		push_warning("Better Placement route %s #%d: %s -> %s (%s)" % [f.name, id, start, finish, reason])
	return {}


func _candidate(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
		fresh: Array, tail: Array, finish: Vector2, links: Dictionary, diagnose := false) -> Dictionary:
	var path := full_path(net, f, link, roads, links)
	if path.is_empty() or net._route_cut(path):
		if diagnose:
			var reason := "upstream path or crossing unavailable" if path.is_empty() else "native route cut"
			return fail_route(f, xz(f.delivery_point()), finish, reason)
		return {}
	return {"roads": roads, "path": path, "fresh": fresh, "end": finish,
			"editable_count": roads.size() - tail.size()}


func editable_count(link: Dictionary, roads: Array, edit: Dictionary) -> int:
	if not link.has("spur") or detached_spur(link, edit):
		return roads.size()
	if edit.has("editable_count"):
		return edit.editable_count
	return _spur_split(roads, link.spur)


func detached_spur(link: Dictionary, edit: Dictionary) -> bool:
	# A manual spur without its join group still carries traffic on the copied tail.
	return link.has("spur") and edit.get("manual", false) and edit.get("join", 0) == 0


func _spur_split(roads: Array, join: Vector2) -> int:
	for i in range(roads.size() - 1, -1, -1):
		if (roads[i].b as Vector2).distance_to(join) <= JOIN_EPSILON:
			if i + 1 == roads.size() or (roads[i + 1].a as Vector2).distance_to(join) <= SPUR_GAP:
				return i + 1
	return -1


func _leg(net: SupplyNet, view, start: Vector2, finish: Vector2, obstacles: Array) -> Array:
	var roads: Array = []
	var goals: PackedVector2Array = view.route(start, finish, obstacles)
	var last := goals.size() - 1
	if last < 0 or goals[last].distance_to(finish) > JOIN_EPSILON:
		return roads
	# Trim only the ends, measuring from the fixed leg endpoints.
	var first := 0
	while first < last and goals[first].distance_to(start) <= JOIN_EPSILON:
		first += 1
	while last > first and goals[last - 1].distance_to(finish) <= JOIN_EPSILON:
		last -= 1
	var at := start
	for i in range(first, last + 1):
		var goal := finish if i == last else goals[i]
		if at.distance_to(goal) >= BOW_MIN_SPAN:
			roads.append_array(net._bowed(at, goal, SupplyNet.ROAD_W, obstacles,
					Callable(), view.is_flat(goal)))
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


func _branch_failure(net: SupplyNet, roads: Array, start: Vector2, finish: Vector2,
		obstacles: Array, half: float) -> String:
	if roads.is_empty():
		return "no path"
	var previous := start
	for road: TownPlan.Road in roads:
		if not _inside(road.a, half) or not _inside(road.b, half):
			return "road outside map"
		if previous.distance_to(road.a) > JOIN_EPSILON:
			return "road is discontinuous"
		if SupplyNet._first_hit(road.a, road.b, obstacles) != null:
			return "road hits obstacle"
		if road.link != RiverRoads.DECK_LINK:
			var grid := _grid_for(net, road.a, road.b)
			if grid != null and not grid.dry_line(road.a, road.b):
				return "road crosses blocked terrain"
		previous = road.b
	return "" if previous.distance_to(finish) <= JOIN_EPSILON else "road misses endpoint"


func full_path(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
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
		link = link_at(net, id, links)
		if bool(link.get("wet", false)):
			return PackedVector3Array()
		roads = link.get("roads", [])
	path.reverse()
	return path if path.size() >= 2 else PackedVector3Array()


func _crossings_open(net: SupplyNet, roads: Array) -> bool:
	# Bridge approaches do not always resolve to a deck.
	return SupplyNet._crossings_ok({"cross": net._crossings_of(roads)})


func same_roads(a: Array, b: Array) -> bool:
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


func copy_roads(roads: Array) -> Array:
	var copy: Array = []
	for road: TownPlan.Road in roads:
		copy.append(_copy_road(road, road.a))
	return copy


func _copy_road(road: TownPlan.Road, start: Vector2, end := Vector2.INF) -> TownPlan.Road:
	var finish: Vector2 = end if end.is_finite() else road.b
	var segment := TownPlan.Road.new(start, finish, road.width, road.highway, road.link, road.kind)
	segment.reach = road.reach
	segment.drawn = road.drawn
	segment.mapped = road.mapped
	return segment


func _inside(point: Vector2, half: float) -> bool:
	return point.is_finite() and absf(point.x) <= half and absf(point.y) <= half


func xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
