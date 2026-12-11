extends Camera3D

## Top-down follow camera (MOBA / ML-style)
## Attach this script to a Camera3D node.
## The camera will look down at the player from a fixed height and angle,
## smoothly following their movement.

# ── Inspector exports ────────────────────────────────────────────────────────

## Path to the player node (CharacterBody3D / Node3D).
@export var player_path: NodePath = NodePath("../Player")

## Height above the player (Y axis).
@export var height: float = 13.0

## How far behind the player the camera sits (Z axis in world space).
## Positive = further back; adjust to taste.
@export var distance_back: float = 0.0

## Horizontal offset (X axis) – useful for slight off-centre framing.
@export var horizontal_offset: float = 0.0

## Camera tilt in degrees (0 = straight down, higher = more angled like ML).
@export_range(0.0, 89.0) var tilt_degrees: float = 35.0

## Smooth-follow speed. Lower = lazier follow, higher = snappier.
@export var follow_speed: float = 8.0

enum ViewMode { TOP_DOWN, THIRD_PERSON, CUTSCENE }
@export var view_mode: ViewMode = ViewMode.TOP_DOWN

@export_group("Third Person Settings")
@export var tp_height: float = 1.5
@export var tp_distance_back: float = 3.5
@export var tp_horizontal_offset: float = 0.5
@export var tp_mouse_sensitivity: float = 0.003

var _cutscene_target1: Node3D = null
var _cutscene_target2: Node3D = null

## Set to true if this scene is being loaded as the main menu background.
@export var is_main_menu: bool = false

# ── Private ──────────────────────────────────────────────────────────────────

var _player: Node3D = null
var _last_ground_y: float = 0.0
var _target_ground_y: float = 0.0

var _cam_yaw: float = 0.0
var _cam_pitch: float = -0.2


var _shake_trauma: float = 0.0

@export_group("Screen Shake")
## How fast the camera stops shaking (higher = stops faster)
@export var trauma_decay: float = 1.5
## The maximum distance the camera can shake. Lower this for a less intense shake.
@export var max_shake_offset: float = 0.3

func add_trauma(amount: float) -> void:
	_shake_trauma = min(_shake_trauma + amount, 1.0)

# ── Lifecycle ────────────────────────────────────────────────────────────────

func _ready() -> void:
	# Resolve the player node from the exported path.
	if not player_path.is_empty():
		_player = get_node_or_null(player_path)

	if _player == null:
		# Fallback: search the whole scene tree for the first node in the
		# "player" group (add the player to that group in the editor).
		var players := get_tree().get_nodes_in_group("player")
		if players.size() > 0:
			_player = players[0] as Node3D

	if _player == null:
		push_warning("Camera3D: No player found. Set 'player_path' or add the player to the 'player' group.")
		return

	_last_ground_y = _player.global_position.y
	_target_ground_y = _player.global_position.y

	# Snap to position immediately on the first frame.
	_apply_position(1.0)
	
	# Hide Layer 11 (Fog of War) from the main camera
	cull_mask = 1047551 # 0xFFFFF ^ 1024
	# SettingsManager may have started before this level camera existed. Apply
	# now so Draw Distance immediately controls this camera's far plane.
	if SettingsManager:
		SettingsManager.call_deferred("apply_settings")

	# ── Spawn game systems at runtime (avoids UID-less .tscn references) ──────
	if not is_main_menu:
		if AudioManager and AudioManager.has_method("play_ambiance"):
			AudioManager.play_ambiance()
			
		call_deferred("_spawn_hud_if_missing")

		var spawner_script := load("res://levels/orb_spawner.gd") as GDScript
		if spawner_script:
			var spawner: Node3D = spawner_script.new()
			spawner.name = "OrbSpawner"
			get_parent().call_deferred("add_child", spawner)
			
	if not InputMap.has_action("toggle_camera"):
		InputMap.add_action("toggle_camera")
		var event = InputEventKey.new()
		event.keycode = KEY_V
		InputMap.action_add_event("toggle_camera", event)

