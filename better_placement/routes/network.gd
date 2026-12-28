extends RefCounted

var grading
var split_mode := false
var split_request: Callable

var _solver
var _constraints
var _records

# Each edit pairs its points with group IDs (zero for ordinary points).
# The host records whether each anchor was an ordinary point before joining.
var _edits: Dictionary = {}
var _next_group := 1
var _revision := 0


func _init(solver, constraints_script: GDScript, records_script: GDScript) -> void:
	_solver = solver
	_constraints = constraints_script.new(solver, _edits)
	_records = records_script.new(solver, _constraints)


func obstacle_state(net: SupplyNet) -> Array:
	var arena: Arena = net.game.arena
	if not is_instance_valid(arena) or arena.plan == null:
		return []
	# Use native world counters and only sample obstacles outside the box registry.
	var state: Array = [arena.boxes.size(), arena.shape_changes, arena.plan.roads.size(), net._cross_sig]
	for base: Fob in net.fobs:
		if is_instance_valid(base):
			state.append([base.get_instance_id(), base.global_transform, base.delivery_point(),
				base.team, base.built, base.hp > 0, base.hesco != null, base.house != null])
	for facility: Facility in net.facilities:
		if is_instance_valid(facility):
			state.append([facility.get_instance_id(), facility.global_transform,
				facility.kind, facility.team, facility.built, facility.hp > 0])
	return state


func point_state(f: Fob) -> Dictionary:
	var net: SupplyNet = _constraints.supply_for(f)
	if net == null:
		return {}
	var id := f.get_instance_id()
	var link: Dictionary = _solver.link_at(net, id, {})
	var roads: Array = link.get("roads", [])
	if roads.is_empty():
		return {}
	var edit: Dictionary = _constraints.visible_edit(net, _constraints.edit_for(f, link))
	var count := maxi(0, _solver.editable_count(link, roads, edit))
	if edit.is_empty():
		return _point_result({}, count, 0)
	return _point_result(edit, count, edit.owner)


func current(f: Fob) -> Dictionary:
	var result := point_state(f)
	if result.is_empty():
		return {}
	var net: SupplyNet = _constraints.supply_for(f)
	var route := net.haul_path(f)
	if route.is_empty():
		return {}
	result["path"] = route
	result["roads"] = _solver.copy_roads(net.links[f.get_instance_id()].roads)
	return result


func _point_result(edit: Dictionary, count: int, owner_id: int) -> Dictionary:
	var points: PackedVector2Array = edit.get("points", PackedVector2Array())
	var markers: PackedInt32Array = edit.get("markers", PackedInt32Array())
	var indices: PackedInt32Array = _solver.indices_from_markers(markers)
	var result := {"points": points.duplicate(), "shared_indices": indices, "editable_count": count}
	var owner: Fob = _constraints.fob_from_id(owner_id)
	if owner != null:
		result["join_owner"] = owner
	return result


func targets(f: Fob) -> Array[Dictionary]:
	return _upstream_targets(f, false)


func upstream_options(f: Fob) -> Array[Dictionary]:
	return _upstream_targets(f, true)


func _upstream_targets(f: Fob, include_refusals: bool) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	var net: SupplyNet = _constraints.supply_for(f)
	if net == null:
		return result
	var gate: Vector3 = _constraints.gate_at(net, f)
	if gate.is_finite():
		result.append({"at": gate, "to": null})
	elif not include_refusals:
		return result
	var owners: Dictionary = _constraints.state_owners(_constraints.state(net))
	for to: Fob in net.fobs:
		if not is_instance_valid(to) or to.team != f.team or not to.built or to.hp <= 0:
			continue
		var target: Dictionary = _constraints.upstream_target(net, f, to, owners)
		if split_mode and not target.has("refusal") and not _split_chain(net, to):
			target = {"at": Vector3.INF, "to": to, "refusal": "SHARED ROUTE UNAVAILABLE"}
		if not target.has("refusal") or include_refusals:
			result.append(target)
	return result


func preview_upstream(f: Fob, to: Fob) -> Dictionary:
	return _preview(f, {"kind": "upstream", "to": to})


