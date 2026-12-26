extends RefCounted


var _pending_card := Callable()
var _card_queued := false


func draw(canvas: Control, net: SupplyNet, f: Fob, candidate: Dictionary,
		anchor: Rect2, refusal: String) -> void:
	var path: PackedVector3Array = candidate.get("path", PackedVector3Array())
	var figures := {}
	if refusal.is_empty() and path.size() < 2:
		refusal = "INVALID ROUTE"
	if refusal.is_empty():
		var metres := 0.0
		for i in range(1, path.size()):
			metres += path[i - 1].distance_to(path[i])
		# Replace the haul factor before vanilla rounds cargo and the town bonus.
		var cargo := roundf(net.delivery_base(f) / net.haul_k(f) * SupplyNet.haul_k_at(metres))
		var load := cargo + roundf(cargo * (net.town_mul(f.team) - 1.0))
		figures = BaseWorth._of(metres, load)

	# Vanilla may add a Control. Keep only the latest request until layout is safe.
	_pending_card = _show_card.bind(canvas, net.game.command, anchor, refusal, figures)
	if not _card_queued:
		_card_queued = true
		_flush_card.call_deferred()


func clear() -> void:
	_pending_card = Callable()


func _flush_card() -> void:
	var card := _pending_card
	clear()
	_card_queued = false
	if card.is_valid():
		card.call()


func _show_card(canvas: Control, command: Node, anchor: Rect2, refusal: String, figures: Dictionary) -> void:
	if is_instance_valid(canvas) and canvas.is_visible_in_tree() and is_instance_valid(command):
		BaseWorth.ghost(command, anchor.position, anchor.end, refusal, "", figures)
