# Isolated geometry benchmark. Never loaded by the mod.
var lane: Rect2
var reach2: float
var half_lane: Vector2
var directions := PackedVector2Array()
var dense := PackedVector2Array()
var geometry: GDScript

# For a rotating corner to cross a fixed edge it must intersect the
# supporting line, then land inside that edge. Reverse roles for the
# other four corners and negate the resulting relative rotation.
func contacts(events: Array[float], moving: Rect2, fixed: Rect2, sign_angle: float) -> void:
	for corner: Vector2 in [moving.position, moving.end, Vector2(moving.position.x, moving.end.y), Vector2(moving.end.x, moving.position.y)]:
		var r2 := corner.length_squared()
		for x: float in [fixed.position.x, fixed.end.x]:
			if x*x > r2: continue
			var y := sqrt(r2 - x*x)
			for v: float in [y, -y]:
				if v >= fixed.position.y and v <= fixed.end.y:
					events.append(sign_angle * corner.angle_to(Vector2(x, v)))
		for y: float in [fixed.position.y, fixed.end.y]:
			if y*y > r2: continue
			var x := sqrt(r2 - y*y)
			for v: float in [x, -x]:
				if v >= fixed.position.x and v <= fixed.end.x:
					events.append(sign_angle * corner.angle_to(Vector2(v, y)))

func intervals(boxes: Array[Rect2]) -> float:
	var events: Array[float] = [-PI, PI]
	for box in boxes:
		contacts(events, lane, box, 1.0)
		contacts(events, box, lane, -1.0)
	events.sort()
	var free := 0.0
	for i in range(1, events.size()):
		var width := events[i] - events[i-1]
		if width <= 0.0000001: continue
		var frame := Transform2D(events[i] - width*0.5, Vector2.ZERO)
		var blocked := false
		for box in boxes:
			if geometry.intersects(frame, lane, box):
				blocked = true
				break
		if not blocked: free += width
	return free / TAU

# Uniform directions. Project on the same four axes without allocating
# transforms or sorting contact angles. Test opposite directions together.
func sampled(boxes: Array[Rect2], count: int, shift := 0) -> float:
	var mask := 0
	var pairs := count >> 1
	var stride := directions.size() / pairs
	var mid := lane.get_center().y
	for box in boxes:
		var c := box.get_center()
		var h := box.size * 0.5
		for i in pairs:
			var d := directions[i*stride+shift]
			var side := d.orthogonal()
			var along := d.dot(c)
			if absf(absf(along) - mid) >= half_lane.y + h.dot(d.abs()): continue
			if absf(side.dot(c)) >= half_lane.x + h.dot(side.abs()): continue
			var span := h + d.abs()*half_lane.y + side.abs()*half_lane.x
			var offset := d*mid
			var delta := (c-offset).abs()
			if delta.x < span.x and delta.y < span.y and absf(along-mid) < half_lane.y + h.dot(d.abs()):
				mask |= 1 << i
			delta = (c+offset).abs()
			if delta.x < span.x and delta.y < span.y and absf(along+mid) < half_lane.y + h.dot(d.abs()):
				mask |= 1 << (i+pairs)
	var blocked := 0
	while mask:
		mask &= mask - 1
		blocked += 1
	return 1.0 - float(blocked)/count

# 0 = contact intervals, 720 = reference sweep. Negative counts refine
# only fully blocked samples, doubling resolution up to twice.
func coverage(at: Vector2, obstacles: Array[Rect2], count: int) -> float:
	var boxes: Array[Rect2] = []
	for rect in obstacles:
		if at.distance_squared_to(at.clamp(rect.position, rect.end)) >= reach2: continue
		var far := (rect.get_center()-at).abs() + rect.size*0.5
		if far.length_squared() <= lane.position.y*lane.position.y: continue
		boxes.append(Rect2(rect.position-at, rect.size))
	if boxes.is_empty(): return 1.0
	if count == 0: return intervals(boxes)
	if count == 720:
		var free := 0
		for d in dense:
			var frame := Transform2D(d.orthogonal(),d,Vector2.ZERO)
			var clear := true
			for box in boxes:
				if geometry.intersects(frame,lane,box):
					clear = false
					break
			if clear: free += 1
		return free / 720.0
	var value := sampled(boxes, absi(count))
	if count < 0 and value == 0.0:
		var step := directions.size() / (absi(count) >> 1)
		var extra := sampled(boxes, absi(count), step/2)
		if extra > 0: return extra*0.5
		return sampled(boxes, absi(count)*2, step/4)*0.5
	return value

