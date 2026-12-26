extends RefCounted

const JOIN_EPSILON := 0.05
const SPUR_GAP := 1.05
const SUPPLY_LOOP := "WOULD CREATE A SUPPLY LOOP"
const UPSTREAM_CLOSED := "UPSTREAM HAS NO OPEN SUPPLY ROUTE"

var grading

# Each edit pairs its points with group IDs (zero for ordinary points).
# The host records whether each anchor was an ordinary point before joining.
var _edits: Dictionary = {}
var _next_group := 1
var _revision := 0
var _route_warning_at: Dictionary = {}


func point_state(f: Fob) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var id := f.get_instance_id()
	var link := _link_at(net, id, {})
	var roads: Array = link.get("roads", [])
	if roads.is_empty():
		return {}
	var edit := _edit(f, link)
	var count := maxi(0, _editable_count(link, roads, edit))
	if edit.is_empty():
		return _point_result({}, count, 0)
	edit = _visible_edit(net, edit)
	return _point_result(edit, count, edit.owner)


func current(f: Fob) -> Dictionary:
	var result := point_state(f)
	if result.is_empty():
		return {}
	var net := _network(f)
	var route := net.haul_path(f)
	if route.is_empty():
		return {}
	result["path"] = route
	result["roads"] = _copy_roads(net.links[f.get_instance_id()].roads)
	return result


func _point_result(edit: Dictionary, count: int, owner_id: int) -> Dictionary:
	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	var markers: PackedInt32Array = edit.get("markers", PackedInt32Array())
	var indices := PackedInt32Array()
	for i in markers.size():
		if markers[i] != 0:
			indices.append(i)
	var result := {"points": points.duplicate(), "shared_indices": indices, "editable_count": count}
	var owner := _fob_from_id(owner_id)
	if owner != null:
		result["join_owner"] = owner
	return result


func targets(f: Fob) -> Array[Dictionary]:
	return _upstream_targets(f, false)


func upstream_options(f: Fob) -> Array[Dictionary]:
	return _upstream_targets(f, true)


func _upstream_targets(f: Fob, include_refusals: bool) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var net := _network(f)
	if net == null:
		return result
	var gate := _gate_at(net, f)
	if gate.is_finite():
		result.append({"at": gate, "to": null})
	elif not include_refusals:
		return result
	var owners := _state_owners(_state(net))
	for to: Fob in net.fobs:
		if not is_instance_valid(to) or to.team != f.team or not to.built or to.hp <= 0:
			continue
		var target := _upstream_target(net, f, to, owners)
		if not target.has("refusal") or include_refusals:
			result.append(target)
	return result


func preview_upstream(f: Fob, to: Fob) -> Dictionary:
	return _preview(f, {"kind": "upstream", "to": to})


func is_manual(f: Fob) -> bool:
	var net := _network(f)
	return net != null and bool(_edit(f, _link_at(net, f.get_instance_id(), {})).get("manual", false))


func preview(f: Fob, points: PackedVector2Array) -> Dictionary:
	return _preview(f, {"kind": "points", "points": points.duplicate()})


func preview_move(f: Fob, index: int, at: Vector2) -> Dictionary:
	return _preview(f, {"kind": "move", "index": index, "at": at})


func preview_delete(f: Fob, index: int) -> Dictionary:
	return _preview(f, {"kind": "delete", "index": index})


func can_join(f: Fob, owner: Fob) -> bool:
	var net := _network(f)
	return net != null and _can_join(net, f, owner, {}, {})


func preview_join(f: Fob, points: PackedVector2Array, index: int, owner: Fob,
		at: Vector2) -> Dictionary:
	if not is_instance_valid(owner) or index < 0 or index >= points.size():
		return {}
	return _preview(f, {"kind": "join", "points": points.slice(0, index + 1),
		"owner": owner.get_instance_id(), "at": at})


func _preview(f: Fob, request: Dictionary) -> Dictionary:
	var net := _network(f)
	if net == null:
		return {}
	var tx := _plan(net, f, request)
	if tx.is_empty():
		return {}
	var candidate := {"_source": {"network": get_instance_id(), "fob": f.get_instance_id(),
		"revision": _revision, "request": request, "plans": tx.plans,
		"state": tx.state, "owners": tx.owners, "detach": tx.get("detach", 0)}}
	var result := preview_for(f, candidate)
	result["_source"] = candidate._source
	return result


