extends Node3D

const Tool = CommandLayer.Tool

# Only visual builders see this context. No live arena, supply, or helipad registry.
class VisualContext extends Node:
	var cfg
	var arena
	var helipad
	var trench: TrenchNet

class PitModel extends TankPit:
	func _build_collider() -> void:
		pass

var footprint_front := 0.0
var front_extent := 0.0
var _tint := ShaderMaterial.new()
var _xray := ShaderMaterial.new()
var _top := 0.0
var _layers: int

var posts := PackedVector3Array()

func _init() -> void:
	name = "BuildingGhost"
	process_mode = Node.PROCESS_MODE_DISABLED
	_tint.shader = load("res://shaders/stance_ghost.gdshader")
	_xray.shader = load("res://shaders/stance_ghost_xray.gdshader")
	_tint.next_pass = _xray

func build(command: Node, tool: int, api, in_trench := false, layout := PackedVector3Array()) -> void:
	var context := VisualContext.new()
	context.cfg = command.game.cfg
	context.trench = command.trench
	var stage := Node3D.new()
	stage.visible = false
	add_child(stage)
	var team: int = command.team
	match tool:
		Tool.DOCKS:
			stage.add_child(DocksVisual.MODEL.instantiate())
		Tool.SANDBAGS:
			posts = layout
			var bags = TrenchNet.PARAPET_SCRIPT.new()
			bags.progress = 1.0
			bags.setup(null, team, TrenchNet.PARAPET_SCRIPT.unpack(posts))
			stage.add_child(bags)
		Tool.SHAFT:
			var shaft := TunnelEntrance.new()
			shaft.trench = in_trench
			stage.add_child(shaft)
			shaft._build_meshes()
			for part in shaft.get_children():
				part.visible = part == shaft._above or part == shaft._lid_pivot
		_ when tool in CommandLayer.TUNNEL_FIXTURE_TOOLS:
			_fixture(stage, tool, team, in_trench)
		Tool.FOB, Tool.BUNKER_FORT:
			_base(stage, context, team, tool == Tool.BUNKER_FORT)
		Tool.TOWER:
			_tower(stage, team)
		Tool.TANKPIT:
			_pit(stage, context, command.game, team)
		Tool.RADAR:
			var scene := load(Vehicle.RADAR_SCENE) as PackedScene
			var truck := scene.instantiate() as Node3D
			truck.scale = Vector3.ONE * Vehicle.MODEL_SCALE[Vehicle.Kind.RADAR]
			truck.rotation.y = PI
			stage.add_child(truck)
		_:
			_facility(stage, context, team, CommandLayer.TOOL_FACILITY[tool])
	copy_stage(stage, command._ghost.layers)
	stage.free()
	context.free()
	if get_child_count() == 0:
		api.log_error("Building Ghost: no static meshes for tool %d, team %d" % [tool, team])

func copy_stage(stage: Node3D, layers: int) -> void:
	_layers = layers
	_copy_meshes(stage, Transform3D.IDENTITY)
	# The native reveal uses mesh-local Y and fades over the last 0.14 m.
	for material in [_tint, _xray]:
		material.set_shader_parameter("appear", 1.0)
		material.set_shader_parameter("height", _top + 0.2)

func place(at: Vector3, orientation: Basis, tone: Color) -> void:
	# Pull only the ghost toward the camera to separate coplanar surfaces.
	var toward_camera := get_viewport().get_camera_3d().global_basis.z.normalized()
	transform = Transform3D(orientation, at + toward_camera * 0.03)
	_tint.set_shader_parameter("tint", tone)
	_xray.set_shader_parameter("tint", tone)
	visible = true

func _ghost_instances(mesh: Mesh, source: MultiMesh = null) -> MultiMeshInstance3D:
	_top = maxf(_top, mesh.get_aabb().end.y)
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_custom_data = true
	batch.mesh = mesh
	var count := 1
	if source != null:
		count = source.visible_instance_count if source.visible_instance_count >= 0 else source.instance_count
	batch.instance_count = count
	for i in count:
		batch.set_instance_transform(i, source.get_instance_transform(i) if source != null else Transform3D.IDENTITY)
		# Both native passes read opacity from INSTANCE_CUSTOM.x.
		batch.set_instance_custom_data(i, Color.WHITE)
	var part := MultiMeshInstance3D.new()
	part.multimesh = batch
	return part

