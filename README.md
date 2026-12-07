L4D Infected NextBot
====================

A GLua port of the Left 4 Dead 2 Common Infected NextBot AI
(game/server/terror/zombiebot/infected in the Source SDK).

REQUIREMENTS
------------
- Left 4 Dead 2 content mounted, or addon models with Common Infected animations.
- A navmesh on the map (nav_generate).

SPAWNING
--------
Spawn menu > NPCs > Left 4 Dead > Common Infected.
Spawned infected wander, sit or lie around. They react to sight, gunfire and footsteps, then chase and attack.
They target players, NPCs and other (non-infected) NextBots.

MODEL POOL PANEL
----------------
Options > Left 4 Dead > Infected Model Pool, or run l4d_infected_models.
The editor works without Lambda Players. When Lambda Players is installed, it also registers in its Panels system.
Only admins can edit the server-wide pool. Saves are stored in data/l4d_infected_nextbot/modelpool.json.
Changes affect new spawns; existing infected keep their models.

Double-click a discovered model to add it, edit its Spawn Chance, then Save Server Pool.
Right-click a pool row to remove it. Actual % shows the resulting selection probability:
- 0: disabled.
- If any models have 100, only those models spawn, with equal chances.
- Otherwise values are relative weights: 33/33/33 gives equal chances; 33/66 gives roughly 1/3 and 2/3.
A custom pool must contain at least one enabled model. Use Automatic Models to reset selection.

Discovery scans mounted models in batches and checks Common Infected activity names (idle, walk, run,
continuous attack, sit/lie transitions, and a climb) plus body parts. It does not match the word "common".
Animation-only models and models with unrelated animations are excluded.
MDL animation metadata filters out unrelated models before native loading; candidates are confirmed by their sequences.
Only L4D-era (v48/v49) models are considered, and their $includemodel animation files must be mounted.
Discovery results and animation checks are cached for the map. Rescan Installed Models refreshes them.
The first automatic selection checks models/infected; after full discovery it can use compatible models anywhere.
Custom pools ignore z_spawn_uncommon; automatic selection keeps its uncommon toggle and 15% chance.
z_forcezombiemodel still overrides the pool; z_forcezombiemodelname also accepts a full models/...mdl path.

As in L4D, a calm infected ignores a survivor who stands still unless they bump into it.
It notices runners at any range, and walkers or flashlights within close range.
Gunfire, damage or a shove makes it alert, and it then attacks.
Calm infected only hear gunfire within z_hear_gunfire_range (200) and notice walkers within z_notice_near_range.
Raise those convars for more reactive infected.

CLIMBING
--------
Infected climb ledges in their path with the L4D ACT_TERROR_CLIMB_24..168 animations (ledges up to 180 units).
GMod's built-in NextBot jump requires ACT_JUMP, which infected models don't have, so the climb is done in Lua.
z_debug_climb 1 draws the ledge-finding traces (needs developer 1).

SOUNDS
------
L4D2 sounds whose names clash with HL2's (Zombie.Die, Zombie.Alert, ...) are registered as "L4D2.<name>".
Terror.EmitSound resolves these names automatically.

SHOVING
-------
Press +use (E) while facing infected within z_shove_range to shove them (z_shove_with_use 1).

FILE LAYOUT (mirrors the SDK)
-----------------------------
lua/nextbot/nextbotutil.lua                 timers / math (NextBotUtil.h, utlintervaltimer)
lua/nextbot/nextbotbehavior.lua             Action / Behavior engine (NextBotBehavior.h)
lua/nextbot/path/nextbotchasepath.lua       PathFollower / ChasePath
lua/terror/terrorutil.lua                   target lists, sounds, difficulty, damage info
lua/terror/terrorsounds.lua                 reads L4D2's scripts/game_sounds_*.txt from mounted content (sound.Add)
lua/terror/zombiebot/zombiebot*.lua         body, locomotion, vision, intention, activity flags
lua/terror/zombiebot/infected/infected.lua  the Infected class (mixed into the entity)
lua/terror/zombiebot/infected/infected*.lua one file per Action (attack, wander, alert, dying, shoved ...)
lua/entities/infected/                      GMod entity plumbing
lua/terror/zombiebot/infected/infectedmodels.lua model validation, discovery, weights, server persistence
lua/terror/cl_infectedmodelpanel.lua         Lambda-style model pool editor

USEFUL CONVARS
--------------
z_health 50                     infected health
z_difficulty ""                 Easy/Normal/Hard/Impossible (empty = use "skill")
z_speed / z_walk_speed          run / walk speed
z_target_players 1              attack players
z_target_npcs 1                 attack NPCs
z_target_nextbots 1             attack other NextBots
z_spawn_uncommon 0              allow uncommon infected models at random
z_forcezombiemodel 0            force z_forcezombiemodelname
z_randomskins / z_randombodygroups
z_no_cull 1                     don't remove stuck infected that are out of sight (no Director to respawn them)
z_door_health 600               damage a door absorbs from pounding before the infected force it open
z_mute_infected 0
z_sound_fallback 1              use HL2 zombie sounds if the L4D2 sound scripts can't be read from the mounted content
z_ragdoll_max_speed 300         cap on death-ragdoll bone speed (stops corpses being flung)
z_climb_check_interval 0.1      seconds between ledge checks while an infected follows a path
z_rushing 0                     1 = every infected immediately rushes the closest target (mobs / finale events)
z_rush_retarget_interval 0.5    seconds between a rushing infected's closest-target re-evaluations
z_pushaway_force 100            how hard overlapping infected are pushed apart (infected never collide with
                                each other - they use COLLISION_GROUP_NPC_SCRIPTED, players/bullets still hit them)
z_debug 1                       show the behavior stack above each infected (needs developer 1)
nb_debug_behavior 1             print behavior transitions (1 = all, or an entindex)
nb_debug_path 1                 draw paths
nb_blind 1                      infected can't see

LIMITATIONS
-----------
- No Director: no hordes, flow distance or culling. Use z_* convars and your own spawning.
- No Witch / special infected.
- No damage cutouts or gibs. Wounds are left to the material addon.
- If the model doesn't dispatch AE_ATTACK_HIT events in GMod, the hit is synthesized at 45% of the attack animation.
