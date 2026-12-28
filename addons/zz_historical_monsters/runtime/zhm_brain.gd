extends "res://addons/gs_npc_ai/runtime/gs_npc_ai_brain.gd"

## The mind of every monster: hunt what the senses committed to, use the special attack that suits the range.
## Extends the AI brain by path (a mounted pack's globals do not register). Server-authoritative; effects
## leave only through the host's methods.

const CHANNEL := "zhm.brain"
const Pose := preload("../view/zhm_pose.gd")
const Host := preload("../core/zhm_host.gd")
const Config := preload("../core/zhm_config.gd")
## gs-sim's mind of a monster, reached by name: every state's tick and test runs there.
const NATIVE := &"GSSimMonsterBrain"
## What an action does when it lands, in the native mind's order.
enum Effect { BITE, CLAW, MAUL, SWEEP, ROAR, SLAM }

var species: StringName = &""
var cfg: Dictionary = {}
var host: Object = null

var _cooldown: Dictionary = {}
## victim -> {stacks, until, next, dps}: the bleed a tiger put on somebody.
var _bleeds: Dictionary = {}
var _locked_dir: Vector3 = Vector3.FORWARD
var _locked_target: Vector3 = Vector3.ZERO
var _landed: bool = false
var _hit_victims: Dictionary = {}
var _claws: int = 0
var _vy: float = 0.0
## What a suite reads: how many of each special attack this monster has started.
var started: Dictionary = {}
var _by_id: Dictionary = {}
var _native: Object = null


func _npc_ready() -> void:
	species = StringName(tune_string(&"species", "trex"))
	var raw: Variant = npc.def.meta.get("cfg", {}) if npc != null and npc.def != null else {}
	cfg = raw if raw is Dictionary else {}
	_native = ClassDB.instantiate(NATIVE)
	_native.call(&"bind", self, cfg)
	super()
	var body := _body()
	if body != null and body.has_method(&"setup"):
		body.call(&"setup", species, cfg.get("body", {}), cfg.get("limbs", {}))
		if body.has_signal(&"limb_severed"):
			body.connect(&"limb_severed", _limb_lost)
	GSLog.debug(CHANNEL, "monster ready", {"species": String(species), "id": npc.instance_id})


func _build() -> void:
	machine = GSNpcAiMachine.new()
	initial_state = &"idle"

	_add(GSNpcAiState.make(&"idle", _on(&"tick_idle")).when(_on(&"has_prey"), &"hunt"))
	_add(GSNpcAiState.make(&"hunt", _on(&"tick_hunt")).when(_on(&"no_prey"), &"idle"))

	match Config.archetype(species):
		&"trex":
			_build_trex()
		&"tiger":
			_build_tiger()
		_:
			_build_bear()


## A method of the native mind, for the machine to call without passing through script.
func _on(method: StringName) -> Callable:
	return Callable(_native, method)


func _add(state: GSNpcAiState) -> GSNpcAiState:
	_by_id[state.id] = state
	machine.add(state)
	return state


func _action(id: StringName, anim: int, windup: float, recover: float, effect: Effect) -> void:
	var state := GSNpcAiState.make(id, _on(&"tick_action").bind(effect, windup))
	state.on_enter = _enter_action.bind(id, anim)
	state.on_exit = _exit_action
	state.after(windup + recover, &"hunt")
	_add(state)


func _build_trex() -> void:
	var sweep: Dictionary = cfg.get("tail_sweep", {})
	var roar: Dictionary = cfg.get("roar", {})
	var charge: Dictionary = cfg.get("charge", {})
	var bite: Dictionary = cfg.get("bite", {})
	_action(&"bite", Pose.Anim.BITE, _f(bite, "windup", 0.45), 0.5, Effect.BITE)
	_action(&"sweep", Pose.Anim.SWEEP, _f(sweep, "windup", 0.8), _f(sweep, "recover", 0.6), Effect.SWEEP)
	_action(&"roar", Pose.Anim.ROAR, _f(roar, "windup", 1.0), 1.0, Effect.ROAR)

	var wind := GSNpcAiState.make(&"charge_wind", _on(&"tick_wind"))
	wind.on_enter = _enter_charge_wind
	wind.after(_f(charge, "windup", 1.1), &"charge")
	_add(wind)
	var run := GSNpcAiState.make(&"charge", _on(&"tick_charge"))
	run.on_enter = _enter_charge
	run.on_exit = _exit_action
	run.after(_f(charge, "duration", 2.4), &"stagger")
	_add(run)
	var stagger := GSNpcAiState.make(&"stagger", _on(&"tick_halt_action").bind(Pose.Anim.STAGGER))
	stagger.on_exit = _exit_action
	stagger.after(_f(charge, "recover", 1.2), &"hunt")
	_add(stagger)

	var hunt: GSNpcAiState = _by_id[&"hunt"]
	# Priority is order: a sweep when somebody is close, a bite in reach, a charge or a roar across
	# a gap. A transition is tried in the order it was added.
	hunt.when(_on(&"can_sweep"), &"sweep")
	hunt.when(_on(&"can_bite").bind("bite"), &"bite")
	hunt.when(_on(&"can_charge"), &"charge_wind")
	hunt.when(_on(&"can_roar"), &"roar")


