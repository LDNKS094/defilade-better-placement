extends RefCounted

const META := &"bp_route_edit"
const VERSION := 1

var _solver
var _constraints
var _epsilon: float


func _init(solver, constraints) -> void:
	_solver = solver
	_constraints = constraints
	_epsilon = solver.get_script().JOIN_EPSILON


func write(f: Fob, link: Dictionary, edit: Dictionary, same_link: bool = false) -> void:
	if not is_instance_valid(f):
		return
	if edit.is_empty():
		if f.has_meta(META):
			f.remove_meta(META)
		return
	var previous = f.get_meta(META, {})
	var signature: Array = (previous.signature if same_link and previous is Dictionary
		and previous.get("signature") is Array else _signature(link))
	var record := {
		"version": VERSION, "signature": signature, "points": edit.points.duplicate(),
		"markers": edit.markers.duplicate(), "anchors": edit.anchors.duplicate(),
		"join": edit.join, "manual": edit.manual, "editable_count": edit.editable_count,
	}
	if previous != record:
		f.set_meta(META, record)


func read(net: SupplyNet) -> Dictionary:
	var state := {}
	var hosts := {}
	for f: Fob in net.fobs:
		if _constraints.supply_for(f) != net or not f.has_meta(META):
			continue
		var id := f.get_instance_id()
		var link: Dictionary = _solver.link_at(net, id, {})
		var edit := _read_edit(f.get_meta(META), link)
		if edit.is_empty():
			continue
		state[id] = edit
		for group: int in edit.anchors:
			hosts[group] = 0 if hosts.has(group) else id

	var owners := {}
	for id: int in state:
		var edit: Dictionary = state[id]
		var owner: int = hosts.get(edit.join, 0)
		if owner != 0 and owner != id and _shared_tail_matches(edit, state[owner]):
			owners[id] = owner

	var users := {}
	for id: int in state:
		var edit: Dictionary = state[id]
		var owner: int = owners.get(id, 0)
		if owner != 0 and _acyclic(net, id, owners):
			users[edit.join] = true
			edit.owner = owner
		elif edit.join != 0:
			edit.points = edit.points.slice(0, edit.points.size() - 1)
			edit.markers = edit.markers.slice(0, edit.markers.size() - 1)
			edit.join = 0

	for id: int in state.keys():
		var edit: Dictionary = state[id]
		for group: int in edit.anchors.keys():
			if not users.has(group):
				_constraints.remove_anchor(edit, group, false)
		if edit.points.is_empty() and not edit.manual:
			state.erase(id)
	return state


func _read_edit(record: Variant, link: Dictionary) -> Dictionary:
	if not record is Dictionary or record.get("version") != VERSION:
		return {}
	if (not record.get("points") is PackedVector2Array or not record.get("markers") is PackedInt32Array
			or not record.get("anchors") is Dictionary or not record.get("join") is int
			or not record.get("manual") is bool or not record.get("editable_count") is int):
		return {}
	var points: PackedVector2Array = record.points
	var markers: PackedInt32Array = record.markers
	var anchors: Dictionary = record.anchors
	var group: int = record.join
	var count: int = record.editable_count
	var roads: Array = link.get("roads", [])
	if (points.size() != markers.size() or count <= 0 or count > roads.size() or group < 0
			or record.get("signature") != _signature(link)):
		return {}
	if link.has("spur"):
		if not link.spur is Vector2 or roads[count - 1].b.distance_to(link.spur) > _epsilon:
			return {}
	elif count != roads.size():
		return {}
	if group != 0 and (markers.is_empty() or markers[-1] != group
			or not link.has("spur") or points[-1].distance_to(link.spur) > _epsilon):
		return {}
	var seen := {}
	for marker in markers:
		if marker == 0:
			continue
		if marker < 0 or seen.has(marker) or (marker != group and not anchors.has(marker)):
			return {}
		seen[marker] = true
	for anchor in anchors:
		if not anchor is int or anchor == group or not seen.has(anchor) or not anchors[anchor] is bool:
			return {}
	var edit := {"points": points.duplicate(), "markers": markers.duplicate(),
		"anchors": anchors.duplicate(), "join": group, "manual": record.manual, "owner": 0,
		"editable_count": count, "applied": _constraints.link_ref(link)}
	return edit if _solver.edit_waypoint_ends(roads, edit, count).size() == points.size() else {}


func _shared_tail_matches(branch: Dictionary, host: Dictionary) -> bool:
	if branch.applied.to != host.applied.to:
		return false
	var branch_points: PackedVector2Array = branch.points
	var host_points: PackedVector2Array = host.points
	var host_markers: PackedInt32Array = host.markers
	var slot := host_markers.find(branch.join)
	if slot < 0 or branch_points[-1].distance_to(host_points[slot]) > _epsilon:
		return false
	var roads: Array = branch.applied.roads
	var host_roads: Array = host.applied.roads
	var host_ends: PackedInt32Array = _solver.edit_waypoint_ends(host_roads, host, host.editable_count)
	var first: int = branch.editable_count
	var host_first := host_ends[slot] + 1
	if roads.size() - first != host_roads.size() - host_first:
		return false
	for i in range(roads.size() - first):
		if _road_key(roads[first + i]) != _road_key(host_roads[host_first + i]):
			return false
	return true


func _acyclic(net: SupplyNet, id: int, owners: Dictionary) -> bool:
	var seen := {}
	var cursor := id
	while cursor != 0:
		if seen.has(cursor):
			return false
		seen[cursor] = true
		cursor = _next_base(net, cursor, owners)
	return true


func _next_base(net: SupplyNet, id: int, owners: Dictionary) -> int:
	if owners.has(id):
		return owners[id]
	var link: Dictionary = _solver.link_at(net, id, {})
	var upstream = link.get("to")
	return upstream.get_instance_id() if is_instance_valid(upstream) else 0


func _signature(link: Dictionary) -> Array:
	var roads: Array = link.get("roads", [])
	var digest := 0
	for road: TownPlan.Road in roads:
		digest = hash([digest, _road_key(road)])
	var upstream = link.get("to")
	var target = [upstream.team, upstream.global_position] if is_instance_valid(upstream) else null
	return [roads.size(), digest, link.get("spur"), target]


func _road_key(road: TownPlan.Road) -> Array:
	return [road.a, road.b, road.width, road.kind, road.link]
