extends RefCounted

const FACING_STATE := """
var _bf_direction := Vector3.BACK

func _bf_begin_setup() -> void:
	rotation.y = atan2(_bf_direction.x, _bf_direction.z)

# In four-way games the native box already handles physics, navigation and cover.
func _bf_add_solid(at: Vector3, turn: Basis, size: Vector3, step: float,
		opts: Dictionary, add: Callable = Callable()) -> Array[int]:
	# A restored map can support oblique buildings with free placement disabled.
	var oblique := not is_zero_approx(turn.z.x) and not is_zero_approx(turn.z.z)
	if game.command._bf_free_rotation or oblique:
		return game.map._bf_solid(game.arena, at, turn, size, step, opts, null, add)
	if absf(turn.z.x) > 0.5:
		size = Vector3(size.z, size.y, size.x)
	var id: int = add.call(game.arena, at, size, opts) if add.is_valid() else game.arena.add_box(at, size, null, opts)
	var ids: Array[int] = []
	if id >= 0:
		ids.append(id)
	return ids
"""

const FACILITY_SETUP := """
func setup(world: Node, supply: Node, side: int, category: int, location: Vector3) -> void:
	_bf_begin_setup()
	super.setup(world, supply, side, category, location)

func _register_boxes() -> void:
	if kind in [Kind.DOCKS, Kind.HELIPAD]:
		super._register_boxes()
		return
	var hull: Vector3 = _hull()
	_bf_register_solid(_hull_at(), hull)
	for visual in [_factory_visual, _research_visual, _silo_visual]:
		if visual is KitVisual:
			_bf_register_kit(visual)
	if not old_shed_evict:
		_evict_all()

func _bf_register_kit(visual: KitVisual) -> void:
	var style_name := String(KitVisual.STYLES[visual.style])
	for solid: Dictionary in visual.lay.get("solids", []):
		var style := String(solid.get("style", ""))
		if solid.get("name", "") == "hangar" or (not style.is_empty() and style != style_name):
			continue
		var dimensions := Vector3(solid.size[0], solid.size[1], solid.size[2])
		if minf(dimensions.x, dimensions.z) < 0.8:
			continue
		_bf_register_solid(Vector3(solid.pos[0], 0.0, solid.pos[2]), dimensions)

func _bf_register_solid(offset: Vector3, dimensions: Vector3) -> void:
	var ids := _bf_add_solid(to_global(offset), global_basis, dimensions, 0.6,
			{"walk": true, "slots": true, "dress": false, "fixed": true})
	for id in ids:
		var box: Dictionary = game.arena.boxes[id]
		box.hp = 1
		box.facility = true
		_boxes.append(box)
		if old_shed_evict:
			_evict(box.size, box.center)
"""

const FACTORY_EXIT := """
var _bf_lane_test: Callable

func _bf_on_lane(obstacle: Rect2, lane: Rect2) -> bool:
	return _bf_lane_test.call(self, obstacle, lane)

var _bf_register: Callable

func vehicle_exit_point() -> Vector3:
	var point := super.vehicle_exit_point()
	var local_exit := Vector3(DOOR_X, 0.0, FAC_D * 0.5 + 7.5)
	if point.is_equal_approx(global_position + local_exit):
		return to_global(local_exit)
	return point

func register_departure(unit: Vehicle) -> void:
	super.register_departure(unit)
	if _bf_register.is_valid():
		_bf_register.call(self, unit)
	else:
		push_error("Better Placement: departure handler unavailable on " + str(name))
"""

const VEHICLE_EXIT := """
func _bf_align(gate: Facility) -> void:
	var forward := gate.global_basis.z.normalized()
	global_rotation.y = atan2(-forward.x, -forward.z)
	var offset := _factory_after_own - _factory_exit
	var own_order := _factory_after == _factory_after_own
	_factory_after_own = _factory_exit + gate.global_basis * offset
	if own_order:
		_factory_after = _factory_after_own
	# Project the native door plane onto the new travel axis.
	_factory_floor_z += gate.global_position.dot(forward) - gate.global_position.z

func _factory_lane_blocker() -> Vehicle:
	var forward := -global_basis.z.normalized()
	var right := Vector3.UP.cross(forward)
	for other: Vehicle in game.vehicles:
		if not is_instance_valid(other) or other == self or other.heli != null:
			continue
		var gap := other.global_position - global_position
		var along := gap.dot(forward)
		if along > 0.0 and along < (HULL[kind].z + HULL[other.kind].z) * 0.5 + 1.0:
			if absf(gap.dot(right)) < (HULL[kind].x + HULL[other.kind].x) * 0.5 + 0.3:
				return other
	return null

func _step_factory_departure(delta: float) -> void:
	if _factory_ghost != Vector3.INF:
		super._step_factory_departure(delta)
		return
	var gate := _factory_gate.get_ref() as Facility if _factory_gate != null else null
	var forward := -global_basis.z.normalized()
	var can_move := not tracks_dead
	if gate != null and is_instance_valid(gate._door):
		can_move = can_move and gate._door_t >= 0.97
	if can_move and game != null:
		var ahead := _factory_lane_blocker()
		if ahead != null:
			if not factory_ghost():
				can_move = false
			elif not ahead.dead:
				_factory_wait += delta
				can_move = _factory_wait >= FACTORY_LANE_PATIENCE
	if can_move and map != null and not factory_ghost():
		var nose: Vector3 = global_position + forward * (HULL[kind].z * 0.5 + 0.5)
		if nose.dot(forward) > _factory_floor_z + 1.4:
			can_move = map.covers(nose) and not map.is_solid_world(nose)
	if not can_move:
		_speed = 0.0
		velocity = Vector3.ZERO
		return
	_speed = move_toward(_speed, minf(TOP_SPEED[kind], 2.8), ACCEL[kind] * delta)
	var before := global_position
	var remaining := maxf(0.0, (_factory_exit - before).dot(forward))
	var travel := minf(remaining, _speed * delta)
	var next_position := before + forward * travel
	var outside := next_position.dot(forward) - _factory_floor_z
	ride_y = _factory_base_y + lerpf(_factory_sill, 0.0, clampf(outside / 4.3, 0.0, 1.0))
	next_position.y = ride_y
	global_position = next_position
	velocity = forward * (travel / maxf(delta, 0.0001))
	if outside > 0.0:
		_lay_tracks(before)
	if remaining > travel + 0.001:
		return
	if factory_ghost() and not _factory_clear_here():
		_factory_ghost = _factory_clear_spot()
		if _factory_ghost != Vector3.INF:
			return
	_end_factory_departure(true)
"""

const BARRACKS_EXIT := """
func spawn_point() -> Vector3:
	return to_global(Vector3(0, 0, _hull_at().z + _hull().z * 0.5 + 1.0))

func tick(delta: float) -> void:
	var first: int = game.soldiers.size()
	super.tick(delta)
	if rally != Vector3.INF or first == game.soldiers.size():
		return
	var destination := spawn_point() + global_basis.z * 4.0
	for i in range(first, game.soldiers.size()):
		var unit: Soldier = game.soldiers[i]
		if unit.team != team or unit.dead:
			continue
		var brain := unit.brain as SoldierBrain
		if is_instance_valid(brain) and not brain.has_order():
			brain.take_order(destination, null, 0.0)
"""
