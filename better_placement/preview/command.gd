extends CommandLayer
var _bf_placement: Node
var _bf_free_rotation: bool
var _bf_window_preview := false

func _bf_local_input() -> bool:
	return net_mouse == null and net_says == null and is_instance_valid(_bf_placement)

func _bf_preview_active() -> bool:
	return not (_dragging and _erasing) and _bf_local_input()

func _bf_placing() -> bool:
	return build_mode and _unstake_press == Vector2.INF and _bf_preview_active()

func _bf_has_anchor() -> bool:
	return (_bf_local_input() and _bf_placement._command == self
		and tool == _bf_placement._tool and _bf_placement._anchor.is_finite())

func _area_at() -> Vector3:
	if (_bf_window_preview and tool not in [Tool.TOWER, Tool.RADAR] and not _bf_placement._tools.is_base(tool)) or tool in [Tool.TANKPIT, Tool.OUTPOST]:
		return super._area_at()
	if build_mode and not (_dragging and _erasing) and _bf_has_anchor():
		return _bf_placement._anchor
	return super._area_at()

# Local play and the SoloSplit window share the ghost and tooltip verdict for one frame.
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
	var oblique: bool = _bf_free_rotation and _bf_has_anchor() and call("_bf_oblique_pit", pit_yaw)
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
	if _bf_read_pit_preview:
		_bf_pit_key = key
		_bf_pit_why = why
	return why

func _bf_near_pit(live: Rect2) -> Array:
	var arena: Arena = game.arena
	var nearby := []
	for i in arena.box_indices_in(live):
		nearby.append(arena.boxes[i])
	return nearby

# The rotated base rebuilds its footprint, including spacing, after _ghost_area.
var _bf_replacing_base := false

func _ghost_spacing(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	if not _bf_replacing_base:
		super._ghost_spacing(v, n, cl)

# Modify the native buffers before CommandLayer uploads its mesh.
func _ghost_area(v: PackedVector3Array, n: PackedVector3Array, cl: PackedColorArray) -> void:
	var _timing = _bf_placement._measure(&"area_preview") if _bf_local_input() else null
	var managed: bool = _bf_placing() and _bf_placement._sync() and _bf_placement._command == self
	if _bf_window_preview:
		if managed and tool == Tool.TANKPIT:
			_bf_placement._prepare_area()
		managed = managed and has_method("_bf_clear_models") and tool != Tool.TANKPIT
		if managed and (tool in [Tool.TOWER, Tool.RADAR] or _bf_placement._tools.is_base(tool) or tool in _bf_placement._tools.SPLIT_FACILITY_TOOLS):
			_bf_placement._prepare_area()
	elif managed:
		_bf_placement._prepare_area()
	_bf_replacing_base = managed and _bf_placement._tools.is_base(tool)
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
