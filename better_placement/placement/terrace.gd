extends RefCounted

# A factory window owns the candidate areas. Only the hit is per position.
class BankProbe:
	var hit := Vector2.INF
	var bounds: Rect2
	var areas: Array[Rect2] = []
	var _terrain_script: GDScript
	var _banks
	var _reach := -1.0

	func _init(terrain_script: GDScript) -> void:
		_terrain_script = terrain_script

	# The rotated footprint already checked canals. Only index _by_banks
	# samples, and keep the native test at ambiguous shore boundaries.
	func wet(point: Vector2, reach: float) -> bool:
		if _reach != reach:
			_banks = _terrain_script.new(null, false)
			_banks.capture_ring_water(reach, false)
			_reach = reach
		var result: int = _banks.basin_water(point)
		if result == _banks.FULL_REVIEW:
			return OasisPool._by_banks(Vector3(point.x, 0, point.y), reach)
		return result == 1

	func dry(rect: Rect2) -> bool:
		if not bounds.encloses(rect):
			return false
		for area in areas:
			if rect.intersects(area, true):
				return false
		return true

static func check(at: Vector3, ground: Rect2, parts: Array, frame: Transform2D, geometry: GDScript, probe: BankProbe = null) -> String:
	if not Terraces.on or not SupplyNet.rock_rule_on or Terraces.cur == null:
		return ""
	if is_zero_approx(frame.x.x) or is_zero_approx(frame.x.y):
		var footprint := frame * ground
		if probe != null and probe.dry(footprint) and Terraces.cur.terrace_at(Vector2(at.x, at.z)) == null:
			return "AGAINST THE CLIFF" if Terraces.rect_on_rock(footprint, 0.5) else ""
		var turned := []
		for part: Array in parts:
			turned.append([frame * part[0], part[1]])
		return SupplyNet.rock_error(at, footprint, turned)
	var ts: TerraceSet = Terraces.cur
	var top = ts.terrace_at(Vector2(at.x, at.z))
	if top == null:
		return _lowland(ts, ground, frame, geometry, probe)
	if not ts.reachable(top):
		return "NO ROAD UP THIS HILL"
	if not SupplyNet.top_room_on or parts.is_empty():
		return _top_part(ts, top, ground, ground, true, false, frame, geometry)
	for part: Array in parts:
		var rect: Rect2 = part[0]
		var tight: bool = part[1]
		var room := rect if tight else rect.grow(SupplyNet.TOP_EDGE)
		var why := _top_part(ts, top, room, rect, tight, true, frame, geometry)
		if not why.is_empty():
			return why
	return ""


static func _top_part(ts: TerraceSet, top, room: Rect2, footprint: Rect2, tight: bool,
		split: bool, frame: Transform2D, geometry: GDScript) -> String:
	var spacing := 2.0 if split else 3.0
	var cells := Vector2i((room.size / spacing).ceil()).max(Vector2i.ONE)
	var step := room.size / Vector2(cells)
	for j in cells.y + 1:
		for i in cells.x + 1:
			var point := frame * (room.position + Vector2(i, j) * step)
			var bits := ts.byte_at(point)
			if (bits & TerraceSet.B_LEVEL) != top.level or (tight and not ts.top_roomy(point)):
				return "TOO NEAR THE CLIFF EDGE"
			if split and (bits & (TerraceSet.B_RAMP | TerraceSet.B_FLANK)) != 0:
				return "BLOCKS THE WAY UP"
			for ri: int in top.ramps:
				if RiverRoads.road_lane(ts.ramps[ri], point):
					return "BLOCKS THE WAY UP"
	for site in ts.sites:
		if site.terrace == top.id and geometry.intersects(frame, footprint, site.rect().grow(2.0)):
			return "ON THE RUINS"
	return ""


static func _lowland(ts: TerraceSet, ground: Rect2, frame: Transform2D, geometry: GDScript, probe: BankProbe) -> String:
	var dry := probe != null and probe.dry(frame * ground)
	if not dry and CityCanal.here != null:
		var inner := ground.grow(-0.1)
		if geometry.intersects(frame, inner, CityCanal.box) or geometry.intersects(frame, inner, CityCanal.feeder.grow(16.0)):
			for run: Array in CityCanal.here.runs:
				var channel := Rect2(run[0], Vector2.ZERO).expand(run[1]).grow(float(run[2]) + CityCanal.KERB)
				if geometry.intersects(frame, inner, channel):
					return "IN THE WATER"
	var cells := Vector2i((ground.size / 3.0).ceil()).max(Vector2i.ONE)
	var step := ground.size / Vector2(cells)
	var reach := 0.5 + step.length() * 0.5
	if not dry and (not OasisPool.all.is_empty() or DesertStream.here != null):
		# Retest the nearest sample on this heading's own lattice. A
		# previous hit changes the order only, never the water verdict.
		var first := Vector2i(-1, -1)
		if probe != null and probe.hit.is_finite():
			var local := frame.inverse() * probe.hit
			first = Vector2i(((local - ground.position) / step).floor()).clamp(Vector2i.ZERO, cells - Vector2i.ONE)
			var sample := frame * (ground.position + (Vector2(first) + Vector2.ONE * 0.5) * step)
			if OasisPool._by_banks(Vector3(sample.x, 0, sample.y), reach):
				probe.hit = sample
				return "IN THE WATER"
		for j in cells.y:
			for i in cells.x:
				if j == first.y and i == first.x:
					continue
				var pt := frame * (ground.position + Vector2(i + 0.5, j + 0.5) * step)
				var wet: bool = probe.wet(pt, reach) if probe != null else OasisPool._by_banks(Vector3(pt.x, 0, pt.y), reach)
				if wet:
					if probe != null:
						probe.hit = pt
					return "IN THE WATER"
	var pad := 0.5 + Terraces.FOOT
	if not ts.rock_near(frame * ground.get_center(), pad + ground.size.length() * 0.5):
		return ""
	if UserArgs.args.has("--oldrockrect"):
		return "AGAINST THE CLIFF"
	for j in cells.y:
		for i in cells.x:
			var mid := ground.position + Vector2(i + 0.5, j + 0.5) * step
			if ts.rock_near(frame * mid, reach + Terraces.FOOT):
				return "AGAINST THE CLIFF"
	return ""