func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("toggle_camera"):
		if view_mode == ViewMode.TOP_DOWN:
			view_mode = ViewMode.THIRD_PERSON
			if _player:
				# Face the direction the player is facing (player's Z is backward, so +PI)
				_cam_yaw = _player.rotation.y + PI
			if OS.get_name() not in ["Android", "iOS"]:
				Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
		else:
			view_mode = ViewMode.TOP_DOWN
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	if view_mode == ViewMode.THIRD_PERSON:
		var sens = SettingsManager.camera_sensitivity if SettingsManager else tp_mouse_sensitivity
		if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
			_cam_yaw -= event.relative.x * sens
			_cam_pitch = clamp(_cam_pitch - event.relative.y * sens, -PI/2.5, PI/4.0)
		elif event is InputEventScreenDrag:
			var vp_size = get_viewport().get_visible_rect().size
			if event.position.x > vp_size.x * 0.4: # Right 60% of the screen
				_cam_yaw -= event.relative.x * sens
				_cam_pitch = clamp(_cam_pitch - event.relative.y * sens, -PI/2.5, PI/4.0)



func _spawn_hud_if_missing() -> void:
	if get_tree().get_nodes_in_group("hud").size() > 0:
		return
		
	var hud_scene := load("res://ui/hud.tscn") as PackedScene
	if hud_scene:
		var hud = hud_scene.instantiate()
		hud.name = "GameHUD"
		get_parent().add_child(hud)
	else:
		var hud_script := load("res://ui/hud.gd") as GDScript
		if hud_script:
			var hud: CanvasLayer = hud_script.new()
			hud.name = "GameHUD"
			get_parent().add_child(hud)


func _process(delta: float) -> void:
	if is_main_menu:
		# Slowly pan/rotate the camera over the swamp
		var t = Time.get_ticks_msec() / 1000.0
		var radius = 18.0
		var orbit_speed = 0.12
		var cam_height = 12.0
		
		# Orbit around the center of the level
		var target_pos = Vector3(cos(t * orbit_speed) * radius, cam_height, sin(t * orbit_speed) * radius)
		global_position = global_position.lerp(target_pos, delta * 2.0)
		look_at(Vector3.ZERO, Vector3.UP)
		return

	if _player == null:
		return

	var space_state = _player.get_world_3d().direct_space_state
	var query = PhysicsRayQueryParameters3D.create(_player.global_position + Vector3(0, 1.0, 0), _player.global_position + Vector3(0, -100.0, 0))
	query.collision_mask = 1 # Environment mask
	if _player is PhysicsBody3D:
		query.exclude = [_player.get_rid()]
	
	var result = space_state.intersect_ray(query)
	if result:
		_target_ground_y = result.position.y
	else:
		_target_ground_y = _player.global_position.y

	_last_ground_y = lerp(_last_ground_y, _target_ground_y, 8.0 * delta)
	
	if view_mode == ViewMode.THIRD_PERSON:
		var yaw_input := 0.0
		if Input.is_key_pressed(KEY_COMMA) or Input.is_key_pressed(KEY_BRACKETLEFT):
			yaw_input += 1.0
		if Input.is_key_pressed(KEY_PERIOD) or Input.is_key_pressed(KEY_BRACKETRIGHT):
			yaw_input -= 1.0
		if yaw_input != 0.0:
			_cam_yaw += yaw_input * 2.2 * delta

	if view_mode == ViewMode.CUTSCENE and is_instance_valid(_cutscene_target1) and is_instance_valid(_cutscene_target2):
		_apply_cutscene_position(delta)
	else:
		_apply_position(follow_speed * delta)

var _previous_view_mode: ViewMode = ViewMode.TOP_DOWN

func start_cutscene(target1: Node3D, target2: Node3D) -> void:
	_cutscene_target1 = target1
	_cutscene_target2 = target2
	_previous_view_mode = view_mode
	view_mode = ViewMode.CUTSCENE
	
	if is_instance_valid(target1) and is_instance_valid(target2):
		var to_target2 = target1.global_position.direction_to(target2.global_position)
		target1.rotation.y = atan2(to_target2.x, to_target2.z)
		
		var to_target1 = target2.global_position.direction_to(target1.global_position)
		target2.rotation.y = atan2(to_target1.x, to_target1.z)