func preview_for(f: Fob, candidate: Dictionary) -> Dictionary:
	if not is_instance_valid(f):
		return {}
	var source = candidate.get("_source")
	if (not source is Dictionary or source.get("network") != get_instance_id()
			or source.get("revision") != _revision or not source.get("plans") is Dictionary
			or not source.get("state") is Dictionary or not source.get("owners") is Dictionary):
		return current(f)
	var id := f.get_instance_id()
	if not source.plans.has(id):
		return current(f)
	var route: Dictionary = source.plans[id].route
	var result := _point_result(source.state[id], route.editable_count, source.owners[id])
	result["roads"] = _copy_roads(route.roads)
	result["path"] = route.path
	return result


func apply(f: Fob, candidate: Dictionary) -> bool:
	var net := _network(f)
	if net == null or Net.puppet():
		return false
	var id := f.get_instance_id()
	var source = candidate.get("_source")
	if (not source is Dictionary or source.get("network") != get_instance_id()
			or source.get("fob") != id or source.get("revision") != _revision
			or not source.get("request") is Dictionary or not source.get("plans") is Dictionary
			or not source.get("state") is Dictionary or not source.get("owners") is Dictionary):
		return false
	var tx := _plan(net, f, source.request)
	if (tx.is_empty() or tx.plans.size() != source.plans.size()
			or tx.get("detach", 0) != source.get("detach", 0)):
		return false
	var route: Dictionary = tx.plans[id].route
	var expected := _point_result(tx.state[id], route.editable_count, tx.owners[id])
	for key in ["points", "shared_indices", "join_owner", "editable_count"]:
		if candidate.get(key) != expected.get(key):
			return false
	if (candidate.get("path") != route.path or not candidate.get("roads") is Array
			or not _same_roads(candidate.roads, route.roads)):
		return false
	for changed: int in tx.plans:
		var before: Dictionary = source.plans.get(changed, {})
		var after: Dictionary = tx.plans[changed]
		if (source.request.get("kind") == "upstream"
				and (tx.state[changed] != source.state.get(changed)
					or tx.owners[changed] != source.owners.get(changed)
					or after.route.editable_count != before.get("route", {}).get("editable_count"))):
			return false
		if (before.is_empty() or not _same_link(after.source, before.source)
				or after.source.wet != before.source.wet or after.target.get("to") != before.target.get("to")
				or after.target.get("owner") != before.target.get("owner")
				or after.target.get("at") != before.target.get("at") or after.route.path != before.route.path
				or not _same_roads(after.route.roads, before.route.roads)):
			return false
	_commit(net, tx)
	return true


func _plan(net: SupplyNet, f: Fob, request: Dictionary) -> Dictionary:
	var tx := _transaction(net)
	var id := f.get_instance_id()
	var edit := _draft(tx, id)
	var points: PackedVector2Array
	var markers: Variant
	match request.get("kind"):
		"points":
			points = request.points
			markers = _match_markers(edit, points)
			if markers == null or not _keeps_join(edit, markers):
				return {}
			edit.points = points
			edit.markers = markers
		"upstream":
			var to = request.get("to")
			var target := _upstream_target(net, f, to, _state_owners(tx.state))
			if target.has("refusal"):
				return {}
			var detach: int = target.get("detach", 0)
			if detach != 0:
				_draft(tx, detach)
				_leave(tx, detach)
				tx.ends[detach] = {"to": _link_at(net, detach, {}).get("to")}
				tx["detach"] = detach
			_leave(tx, id)
			_keep_anchors(edit)
			edit.manual = true
			tx.ends[id] = {"to": to}
		"move", "delete":
			var index: int = request.index
			markers = edit.markers
			if index < 0 or index >= markers.size() or markers[index] == 0:
				return {}
			var group: int = markers[index]
			if request.kind == "delete":
				for member: int in tx.state.keys():
					if tx.state[member].markers.has(group):
						_drop_marker(net, tx, member, group, true)
			else:
				var at: Vector2 = request.at
				if not at.is_finite():
					return {}
				for member: int in tx.state.keys():
					var slot: int = tx.state[member].markers.find(group)
					if slot >= 0:
						var draft := _draft(tx, member)
						points = draft.points.duplicate()
						points[slot] = at
						draft.points = points
		"join":
			if not _request_join(net, f, tx, edit, request):
				return {}
		_:
			return {}
	return tx if _build_transaction(net, tx) else {}


