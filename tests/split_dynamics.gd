# Include native bridge fixture
# Include split join helpers
var routes_api
var dynamic_bridge: TankBridge
var crossing_signatures: Array[String] = []
var events: Array = []

func split_setup(api) -> bool:
	routes_api = api
	api.register_battle_action("dynamic_build", _dynamic_build)
	api.register_battle_action("dynamic_open", _dynamic_open)
	api.register_battle_action("dynamic_cut", _dynamic_cut)
	api.register_battle_action("dynamic_lost", _dynamic_lost)
	api.register_battle_action("dynamic_host_loss", _dynamic_host_loss)
	api.register_battle_action("dynamic_read", _dynamic_read)
	return api.where() == "battle"

func _dynamic_build(request: Dictionary) -> void:
	g = routes_api.get_game()
	var net: SupplyNet = g.supply
	var team: int = g.command.team
	var at: Vector3 = request.at
	net.credit(team, 1000.0)
	var f: Fob
	if request.exact:
		f = net.build_fob(at, team, true)
	else:
		for dist: float in [0.0, 65.0, 85.0, 105.0, 140.0, 180.0]:
			for i in 16:
				var pt := at + Vector3(cos(i * TAU / 16), 0, sin(i * TAU / 16)) * dist
				if net.can_place(pt, team):
					f = net.build_fob(pt, team, true)
					if f != null:
						break
			if f != null:
				break
	if f == null:
		_publish("built-" + str(request.index), {"id": 0, "why": net.placement_error(at, team, true)})
		return
	if not f.built:
		var cells: Array = [f.site_cell]
		g.trench.works[f.site_cell].done = true
		NetWorks.root(g, g.trench.finish_works.bind(cells), [NetWorks.Ev.DONE, cells])
	_publish("built-" + str(request.index), {"id": g.net_game.id_of(f)})

func _publish(key: String, value: Dictionary) -> void:
	var path := "user://dynamic-" + key
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	file.store_var(value)
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		push_error("Could not publish " + key)

func _await_report(key: String) -> Dictionary:
	var path := "user://dynamic-" + key
	for frame in 600:
		if FileAccess.file_exists(path):
			return FileAccess.open(path, FileAccess.READ).get_var()
		await wait_frames(1)
	return {}

func _fob(id: int) -> Fob:
	var f := g.net_game.obj(id) as Fob
	return f if is_instance_valid(f) and g.supply.fobs.has(f) else null

func _build(index: int, at: Vector3, exact := false) -> Fob:
	if not routes_api.in_battle("dynamic_build", {"index": index, "at": at, "exact": exact}):
		return null
	var receipt := await _await_report("built-" + str(index))
	if int(receipt.get("id", 0)) <= 0:
		print("PROBE dynamic fixture refused ", receipt)
		return null
	for frame in 600:
		var f := _fob(int(receipt.id))
		if f != null and f.built:
			return f
		await wait_frames(1)
	return null

func _record_crossing() -> void:
	crossing_signatures.append(g.supply.river.signature())
	events.append(["crossings", Engine.get_process_frames()])

func _dynamic_open(request: Dictionary) -> void:
	var host := _fob(int(request.host))
	var net: SupplyNet = g.supply
	net.crossings_changed.connect(_record_crossing)
	var site: Dictionary = BridgeLayer.site_near(g, BRIDGES_WANT, net.gates[host.team], 24.0)
	if site.get("ok", false):
		dynamic_bridge = net.lay_tank_bridge(site.at, site.axis, host.team, Game.faction_of(host.team))
	_publish("open", {"error": "" if bridges_open(dynamic_bridge) else "No open bridge at native site",
		"now_uses_bridge": net.links[host.get_instance_id()].get("cross", []).has(dynamic_bridge),
		"state": _snapshot(request.ids)})

func _dynamic_cut(request: Dictionary) -> void:
	var host := _fob(int(request.host))
	var net: SupplyNet = g.supply
	var error := await bridges_cut(net, host.team, dynamic_bridge, net.links[host.get_instance_id()].roads, crossing_signatures)
	_publish("cut", {"error": error, "state": _snapshot(request.ids)})

func _dynamic_lost(request: Dictionary) -> void:
	var host := _fob(int(request.host))
	g.supply.on_fob_lost(host)
	events.append(["lost", Engine.get_process_frames()])
	_publish("lost", {"error": "", "state": _snapshot(request.ids)})

