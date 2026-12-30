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
	if not normalize:
		return state
	# Native replacements invalidate the recorded constraints. Expose only points
	# still backed by a live host; release_fob reads the raw records for loss events.
	for edit: Dictionary in state.values():
		_clear_invalid_join(edit, state.get(edit.owner, {}))
		if edit.join != 0:
			users[edit.join] = true
	for edit: Dictionary in state.values():
		for group: int in edit.anchors.keys():
			if not users.has(group):
				remove_anchor(edit, group, false)
	return state


func visible_edit(net: SupplyNet, record: Dictionary) -> Dictionary:
	if record.is_empty():
		return {}
	var edit := record.duplicate()
	var owner: int = edit.owner
	var host := fob_from_id(owner)
	var host_edit := edit_for(host, _solver.link_at(net, owner, {})) if supply_for(host) == net else {}
	_clear_invalid_join(edit, host_edit)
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


func _clear_invalid_join(edit: Dictionary, host: Dictionary) -> void:
	if edit.join != 0 and host.get("anchors", {}).has(edit.join):
		return
	if edit.join != 0:
		_remove_marker(edit, edit.join, false)
	edit.join = 0
	edit.owner = 0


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
	if not at.is_finite() or supply_for(owner) != net or owner == f:
		return false
	var allowed := can_join(net, f, owner, {}, {})
	var from_segment: int = request.get("from_segment", -1)
	var rehost := not allowed and can_rehost_join(net, f, owner, from_segment)
	if not allowed and not rehost:
		return false
	var id := f.get_instance_id()
	var site := _join_site(net, tx.state, request.owner, at, request.segment)
	if site.is_empty():
		return false
	var owner_edit: Dictionary = tx.state.get(request.owner, {})
	var group: int = edit.join if edit.join != 0 else owner_edit.get("join", 0)
	var host: Dictionary = owner_edit if edit.join != 0 else edit
	if site.owner == id:
		# Dragging the host onto the branch's copied tail. Resolve the old
		# host slot relative to X before handing that tail to the branch.
		if not rehost or site.group == group:
			return false
		var anchor: int = edit.markers.find(group)
		if site.slot <= anchor or site.at.distance_to(edit.points[anchor]) <= _join_epsilon:
			return false
		site.owner = request.owner
		site.segment = request.segment
		site.slot += owner_edit.points.size() - 1 - anchor
		return _request_second_join(net, f, owner, tx, edit, site, request.points, group, true, true)
	if (group != 0 and (edit.join == group or rehost) and host.get("anchors", {}).has(group)
			and _before_join(net, id, edit, group, from_segment)):
		if site.owner != request.owner:
			# The displayed tail can pass through several joined hosts. Keep each
			# intermediate leg intact and split only the road that actually owns Y.
			if rehost:
				return false
			tx.pins[request.owner] = {"retain": true}
			return _request_second_join(net, f, owner, tx, edit, site, request.points, group, false, true)
		var x_slot: int = owner_edit.markers.find(group)
		if x_slot >= 0:
			if site.group == group or site.at.distance_to(owner_edit.points[x_slot]) <= _join_epsilon:
				return false
			var before_x: bool = site.slot < x_slot if site.existing else site.slot <= x_slot
			return _request_second_join(net, f, owner, tx, edit, site, request.points, group, rehost, not before_x)
	if not allowed:
		return false
	var points: PackedVector2Array = request.points.duplicate()
	points[-1] = site.at
	group = site.group
	leave(tx, id, group)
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
		group = _add_join_anchor(tx, site, not tx.dirty.has(site.owner))
	_set_join(edit, points, markers, group)
	return true


func _set_join(edit: Dictionary, points: PackedVector2Array, markers: PackedInt32Array, group: int) -> void:
	markers[-1] = group
	edit.points = points
	edit.markers = markers
	edit.join = group
	edit.manual = true


func _add_join_anchor(tx: Dictionary, site: Dictionary, pin: bool) -> int:
	var group: int = tx.next_group
	tx.next_group += 1
	var host := draft(tx, site.owner)
	var points: PackedVector2Array = host.points.duplicate()
	var markers: PackedInt32Array = host.markers.duplicate()
	var anchors: Dictionary = host.anchors.duplicate()
	anchors[group] = site.existing
	if site.existing:
		markers[site.slot] = group
	else:
		points.insert(site.slot, site.at)
		markers.insert(site.slot, group)
	host.points = points
	host.markers = markers
	host.anchors = anchors
	if pin:
		tx.pins[site.owner] = site
	return group