func _build_tiger() -> void:
	var claw: Dictionary = cfg.get("claw", {})
	var pounce: Dictionary = cfg.get("pounce", {})
	_action(&"claw", Pose.Anim.BITE, _f(claw, "windup", 0.25), 0.3, Effect.CLAW)

	var wind := GSNpcAiState.make(&"pounce_wind", _on(&"tick_wind"))
	wind.on_enter = _enter_pounce_wind
	wind.after(_f(pounce, "windup", 0.6), &"leap")
	_add(wind)
	var leap := GSNpcAiState.make(&"leap", _on(&"tick_leap"))
	leap.on_enter = _enter_leap
	leap.on_exit = _exit_action
	leap.after(3.0, &"land")
	_add(leap)
	var land := GSNpcAiState.make(&"land", _on(&"tick_halt_action").bind(Pose.Anim.LAND))
	land.on_exit = _exit_action
	land.after(_f(pounce, "recover", 0.7), &"hunt")
	_add(land)

	var hunt: GSNpcAiState = _by_id[&"hunt"]
	hunt.when(_on(&"can_bite").bind("claw"), &"claw")
	hunt.when(_on(&"can_pounce"), &"pounce_wind")


func _build_bear() -> void:
	var maul: Dictionary = cfg.get("maul", {})
	var slam: Dictionary = cfg.get("slam", {})
	var hits := int(_f(maul, "hits", 3.0))
	var gap := _f(maul, "gap", 0.45)
	var first := _f(maul, "windup", 0.3)
	# The combo is one state long enough for every swing; each swing lands on its own beat.
	_action(&"maul", Pose.Anim.MAUL, first + gap * float(hits - 1), 0.5, Effect.MAUL)
	_action(&"slam", Pose.Anim.SLAM, _f(slam, "windup", 0.95), _f(slam, "recover", 0.8), Effect.SLAM)

	var hunt: GSNpcAiState = _by_id[&"hunt"]
	hunt.when(_on(&"can_slam"), &"slam")
	hunt.when(_on(&"can_bite").bind("maul"), &"maul")


static func _f(d: Dictionary, key: String, fallback: float) -> float:
	var v: Variant = d.get(key, fallback)
	return float(v) if v is float or v is int else fallback


func _enter_action(_c: GSNpcAiContext, id: StringName, anim: int) -> void:
	_landed = false
	_hit_victims.clear()
	_native.call(&"begin")
	_set_action(anim)
	started[id] = int(started.get(id, 0)) + 1
	halt()
	_face_target()
	GSLog.debug(CHANNEL, "monster begins an attack", {"species": String(species), "attack": String(id), "npc": npc.instance_id})


func _exit_action(_c: GSNpcAiContext) -> void:
	_set_action(-1)


func _entered_at() -> float:
	return context.now - machine.elapsed(context.now)


func _enter_charge_wind(_c: GSNpcAiContext) -> void:
	started[&"charge"] = int(started.get(&"charge", 0)) + 1
	_cooldown[&"charge"] = context.now + _f(cfg.get("charge", {}), "cooldown", 13.0) + _f(cfg.get("charge", {}), "windup", 1.1)
	_set_action(Pose.Anim.CHARGE_WIND)
	halt()
	GSLog.debug(CHANNEL, "monster begins an attack", {"species": String(species), "attack": "charge", "npc": npc.instance_id})


func _enter_charge(_c: GSNpcAiContext) -> void:
	_hit_victims.clear()
	_locked_dir = _dir_to_target()
	_set_action(Pose.Anim.CHARGE)