func is_manual(f: Fob) -> bool:
	var net: SupplyNet = _constraints.supply_for(f)
	return net != null and bool(_constraints.edit_for(f, _solver.link_at(net, f.get_instance_id(), {})).get("manual", false))


func preview(f: Fob, points: PackedVector2Array) -> Dictionary:
	return _preview(f, {"kind": "points", "points": points.duplicate()})


func preview_move(f: Fob, index: int, at: Vector2) -> Dictionary:
	return _preview(f, {"kind": "move", "index": index, "at": at})


func preview_delete(f: Fob, index: int) -> Dictionary:
	return _preview(f, {"kind": "delete", "index": index})


func can_join(f: Fob, owner: Fob) -> bool:
	var net: SupplyNet = _constraints.supply_for(f)
	return net != null and _constraints.can_join(net, f, owner, {}, {})


func can_snap_join(f: Fob, owner: Fob, from_segment: int) -> bool:
	var net: SupplyNet = _constraints.supply_for(f)
	return net != null and (_constraints.can_join(net, f, owner, {}, {})
		or _constraints.can_rehost_join(net, f, owner, from_segment))


func preview_join(f: Fob, points: PackedVector2Array, index: int, owner: Fob,
		at: Vector2, segment: int, from_segment := -1) -> Dictionary:
	if not is_instance_valid(owner) or index < 0 or index >= points.size() or segment < 0:
		return {}
	return _preview(f, {"kind": "join", "points": points.slice(0, index + 1),
		"owner": owner.get_instance_id(), "at": at, "segment": segment, "from_segment": from_segment})


func _preview(f: Fob, request: Dictionary) -> Dictionary:
	var net: SupplyNet = _constraints.supply_for(f)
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
	result["roads"] = _solver.copy_roads(route.roads)
	result["path"] = route.path
	return result


func apply(f: Fob, candidate: Dictionary) -> bool:
	var net: SupplyNet = _constraints.supply_for(f)
	if net == null or (Net.puppet() and not split_request.is_valid()):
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
			or not _solver.same_roads(candidate.roads, route.roads)):
		return false
	for changed: int in tx.plans:
		var before: Dictionary = source.plans.get(changed, {})
		var after: Dictionary = tx.plans[changed]
		if (source.request.get("kind") == "upstream"
				and (tx.state[changed] != source.state.get(changed)
					or tx.owners[changed] != source.owners.get(changed)
					or after.route.editable_count != before.get("route", {}).get("editable_count"))):
			return false
		if (before.is_empty() or not _constraints.same_link(after.source, before.source)
				or after.source.wet != before.source.wet or after.target.get("to") != before.target.get("to")
				or after.target.get("owner") != before.target.get("owner")
				or after.target.get("at") != before.target.get("at") or after.route.path != before.route.path
				or not _solver.same_roads(after.route.roads, before.route.roads)):
			return false
	if split_request.is_valid():
		return split_request.call(f, source.request)
	_commit(net, tx)
	return true


func _plan(net: SupplyNet, f: Fob, request: Dictionary) -> Dictionary:
	if split_mode and (request.get("kind") not in ["points", "upstream"] or not split_editable(net, f)):
		return {}
	var tx := _transaction(net)
	var id := f.get_instance_id()
	var edit: Dictionary = _constraints.draft(tx, id)
	var points: PackedVector2Array
	var markers: Variant
	match request.get("kind"):
		"points":
			points = request.points
			markers = _constraints.match_markers(edit, points)
			if markers == null or not _constraints.keeps_join(edit, markers):
				return {}
			edit.points = points
			edit.markers = markers
		"upstream":
			var to = request.get("to")
			var target: Dictionary = _constraints.upstream_target(net, f, to, _constraints.state_owners(tx.state))
			if target.has("refusal") or (split_mode and (target.has("detach") or not _split_chain(net, to))):
				return {}
			var detach: int = target.get("detach", 0)
			if detach != 0:
				_constraints.draft(tx, detach)
				_constraints.leave(tx, detach)
				tx.ends[detach] = {"to": _solver.link_at(net, detach, {}).get("to")}
				tx["detach"] = detach
			_constraints.leave(tx, id)
			_constraints.keep_anchors(edit)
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
						_constraints.drop_marker(net, tx, member, group, true)
			else:
				var at: Vector2 = request.at
				if not at.is_finite():
					return {}
				for member: int in tx.state.keys():
					var slot: int = tx.state[member].markers.find(group)
					if slot >= 0:
						var draft: Dictionary = _constraints.draft(tx, member)
						points = draft.points.duplicate()
						points[slot] = at
						draft.points = points
		"join":
			if not _constraints.request_join(net, f, tx, edit, request):
				return {}
		_:
			return {}
	if not _build_transaction(net, tx):
		return {}
	if split_mode and not _split_plans(net, f, tx):
		return {}
	return tx


