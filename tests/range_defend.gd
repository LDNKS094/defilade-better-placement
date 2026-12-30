const Tool = CommandLayer.Tool
const DEFENSE_FIXTURE := &"bp_test_defend_campaign"
const DEFENSE_ACK := "user://p7-defend-setup"
const DEFENSE_ORDER := "user://p7-defend-order"
const DEFENSE_YAW := PI / 4.0

var _defend_api

func split_setup(api) -> bool:
	_defend_api = api
	api.register_battle_action("test_p7_defend_set", _defend_battle_set)
	return api.where() == "battle"

func _defend_set(world: Node, edge: Vector2, attacker: int) -> void:
	var campaign = world.get_meta(DEFENSE_FIXTURE, null) if world.has_meta(DEFENSE_FIXTURE) else null
	if campaign == null:
		campaign = Campaign.new()
		var sector := CampaignFront.Sector.new()
		campaign.front.sectors.append(sector)
		campaign.live = 0
		world.set_meta(DEFENSE_FIXTURE, campaign)
		var fixture: Node = campaign
		world.tree_exiting.connect(fixture.free, CONNECT_ONE_SHOT)
	campaign.snap["defend"] = {"attacker": attacker, "stage": PackedVector2Array([
		edge - Vector2(12, 0), edge - Vector2(8, 0), edge - Vector2(4, 0), edge])}

func _defend_battle_set(payload: Dictionary) -> void:
	var world: Node = _defend_api.get_game()
	_defend_set(world, payload.edge, payload.attacker)
	var file := FileAccess.open(DEFENSE_ACK + ".tmp", FileAccess.WRITE)
	file.store_var(CommandLayer.DEFEND_LINE.plane(world, world.command.team))
	file.close()
	if DirAccess.rename_absolute(DEFENSE_ACK + ".tmp", DEFENSE_ACK) != OK:
		push_error("P7 could not publish defense setup receipt")

func _defend_read(path: String):
	for frame in 600:
		if FileAccess.file_exists(path):
			var file := FileAccess.open(path, FileAccess.READ)
			return file.get_var()
		await wait_frames(1)
	return null

func _defend_install(edge: Vector2, attacker: int) -> bool:
	_defend_set(g, edge, attacker)
	if _defend_api.where() != "window":
		return true
	if FileAccess.file_exists(DEFENSE_ACK):
		DirAccess.remove_absolute(DEFENSE_ACK)
	if not _defend_api.in_battle("test_p7_defend_set", {"edge": edge, "attacker": attacker}):
		return false
	var reply = await _defend_read(DEFENSE_ACK)
	return reply == CommandLayer.DEFEND_LINE.plane(g, g.command.team)

func probe() -> String:
	for frame in 1500:
		if is_instance_valid(g.supply) and g.supply.fobs.size() >= 2:
			break
		await wait_frames(1)
	var c = g.command
	if not c._bf_free_rotation or not c.tool_available(Tool.TANKPIT):
		return "P7 requires free rotation and the PIT tool"
	c.tool = Tool.TANKPIT
	c.build_mode = true
	var bp = c._bf_placement
	var at := Vector3.INF
	for base: Fob in g.supply.fobs:
		if base.team != c.team:
			continue
		for radius in range(28, 128, 8):
			for step in 24:
				var delta := Vector2.RIGHT.rotated(step * TAU / 24) * radius
				c._test_ground = base.global_position + Vector3(delta.x, 0, delta.y)
				var point: Vector3 = c._area_at()
				if point.is_finite() and c._area_error(point) == "" and bp._pit.check_site(c, point, DEFENSE_YAW, bp._collision.solid_boxes) == "":
					at = point
					break
			if at.is_finite():
				break
	if not at.is_finite():
		return "P7 no legal 45-degree PIT control"
	c._test_ground = at
	g.look_at_ground(at)
	var edge := Vector2(at.x + 0.5, at.z)
	var other := 1 - int(c.team)
	if not await _defend_install(edge, other):
		return "P7 defense setup did not reach the battle process"
	var line = CommandLayer.DEFEND_LINE
	if line.plane(g, c.team) != PackedVector2Array([edge, Vector2.RIGHT]) or not line.plane(g, other).is_empty():
		return "P7 unexpected native origin, normal or team gate"
	if line.closed(g, Vector3(edge.x, 80, edge.y), c.team) or not line.closed(g, at, c.team):
		return "P7 line equality or closed side differs from native"
	var error := await _defend_range(c, at, -1, true)
	if error != "":
		return error
	error = await _defend_order(c, at, true)
	if error != "":
		return error
	c._test_ground = at
	var key: int = c.build_mask._key
	if not await _defend_install(edge, c.team) or not line.plane(g, c.team).is_empty() or not line.closed(g, at, other):
		return "P7 changing defender side did not deactivate this team's plane"
	error = await _defend_range(c, at, key, false)
	if error != "":
		return error
	error = await _defend_order(c, at, false)
	if error != "":
		return error
	error = await _defend_grid(c, edge)
	if error != "":
		return error
	return await _defend_hmg(c)

