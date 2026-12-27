# DESERT RIVER, seed 173547560. The new crossing shortens the trip by about 29%.
const BRIDGES_FOB_AT := Vector3(367.5588, 0, 687.0366)
const BRIDGES_WANT := Vector3(266.0298, 0, 696.6733)
const BRIDGES_REROUTE_GAIN := 0.75
# Native planner on this seed uses five successive stock crossings before isolation.
const BRIDGES_STOCK_CROSSINGS := 5


func bridges_published(net: SupplyNet, signatures: Array[String], start: int,
		before: String) -> bool:
	for frame in 30:
		var current: String = net.river.signature()
		if current != before and signatures.find(current, start) >= start:
			await wait_frames(3)
			return true
		await wait_frames(1)
	return false


func bridges_open(crossing) -> bool:
	return is_instance_valid(crossing) and RiverRoads.lorry_ok(crossing)


func bridges_cut(net: SupplyNet, team: int, crossing, roads: Array,
		signatures: Array[String]) -> String:
	var centre := Vector3.INF
	var axis := Vector3.ZERO
	if crossing is TankBridge:
		centre = crossing.origin + Vector3.UP * crossing.deck_y
		axis = crossing.ax
	else:
		# Resolve stock decks through the same road-to-crossing lookup as supply.
		var longest := 0.0
		for road: TownPlan.Road in roads:
			var length := road.a.distance_to(road.b)
			if length <= longest or not net._crossings_of([road]).has(crossing):
				continue
			var deck := PackedVector3Array()
			net._append_road_points(deck, [road])
			if deck.size() < 2:
				continue
			centre = deck[0].lerp(deck[-1], 0.5)
			axis = (deck[-1] - deck[0]).normalized()
			longest = length
	var script: Script = crossing.get_script()
	var kind: String = script.resource_path if script != null else crossing.get_class()
	if not centre.is_finite():
		return "Native route did not provide an impact point for " + kind

	var before := signatures.size()
	var open_signature: String = net.river.signature()
	# Repeat offset hits because a single hit can only remove part of a deck section.
	for offset: float in [-0.8, 0.8, -1.6, 1.6]:
		var at := centre + axis * offset
		g.on_explosion(at, team, Vector3.UP, 1.0, ExplosionFX.Kind.HEAVY_ARTILLERY, 8.0)
		g.apply_blast(at, team, null, 2.0, 8.0, 260.0, 120.0, null, Soldier.FLING_ARTILLERY)
		await wait_frames(1)
		if not bridges_open(crossing):
			break
	var closed := not bridges_open(crossing)
	var published := await bridges_published(net, signatures, before, open_signature)
	print("PROBE bridge blast kind=", kind, " at=", centre, " closed=", closed,
			" signature_changed=", net.river.signature() != open_signature,
			" events=", signatures.size() - before, " published=", published)
	if not closed:
		return "Native explosion did not make the target crossing impassable"
	return "" if published else "Native explosion closed the crossing without publishing its supply signature"


func bridges_live_over(net: SupplyNet, f: Fob, link: Dictionary, crossing) -> bool:
	var path: PackedVector3Array = net.haul_path(f)
	return (net.is_live(f) and not link.get("roads", []).is_empty() and not net._wet_cut(link)
			and link.get("cross", []).has(crossing) and not path.is_empty() and not net._route_cut(path))


func bridges_edit_candidate(network, f: Fob, roads: Array) -> Dictionary:
	# Pick an existing dry road vertex so both cut and recovered checks use the same edit.
	for i in range(1, mini(roads.size() - 1, 9)):
		var road: TownPlan.Road = roads[i]
		if road.link == RiverRoads.DECK_LINK:
			break
		var edit: Dictionary = network.preview(f, PackedVector2Array([road.b]))
		if not edit.is_empty():
			return edit
	return {}