func _transaction(net: SupplyNet, normalize: bool = true) -> Dictionary:
	return {"state": _state(net, normalize), "dirty": {}, "ends": {}, "plans": {}, "links": {},
		"owners": {}, "pins": {}, "next_group": _next_group}


func _state(net: SupplyNet, normalize: bool = true) -> Dictionary:
	var state := {}
	var users := {}
	for f: Fob in net.fobs:
		if _network(f) != net:
			continue
		var id := f.get_instance_id()
		var edit := _edit(f, _link_at(net, id, {}))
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
		if edit.join != 0 and _group_owner(state, edit.join) == 0:
			_remove_marker(edit, edit.join, false)
			edit.join = 0
		for group: int in edit.anchors.keys():
			if not users.has(group):
				_remove_anchor(edit, group, false)
	return state


func _visible_edit(net: SupplyNet, record: Dictionary) -> Dictionary:
	var edit := record.duplicate()
	var owner: int = edit.owner
	if owner != 0:
		var host := _fob_from_id(owner)
		if _network(host) != net or not _edit(host, _link_at(net, owner, {})).get("anchors", {}).has(edit.join):
			_remove_marker(edit, edit.join, false)
			edit.join = 0
			edit.owner = 0
	if edit.anchors.is_empty():
		return edit
	var users := {}
	for f: Fob in net.fobs:
		if _network(f) == net:
			var branch := _edit(f, _link_at(net, f.get_instance_id(), {}))
			if not branch.is_empty():
				users[branch.join] = true
	for group: int in edit.anchors.keys():
		if not users.has(group):
			_remove_anchor(edit, group, false)
	return edit


func _draft(tx: Dictionary, id: int) -> Dictionary:
	if not tx.state.has(id):
		tx.state[id] = {"points": PackedVector2Array(), "markers": PackedInt32Array(),
			"anchors": {}, "join": 0, "manual": false}
	tx.dirty[id] = true
	return tx.state[id]


func _group_owner(state: Dictionary, group: int) -> int:
	if group != 0:
		for id: int in state:
			if state[id].anchors.has(group):
				return id
	return 0


func _state_owners(state: Dictionary) -> Dictionary:
	var owners := {}
	for id: int in state:
		owners[id] = _group_owner(state, state[id].get("join", 0))
	return owners


func _match_markers(edit: Dictionary, points: PackedVector2Array) -> Variant:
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


func _keeps_join(edit: Dictionary, markers: PackedInt32Array) -> bool:
	return edit.join == 0 or (not markers.is_empty() and markers[-1] == edit.join)


func _keep_anchors(edit: Dictionary) -> void:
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


func _remove_anchor(edit: Dictionary, group: int, delete_point: bool) -> void:
	var anchors: Dictionary = edit.anchors.duplicate()
	_remove_marker(edit, group, not delete_point and bool(anchors[group]))
	anchors.erase(group)
	edit.anchors = anchors


func _drop_marker(net: SupplyNet, tx: Dictionary, id: int, group: int, delete_point: bool) -> void:
	var edit := _draft(tx, id)
	if edit.join == group:
		_remove_marker(edit, group, false)
		edit.join = 0
		tx.ends[id] = {"to": _link_at(net, id, {}).get("to")}
	else:
		_remove_anchor(edit, group, delete_point)


func _leave(tx: Dictionary, id: int, except: int = 0) -> void:
	var edit: Dictionary = tx.state[id]
	var group: int = edit.join
	if group == 0 or group == except:
		return
	_remove_marker(edit, group, false)
	edit.join = 0
	for member: Dictionary in tx.state.values():
		if member.join == group:
			return
	var host := _group_owner(tx.state, group)
	if host != 0:
		_remove_anchor(_draft(tx, host), group, false)


