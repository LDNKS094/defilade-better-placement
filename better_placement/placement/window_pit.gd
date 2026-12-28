# Appended to the split window command only.
func _pit_motion() -> void:
	if not (_bf_window_preview and tool == Tool.TANKPIT and _bf_has_anchor()):
		super._pit_motion()

func _pit_yaw() -> float:
	if _bf_window_preview and tool == Tool.TANKPIT and _bf_has_anchor() and _pit_face != Vector3.ZERO:
		return atan2(_pit_face.x, _pit_face.z)
	return super._pit_yaw()

func _area_error(at: Vector3, pit_yaw := INF, bk_flip := -1) -> String:
	if (_bf_window_preview and tool == Tool.TANKPIT and _bf_free_rotation and _bf_has_anchor()
			and is_finite(pit_yaw) and not is_zero_approx(sin(pit_yaw)) and not is_zero_approx(cos(pit_yaw))):
		return _bf_placement._pit.check_site(self, at, pit_yaw, _bf_placement._collision.solid_boxes)
	return super._area_error(at, pit_yaw, bk_flip)
