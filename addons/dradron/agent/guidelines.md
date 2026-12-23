# project_structure
Project structure and naming (Godot 4):
- Match the project's existing layout first. For new projects, group files by feature, not by type: res://player/player.tscn + player.gd + player_sprite.png; res://enemies/slime/...; res://ui/hud/...
- Shared assets that belong to no single feature go in res://assets/ (art, audio, fonts), shared code in res://common/ or res://autoload/.
- Files and folders: snake_case (main_menu.tscn, enemy_spawner.gd). Node names and class_name: PascalCase (EnemySpawner). Constants: CONSTANT_CASE. Signals: past tense (health_changed, died).
- A scene and its main script share a name and folder. Keep one class per script.
- Autoloads only for truly global services (game state, audio, save system, scene switching). Avoid dumping gameplay logic into them.
- Third-party code lives in res://addons/. Never edit addons in place unless asked.
- Version control: commit project.godot, *.tscn, *.tres, *.gd, *.import and *.uid files; ignore .godot/ and exported builds.

# gdscript
GDScript code standards:
- Static typing everywhere: var speed: float = 200.0, func move(dir: Vector2) -> void, typed arrays (Array[Enemy]). It catches bugs and runs faster.
- Script order (official style): @tool/class_name/extends, doc comment, signals, enums, constants, @export vars, public vars, private vars (_name), @onready vars, built-in callbacks (_init, _ready, _process...), public methods, private methods.
- Tunable values are @export (with @export_range / groups) or const, never magic numbers inside logic.
- Node references: @onready var sprite: Sprite2D = $Sprite2D, or %UniqueName for nodes deep in the tree. Do not call get_node with long paths repeatedly.
- "Call down, signal up": parents call methods on children; children emit signals for parents. Avoid get_parent() chains and hard paths to unrelated nodes.
- Small focused functions; early returns over deep nesting; descriptive names (is_on_floor, can_shoot).
- Prefer composition (child component nodes: HealthComponent, Hitbox) over deep inheritance.
- Check is_instance_valid() before using nodes that may have been freed; use queue_free(), not free(), for nodes in the tree.
- Use the engine API instead of reinventing it: Timer, Tween, AnimationPlayer, move_and_slide, NavigationAgent.
- Comments explain why, not what.

# scenes
Scene composition:
- One responsibility per scene (Player, Coin, HUD, Level). Build bigger things by instancing smaller scenes.
- Pick the root node type for the scene's role (CharacterBody2D for a player, Area2D for a pickup, Control for UI).
- Keep trees shallow and readable; name nodes for what they are (Hurtbox, MuzzlePoint), not Node2D2.
- Use groups ("enemies", "interactable") for cross-scene lookups instead of hard paths.
- Reusable visuals and data go into their own scenes/resources rather than being copy-pasted.
- Prefer inherited scenes or exported properties for variants (enemy types) over duplicated scenes.

# performance
Game performance:
- Measure first: run the game and use game_get_performance (FPS, frame time, draw calls, nodes) before and after optimizing.
- Do no unnecessary per-frame work: use signals, Timers and set_process(false) / set_physics_process(false) when idle. Physics and movement go in _physics_process, visuals in _process.
- Cache node references and computed values; avoid get_node, find_child, get_nodes_in_group and string building inside _process.
- Avoid allocating in hot loops (new arrays, dictionaries, strings). Reuse buffers.
- Pool frequently spawned objects (bullets, particles, enemies) instead of instancing and freeing every time.
- Pause or disable off-screen things with VisibleOnScreenEnabler2D/3D or VisibleOnScreenNotifier.
- Physics: put objects on correct collision layers/masks so only needed pairs are checked; turn off Area monitoring/monitorable when unused; prefer simple shapes (circle/capsule/box) over polygons and trimeshes.
- Rendering 2D: share textures (atlases / sprite sheets), use TileMapLayer for levels, limit Light2D and shadow casters, avoid huge transparent overdraw.
- Rendering 3D: MultiMeshInstance3D for many copies, GridMap for modular levels, LOD and visibility ranges, occlusion culling for indoor scenes, few shadowed lights, bake lighting (LightmapGI) where possible.
- Textures: VRAM compression for 3D, lossless + Nearest filter for pixel art, sensible import sizes; stream long music (Ogg) instead of WAV.
- Load big scenes with ResourceLoader.load_threaded_request to avoid hitches; preload only small, always-needed resources.
- Mobile/web: Compatibility or Mobile renderer, fewer post effects, lower particle counts.

# ui
User interface:
- Build layouts with Containers (VBox/HBox/Grid/Margin) and anchors, not hand-placed positions, so they adapt to any resolution.
- Set display/window/stretch (mode canvas_items, aspect expand or keep) early; test at several window sizes.
- Style through a Theme (project-wide or per scene); use theme type variations instead of overriding every node.
- Put in-game UI on a CanvasLayer so it is independent of the camera.
- Keyboard/gamepad: give important controls focus, set focus neighbours, call grab_focus() on menus.
- Keep UI logic in UI scripts; the UI listens to game signals (health_changed) instead of polling every frame.