func _defend_range(c, centre: Vector3, previous_key: int, active: bool) -> String:
	var b = c.build_mask
	for frame in 800:
		await RenderingServer.frame_post_draw
		if (b._tool == Tool.TANKPIT and b._key != previous_key and b._pass.is_visible_in_tree()
				and b._fade > 0 and _range_uploaded(b) and (b._ranges.defense != null) == active):
			var origin: Vector2 = b._origin
			var center := Vector2i(((Vector2(centre.x,centre.z) - origin) / BuildMask.CELL_M).floor())
			var grid: Vector3 = b._mat.get_shader_parameter("bp_grid")
			var base: Texture2D = b._mat.get_shader_parameter("mask")
			var detail: Texture2D = b._mat.get_shader_parameter("bp_detail")
			if base == null or detail == null or grid.z <= 0:
				return "P7 missing complete PIT base/detail GPU upload"
			var ground := base.get_image()
			var half := detail.get_image()
			var compared := 0
			var closed := 0
			var open := 0
			for y in range(center.y-9,center.y+10):
				for x in range(center.x-9,center.x+10):
					var k: int = y*b._n+x
					if not b._cand[k]:
						continue
					var w := origin + (Vector2(x,y)+Vector2.ONE*0.5)*BuildMask.CELL_M
					var native := _defend_native_pit(c,w)
					var cell := (Vector2i(x,y)-Vector2i(grid.x,grid.y))*2+Vector2i.ONE
					if not Rect2i(Vector2i.ZERO,half.get_size()).has_point(cell):
						return "P7 complete details missed an in-window half point"
					var half_native := _defend_native_pit(c,w+Vector2.ONE)
					var shown := ground.get_pixel(x,y).r8 != 0
					var edge_shown := half.get_pixelv(cell).r8 != 0
					if b._asked[k] != (2 if native else 1) or shown != native or edge_shown != half_native:
						_defend_pit_edge_evidence(b, Vector2i(x,y), w, k)
						return "P7 PIT upload mismatch %s base=%s/%s half=%s/%s" % [w,shown,native,edge_shown,half_native]
					compared += 1
					closed += int(CommandLayer.DEFEND_LINE.closed(g,Vector3(w.x,0,w.y),c.team))
					open += int(native)
			print("PROBE P7 range active=",active," base/half=",compared," closed=",closed," legal=",open)
			if compared == 0 or (active and closed == 0) or (not active and closed != 0):
				return "P7 waited for completion without testing the expected half-plane"
			if not active and not _defend_native_pit(c,Vector2(centre.x,centre.z)):
				return "P7 removing the line did not recover the legal center"
			return ""
		await get_tree().process_frame
	return "P7 PIT range did not complete after defense change"


func _defend_pit_edge_evidence(b, pos: Vector2i, w: Vector2, k: int) -> void:
	var n: int = b._n
	var indices := [k,k+1,k+n,k+n+1]
	var corners := []
	for index: int in indices:
		corners.append([b._cand[index],b._asked[index],b._px[index]])
	var atlas = b._visible_atlas
	var point := pos*2+Vector2i.ONE
	var p := w+Vector2.ONE
	var at := Vector3(p.x,0,p.y)
	var code := -1
	var edge := -1
	var previous := -1
	var tile_state := "none"
	if atlas != null:
		var tile: Vector2i = pos / atlas.SIDE
		var offset: int = (pos.y % atlas.SIDE)*atlas.SIDE + pos.x % atlas.SIDE
		if atlas.edges.get(tile) is PackedByteArray:
			tile_state = "warm"
			previous = atlas.edges[tile][offset]
		elif atlas.partial_edges.has(tile):
			tile_state = "partial"
			previous = atlas.partial_edges[tile][offset]
		if atlas.detail != null:
			code = atlas.detail.foreground_pit_code(tile,point,atlas.SIDE)
		edge = int(atlas.edge_clear(b,point,0,0,tile))
	var plane := CommandLayer.DEFEND_LINE.plane(g,b._team)
	print("PROBE P7 half first mismatch plane=",plane," base=",w," half=",p,
			" closed=",CommandLayer.DEFEND_LINE.closed(g,at,b._team)," four=",corners,
			" near_edge=",b._detail._near_edge(b._px,k,n)," direct=",b._sampling._pit_clear(b,at),
			" snapshot=",code," edge_clear=",edge," tile=",tile_state," bits=",previous,
			" sampled=",b._detail._recent.get(point,null) if b._detail._recent.has(point) else null)

