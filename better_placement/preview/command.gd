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

func _bf_crossing_brush(kind: int) -> bool:
	return (_bf_local_input() and brush_active() and not _erasing
		and TrenchBrush.is_line(kind) and trench.has_method("_bf_crossing_window"))

func _bf_has_anchor() -> bool:
	return (_bf_local_input() and _bf_placement._command == self
		and tool == _bf_placement._tool and _bf_placement._anchor.is_finite())

func _area_at() -> Vector3:
	if (_bf_window_preview and tool != Tool.TOWER and not _bf_placement._tools.is_base(tool)) or tool in [Tool.TANKPIT, Tool.OUTPOST]:
		return super._area_at()
	if build_mode and not (_dragging and _erasing) and _bf_has_anchor():
		return _bf_placement._anchor
	return super._area_at()

# The rotated base rebuilds its footprint, including spacing, after _ghost_area.
var _bf_read_pit_preview := false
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
		if managed and (tool == Tool.TOWER or _bf_placement._tools.is_base(tool) or tool in _bf_placement._tools.SPLIT_FACILITY_TOOLS):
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
