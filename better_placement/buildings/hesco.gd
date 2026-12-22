extends HescoFob

var _turn: Basis
var _groups := {}
var _local_boxes := {}
var _planning := false

func _init(base: Node3D, main: bool) -> void:
	super(base, main)
	if not base.has_meta("bp_walls"):
		base.set_meta("bp_walls", [_groups, _local_boxes])
	_turn = base.global_basis.orthonormalized()

func _build_root() -> void:
	super._build_root()
	_root.global_basis = _turn

func _world(p: Vector3) -> Vector3:
	return centre + _turn * (p - centre)

func _original(p: Vector3) -> Vector3:
	return centre + _turn.inverse() * (p - centre)

func contains(p: Vector3, pad := 0.0) -> bool:
	return super.contains(_original(p), pad)

func issue_point(from: Vector3) -> Vector3:
	return _world(super.issue_point(_original(from)))

func crew_points() -> Array:
	var points := []
	var map = game.get("map")
	var r := plan.half + 1.0
	for i in 24:
		var k := (i * 7) % 24
		var side := floori(k / 6.0)
		var u := ((k % 6 + 0.5) / 3.0 - 1.0) * r
		var offset: Vector3 = [Vector3(u, 0, r), Vector3(r, 0, -u), Vector3(-u, 0, -r), Vector3(-r, 0, u)][side]
		var p := Vector3(centre.x, 0, centre.z) + _turn * offset
		if map == null or (map.covers(p) and not map.is_solid_world(p)):
			points.append(p)
	return points

func _register() -> void:
	for path: Array in plan.paths:
		path[0] = _turn * path[0]
		path[1] = _turn * path[1]
	super._register()

func _add_strip(arena, at: Vector3, size: Vector3, opts: Dictionary) -> int:
	return super._add(arena, at - centre, size, opts)

func _add(_arena, local_mid: Vector3, size: Vector3, opts: Dictionary) -> int:
	var at := centre + _turn * local_mid
	at.y = centre.y if lift else 0.0
	var ids: Array[int] = fob.call("_bf_add_solid", at, _turn, size, 0.45, opts, _add_strip)
	if ids.is_empty():
		return -1
	var first := ids[0]
	var p := centre + local_mid
	_local_boxes[first] = Rect2(p.x - size.x * 0.5, p.z - size.z * 0.5, size.x, size.z)
	_groups[first] = ids
	_ways_made = false
	return first

func _register_run(run: Dictionary) -> void:
	super._register_run(run)
	var id: int = run.box
	if id >= 0 and game.arena.boxes[id].get("hesco_tall", false):
		for part: int in _groups[id]:
			game.arena.boxes[part]["hesco_tall"] = true

func _drop_box(id: int, out: Array) -> void:
	if id < 0:
		return
	for part: int in _groups[id]:
		super._drop_box(part, out)
	_groups.erase(id)
	_local_boxes.erase(id)
	_ways_made = false

func _rerun(gone: Array[int], out: Array) -> void:
	var start := out.size()
	super._rerun(gone, out)
	for i in range(start, out.size()):
		var id: int = out[i].box
		if _groups.has(id):
			for part: int in _groups[id]:
				if part != id:
					out.append({"box": part, "rect": _rects[part]})

func blast(at: Vector3, radius: float, power: float, ramming: bool, out: Array) -> void:
	super.blast(_original(at), radius, power, ramming, out)

func _burst_fx(i: int, from: Vector3) -> void:
	var spot: HescoPlan.Spot = plan.spots[i]
	var local := spot.at
	spot.at = _turn * local
	super._burst_fx(i, _turn * from)
	spot.at = local

func _landed(tip: Vector3) -> void:
	super._landed(_world(tip))

func rects() -> Array[Rect2]:
	if not _planning:
		return super.rects()
	var local: Array[Rect2] = []
	local.assign(_local_boxes.values())
	return local

func _make_ways() -> void:
	_planning = true
	super._make_ways()
	_planning = false
	for way: Dictionary in _ways:
		way.band = _bounds(way.band)

func _bounds(rect: Rect2) -> Rect2:
	var p := rect.get_center()
	var mid := _world(Vector3(p.x, 0, p.y))
	var span := _turn.x.abs() * rect.size.x + _turn.z.abs() * rect.size.y
	var size := Vector2(span.x, span.z)
	return Rect2(Vector2(mid.x, mid.z) - size * 0.5, size)

func pit_ways() -> Array:
	var result := []
	for way: Dictionary in super.pit_ways():
		var reach := _bounds(way.reach)
		var line: Rect2 = way.spine
		if is_zero_approx(_turn.z.x) or is_zero_approx(_turn.z.z):
			result.append({"spine": _bounds(line), "reach": reach})
			continue
		var steps := maxi(1, ceili(line.size.length() / TacticalMap.CELL))
		for i in steps + 1:
			var p := line.position.lerp(line.end, float(i) / steps)
			var q := _world(Vector3(p.x, 0, p.y))
			result.append({"spine": Rect2(q.x, q.z, 0, 0), "reach": reach})
	return result