func _transaction(net: SupplyNet, normalize: bool = true) -> Dictionary:
	return {"state": _constraints.state(net, normalize), "dirty": {}, "ends": {}, "plans": {}, "links": {},
		"owners": {}, "pins": {}, "next_group": _next_group}


func _build_transaction(net: SupplyNet, tx: Dictionary, losing_fob: bool = false) -> bool:
	# Include joined descendants, including those reached through a plain upstream link.
	var affected: Dictionary = tx.dirty.duplicate()
	if losing_fob:
		tx["loss_edits"] = affected.duplicate()
	var progress := true
	while progress:
		progress = false
		for f: Fob in net.fobs:
			if _constraints.supply_for(f) != net:
				continue
			var id := f.get_instance_id()
			if affected.has(id):
				continue
			var edit: Dictionary = tx.state.get(id, {})
			var owner: int = _constraints.group_owner(tx.state, edit.get("join", 0))
			var upstream = _solver.link_at(net, id, {}).get("to")
			if affected.has(owner) or (is_instance_valid(upstream) and affected.has(upstream.get_instance_id())):
				affected[id] = true
				progress = true
				if owner != 0:
					tx.dirty[id] = true
	while true:
		# Loss recovery can retain an otherwise dirty route after a failed plan.
		tx.search = {} if losing_fob else {"dirty": tx.dirty, "pins": tx.pins, "ends": tx.ends,
			"state": tx.state, "constraints": _constraints, "solver": _solver}
		tx.retry_search = false
		var seen := {}
		for id: int in tx.dirty:
			if not _build_route(net, tx, id, seen, losing_fob) and not losing_fob:
				if not tx.retry_search:
					return false
				break
		if not tx.retry_search:
			break
		# A pin fell back to a full rebuild. Earlier plans used the old filter.
		tx.plans.clear()
		tx.links.clear()
		tx.owners.clear()
	return true


