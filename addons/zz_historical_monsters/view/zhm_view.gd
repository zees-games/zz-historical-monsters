extends Node3D

## Draws one monster: loads its skinned model and poses the skeleton from [member anim].
## Under the headless display driver [method _process] does nothing (a server never renders); a suite
## or screenshot calls [method step] by hand. No `class_name`: a mounted pack's globals do not register.

const Pose := preload("zhm_pose.gd")
const Config := preload("../core/zhm_config.gd")
## gs-sim's native pose, reached by name: this pack runs without gs-sim, on the script pose.
const NATIVE_POSE := &"GSSimCreaturePose"
## The archetypes the native pose knows, in its own order.
const NATIVE_ARCHETYPES: Array[StringName] = [&"trex", &"tiger", &"bear"]

## Which monster: `trex`, `tiger` or `bear`. Set before the node enters the tree.
var species: StringName = &"trex"
## The model, relative to the addon's root: `monsters/<species>.glb` by default.
var model_path: String = ""
## What it looks like it is doing, a [enum ZhmPose.Anim] value.
var anim: int = Pose.Anim.IDLE:
	set(value):
		if value != anim:
			anim = value
			_anim_t = 0.0
## Which side of a combo, for clips that alternate.
var variant: int = 0
## Horizontal speed, m/s, for the gait.
var speed: float = 0.0
## Set by a suite or a screenshot that steps the view itself.
var manual: bool = false
## Seconds since the clip began. Reset when [member anim] changes.
var _anim_t: float = 0.0

var skeleton: Skeleton3D = null
var _model: Node = null
var _pivot: Node3D = null
var _bones: Dictionary = {}
var _order: Array[int] = []
var _rest_local: Array[Transform3D] = []
var _rest_global_basis: Array[Basis] = []
var _phase: float = 0.0
var _clock: float = 0.0
var _body_height: float = 2.0
var _body_length: float = 3.0
var _dead_fall: float = 0.0
## The native pose bound to [member skeleton], or null for the script one.
var _native: Object = null


func _ready() -> void:
	_pivot = Node3D.new()
	_pivot.name = "Pivot"
	add_child(_pivot)

	var path := model_path if model_path != "" else _default_model()
	var packed: Variant = load(path) if ResourceLoader.exists(path) else null
	if not (packed is PackedScene):
		push_error("ZhmView: no model at %s" % path)
		return
	var model := (packed as PackedScene).instantiate()
	_pivot.add_child(model)
	_model = model
	skeleton = _find_skeleton(model)
	_use_textures(model, path)

	if skeleton == null:
		push_error("ZhmView: %s has no skeleton" % path)
		return

	_index_bones()
	var aabb := _aabb_of(model)
	_body_height = aabb.size.y
	_body_length = aabb.size.z


func _default_model() -> String:
	var here: String = get_script().resource_path
	return here.get_base_dir().get_base_dir().path_join("monsters/%s.glb" % species)


## Body shader: albedo alpha is wetness (0 dry hide, 1 fresh flesh), only the wet part is glossy and faintly self-lit.
## Wetness is a texture channel, not a second material, so a wound fades at its edge instead of showing a row of teeth.
const BODY_SHADER := """
shader_type spatial;
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap;
uniform float rough_dry = 0.9;
uniform float rough_wet = 0.06;
uniform float wet_glow = 0.3;
uniform float normal_depth = 1.6;
uniform float body_height = 4.0;
uniform float desaturate = 0.7;
uniform float sss_rim = 1.6;
varying float MODEL_H;
void vertex() { MODEL_H = VERTEX.y / max(0.001, body_height); }
void fragment() {
	vec4 t = texture(albedo_tex, UV);
	float wet = clamp(t.a, 0.0, 1.0);
	// Dry hide: pull toward a sickly grey-green so it reads as dead skin beside the red wounds.
	float lum = dot(t.rgb, vec3(0.299, 0.587, 0.114));
	vec3 dead = mix(t.rgb, vec3(lum) * vec3(0.92, 1.0, 0.82), desaturate * (1.0 - wet));
	// Cavity darkening from the normal map: tangent-space tilt means a crease or wound lip.
	vec3 nm = texture(normal_tex, UV).rgb;
	float crease = clamp(length(nm.xy - 0.5) * 2.0, 0.0, 1.0);
	dead *= 1.0 - 0.55 * crease * (1.0 - wet);
	// Bruised, grimy underside: dry hide darkens and goes purple-grey toward the ground (model space height).
	float low = 1.0 - smoothstep(0.0, 0.55, MODEL_H);
	dead = mix(dead, dead * vec3(0.55, 0.45, 0.55), low * (1.0 - wet));
	dead *= 0.88;
	ALBEDO = dead;
	ROUGHNESS = mix(rough_dry, rough_wet, wet);
	SPECULAR = mix(0.2, 0.9, wet);
	CLEARCOAT = wet;
	CLEARCOAT_ROUGHNESS = 0.05;
	NORMAL_MAP = nm;
	NORMAL_MAP_DEPTH = normal_depth;
	// Subsurface-ish: raw flesh glows red at grazing angles, dry hide stays dull.
	float fres = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 2.5);
	EMISSION = t.rgb * t.rgb * wet_glow * wet + vec3(0.55, 0.04, 0.03) * fres * wet * sss_rim;
}
"""
static var _body_shader: Shader