func _request_join(net: SupplyNet, f: Fob, tx: Dictionary, edit: Dictionary,
		request: Dictionary) -> bool:
	var owner := _fob_from_id(request.owner)
	var at: Vector2 = request.at
	if not at.is_finite() or not _can_join(net, f, owner, {}, {}):
		return false
	var site := _join_site(net, tx.state, owner.get_instance_id(), at)
	if site.is_empty() or site.owner == f.get_instance_id():
		return false
	var points: PackedVector2Array = request.points.duplicate()
	points[-1] = site.at
	var group: int = site.group
	_leave(tx, f.get_instance_id(), group)
	var markers = _match_markers(edit, points)
	if markers == null or not _keeps_join(edit, markers):
		return false
	if markers[-1] != 0 and markers[-1] != group:
		return false
	if group == 0:
		# Leaving an old anchor on this host can shift the insertion slot.
		site = _join_site(net, tx.state, site.owner, site.at)
		if site.is_empty() or site.group != 0:
			return false
		points[-1] = site.at
		group = tx.next_group
		tx.next_group += 1
		var dirty: Dictionary = tx.dirty
		var preserve: bool = not dirty.has(site.owner)
		var host := _draft(tx, site.owner)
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


func _join_site(net: SupplyNet, state: Dictionary, id: int, at: Vector2) -> Dictionary:
	var link := _link_at(net, id, {})
	var roads: Array = link.get("roads", [])
	var edit: Dictionary = state.get(id, {})
	var count := _editable_count(link, roads, edit)
	if count <= 0 or count > roads.size():
		return {}
	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	var markers: PackedInt32Array = edit.get("markers", PackedInt32Array())
	var ends := waypoint_ends(roads, points, count)
	if ends.size() != points.size():
		return {}
	var existing := {}
	for slot in points.size():
		if points[slot].distance_to(at) <= JOIN_EPSILON:
			if not existing.is_empty():
				return {}
			var group := markers[slot]
			existing = {"owner": id if group == 0 else _group_owner(state, group),
				"at": points[slot], "group": group, "slot": slot, "existing": true,
				"segment": ends[slot]}
	if not existing.is_empty():
		return existing
	var slot := 0
	for i in count:
		var road: TownPlan.Road = roads[i]
		var at_point := slot < ends.size() and ends[slot] == i
		var projection := Geometry2D.get_closest_point_to_segment(at, road.a, road.b)
		if (projection.distance_to(at) <= JOIN_EPSILON
				and (not at_point or at.distance_to(road.b) > JOIN_EPSILON)):
			if ((i == 0 and at.distance_to(road.a) <= JOIN_EPSILON)
					or (i == count - 1 and at.distance_to(road.b) <= JOIN_EPSILON)):
				return {}
			return {"owner": id, "at": projection, "group": 0, "slot": slot,
				"existing": false, "segment": i}
		if at_point:
			slot += 1
	var host := _group_owner(state, edit.get("join", 0))
	return _join_site(net, state, host, at) if host != 0 else {}


func _build_transaction(net: SupplyNet, tx: Dictionary, losing_fob: bool = false) -> bool:
	# Include joined descendants, including those reached through a plain upstream link.
	var affected: Dictionary = tx.dirty.duplicate()
	if losing_fob:
		tx["loss_edits"] = affected.duplicate()
	var progress := true
	while progress:
		progress = false
		for f: Fob in net.fobs:
			if _network(f) != net:
				continue
			var id := f.get_instance_id()
			if affected.has(id):
				continue
			var edit: Dictionary = tx.state.get(id, {})
			var owner := _group_owner(tx.state, edit.get("join", 0))
			var upstream = _link_at(net, id, {}).get("to")
			if affected.has(owner) or (is_instance_valid(upstream) and affected.has(upstream.get_instance_id())):
				affected[id] = true
				progress = true
				if owner != 0:
					tx.dirty[id] = true
	var seen := {}
	for id: int in tx.dirty:
		if not _build_route(net, tx, id, seen, losing_fob) and not losing_fob:
			return false
	return true


