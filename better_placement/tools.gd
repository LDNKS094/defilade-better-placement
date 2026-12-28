extends RefCounted

const Tool = CommandLayer.Tool

static func facility_kind(tool: int) -> int:
	if tool < 0 or tool >= CommandLayer.TOOL_FACILITY.size():
		return -1
	return CommandLayer.TOOL_FACILITY[tool]

const SPLIT_FACILITY_TOOLS := [Tool.BARRACKS, Tool.FACTORY, Tool.RESEARCH, Tool.HELIPAD, Tool.MEDIC_TENT, Tool.SILO]

static func split_facility_tool(kind: int) -> int:
	for tool: int in SPLIT_FACILITY_TOOLS:
		if facility_kind(tool) == kind:
			return tool
	return -1

static func is_base(tool: int) -> bool:
	return tool in [Tool.FOB, Tool.BUNKER_FORT]

static func rotates(tool: int) -> bool:
	if is_base(tool) or tool in [Tool.OUTPOST, Tool.TANKPIT, Tool.TOWER, Tool.RADAR]:
		return true
	return tool != Tool.DOCKS and facility_kind(tool) >= 0

static func uses_site(tool: int) -> bool:
	return tool in [Tool.DOCKS, Tool.SANDBAGS, Tool.SHAFT] or tool in CommandLayer.TUNNEL_FIXTURE_TOOLS

static func uses_line(tool: int) -> bool:
	return tool in [Tool.CWALL, Tool.MINE, Tool.TRENCH, Tool.WIRE, Tool.TANKTRAP, Tool.NETTING]

static func cursor_range(tool: int) -> bool:
	return (tool != Tool.FOB and facility_kind(tool) < 0
			and (rotates(tool) or tool in [Tool.HMG, Tool.HESCO] or (uses_line(tool) and tool != Tool.NETTING)))