func stop_cutscene() -> void:
	view_mode = _previous_view_mode
	_cutscene_target1 = null
	_cutscene_target2 = null

# ── Helpers ──────────────────────────────────────────────────────────────────

func _apply_cutscene_position(delta: float) -> void:
	var pos1 = _cutscene_target1.global_position
	var pos2 = _cutscene_target2.global_position
	
	var mid_point = pos1.lerp(pos2, 0.5)
	var dir_to_target = pos1.direction_to(pos2)
	var right_dir = dir_to_target.cross(Vector3.UP).normalized()
	if right_dir.length_squared() < 0.1: right_dir = Vector3.RIGHT
	
	# A side-on, eye-level two-shot keeps both speakers visible. Scale the
	# distance with their separation so close conversations are not cramped.
	var framing_distance := clampf(pos1.distance_to(pos2) * 0.9 + 1.5, 3.5, 5.5)
	var target_pos = mid_point + Vector3(0, 1.05, 0) + right_dir * framing_distance
	var target_look = mid_point + Vector3(0, 0.65, 0)
	
	global_position = global_position.lerp(target_pos, clampf(5.0 * delta, 0.0, 1.0))
	
	# Smoothly look at the target
	var current_transform = global_transform
	var target_transform = current_transform.looking_at(target_look, Vector3.UP)
	global_transform = current_transform.interpolate_with(target_transform, clampf(5.0 * delta, 0.0, 1.0))

func _apply_position(weight: float) -> void:
	var ground_pos := _player.global_position
	ground_pos.y = _last_ground_y
	
	var target_pos: Vector3
	var look_target: Vector3
	var current_offset: Vector3
	
	var unshifted_pos: Vector3
	
	if view_mode == ViewMode.TOP_DOWN:
		var tilt_rad := deg_to_rad(tilt_degrees)
		var z_offset := height * tan(tilt_rad) + distance_back
		current_offset = Vector3(horizontal_offset, height, z_offset)
		target_pos = ground_pos + current_offset
		look_target = target_pos - current_offset
		unshifted_pos = global_position.lerp(target_pos, clampf(weight, 0.0, 1.0))
	else:
		# THIRD_PERSON
		var yaw_basis = Basis(Vector3.UP, _cam_yaw)
		var pitch_basis = Basis(Vector3.RIGHT, _cam_pitch)
		var cam_dir = (yaw_basis * pitch_basis) * Vector3(0, 0, 1)
		
		# Offset from player
		var tp_zoom = SettingsManager.camera_zoom if SettingsManager else tp_distance_back
		current_offset = (yaw_basis * Vector3(tp_horizontal_offset, tp_height, 0)) + (cam_dir * tp_zoom)
		target_pos = ground_pos + Vector3(0, tp_height * 0.5, 0) + current_offset
		look_target = ground_pos + Vector3(0, tp_height * 0.8, 0)
		
		# Faster XZ follow for 3rd person to prevent floatiness
		var tp_weight = clampf(25.0 * get_process_delta_time(), 0.0, 1.0)
		unshifted_pos = global_position.lerp(target_pos, tp_weight)

	var shake_offset := Vector3.ZERO
	if _shake_trauma > 0:
		var amt = _shake_trauma * _shake_trauma
		shake_offset = Vector3(
			randf_range(-1.0, 1.0) * max_shake_offset * amt,
			randf_range(-1.0, 1.0) * max_shake_offset * amt,
			randf_range(-1.0, 1.0) * max_shake_offset * amt
		)
		_shake_trauma = max(0.0, _shake_trauma - trauma_decay * get_process_delta_time())
		
	global_position = unshifted_pos + shake_offset

	if view_mode == ViewMode.TOP_DOWN:
		look_at(unshifted_pos - current_offset, Vector3.UP)
	else:
		# Look at the player
		var look_pos = look_target
		if global_position.distance_to(look_pos) > 0.1:
			look_at(look_pos, Vector3.UP)


	_handle_occlusion(get_process_delta_time())

