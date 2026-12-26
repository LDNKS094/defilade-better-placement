# DESERT RIVER, seed 173547560. The new crossing shortens the trip by about 29%.
const BRIDGES_FOB_AT := Vector3(367.5588, 0, 687.0366)
const BRIDGES_WANT := Vector3(266.0298, 0, 696.6733)
const BRIDGES_REROUTE_GAIN := 0.75


func bridges_signature_seen(signatures: Array[String], start: int, signature: String) -> bool:
	for i in range(start, signatures.size()):
		if signatures[i] == signature:
			return true
	return false


func bridges_run(net: SupplyNet, network, team: int, site: Dictionary,
		signatures: Array[String]) -> String:
	var f: Fob = net.build_fob(BRIDGES_FOB_AT, team, true)
	if not is_instance_valid(f):
		return "Native build_fob rejected the selected river fixture"
	f._raise()
	await wait_frames(5)
	var id := f.get_instance_id()
	var direct: Dictionary = network.preview_upstream(f, null)
	if direct.is_empty() or not network.apply(f, direct):
		return "Could not set the river fixture to the supply entry"
	var old: Dictionary = net.links[id]
	var old_roads: Array = old.get("roads", [])
	var old_crossings: Array = old.get("cross", []).duplicate()
	if not f.built or not net.is_live(f) or old_roads.is_empty() or old_crossings.is_empty():
		return "Fixture needs a live existing route over an old bridge"
	var old_length := SupplyNet._length_of(old_roads)
	var stale: Dictionary = network.preview_upstream(f, null)
	var before_open := signatures.size()
	var initial_signature: String = net.river.signature()
	var bridge: TankBridge = net.lay_tank_bridge(site.at, site.axis, team, Game.faction_of(team))
	if not is_instance_valid(bridge) or not RiverRoads.lorry_ok(bridge):
		return "Native lay_tank_bridge did not produce an open crossing"
	await wait_frames(3)
	var open_signature: String = net.river.signature()
	if open_signature == initial_signature or not bridges_signature_seen(signatures, before_open, open_signature):
		return "Native bridge opening did not publish a new crossing signature"
	var shorter: Dictionary = net.links.get(id, {})
	var short_roads: Array = shorter.get("roads", [])
	var short_length := SupplyNet._length_of(short_roads)
	print("PROBE bridge opening old_m=", old_length, " new_m=", short_length,
			" old_crossings=", old_crossings.size(), " uses_new=", shorter.get("cross", []).has(bridge),
			" stale_candidate=", not stale.is_empty())
	if (short_roads.is_empty() or is_same(short_roads, old_roads) or not net.is_live(f)
			or not shorter.get("cross", []).has(bridge)
			or short_length > old_length * BRIDGES_REROUTE_GAIN + 0.05):
		return "New bridge did not replace the old route with a qualifying native shortcut"
	if network.is_manual(f) or stale.is_empty() or network.apply(f, stale):
		return "A route candidate from before the native bridge reroute was accepted"

	var shortcut: PackedVector3Array = network._solver.full_path(net, f, shorter, short_roads)
	if shortcut.is_empty() or net._route_cut(shortcut):
		return "Intact bridge route was rejected"
	var before_close := signatures.size()
	var centre := bridge.origin + Vector3.UP * bridge.deck_y
	# The native damage cap is half a section per hit. Offset the two hits
	# so the native same-position debounce does not swallow the second one.
	for offset in [-0.8, 0.8, -1.6, 1.6]:
		if not RiverRoads.lorry_ok(bridge):
			break
		bridge.take_blast(centre + bridge.ax * offset, 8.0, 30.0)
	if RiverRoads.lorry_ok(bridge):
		return "Native TankBridge.take_blast did not close the laid crossing"
	if not network._solver.full_path(net, f, shorter, short_roads).is_empty() or not net._route_cut(shortcut):
		return "Destroyed bridge still passed the route checks"
	var closed_signature: String = net.river.signature()
	if closed_signature == open_signature:
		return "Destroyed TankBridge did not change the native crossing signature"
	# Direct bridge damage changes the deck. Run the original supply event
	# if the surrounding damage dispatcher has not already delivered it.
	var forwarded := not bridges_signature_seen(signatures, before_close, closed_signature)
	if forwarded:
		net.on_crossings_changed()
	await wait_frames(3)
	if not bridges_signature_seen(signatures, before_close, closed_signature):
		return "Native supply did not publish the bridge closure"

	var detour: Dictionary = net.links.get(id, {})
	var detour_roads: Array = detour.get("roads", [])
	var reused_old := old_crossings.any(func(crossing) -> bool:
		return is_instance_valid(crossing) and detour.get("cross", []).has(crossing))
	print("PROBE bridge closure detour_m=", SupplyNet._length_of(detour_roads), " reused_old=", reused_old,
			" live=", net.is_live(f), " events=", signatures.size(),
			" explicitly_forwarded=", forwarded)
	if (detour_roads.is_empty() or is_same(detour_roads, short_roads) or net._wet_cut(detour)
			or not net.is_live(f) or detour.get("cross", []).has(bridge)
			or detour.get("cross", []).is_empty()):
		return "Bridge closure did not reroute the FOB back over a surviving crossing"
	var visible: Dictionary = network.current(f)
	if visible.is_empty() or visible.get("path") != net.haul_path(f):
		return "Route editor did not read the native detour"
	return ""


func probe() -> String:
	var net: SupplyNet = g.supply
	if net == null or net.river == null or g.arena.water == null or g.arena.water.rivers.is_empty():
		return "Bridge probe requires the RIVERS or DESERT RIVER skirmish preset"
	var bp = g.command.get("_bf_placement")
	if bp == null or bp._route_network == null:
		return "Missing Better Placement route network"
	var team: int = g.command.team
	if team < 0 or team >= net.gates.size():
		return "River fixture has no player supply entry"
	var gate: Vector3 = net.gates[team]
	if not gate.is_finite():
		return "River fixture has no finite supply entry"
	var site: Dictionary = BridgeLayer.site_near(g, BRIDGES_WANT, gate, 24.0)
	if not site.get("ok", false):
		return "Bridge fixture: " + str(site.get("why"))
	var signatures: Array[String] = []
	var record := func() -> void:
		signatures.append(net.river.signature())
	net.crossings_changed.connect(record)
	var result := await bridges_run(net, bp._route_network, team, site, signatures)
	net.crossings_changed.disconnect(record)
	return result