func _build_route(net: SupplyNet, tx: Dictionary, id: int, seen: Dictionary,
		losing_fob: bool) -> bool:
	if seen.has(id):
		return seen[id]
	seen[id] = false
	var f := _fob_from_id(id)
	if _network(f) != net:
		return false
	var link := _link_at(net, id, {})
	var edit: Dictionary = tx.state.get(id, {})
	var owner := _group_owner(tx.state, edit.get("join", 0))
	var ending: Dictionary = tx.ends.get(id, {})
	var upstream = ending.get("to") if not ending.is_empty() else link.get("to")
	if owner != 0:
		if not _build_route(net, tx, owner, seen, losing_fob):
			return false
	elif typeof(upstream) != TYPE_NIL:
		if (not is_instance_valid(upstream)
				or not _build_route(net, tx, upstream.get_instance_id(), seen, losing_fob)):
			return false
	if tx.dirty.has(id):
		var target := {}
		if owner != 0:
			target = _join_target(net, f, owner, edit.points[-1], tx)
			if target.is_empty():
				_route_failure(f, _xz(f.delivery_point()), edit.points[-1], "shared anchor or host path unavailable")
				return false
		elif not ending.is_empty():
			var at: Vector3 = _gate_at(net, f) if upstream == null else upstream.delivery_point()
			if not at.is_finite():
				return false
			target = {"at": at, "to": upstream}
		var route := {}
		var keep_first: bool = losing_fob and not tx.loss_edits.has(id)
		if keep_first:
			route = _retain_branch(net, f, link, target, tx.links)
		if tx.pins.has(id):
			route = _pin_route(net, f, link, target, tx.links, tx.pins[id])
		if route.is_empty():
			route = _prepare(net, f, link, _edit(f, link), edit.points, target, tx.links)
		if route.is_empty() and losing_fob and ending.is_empty() and not keep_first:
			route = _retain_branch(net, f, link, target, tx.links)
		if route.is_empty():
			return false
		var source := _link_ref(link)
		source["wet"] = bool(link.get("wet", false))
		tx.plans[id] = {"source": source, "target": target, "route": route}
		tx.links[id] = _route_link(link, route, target)
		tx.owners[id] = owner
	seen[id] = true
	return true


func _commit(net: SupplyNet, tx: Dictionary) -> void:
	var changed: Array[int] = []
	var retired: Array = []
	for id: int in tx.plans:
		var link := _link_at(net, id, {})
		var plan: Dictionary = tx.plans[id]
		var edit: Dictionary = tx.state[id]
		var updated: Dictionary = tx.links[id]
		if (bool(link.get("wet", false)) or updated.get("to") != link.get("to")
				or updated.get("spur") != link.get("spur")
				or not _same_roads(link.get("roads", []), plan.route.roads)):
			var old_roads: Array = link.get("roads", [])
			var old_edit := _edit(_fob_from_id(id), link)
			var count := _editable_count(link, old_roads, old_edit)
			if count > 0 and count <= old_roads.size():
				retired.append(old_roads.slice(0, count))
			updated["cross"] = net._crossings_of(plan.route.roads)
			net.links[id] = updated
			net._road_owed.erase(id)
			changed.append(id)
		edit.applied = _link_ref(net.links[id])
		edit.editable_count = plan.route.editable_count
		edit.owner = tx.owners[id]
		if edit.points.is_empty() and not edit.manual:
			_edits.erase(id)
		else:
			var points: PackedVector2Array = edit.points
			edit.points = points.duplicate()
			_edits[id] = edit
	_next_group = tx.next_group
	_revision += 1
	if not changed.is_empty():
		for id in changed:
			_grade_route(net, _fob_from_id(id), tx.plans[id].route, net.links[id].has("spur"))
		net._haul_len.clear()
		net._recompute_live()
		_rebake(net)
		grading.retire(net, retired)


func _route_link(link: Dictionary, route: Dictionary, target: Dictionary) -> Dictionary:
	var updated := link.duplicate() if target.is_empty() else {"to": target.to}
	if target.has("owner"):
		updated["spur"] = target.at
	updated["roads"] = route.roads
	updated["wet"] = false
	return updated


func _grade_route(net: SupplyNet, f: Fob, route: Dictionary, spur: bool) -> void:
	if not route.fresh.is_empty():
		var keep := Fob.PAD * 0.5 + 2.0
		net._grade(route.fresh, [
			{"at": _xz(f.global_position), "r": keep},
			{"at": route.end, "r": SupplyNet.ROAD_W if spur else keep},
		])


func _rebake(net: SupplyNet) -> void:
	net._rebake_roads()
	net._rg_built = false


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


func _fob_from_id(id: int) -> Fob:
	return instance_from_id(id) as Fob if is_instance_id_valid(id) else null


func _can_join(net: SupplyNet, f: Fob, owner: Fob, links: Dictionary, owners: Dictionary) -> bool:
	if owner == f or _network(owner) != net:
		return false
	if not _dependency_open(net, f, owner, links, owners):
		return false
	var link := _link_at(net, owner.get_instance_id(), links)
	var path := _full_path(net, owner, link, link.get("roads", []), links)
	return not path.is_empty() and not net._route_cut(path)