func _enter_pounce_wind(_c: GSNpcAiContext) -> void:
	started[&"pounce"] = int(started.get(&"pounce", 0)) + 1
	_cooldown[&"pounce"] = context.now + _f(cfg.get("pounce", {}), "cooldown", 6.0)
	_set_action(Pose.Anim.POUNCE_WIND)
	halt()
	GSLog.debug(CHANNEL, "monster begins an attack", {"species": String(species), "attack": "pounce", "npc": npc.instance_id})


func _enter_leap(_c: GSNpcAiContext) -> void:
	var p: Dictionary = cfg.get("pounce", {})
	_hit_victims.clear()
	_landed = false
	var to := target_position(npc.position())
	_locked_target = to
	var flat := Vector3(to.x - npc.position().x, 0.0, to.z - npc.position().z)
	_locked_dir = flat.normalized() if flat.length() > 0.01 else -npc.node.global_transform.basis.z
	# Aim to land at the target at the leap's own speed: flight time is distance over speed, and
	# the vertical launch is what makes that flight take that long under gravity.
	var speed := _f(p, "speed", 17.0)
	var flight := maxf(flat.length() / speed, 0.25)
	_vy = 9.8 * flight * 0.5
	_set_action(Pose.Anim.LEAP)
	var b := _body()
	if b != null and b is CharacterBody3D:
		(b as CharacterBody3D).velocity.y = _vy


func _tick_leap(_c: GSNpcAiContext) -> void:
	_native.call(&"leap")


func _add_bleed(victim: StringName) -> void:
	_native.call(&"add_bleed", victim)


## Ticks every wound this monster opened, whatever its state: a bleed outlives the pounce.
func _tick_bleeds() -> void:
	_native.call(&"tick_bleeds")


func _body() -> Node:
	return npc.node if npc != null else null


func _scale(method: StringName) -> float:
	var b := _body()
	return float(b.call(method)) if b != null and b.has_method(method) else 1.0


## A limb was shot off. A head takes the monster with it; the director's own damage path does the dying, so
## the kill is scored like any other.
func _limb_lost(limb: StringName, info: Dictionary) -> void:
	var d: Dictionary = info.get("def", {})
	GSLog.info(CHANNEL, "monster loses a limb", {"species": String(species), "limb": String(limb), "npc": npc.instance_id})
	if bool(d.get("kills", false)) and npc.is_alive() and director != null and director.has_method(&"damage"):
		director.call(&"damage", npc.instance_id, npc.health + 1.0, &"decapitation")


func _set_action(anim: int) -> void:
	var b := _body()
	if b != null:
		b.set(&"action", anim)


func _dir_to_target() -> Vector3:
	var to := target_position(npc.position())
	var d := Vector3(to.x - npc.position().x, 0.0, to.z - npc.position().z)
	if d.length() < 0.01:
		return -(npc.node as Node3D).global_transform.basis.z
	return d.normalized()


func _face_target() -> void:
	var d := _dir_to_target()
	face(d)


func _impulse_to(at: Vector3, strength: float) -> Vector3:
	var d := Vector3(at.x - npc.position().x, 0.0, at.z - npc.position().z)
	return (d.normalized() if d.length() > 0.01 else Vector3.ZERO) * strength + Vector3.UP * strength * 0.3


func _host() -> Object:
	if host != null and is_instance_valid(host):
		return host
	if director != null and director.has_meta(&"zhm_host"):
		host = director.get_meta(&"zhm_host")
	else:
		host = Host.new(director)
		if director != null:
			director.set_meta(&"zhm_host", host)
	return host


## Every player within [param radius] of the monster (flat), nearest first; with [param cone] also
## in front of it by that dot-product floor.
func _targets_within(radius: float, cone: float = -2.0) -> Array:
	return _native.call(&"targets_within", radius, cone)


func _hit(victim: StringName, amount: float, kind: StringName, impulse: Vector3) -> void:
	_native.call(&"hit", victim, amount, kind, impulse)


func _status(victim: StringName, st: StringName, seconds: float) -> void:
	_native.call(&"afflict", victim, st, seconds)


func _npc_died(_by: StringName) -> void:
	_set_action(Pose.Anim.DEAD)
	_bleeds.clear()
	halt()


func describe() -> Dictionary:
	var out := super()
	out["species"] = String(species)
	out["state"] = String(machine.current()) if machine != null else "-"
	out["bleeding"] = _bleeds.size()
	out["started"] = started
	return out