# ── Occlusion Fading ──────────────────────────────────────────────────────────

var _faded_objects := {}
var _occlusion_ray_timer: float = 0.0

func _handle_occlusion(delta: float) -> void:
	if _player == null: return

	# Throttle expensive multi-ray occlusion queries to 10 Hz while still
	# smoothly interpolating mesh fade opacity every frame.
	_occlusion_ray_timer -= delta
	if _occlusion_ray_timer <= 0.0:
		_occlusion_ray_timer = 0.1
		var space_state = _player.get_world_3d().direct_space_state
		
		# 1. Reset all targets to fully visible
		for mesh in _faded_objects.keys():
			if is_instance_valid(mesh):
				_faded_objects[mesh].target_alpha = 1.0
				
		var current_pos = global_position
		var target_pos = _player.global_position + Vector3(0, 1.0, 0) # Raycast to player's chest
		
		var exclude = [_player.get_rid()]
		
		# 2. Cast rays to find all obstructing objects
		for i in range(5): # Check up to 5 overlapping obstacles
			# Raycast from PLAYER to CAMERA! This ensures it hits the outside of the tree canopy.
			var query = PhysicsRayQueryParameters3D.create(target_pos, current_pos)
			query.exclude = exclude
			query.hit_from_inside = true
			var result = space_state.intersect_ray(query)
			
			if result:
				exclude.append(result.rid)
				var collider = result.collider
				if collider is StaticBody3D:
					var mesh_node = collider.get_parent()
					if mesh_node is MeshInstance3D:
						_mark_mesh_for_fade(mesh_node)
			else:
				break
			
	# 3. Process fading animations
	var meshes_to_remove = []
	for mesh in _faded_objects.keys():
		if not is_instance_valid(mesh):
			meshes_to_remove.append(mesh)
			continue
			
		var data = _faded_objects[mesh]
		var all_restored = true
		
		for i in range(mesh.mesh.get_surface_count()):
			var mat = mesh.get_surface_override_material(i)
			if mat and mat is BaseMaterial3D:
				mat.albedo_color.a = move_toward(mat.albedo_color.a, data.target_alpha, delta * 3.0) # Fade speed
				if mat.albedo_color.a < 0.99:
					all_restored = false
					
		# If it's fully opaque again, remove the material overrides to restore performance
		if data.target_alpha == 1.0 and all_restored:
			for i in range(mesh.mesh.get_surface_count()):
				mesh.set_surface_override_material(i, data.orig_overrides[i])
			meshes_to_remove.append(mesh)
			
	# Clean up dictionary
	for mesh in meshes_to_remove:
		_faded_objects.erase(mesh)

func _mark_mesh_for_fade(mesh: MeshInstance3D) -> void:
	if not _faded_objects.has(mesh):
		if mesh.mesh == null: return
		
		var m_name = mesh.name.to_lower()
		if "terrain" in m_name or "ground" in m_name or "plane" in m_name or "floor" in m_name:
			return # Do not fade the actual ground/floor
			
		var orig_overrides = []
		for i in range(mesh.mesh.get_surface_count()):
			# Save whatever override was there before (might be null)
			orig_overrides.append(mesh.get_surface_override_material(i))
			
			var orig_mat = mesh.get_surface_override_material(i)
			if orig_mat == null:
				orig_mat = mesh.mesh.surface_get_material(i)
				
			if orig_mat is BaseMaterial3D:
				# Duplicate the material so we only fade this specific tree, not all trees!
				var new_mat = orig_mat.duplicate()
				new_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
				mesh.set_surface_override_material(i, new_mat)
				
		_faded_objects[mesh] = { "target_alpha": 0.15, "orig_overrides": orig_overrides } # 15% opacity when fully faded
	else:
		_faded_objects[mesh].target_alpha = 0.15