# signals
Signals and communication:
- Children emit signals; parents connect and react. Name signals in past tense with typed arguments: signal health_changed(new_value: int).
- Connect in code with signal.connect(callable) or in the editor; be consistent within a project.
- A small autoload event bus is fine for truly global events (game_over, level_completed); do not route everything through it.
- Disconnect or use CONNECT_ONE_SHOT where a connection must not outlive its purpose; freed objects disconnect automatically.

# resources
Data and resources:
- Define game data (item stats, enemy types, dialogue, levels) as custom Resource classes (class_name ItemData extends Resource with @export fields) saved as .tres, instead of dictionaries or hard-coded values.
- Resources are shared by default: call duplicate() (or enable resource_local_to_scene) before changing one per instance.
- Use preload() for small resources needed immediately, load() or threaded loading for large or optional ones.

# physics
Physics and movement:
- CharacterBody2D/3D with velocity and move_and_slide() for player-controlled movement; RigidBody for simulated objects; Area for triggers and pickups.
- Movement in _physics_process using delta; read gravity from ProjectSettings (physics/2d/default_gravity) or an export.
- Never scale collision shapes non-uniformly; resize the shape resource instead.
- Name physics layers in Project Settings (player, enemies, world, pickups) and set layers/masks deliberately.

# input
Input:
- Use InputMap actions (Input.is_action_pressed("jump")), never hard-coded keys, so players can rebind and gamepads work.
- Gameplay input in _unhandled_input or _physics_process; UI input is handled by Controls first.
- Use Input.get_vector() for analog movement with deadzones.

# saving
Saving and settings:
- Write saves and settings to user:// (never res://, which is read-only in exported games).
- Use ConfigFile for settings, JSON or ResourceSaver for save data; version the save format.
- Validate loaded data and handle missing or corrupted files gracefully.

# 2d
2D specifics:
- Pixel art: setup_pixel_art (Nearest filtering, snapping), integer scaling, consistent pixels-per-unit.
- Camera2D with position smoothing and limits; use y_sort_enabled for top-down depth.
- TileMapLayer with terrains for levels; collision and navigation set in the TileSet.

# 3d
3D specifics:
- Keep a consistent scale (1 unit = 1 metre); import models with correct scale and root type.
- WorldEnvironment with sky, tonemapping and ambient light; one DirectionalLight3D sun with shadows.
- Use CSG only for prototyping; convert to meshes for final levels.
- Collision from simple shapes or convex hulls; trimesh only for static level geometry.

# mobile
Mobile and web:
- Renderer: Mobile (or Compatibility for web/low-end); keep draw calls and lights low.
- Touch input via InputEventScreenTouch or TouchScreenButton; large tap targets; test both orientations.
- Respect safe areas (DisplayServer.get_display_safe_area()).

# multiplayer
Multiplayer:
- Use the high-level API: MultiplayerSpawner and MultiplayerSynchronizer, @rpc functions, authority checks (is_multiplayer_authority()).
- The server is authoritative for game state; clients send input, not results.
- Sync only what is needed, at a sensible interval.

# web
Web pages: three.js, WebGL, Canvas (not Godot scenes):
- Keep each web app in its own folder (res://web/<name>/index.html + main.js) with an empty .gdignore file in it, so Godot doesn't import its images and models, scan node_modules, or put them in game exports. Without the .gdignore, never run npm install inside the project.
- Load three.js with an import map and one pinned version for both entries: "three": "https://cdn.jsdelivr.net/npm/three@<version>/build/three.module.js", "three/addons/": "https://cdn.jsdelivr.net/npm/three@<version>/examples/jsm/". For offline use or release, keep a local copy of the build and the addons it uses.
- Use ES modules and relative paths ("./main.js", "./assets/ship.glb"); a path starting with "/" breaks in the preview and on most hosts.
- 3D: PerspectiveCamera, WebGLRenderer({antialias: true}), setPixelRatio(Math.min(devicePixelRatio, 2)), an ambient or hemisphere light plus a directional light, GLTFLoader for .glb models. Colour textures need colorSpace = SRGBColorSpace.
- 2D: OrthographicCamera sized in world units or pixels, planes or Sprites with MeshBasicMaterial/SpriteMaterial (no lights), z or renderOrder for layers, transparent: true for PNGs, NearestFilter for pixel art. A small 2D page may not need three.js: use Canvas 2D.
- Raw WebGL: getContext("webgl2"), "#version 300 es" as the first characters of both shaders, and log getShaderInfoLog/getProgramInfoLog when compiling fails.
- Animate with renderer.setAnimationLoop and delta time (cap it at about 0.1 s); update camera and renderer size on resize; use Pointer Events so mouse and touch both work; start audio after the first tap or click.
- Performance: InstancedMesh for many copies, share geometries and materials, dispose() what you remove, don't create objects every frame, few shadow lights.
- Call preview_web_page after each step and fix every uncaught error and missing file. It draws WebGL on the CPU, so don't judge the frame rate from it. It can't click or press keys: support a query such as ?level=2 to preview other states, or use the Claude in Chrome tools when browser control is on.
- Give the user the url from preview_web_page. It works on this computer while the editor is open; opening the .html file directly doesn't work with modules.
- To show the page inside a Godot game, open it with OS.shell_open(); Godot has no built-in web view.
