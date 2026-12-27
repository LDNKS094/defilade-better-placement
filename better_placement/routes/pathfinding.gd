extends RefCounted

const OVERLAP_EPSILON := 0.05
const CELL_SIZE := 32.0
const VERTEX_STEP := 1.5

var _view: View
var _net_id := 0
var _fob_id := 0
var _base_count := 0
var _published: Array = []
var _branch: Array = []
var _claims: Array = []
var _gates: Array = []


class View extends RefCounted:
	var _search := SupplyNet.new()

	func _notification(what: int) -> void:
		if what == NOTIFICATION_PREDELETE:
			_search.free()

	func route(start: Vector2, finish: Vector2, obstacles: Array) -> PackedVector2Array:
		return _search._route(start, finish, 0, obstacles)

	func is_flat(point: Vector2) -> bool:
		return _search._route_flat.has(point)


func view_for(net: SupplyNet, state: Dictionary) -> View:
	var fob_id: int = state.get("id", 0)
	var reuse: bool = state.get("reuse", true)
	var plan: TownPlan = net.game.arena.plan
	var branch: Array = []
	var claims: Array = []
	if state.has("dirty"):
		_collect_filter(net, state, branch, claims)
	else:
		var roads: Array = state.roads
		var count := maxi(0, state.count)
		branch = roads.slice(0, count)
		claims = roads.slice(count)
		for id in net.links:
			if id != fob_id:
				claims.append_array(net.links[id].get("roads", []))
	var view: View
	if (reuse and _view != null and _net_id == net.get_instance_id() and _fob_id == fob_id
			and _base_count == net._base_roads and _published == plan.roads
			and _branch == branch and _claims == claims and _gates == net._gate_roads):
		view = _view
	else:
		view = _build(net, plan.roads, branch, claims)
		if reuse:
			_view = view
			_net_id = net.get_instance_id()
			_fob_id = fob_id
			_base_count = net._base_roads
			_published = plan.roads.duplicate()
			_branch = branch
			_claims = claims
			_gates = net._gate_roads.duplicate()
	view._search.keep_to_roads = net.keep_to_roads
	view._search.road_search_fast = net.road_search_fast
	return view


func _collect_filter(net: SupplyNet, filter: Dictionary, retired: Array, claims: Array) -> void:
	var constraints = filter.constraints
	var solver = filter.solver
	for id: int in net.links:
		var link: Dictionary = net.links[id]
		var roads: Array = link.get("roads", [])
		if not filter.dirty.has(id) or roads.is_empty():
			claims.append_array(roads)
			continue
		var f: Fob = constraints.fob_from_id(id)
		if f == null:
			claims.append_array(roads)
			continue
		var edit: Dictionary = constraints.visible_edit(net, constraints.edit_for(f, link))
		var detached: bool = solver.detached_spur(link, edit)
		var joining: bool = filter.state.get(id, {}).get("join", 0) != 0
		var direct: bool = filter.ends.has(id) or detached
		var replacing_tail: bool = joining or direct or edit.get("join", 0) != 0
		var count: int = solver.editable_count(link, roads, edit)
		if count < 0 or count > roads.size():
			# A native spur can lose its split point. Only a new target
			# lets the solver replace the now indivisible old route.
			var whole := retired if replacing_tail else claims
			whole.append_array(roads)
			continue
		var pinned: bool = filter.pins.has(id) and not detached and (joining or not direct)
		var prefix := claims if pinned else retired
		prefix.append_array(roads.slice(0, count))
		# A manual tail is a copy. Its originals, or other users of
		# those roads, claim any part that still belongs in the graph.
		var tail := retired if replacing_tail else claims
		tail.append_array(roads.slice(count))


func _build(net: SupplyNet, published: Array, branch: Array, claims: Array) -> View:
	var view := View.new()
	var search := view._search
	search.game = net.game
	search._rg_built = true
	var excluded := {}
	for road in branch:
		excluded[road] = true
	for road in net._gate_roads:
		excluded.erase(road)
	var by_cell := {}
	for road: TownPlan.Road in claims:
		excluded.erase(road)
		if road != null:
			for cell in _cells(road):
				if not by_cell.has(cell):
					by_cell[cell] = []
				by_cell[cell].append(road)

	var index := {}
	for i in published.size():
		var road := published[i] as TownPlan.Road
		if road == null or road.width < SupplyNet.ROAD_MIN_W:
			continue
		if i < net._base_roads or not excluded.has(road):
			_add_edge(search, index, road.a, road.b)
		else:
			for span in _shared_intervals(road, by_cell):
				_add_edge(search, index, road.a.lerp(road.b, span.x), road.a.lerp(road.b, span.y))
	return view


func _cells(road: TownPlan.Road) -> Array[Vector2i]:
	var rect := Rect2(road.a, Vector2.ZERO).expand(road.b).grow(OVERLAP_EPSILON)
	var first := Vector2i((rect.position / CELL_SIZE).floor())
	var last := Vector2i((rect.end / CELL_SIZE).floor())
	var cells: Array[Vector2i] = []
	for x in range(first.x, last.x + 1):
		for y in range(first.y, last.y + 1):
			cells.append(Vector2i(x, y))
	return cells


func _shared_intervals(road: TownPlan.Road, by_cell: Dictionary) -> Array[Vector2]:
	var spans: Array[Vector2] = []
	var delta := road.b - road.a
	var length := delta.length()
	if length <= OVERLAP_EPSILON:
		return spans
	var axis := delta / length
	var seen := {}
	for cell in _cells(road):
		for claim: TownPlan.Road in by_cell.get(cell, []):
			if seen.has(claim):
				continue
			seen[claim] = true
			var a := claim.a - road.a
			var b := claim.b - road.a
			if absf(axis.cross(a)) > OVERLAP_EPSILON or absf(axis.cross(b)) > OVERLAP_EPSILON:
				continue
			var lo := a.dot(axis)
			var hi := b.dot(axis)
			var from := maxf(0.0, minf(lo, hi))
			var to := minf(length, maxf(lo, hi))
			if to - from > OVERLAP_EPSILON:
				spans.append(Vector2(from / length, to / length))
	spans.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var merged: Array[Vector2] = []
	for span in spans:
		if not merged.is_empty() and span.x <= merged[-1].y:
			merged[-1] = Vector2(merged[-1].x, maxf(merged[-1].y, span.y))
		else:
			merged.append(span)
	return merged


func _add_edge(search: SupplyNet, index: Dictionary, a: Vector2, b: Vector2) -> void:
	# Use the stock quantization only for connectivity, after ownership
	# has been resolved. Never add a vertex without a traversable edge.
	var a_key := Vector2i(roundi(a.x / VERTEX_STEP), roundi(a.y / VERTEX_STEP))
	var b_key := Vector2i(roundi(b.x / VERTEX_STEP), roundi(b.y / VERTEX_STEP))
	if a_key == b_key:
		return
	var ia := search._rg_vertex(index, a)
	var ib := search._rg_vertex(index, b)
	var length := a.distance_to(b)
	search._rg_adj[ia].append([ib, length])
	search._rg_adj[ib].append([ia, length])
