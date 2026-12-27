extends RefCounted

const JOIN_EPSILON := 0.05

var _network


func _init(network) -> void:
	_network = network


func current(f: Fob) -> Dictionary:
	return _view(f, {}, {})


func decorate(f: Fob, candidate: Dictionary) -> Dictionary:
	if candidate.is_empty() or not is_instance_valid(f):
		return {}
	var view := _view(f, candidate, {})
	if not view.is_empty():
		view["_source"] = candidate.get("_source")
		view["_root_candidate"] = candidate
	return view


func preview_insert(f: Fob, route: Dictionary, index: int, at: Vector2) -> Dictionary:
	if not at.is_finite():
		return {}
	var source := _source_point(f, route, index, true)
	if source.is_empty():
		return {}
	var points: PackedVector2Array = source.route.points.duplicate()
	points.insert(source.index, at)
	return decorate(f, _network.preview(source.fob, points))


func preview_move(f: Fob, route: Dictionary, index: int, at: Vector2) -> Dictionary:
	if not at.is_finite():
		return {}
	return _preview_point_edit(f, route, index, at, false)


func preview_delete(f: Fob, route: Dictionary, index: int) -> Dictionary:
	return _preview_point_edit(f, route, index, Vector2.ZERO, true)


func apply(f: Fob, candidate: Dictionary) -> bool:
	if not is_instance_valid(f) or candidate.get("_fob") != f:
		return false
	var root: Dictionary = candidate.get("_root_candidate", {})
	var source = root.get("_source")
	if not source is Dictionary or not is_same(source, candidate.get("_source")):
		return false
	var owner := instance_from_id(int(source.get("fob", 0))) as Fob
	return is_instance_valid(owner) and _network.apply(owner, root)


func _preview_point_edit(f: Fob, route: Dictionary, index: int, at: Vector2,
		remove: bool) -> Dictionary:
	var source := _source_point(f, route, index, false)
	if source.is_empty():
		return {}
	var owner: Fob = source.fob
	var slot: int = source.index
	var indices: PackedInt32Array = source.route.shared_indices
	var candidate: Dictionary
	if indices.has(slot):
		candidate = (_network.preview_delete(owner, slot) if remove
			else _network.preview_move(owner, slot, at))
	else:
		var points: PackedVector2Array = source.route.points.duplicate()
		if remove:
			points.remove_at(slot)
		else:
			points[slot] = at
		candidate = _network.preview(owner, points)
	return decorate(f, candidate)


func _source_point(f: Fob, route: Dictionary, index: int, insert: bool) -> Dictionary:
	if not is_instance_valid(f) or route.get("_fob") != f or index < 0:
		return {}
	var points: PackedVector2Array = route.points
	if index > points.size() or (index == points.size() and not insert):
		return {}
	# Slots at the end of a joined branch are after its terminal anchor.
	while index >= int(route.local_size) and route.has("_host"):
		index += int(route._host_start) - int(route.local_size)
		route = route._host
	var owner = route._fob
	var local: Dictionary = route._local
	if not is_instance_valid(owner):
		return {}
	if insert and (route.local_count <= 0 or (index == route.local_size
			and is_instance_valid(local.get("join_owner")))):
		return {}
	return {"fob": owner, "route": local, "index": index}


func _view(f: Fob, candidate: Dictionary, seen: Dictionary) -> Dictionary:
	if not is_instance_valid(f):
		return {}
	var id := f.get_instance_id()
	if seen.has(id):
		return {}
	seen[id] = true

	var source: Dictionary = candidate.get("_source", {})
	var local: Dictionary
	if candidate.is_empty():
		local = _network.current(f)
	elif source.get("fob") == id:
		local = candidate
	else:
		local = _network.preview_for(f, candidate)
	if local.is_empty():
		return {}

	var points: PackedVector2Array = local.points
	var indices: PackedInt32Array = local.shared_indices
	var roads: Array = local.roads
	var count: int = local.editable_count
	var view := local.duplicate()
	view["_fob"] = f
	view["_local"] = local
	view["local_size"] = points.size()
	view["local_count"] = count
	view["shared_from"] = count

	var ends: PackedInt32Array = _network.waypoint_ends(roads, points, count, indices,
			is_instance_valid(local.get("join_owner")))
	view["_waypoint_ends"] = ends
	if ends.size() != points.size():
		return view
	if not indices.is_empty():
		view.shared_from = ends[indices[0]] + 1

	var owner = local.get("join_owner")
	if not is_instance_valid(owner) or points.is_empty():
		return view
	var host := _view(owner, candidate, seen)
	if host.is_empty():
		return view
	var anchor := _join_index(host._local, points[-1])
	if anchor < 0:
		return view
	var host_ends: PackedInt32Array = host._waypoint_ends
	if anchor >= host_ends.size():
		return view
	var tail_count: int = host.editable_count - (host_ends[anchor] + 1)
	if tail_count <= 0 or count + tail_count > roads.size():
		return view

	var first := anchor + 1
	var host_points: PackedVector2Array = host.points
	var host_indices: PackedInt32Array = host.shared_indices
	if first < host_points.size():
		var combined := points.duplicate()
		combined.append_array(host_points.slice(first))
		var combined_indices := indices.duplicate()
		for index in host_indices:
			if index >= first:
				combined_indices.append(points.size() + index - first)
		view.points = combined
		view.shared_indices = combined_indices
	view.editable_count = count + tail_count
	view["_host"] = host
	view["_host_start"] = first
	return view


func _join_index(local: Dictionary, at: Vector2) -> int:
	var points: PackedVector2Array = local.points
	var indices: PackedInt32Array = local.shared_indices
	var match_index := -1
	var ambiguous := false
	for index in indices:
		if points[index] == at:
			return index
		if points[index].distance_to(at) <= JOIN_EPSILON:
			ambiguous = match_index >= 0
			match_index = index
	return -1 if ambiguous else match_index