func bridges_run(net: SupplyNet, network, team: int, site: Dictionary,
		signatures: Array[String]) -> String:
	var f: Fob = net.build_fob(BRIDGES_FOB_AT, team, true)
	if not is_instance_valid(f):
		return "Native build_fob rejected the selected river fixture"
	f._raise()
	await wait_frames(5)
	var id := f.get_instance_id()
	var stale: Dictionary = {}
	if network != null:
		var direct: Dictionary = network.preview_upstream(f, null)
		if direct.is_empty() or not network.apply(f, direct) or not network.is_manual(f):
			return "Could not set the river fixture to the supply entry"
		stale = network.preview_upstream(f, null)
	elif net.links.get(id, {}).get("to") != null:
		net.links[id].to = null
		net._reroute(f)
	var old: Dictionary = net.links.get(id, {})
	var old_roads: Array = old.get("roads", [])
	var old_crossings: Array = old.get("cross", []).duplicate()
	if (not f.built or not net.is_live(f) or old.get("to") != null
			or old_roads.is_empty() or old_crossings.is_empty()):
		return "Fixture needs a native live gate route over a stock crossing"
	var old_length := SupplyNet._length_of(old_roads)

	var before_open := signatures.size()
	var initial_signature: String = net.river.signature()
	var bridge: TankBridge = net.lay_tank_bridge(site.at, site.axis, team, Game.faction_of(team))
	if not bridges_open(bridge):
		return "Native lay_tank_bridge did not produce an open crossing"
	if not await bridges_published(net, signatures, before_open, initial_signature):
		return "Native bridge opening did not publish a new crossing signature"
	var shorter: Dictionary = net.links.get(id, {})
	var short_roads: Array = shorter.get("roads", [])
	var short_length := SupplyNet._length_of(short_roads)
	print("PROBE bridge opening old_m=", old_length, " new_m=", short_length,
			" old_crossings=", old_crossings.size(), " uses_new=", shorter.get("cross", []).has(bridge))
	if (is_same(short_roads, old_roads) or not bridges_live_over(net, f, shorter, bridge)
			or short_length > old_length * BRIDGES_REROUTE_GAIN + 0.05):
		return "New bridge did not replace the old route with a qualifying native shortcut"
	if network != null and (network.is_manual(f) or stale.is_empty() or network.apply(f, stale)):
		return "A route candidate from before the native bridge reroute was accepted"

	var shortcut: PackedVector3Array = net.haul_path(f)
	if network != null and network._solver.full_path(net, f, shorter, short_roads).is_empty():
		return "Route editor rejected the intact bridge route"
	var problem := await bridges_cut(net, team, bridge, short_roads, signatures)
	if not problem.is_empty():
		return "Shortcut: " + problem
	if not net._route_cut(shortcut) or (network != null
			and not network._solver.full_path(net, f, shorter, short_roads).is_empty()):
		return "Destroyed bridge still passed the route checks"

	if not is_instance_valid(f) or not f.built or f.hp <= 0:
		return "Fixture FOB was lost during shortcut damage"
	var detour: Dictionary = net.links.get(id, {})
	var detour_roads: Array = detour.get("roads", [])
	var reused_old := old_crossings.any(func(crossing) -> bool:
		return bridges_open(crossing) and detour.get("cross", []).has(crossing))
	print("PROBE bridge detour m=", SupplyNet._length_of(detour_roads),
			" reused_old=", reused_old, " live=", net.is_live(f))
	if (is_same(detour_roads, short_roads) or not reused_old
			or not net.is_live(f) or net._wet_cut(detour) or detour.get("cross", []).has(bridge)):
		return "Bridge closure did not reroute the FOB over a surviving stock crossing"
	if network != null:
		var visible: Dictionary = network.current(f)
		if visible.is_empty() or visible.get("path") != net.haul_path(f):
			return "Route editor did not read the native detour"

	# Close each surviving route the native planner finds for this FOB.
	var closed_stock := 0
	var pending_edit: Dictionary = {}
	while net.is_live(f) and closed_stock < BRIDGES_STOCK_CROSSINGS:
		var link: Dictionary = net.links.get(id, {})
		var roads: Array = link.get("roads", [])
		var crossings: Array = link.get("cross", [])
		if roads.is_empty() or crossings.is_empty() or net._wet_cut(link):
			return "Live fallback route does not expose a usable stock crossing"
		if network != null:
			pending_edit = bridges_edit_candidate(network, f, roads)
			if pending_edit.is_empty():
				return "Could not preview a waypoint on the intact fallback route"
		problem = await bridges_cut(net, team, crossings[0], roads, signatures)
		if not problem.is_empty():
			return "Stock crossing %d: %s" % [closed_stock + 1, problem]
		if not is_instance_valid(f) or not f.built or f.hp <= 0:
			return "Fixture FOB was lost during bridge damage"
		closed_stock += 1
	var cut_link: Dictionary = net.links.get(id, {})
	var cut_path: PackedVector3Array = net.haul_path(f)
	print("PROBE bridge isolated live=", net.is_live(f), " wet=", cut_link.get("wet", false),
			" path_points=", cut_path.size(), " closed_stock=", closed_stock)
	if closed_stock != BRIDGES_STOCK_CROSSINGS:
		return "FOB lost supply earlier than the native route baseline"
	if net.is_live(f) or (not cut_path.is_empty() and not net._route_cut(cut_path)):
		return "FOB retained a usable route after the last reachable crossing closed"
	if network != null:
		var pending_points: PackedVector2Array = pending_edit.points
		var revision: int = network._revision
		var installed = net.links.get(id)
		var installed_roads: Array = network._solver.copy_roads(cut_link.get("roads", []))
		if network.apply(f, pending_edit) or not network.preview(f, pending_points).is_empty():
			return "Route editor accepted an edit while the FOB was isolated"
		if (network._revision != revision or not is_same(net.links.get(id), installed)
				or not network._solver.same_roads(installed_roads, cut_link.get("roads", []))
			or net.haul_path(f) != cut_path or net.is_live(f)):
			return "Rejected isolated edit changed native supply or editor state"

	var before_rebuild := signatures.size()
	var cut_signature: String = net.river.signature()
	var replacement := BridgeLayer.site_near(g, BRIDGES_WANT, net.gates[team], 60.0)
	if not replacement.get("ok", false):
		return "No legal replacement crossing: " + str(replacement.get("why"))
	print("PROBE bridge replacement distance=", site.at.distance_to(replacement.at))
	var rebuilt: TankBridge = net.lay_tank_bridge(replacement.at, replacement.axis, team, Game.faction_of(team))
	if not bridges_open(rebuilt):
		return "Native lay_tank_bridge did not rebuild an open crossing at the replacement site"
	if not await bridges_published(net, signatures, before_rebuild, cut_signature):
		return "Rebuilt crossing did not publish its native signature"
	var recovered: Dictionary = net.links.get(id, {})
	var recovered_roads: Array = recovered.get("roads", [])
	print("PROBE bridge rebuilt m=", SupplyNet._length_of(recovered_roads),
			" live=", net.is_live(f), " uses_rebuilt=", recovered.get("cross", []).has(rebuilt))
	if not bridges_live_over(net, f, recovered, rebuilt):
		return "Rebuilt crossing did not restore native supply to the same FOB"
	if network != null:
		var edit := bridges_edit_candidate(network, f, recovered_roads)
		if edit.is_empty() or not network.apply(f, edit):
			return "Route editor could not commit a waypoint after native recovery"
		var visible: Dictionary = network.current(f)
		if (visible.get("points") != edit.points or visible.get("path") != net.haul_path(f)
				or not bridges_live_over(net, f, net.links.get(id, {}), rebuilt)):
			return "Waypoint commit did not preserve the restored crossing and supply"
	return ""


