extends RefCounted

const SUPPLY_LOOP := "WOULD CREATE A SUPPLY LOOP"
const UPSTREAM_CLOSED := "UPSTREAM HAS NO OPEN SUPPLY ROUTE"

var _solver
var _edits: Dictionary
var _join_epsilon: float


func _init(solver, edits: Dictionary) -> void:
	_solver = solver
	_edits = edits
	_join_epsilon = solver.get_script().JOIN_EPSILON


func state(net: SupplyNet, normalize: bool = true) -> Dictionary:
	var state := {}
	var users := {}
	for f: Fob in net.fobs:
		if supply_for(f) != net:
			continue
		var id := f.get_instance_id()
		var edit := edit_for(f, _solver.link_at(net, id, {}))
		if not edit.is_empty():
			state[id] = edit.duplicate()
			if edit.join != 0:
				users[edit.join] = true
	if not normalize:
		return state
	# Native replacements invalidate the recorded constraints. Expose only points
	# still backed by a live host; release_fob reads the raw records for loss events.
	for id: int in state:
		var edit: Dictionary = state[id]
		if edit.join != 0 and group_owner(state, edit.join) == 0:
			_remove_marker(edit, edit.join, false)
			edit.join = 0
		for group: int in edit.anchors.keys():
			if not users.has(group):
				remove_anchor(edit, group, false)
	return state


func visible_edit(net: SupplyNet, record: Dictionary) -> Dictionary:
	var edit := record.duplicate()
	var owner: int = edit.owner
	if owner != 0:
		var host := fob_from_id(owner)
		if supply_for(host) != net or not edit_for(host, _solver.link_at(net, owner, {})).get("anchors", {}).has(edit.join):
			_remove_marker(edit, edit.join, false)
			edit.join = 0
			edit.owner = 0
	if edit.anchors.is_empty():
		return edit
	var users := {}
	for f: Fob in net.fobs:
		if supply_for(f) == net:
			var branch := edit_for(f, _solver.link_at(net, f.get_instance_id(), {}))
			if not branch.is_empty():
				users[branch.join] = true
	for group: int in edit.anchors.keys():
		if not users.has(group):
			remove_anchor(edit, group, false)
	return edit


func draft(tx: Dictionary, id: int) -> Dictionary:
	if not tx.state.has(id):
		tx.state[id] = {"points": PackedVector2Array(), "markers": PackedInt32Array(),
			"anchors": {}, "join": 0, "manual": false}
	tx.dirty[id] = true
	return tx.state[id]


func group_owner(state: Dictionary, group: int) -> int:
	if group != 0:
		for id: int in state:
			if state[id].anchors.has(group):
				return id
	return 0


func state_owners(state: Dictionary) -> Dictionary:
	var hosts := {}
	for id: int in state:
		for group: int in state[id].anchors:
			if group != 0 and not hosts.has(group):
				hosts[group] = id
	var owners := {}
	for id: int in state:
		owners[id] = hosts.get(state[id].get("join", 0), 0)
	return owners


func match_markers(edit: Dictionary, points: PackedVector2Array) -> Variant:
	var current_points: PackedVector2Array = edit.points
	var current_markers: PackedInt32Array = edit.markers
	var markers := PackedInt32Array()
	markers.resize(points.size())
	var start := 0
	for i in current_markers.size():
		if current_markers[i] == 0:
			continue
		var index := points.find(current_points[i], start)
		if index < 0:
			return null
		markers[index] = current_markers[i]
		start = index + 1
	return markers


func keeps_join(edit: Dictionary, markers: PackedInt32Array) -> bool:
	return edit.join == 0 or (not markers.is_empty() and markers[-1] == edit.join)


func keep_anchors(edit: Dictionary) -> void:
	var points := PackedVector2Array()
	var markers := PackedInt32Array()
	for i in edit.markers.size():
		if edit.anchors.has(edit.markers[i]):
			points.append(edit.points[i])
			markers.append(edit.markers[i])
	edit.points = points
	edit.markers = markers


