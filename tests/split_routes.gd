var routes_api
# Include split join helpers

func split_setup(api) -> bool:
	routes_api = api
	api.register_battle_action("routes_fixture", _route_fixture)
	api.register_battle_action("routes_snapshot", _route_snapshot)
	api.register_battle_action("routes_replace_host", _replace_battle_host)
	api.register_battle_action("routes_drop", _route_drop)
	return api.where() == "battle"

func _route_fixture(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var from: Vector3 = request.get("at", Vector3(-300, 0, 0))
	var net: SupplyNet = world.supply
	var team: int = world.command.team
	if request.has("at"):
		net.credit(team, 1000.0)
	var f: Fob
	if request.has("at"):
		for distance: float in [0.0, 62.0, 78.0, 100.0, 124.0, 150.0, 185.0, 220.0]:
			for i in 16:
				var at := from + Vector3(cos(i * TAU / 16.0), 0, sin(i * TAU / 16.0)) * distance
				if net.can_place(at, team):
					f = net.build_fob(at, team)
					break
			if is_instance_valid(f):
				break
	else:
		f = net.build_fob(from, team)
	if not is_instance_valid(f):
		push_error("Could not build test FOB")
		return
	var keys: Array = [f.site_cell]
	world.trench.works[f.site_cell].done = true
	NetWorks.root(world, world.trench.finish_works.bind(keys), [NetWorks.Ev.DONE, keys])

func _route_drop(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var f := world.net_game.obj(request.id) as Fob
	if is_instance_valid(f):
		world.supply.on_fob_lost(f)

func _route_snapshot(request: Dictionary) -> void:
	var world: Node = routes_api.get_game()
	var f := world.net_game.obj(request.id) as Fob
	var result := _route_state(world, f)
	var history: Array = world.net_game.get("_log")
	var replies := []
	var reason := ""
	for ev in history:
		if ev is Array and ev.size() == 4 and ev[0] == NetWorks.Ev.CROSSINGS and ev[1] == "bp_route_points_v1":
			replies.append(var_to_bytes(ev).size())
			reason = ev[2].get("reason", "")
	result["messages"] = replies
	result["reason"] = reason
	var path := "user://split-route-" + str(request.step)
	var file := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	file.store_var(result)
	file.close()
	if DirAccess.rename_absolute(path + ".tmp", path) != OK:
		push_error("Could not publish route snapshot")

func _route_state(world: Node, f: Fob) -> Dictionary:
	var net: SupplyNet = world.supply
	var network = net._bf_route_network
	return {"stamp": network.split_stamp(f), "group": network._next_group, "points": network.current(f).points,
		"haul": net.haul_path(f), "way": world.arena.way.segs.size(), "paint": world.arena.plan.roads.size()}

func _compare(f: Fob, step: int, count: int, expected_reason := "") -> bool:
	if not routes_api.in_battle("routes_snapshot", {"step": step, "id": g.net_game.id_of(f)}):
		return false
	var path := "user://split-route-" + str(step)
	for frame in 360:
		if FileAccess.file_exists(path):
			var result: Dictionary = FileAccess.open(path, FileAccess.READ).get_var()
			var messages: Array = result.get("messages", [])
			result.erase("messages")
			var reason: String = result.get("reason", "")
			result.erase("reason")
			var local := _route_state(g, f)
			print("PROBE split routes step=", step, " equal=", result == local, " history bytes=", messages,
				" haul points=", local.haul.size(), " reason=", reason)
			return result == local and messages.size() == count and reason == expected_reason
		await wait_frames(1)
	return false

func _wait_reply(channel) -> bool:
	for frame in 360:
		if channel._waiting_seq == 0:
			return true
		await wait_frames(1)
	return false

func _candidate(network, f: Fob, along: float, side: float) -> Dictionary:
	var current: Dictionary = network.current(f)
	for i in range(1, int(current.editable_count) - 1):
		var road = current.roads[i]
		var at: Vector2 = road.a.lerp(road.b, along) + (road.b - road.a).normalized().orthogonal() * side
		var result: Dictionary = network.preview(f, PackedVector2Array([at]))
		if not result.is_empty() and result.points != current.points:
			return result
	return {}

func probe():
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2 and g.supply._bf_route_network != null:
			break
		await wait_frames(1)
	var known: Array = g.supply.fobs.duplicate()
	if not routes_api.in_battle("routes_fixture", {}):
		return "Fixture request failed"
	var f: Fob
	for frame in 600:
		for candidate: Fob in g.supply.fobs:
			if not known.has(candidate) and candidate.built:
				f = candidate
				break
		if f != null:
			break
		await wait_frames(1)
	var owner = g.command._bf_placement
	var channel = owner._split_routes
	var network = owner._route_network
	if f == null or network == null or not network.split_editable(g.supply, f):
		return "Independent FOB missing"
	var candidate := _candidate(network, f, 0.5, 9)
	if candidate.is_empty() or not await _compare(f, 0, 0):
		return "Preview or initial parity failed"
	if not network.apply(f, candidate) or not await _wait_reply(channel) or not await _compare(f, 1, 1):
		return "Waypoint insert failed"
	var points: PackedVector2Array = candidate.points
	if network.current(f).points != points:
		return "Inserted point absent"
	var before := _route_state(g, f)
	var current: Dictionary = network.current(f)
	var ends: PackedInt32Array = network.waypoint_ends(current.roads, points, current.editable_count, PackedInt32Array(), false)
	if ends.size() != 1:
		return "Missing inserted waypoint end"
	var no_change := {}
	for i in range(int(current.editable_count) - 1):
		var at: Vector2 = current.roads[i].b
		if at in points:
			continue
		var next := points.duplicate()
		next.insert(0 if i < ends[0] else 1, at)
		var preview: Dictionary = network.preview(f, next)
		if not preview.is_empty() and network._solver.same_roads(current.roads, preview.roads):
			no_change = preview
			break
	if no_change.is_empty():
		return "No distinct point edit preserving the route geometry"
	if not network.apply(f, no_change) or not await _wait_reply(channel) or not await _compare(f, 2, 2):
		return "No-geometry edit failed"
	var after := _route_state(g, f)
	if after.way != before.way or after.paint != before.paint or after.points != no_change.points:
		return "No-geometry edit changed map or lost points"
	before = after
	if not channel.request(f, {"points": PackedVector2Array([Vector2(99999, 99999)])}):
		return "Could not request rejection"
	var active: int = channel._waiting_seq
	channel.receive({"seq": active - 1, "reason": "old"}, g.supply)
	if channel._waiting_seq != active:
		return "Old reply cleared pending request"
	if not await _wait_reply(channel) or not await _compare(f, 3, 3, "Route changed or the edit is unavailable.") or _route_state(g, f) != before:
		return "Rejected request changed route"
	var moved := {}
	var moved_points: PackedVector2Array = no_change.points.duplicate()
	for offset: Vector2 in [Vector2(8, 0), Vector2(-8, 0), Vector2(0, 8), Vector2(0, -8)]:
		moved_points[0] = no_change.points[0] + offset
		moved = network.preview(f, moved_points)
		if not moved.is_empty():
			break
	if moved.is_empty() or not network.apply(f, moved) or not await _wait_reply(channel) or not await _compare(f, 4, 4):
		return "Waypoint move failed"
	if network.current(f).points != moved.points:
		return "Moved point absent"
	var remaining: PackedVector2Array = moved.points.slice(1)
	var removed: Dictionary = network.preview(f, remaining)
	if not network.apply(f, removed) or not await _wait_reply(channel) or not await _compare(f, 5, 5):
		return "Waypoint delete failed"
	if network.current(f).points != remaining:
		return "Incorrect remaining points after delete"
	return await _upstream_case(network, channel, f, remaining)

func _build_route_fob(at: Vector3) -> Fob:
	var known: Array = g.supply.fobs.duplicate()
	if not routes_api.in_battle("routes_fixture", {"at": at}):
		return null
	for frame in 600:
		for candidate: Fob in g.supply.fobs:
			if not known.has(candidate) and candidate.built:
				return candidate
		await wait_frames(1)
	return null

func _upstream(f: Fob) -> Fob:
	return g.supply.links[f.get_instance_id()].get("to")

func _commit_upstream(network, channel, f: Fob, to: Fob) -> bool:
	var preview: Dictionary = network.preview_upstream(f, to)
	return (not preview.is_empty() and network.apply(f, preview)
		and await _wait_reply(channel) and _upstream(f) == to and network.is_manual(f))

func _upstream_case(network, channel, f: Fob, points: PackedVector2Array) -> String:
	var parent := _upstream(f)
	if not is_instance_valid(parent):
		return "Expected an initial parent for the fixture FOB"
	var child := await _build_route_fob(f.global_position)
	if child == null:
		return "Could not build downstream fixture"
	if not await _commit_upstream(network, channel, child, f):
		return "Could not route the child to the friendly FOB"
	var child_way: PackedVector3Array = g.supply.haul_path(child)
	if child_way.is_empty() or not await _compare(child, 6, 6):
		return "Child native route did not match"
	var child_stamp: String = network.split_stamp(child)
	if points.is_empty() or network.current(f).points != points:
		return "Missing ordinary points before upstream reselection"
	var before := _route_state(g, f)
	var refusal := ""
	for option: Dictionary in network.upstream_options(f):
		if option.to == child:
			refusal = option.get("refusal", "")
	if refusal != "WOULD CREATE A SUPPLY LOOP" or not network.preview_upstream(f, child).is_empty():
		return "Real reverse transport loop was accepted by preview"
	if not channel.request(f, {"kind": "upstream", "to": child}) or not await _wait_reply(channel):
		return "Missing authoritative reverse-loop response"
	if not await _compare(f, 7, 7, refusal) or _route_state(g, f) != before:
		return "Reverse-loop rejection changed the installed route"
	var intent := {"seq": channel._latest + 1, "id": g.net_game.id_of(f),
		"stamp": network.split_graph_stamp(g.supply), "request": {"kind": "upstream", "to_id": 2147483647}}
	channel._latest = intent.seq
	channel._waiting_seq = intent.seq
	channel._deadline = Time.get_ticks_msec() + channel.TIMEOUT_MS
	if (not channel._api.in_battle(channel.ACTION, intent) or not await _wait_reply(channel)
			or not await _compare(f, 8, 8, "Route changed or the edit is unavailable.") or _route_state(g, f) != before):
		return "Unknown positive ID was not rejected"
	if not await _commit_upstream(network, channel, f, null):
		return "Could not switch a FOB with a downstream to the map entrance"
	if (not network.current(f).points.is_empty() or network.split_stamp(child) != child_stamp
			or g.supply.haul_path(child).is_empty() or g.supply.haul_path(child) == child_way
			or not await _compare(f, 9, 9) or not await _compare(child, 10, 9)):
		return "Entrance switch did not clear ordinary points or did not update the child's haul path"
	var entrance_path: PackedVector3Array = g.supply.haul_path(child)
	if (not await _commit_upstream(network, channel, f, parent) or not network.current(f).points.is_empty()
			or network.split_stamp(child) != child_stamp or g.supply.haul_path(child) == entrance_path
			or not await _compare(f, 11, 10) or not await _compare(child, 12, 10)):
		return "Friendly parent recovery failed after rejection"
	print("PROBE upstream chain child=", g.net_game.id_of(child), " source=", g.net_game.id_of(f),
		" parent=", g.net_game.id_of(parent), " cleared_points=", points.size(), " refusal=", refusal)
	var timeout_error := await _timeout_case(channel, f)
	if not timeout_error.is_empty():
		return timeout_error
	return await _shared_case(network, channel, f, parent, child)

func _timeout_case(channel, f: Fob) -> String:
	var net: SupplyNet = g.supply
	var network = net._bf_route_network
	var other := await _build_route_fob(Vector3(-420, 0, -220))
	if other == null or _upstream(f) == other:
		return "Missing disposable FOB for delayed replay"
	if not await _commit_upstream(network, channel, other, null):
		return "Could not give disposable FOB an independent route"
	var candidate := _candidate(network, f, 0.33, -8)
	if candidate.is_empty():
		return "Missing legal edit for delayed replay"
	var before := _route_state(g, f)
	var graph: String = network.split_graph_stamp(net)
	var held := []
	var original: Callable = net.get_meta("bp_receive_route_points")
	net.set_meta("bp_receive_route_points", func(reply: Dictionary): held.append(reply))

	var sent := []
	for i in 3:
		if not channel.request(f, {"kind": "points", "points": candidate.points}):
			return "Could not queue timeout control request"
		sent.append(channel._waiting_seq)
		if i < 2:
			channel._deadline = 1
			channel.update()
	for frame in 360:
		if held.size() == 3:
			break
		await wait_frames(1)
	net.set_meta("bp_receive_route_points", original)
	if (held.map(func(reply): return reply.seq) != sent or held[0].has("reason")
			or not held[1].has("reason") or not held[2].has("reason") or _route_state(g, f) != before):
		return "Expected ordered success, rejection, rejection with unchanged window"
	print("PROBE timeout replies arrived in order ", sent, "; first committed before stale retries")
	var other_id: int = g.net_game.id_of(other)
	var other_instance := other.get_instance_id()
	if not routes_api.in_battle("routes_drop", {"id": other_id}):
		return "Could not request native removal"
	for frame in 360:
		if not is_instance_id_valid(other_instance):
			break
		await wait_frames(1)
	if is_instance_id_valid(other_instance) or network.split_graph_stamp(net) == graph or network.split_stamp(f) != before.stamp:
		return "Unrelated LOST did not isolate the delayed world event"

	original.call(held[0])
	if channel._waiting_seq != sent[2] or network.current(f).points != candidate.points:
		return "First success did not apply independently of third wait"
	var applied := _route_state(g, f)
	var revision: int = network._revision
	original.call(held[0])
	original.call(held[1])
	if (channel._waiting_seq != sent[2] or network._revision != revision
			or _route_state(g, f) != applied or int(net.get_meta("bp_route_last_applied")) != sent[0]):
		return "Duplicate success or stale refusal disturbed installed state or third wait"
	original.call(held[2])
	if (channel._waiting_seq != 0 or channel._deadline != 0
			or not await _compare(f, 13, 14, "Route changed or the edit is unavailable.")):
		return "Third refusal did not release its wait or preserve parity"
	print("PROBE timeout success replayed after unrelated LOST; duplicate ignored; only current refusal released wait")
	return ""

func _shared_compare(fobs: Array[Fob], step: int, count: int) -> bool:
	for i in fobs.size():
		if not await _compare(fobs[i], step * 10 + i, count):
			return false
	return true

func _shared_case(network, channel, b: Fob, a: Fob, c: Fob) -> String:
	var net: SupplyNet = g.supply
	var d := await _build_route_fob(Vector3(-420, 0, -220))
	if d == null:
		return "Missing shared route fixtures"
	var fobs: Array[Fob] = [a, b, c, d]
	var shared = g.command._bf_placement._route_editor.shared
	for branch: Fob in [d, b, c]:
		if not await _commit_upstream(network, channel, branch, a):
			return "Shared fixture could not reset to common upstream"
	var anchor_error := await _anchor_only_case(network, channel, b, c, a)
	if not anchor_error.is_empty():
		return anchor_error
	var count := 21
	var host: Dictionary = network.current(c)
	var initial := join_preview_midway(network, b, c, host.roads, PackedVector2Array(), d, int(host.editable_count * 0.5))
	if initial.is_empty() or not network.apply(b, initial.candidate) or not await _wait_reply(channel):
		return "Initial shared route failed"
	count += 1
	var x: Vector2 = initial.at
	host = network.current(c)
	var segment := join_waypoint_segment(network, host, join_rejoin_slot(host, x, true))
	var third: Dictionary = network.preview_join(d, PackedVector2Array([x]), 0, c, x, segment)
	if (not join_rejoin_routes(network, net, b, c, a, x) or third.is_empty()
			or not network.apply(d, third) or not await _wait_reply(channel)):
		return "Third branch could not use X"
	count += 1
	var rejoined := join_rejoin_preview(network, b, c, x)
	if rejoined.is_empty() or not network.apply(b, rejoined.candidate) or not await _wait_reply(channel):
		return "Could not establish Y before X"
	count += 1
	var y: Vector2 = rejoined.at
	for source: Fob in [b, c]:
		if (not join_rejoin_routes(network, net, b, c, a, y) or not join_rejoin_routes(network, net, d, c, a, x)
				or not await _shared_compare(fobs, count, count)):
			return "Y or third branch did not replay"
		var moved := join_rejoin_move(shared, network, net, source, y, rejoined.side, fobs)
		if not moved.is_finite() or not await _wait_reply(channel):
			return "Could not move the shared anchor from " + source.name
		y = moved
		count += 1
	if not join_rejoin_routes(network, net, b, c, a, y) or not await _shared_compare(fobs, count, count):
		return "Shared anchor move did not replay"
	var view: Dictionary = shared.current(b)
	var deletion: Dictionary = shared.preview_delete(b, view, join_rejoin_slot(view, y, true))
	if deletion.is_empty() or not shared.apply(b, deletion) or not await _wait_reply(channel):
		return "Could not delete the shared Y anchor"
	count += 1
	if (is_instance_valid(network.current(b).join_owner) or _upstream(b) != a
			or not join_rejoin_routes(network, net, d, c, a, x) or not await _shared_compare(fobs, count, count)):
		return "Deleting Y disturbed the remaining X branch"
	var detached: Dictionary = network.preview_upstream(c, d)
	if (detached.is_empty() or detached._source.detach != d.get_instance_id()
			or not network.apply(c, detached) or not await _wait_reply(channel)):
		return "Could not detach the shared-only dependency when reselecting"
	count += 1
	if (_upstream(c) != d or _upstream(d) != a or is_instance_valid(network.current(d).join_owner)
			or join_rejoin_slot(network.current(c), x, true) >= 0
			or not network.preview_upstream(d, c).is_empty() or not await _shared_compare(fobs, count, count)):
		return "Detach did not release the last user or preserve transport loop rejection"
	var ordinary := _candidate(network, c, 0.5, 7.0)
	if ordinary.is_empty() or not network.apply(c, ordinary) or not await _wait_reply(channel):
		return "Old host could not edit after detach"
	count += 1
	if network.current(c).points != ordinary.points or not await _shared_compare(fobs, count, count):
		return "Ordinary edit after detach did not replay"
	print("PROBE split shared Y, both editors, third branch, deletion, detach and loop refusal passed")
	return await _stale_host_case(network, channel, c, b, d, a, count)

func _anchor_only_case(network, channel, b: Fob, host: Fob, upstream: Fob) -> String:
	var route: Dictionary = network.current(host)
	var count: int = route.editable_count
	var joined := {}
	var at := Vector2.INF
	for i in range(int(count / 2), count - 1):
		at = route.roads[i].b
		joined = network.preview_join(b, PackedVector2Array([at]), 0, host, at, i)
		if not joined.is_empty():
			break
	if joined.is_empty():
		return "No existing host vertex for anchor-only replay"
	var net: SupplyNet = g.supply
	var observed := []
	var original: Callable = net.get_meta("bp_receive_route_points")
	net.set_meta("bp_receive_route_points", func(reply: Dictionary):
		if reply.has("state") and reply.state.rows.size() > 1:
			var malformed: Dictionary = reply.state.duplicate(true)
			malformed.rows.back()["base"] = "invalid late row"
			var before: String = network.split_graph_stamp(net)
			# Deliver only a damaged result. A new request must restore the committed
			# transaction without applying a second edit to the battle graph.
			var bad := reply.duplicate()
			bad.state = malformed
			channel._deadline = 1
			channel.update()
			original.call(bad)
			observed.append(channel._failed_seq == reply.seq and before == network.split_graph_stamp(net))
			return
		original.call(reply))
	var submitted: bool = network.apply(b, joined)
	var replied := await _wait_reply(channel) if submitted else false
	net.set_meta("bp_receive_route_points", original)
	if not replied or observed != [true]:
		return "Invalid final row was not rejected atomically"
	if not channel.request(b, {"kind": "upstream", "to": upstream}) or not await _wait_reply(channel) or channel._failed_seq != 0:
		return "Failed route installation did not recover on the next request"
	var after: Dictionary = network.current(host)
	if (not join_rejoin_routes(network, net, b, host, upstream, at)
			or not network._solver.same_roads(route.roads, after.roads)
			or not await _compare(host, 160, 19) or not await _compare(b, 161, 19)):
		return "Anchor-only host change failed to replay"
	var moved := join_migrate_preview(network, b, host, at)
	if (moved.is_empty() or not network.apply(b, moved.candidate) or not await _wait_reply(channel)
			or not join_migrated(network, net, b, host, upstream, at, moved)
			or not await _compare(host, 164, 20) or not await _compare(b, 165, 20)):
		return "Split trunk migration failed"
	if (not await _commit_upstream(network, channel, b, upstream)
			or not network.current(host).shared_indices.is_empty()
			or not await _compare(host, 162, 21) or not await _compare(b, 163, 21)):
		return "Anchor-only host did not release its final user"
	print("PROBE split anchor-only host, invalid final row atomic rejection and final user release passed")
	return ""

func _replace_host_roads(world: Node, id: int) -> void:
	var host := world.net_game.obj(id) as Fob
	var link: Dictionary = world.supply.links[host.get_instance_id()]
	var replacement := link.duplicate()
	replacement.roads = link.roads.duplicate()
	world.supply.links[host.get_instance_id()] = replacement

func _replace_battle_host(request: Dictionary) -> void:
	_replace_host_roads(routes_api.get_game(), request.id)

func _stale_host_case(network, channel, host: Fob, branch: Fob, independent: Fob, upstream: Fob, count: int) -> String:
	var net: SupplyNet = g.supply
	if not await _commit_upstream(network, channel, host, upstream):
		return "Could not reset the host upstream"
	count += 1
	var site := join_preview_midway(network, branch, host, network.current(host).roads)
	if site.is_empty() or not network.apply(branch, site.candidate) or not await _wait_reply(channel):
		return "Could not join the branch for the host replacement"
	count += 1
	var host_id := host.get_instance_id()
	var branch_id := branch.get_instance_id()
	var live: Dictionary = network._constraints.state(net).get(branch_id, {})
	if live.get("owner", 0) != host_id or live.get("join", 0) <= 0:
		return "Active sharing was cleared before the host changed"
	var id: int = g.net_game.id_of(host)
	if not routes_api.in_battle("routes_replace_host", {"id": id}):
		return "Could not queue simulated battle-side host replacement"
	_replace_host_roads(g, id)
	var raw: Dictionary = network._constraints.state(net, false).get(branch_id, {})
	var normalized: Dictionary = network._constraints.state(net).get(branch_id, {})
	if (raw.get("owner", 0) != host_id or raw.get("join", 0) != live.join
			or normalized.get("join", -1) != 0 or is_instance_valid(network.current(branch).join_owner)):
		return "Unexpected raw or visible state after simulated replacement"
	var stale: bool = normalized.get("owner", 0) == host_id
	var candidate := _candidate(network, independent, 0.5, 7.0)
	if candidate.is_empty() or not network.apply(independent, candidate) or not await _wait_reply(channel):
		return "Independent edit did not receive a response after host replacement"
	count += 1
	var applied: bool = network.current(independent).points == candidate.points
	var equal := await _compare(independent, 301, count)
	print("PROBE simulated host replacement raw owner retained, normalized stale owner=", stale,
		" independent installed=", applied, " dual parity=", equal)
	if stale or not applied or not equal or not await _compare(branch, 302, count):
		return "Stale shared owner blocked an unrelated authoritative install"

	site = join_preview_midway(network, branch, host, network.current(host).roads)
	if site.is_empty() or not network.apply(branch, site.candidate) or not await _wait_reply(channel):
		return "Could not rejoin B to A for the dependency control"
	count += 1
	var route: Dictionary = network.current(branch)
	var incoming := join_preview_midway(network, independent, branch, route.roads.slice(0, route.editable_count))
	if incoming.is_empty() or not network.apply(independent, incoming.candidate) or not await _wait_reply(channel):
		return "Could not establish D sharing with B"
	count += 1
	if not join_rejoin_routes(network, net, independent, branch, upstream, incoming.at):
		return "D did not share B's incoming segment"
	if not routes_api.in_battle("routes_replace_host", {"id": id}):
		return "Could not queue the second host replacement"
	_replace_host_roads(g, id)
	if not await _commit_upstream(network, channel, host, independent):
		return "Stale B owner blocked the valid A-to-D upstream selection"
	count += 1
	if (not join_rejoin_routes(network, net, independent, branch, upstream, incoming.at)
			or not await _compare(host, 303, count) or not await _compare(independent, 304, count)):
		return "Live D-to-B sharing was lost or did not replay"
	print("PROBE simulated A replacement preserved D sharing B and permitted A via D")
	return ""
