extends SupplyNet

# SupplyNet extension. FobDoors is static, but delegates costs, roads and
# obstacle queries to the active network.
var _bf_slice: Callable
var _bf_run
var _bf_back_at := Vector3.INF

var _bf_route_search: RefCounted
var _bf_route_network: RefCounted:
	set(value):
		if _bf_route_network != value:
			_bf_pending_route_reconcile = false
		_bf_route_network = value
var _bf_pending_route_reconcile := false


func _bf_queue_route_reconcile() -> void:
	if _bf_route_network == null or _bf_route_network.get("split_mode") or _bf_pending_route_reconcile:
		return
	_bf_pending_route_reconcile = true
	_bf_reconcile_routes.call_deferred()


func _bf_reconcile_routes() -> void:
	if _bf_pending_route_reconcile and _bf_route_network != null:
		_bf_route_network.call(&"reconcile", self)
	_bf_pending_route_reconcile = false


func _bf_reconcile_crossings() -> void:
	# The next replay event may remove a host before a deferred callback runs.
	if _bf_route_network != null:
		_bf_route_network.call(&"reconcile", self)


func on_fob_lost(f: Fob, quiet := false) -> void:
	var tracked := fobs.has(f)
	super.on_fob_lost(f, quiet)
	if (tracked and is_instance_valid(f) and not fobs.has(f) and f.is_queued_for_deletion()
			and _bf_route_network != null):
		_bf_route_network.call("release_fob", f)


func _bf_route_view(state: Dictionary):
	if _bf_route_search == null:
		return null
	return _bf_route_search.call("view_for", self, state)

func _bf_obstacle(rects: Array, rect: Rect2, building: Node3D) -> void:
	var turn := building.global_basis
	if is_zero_approx(turn.z.x) or is_zero_approx(turn.z.z):
		return
	var i := rects.find(rect)
	if i < 0:
		return
	rects.remove_at(i)
	var size := Vector3(rect.size.x, 1.0, rect.size.y)
	for strip: AABB in _bf_slice.call(building.global_position, turn, size, 0.9):
		rects.append(Rect2(strip.position.x, strip.position.z, strip.size.x, strip.size.z))

func _obstacles(from := Vector2.INF, to := Vector2.INF) -> Array:
	var rects := super._obstacles(from, to)
	if game.map.has_method("_bf_solid"):
		for fac: Facility in facilities:
			if is_instance_valid(fac) and fac.has_method("_bf_begin_setup") and fac.kind != Facility.Kind.DOCKS:
				_bf_obstacle(rects, fac.footprint_rect().grow(BASE_CLEAR), fac)
	# FobDoors starts a new query without endpoints and removes its own
	# uncut rectangle by value. An unsuccessful search never calls set_door.
	if from.is_finite() or to.is_finite():
		_bf_turn_bases(rects, null)
	else:
		for f: Fob in fobs:
			if is_instance_valid(f) and f.has_method("_bf_gate"):
				f.call("_bf_clear_gates")
	return rects

func _bf_turn_bases(rects: Array, skip: Fob) -> void:
	if not game.map.has_method("_bf_solid"):
		return
	for f: Fob in fobs:
		if f != skip and is_instance_valid(f) and f.has_method("_bf_gate") and f.hesco != null:
			_bf_obstacle(rects, f.road_rect().grow(GRADE_W * 0.5), f)

func _bf_near_gate(point: Vector2):
	for f: Fob in fobs:
		if not is_instance_valid(f) or not f.has_method("_bf_gate") or f.hesco == null:
			continue
		var p := point - Vector2(f.global_position.x, f.global_position.z)
		var gate := Vector3(p.x, 0, p.y)
		for local: Vector3 in f.get("_bf_offsets"):
			if gate.distance_squared_to(local) < 0.000001 or gate.distance_squared_to(f.global_basis * local) < 0.000001:
				return f
	return null

# Raw door offsets are the identifiers passed to set_door(). Reuse them
# for the open world gates, including gates missed by the native prefilter.
func _bf_order(f, to: Vector3) -> void:
	var centre: Vector3 = f.global_position
	var rects: Array = FobDoors._off(self, f)
	var slots: Array[Vector3] = []
	for local: Vector3 in f._bf_offsets:
		if FobDoors.open(self, centre, centre + local, rects):
			slots.append(local)
	_bf_turn_bases(rects, f)
	var choices := []
	for local: Vector3 in f._bf_offsets:
		var offset: Vector3 = f.global_basis * local
		var point := centre + offset
		if FobDoors.open(self, centre, point, rects):
			var cost := super._way(point, to)
			choices.append({"offset": offset, "slot": local,
					"cost": cost if cost < INF else 1.0e9 + point.distance_to(to)})
	choices.sort_custom(func(a, b): return a.cost < b.cost)
	f._bf_extra = choices.slice(slots.size())
	# Preserve the native identifiers whenever the same doors are open.
	var missing := []
	for choice: Dictionary in choices.slice(0, slots.size()):
		if slots.has(choice.slot):
			f._bf_choices[choice.slot] = choice
			slots.erase(choice.slot)
		else:
			missing.append(choice)
	for key in slots:
		f._bf_choices[key] = missing.pop_front() if not missing.is_empty() else {}

func _way(from: Vector3, to: Vector3) -> float:
	var f = _bf_near_gate(Vector2(from.x, from.z))
	if f == null or not FobDoors.on:
		return super._way(from, to)
	var key: Vector3 = f._bf_local_gate(from - f.global_position)
	if not key.is_finite():
		return super._way(from, to)
	if f._bf_choices.is_empty():
		_bf_order(f, to)
	return f._bf_choices.get(key, {}).get("cost", INF)

