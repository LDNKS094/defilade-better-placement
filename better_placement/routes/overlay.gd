extends Control

const CURRENT_INK := Color(0.42, 0.92, 0.52, 0.90)
const PREVIEW_INK := Color(0.98, 0.81, 0.36, 0.98)
const OLD_INK := Color(0.42, 0.92, 0.52, 0.48)
const CUT_INK := Color(0.62, 0.62, 0.66, 0.56)
const ROAD_LIFT := 0.4
const EDGE := 8.0
const PAD := 8.0
const ROW_HEIGHT := 18.0
const TEXT_SIZE := 12

var _fob: Fob
var _current: Dictionary
var _candidate: Dictionary
var _dragging := false
var _cursor := Vector2.ZERO

func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_NONE
	hide()

func _ready() -> void:
	Dossier.type()

func present(f: Fob, current: Dictionary, candidate: Dictionary, dragging: bool, cursor: Vector2) -> void:
	_fob = f
	_current = current
	_candidate = candidate
	_dragging = dragging
	_cursor = cursor
	show()
	queue_redraw()

func _draw() -> void:
	if not is_instance_valid(_fob):
		return
	var net := _fob.net as SupplyNet
	var cam := get_viewport().get_camera_3d()
	if not is_instance_valid(net) or cam == null:
		return
	# Camera projections and the supplied cursor are both in viewport coordinates.
	draw_set_transform_matrix(get_global_transform_with_canvas().affine_inverse())
	var view := cam.get_camera_transform()
	var forward := -view.basis.z
	var near_plane := Plane(forward, view.origin + forward * cam.near)
	var ink := OLD_INK if _dragging else CURRENT_INK
	_draw_route(net, cam, near_plane, _current, ink)
	if _dragging:
		if not _candidate.is_empty():
			_draw_route(net, cam, near_plane, _candidate, PREVIEW_INK)
		_draw_readout(net, ink)

func _draw_route(net: SupplyNet, cam: Camera3D, near_plane: Plane, route: Dictionary, ink: Color) -> void:
	if route.is_empty():
		return
	var path: PackedVector3Array = route["path"]
	if path.size() < 2:
		ink = Color(CUT_INK, minf(ink.a, CUT_INK.a))
	var path_ink := Color(ink, ink.a * 0.48)
	# Draw the whole haul path faintly before highlighting its editable prefix.
	if not path.is_empty():
		var previous := _on_ground(net, path[0])
		for i in range(1, path.size()):
			var next := _on_ground(net, path[i])
			_draw_segment(cam, near_plane, previous, next, path_ink, 1.5)
			previous = next
	var roads: Array = route["roads"]
	var editable_count: int = route["editable_count"]
	for i in range(editable_count):
		var road = roads[i]
		var a: Vector2 = road.a
		var b: Vector2 = road.b
		_draw_segment(cam, near_plane, _on_ground(net, Vector3(a.x, 0.0, a.y)),
			_on_ground(net, Vector3(b.x, 0.0, b.y)), ink, 3.0)
	var points: PackedVector2Array = route["points"]
	for point in points:
		var world := _on_ground(net, Vector3(point.x, 0.0, point.y))
		if near_plane.distance_to(world) >= 0.0:
			var screen := cam.unproject_position(world)
			draw_circle(screen, 5.5, Color(0.06, 0.08, 0.09, ink.a), true, -1.0, true)
			draw_circle(screen, 4.0, ink, true, -1.0, true)

func _on_ground(net: SupplyNet, world: Vector3) -> Vector3:
	world.y = maxf(world.y, net.ground_y(world)) + ROAD_LIFT
	return world

func _draw_segment(cam: Camera3D, near_plane: Plane, a: Vector3, b: Vector3, ink: Color, width: float) -> void:
	var da := near_plane.distance_to(a)
	var db := near_plane.distance_to(b)
	if da < 0.0 and db < 0.0:
		return
	if da < 0.0:
		a = a.lerp(b, da / (da - db))
	elif db < 0.0:
		b = b.lerp(a, db / (db - da))
	draw_line(cam.unproject_position(a), cam.unproject_position(b), ink, width, true)

func _draw_readout(net: SupplyNet, ink: Color) -> void:
	var rows := PackedStringArray([_route_row(net, _current, _words("Current"))])
	var colors := PackedColorArray([ink])
	if _candidate.is_empty():
		rows.append(_words("Invalid route"))
		colors.append(Dossier.BAD)
	else:
		rows.append(_route_row(net, _candidate, _words("Preview")))
		colors.append(PREVIEW_INK)

	var font: Font = Dossier.num_font
	var viewport_rect := get_viewport_rect().grow(-EDGE)
	var width := 0.0
	for row in rows:
		width = maxf(width, font.get_string_size(row, HORIZONTAL_ALIGNMENT_LEFT, -1, TEXT_SIZE).x)
	var box := Rect2(_cursor + Vector2(14.0, 14.0), Vector2(
		minf(width + PAD * 2.0, viewport_rect.size.x), rows.size() * ROW_HEIGHT + PAD * 2.0))
	if box.size.x <= PAD * 2.0 or box.size.y > viewport_rect.size.y:
		return
	if box.end.x > viewport_rect.end.x:
		box.position.x = _cursor.x - box.size.x - 14.0
	if box.end.y > viewport_rect.end.y:
		box.position.y = _cursor.y - box.size.y - 14.0
	box.position = box.position.clamp(viewport_rect.position, viewport_rect.end - box.size)
	draw_rect(box, Color(0.07, 0.09, 0.10, 0.92))
	draw_rect(box, Dossier.HAIR, false, 1.0)
	var baseline := box.position + Vector2(PAD, PAD + font.get_ascent(TEXT_SIZE))
	for i in rows.size():
		draw_string(font, baseline, rows[i], HORIZONTAL_ALIGNMENT_LEFT, box.size.x - PAD * 2.0, TEXT_SIZE, colors[i])
		baseline.y += ROW_HEIGHT

func _route_row(net: SupplyNet, route: Dictionary, title: String) -> String:
	var path: PackedVector3Array = route.get("path", PackedVector3Array())
	if path.size() < 2:
		return _words("%s  ·  No road") % title
	var metres := 0.0
	for i in range(1, path.size()):
		metres += path[i - 1].distance_to(path[i])
	# SupplyNet.rate_at uses this cargo formula and the same cycle as run_secs.
	var haul := SupplyNet.haul_k_at(metres)
	var cargo := roundf(RtsSettings.i().truck_load * net.area_value(_fob.global_position)
		* haul * SkirmishBalance.supply_k())
	var load := cargo + roundf(cargo * (net.town_mul(_fob.team) - 1.0))
	var per_minute := load * 60.0 / maxf(SupplyNet.run_secs(metres), 1.0)
	# run_secs includes the delivery interval floor. A round trip is travel plus unloading.
	var speed := maxf(float(Vehicle.BASE_TOP_SPEED[Vehicle.Kind.TRUCK]) * SupplyNet.HAUL_PACE, 0.5)
	var round_trip := 2.0 * metres / speed + SupplyNet.UNLOAD_TIME
	return _words("%s · %d m · ~%d s round trip · ×%.2f · ~%d supply/min/lorry · %d/run") % [
		title, roundi(metres), roundi(round_trip), haul, roundi(per_minute), roundi(load)]

func _words(english: String) -> String:
	var translated := Language.look(english)
	return english if translated.is_empty() else translated