## Textures sit in `textures/` beside the model, reached by the model's own folder so a mounted pack finds them
## where it found the glb (the glb names no texture: an external dependency of a binary scene is what breaks).
func _use_textures(n: Node, model_file: String) -> void:
	# Nothing is drawn headless, and the dummy renderer prints an error per override material
	# when the mesh is freed.
	if DisplayServer.get_name() == "headless":
		return
	if _body_shader == null:
		_body_shader = Shader.new()
		_body_shader.code = BODY_SHADER
	var dir := model_file.get_base_dir().path_join("textures")
	var albedo: Texture2D = load(dir.path_join("%s_albedo.png" % species)) as Texture2D
	var normal: Texture2D = load(dir.path_join("%s_normal.png" % species)) as Texture2D
	if albedo == null or normal == null:
		push_error("ZhmView: no baked textures for %s in %s" % [species, dir])
	for m in n.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		for s in mi.mesh.get_surface_count():
			var mat := mi.mesh.surface_get_material(s)
			if mat is StandardMaterial3D:
				var std := mat as StandardMaterial3D
				if std.emission_enabled:
					# the glowing eyes keep their own material
					mi.set_surface_override_material(s, std)
				else:
					var sm := ShaderMaterial.new()
					sm.shader = _body_shader
					sm.set_shader_parameter("albedo_tex", albedo)
					sm.set_shader_parameter("normal_tex", normal)
					sm.set_shader_parameter("body_height", maxf(0.5, _body_height))
					# Furred animals keep their markings (tiger orange, bear brown); the scaled ones go grey-green.
					var furred := species in ["tiger", "bear", "thylacine"]
					sm.set_shader_parameter("desaturate", 0.28 if furred else 0.7)
					mi.set_surface_override_material(s, sm)


func _find_skeleton(n: Node) -> Skeleton3D:
	if n is Skeleton3D:
		return n
	for c in n.get_children():
		var found := _find_skeleton(c)
		if found != null:
			return found
	return null


func _aabb_of(n: Node) -> AABB:
	var box := AABB()
	var first := true
	for m in n.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		var a := mi.get_aabb()
		if first:
			box = a
			first = false
		else:
			box = box.merge(a)
	return box


func _index_bones() -> void:
	var count := skeleton.get_bone_count()
	_rest_local.resize(count)
	_rest_global_basis.resize(count)
	for i in count:
		_bones[StringName(skeleton.get_bone_name(i))] = i
		_rest_local[i] = skeleton.get_bone_rest(i)
		_rest_global_basis[i] = skeleton.get_bone_global_rest(i).basis

	# Parents before children, whatever order the file wrote them in.
	var depth: Array[int] = []
	depth.resize(count)
	for i in count:
		var d := 0
		var p := skeleton.get_bone_parent(i)
		while p >= 0:
			d += 1
			p = skeleton.get_bone_parent(p)
		depth[i] = d
	var idx: Array[int] = []
	for i in count:
		idx.append(i)
	idx.sort_custom(func(a: int, b: int) -> bool: return depth[a] < depth[b])
	_order = idx
	use_native(true)


