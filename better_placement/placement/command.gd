extends CommandLayer
var _bf_placement: Node
var _bf_free_rotation: bool
var _bf_route_overlay: Control

func _bf_local_input() -> bool:
	return net_mouse == null and net_says == null and is_instance_valid(_bf_placement)

func _bf_hide_supply_line(f: Fob) -> bool:
	if (not is_instance_valid(_bf_route_overlay) or not _bf_local_input()
			or build_mode or placing_order() or game._noinput or game.match_over
			or game.view_below or spectating or out_watching):
		return false
	return _bf_route_overlay.call(&"replaces_supply_line", selected_fob, f)

func _bf_preview_active() -> bool:
	return not (_dragging and _erasing) and _bf_local_input()

func _bf_placing() -> bool:
	return build_mode and _unstake_press == Vector2.INF and _bf_preview_active()

func _bf_crossing_brush(kind: int) -> bool:
	return (_bf_local_input() and brush_active() and not _erasing
		and TrenchBrush.is_line(kind) and trench.has_method("_bf_crossing_window"))

func _remake_brush(preview := true) -> void:
	if _brush_raw.size() < 2 or not _bf_crossing_brush(_brush_kind):
		super._remake_brush(preview)
		return
	var bounds := Rect2(_brush_raw[0], Vector2.ZERO)
	for p in _brush_raw:
		bounds = bounds.expand(p)
	if not preview and not TrenchFit.old:
		# Outpost ground can change without changing the fitter's native counts.
		_fit().begin()
	var previous = trench._bf_crossing_context
	trench._bf_crossing_context = trench._bf_crossing_window(bounds)
	super._remake_brush(preview)
	trench._bf_crossing_context = previous

