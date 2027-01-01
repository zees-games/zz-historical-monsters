extends RefCounted

## The actions a monster's body can show. gs-sim's GSSimCreaturePose holds the bone rotations of each.
## Look at a pose with tools/screenshot.sh.

## What a monster looks like it is doing. Replicated by a host as one small integer; a client
## chooses a clip by it and nothing on the server reads it back. Appended, never inserted.
enum Anim {
	IDLE, WALK, RUN, BITE, ROAR, SWEEP, CHARGE_WIND, CHARGE, STAGGER, STALK, POUNCE_WIND, LEAP,
	MAUL, SLAM_WIND, SLAM, DEAD, LAND,
}


# hot-script: rules runs when a figure or look is built or changes. Per-tick work here: WRITE IT IN RUST.
static func names() -> PackedStringArray:
	var out := PackedStringArray()
	for k in Anim.keys():
		out.append(String(k).to_lower())
	return out


## Radians of gait phase per metre walked, per species: a T-Rex's stride is long.
static func stride(species: StringName) -> float:
	match species:
		&"trex":
			return 0.62
		&"allosaurus":
			return 0.8
		&"raptor":
			return 1.7
		&"tiger", &"thylacine":
			return 1.9
		_:
			return 1.5
