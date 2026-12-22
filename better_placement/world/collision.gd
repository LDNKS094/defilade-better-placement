extends RefCounted

static func solid_boxes(centre: Vector3, orientation: Basis, dimensions: Vector3, step := 0.6) -> Array[AABB]:
	var boxes: Array[AABB] = []
	var right := orientation.x.normalized()
	var front := orientation.z.normalized()
	var half_width := right * (dimensions.x * 0.5)
	var half_depth := front * (dimensions.z * 0.5)
	var extent := half_width.abs() + half_depth.abs()
	if is_zero_approx(front.x) or is_zero_approx(front.z):
		var size := Vector3(extent.x * 2.0, dimensions.y, extent.z * 2.0)
		boxes.append(AABB(centre - size * 0.5, size))
		return boxes
	var corners := PackedVector3Array([half_width + half_depth, half_depth - half_width,
		-half_width - half_depth, half_width - half_depth])
	var slices := ceili(extent.x * 2.0 / step)
	var width := extent.x * 2.0 / slices
	for index in slices:
		var left := -extent.x + index * width
		var low := INF
		var high := -INF
		for edge in 4:
			var start := corners[edge]
			var finish := corners[(edge + 1) % 4]
			if maxf(start.x, finish.x) < left or minf(start.x, finish.x) > left + width:
				continue
			var first := clampf(inverse_lerp(start.x, finish.x, left), 0.0, 1.0)
			var last := clampf(inverse_lerp(start.x, finish.x, left + width), 0.0, 1.0)
			var first_z := lerpf(start.z, finish.z, first)
			var last_z := lerpf(start.z, finish.z, last)
			low = minf(low, minf(first_z, last_z))
			high = maxf(high, maxf(first_z, last_z))
		var midpoint := centre + Vector3(left + width * 0.5, 0.0, (low + high) * 0.5)
		var slice_size := Vector3(width, dimensions.y, high - low)
		boxes.append(AABB(midpoint - slice_size * 0.5, slice_size))
	return boxes

static func rotation_xz(axis: Vector3) -> Transform2D:
	return Transform2D(Vector2(axis.z, -axis.x), Vector2(axis.x, axis.z), Vector2.ZERO)

static func around(at: Vector3, rotation: Transform2D) -> Transform2D:
	var centre := Vector2(at.x, at.z)
	rotation.origin = centre - rotation * centre
	return rotation

static func building_overlap(building: Node3D, obstacle: Rect2, rect: Rect2) -> bool:
	return intersects(around(building.global_position, rotation_xz(building.global_basis.z)), rect, obstacle)

# Separating axes of the rotated building rectangle and the native world rectangle.
static func intersects(frame: Transform2D, rect: Rect2, obstacle: Rect2) -> bool:
	if is_zero_approx(frame.x.x) or is_zero_approx(frame.x.y):
		return (frame * rect).intersects(obstacle)
	var delta := obstacle.get_center() - frame * rect.get_center()
	var distance2 := delta.length_squared()
	var radius := (obstacle.size.length() + rect.size.length()) * 0.5
	if distance2 >= radius * radius:
		return false
	var inner := (minf(obstacle.size.x, obstacle.size.y) + minf(rect.size.x, rect.size.y)) * 0.5
	if distance2 < inner * inner:
		return true
	for axis: Vector2 in [Vector2.RIGHT, Vector2.DOWN, frame.x, frame.y]:
		var extent := obstacle.size.dot(axis.abs()) + rect.size.dot(Vector2(axis.dot(frame.x), axis.dot(frame.y)).abs())
		if 2.0 * absf(delta.dot(axis)) >= extent:
			return false
	return true
