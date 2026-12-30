# Check after frame_post_draw. A finished walk can still have an upload queued.
func _range_uploaded(b) -> bool:
	return not b._walking and not b._dirty and not RenderingServer.frame_pre_draw.is_connected(b._publish_move) and (b._detail == null or not b._detail.waiting)
