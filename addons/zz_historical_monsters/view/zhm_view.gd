extends Node3D

## Draws one monster: loads its skinned model and poses the skeleton from [member anim].
## Posing is gs-sim's: a driver node steps it each frame where something is drawn (a server never renders);
## a suite or screenshot calls [method step] by hand. No `class_name`: a mounted pack's globals do not register.

const Pose := preload("zhm_pose.gd")
const Config := preload("../core/zhm_config.gd")
## gs-sim's native pose, reached by name.
const NATIVE_POSE := &"GSSimCreaturePose"
const DRIVER := &"GSSimCreatureDriver"
## The archetypes the native pose knows, in its own order.
const NATIVE_ARCHETYPES: Array[StringName] = [&"trex", &"tiger", &"bear"]

## Which monster: `trex`, `tiger` or `bear`. Set before the node enters the tree.
var species: StringName = &"trex"
## The model, relative to the addon's root: `monsters/<species>.glb` by default.
var model_path: String = ""
## What it looks like it is doing, a [enum ZhmPose.Anim] value.
var anim: int = Pose.Anim.IDLE
## Which side of a combo, for clips that alternate.
var variant: int = 0
## Horizontal speed, m/s, for the gait.
var speed: float = 0.0
## Set by a suite or a screenshot that steps the view itself.
var manual: bool = false

var skeleton: Skeleton3D = null
var _model: Node = null
var _pivot: Node3D = null
var _bones: Dictionary = {}
var _body_height: float = 2.0
var _body_length: float = 3.0
## The native pose bound to [member skeleton], or null when there is none.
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
	if _native == null:
		return
	_native.call(&"stand", _pivot, Pose.stride(species), _body_height, _body_length)
	if DisplayServer.get_name() == "headless":
		return
	var driver: Node = ClassDB.instantiate(DRIVER)
	driver.name = "Driver"
	add_child(driver)
	driver.call(&"drive", self, _native)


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


# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
func _index_bones() -> void:
	var names := PackedStringArray()
	var locals: Array[Transform3D] = []
	var globals: Array[Basis] = []
	var inverses: Array[Basis] = []
	for i in skeleton.get_bone_count():
		var bone := skeleton.get_bone_name(i)
		var basis := skeleton.get_bone_global_rest(i).basis
		_bones[StringName(bone)] = i
		names.append(bone)
		locals.append(skeleton.get_bone_rest(i))
		globals.append(basis)
		inverses.append(basis.inverse())
	var archetype := NATIVE_ARCHETYPES.find(Config.archetype(species))
	var native: Object = ClassDB.instantiate(NATIVE_POSE)
	if native != null and native.call(&"bind", skeleton, archetype, names, locals, globals, inverses):
		_native = native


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


## Advances the clip and the gait by [param delta] and poses the skeleton.
# hot-script: rules runs at load, on an event or for tools. Per-tick work here: WRITE IT IN RUST.
func step(delta: float) -> void:
	if _native != null:
		_native.call(&"step", anim, speed, variant, delta)


func describe() -> Dictionary:
	return {
		"species": String(species),
		"anim": Pose.Anim.keys()[anim] if anim >= 0 and anim < Pose.Anim.size() else str(anim),
		"bones": _bones.size(),
		"posed": skeleton != null,
	}
