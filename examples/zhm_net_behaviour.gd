extends GSNetBehaviour

## The suite's stand-in for a host's net behaviour, the only file here that names gs-net: the pack ships
## [ZhmNetSync] as data and a host writes this much. Server pulls each tick; a client builds the mirror from the
## first snapshot and applies every later one.

var npc: GSNpcInstance = null
var body: Node = null
## Where a client puts the bodies it builds.
var world: Node = null

var net_x: float = 0.0
var net_y: float = 0.0
var net_z: float = 0.0
var net_yaw: int = 0
var net_health: int = 0
var net_state: int = 0
var net_species: int = 0
var net_action: int = 0
var net_variant: int = 0
var net_limbs: int = 0


@warning_ignore("native_method_override")
func _register_net_vars() -> void:
	for spec in ZhmNetSync.specs():
		var field: GSNetVar = replicate(spec["property"], GSNetVar.Type[spec["type"]])
		if int(spec["bits"]) > 0:
			field.bits(int(spec["bits"]))
		if bool(spec["interpolated"]):
			field.interpolated()


@warning_ignore("native_method_override")
func _net_simulate(_tick: int, _delta: float) -> void:
	if identity != null and identity.is_authoritative:
		ZhmNetSync.pull(npc, body, self)


@warning_ignore("native_method_override")
func _net_state_applied(_tick: int) -> void:
	call(&"_draw")


@warning_ignore("native_method_override")
func _net_interpolated(_tick: int) -> void:
	call(&"_draw")


@warning_ignore("native_method_override")
func _draw() -> void:
	if identity != null and identity.is_authoritative:
		return
	if body == null:
		body = ZhmNetSync.make_mirror(net_species)
		if body == null:
			return
		world.add_child(body)
	ZhmNetSync.apply(body, self)
