extends SupplyNet

var _bf_road_change_keys: Dictionary = {}
var _bf_road_change_context := PackedInt64Array()
var _bf_road_change_active: Variant = null


func _publish_roads(roads: Array, owe: RaiseOwed = null) -> void:
	super._publish_roads(roads, owe)
	_bf_sync_road_changes(null)
	call(&"_bf_queue_route_reconcile")


func _rebake_roads(changing_hands: Fob = null) -> void:
	super._rebake_roads(changing_hands)
	_bf_sync_road_changes(changing_hands)
	call(&"_bf_queue_route_reconcile")


func _bf_active_roads() -> Array:
	if not is_instance_valid(game) or game.arena == null or game.arena.plan == null:
		return []
	var roads: Array = game.arena.plan.roads.slice(0, _base_roads)
	var dynamic: Array = _bf_dynamic_roads() if _bf_road_change_active == null else _bf_road_change_active
	roads.append_array(dynamic)
	return roads


func _bf_dynamic_roads(changing_hands: Fob = null) -> Array:
	var roads: Array = _gate_roads.duplicate()
	for f: Fob in fobs:
		if not is_instance_valid(f) or f == changing_hands:
			continue
		var link: Dictionary = links.get(f.get_instance_id(), {})
		var branch: Array = link.get("roads", [])
		if not branch.is_empty():
			roads.append_array(_with_yard(f, branch) if f.built else branch)
	if river != null:
		roads = _painted(roads)
	return HillSites.off_rock(roads)


func _bf_sync_road_changes(changing_hands: Fob) -> void:
	if not is_instance_valid(game) or game.arena == null or game.arena.plan == null:
		return
	var trench = game.trench
	if not is_instance_valid(trench) or not trench.has_method("_bf_sync_crossings"):
		return
	var context := PackedInt64Array([game.arena.plan.get_instance_id(), trench.get_instance_id()])
	var dynamic := _bf_dynamic_roads(changing_hands)
	var current := _bf_road_geometry(dynamic)
	var changes: Array = []
	if _bf_road_change_context != context:
		var half: float = game.arena.half
		changes.append(Rect2(-Vector2.ONE * half, Vector2.ONE * (2.0 * half)))
	else:
		var dirty := {}
		for key in _bf_road_change_keys:
			if not current.has(key):
				dirty[_bf_road_change_keys[key]] = true
		for key in current:
			if not _bf_road_change_keys.has(key):
				dirty[current[key]] = true
		changes = dirty.keys()
	_bf_road_change_context = context
	_bf_road_change_keys = current
	if not changes.is_empty() or trench.call(&"_bf_boards_pending"):
		var previous = _bf_road_change_active
		_bf_road_change_active = dynamic
		trench.call("_bf_sync_crossings", changes)
		_bf_road_change_active = previous


func _bf_road_geometry(roads: Array) -> Dictionary:
	var geometry := {}
	for road: TownPlan.Road in roads:
		var a: Vector2 = road.a
		var b: Vector2 = road.b
		if a.x > b.x or (a.x == b.x and a.y > b.y):
			a = road.b
			b = road.a
		var width: float = road.width
		geometry[[a, b, width]] = Rect2(a, b - a).abs().grow(width * 0.5 + 0.15)
	return geometry