func _point_keys(roads: Array) -> Array:
	return join_road_shape(roads)

func _snapshot(ids: Array) -> Dictionary:
	var net: SupplyNet = g.supply
	var network = net._bf_route_network
	var plan := {}
	for row in _point_keys(g.arena.plan.roads):
		plan[row] = true
	var claims := {}
	for row in _point_keys(g.arena.plan.roads.slice(0, net._base_roads)):
		claims[row] = true
	for link: Dictionary in net.links.values():
		for row in _point_keys(link.get("roads", [])):
			claims[row] = true
	var rows := {}
	for id in ids:
		var f := _fob(int(id))
		if f == null:
			continue
		var link: Dictionary = net.links.get(f.get_instance_id(), {})
		var edit: Dictionary = f.get_meta("bp_route_edit", {})
		var view: Dictionary = network.current(f)
		var owner = view.get("join_owner")
		var roads := _point_keys(link.get("roads", []))
		rows[id] = {"to": g.net_game.id_of(link.get("to")), "roads": roads, "haul": net.haul_path(f),
			"owner": g.net_game.id_of(owner), "points": view.get("points", []),
			"persisted": edit, "spur": link.get("spur"), "wet": net._wet_cut(link), "live": net.is_live(f)}
	return {"rows": rows, "plan": plan, "claims": claims, "signature": net.river.signature(), "events": events.duplicate(true)}

func _dynamic_read(request: Dictionary) -> void:
	_publish(request.key, _snapshot(request.ids))

func _paired(key: String, ids: Array) -> Dictionary:
	if not routes_api.in_battle("dynamic_read", {"key": key, "ids": ids}):
		return {}
	var battle := await _await_report(key)
	var window := _snapshot(ids)
	_publish("window-" + key, window)
	return {"battle": battle, "window": window}

func _old_on_plan(before: Dictionary, after: Dictionary, id: int) -> int:
	var count := 0
	var current: Array = after.rows.get(id, {}).get("roads", [])
	for row in before.rows[id].roads:
		if row not in current and after.plan.has(row) and not after.claims.has(row):
			count += 1
	return count

func _stable(phase: String, ids: Array, before: Dictionary, battle_first: Dictionary) -> Dictionary:
	var first := _snapshot(ids)
	await wait_frames(120)
	var mid := await _paired(phase + "-120", ids)
	await wait_frames(120)
	var last := await _paired(phase + "-240", ids)
	if mid.is_empty() or last.is_empty() or mid.battle.is_empty() or last.battle.is_empty():
		return {}
	var steady: bool = mid.battle.rows == last.battle.rows and mid.window.rows == last.window.rows
	print("PROBE dynamic ", phase, " immediate_equal=", battle_first.rows == first.rows,
		" late_equal=", last.battle.rows == last.window.rows, " unchanged_between_samples=", steady,
		" signature_equal=", last.battle.signature == last.window.signature)
	for id in ids:
		var b: Dictionary = last.battle.rows.get(id, {})
		var w: Dictionary = last.window.rows.get(id, {})
		print("PROBE dynamic FOB ", id, " equal=", b == w, " to=", [b.get("to"), w.get("to")],
			" roads=", [b.get("roads", []).size(), w.get("roads", []).size()],
			" haul=", [b.get("haul", []).size(), w.get("haul", []).size()],
			" owner=", [b.get("owner"), w.get("owner")], " points=", [b.get("points"), w.get("points")],
			" persisted_join=", [b.get("persisted", {}).get("join"), w.get("persisted", {}).get("join")],
			" unclaimed_old_in_plan=", [_old_on_plan(before.battle, last.battle, id), _old_on_plan(before.window, last.window, id)])
	return last if steady else {}