func _build_route(net: SupplyNet, tx: Dictionary, id: int, seen: Dictionary,
		losing_fob: bool) -> bool:
	if seen.has(id):
		return seen[id]
	seen[id] = false
	var f: Fob = _constraints.fob_from_id(id)
	if _constraints.supply_for(f) != net:
		return false
	var link: Dictionary = _solver.link_at(net, id, {})
	var edit: Dictionary = tx.state.get(id, {})
	var owner: int = _constraints.group_owner(tx.state, edit.get("join", 0))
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
		var installed: Dictionary = _constraints.visible_edit(net, _constraints.edit_for(f, link))
		var detached: bool = _solver.detached_spur(link, installed)
		if owner != 0:
			target = _constraints.join_target(net, f, owner, edit.join, edit.points[-1], tx)
			if target.is_empty():
				_solver.fail_route(f, _solver.xz(f.delivery_point()), edit.points[-1], "shared anchor or host path unavailable")
				return false
		elif not ending.is_empty() or detached:
			var at: Vector3 = _constraints.gate_at(net, f) if upstream == null else upstream.delivery_point()
			if not at.is_finite():
				return false
			target = {"at": at, "to": upstream}
		var route := {}
		var keep_first: bool = losing_fob and not tx.loss_edits.has(id)
		if keep_first:
			route = _solver.retain_branch(net, f, link, installed, target, tx.links)
		if tx.pins.has(id) and not detached and (target.is_empty() or target.has("owner")):
			route = _solver.pin_route(net, f, link, installed, target, tx.links, tx.pins[id])
			if route.is_empty() and not losing_fob:
				tx.pins.erase(id)
				tx.retry_search = true
				return false
		if route.is_empty():
			route = _solver.prepare(net, f, link, installed, edit.points, target, tx.links, tx.search)
		if route.is_empty() and losing_fob and ending.is_empty() and not keep_first:
			route = _solver.retain_branch(net, f, link, installed, target, tx.links)
		if route.is_empty():
			return false
		var ends: PackedInt32Array = _solver.edit_waypoint_ends(route.roads, edit, route.editable_count)
		if ends.size() != edit.points.size():
			_solver.fail_route(f, _solver.xz(f.delivery_point()), route.end, "ambiguous waypoint endpoints")
			return false
		var source: Dictionary = _constraints.link_ref(link)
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
		var link: Dictionary = _solver.link_at(net, id, {})
		var plan: Dictionary = tx.plans[id]
		var edit: Dictionary = tx.state[id]
		var updated: Dictionary = tx.links[id]
		if (bool(link.get("wet", false)) or updated.get("to") != link.get("to")
				or updated.get("spur") != link.get("spur")
				or not _solver.same_roads(link.get("roads", []), plan.route.roads)):
			var old_roads: Array = link.get("roads", [])
			var old_edit: Dictionary = _constraints.edit_for(_constraints.fob_from_id(id), link)
			var count: int = _solver.editable_count(link, old_roads, old_edit)
			if count > 0 and count <= old_roads.size():
				retired.append(old_roads.slice(0, count))
			updated["cross"] = net._crossings_of(plan.route.roads)
			net.links[id] = updated
			net._road_owed.erase(id)
			changed.append(id)
		edit.applied = _constraints.link_ref(net.links[id])
		edit.editable_count = plan.route.editable_count
		edit.owner = tx.owners[id]
		if edit.points.is_empty() and not edit.manual:
			_edits.erase(id)
		else:
			var points: PackedVector2Array = edit.points
			edit.points = points.duplicate()
			_edits[id] = edit
		_save_record(net, id)
	_next_group = tx.next_group
	_revision += 1
	if not changed.is_empty():
		for id in changed:
			_grade_route(net, _constraints.fob_from_id(id), tx.plans[id].route, net.links[id].has("spur"))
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
			{"at": _solver.xz(f.global_position), "r": keep},
			{"at": route.end, "r": SupplyNet.ROAD_W if spur else keep},
		])


func _rebake(net: SupplyNet) -> void:
	net._rebake_roads()
	net._rg_built = false


func restore_records(net: SupplyNet) -> void:
	_edits.merge(_records.read(net))
	for f: Fob in net.fobs:
		if not is_instance_valid(f):
			continue
		var id := f.get_instance_id()
		var edit: Dictionary = _edits.get(id, {})
		_save_record(net, id, true)
		if not edit.is_empty():
			for group: int in edit.markers:
				_next_group = maxi(_next_group, group + 1)
	if not _edits.is_empty():
		_revision += 1


func reconcile(net: SupplyNet) -> void:
	if _edits.is_empty() or not is_instance_valid(net) or not is_instance_valid(net.game):
		return
	var arena = net.game.arena
	if arena == null or arena.plan == null or arena.field == null:
		return
	for id: int in _edits:
		var link: Dictionary = _solver.link_at(net, id, {})
		if not is_instance_id_valid(id) or not _constraints.same_link(link, _edits[id].applied):
			_normalize_records(net)
			return