# Copy only static geometry and local transforms. Never modify shared mesh materials.
func _copy_meshes(parent: Node, pose: Transform3D) -> void:
	for child in parent.get_children():
		if child.is_queued_for_deletion() or child.name == &"ConstructionScaffold":
			continue
		var local := pose
		if child is Node3D:
			if not child.visible:
				continue
			local *= child.transform
		var part: MultiMeshInstance3D
		if child is MeshInstance3D and child.mesh != null:
			part = _ghost_instances(child.mesh)
		elif child is MultiMeshInstance3D and child.multimesh != null and child.multimesh.visible_instance_count != 0:
			part = _ghost_instances(child.multimesh.mesh, child.multimesh)
		if part != null:
			part.transform = local
			# Local +Z is the facing direction before the preview is rotated.
			front_extent = maxf(front_extent, (local * child.get_aabb()).end.z)
			part.layers = _layers
			part.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			part.material_override = _tint
			add_child(part)
		_copy_meshes(child, local)

# Build at the origin facing +X. No live tunnel network or fixture registration.
func _fixture(stage: Node3D, tool: int, team: int, in_trench: bool) -> void:
	var anchor := {"at": Vector3.ZERO, "dir": Vector3.RIGHT}
	match tool:
		Tool.DUMP:
			var dump := TunnelDump.new()
			dump.team = team
			dump.below = not in_trench
			dump._anchor = anchor
			stage.add_child(dump)
			dump._build_meshes()
		Tool.AID_POST, Tool.QUARTERS:
			var room = TunnelAidPost.new() if tool == Tool.AID_POST else TunnelQuarters.new()
			room._dir = Vector3.RIGHT
			room._along = Vector3.BACK
			stage.add_child(room)
			room._build_meshes()
		Tool.CHARGE:
			var block := TunnelCharge.new()
			block._anchor = anchor
			stage.add_child(block)
			block.raise()
		_:
			var fixture := TunnelTrap.new()
			fixture.kind = tool - Tool.TRAP_PUNJI
			fixture._across = Vector3.RIGHT
			fixture._along = Vector3.BACK
			stage.add_child(fixture)
			fixture._build()

func _facility(stage: Node3D, context: Node, team: int, kind: int) -> void:
	var facility := Facility.new()
	facility.game = context
	facility.team = team
	facility.kind = kind
	stage.add_child(facility)
	facility._build_structure()
	facility._end_growth()
	if kind != Facility.Kind.HELIPAD:
		footprint_front = facility._hull_at().z + facility.hull_size().z * 0.5

func _tower(stage: Node3D, team: int) -> void:
	if Engine.has_meta("community_lookout"):
		var f := Fob.new()
		f.team = team
		stage.add_child(f)
		f._structure = Node3D.new()
		f.add_child(f._structure)
		Engine.get_meta("community_lookout").structure(f)
	else:
		var tower := Tower.new()
		stage.add_child(tower)
		tower._load_model()

func _pit(stage: Node3D, context: Node, world: Node, team: int) -> void:
	var pit := PitModel.new()
	pit.game = context
	pit.team = team
	var dims := TankPit.dims_for(team, world)
	pit.mbt = dims.kind
	pit.bay_len = dims.bay_len
	pit.ramp_len = dims.ramp_len
	pit.depth = dims.depth
	pit.built = true
	stage.add_child(pit)
	footprint_front = TankPit.footprint(Vector3.ZERO, 0.0, dims).end.y + TankPit.BERM_T
	pit._build_pit()

func _base(stage: Node3D, context: Node, team: int, fort: bool) -> void:
	var f := Fob.new()
	f.game = context
	f.team = team
	f.post = fort
	stage.add_child(f)
	if fort:
		f.dug = FobBunker.new(f)
	elif HescoFob.on:
		f.hesco = HescoFob.new(f, false)
	f._build_structure()
	if f.hesco != null:
		# With no arena, raise() finishes the walls and skips collision registration.
		f.hesco.raise()
		HescoFob.live.erase(f.hesco)
	footprint_front = f.traffic_rect().size.y * 0.5