func _link_at(net: SupplyNet, id: int, links: Dictionary) -> Dictionary:
	return links.get(id, net.links.get(id, {}))


func _dependency_open(net: SupplyNet, f: Fob, upstream: Fob,
		links: Dictionary, owners: Dictionary) -> bool:
	return _dependency_refusal(net, f, upstream, links, owners).is_empty()


func _dependency_refusal(net: SupplyNet, f: Fob, upstream: Fob,
		links: Dictionary, owners: Dictionary, selection: Dictionary = {}) -> String:
	var root := f.get_instance_id()
	var seen: Dictionary = {root: true}
	var walk = upstream
	while typeof(walk) != TYPE_NIL:
		if not is_instance_valid(walk) or _network(walk) != net:
			return UPSTREAM_CLOSED
		var id: int = walk.get_instance_id()
		if seen.has(id):
			return SUPPLY_LOOP
		seen[id] = true
		var link := _link_at(net, id, links)
		if link.get("roads", []).is_empty() or bool(link.get("wet", false)):
			return UPSTREAM_CLOSED
		var owner: int = owners[id] if owners.has(id) else _edit(walk, link).get("owner", 0)
		# Only an upstream selection may release the final shared edge into its root.
		if owner == root and not selection.is_empty() and not selection.has("detach"):
			selection["detach"] = id
			owner = 0
		if owner != 0:
			walk = _fob_from_id(owner)
			if walk == null:
				return UPSTREAM_CLOSED
		else:
			walk = link.get("to")
	return ""


func _join_target(net: SupplyNet, f: Fob, owner_id: int, at: Vector2, tx: Dictionary) -> Dictionary:
	var owner := _fob_from_id(owner_id)
	if not _can_join(net, f, owner, tx.links, tx.owners):
		return {}
	var points: PackedVector2Array = tx.state[owner_id].points
	var slot := -1
	for i in points.size():
		if points[i].distance_to(at) <= JOIN_EPSILON:
			if slot >= 0:
				return {}
			slot = i
	if slot < 0:
		return {}
	var link := _link_at(net, owner_id, tx.links)
	var roads: Array = link.roads
	var plan: Dictionary = tx.plans.get(owner_id, {})
	var count: int = (_editable_count(link, roads, _edit(owner, link))
		if plan.is_empty() else plan.route.editable_count)
	var ends := waypoint_ends(roads, points, count)
	if ends.is_empty():
		return {}
	return {"at": at, "to": link.get("to"), "owner": owner_id,
		"tail": _copy_roads(roads.slice(ends[slot] + 1))}


func waypoint_ends(roads: Array, points: PackedVector2Array, count: int) -> PackedInt32Array:
	var ends := PackedInt32Array()
	if count < points.size() or count > roads.size():
		return ends
	var endpoint := 0
	for point in points:
		while endpoint < count:
			var road: TownPlan.Road = roads[endpoint]
			if road.b.distance_to(point) <= JOIN_EPSILON:
				break
			endpoint += 1
		if endpoint == count:
			return PackedInt32Array()
		ends.append(endpoint)
		endpoint += 1

	# A different latest match means more than one ordered assignment exists.
	endpoint = count - 1
	for slot in range(points.size() - 1, -1, -1):
		while endpoint >= 0:
			var road: TownPlan.Road = roads[endpoint]
			if road.b.distance_to(points[slot]) <= JOIN_EPSILON:
				break
			endpoint -= 1
		if endpoint != ends[slot]:
			return PackedInt32Array()
		endpoint -= 1
	return ends


func _retain_branch(net: SupplyNet, f: Fob, link: Dictionary, target: Dictionary,
		links: Dictionary) -> Dictionary:
	# During loss handling, removing a constraint can leave a perfectly usable
	# installed branch even when the remaining waypoints cannot be replanned.
	if bool(link.get("wet", false)):
		return {}
	var roads: Array = link.get("roads", [])
	var count := _editable_count(link, roads, _edit(f, link))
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