func _road_between(from: Vector2, to: Vector2, width: float) -> Array:
	var f = _bf_near_gate(from)
	if f == null or not FobDoors.on or FobDoors.hung(self, f):
		return super._road_between(from, to, width)
	var c: Vector3 = f.global_position
	var rel := from - Vector2(c.x, c.z)
	var key: Vector3 = f._bf_local_gate(Vector3(rel.x, 0, rel.y))
	var direct: bool = f._bf_choices.is_empty()
	if direct:
		_bf_order(f, Vector3(to.x, 0, to.y))
	# Spur connections already start at the selected world-space door.
	# With no native candidates, best_road only tries the old door once.
	if not f._bf_choices.is_empty() and (direct or not f._bf_choices.has(key)):
		for choice: Dictionary in f._bf_choices.values() + f._bf_extra:
			if not choice.is_empty() and choice.offset.distance_squared_to(Vector3(rel.x, 0, rel.y)) < 0.000001:
				f._bf_clear_gates()
				return super._road_between(from, to, width)
		f._bf_clear_gates()
		return []
	var entry: Dictionary = f._bf_choices.get(key, {})
	while not entry.is_empty() or not f._bf_extra.is_empty():
		if entry.is_empty():
			entry = f._bf_extra.pop_front()
		var p: Vector3 = c + entry.offset
		var road := super._road_between(Vector2(p.x, p.z), to, width)
		if not road.is_empty():
			if f._bf_choices.has(key):
				f._bf_choices[key] = entry
			else:
				f.set_door(entry.offset)
			return road
		entry = {}
	return []

# Keep the original trip state machine. It asks for the home path only
# when a truck switches direction or resumes a stranded trip.
func _tick_run(f: Fob, run: Dictionary, delta: float) -> void:
	_bf_run = run
	super._tick_run(f, run, delta)
	_bf_run = null

func _way_back(v: Vehicle, f: Fob, inbound: bool) -> PackedVector3Array:
	var back := super._way_back(v, f, inbound)
	if not inbound:
		_bf_back_at = back[back.size() - 1]
	return back

func _haul_home(f: Fob) -> PackedVector3Array:
	var home := super._haul_home(f)
	var at := _bf_back_at
	_bf_back_at = Vector3.INF
	if _bf_run != null:
		var truck: Vehicle = _bf_run.get("truck")
		at = truck.global_position
	if not at.is_finite() or home.size() < 2 or not FobDoors.on or not f.has_method("_bf_gate") or f.hesco == null:
		return home
	return _bf_home_by(f, at, home)

func _bf_ring_path(f: Fob, d: float, s: float, t: float, way: int) -> PackedVector3Array:
	var length := fposmod((t - s) * way, 8.0 * d)
	var step := 2.0 * d
	var corner := (ceilf(s / step) if way > 0 else floorf(s / step)) * step
	var stops := [s]
	while absf(corner - s) < length:
		stops.append(corner)
		corner += way * step
	stops.append(t)
	var points := PackedVector3Array()
	for u in stops:
		var q := FobDoors._ring_at(u, d)
		var w := f.to_global(Vector3(q.x, 0, q.y))
		w.y = 0.0
		if points.is_empty() or points[-1].distance_to(w) > 0.6:
			points.append(w)
	return points

func _bf_home_by(f: Fob, at: Vector3, road: PackedVector3Array) -> PackedVector3Array:
	var p := f.to_local(at)
	var door := f.delivery_point()
	var local := f.to_local(door)
	var start := Vector2(p.x, p.z)
	var end := Vector2(local.x, local.z)
	var origin := Vector2(road[0].x, road[0].z)
	if start.distance_to(end) < FobDoors.AT_STAND or origin.distance_to(Vector2(door.x, door.z)) > 4.0:
		return road
	var here := Vector2(at.x, at.z)
	for i in range(1, road.size()):
		var a := Vector2(road[i - 1].x, road[i - 1].z)
		var b := Vector2(road[i].x, road[i].z)
		if Geometry2D.get_closest_point_to_segment(here, a, b).distance_to(here) < 3.0:
			return road
	var r := f.road_rect().grow(FobDoors.RING_M)
	var c := f.global_position
	if r.has_point(Vector2(c.x, c.z) + start):
		var d := absf(FobDoors.offs(f)[0].z)
		var s := FobDoors._ring_s(start, d)
		var t := FobDoors._ring_s(end, d)
		var forward := fposmod(t - s, 8.0 * d)
		var rects := FobDoors._off(self, f)
		_bf_turn_bases(rects, f)
		var boxes := SupplyNet._unpack(rects)
		var sign_first := 1 if forward <= 4.0 * d else -1
		for way: int in [sign_first, -sign_first]:
			var points := _bf_ring_path(f, d, s, t, way)
			var ok := true
			for i in range(1, points.size()):
				if i == points.size() - 1 and not FobDoors.open(self, c, door, rects):
					break
				var a := Vector2(points[i - 1].x, points[i - 1].z)
				var b := Vector2(points[i].x, points[i].z)
				if not FobDoors.open(self, c, points[i], rects) or SupplyNet._hits(a, b, boxes):
					ok = false
					break
			if ok:
				points.append_array(road)
				return points
	# A zero-length first leg keeps the outer native home_by from adding
	# a second, axis-aligned detour after both rotated choices failed.
	road.insert(0, at)
	return road