func _remove_marker(edit: Dictionary, group: int, keep_point: bool) -> void:
	var points: PackedVector2Array = edit.points.duplicate()
	var markers: PackedInt32Array = edit.markers.duplicate()
	var slot := markers.find(group)
	if slot < 0:
		return
	if keep_point:
		markers[slot] = 0
	else:
		markers.remove_at(slot)
		points.remove_at(slot)
	edit.points = points
	edit.markers = markers


func remove_anchor(edit: Dictionary, group: int, delete_point: bool) -> void:
	var anchors: Dictionary = edit.anchors.duplicate()
	_remove_marker(edit, group, not delete_point and bool(anchors[group]))
	anchors.erase(group)
	edit.anchors = anchors


func drop_marker(net: SupplyNet, tx: Dictionary, id: int, group: int, delete_point: bool) -> void:
	var edit := draft(tx, id)
	if edit.join == group:
		_remove_marker(edit, group, false)
		edit.join = 0
		tx.ends[id] = {"to": _solver.link_at(net, id, {}).get("to")}
	else:
		remove_anchor(edit, group, delete_point)


func leave(tx: Dictionary, id: int, except: int = 0) -> void:
	var edit: Dictionary = tx.state[id]
	var group: int = edit.join
	if group == 0 or group == except:
		return
	_remove_marker(edit, group, false)
	edit.join = 0
	for member: Dictionary in tx.state.values():
		if member.join == group:
			return
	var host := group_owner(tx.state, group)
	if host != 0:
		remove_anchor(draft(tx, host), group, false)


func request_join(net: SupplyNet, f: Fob, tx: Dictionary, edit: Dictionary,
		request: Dictionary) -> bool:
	var owner := fob_from_id(request.owner)
	var at: Vector2 = request.at
	if not at.is_finite() or not can_join(net, f, owner, {}, {}):
		return false
	var site := _join_site(net, tx.state, owner.get_instance_id(), at, request.get("segment", -1))
	if site.is_empty() or site.owner == f.get_instance_id():
		return false
	var points: PackedVector2Array = request.points.duplicate()
	points[-1] = site.at
	var group: int = site.group
	leave(tx, f.get_instance_id(), group)
	var markers = match_markers(edit, points)
	if markers == null or not keeps_join(edit, markers):
		return false
	if markers[-1] != 0 and markers[-1] != group:
		return false
	if group == 0:
		# Leaving an old anchor on this host can shift the insertion slot.
		site = _join_site(net, tx.state, site.owner, site.at, site.segment)
		if site.is_empty() or site.group != 0:
			return false
		points[-1] = site.at
		group = tx.next_group
		tx.next_group += 1
		var dirty: Dictionary = tx.dirty
		var preserve: bool = not dirty.has(site.owner)
		var host := draft(tx, site.owner)
		var host_points: PackedVector2Array = host.points.duplicate()
		var host_markers: PackedInt32Array = host.markers.duplicate()
		var anchors: Dictionary = host.anchors.duplicate()
		anchors[group] = site.existing
		if site.existing:
			host_markers[site.slot] = group
		else:
			host_points.insert(site.slot, site.at)
			host_markers.insert(site.slot, group)
		host.points = host_points
		host.markers = host_markers
		host.anchors = anchors
		if preserve:
			tx.pins[site.owner] = site
	markers[-1] = group
	edit.points = points
	edit.markers = markers
	edit.join = group
	edit.manual = true
	return true