func _pin_route(net: SupplyNet, f: Fob, link: Dictionary, target: Dictionary,
		links: Dictionary, site: Dictionary) -> Dictionary:
	var roads: Array = link.get("roads", [])
	var count := _editable_count(link, roads, _edit(f, link))
	var branch := roads.slice(0, count)
	var tail: Array = roads.slice(count) if target.is_empty() else target.tail
	var at: Vector2 = site.at
	var half: float = net.game.arena.half
	var outside := Vector2.ONE * (half + 1024.0)
	if (bool(link.get("wet", false)) or not _inside(at, half)
			or SupplyNet._in_any(at, net._obstacles(outside, outside))):
		return {}
	var road: TownPlan.Road = branch[site.segment]
	if not site.existing and road.a != at and road.b != at:
		if road.link == RiverRoads.DECK_LINK:
			return {}
		branch[site.segment] = _copy_road(road, road.a, at)
		branch.insert(site.segment + 1, _copy_road(road, at))
	var combined := branch + tail
	var path_link := link if target.is_empty() else {"to": target.to, "spur": target.at}
	return _candidate(net, f, path_link, combined, [], tail, branch.back().b, links)


func release_fob(f: Fob) -> void:
	# The native loss handler has already removed f from its lists. Its old
	# route may be gone, and the links it replaced take precedence.
	if not is_instance_valid(f):
		return
	var net := f.net as SupplyNet
	if not is_instance_valid(net) or not is_instance_valid(net.game):
		return
	var id := f.get_instance_id()
	var lost: Dictionary = _edits.get(id, {})
	_edits.erase(id)
	var tx := _transaction(net, false)
	tx.state.erase(id)
	var abandoned := {}
	if not lost.is_empty() and lost.join != 0:
		abandoned[lost.join] = true
	var missing: Array[int] = [id]
	var cursor := 0
	while cursor < missing.size():
		var owner := missing[cursor]
		cursor += 1
		for member: int in _edits.keys():
			var recorded: Dictionary = _edits[member]
			if recorded.owner != owner:
				continue
			if tx.state.has(member):
				_drop_marker(net, tx, member, recorded.join, false)
			else:
				# Native relinking has already replaced this branch. Its old
				# shared constraints cannot serve any remaining descendants.
				_edits.erase(member)
				missing.append(member)
	for group: int in abandoned:
		var host := _group_owner(tx.state, group)
		if host == 0:
			continue
		var used := false
		for edit: Dictionary in tx.state.values():
			if edit.join == group:
				used = true
				break
		if not used:
			_remove_anchor(_draft(tx, host), group, false)
	if tx.dirty.is_empty():
		if not lost.is_empty() or missing.size() > 1:
			_revision += 1
		return

	_build_transaction(net, tx, true)
	var recover: Array[Fob] = []
	for member: int in tx.dirty:
		if tx.plans.has(member):
			continue
		var base := _fob_from_id(member)
		if tx.ends.has(member) or tx.state[member].join != 0:
			_edits.erase(member)
			net.links.erase(member)
			net._road_owed.erase(member)
			recover.append(base)
		else:
			# The installed host route can still be used if removing an unused
			# constraint cannot be replanned on the current terrain.
			_edits[member] = tx.state[member]
	_commit(net, tx)
	for base in recover:
		_recover(net, base)
	if not recover.is_empty():
		net._haul_len.clear()
		net._recompute_live()
		_rebake(net)


func _recover(net: SupplyNet, f: Fob) -> void:
	net._haul_len.clear()
	net._recompute_live()
	_rebake(net)
	net._relink_base(f, false)
	var id := f.get_instance_id()
	var link: Dictionary = net.links.get(id, {})
	var path := _full_path(net, f, link, link.get("roads", []))
	if (bool(link.get("wet", false)) or path.is_empty() or net._route_cut(path)
			or not _dependency_open(net, f, link.get("to"), {}, {})):
		net.links.erase(id)
		net._road_owed.erase(id)


func _gate_at(net: SupplyNet, f: Fob) -> Vector3:
	if f.team < 0 or f.team >= net.gates.size():
		return Vector3.INF
	return net.gates[f.team]


func _upstream_target(net: SupplyNet, f: Fob, to: Fob, owners: Dictionary) -> Dictionary:
	var gate := _gate_at(net, f)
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


