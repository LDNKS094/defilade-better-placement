extends CommandLayer

# The ghost and model share each native cell verdict for one refresh.
func _bf_grid_clear(cell: Vector2i) -> bool:
	return super._can_place(cell)
