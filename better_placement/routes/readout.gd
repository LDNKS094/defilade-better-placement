extends RefCounted


func draw(canvas: Control, net: SupplyNet, f: Fob, candidate: Dictionary, cursor: Vector2) -> void:
	var path: PackedVector3Array = candidate.get("path", PackedVector3Array())
	var refusal := ""
	var figures := {}
	if path.size() < 2:
		refusal = "INVALID ROUTE"
	else:
		var metres := 0.0
		for i in range(1, path.size()):
			metres += path[i - 1].distance_to(path[i])
		# Replace the haul factor before vanilla rounds cargo and the town bonus.
		var cargo := roundf(net.delivery_base(f) / net.haul_k(f) * SupplyNet.haul_k_at(metres))
		var load := cargo + roundf(cargo * (net.town_mul(f.team) - 1.0))
		figures = BaseWorth._of(metres, load)

	# The vanilla card can add a Control and change its layout.
	_show_card.call_deferred(canvas, net.game.command, cursor, refusal, figures)


func _show_card(canvas: Control, command: Node, cursor: Vector2, refusal: String, figures: Dictionary) -> void:
	if is_instance_valid(canvas) and canvas.is_visible_in_tree():
		BaseWorth.ghost(command, cursor, cursor, refusal, "", figures)