func _prepare(net: SupplyNet, f: Fob, link: Dictionary, edit: Dictionary,
		points: PackedVector2Array, target: Dictionary, links: Dictionary = {}) -> Dictionary:
	var roads: Array = link.get("roads", [])
	var old_count := _editable_count(link, roads, edit)
	var path_link := link
	var start := _xz(f.delivery_point())
	var finish: Vector2
	var tail: Array = []
	if target.is_empty():
		if roads.is_empty():
			return _route_failure(f, start, start, "missing installed road")
		finish = link.get("spur", roads.back().b)
		if old_count < 0:
			return _route_failure(f, start, finish, "missing installed branch boundary")
		tail = roads.slice(old_count)
	elif target.has("owner"):
		finish = target.at
		tail = target.tail
		path_link = {"to": target.to, "spur": finish}
	else:
		finish = _xz(target.at)
		path_link = {"to": target.to}

	# Query with finite coordinates so the rotation extension leaves door caches alone.
	var half: float = net.game.arena.half
	if not _inside(start, half) or not _inside(finish, half):
		return _route_failure(f, start, finish, "endpoint outside map")
	var outside := Vector2.ONE * (half + 1024.0)
	var all_obstacles := net._obstacles(outside, outside)
	var obstacles := net._obstacles(start, finish)
	var previous := start
	for point in points:
		if not _inside(point, half) or SupplyNet._in_any(point, all_obstacles):
			return _route_failure(f, previous, point, "waypoint outside map or inside obstacle")
		previous = point

	var id := f.get_instance_id()
	var search_state := {"id": id, "roads": roads, "count": old_count,
		"reuse": links.is_empty() and net.links.has(id)}
	var search := _search_leg.bind(net, search_state, obstacles, half)
	var upstream = path_link.get("to")
	var can_reuse: bool = old_count > 0 and old_count <= roads.size() and not link.get("wet", false)
	var can_arrive: bool = (can_reuse and not link.has("spur") and not path_link.has("spur")
		and is_instance_valid(upstream) and upstream == link.get("to")
		and _xz(upstream.delivery_point()).distance_to(finish) <= JOIN_EPSILON)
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
			return _route_failure(f, at, goal, reason)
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
			state.view = net.call("_bf_route_view", state.id, state.roads, state.count, state.reuse)
		if state.view == null:
			return {"reason": "missing road graph"}
		roads = _leg(net, state.view, start, finish, obstacles)
	return {"roads": roads, "reason": _branch_failure(net, roads, start, finish, obstacles, half)}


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


func _route_failure(f: Fob, start: Vector2, finish: Vector2, reason: String) -> Dictionary:
	var now := Time.get_ticks_msec()
	var id := f.get_instance_id()
	if now >= _route_warning_at.get(id, 0):
		_route_warning_at[id] = now + 4000
		push_warning("Better Placement route %s #%d: %s -> %s (%s)" % [f.name, id, start, finish, reason])
	return {}


func _candidate(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
		fresh: Array, tail: Array, finish: Vector2, links: Dictionary, diagnose := false) -> Dictionary:
	var path := _full_path(net, f, link, roads, links)
	if path.is_empty() or net._route_cut(path):
		if diagnose:
			var reason := "upstream path or crossing unavailable" if path.is_empty() else "native route cut"
			return _route_failure(f, _xz(f.delivery_point()), finish, reason)
		return {}
	return {"roads": roads, "path": path, "fresh": fresh, "end": finish,
			"editable_count": roads.size() - tail.size()}


func _editable_count(link: Dictionary, roads: Array, edit: Dictionary) -> int:
	if not link.has("spur"):
		return roads.size()
	if edit.has("editable_count"):
		return edit.editable_count
	return _spur_split(roads, link.spur)


func _spur_split(roads: Array, join: Vector2) -> int:
	for i in range(roads.size() - 1, -1, -1):
		if (roads[i].b as Vector2).distance_to(join) <= JOIN_EPSILON:
			if i + 1 == roads.size() or (roads[i + 1].a as Vector2).distance_to(join) <= SPUR_GAP:
				return i + 1
	return -1


func _leg(net: SupplyNet, view, start: Vector2, finish: Vector2, obstacles: Array) -> Array:
	var roads: Array = []
	var at := start
	for goal: Vector2 in view.route(start, finish, obstacles):
		if at.distance_to(goal) >= 2.0:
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


func _full_path(net: SupplyNet, f: Fob, link: Dictionary, roads: Array,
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
		link = _link_at(net, id, links)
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


func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
