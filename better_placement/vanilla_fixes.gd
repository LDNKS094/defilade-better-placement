extends RefCounted

# PauseHands keeps CommandLayer ticking while Game._idle_work is suspended.
# An expired game idle budget can stop idle_step after just one sample.
const PAUSED_MASK := """
func tick(delta: float) -> void:
	super.tick(delta)
	if not get_tree().paused or game.can_process() or not due():
		return
	var stop := Time.get_ticks_usec() + IDLE_US
	while Time.get_ticks_usec() < stop and idle_step(true):
		pass
"""

# Temporary until the native net tool displays a cursor and its existing status at the mouse.
class NetHint extends MeshInstance3D:
	var command: CommandLayer
	var message: String

	func _init(c: CommandLayer) -> void:
		command = c
		layers = c._ghost.layers
		material_override = c._ghost.material_override
		cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var v := PackedVector3Array()
		var n := PackedVector3Array()
		var cl := PackedColorArray()
		c.trench._push_box(v, n, cl, Vector3(0, 0.1, 0), Vector3(1.3, 0.08, 1.3), CommandLayer.AREA_BAD)
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = v
		arrays[Mesh.ARRAY_NORMAL] = n
		arrays[Mesh.ARRAY_COLOR] = cl
		mesh = ArrayMesh.new()
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	func refresh() -> void:
		var handler = command.trench.line_handler(command._line_job())
		var flags := command._brush_flags
		if flags.is_empty():
			var at := command._ground_under_mouse()
			if not at.is_finite():
				hide()
				set_process(false)
				return
			flags = handler.check(PackedVector2Array([Vector2(at.x, at.z)]), command.team)
		message = command._bf_placement._locale.text(handler.why(flags))
		# Input and brush updates can both refresh this hint before the next draw.
		set_process(true)

	func _process(_delta: float) -> void:
		_follow_cursor()

	func _follow_cursor() -> void:
		var at := command._ground_under_mouse()
		var cam: Camera3D = command.game.view_camera()
		visible = not command.spectating and at.is_finite() and cam != null and not cam.is_position_behind(at)
		if not visible:
			return
		position = Vector3(at.x, 0, at.z)
		if message.is_empty():
			return
		var lo := Vector2.INF
		var hi := -Vector2.INF
		for offset in [Vector3(-3, 0, -3), Vector3(-3, 0, 3), Vector3(3, 0, -3), Vector3(3, 0, 3)]:
			var point := cam.unproject_position(at + offset)
			lo = lo.min(point)
			hi = hi.max(point)
		BaseWorth.ghost(command, lo, hi, message, "", {})

# Remove this patch and its main.gd branch when Facility.release() removes
# the H mesh and its landing spot. Helipad.mark() can reuse an existing H.
const HELIPAD_MARK := """
var _bf_pad_mark: Node3D

func _build_structure() -> void:
	var registry: Helipad = game.helipad
	var before := registry.pads.size() if registry != null else 0
	super._build_structure()
	if registry != null and registry.pads.size() > before:
		_bf_pad_mark = registry.pads[before]

func release() -> void:
	super.release()
	if not is_instance_valid(_bf_pad_mark):
		return
	var registry: Helipad = game.helipad
	var index := registry.pads.find(_bf_pad_mark)
	if index >= 0:
		registry.pads.remove_at(index)
		registry.spots.remove_at(index)
		_bf_pad_mark.queue_free()
"""
