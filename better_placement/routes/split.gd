extends RefCounted

const ACTION := "route_points"
const TAG := "bp_route_points_v1"
const TIMEOUT_MS := 6000

var _api
var _owner: Node
var _pending := {}
var _late := {}
var _deadline := 0
var _latest := 0

func _init(api, owner: Node) -> void:
	_api = api
	_owner = owner

func clear() -> void:
	_pending.clear()
	_late.clear()
	_deadline = 0

func update() -> void:
	if _deadline > 0 and Time.get_ticks_msec() >= _deadline:
		_deadline = 0
		_api.show_toast("Supply route confirmation timed out.", "warn")

func request(f: Fob, source: Dictionary) -> bool:
	update()
	var net := f.net as SupplyNet
	var world: Node = _api.get_game()
	if (_owner._placement_role() != _owner.Role.WINDOW or _deadline != 0
			or net != _owner._route_supply or not Net.puppet()):
		return false
	var id: int = world.net_game.id_of(f)
	var request := _encode_request(world, source)
	if id <= 0 or request.is_empty():
		return false
	_latest = maxi(_latest + 1, Time.get_ticks_usec())
	var stamp: String = _owner._route_network.split_graph_stamp(net)
	if stamp.is_empty():
		return false
	var intent := {"seq": _latest, "id": id, "request": request, "stamp": stamp}
	if not _api.in_battle(ACTION, intent):
		_api.show_toast("Could not send supply route edit.", "warn")
		return false
	if not _pending.is_empty():
		_late = _pending
	_pending = intent
	_deadline = Time.get_ticks_msec() + TIMEOUT_MS
	return true

func battle_request(intent: Dictionary) -> void:
	if _owner._placement_role() != _owner.Role.BATTLE:
		return
	var world: Node = _api.get_game()
	var net := world.get("supply") as SupplyNet
	var layer := world.get("command") as CommandLayer
	if not is_instance_valid(net) or not NetWorks.outer(world):
		return
	var seq = intent.get("seq")
	if not seq is int or seq <= int(net.get_meta("bp_route_last_request", 0)):
		return
	net.set_meta("bp_route_last_request", seq)
	var id = intent.get("id")
	var f := world.net_game.obj(id) as Fob if id is int and id > 0 else null
	var network = _owner._route_network
	var request := _decode_request(world, net, intent.get("request", {}))
	var result := {}
	var reason := "Route changed or the edit is unavailable."
	if (network != null and net == _owner._route_supply and is_instance_valid(layer)
			and not world.match_over and is_instance_valid(f) and f.net == net
			and f.team == layer.team and layer._ally_owns(f) and not request.is_empty()
			and not str(intent.get("stamp", "")).is_empty() and intent.stamp == network.split_graph_stamp(net)):
		result = network.split_commit(net, f, request)
		if result.is_empty() and request.kind == "upstream":
			reason = network.split_upstream_refusal(net, f, request.to, reason)
	var reply := {"seq": seq, "reason": reason}
	if not result.is_empty():
		reply = {"seq": seq, "id": id, "state": result}
	NetWorks.root(world, func(): return null, [NetWorks.Ev.CROSSINGS, TAG, reply])

func receive(reply: Dictionary, net: SupplyNet) -> void:
	if (_owner._placement_role() != _owner.Role.WINDOW or not Net.puppet()
			or net != _owner._route_supply or not reply.get("seq") is int or reply.seq <= 0):
		return
	var seq: int = reply.seq
	var intent: Dictionary
	if seq == _pending.get("seq", 0):
		intent = _pending
		_pending = {}
		_deadline = 0
	elif seq == _late.get("seq", 0):
		# A late commit may still bring the window up to date. It cannot
		# release the current request, and it must match the installed base.
		intent = _late
		_late = {}
	else:
		return
	if reply.has("reason"):
		_api.show_toast(reply.reason, "warn")
		return
	var f := net.game.net_game.obj(intent.id) as Fob
	var network = _owner._route_network
	if (reply.get("id") != intent.id or not is_instance_valid(f) or f.net != net
			or network == null or not network.split_editable(net, f)
			or network.split_graph_stamp(net) != intent.stamp):
		_api.show_toast("Supply route changed before confirmation.", "warn")
		return
	if not network.split_install(net, f, reply.get("state")):
		_api.show_toast("Supply route result could not be installed.", "warn")

func _encode_request(world: Node, source: Dictionary) -> Dictionary:
	match source.get("kind", "points"):
		"points":
			if _valid_points(source.get("points")):
				return {"kind": "points", "points": source.points}
		"move", "delete":
			var wire := source.duplicate()
			return wire if not _decode_request(world, world.supply, wire).is_empty() else {}
		"join":
			var host := instance_from_id(source.owner) as Fob
			if is_instance_valid(host):
				var owner_id: int = world.net_game.id_of(host)
				if owner_id > 0:
					return {"kind": "join", "owner_id": owner_id, "at": source.at,
						"points": source.points, "segment": source.segment, "from_segment": source.from_segment}
		"upstream":
			if not source.has("to"):
				return {}
			if typeof(source.to) == TYPE_NIL:
				return {"kind": "upstream", "to_id": 0}
			if is_instance_valid(source.to):
				var id: int = world.net_game.id_of(source.to)
				if id > 0:
					return {"kind": "upstream", "to_id": id}
	return {}

func _decode_request(world: Node, net: SupplyNet, wire: Variant) -> Dictionary:
	if not wire is Dictionary:
		return {}
	match wire.get("kind"):
		"points":
			if _valid_points(wire.get("points")):
				return wire
		"move", "delete":
			if (wire.get("index") is int and wire.index >= 0
					and (wire.kind == "delete" or (wire.get("at") is Vector2 and wire.at.is_finite()))):
				return wire
		"join":
			var host := _registered_fob(world, net, wire.get("owner_id"))
			if (host != null and _valid_points(wire.get("points")) and not wire.points.is_empty()
					and wire.get("at") is Vector2 and wire.at.is_finite()
					and wire.get("segment") is int and wire.segment >= 0
					and wire.get("from_segment") is int and wire.from_segment >= -1):
				return {"kind": "join", "owner": host.get_instance_id(), "at": wire.at,
					"points": wire.points, "segment": wire.segment, "from_segment": wire.from_segment}
		"upstream":
			var id = wire.get("to_id")
			if not id is int or id < 0:
				return {}
			if id == 0:
				return {"kind": "upstream", "to": null}
			var to := _registered_fob(world, net, id)
			if to != null:
				return {"kind": "upstream", "to": to}
	return {}

func _registered_fob(world: Node, net: SupplyNet, id: Variant) -> Fob:
	if not id is int or id <= 0:
		return null
	var f := world.net_game.obj(id) as Fob
	if is_instance_valid(f) and not f.is_queued_for_deletion() and net.fobs.has(f) and world.net_game.id_of(f) == id:
		return f
	return null


func _valid_points(points: Variant) -> bool:
	if not points is PackedVector2Array or points.size() > 64:
		return false
	for point: Vector2 in points:
		if not point.is_finite():
			return false
	return true