func _ghost_brush(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if _dragging or TrenchFit.old or not _bf_crossing_brush(_brush_kind):
		super._ghost_brush(v, n, cl)
		return
	var at := _ground_under_mouse()
	if not at.is_finite():
		super._ghost_brush(v, n, cl)
		return
	var previous = trench._bf_crossing_context
	trench._bf_crossing_context = trench._bf_crossing_window(Rect2(Vector2(at.x, at.z), Vector2.ZERO))
	super._ghost_brush(v, n, cl)
	trench._bf_crossing_context = previous

func _bf_has_anchor() -> bool:
	return (_bf_local_input() and _bf_placement._command == self
		and tool == _bf_placement._tool and _bf_placement._anchor.is_finite())

func ground_error(t: int, at: Vector3, side: int) -> String:
	if t != tool or game.has_meta("bp_mask_buildings") or not _bf_placing() or not _bf_placement._checks.begin(self):
		return super.ground_error(t, at, side)
	var why := super.ground_error(t, at, side)
	game.remove_meta("bp_facility_turn")
	return why

func _area_at() -> Vector3:
	if tool not in [Tool.TANKPIT, Tool.OUTPOST] and build_mode and not (_dragging and _erasing) and _bf_has_anchor():
		return _bf_placement._anchor
	return super._area_at()

func _unhandled_input(event: InputEvent) -> void:
	if _bf_local_input():
		var editor = _bf_placement._route_editor
		if editor != null and editor.command == self and editor.take_unhandled(event):
			get_viewport().set_input_as_handled()
			return
	super._unhandled_input(event)

func _take_input(event: InputEvent) -> void:
	if (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT
			and event.shift_pressed and not (event.alt_pressed or event.ctrl_pressed or event.meta_pressed)
			and is_instance_valid(_bf_placement) and _bf_placement._radar.move_selected(self)):
		get_viewport().set_input_as_handled()
		return
	super._take_input(event)

# The rotated base rebuilds its footprint, including spacing, after _ghost_area.
var _bf_replacing_base := false

func _ghost_spacing(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if not _bf_replacing_base:
		super._ghost_spacing(v, n, cl)

# Modify the native buffers before CommandLayer uploads its mesh.
func _ghost_area(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	var _timing = _bf_placement._measure(&"area_preview") if _bf_local_input() else null
	var managed: bool = _bf_placing() and _bf_placement._sync() and _bf_placement._command == self
	if managed:
		_bf_placement._prepare_area()
		_bf_replacing_base = _bf_placement._tools.is_base(tool)
	_bf_read_pit_preview = true
	var _super_timing = _bf_placement._measure(&"area_super") if _timing != null else null
	super._ghost_area(v, n, cl)
	_super_timing = null
	_bf_read_pit_preview = false
	if managed:
		_bf_replacing_base = false
		_bf_placement._preview.draw(_bf_placement, v, n, cl)
	elif not cl.is_empty() and _bf_local_input() and has_method("_bf_draw_site") and _bf_placement._tools.uses_site(tool):
		call("_bf_draw_site", v, n, cl)

# Only the ghost and the tooltip may reuse the current frame's verdict.
var _bf_read_pit_preview := false
var _bf_pit_key := []
var _bf_pit_why := ""

func _draw_area_why() -> void:
	_bf_read_pit_preview = true
	super._draw_area_why()
	_bf_read_pit_preview = false

func _area_error(at: Vector3, pit_yaw := INF, bk_flip := -1) -> String:
	if tool != Tool.TANKPIT or not _bf_local_input():
		return super._area_error(at, pit_yaw, bk_flip)
	var oblique: bool = _bf_free_rotation and _bf_local_pit() and call("_bf_oblique_pit", pit_yaw)
	var key := [Engine.get_process_frames(), team, at, pit_yaw, oblique, budget()]
	if _bf_read_pit_preview and key == _bf_pit_key:
		return _bf_pit_why
	var why: String
	if oblique:
		why = _bf_placement._pit.check_site(self, at, pit_yaw, _bf_placement._collision.solid_boxes)
	elif _bf_read_pit_preview:
		# Native idle scans bracket road queries. The cursor runs outside that scope.
		var plan = game.arena.plan
		var open_batch: bool = plan != null and not plan._batch_on
		if open_batch:
			plan.batch_begin()
		game.set_meta("bp_pit_preview", self)
		why = super._area_error(at, pit_yaw, bk_flip)
		game.remove_meta("bp_pit_preview")
		if open_batch:
			plan.batch_end()
	else:
		why = super._area_error(at, pit_yaw, bk_flip)
	_bf_pit_key = key
	_bf_pit_why = why
	return why

func _bf_near_pit(live: Rect2) -> Array:
	var arena: Arena = game.arena
	var nearby := []
	for i in arena.box_indices_in(live):
		nearby.append(arena.boxes[i])
	return nearby

func _bf_local_pit() -> bool:
	return tool == Tool.TANKPIT and _bf_has_anchor()

func _pit_motion() -> void:
	if not _bf_has_anchor() or tool == Tool.OUTPOST:
		super._pit_motion()

func _pit_yaw() -> float:
	if _bf_local_pit() and _pit_face != Vector3.ZERO:
		return atan2(_pit_face.x, _pit_face.z)
	return super._pit_yaw()

func _ghost_pit(vertices: PackedVector3Array, normals: PackedVector3Array,
		colours: PackedColorArray, at: Vector3, why: String) -> void:
	var press: Vector3 = _pit_press
	if _bf_local_pit():
		_pit_press = Vector3.INF
	super._ghost_pit(vertices, normals, colours, at, why)
	_pit_press = press

func _bf_managed(target: Node) -> bool:
	if not target.has_method("_bf_begin_setup"):
		return false
	if target is Fob:
		return target.house == null and target.outpost == null
	return target is Facility and target.kind != Facility.Kind.DOCKS

func _bf_contains(building: Node3D, point: Vector3) -> bool:
	var local := building.to_local(point)
	var radius := Fob.PAD * 0.5 if building is Fob else float(Facility.PAD[(building as Facility).kind]) * 0.5
	return absf(local.x) <= radius and absf(local.z) <= radius

func _bf_erase_managed(target: Node) -> bool:
	return target is TankPit or target.has_meta("_bf_work_site") or _bf_managed(target)

func _bf_erase_rect(building: Node3D) -> Rect2:
	if building is TankPit:
		return TankPit.footprint(Vector3.ZERO, 0.0, building.dims())
	var rect := _structure_rect(building)
	var pivot := building.global_position
	rect.position -= Vector2(pivot.x, pivot.z)
	return rect

func _bf_erase_contains(building: Node3D, point: Vector3) -> bool:
	var local := building.to_local(point)
	return _bf_erase_rect(building).has_point(Vector2(local.x, local.z))

func _fob_under_mouse() -> Fob:
	return _bf_pick(super._fob_under_mouse(), true) as Fob

func _facility_under_mouse() -> Facility:
	return _bf_pick(super._facility_under_mouse(), false) as Facility

func _bf_pick(original: Node3D, base: bool) -> Node3D:
	if original != null and not _bf_managed(original):
		return original
	if game == null or game.supply == null:
		return null
	var ground: Vector3 = _ground_under_mouse()
	if not ground.is_finite():
		return original
	if original != null and (_bf_contains(original, ground) or _bf_screen_hit(original)):
		return original
	var candidates: Array = game.supply.fobs if base else game.supply.facilities
	for item in candidates:
		if not is_instance_valid(item) or item == original or item.team != team or item.hp <= 0:
			continue
		if _bf_managed(item) and _bf_contains(item, ground):
			return item
	return null

func _bf_screen_hit(building: Node3D) -> bool:
	var camera: Camera3D = game.view_camera()
	if camera == null:
		return false
	var cursor: Vector2 = pointer()
	var pixels := get_viewport().get_visible_rect().size.y / maxf(camera.size, 1.0)
	var middle: Vector3
	var radius: float
	if building is Fob:
		middle = building.global_position + Vector3.UP * 2.5
		radius = Fob.PAD * 0.4
	else:
		var facility := building as Facility
		middle = facility.target_centre() + Vector3.UP * 3.0
		radius = float(Facility.PAD[facility.kind]) * 0.5 * 0.7
	if not camera.is_position_behind(middle) and camera.unproject_position(middle).distance_to(cursor) <= radius * pixels:
		return true
	if building is Fob and BASE_CLICK.on and building.dug != null and net_mouse == null:
		return building.dug.pick(camera.project_ray_origin(cursor), camera.project_ray_normal(cursor)) != Vector3.INF
	return false

func _structure_under(point: Vector3) -> Node:
	var original := super._structure_under(point)
	if original != null and not _bf_erase_managed(original):
		return original
	if original != null and _bf_erase_contains(original as Node3D, point):
		return original
	if game == null:
		return null
	for tower: Tower in game.towers:
		if is_instance_valid(tower) and tower.team == team and tower != original and tower.has_meta("_bf_work_site") and _bf_erase_contains(tower, point):
			return tower
	if original is TankPit:
		for pit: TankPit in game.pits:
			if is_instance_valid(pit) and pit.team == team and pit != original and _bf_erase_contains(pit, point):
				return pit
	if game.supply == null:
		return null
	for facility: Facility in game.supply.facilities:
		if not is_instance_valid(facility) or facility.team != team or facility == original:
			continue
		if _bf_managed(facility) and _bf_erase_contains(facility, point):
			return facility
	for base: Fob in game.supply.dug_hosts():
		if not is_instance_valid(base) or base.team != team or base == original:
			continue
		if _bf_erase_managed(base) and _bf_erase_contains(base, point):
			return base
	return null

func _ghost_structure(vertices: PackedVector3Array, normals: PackedVector3Array,
		colours: PackedColorArray, target: Node) -> void:
	if not _bf_erase_managed(target):
		super._ghost_structure(vertices, normals, colours, target)
		return
	var building := target as Node3D
	var rect := _bf_erase_rect(building)
	var mid := rect.get_center()
	var centre := building.to_global(Vector3(mid.x, 0, mid.y))
	centre.y = 0.2
	trench._push_box(vertices, normals, colours, centre, Vector3(rect.size.x, 0.18, rect.size.y),
		ERASE_COL if _may_erase(target) else ERASE_KEEP, building.global_basis.orthonormalized())

func _draw_rally() -> void:
	var facility: Facility = selected_facility
	if not is_instance_valid(facility) or not _bf_managed(facility):
		super._draw_rally()
		return
	_draw_radar_rally()
	_draw_casualty_points()
	if facility.hp <= 0 or game == null:
		return
	var point := "CASUALTY POINT" if facility.kind == Facility.Kind.MEDIC_TENT else "RALLY POINT"
	var hint := "RIGHT-CLICK THE GROUND: %s" if facility.rally == Vector3.INF else "RIGHT-CLICK IT AGAIN: NO %s"
	var lines := [String(Facility.KIND_NAME[facility.kind]), hint % point]
	var door := Vector3.ZERO
	if facility.rally != Vector3.INF:
		door = facility.vehicle_exit_point() if facility.kind == Facility.Kind.FACTORY else facility.spawn_point()
	_bf_draw_selection(facility, float(Facility.PAD[facility.kind]) * 0.5, 7.0, lines, door, facility.rally)

func _draw_radar_rally() -> void:
	var truck: Vehicle = selected_radar
	if not is_instance_valid(truck) or truck.dead or truck.radar == null or game == null or not truck.radar.standing():
		super._draw_radar_rally()
		return
	var rally: Vector3 = truck.radar.rally
	var lines := ["RADAR TRUCK",
		"RIGHT-CLICK THE GROUND: RALLY POINT" if rally == Vector3.INF else "RIGHT-CLICK IT AGAIN: NO RALLY POINT",
		"SHIFT + RIGHT-CLICK: PACK UP AND MOVE"]
	_bf_draw_selection(truck, RadarTruck.PAD * 0.5, 7.4, lines, truck.global_position, rally)

func _bf_draw_selection(building: Node3D, radius: float, height: float, lines: Array,
		door: Vector3, rally: Vector3) -> void:
	var camera: Camera3D = game.view_camera()
	if camera == null:
		return
	var orientation := Basis(Vector3.UP, building.global_rotation.y)
	var ring := PackedVector2Array()
	for corner: Vector2 in [Vector2(-1, -1), Vector2(1, -1), Vector2(1, 1), Vector2(-1, 1)]:
		var world := building.global_position + orientation * Vector3(corner.x * radius, 0.1, corner.y * radius)
		if not _has_place(camera, world):
			return
		ring.append(camera.unproject_position(world))
	ring.append(ring[0])
	var green := Color(0.56, 0.92, 0.56, 0.95)
	var shade := Color(0, 0, 0, 0.6)
	var top := camera.unproject_position(building.global_position + Vector3.UP * height)
	if WORLD_WORDS.on:
		WORLD_WORDS.held_mark(_overlay, ring, _men_gold())
		WORLD_WORDS.held_words(_overlay, WORLD_WORDS.held_foot(camera, building, top), lines)
	else:
		_overlay.draw_polyline(ring, Color(green, 0.75), 2.0, true)
		var font := ThemeDB.fallback_font
		for index in lines.size():
			var size := 15 if index == 0 else 12
			var label := tr(lines[index])
			var width := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x
			var at := top + Vector2(-width * 0.5, float(index) * 16.0)
			_overlay.draw_string(font, at + Vector2.ONE, label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, shade)
			_overlay.draw_string(font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1, size,
				green if index == 0 else Color(0.9, 0.92, 0.88, 0.95))
	if rally != Vector3.INF:
		_draw_rally_line(camera, door, rally, green, shade)

# The native supply overlay passes a centre and half-size, without the Fob.
func _dashed_square(im: ImmediateMesh, at: Vector3, h: float, col: Color) -> void:
	for f: Fob in game.supply.fobs:
		if not is_instance_valid(f) or f.global_position != at or not f.has_method("_bf_spacing"):
			continue
		var corners := [Vector3(-h,0,-h), Vector3(h,0,-h), Vector3(h,0,h), Vector3(-h,0,h)]
		_line_begin(im)
		for side in 4:
			var a := f.to_global(corners[side])
			var b := f.to_global(corners[(side + 1) % 4])
			for i in range(0, 8, 2):
				im.surface_set_color(col)
				im.surface_add_vertex(a.lerp(b, i / 8.0))
				im.surface_set_color(col)
				im.surface_add_vertex(a.lerp(b, (i + 1) / 8.0))
		return
	super._dashed_square(im, at, h, col)

# Keep the native link marker's size, colour and geometry.
class BaseMarker extends OUTPOST_PLACE:
	func _mark_base(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray,
			f: Fob, col: Color) -> void:
		var first := v.size()
		super._mark_base(v, n, cl, f, col)
		if f.has_method("_bf_spacing"):
			var centre := f.global_position
			var turn := f.global_basis
			for i in range(first, v.size()):
				v[i] = centre + turn * (v[i] - centre)

func op_place():
	if _op_place == null:
		_op_place = BaseMarker.new(self)
	return _op_place