func _normalize_records(net: SupplyNet) -> void:
	var state: Dictionary = _constraints.state(net)
	var owners: Dictionary = _constraints.state_owners(state)
	var changed := false
	for id: int in _edits.keys():
		var edit: Dictionary = state.get(id, {})
		if not edit.is_empty():
			edit.owner = owners[id]
			if edit.points.is_empty() and not edit.manual:
				edit = {}
		if _edits[id] == edit:
			continue
		if edit.is_empty():
			_edits.erase(id)
		else:
			_edits[id] = edit
		# Surviving records still refer to the same installed link.
		_save_record(net, id, true)
		changed = true
	if changed:
		_revision += 1


func _save_record(net: SupplyNet, id: int, same_link: bool = false) -> void:
	_records.write(_constraints.fob_from_id(id), _solver.link_at(net, id, {}),
		_edits.get(id, {}), same_link)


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
	_save_record(net, id)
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
				_constraints.drop_marker(net, tx, member, recorded.join, false)
			else:
				# Native relinking has already replaced this branch. Its old
				# shared constraints cannot serve any remaining descendants.
				_edits.erase(member)
				_save_record(net, member)
				missing.append(member)
	for group: int in abandoned:
		var host: int = _constraints.group_owner(tx.state, group)
		if host == 0:
			continue
		var used := false
		for edit: Dictionary in tx.state.values():
			if edit.join == group:
				used = true
				break
		if not used:
			_constraints.remove_anchor(_constraints.draft(tx, host), group, false)
	var removed_records := not lost.is_empty() or missing.size() > 1
	if tx.dirty.is_empty():
		if removed_records:
			_revision += 1
			_normalize_records(net)
		else:
			reconcile(net)
		return

	_build_transaction(net, tx, true)
	var recover: Array[Fob] = []
	for member: int in tx.dirty:
		if tx.plans.has(member):
			continue
		var base: Fob = _constraints.fob_from_id(member)
		if tx.ends.has(member) or tx.state[member].join != 0:
			_edits.erase(member)
			_save_record(net, member)
			net.links.erase(member)
			net._road_owed.erase(member)
			recover.append(base)
		else:
			# The installed host route can still be used if removing an unused
			# constraint cannot be replanned on the current terrain.
			_edits[member] = tx.state[member]
			_save_record(net, member)
	_commit(net, tx)
	for base in recover:
		_recover(net, base)
	if not recover.is_empty():
		net._haul_len.clear()
		net._recompute_live()
		_rebake(net)
	if removed_records or not recover.is_empty():
		_normalize_records(net)
	else:
		reconcile(net)


func _recover(net: SupplyNet, f: Fob) -> void:
	net._haul_len.clear()
	net._recompute_live()
	_rebake(net)
	net._relink_base(f, false)
	var id := f.get_instance_id()
	var link: Dictionary = net.links.get(id, {})
	var path: PackedVector3Array = _solver.full_path(net, f, link, link.get("roads", []))
	if (bool(link.get("wet", false)) or path.is_empty() or net._route_cut(path)
			or not _constraints.dependency_open(net, f, link.get("to"), {}, {})):
		net.links.erase(id)
		net._road_owed.erase(id)


func waypoint_ends(roads: Array, points: PackedVector2Array, count: int,
		shared_indices: PackedInt32Array = PackedInt32Array(), branch: bool = false) -> PackedInt32Array:
	return _solver.waypoint_ends(roads, points, count, shared_indices, branch)

# Split edits can change one branch. Native descendants derive their haul path from it.
func _split_branch(net: SupplyNet, f: Fob) -> bool:
	if _constraints.supply_for(f) != net or not net.is_live(f):
		return false
	var link: Dictionary = _solver.link_at(net, f.get_instance_id(), {})
	if link.get("spur") != null or link.get("wet", false) or link.get("roads", []).is_empty():
		return false
	var edit: Dictionary = _constraints.edit_for(f, link)
	if edit.get("join", 0) != 0 or not edit.get("anchors", {}).is_empty():
		return false
	for marker: int in edit.get("markers", []):
		if marker != 0:
			return false
	return true


func _split_chain(net: SupplyNet, upstream: Fob) -> bool:
	var seen := {}
	while upstream != null:
		if not _split_branch(net, upstream) or seen.has(upstream):
			return false
		seen[upstream] = true
		upstream = _solver.link_at(net, upstream.get_instance_id(), {}).get("to")
	return true


