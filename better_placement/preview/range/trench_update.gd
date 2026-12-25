extends RefCounted

# One visible FOB refresh. A newly dug span can only exclude ordinary ground.
# Only previously sampled points qualify. Zero asks for a complete placement test.
var cells := {}
var edges := {}
var _half: float

func _init(main: bool) -> void:
	_half = Fob.foot_half(main)

func answer(game, p: Vector2, old: int) -> int:
	if not old:
		return 0
	if FobHouse.enabled and FobHouse.site_of(game, Vector3(p.x, 0, p.y)) != null:
		return 0
	if old == 1:
		return 1
	return 1 if game.supply._on_trench(Rect2(p - Vector2.ONE * _half, Vector2.ONE * (2.0 * _half))) else 2
