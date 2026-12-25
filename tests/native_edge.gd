# Compare against an unextended BuildMask on open ground.
const Tool = CommandLayer.Tool

func probe():
	var c = g.command
	var b = c.build_mask
	var native = BuildMask.new()
	native.game = g
	native._alloc()
	c.build_mode = true
	for tool in [Tool.FOB, Tool.MINE, Tool.TANKPIT]:
		c.tool = tool
		b.tick(0.016)
		if b._mat.shader != native._mat.shader:
			return "Native shader replaced"
		if b._discs.size() != 1:
			return "Missing native cursor circle"
		var initial = b._discs[0]
		var radius = 54.0
		if tool == Tool.FOB:
			var pointer = b._pointer()
			if not b._stake_free() or b._cursor.is_finite() or not pointer.is_finite():
				return "Expected free FOB pointer entry"
			if initial != Vector3(pointer.x, pointer.y, radius):
				return "Free FOB native entry must sample 54 m"
		if initial.z != radius:
			return "Extra sampling margin"
		b._asked.fill(2)
		var view = Vector3(320.25, -0.75, radius)
		b._follow(view)
		b._publish_move()
		native._discs.clear()
		native._cells.clear()
		native._add_region(view)
		native._refresh_cand()
		if b._discs.size() != 1 or b._img.get_data() != native._cand:
			return "Native circle mismatch or old pixels retained"
		b.tick(0.04)
		if b._discs[0] != view:
			return "Moved before native interval"
		b.tick(0.07)
		if b._discs.size() != 1 or b._discs[0] == view:
			return "Cursor did not resume"
		if tool == Tool.FOB and b._discs[0] != initial:
			return "Free FOB did not restore its 54 m pointer circle"
		print("PROBE native edge ", tool, " cells ", native._cand.count(255))
	native.free()
	c.build_mode = false
	return await check_filter(b)

# Exercise every 2x2 pattern with a blank border. Odd scale places pixel centres
# exactly over sample centres, including isolated islands and one-cell gaps.
func check_filter(b):
	var shader := Shader.new()
	shader.code = """shader_type canvas_item;
uniform sampler2D mask : filter_linear, repeat_disable;
uniform float texel;
""" + b.FILTER + """
void fragment() { COLOR = vec4(vec3(bp_mask_at(UV)), 1.0); }
"""
	var viewport := SubViewport.new()
	viewport.size = Vector2i(144, 144)
	viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	add_child(viewport)
	var quad := ColorRect.new()
	quad.size = Vector2(viewport.size)
	var material := ShaderMaterial.new()
	material.shader = shader
	quad.material = material
	viewport.add_child(quad)
	var source := Image.create_empty(16, 16, false, Image.FORMAT_R8)
	for pattern in 16:
		var origin := Vector2i(pattern % 4, pattern / 4) * 4 + Vector2i.ONE
		for i in 4:
			if pattern & (1 << i):
				source.set_pixelv(origin + Vector2i(i % 2, i / 2), Color.WHITE)
	material.set_shader_parameter("mask", ImageTexture.create_from_image(source))
	material.set_shader_parameter("texel", 1.0 / 16)
	await wait_frames(4)
	var image := viewport.get_texture().get_image()
	viewport.queue_free()
	for y in 16:
		for x in 16:
			var value := image.get_pixel(x * 9 + 4, y * 9 + 4).r
			if (value >= 0.5) != (source.get_pixel(x, y).r >= 0.5):
				return "Filter changed sample %d,%d" % [x, y]
	return ""