func can_rehost_join(net: SupplyNet, f: Fob, owner: Fob, from_segment: int) -> bool:
	if from_segment < 0 or owner == f or supply_for(owner) != net:
		return false
	var id := f.get_instance_id()
	var link: Dictionary = _solver.link_at(net, id, {})
	var owner_link: Dictionary = _solver.link_at(net, owner.get_instance_id(), {})
	var edit := edit_for(f, link)
	var branch := edit_for(owner, owner_link)
	var group: int = branch.get("join", 0)
	return (group != 0 and edit.get("join", 0) == 0 and edit.get("anchors", {}).has(group)
		and not link.has("spur") and link.get("to") == owner_link.get("to")
		and _before_join(net, id, edit, group, from_segment))


func _before_join(net: SupplyNet, id: int, edit: Dictionary, group: int, segment: int) -> bool:
	if segment < 0:
		return false
	var slot: int = edit.markers.find(group)
	if slot < 0:
		return false
	var link: Dictionary = _solver.link_at(net, id, {})
	var roads: Array = link.get("roads", [])
	var count: int = _solver.editable_count(link, roads, edit)
	var ends: PackedInt32Array = _solver.edit_waypoint_ends(roads, edit, count)
	return slot < ends.size() and segment <= ends[slot]


func _request_second_join(net: SupplyNet, f: Fob, owner: Fob, tx: Dictionary, edit: Dictionary,
		site: Dictionary, requested_points: PackedVector2Array, group: int, rehost: bool, tail := false) -> bool:
	var host := draft(tx, owner.get_instance_id())
	if rehost:
		_rehost_join(tx, edit, host, group)
		tx.ends[site.owner] = {"to": _solver.link_at(net, site.owner, {}).get("to")}
	else:
		var anchors: Dictionary = host.anchors.duplicate()
		anchors[group] = true
		host.anchors = anchors
		leave(tx, f.get_instance_id())
	var points := requested_points.duplicate()
	points[-1] = site.at
	var markers = match_markers(edit, points)
	if markers == null or markers[-1] != 0:
		return false
	var join_group: int = site.group
	if join_group == 0:
		join_group = _add_join_anchor(tx, site, not rehost)
	elif not rehost and site.owner == owner.get_instance_id():
		tx.pins[site.owner] = site
	if tail and tx.dirty.has(site.owner):
		# A migration may split a segment at Y, but must not reroute the peer.
		site["preserve"] = true
		tx.pins[site.owner] = site
	_set_join(edit, points, markers, join_group)
	return can_join(net, f, fob_from_id(site.owner), {}, state_owners(tx.state))


func _rehost_join(tx: Dictionary, old_host: Dictionary, new_host: Dictionary, group: int) -> void:
	# The new host already ends its independent leg at X. Give it the old host's
	# points and anchor groups beyond X before the new split is planned at Y.
	var keep_group := false
	for member: Dictionary in tx.state.values():
		if not is_same(member, new_host) and member.join == group:
			keep_group = true
			break
	var old_slot: int = old_host.markers.find(group)
	var old_points: PackedVector2Array = old_host.points
	var old_markers: PackedInt32Array = old_host.markers
	var tail_markers := old_markers.slice(old_slot + 1)
	var new_points: PackedVector2Array = new_host.points.duplicate()
	var new_markers: PackedInt32Array = new_host.markers.duplicate()
	new_markers[-1] = group if keep_group else 0
	new_points.append_array(old_points.slice(old_slot + 1))
	new_markers.append_array(tail_markers)
	var old_anchors: Dictionary = old_host.anchors.duplicate()
	var new_anchors: Dictionary = new_host.anchors.duplicate()
	for marker in tail_markers:
		if old_anchors.has(marker):
			new_anchors[marker] = old_anchors[marker]
			old_anchors.erase(marker)
	old_anchors.erase(group)
	if keep_group:
		new_anchors[group] = true
	old_host.points = old_points.slice(0, old_slot)
	old_host.markers = old_markers.slice(0, old_slot)
	old_host.anchors = old_anchors
	new_host.points = new_points
	new_host.markers = new_markers
	new_host.anchors = new_anchors
	new_host.join = 0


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
		var host_ends: PackedInt32Array = _solver.edit_waypoint_ends(host_roads, host_edit, host_count)
		if anchor < 0 or anchor >= host_ends.size():
			return {}
		return _join_site(net, state, host, at, host_ends[anchor] + 1 + segment - count)

	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	var markers: PackedInt32Array = edit.get("markers", PackedInt32Array())
	var ends: PackedInt32Array = _solver.edit_waypoint_ends(roads, edit, count)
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
	var ends: PackedInt32Array = _solver.edit_waypoint_ends(roads, edit, count)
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