## Poses through gs-sim's native kernel, or through the script (the reference for it) when
## [param on] is false. False when the native one is not there or does not know this animal.
func use_native(on: bool) -> bool:
	_native = null
	if not on or skeleton == null or not ClassDB.class_exists(NATIVE_POSE):
		return false
	var archetype := NATIVE_ARCHETYPES.find(Config.archetype(species))
	if archetype < 0:
		return false
	var names := PackedStringArray()
	var inverses: Array[Basis] = []
	for i in _rest_local.size():
		names.append(skeleton.get_bone_name(i))
		inverses.append(_rest_global_basis[i].inverse())
	var native: Object = ClassDB.instantiate(NATIVE_POSE)
	if native == null or not native.bind(
		skeleton, archetype, names, _rest_local, _rest_global_basis, inverses
	):
		return false
	_native = native
	return true


## Takes a limb off the drawn body ([GSNpcGibs.sever]); returns the joint in world space.
func sever_limb(limb: StringName, d: Dictionary, impulse: Vector3) -> Vector3:
	if skeleton == null:
		return Vector3.INF
	return GSNpcGibs.sever(skeleton, _model, "%s/%s" % [species, limb], limb, d, impulse)


## Shows the stump of a limb that was already gone: no gib, no blood. Returns the joint in world space.
func stump_limb(limb: StringName, d: Dictionary) -> Vector3:
	if skeleton == null:
		return Vector3.INF
	return GSNpcGibs.sever(skeleton, _model, "%s/%s" % [species, limb], limb, d, Vector3.ZERO, true)


## Puts every severed limb back, for a recycled body.
func restore_limbs() -> void:
	if skeleton != null:
		GSNpcGibs.restore(skeleton, _model)


func has_bone(bone: StringName) -> bool:
	return _bones.has(bone)


func bone_names() -> PackedStringArray:
	var out := PackedStringArray()
	for k in _bones.keys():
		out.append(String(k))
	return out


func _process(delta: float) -> void:
	if manual or DisplayServer.get_name() == "headless":
		return
	step(delta)


## Advances the clip and the gait by [param delta] and poses the skeleton.
func step(delta: float) -> void:
	_anim_t += delta
	_clock += delta
	_phase += speed * delta * Pose.stride(species)
	apply(_clock)


## Poses the skeleton for the current state, [param clock] seconds on a clock that never resets.
func apply(clock: float) -> void:
	if skeleton == null:
		return

	# The twitch in an idle runs on the monster's own clock, the clip on its own.
	if _native != null and _native.apply(anim, _anim_t, _phase, speed, variant):
		_place_pivot(_native.root(), _native.lift(), _native.lunge())
		return

	var pose := Pose.pose(species, anim, _anim_t, _phase, speed, variant)
	for i in _order:
		var rot: Vector3 = pose.get(StringName(skeleton.get_bone_name(i)), Vector3.ZERO)
		var d := Basis.from_euler(Vector3(deg_to_rad(rot.x), deg_to_rad(rot.y), deg_to_rad(rot.z)), EULER_ORDER_YXZ)
		var rg := _rest_global_basis[i]
		# D is a rotation in the model's own axes; this is the same rotation in the bone's rest
		# frame, so that with every parent at rest the bone's global basis is exactly D * rest.
		var local := _rest_local[i].basis * (rg.inverse() * d * rg)
		skeleton.set_bone_pose_rotation(i, local.get_rotation_quaternion())
	_place_pivot(pose.get(&"_root", Vector3.ZERO), pose.get(&"_lift", 0.0), pose.get(&"_lunge", 0.0))


## Turns the whole body by [param root] degrees; lift and lunge are shares of its height and length.
func _place_pivot(root: Vector3, lift: float, lunge: float) -> void:
	_pivot.rotation = Vector3(deg_to_rad(root.x), deg_to_rad(root.y), deg_to_rad(root.z))
	# -Z is forward.
	_pivot.position = Vector3(0.0, lift * _body_height, -lunge * _body_length)


func describe() -> Dictionary:
	return {
		"species": String(species),
		"anim": Pose.Anim.keys()[anim] if anim >= 0 and anim < Pose.Anim.size() else str(anim),
		"bones": _bones.size(),
		"posed": skeleton != null,
	}