func split_upstream_refusal(net: SupplyNet, f: Fob, to: Fob, fallback: String) -> String:
	var target: Dictionary = _constraints.upstream_target(net, f, to, {})
	if target.has("refusal"):
		return target.refusal
	if target.has("detach") or not _split_chain(net, to):
		return "SHARED ROUTE UNAVAILABLE"
	return fallback


func _split_descendants(net: SupplyNet, f: Fob) -> Array[Fob]:
	var chain: Array[Fob] = [f]
	var cursor := 0
	while cursor < chain.size():
		var parent: Fob = chain[cursor]
		cursor += 1
		for child: Fob in net.fobs:
			if is_instance_valid(child) and child not in chain and net.links.get(child.get_instance_id(), {}).get("to") == parent:
				chain.append(child)
	return chain


func split_editable(net: SupplyNet, f: Fob) -> bool:
	if not _split_branch(net, f) or not _split_chain(net, net.links[f.get_instance_id()].get("to")):
		return false
	for child in _split_descendants(net, f).slice(1):
		if not _split_branch(net, child):
			return false
	return true


func _split_plans(net: SupplyNet, f: Fob, tx: Dictionary) -> bool:
	var id := f.get_instance_id()
	if tx.plans.size() != 1 or not tx.plans.has(id):
		return false
	for child in _split_descendants(net, f).slice(1):
		var link: Dictionary = net.links[child.get_instance_id()]
		var path: PackedVector3Array = _solver.full_path(net, child, link, link.roads, tx.links)
		if path.is_empty() or net._route_cut(path):
			return false
	return true


func split_stamp(f: Fob) -> String:
	var net: SupplyNet = _constraints.supply_for(f)
	if not is_instance_valid(net):
		return ""
	var link: Dictionary = _solver.link_at(net, f.get_instance_id(), {})
	var edit: Dictionary = _constraints.edit_for(f, link)
	var upstream: Fob = link.get("to")
	var upstream_id: int = net.game.net_game.id_of(upstream) if is_instance_valid(upstream) else 0
	var data := [upstream_id, _records._signature(link), _wire_roads(link.get("roads", [])), link.get("wet", false),
		edit.get("points", PackedVector2Array()), edit.get("manual", false)]
	return var_to_bytes(data).hex_encode().sha256_text()


func split_commit(net: SupplyNet, f: Fob, request: Dictionary) -> Dictionary:
	if not split_editable(net, f):
		return {}
	var tx := _plan(net, f, request)
	var id := f.get_instance_id()
	if tx.is_empty():
		return {}
	var route: Dictionary = tx.plans[id].route
	if route.roads.size() > 2048 or route.fresh.size() > 2048:
		return {}
	_commit(net, tx)
	var edit: Dictionary = tx.state[id]
	return {"roads": _wire_roads(route.roads), "fresh": _wire_roads(route.fresh), "end": route.end,
		"edit": {"points": edit.points, "markers": edit.markers, "anchors": edit.anchors,
			"join": edit.join, "manual": edit.manual, "editable_count": edit.editable_count}}


func split_install(net: SupplyNet, f: Fob, result: Dictionary, target: Dictionary) -> void:
	var id := f.get_instance_id()
	var route := {"roads": _unwire_roads(result.roads), "fresh": _unwire_roads(result.fresh),
		"end": result.end, "editable_count": result.edit.editable_count}
	var updated := _route_link(_solver.link_at(net, id, {}), route, target)
	_commit(net, {"plans": {id: {"route": route}}, "state": {id: result.edit},
		"links": {id: updated}, "owners": {id: 0}, "next_group": _next_group})


func _wire_roads(roads: Array) -> Array:
	var rows := []
	for road: TownPlan.Road in roads:
		rows.append(_records._road_key(road) + [road.highway])
	return rows


func _unwire_roads(rows: Array) -> Array:
	var roads := []
	for row: Array in rows:
		roads.append(TownPlan.Road.new(row[0], row[1], row[2], row[5], row[4], row[3]))
	return roads
