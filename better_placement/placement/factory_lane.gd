extends RefCounted

# BuildMask throttles key checks. Keep its native sampling budget.
const MASK := """
func _key_now() -> int:
	var key := super._key_now()
	if _tool == CommandLayer.Tool.FACTORY and command._bf_has_anchor():
		return hash([key, command._bf_placement._axis(Vector3.ZERO)])
	return key
"""

# Keep Facility's subdivision and clearance rules in lane-local coordinates.
class RiverSamples extends WaterNet:
	var source: WaterNet
	var transform_xz: Transform2D

	func edge_at(point: Vector2) -> float:
		return source.edge_at(transform_xz * point)

var samples := RiverSamples.new()
var turn: Transform2D

# Only expose a pending turn during local queries and the synchronous commit.
# A nested ground_error inside commit shares the outer scope.
func begin(command: CommandLayer) -> bool:
	if command.tool != CommandLayer.Tool.FACTORY or not command._bf_has_anchor():
		return false
	var game = command.game
	if game.has_meta("bp_factory_lane"):
		return false
	var axis: Vector3 = command._bf_placement._axis(Vector3.ZERO)
	if axis == Vector3.BACK:
		return false
	turn = rotation_xz(axis)
	game.set_meta("bp_factory_lane", self)
	return true

static func rotation_xz(axis: Vector3) -> Transform2D:
	return Transform2D(Vector2(axis.z, -axis.x), Vector2(axis.x, axis.z), Vector2.ZERO)

static func around(at: Vector3, rotation: Transform2D) -> Transform2D:
	var centre := Vector2(at.x, at.z)
	rotation.origin = centre - rotation * centre
	return rotation

func corner(at: Vector3, point: Vector3) -> Vector3:
	var p := around(at, turn) * Vector2(point.x, point.z)
	return Vector3(p.x, point.y, p.y)

func river(at: Vector3, water: WaterNet, lane: Rect2, keep: float) -> String:
	samples.source = water
	samples.transform_xz = around(at, turn)
	var why := Facility.ground_water_error(samples, lane, keep)
	samples.source = null
	return why

func overlaps(at: Vector3, lane: Rect2, obstacle: Rect2) -> bool:
	return intersects(around(at, turn), lane, obstacle)

static func existing(factory: Facility, obstacle: Rect2, lane: Rect2) -> bool:
	return intersects(around(factory.global_position, rotation_xz(factory.global_basis.z)), lane, obstacle)

# Separating axes of the rotated door lane and the native world rectangle.
static func intersects(frame: Transform2D, lane: Rect2, obstacle: Rect2) -> bool:
	var delta := obstacle.get_center() - frame * lane.get_center()
	for axis: Vector2 in [Vector2.RIGHT, Vector2.DOWN, frame.x, frame.y]:
		var extent := obstacle.size.dot(axis.abs()) + lane.size.dot(Vector2(axis.dot(frame.x), axis.dot(frame.y)).abs())
		if 2.0 * absf(delta.dot(axis)) >= extent:
			return false
	return true