func _join_site(net: SupplyNet, state: Dictionary, id: int, at: Vector2, segment: int) -> Dictionary:
	var link: Dictionary = _solver.link_at(net, id, {})
	var roads: Array = link.get("roads", [])
	var edit: Dictionary = state.get(id, {})
	var count: int = _solver.editable_count(link, roads, edit)
	if count <= 0 or count > roads.size():
		return {}
	var group: int = edit.get("join", 0)
	var host := group_owner(state, group)
	var limit := roads.size() if host != 0 else count
	if segment == -1:
		segment = _solver.unique_join_segment(roads, limit, at)
	if segment < 0 or segment >= limit:
		return {}
	var road: TownPlan.Road = roads[segment]
	var projection := Geometry2D.get_closest_point_to_segment(at, road.a, road.b)
	if projection.distance_to(at) > _join_epsilon:
		return {}
	if segment >= count:
		# The copied tail begins immediately after this branch's anchor on its host.
		var host_edit: Dictionary = state[host]
		var anchor: int = host_edit.markers.find(group)
		var host_link: Dictionary = _solver.link_at(net, host, {})
		var host_roads: Array = host_link.get("roads", [])
		var host_count: int = _solver.editable_count(host_link, host_roads, host_edit)
		var host_ends: PackedInt32Array = _solver.waypoint_ends(host_roads, host_edit.points, host_count)
		if anchor < 0 or anchor >= host_ends.size():
			return {}
		return _join_site(net, state, host, at, host_ends[anchor] + 1 + segment - count)

	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	var markers: PackedInt32Array = edit.get("markers", PackedInt32Array())
	var ends: PackedInt32Array = _solver.waypoint_ends(roads, points, count)
	if ends.size() != points.size():
		return {}
	var at_end := at.distance_to(road.b) <= _join_epsilon
	var at_start := at.distance_to(road.a) <= _join_epsilon
	var endpoint := segment if at_end else -1
	if not at_end and at_start and segment > 0 and at.distance_to(roads[segment - 1].b) <= _join_epsilon:
		endpoint = segment - 1
	var existing := ends.find(endpoint)
	if existing >= 0:
		group = markers[existing]
		return {"owner": id if group == 0 else group_owner(state, group),
			"at": points[existing], "group": group, "slot": existing, "existing": true,
			"segment": endpoint}
	if (segment == 0 and at_start) or (segment == count - 1 and at_end):
		return {}
	if at_end:
		projection = road.b
	elif at_start:
		projection = road.a
	var slot := 0
	while slot < ends.size() and ends[slot] < segment:
		slot += 1
	return {"owner": id, "at": projection, "group": 0, "slot": slot,
		"existing": false, "segment": segment}


func supply_for(f: Fob) -> SupplyNet:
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


func edit_for(f: Fob, link: Dictionary) -> Dictionary:
	var edit: Dictionary = _edits.get(f.get_instance_id(), {})
	if not edit.is_empty() and same_link(link, edit.applied):
		return edit
	return {}


func fob_from_id(id: int) -> Fob:
	return instance_from_id(id) as Fob if is_instance_id_valid(id) else null


func can_join(net: SupplyNet, f: Fob, owner: Fob, links: Dictionary, owners: Dictionary) -> bool:
	if owner == f or supply_for(owner) != net:
		return false
	if not dependency_open(net, f, owner, links, owners):
		return false
	var link: Dictionary = _solver.link_at(net, owner.get_instance_id(), links)
	var path: PackedVector3Array = _solver.full_path(net, owner, link, link.get("roads", []), links)
	return not path.is_empty() and not net._route_cut(path)


func dependency_open(net: SupplyNet, f: Fob, upstream: Fob,
		links: Dictionary, owners: Dictionary) -> bool:
	return _dependency_refusal(net, f, upstream, links, owners).is_empty()