func _defend_native_pit(c, p: Vector2) -> bool:
	var at := Vector3(p.x,0,p.y)
	return c._area_error(at,TankPit._yaw_for(g,at,c.team)) in ["", "NOT ENOUGH SUPPLY"]

func _defend_order(c, at: Vector3, refused: bool) -> String:
	var bp = c._bf_placement
	var axis := Vector3(1,0,1).normalized()
	c.tool = Tool.TANKPIT
	c.build_mode = true
	c._test_ground = at
	if not bp._sync():
		return "P7 PIT selection was lost"
	bp._anchor = at
	bp._direction = axis
	c._pit_press = at
	c._pit_face = axis
	var expected: String = CommandLayer.DEFEND_LINE.WORD if refused else ""
	var verdict: String = c._area_error(at,DEFENSE_YAW)
	if verdict != expected:
		return "P7 oblique preflight got %s, expected %s" % [verdict,expected]
	var count: int = g.pits.size()
	var budget: float = c.budget()
	if FileAccess.file_exists(DEFENSE_ORDER):
		DirAccess.remove_absolute(DEFENSE_ORDER)
	bp._commit()
	var window: bool = _defend_api.where() == "window"
	if window:
		var report = await _defend_read(DEFENSE_ORDER)
		if not report is Dictionary or report.closed != refused:
			return "P7 missing authoritative PIT command receipt"
		if report.count != int(not refused) or (report.before == report.after) != refused:
			return "P7 battle command placement/charge differs: %s" % report
		for frame in 360:
			if g.pits.size() == count + int(not refused) and (float(c.budget()) == budget) == refused:
				break
			await wait_frames(1)
	if g.pits.size() != count + int(not refused) or (float(c.budget()) == budget) != refused:
		return "P7 PIT command placement/charge differs in the active window"
	print("PROBE P7 PIT refused=",refused," placed=",g.pits.size()-count," charged=",budget-c.budget()," split=",window)
	return ""

func _defend_grid(c, edge: Vector2) -> String:
	var shore: Vector2i = g.trench.cell_of(Vector3(-381.4,0,182.6))
	for tool: int in [Tool.MINE,Tool.CWALL]:
		if not c.tool_available(tool):
			return "P7 surface model tool unavailable: %d" % tool
		c.tool = tool
		var examples := {}
		for y in range(shore.y-16,shore.y+17):
			for x in range(shore.x-16,shore.x+17):
				var cell := Vector2i(x,y)
				var w: Vector3 = c.trench.centre_of(cell)
				var wet := OasisPool.by(w,TrenchNet.CELL*0.5+0.3)
				var hall: bool = c.trench.hall_shut(w,TrenchNet.CELL*0.5)
				var expected: bool = c._can_place(cell)
				var kind := "dry" if expected and not wet else ("water" if wet and not expected else ("hall" if hall and not expected else ""))
				if kind == "" or examples.has(kind):
					continue
				var error := _defend_model_cell(c,cell,expected)
				if error != "":
					return error
				examples[kind] = cell

		if not examples.has("hall"):
			for mountain: HollowMountain in HollowMountain.live:
				var mid: Vector2 = mountain.mid
				var middle: Vector2i = c.trench.cell_of(Vector3(mid.x,0,mid.y))
				for y in range(middle.y-18,middle.y+19):
					if examples.has("hall"):
						break
					for x in range(middle.x-18,middle.x+19):
						var cell := Vector2i(x,y)
						var w: Vector3 = c.trench.centre_of(cell)
						if c.trench.hall_shut(w,TrenchNet.CELL*0.5) and not OasisPool.by(w,TrenchNet.CELL*0.5+0.3) and not c._can_place(cell):
							var check := _defend_model_cell(c,cell,false)
							if check != "":
								return check
							examples["hall"] = cell
							break
				if examples.has("hall"):
					break
		if not examples.has("dry") or not examples.has("water"):
			return "P7 missing legal dry or rejected wet grid witness: %s" % examples
		var dry: Vector2i = examples.dry
		var point: Vector3 = c.trench.centre_of(dry)
		_defend_set(g,Vector2(point.x+0.25,point.z),1-int(c.team))
		var error := _defend_model_cell(c,dry,false)
		_defend_set(g,edge,c.team)
		if error != "":
			return error
		print("PROBE P7 grid tool=",tool," dry/wet/hall=",examples," hollow_mountains=",HollowMountain.live.size())
	return ""

