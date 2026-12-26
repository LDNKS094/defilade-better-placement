extends RefCounted

var _pending := {}
var _way_id := 0


func retire(net: SupplyNet, retired: Array) -> void:
	if retired.is_empty():
		return
	var way: WayField = net.game.arena.way
	if way == null:
		return
	var way_id := way.get_instance_id()
	if _way_id != way_id:
		_pending.clear()
		_way_id = way_id
	for roads: Array in retired:
		_collect_runs(net, roads, _pending)
	if not _pending.is_empty():
		_retire_or_wait(net, way)


func _retire_or_wait(net: SupplyNet, way: WayField) -> void:
	var game = net.game
	# Queued clear_way work still refers to indices in WayField.segs.
	if game.raise_owed.owed():
		var frame: Signal = game.get_tree().process_frame
		var retry := _retry.bind(net.get_instance_id(), _way_id)
		if not frame.is_connected(retry):
			frame.connect(retry, Object.CONNECT_ONE_SHOT)
		return
	_prune(net, way)
	_pending.clear()


func _retry(net_id: int, way_id: int) -> void:
	if _way_id != way_id or _pending.is_empty():
		return
	var net := instance_from_id(net_id) as SupplyNet
	var game = net.game if is_instance_valid(net) else null
	if (not is_instance_valid(game) or not game.is_inside_tree() or game.is_queued_for_deletion()
			or game.supply != net or game.arena == null):
		_pending.clear()
		return
	var way: WayField = game.arena.way
	if way == null or way.get_instance_id() != way_id:
		_pending.clear()
		return
	_retire_or_wait(net, way)


func _prune(net: SupplyNet, way: WayField) -> void:
	var live := {}
	for link: Dictionary in net.links.values():
		var roads: Array = link.get("roads", [])
		_collect_runs(net, roads, live, true)
	for road: TownPlan.Road in net._gate_roads:
		live[_segment(road.a, road.b)] = true

	var segments: Array = way.segs
	var kept := 0
	for seg in segments:
		if seg.w == SupplyNet.GRADE_W:
			var key := _segment(seg.a, seg.b)
			# Keep one copy of retired geometry that the current road network still uses.
			if _pending.has(key) and not live.erase(key):
				continue
		segments[kept] = seg
		kept += 1
	if kept < segments.size():
		segments.resize(kept)
		way._cells.clear()
		way._filed = 0


func _collect_runs(net: SupplyNet, roads: Array, geometry: Dictionary, protect := false) -> void:
	if roads.is_empty():
		return
	var river := net.river != null
	if protect and river:
		for road: TownPlan.Road in roads:
			geometry[_segment(road.a, road.b)] = true
	var runs: Array = net._land_runs(roads) if river else [roads]
	for run: Array in runs:
		if run.is_empty():
			continue
		# _grade_run uses the first start and then each road's end.
		var a: Vector2 = run[0].a
		for road: TownPlan.Road in run:
			var start := a
			a = road.b
			if protect and not river and start != road.a:
				geometry[_segment(road.a, a)] = true
			if start.distance_squared_to(a) < 0.01:
				continue
			geometry[_segment(start, a)] = true


func _segment(a: Vector2, b: Vector2) -> Vector4:
	if a.x > b.x or (a.x == b.x and a.y > b.y):
		return Vector4(b.x, b.y, a.x, a.y)
	return Vector4(a.x, a.y, b.x, b.y)