func _dependency_refusal(net: SupplyNet, f: Fob, upstream: Fob,
		links: Dictionary, owners: Dictionary, selection: Dictionary = {}) -> String:
	var root := f.get_instance_id()
	var seen: Dictionary = {root: true}
	var walk = upstream
	while typeof(walk) != TYPE_NIL:
		if not is_instance_valid(walk) or supply_for(walk) != net:
			return UPSTREAM_CLOSED
		var id: int = walk.get_instance_id()
		if seen.has(id):
			return SUPPLY_LOOP
		seen[id] = true
		var link: Dictionary = _solver.link_at(net, id, links)
		if link.get("roads", []).is_empty() or bool(link.get("wet", false)):
			return UPSTREAM_CLOSED
		var owner: int = owners[id] if owners.has(id) else edit_for(walk, link).get("owner", 0)
		# Only an upstream selection may release the final shared edge into its root.
		if owner == root and not selection.is_empty() and not selection.has("detach"):
			selection["detach"] = id
			owner = 0
		if owner != 0:
			walk = fob_from_id(owner)
			if walk == null:
				return UPSTREAM_CLOSED
		else:
			walk = link.get("to")
	return ""


func join_target(net: SupplyNet, f: Fob, owner_id: int, group: int, at: Vector2,
		tx: Dictionary) -> Dictionary:
	var owner := fob_from_id(owner_id)
	if not can_join(net, f, owner, tx.links, tx.owners):
		return {}
	var edit: Dictionary = tx.state[owner_id]
	var points: PackedVector2Array = edit.points
	var slot: int = edit.markers.find(group)
	if slot < 0 or points[slot].distance_to(at) > _join_epsilon:
		return {}
	var link: Dictionary = _solver.link_at(net, owner_id, tx.links)
	var roads: Array = link.roads
	var plan: Dictionary = tx.plans.get(owner_id, {})
	var count: int = (_solver.editable_count(link, roads, edit_for(owner, link))
		if plan.is_empty() else plan.route.editable_count)
	var ends: PackedInt32Array = _solver.waypoint_ends(roads, points, count)
	if ends.is_empty():
		return {}
	return {"at": at, "to": link.get("to"), "owner": owner_id,
		"tail": _solver.copy_roads(roads.slice(ends[slot] + 1))}


func gate_at(net: SupplyNet, f: Fob) -> Vector3:
	if f.team < 0 or f.team >= net.gates.size():
		return Vector3.INF
	return net.gates[f.team]


func upstream_target(net: SupplyNet, f: Fob, to: Fob, owners: Dictionary) -> Dictionary:
	var gate := gate_at(net, f)
	if typeof(to) == TYPE_NIL and gate.is_finite():
		return {"at": gate, "to": null}
	var target := {"at": Vector3.INF, "to": to}
	var refusal := _upstream_refusal(net, f, to, owners, target) if gate.is_finite() else "INVALID ROUTE"
	if refusal.is_empty():
		var at := to.delivery_point()
		if at.is_finite():
			target.at = at
			return target
		refusal = "INVALID ROUTE"
	return {"at": Vector3.INF, "to": to, "refusal": refusal}


func _upstream_refusal(net: SupplyNet, f: Fob, to: Fob, owners: Dictionary,
		selection: Dictionary) -> String:
	if (not is_instance_valid(to) or to.team != f.team or not to.built or to.hp <= 0):
		return "INVALID ROUTE"
	if to == f:
		return SUPPLY_LOOP
	if not net.is_live(to):
		return UPSTREAM_CLOSED
	var refusal := _dependency_refusal(net, f, to, {}, owners, selection)
	if not refusal.is_empty():
		return refusal

	var seen: Dictionary = {f.get_instance_id(): true}
	var walk = to
	while typeof(walk) != TYPE_NIL:
		if not is_instance_valid(walk):
			return UPSTREAM_CLOSED
		var id: int = walk.get_instance_id()
		if seen.has(id):
			return SUPPLY_LOOP
		seen[id] = true
		var link: Dictionary = net.links.get(id, {})
		if link.is_empty():
			return UPSTREAM_CLOSED
		walk = link.get("to")
	return ""


func link_ref(link: Dictionary) -> Dictionary:
	return {"to": link.get("to"), "spur": link.get("spur"), "roads": link.get("roads")}


func same_link(link: Dictionary, source: Dictionary) -> bool:
	return (link.get("to") == source.get("to") and link.get("spur") == source.get("spur")
			and is_same(link.get("roads"), source.get("roads")))