func measure(label: String, points: Array[Vector2], obstacles: Array[Rect2]) -> void:
	var reference := PackedFloat32Array()
	for count in [0, 16, -8, -16, 32]:
		var values := PackedFloat32Array()
		values.resize(points.size())
		var times: Array[int] = []
		for run in 6:
			var start := Time.get_ticks_usec()
			for i in points.size():
				values[i] = coverage(points[i], obstacles, count)
			if run > 0: times.append(Time.get_ticks_usec()-start)
		times.sort()
		if count == 0:
			reference = values
			var max_diff := 0.0
			for j in range(0,points.size(),23):
				var high := coverage(points[j],obstacles,720)
				max_diff = maxf(max_diff, absf(high-reference[j]))
			print("PROBE dense check max pp ",100*max_diff)
		var total := 0.0
		var worst := 0.0
		var missed := 0
		var false_green := 0
		var partial := 0
		var allowed := 0
		for i in points.size():
			var error := absf(reference[i]-values[i])
			total += error
			worst = maxf(worst, error)
			if reference[i] > 0.00001:
				allowed += 1
				if reference[i] < 0.99999: partial += 1
				if values[i] == 0: missed += 1
			elif values[i] > 0.00001: false_green += 1
		print("PROBE %s %d us=%d mean=%.3f max=%.3f miss=%d fp=%d ok=%d partial=%d" % [label,count,times[2],100*total/points.size(),100*worst,missed,false_green,allowed,partial])

func probe():
	var c = g.command
	geometry = c._bf_placement._collision
	c.build_mode = true
	c.tool = CommandLayer.Tool.FACTORY
	c.build_mask.tick(0.016)
	var disc: Vector3 = c.build_mask._discs[0]
	lane = Facility.exit_lane(Vector3.ZERO)
	reach2 = lane.end.length_squared()
	half_lane = lane.size*0.5
	for i in 32:
		directions.append(Vector2.from_angle(i*PI/32))
	for i in 720:
		dense.append(Vector2.from_angle(i*TAU/720))
	var points: Array[Vector2] = []
	var centre := Vector2(disc.x, disc.y)
	for i in range(-23,24):
		for j in range(-23,24):
			var offset := Vector2(i*2,j*2)
			if offset.length() > disc.z: continue
			var pos := centre + offset
			var why = c.ground_error(c.tool,Vector3(pos.x,0,pos.y),c.team)
			if why in ["","DOOR BLOCKED","DOOR INTO A BASE"]:
				points.append(pos)
	var rects: Array[Rect2] = []
	for b in g.arena.buildings:
		if not b.fallen: rects.append(b.rect)
	for f in g.supply.dug_hosts(): rects.append(f.traffic_rect())
	for f in g.supply.facilities: rects.append(f.footprint_rect())
	var near_rects: Array[Rect2] = []
	for r in rects:
		if centre.distance_to(centre.clamp(r.position,r.end)) <= sqrt(reach2)+disc.z:
			near_rects.append(r)
	print("PROBE site ",points.size()," boxes ",near_rects.size()," water ",g.arena.water!=null and g.arena.water.has_water())
	if points.is_empty(): return "No points"
	measure("site", points, near_rects)
	# Stress only. Deliberately leave narrow angular gaps around the origin.
	var stress: Array[Vector2] = []
	var walls: Array[Rect2] = []
	for i in range(-14,15):
		for j in range(-14,15):
			stress.append(Vector2(i,j)*0.35)
	for i in 6:
		walls.append(Rect2(Vector2.from_angle(0.13 + i*TAU/6)*19 - Vector2(4,4),Vector2(8,8)))
	measure("gaps",stress,walls)
	walls.clear()
	for i in 8:
		walls.append(Rect2(Vector2.from_angle(i*TAU/8)*19 - Vector2(5,5),Vector2(10,10)))
	measure("closed",stress,walls)
	return ""