func _defend_model_cell(c, cell: Vector2i, expected: bool) -> String:
	if c._can_place(cell) != expected:
		return "P7 surface control did not give the expected native result"
	c._bf_grid_checks = {}
	var actual: bool = c._can_place(cell)
	var memo: bool = c._bf_grid_checks.size() == 1
	var repeated: bool = c._can_place(cell)
	c._bf_grid_checks = null
	if actual != expected or repeated != expected or not memo:
		return "P7 model/native or per-refresh memo differs for tool %d at %s" % [c.tool,cell]
	return ""

func _defend_hmg(c) -> String:
	if not c.tool_available(Tool.HMG) or not Terraces.on or Terraces.cur == null:
		print("PROBE P7 HMG high ground unavailable on this map")
		return ""
	var centre := Vector3.INF
	for top in Terraces.cur.terraces:
		var bounds: Rect2 = top.bounds
		var pos := bounds.get_center()
		for dz in range(-12,13,4):
			for dx in range(-12,13,4):
				var w := Vector3(pos.x+dx,0,pos.y+dz)
				if maxf(absf(w.x),absf(w.z)) < g.arena.half-30.0 and SupplyNet.ground_y(w) > 0:
					centre = w
					break
			if centre.is_finite():
				break
		if centre.is_finite():
			break
	if not centre.is_finite():
		print("PROBE P7 HMG no accessible high-ground witness")
		return ""
	c.tool = Tool.HMG
	c.build_mode = true
	c._test_ground = centre
	g.look_at_ground(centre)
	var b = c.build_mask
	for frame in 800:
		await RenderingServer.frame_post_draw
		if b._tool != Tool.HMG or not b._pass.is_visible_in_tree() or b._fade <= 0 or not _range_uploaded(b):
			await get_tree().process_frame
			continue
		var texture: Texture2D = b._mat.get_shader_parameter("mask")
		if texture == null:
			return "P7 HMG has no base upload"
		var image := texture.get_image()
		var origin: Vector2 = b._origin
		var center := Vector2i(((Vector2(centre.x,centre.z)-origin)/BuildMask.CELL_M).floor())
		var legal := 0
		var checked := 0
		for y in range(center.y-10,center.y+11):
			for x in range(center.x-10,center.x+11):
				var k: int = y*b._n+x
				var pos := origin+(Vector2(x,y)+Vector2.ONE*0.5)*BuildMask.CELL_M
				var at := Vector3(pos.x,0,pos.y)
				if not b._cand[k] or SupplyNet.ground_y(at) <= 0:
					continue
				var site: Dictionary = c.trench.nest_lip(at,c.team)
				var cell: Vector2i = c.trench.cell_of(at)
				var expected: bool = (c._can_place(cell) and c._open_nest_ok(cell)) if site.is_empty() else (site.ok and not CommandLayer.DEFEND_LINE.closed(g,site.at,c.team))
				var shown := image.get_pixel(x,y).r8 > 0
				if shown != expected or b._asked[k] != (2 if expected else 1):
					return "P7 HMG high-ground mismatch at %s range=%s native=%s" % [at,shown,expected]
				checked += 1
				legal += int(expected)
		print("PROBE P7 HMG high-ground centre=",centre," checked=",checked," legal=",legal)
		return "" if checked > 0 else "P7 HMG complete range had no high-ground samples"
	return "P7 HMG high-ground upload did not settle"
