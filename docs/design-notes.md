<p align="right"><a href="../README.md">← Back to README</a></p>

# Design notes

Reasoning moved out of code comments so the scripts stay short. Each entry names the file it came from.

## Telegraph, then landing (runtime/zhm_brain.gd)

Every attack winds up for `windup` seconds while the animation shows it coming, and the effect is applied at the end against whoever is still in range then. A player who moves in time takes nothing, which makes a roar, a tail sweep and a pounce things to react to rather than things that happen to you. The pounce and the charge move the monster: they lock a direction when they start, so they can be sidestepped as well. Effects reach the game only through the host's three methods, so Zombie Zone, Playlot and a game with neither differ only in the host. The brain is server-authoritative like every NPC: a client sees `body.action` replicate and draws a clip, and never decides a hit.

## Replication (core/zhm_net_sync.gd)

Before `ZhmNetSync`, monsters existed only on the server: a connected player was mauled by something nobody drew, and `body.action` (which picks the clip) never left the machine that decided it. The fields are gs-npc's own (position, yaw, health, state) plus the species to build, and what the body is doing. See gs-npc's runtime doc for why replication is never predicted.

## Why the headless server draws nothing (view/zhm_view.gd, runtime/zhm_body.gd)

The body's simulation does not read the pose back, and the skeletons of a thirty-monster horde are not worth a server's tick, so `_process` does nothing under the headless display driver and no model loads. Only `action`, one small integer, replicates.

## Pose axes (view/zhm_pose.gd)

The base models are static meshes, so every clip is code. `_lift` is a fraction of the body's height and `_lunge` of its length. No assertion reaches a pose; look at one with `tools/screenshot.sh`.

## Wetness (view/zhm_view.gd, tools/bake_monsters.py)

Wetness is the alpha of the baked albedo texture (0 dry hide, 1 fresh flesh and gut), written by `tools/bake_monsters.py` and read by the shader in `view/zhm_view.gd`, which also applies the baked normal map. It fades smoothly across a wound edge, where a second glossy material would have had to be chosen per triangle. Only the wet part is glossy and faintly self-lit, so a wound still reads in a dim room. The `.png.import` files must keep `fix_alpha_border=false`, or Godot rewrites RGB where wetness is 0.

## Config by reflection (core/zhm_config.gd)

`GSAddonConfig` landed in gs-core after this pack's first consumers pinned it. Naming it would make the file fail to parse against theirs, and a config class that cannot parse is a pack that cannot load at all, so the script is loaded by path and `load_dir` is called on it. A windup being the telegraph is the whole of fair melee, and is why every ability's range is rechecked when it lands.

## Spawn provider (spawn_provider.gd)

Zombie Zone's `ZzPacks` draws a monster as one of its own zombie bodies, so the client needs no scene of ours: the big two as the brute, the cat as the leaper. The play menu's Callable moved to `spawn_fn` because the pack scan's `spawn` key could not be both.

## Limbs (gs-npc: GSNpcLimbs, GSNpcGibs)

Regions are lines through bone origins rather than physics shapes, so a server with no model gets the same answer from the cached rest pose that a client gets from its live skeleton (a posed limb moves by up to its radius, which the radius already allows). A limb is hidden by collapsing its root bone to a near-zero scale, which carries every bone below it; the gib is cut out of the mesh by vertex weight instead of being a scaled-away copy, because scaled-away bones leave stretched slivers across the cut. The severed set is one byte on the wire, so a late joiner sees the same body.