func probe():
	var net: SupplyNet = g.supply
	if net == null or net.river == null or g.arena.water == null or g.arena.water.rivers.is_empty():
		return "Bridge probe requires the DESERT RIVER preset and seed 173547560"
	var bp = g.command.get("_bf_placement")
	var network = bp._route_network if bp != null else null
	var vanilla := OS.get_environment("BP_BRIDGES_VANILLA") == "1"
	if vanilla != (network == null):
		return "Bridge probe mode does not match the loaded Better Placement route network"
	var team: int = g.command.team
	if team < 0 or team >= net.gates.size():
		return "River fixture has no player supply entry"
	var gate: Vector3 = net.gates[team]
	if not gate.is_finite():
		return "River fixture has no finite supply entry"
	var site: Dictionary = BridgeLayer.site_near(g, BRIDGES_WANT, gate, 24.0)
	if not site.get("ok", false):
		return "Bridge fixture: " + str(site.get("why"))
	print("PROBE bridge mode=", "vanilla" if vanilla else "Better Placement", " gate=", gate)
	var signatures: Array[String] = []
	var record := func() -> void:
		signatures.append(net.river.signature())
	net.crossings_changed.connect(record)
	var result := await bridges_run(net, network, team, site, signatures)
	net.crossings_changed.disconnect(record)
	return result
