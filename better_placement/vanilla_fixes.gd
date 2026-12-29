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

# Use the terrace under each fragment. Snapping the fragment itself to the
# nearest storey also accepts roofs and stripes across tall walls.
class RampMask:
	const UNIFORMS := """
uniform sampler2D bp_levels : filter_nearest, repeat_disable;
uniform sampler2D bp_heights : filter_linear, repeat_disable;
uniform vec3 bp_height_map;
"""
	const NATIVE_LIFT := "float lift = storey > 0.0 ? clamp(floor(world.y / storey + 0.5), 0.0, 2.0) * storey : 0.0;"
	const HEIGHT := """
	float lift = 0.0;
	vec2 terrain_uv = (world.xz - bp_height_map.xy) / bp_height_map.z;
	if (storey > 0.0 && all(greaterThanEqual(terrain_uv, vec2(0.0))) && all(lessThan(terrain_uv, vec2(1.0)))) {
		int flags = int(round(textureLod(bp_levels, terrain_uv, 0.0).r * 255.0));
		lift = float(flags & %d) * storey;
		if ((flags & %d) != 0) {
			lift = textureLod(bp_heights, terrain_uv, 0.0).r;
		}
	}
	"""

	static func apply(material: ShaderMaterial, shader: Shader, code: String) -> void:
		var ts := Terraces.cur
		if not Terraces.on or ts == null or ts._px == 0:
			shader.code = code
			material.shader = shader
			return
		var levels := Image.create_from_data(ts._px, ts._px, false, Image.FORMAT_R8, ts._r)
		var heights := Image.create_empty(ts._px, ts._px, false, Image.FORMAT_RH)
		for ramp in ts.ramps:
			var span := maxf(ramp.hw, ramp.hw_foot) + absf(ramp.shear) * maxf(absf(ramp.lip_v_min), ramp.run_perp)
			var start: Vector2 = ramp.head + ramp.n_out * ramp.lip_v_min
			var end: Vector2 = ramp.head + ramp.n_out * ramp.run_perp
			var pad := ramp.t_ch.abs() * span + Vector2.ONE * (2.0 * TerraceSet.CELL)
			var lo := Vector2i(((start.min(end) - pad - ts._lo) / TerraceSet.CELL).floor()).max(Vector2i.ZERO)
			var hi := Vector2i(((start.max(end) + pad - ts._lo) / TerraceSet.CELL).ceil()).min(Vector2i.ONE * ts._px)
			for y in range(lo.y, hi.y):
				for x in range(lo.x, hi.x):
					var p := ts._lo + Vector2(x + 0.5, y + 0.5) * TerraceSet.CELL
					# Include the neighbours read by bilinear filtering at the ramp lip.
					heights.set_pixel(x, y, Color(ts.y_at(p), 0, 0))
		shader.code = code.replace("void fragment() {", UNIFORMS + "void fragment() {").replace(NATIVE_LIFT, HEIGHT % [TerraceSet.B_LEVEL, TerraceSet.B_RAMP])
		material.shader = shader
		material.set_shader_parameter("bp_levels", ImageTexture.create_from_image(levels))
		material.set_shader_parameter("bp_heights", ImageTexture.create_from_image(heights))
		material.set_shader_parameter("bp_height_map", Vector3(ts._lo.x, ts._lo.y, ts._px * TerraceSet.CELL))
