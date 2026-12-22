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
var geometry: GDScript

func _init(collision: GDScript) -> void:
	geometry = collision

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
	turn = geometry.rotation_xz(axis)
	game.set_meta("bp_factory_lane", self)
	return true

func corner(at: Vector3, point: Vector3) -> Vector3:
	var p: Vector2 = geometry.around(at, turn) * Vector2(point.x, point.z)
	return Vector3(p.x, point.y, p.y)

func river(at: Vector3, water: WaterNet, lane: Rect2, keep: float) -> String:
	samples.source = water
	samples.transform_xz = geometry.around(at, turn)
	var why := Facility.ground_water_error(samples, lane, keep)
	samples.source = null
	return why

func overlaps(at: Vector3, lane: Rect2, obstacle: Rect2) -> bool:
	return geometry.intersects(geometry.around(at, turn), lane, obstacle)