func _apply(f: Fob, candidate: Dictionary) -> bool:
	var bp = g.command._bf_placement
	if candidate.is_empty() or not bp._route_network.apply(f, candidate):
		return false
	for frame in 360:
		if bp._split_routes._waiting_seq == 0:
			return true
		await wait_frames(1)
	return false

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	var net: SupplyNet = g.supply
	if net.river == null or routes_api.where() != "window":
		return "Expected split river fixture"
	net.crossings_changed.connect(_record_crossing)
	var host := await _build(1, BRIDGES_FOB_AT, true)
	if host == null:
		return "Missing host FOB"
	var branch := await _build(2, host.global_position + Vector3(-62, 0, -90))
	var child := await _build(3, host.global_position + Vector3(60, 0, -125))
	if branch == null or child == null:
		return "Missing branch/ordinary downstream FOBs"
	var network = net._bf_route_network
	var upstream: Fob = net.links[host.get_instance_id()].get("to")
	if not await _apply(child, network.preview_upstream(child, host)) or net.links[child.get_instance_id()].to != host:
		return "Could not set ordinary downstream to host"
	var route: Dictionary = network.current(host)
	var join := join_preview_midway(network, branch, host, route.roads, PackedVector2Array(), null, 2)
	if join.is_empty() or not await _apply(branch, join.candidate):
		return "Could not share the stock route"
	if network.current(branch).join_owner != host or net.links[branch.get_instance_id()].to == host:
		return "Expected a shared-only branch on the host"
	var ids := [g.net_game.id_of(host), g.net_game.id_of(branch), g.net_game.id_of(child)]
	var before := await _paired("base", ids)
	if before.is_empty() or before.battle.rows != before.window.rows:
		return "Initial roads/records differ"
	print("PROBE native river fixtures host/branch/ordinary=", ids, " upstream=", g.net_game.id_of(upstream))
	var request := {"host": ids[0], "ids": ids}
	for phase: String in ["open", "cut", "lost"]:
		if not routes_api.in_battle("dynamic_" + phase, request):
			return "Could not send " + phase
		var outcome := await _await_report(phase)
		if outcome.is_empty() or outcome.error != "":
			return phase + ": " + str(outcome.get("error", "missing receipt"))
		if phase == "open":
			print("PROBE battle host chooses newly laid bridge immediately=", outcome.now_uses_bridge)
		var after := await _stable(phase, ids, before, outcome.state)
		if after.is_empty() or after.battle.rows != after.window.rows:
			return "Road/record divergence after " + phase
		var old: Dictionary = before.window.rows
		var now: Dictionary = after.window.rows
		if phase != "lost":
			if (now[ids[0]].roads == old[ids[0]].roads or now[ids[0]].haul.is_empty()
					or now[ids[2]].to != ids[0] or now[ids[2]].haul == old[ids[2]].haul):
				return phase + ": original crossing did not replan the host and ordinary downstream"
		elif (now.has(ids[0]) or now[ids[2]].to == ids[0] or now[ids[1]].owner != 0
				or not now[ids[1]].persisted.is_empty() or now[ids[1]].roads != old[ids[1]].roads):
			return "Loss did not release stale sharing while preserving the branch route"
		before = after
	var current: Dictionary = network.current(branch)
	for i in range(1, int(current.editable_count) - 1):
		var road: TownPlan.Road = current.roads[i]
		var point := road.a.lerp(road.b, 0.5) + (road.b - road.a).normalized().orthogonal() * 5.0
		var candidate: Dictionary = network.preview(branch, PackedVector2Array([point]))
		if candidate.is_empty():
			continue
		if not await _apply(branch, candidate) or network.current(branch).points != candidate.points:
			return "Post-destruction edit did not install"
		var checked := await _paired("post-edit", ids)
		if checked.is_empty() or checked.battle.rows != checked.window.rows:
			return "Post-destruction edit differs"
		print("PROBE dynamic post-loss branch edit retained on both ends")
		return await _host_loss_case(branch)
	return "No legal point after native destruction"

# The synthetic change replaces only the host's road array. CROSSINGS and LOST
# then run through the native event stream in that order.
func _replace_host_link(host: Fob) -> void:
	var key := host.get_instance_id()
	var link: Dictionary = g.supply.links[key].duplicate()
	link.roads = link.roads.duplicate()
	g.supply.links[key] = link

func _dynamic_host_loss(request: Dictionary) -> void:
	var host := _fob(request.host)
	var ids: Array = request.ids
	if request.replace:
		_replace_host_link(host)
		var before := _snapshot(ids)
		var notifications := crossing_signatures.size()
		g.supply.on_crossings_changed()
		_publish("host-notified", {"before": before.rows, "after": _snapshot(ids).rows,
			"notifications": crossing_signatures.size() - notifications})
	g.supply.on_fob_lost(host)
	_publish("host-lost-" + str(request.host), _snapshot(ids))

func _record_host_notification(ids: Array, report: Dictionary) -> void:
	report["rows"] = _snapshot(ids).rows

func _host_loss_case(branch: Fob) -> String:
	var net: SupplyNet = g.supply
	var network = net._bf_route_network
	var upstream: Fob = net.links[branch.get_instance_id()].get("to")
	var points: PackedVector2Array = network.current(branch).points
	var bid: int = g.net_game.id_of(branch)
	if not is_instance_valid(upstream) or points.is_empty():
		return "Host-loss fixture needs an ordinary waypoint and independent upstream"
	for replace: bool in [true, false]:
		var offset := Vector3(65, 0, -65) if replace else Vector3(-65, 0, -65)
		var host := await _build(4 if replace else 5, branch.global_position + offset)
		if host == null or not await _apply(host, network.preview_upstream(host, upstream)):
			return "Could not build the independent shared host"
		var route: Dictionary = network.current(host)
		var join := join_preview_midway(network, branch, host, route.roads, points)
		if join.is_empty() or not await _apply(branch, join.candidate):
			return "Could not join the host without losing the ordinary point"
		var aid: int = g.net_game.id_of(host)
		var ids := [aid, bid]
		var shared := await _paired("host-shared-" + str(aid), ids)
		if shared.is_empty() or shared.battle.rows != shared.window.rows:
			return "Active shared host state did not converge"
		var before: Dictionary = shared.window.rows[bid]
		if before.owner != aid or before.persisted.get("join", 0) <= 0 or before.to != g.net_game.id_of(upstream):
			return "Host must be a sharing dependency only"
		var notification := {}
		if replace:
			_replace_host_link(host)
			var stale: Dictionary = _snapshot(ids).rows[bid]
			if stale.owner != 0 or stale.persisted.get("join", 0) <= 0 or stale.roads != before.roads:
				return "Host replacement did not produce a stale record over unchanged branch roads"
			net.crossings_changed.connect(_record_host_notification.bind(ids, notification), CONNECT_ONE_SHOT)
		if not routes_api.in_battle("dynamic_host_loss", {"host": aid, "ids": ids, "replace": replace}):
			return "Could not queue native host loss"
		var key := "host-lost-" + str(aid)
		var battle := await _await_report(key)
		for frame in 420:
			if _fob(aid) == null:
				break
			await wait_frames(1)
		var after := await _paired(key + "-paired", ids)
		if battle.is_empty() or after.is_empty() or battle.rows.has(aid) or after.window.rows.has(aid):
			return "Native loss did not remove the host on both peers"
		if after.battle.rows != after.window.rows:
			return "Native host-loss replay differs"
		var surviving: Dictionary = after.window.rows[bid]
		if replace:
			var notified := await _await_report("host-notified")
			if (notified.is_empty() or notified.notifications != 1 or notification.is_empty()
					or notified.before[bid].persisted.get("join", 0) <= 0 or notified.after != notification.rows):
				return "Missing paired native CROSSINGS observation"
			var clean: Dictionary = notified.after[bid]
			if (clean.owner != 0 or clean.persisted.get("join", 0) != 0 or clean.points != points
					or clean.roads != before.roads or clean.haul != before.haul or clean.to != before.to
					or surviving.roads != before.roads or surviving.haul != before.haul):
				return "Native CROSSINGS did not clear stale sharing before LOST, or the branch route changed"
		elif surviving.roads == before.roads or surviving.haul == before.haul:
			return "Direct loss of a still-valid shared host did not replan its branch"
		if (surviving.owner != 0 or surviving.persisted.get("join", 0) != 0
				or surviving.points != points or surviving.to != before.to):
			return "Native loss did not preserve independent branch edit and upstream"
		print("PROBE dynamic host loss replaced=", replace, " before_segments=", before.roads.size(),
			" after_segments=", surviving.roads.size(), " same_geometry=", before.roads == surviving.roads,
			" same_haul=", before.haul == surviving.haul, " points=", surviving.points,
			" to=", surviving.to, " persisted_join=", surviving.persisted.get("join", 0), " parity=true")
		var edit: Dictionary = network.preview(branch, PackedVector2Array())
		if edit.is_empty() or not await _apply(branch, edit):
			return "Could not continue ordinary editing after host loss"
		var edited := await _paired(key + "-edited", [bid])
		if edited.is_empty() or edited.battle.rows != edited.window.rows or not edited.window.rows[bid].points.is_empty():
			return "Post-loss ordinary edit did not replay"
		if not await _apply(branch, network.preview(branch, points)) or network.current(branch).points != points:
			return "Could not restore the ordinary point for the next control"
	return ""
