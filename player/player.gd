extends CharacterBody3D

## Capsule player – top-down movement (MOBA / ML style)
## Uses WASD / Arrow keys to move relative to the world's X-Z plane.

# ── Inspector exports ────────────────────────────────────────────────────────

## Movement speed in units per second.
@export var speed: float = 3.0

## How fast the player accelerates to full speed.
@export var acceleration: float = 20.0

## How fast the player decelerates when no input is pressed.
@export var friction: float = 20.0

## Gravity strength (keeps the player grounded on slopes).
@export var gravity: float = 20.0

## Upward velocity applied when jumping.
@export var jump_velocity: float = 8.0

## Whether the mesh rotates to face the movement direction.
@export var rotate_to_movement: bool = true

## Extra forward momentum added when jumping forward.
@export var jump_forward_boost: float = 2.5

## How fast the mesh rotates toward the movement direction (degrees/sec).
@export var rotation_speed: float = 720.0

## Maximum stamina available for actions.
@export var max_stamina: float = 100.0

## How much stamina is consumed per jump.
@export var jump_stamina_cost: float = 30.0

## How much stamina is recovered per second.
@export var stamina_recovery_rate: float = 10.0

# ── Private ──────────────────────────────────────────────────────────────────


## AnimationPlayer from the imported frog .glb (child of the mesh node).
## Set this in the Inspector once you have imported the frog model.
@export var animation_player: AnimationPlayer = null

## Name of the idle animation track (must match the name in the .glb).
@export var anim_idle: String = "FrogArmature|Frog_Idle"

## Name of the walk animation track.
@export var anim_walk: String = "FrogArmature|Frog_Jump"

## Name of the jump animation track.
@export var anim_jump: String = "FrogArmature|Frog_Jump"

## Speed at which animations blend/transition.
@export var anim_blend_time: float = 0.15

const FROG_IDLE_ANIMATION := "FrogArmature|Frog_Idle"
const FROG_WALK_ANIMATION := "FrogArmature|Frog_Jump"
const FROG_JUMP_ANIMATION := "FrogArmature|Frog_Jump"
const FROG_ATTACK_ANIMATION := "FrogArmature|Frog_Attack"
const SALAMANDER_FORM_SCENE := preload("res://Models/Salamander/SalamanderFIXED.glb")

## Reference to the on-screen virtual joystick (found at runtime via group).
var _joystick = null

# ── Splashdown Jump State ────────────────────────────────────────────────────
var is_aiming_jump: bool = false
var is_jumping: bool = false
var jump_target_pos: Vector3 = Vector3.ZERO
var _aim_offset: Vector3 = Vector3.ZERO
var _reticle: Decal
var input_locked: bool = false
var _time_since_combat: float = 5.0
var _heal_timer: float = 0.0
var _respawn_point: Vector3 = Vector3.ZERO
var _is_using_skill: bool = false
var _skill1_cooldown_timer: float = 0.0
var damage_cooldown_timer: float = 0.0
var _attack_debug_timer: float = 0.0 # TEMPORARY — remove once the attack-spam bug is confirmed fixed.
@export var damage_cooldown_duration: float = 1.0
@export_range(0.0, 0.5, 0.01) var salamander_walk_trim_seconds: float = 0.10
var _attack_animation: String = FROG_ATTACK_ANIMATION
var _skill1_animation: String = ""
var _skill2_animation: String = ""
var _monitor_attack_left: String = ""
var _monitor_attack_right: String = ""
var _monitor_attack_toggle: bool = false
var _salamander_attack_left: String = ""
var _salamander_attack_right: String = ""
var _salamander_attack_toggle: bool = false
var _salamander_form: Node3D
const AdaptationCombat = preload("res://combat/adaptation_combat.gd")
var _adaptation: Node
var _monitor_form: Node3D
var _basic_cooldown := 0.0
var _transformation_serial := 0
var _visual_species := ""
var _kb_aiming_jump: bool = false
var _kb_jump_hold_time: float = 0.0
var _kb_aim_vec: Vector2 = Vector2.ZERO

# ── Lifecycle ────────────────────────────────────────────────────────────────

func _ready() -> void:
	_adaptation = AdaptationCombat.new()
	add_child(_adaptation)
	if PlayerData.has_saved_position:
		global_position = PlayerData.player_position
		PlayerData.has_saved_position = false
		
	_respawn_point = global_position
	rotation.y = PI
	add_to_group("player")
	_ensure_keyboard_actions()
	# Defer joystick lookup so the entire scene tree is ready first.
	call_deferred("_find_joystick")
	
	_build_reticle()
	_hide_from_minimap(self)
	
	if not PlayerData.active_species_changed.is_connected(_on_active_species_changed):
		PlayerData.active_species_changed.connect(_on_active_species_changed)
		
	_visual_species = PlayerData.active_species
	_instantiate_species_form(_visual_species)
	
	var frog_form = get_node_or_null("Frog") as Node3D
	if frog_form: frog_form.visible = _visual_species == "frog"
	if is_instance_valid(_salamander_form): _salamander_form.visible = _visual_species == "salamander"
	if is_instance_valid(_monitor_form): _monitor_form.visible = _visual_species == "water_monitor"
	_configure_species_animations(_visual_species)

func _find_animation_player(node: Node) -> AnimationPlayer:
	for child in node.get_children():
		if child is AnimationPlayer:
			return child
		var result = _find_animation_player(child)
		if result != null:
			return result
	return null

func _on_active_species_changed(species_id: String) -> void:
	if species_id == _visual_species:
		return
		
	var old_species := _visual_species
	_visual_species = species_id
	cancel_aiming_jump()
	
	_transformation_serial += 1
	var transition_id := _transformation_serial
	input_locked = true
	
	# 1. Ensure new form exists
	_instantiate_species_form(species_id)
	
	var old_form := _get_species_form(old_species)
	var new_form := _get_species_form(species_id)
	
	var old_target_scale := Vector3.ONE
	if is_instance_valid(old_form):
		old_target_scale = old_form.scale
	
	# 2. Animate out the old form
	if is_instance_valid(old_form):
		var tw_out = create_tween().set_parallel(true)
		tw_out.tween_property(old_form, "scale", Vector3.ZERO, 0.35).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_IN)
		await tw_out.finished
		
		if transition_id != _transformation_serial: return
		old_form.visible = false
		old_form.scale = old_target_scale # restore for later

	# 3. Play the transformation particle flash
	_play_transformation_effect()
	
	if not is_instance_valid(new_form):
		input_locked = false
		return
		
	# 4. Hide all other forms to be safe
	var frog_form = get_node_or_null("Frog") as Node3D
	if frog_form and frog_form != new_form: frog_form.visible = false
	if is_instance_valid(_salamander_form) and _salamander_form != new_form: _salamander_form.visible = false
	if is_instance_valid(_monitor_form) and _monitor_form != new_form: _monitor_form.visible = false

	# 5. Animate in the new form
	var new_target_scale = new_form.scale
	if new_target_scale == Vector3.ZERO:
		new_target_scale = Vector3(2.0, 2.0, 2.0) if species_id == "salamander" else (Vector3(4.0, 4.0, 4.0) if species_id == "water_monitor" else Vector3.ONE)
	
	new_form.scale = Vector3.ZERO
	new_form.visible = true
	_configure_species_animations(species_id)
	
	var tw_in = create_tween().set_parallel(true)
	tw_in.tween_property(new_form, "scale", new_target_scale, 0.4).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	await tw_in.finished
	
	if transition_id != _transformation_serial: return
	input_locked = false

func _get_species_form(species_id: String) -> Node3D:
	match species_id:
		"frog": return get_node_or_null("Frog") as Node3D
		"salamander": return _salamander_form
		"water_monitor": return _monitor_form
	return null

func _play_transformation_effect() -> void:
	var effect := Node3D.new()
	effect.name = "TransformationEffect"
	effect.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(effect)

	var ring_mesh := TorusMesh.new()
	ring_mesh.inner_radius = 0.52
	ring_mesh.outer_radius = 0.60
	ring_mesh.rings = 32
	ring_mesh.ring_segments = 12
	var ring_material := StandardMaterial3D.new()
	ring_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_material.albedo_color = Color(0.25, 1.0, 0.68, 0.9)
	ring_material.emission_enabled = true
	ring_material.emission = Color(0.05, 1.0, 0.45)
	ring_material.emission_energy_multiplier = 3.0
	ring_mesh.material = ring_material
	var ring := MeshInstance3D.new()
	ring.name = "DNAEnergyRing"
	ring.mesh = ring_mesh
	ring.position.y = 0.05
	ring.scale = Vector3(0.2, 0.2, 0.2)
	effect.add_child(ring)

	var particle_mesh := SphereMesh.new()
	particle_mesh.radius = 0.055
	particle_mesh.height = 0.11
	var particle_material := StandardMaterial3D.new()
	particle_material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	particle_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	particle_material.albedo_color = Color(0.35, 1.0, 0.72, 0.95)
	particle_material.emission_enabled = true
	particle_material.emission = Color(0.1, 1.0, 0.5)
	particle_material.emission_energy_multiplier = 2.5
	particle_mesh.material = particle_material
	var particles := CPUParticles3D.new()
	particles.name = "TransformationParticles"
	particles.amount = 28
	particles.lifetime = 0.9
	particles.one_shot = true
	particles.explosiveness = 0.85
	particles.direction = Vector3(0, 1, 0)
	particles.spread = 42.0
	particles.initial_velocity_min = 1.2
	particles.initial_velocity_max = 2.5
	particles.gravity = Vector3(0, -0.8, 0)
	particles.scale_amount_min = 0.7
	particles.scale_amount_max = 1.4
	particles.mesh = particle_mesh
	effect.add_child(particles)

	var flash := OmniLight3D.new()
	flash.name = "TransformationFlash"
	flash.light_color = Color(0.25, 1.0, 0.65)
	flash.light_energy = 6.0
	flash.omni_range = 6.0
	effect.add_child(flash)
	
	var orb_mesh := SphereMesh.new()
	orb_mesh.radius = 0.5
	orb_mesh.height = 1.0
	var orb_mat := StandardMaterial3D.new()
	orb_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	orb_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	orb_mat.albedo_color = Color(0.8, 1.0, 0.9, 0.8)
	orb_mat.emission_enabled = true
	orb_mat.emission = Color(0.4, 1.0, 0.7)
	orb_mat.emission_energy_multiplier = 4.0
	orb_mesh.material = orb_mat
	var orb := MeshInstance3D.new()
	orb.mesh = orb_mesh
	orb.position.y = 0.5
	orb.scale = Vector3(0.1, 0.1, 0.1)
	effect.add_child(orb)

	var tween := effect.create_tween().set_parallel(true)
	tween.tween_property(ring, "scale", Vector3(1.8, 1.8, 1.8), 0.8).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(ring, "rotation:y", TAU, 0.8).set_trans(Tween.TRANS_LINEAR)
	tween.tween_property(ring_material, "albedo_color:a", 0.0, 0.8).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	tween.tween_property(flash, "light_energy", 0.0, 0.55).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	
	tween.tween_property(orb, "scale", Vector3(2.5, 2.5, 2.5), 0.35).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_OUT)
	tween.tween_property(orb_mat, "albedo_color:a", 0.0, 0.6).set_delay(0.1).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	
	await get_tree().create_timer(0.85).timeout
	effect.queue_free()

func _instantiate_species_form(species_id: String) -> void:
	if species_id == "salamander" and not is_instance_valid(_salamander_form):
		_salamander_form = SALAMANDER_FORM_SCENE.instantiate() as Node3D
		_salamander_form.scale = Vector3(2.0, 2.0, 2.0)
		add_child(_salamander_form)
		_hide_from_minimap(_salamander_form)
	if species_id == "water_monitor" and not is_instance_valid(_monitor_form):
		var scene := load("res://Models/Water Monitor Lizard/Monitor Lizard FIXED.glb") as PackedScene
		_monitor_form = scene.instantiate() as Node3D
		_monitor_form.scale = Vector3(4.0, 4.0, 4.0)
		add_child(_monitor_form)
		_hide_from_minimap(_monitor_form)

func _configure_species_animations(species_id: String) -> void:
	var form: Node = get_node_or_null("Frog")
	if species_id == "salamander": form = _salamander_form
	if species_id == "water_monitor": form = _monitor_form
	animation_player = _find_animation_player(form) if form else null
	if species_id != "frog":
		# The supplied Salamander model includes Walk and three attack clips, but
		# no idle clip. Leaving it paused while standing preserves its rest pose.
		anim_idle = _find_animation_name("idle")
		anim_walk = _find_animation_name("walk")
		anim_jump = anim_walk
		
		if species_id == "water_monitor":
			_monitor_attack_left = _find_animation_by_keywords(["attack", "left"])
			_monitor_attack_right = _find_animation_by_keywords(["attack", "right"])
			if _monitor_attack_left.is_empty(): _monitor_attack_left = _find_animation_name("attack")
			if _monitor_attack_right.is_empty(): _monitor_attack_right = _find_animation_name("attack")
			_attack_animation = _monitor_attack_left
			_skill1_animation = _find_animation_by_keywords(["crushing", "bite"])
			if _skill1_animation.is_empty(): _skill1_animation = _find_animation_name("skill")
			_skill2_animation = _find_animation_name("sweep")
		elif species_id == "salamander":
			_salamander_attack_left = _find_animation_by_keywords(["attack", "left"])
			_salamander_attack_right = _find_animation_by_keywords(["attack", "right"])
			if _salamander_attack_left.is_empty(): _salamander_attack_left = _find_animation_name("attack middle")
			if _salamander_attack_right.is_empty(): _salamander_attack_right = _find_animation_name("attack middle")
			
			_attack_animation = _salamander_attack_left
			if _attack_animation.is_empty():
				_attack_animation = _find_animation_name("attack")
			_skill1_animation = _find_animation_name("skill")
		else:
			_attack_animation = _find_animation_name("attack middle")
			if _attack_animation.is_empty():
				_attack_animation = _find_animation_name("attack")
			_skill1_animation = _find_animation_name("skill")
	else:
		anim_idle = FROG_IDLE_ANIMATION
		anim_walk = FROG_WALK_ANIMATION
		anim_jump = FROG_JUMP_ANIMATION
		_attack_animation = FROG_ATTACK_ANIMATION

	if not is_instance_valid(animation_player):
		return
	var walk := animation_player.get_animation(anim_walk) if not anim_walk.is_empty() else null
	if walk:
		if species_id == "salamander":
			_trim_salamander_walk_cycle(walk)
		walk.loop_mode = Animation.LOOP_LINEAR
	var idle := animation_player.get_animation(anim_idle) if not anim_idle.is_empty() else null
	if idle:
		idle.loop_mode = Animation.LOOP_LINEAR
	var attack := animation_player.get_animation(_attack_animation) if not _attack_animation.is_empty() else null
	if attack:
		attack.loop_mode = Animation.LOOP_NONE

func _trim_salamander_walk_cycle(walk: Animation) -> void:
	# The imported clip contains a few extra ending frames whose final pose does
	# not match the first pose. Shorten the animation and remove keys beyond the
	# new loop endpoint so LOOP_LINEAR wraps cleanly in Godot.
	if walk.has_meta("salamander_loop_trimmed"):
		return
	var trim := clampf(salamander_walk_trim_seconds, 0.0, maxf(0.0, walk.length - 0.01))
	if trim <= 0.0:
		walk.set_meta("salamander_loop_trimmed", true)
		return
	var loop_length := walk.length - trim
	for track in range(walk.get_track_count()):
		for key in range(walk.track_get_key_count(track) - 1, -1, -1):
			if walk.track_get_key_time(track, key) >= loop_length - 0.0001:
				walk.track_remove_key(track, key)
	walk.length = loop_length
	walk.set_meta("salamander_loop_trimmed", true)

func _find_animation_name(keyword: String) -> String:
	if not is_instance_valid(animation_player):
		return ""
	for animation_name in animation_player.get_animation_list():
		if String(animation_name).to_lower().contains(keyword.to_lower()):
			return animation_name
	return ""

func _find_animation_by_keywords(keywords: Array) -> String:
	if not is_instance_valid(animation_player): return ""
	for anim_name in animation_player.get_animation_list():
		var ln = String(anim_name).to_lower()
		var match_all = true
		for k in keywords:
			if not ln.contains(String(k).to_lower()):
				match_all = false
				break
		if match_all: return anim_name
	return ""

func _hide_from_minimap(node: Node) -> void:
	if node is VisualInstance3D:
		node.layers = 524288
	for child in node.get_children():
		_hide_from_minimap(child)

func _build_reticle() -> void:
	_reticle = Decal.new()
	# The X and Z size is 5.0 (radius 2.5). The Y size is 4.0 (projection depth)
	_reticle.size = Vector3(5.0, 4.0, 5.0)
	
	# Generate a perfectly round circle texture using code
	var grad = Gradient.new()
	grad.offsets = PackedFloat32Array([0.0, 0.8, 0.85, 0.95])
	grad.colors = PackedColorArray([
		Color(1.0, 1.0, 1.0, 0.3),
		Color(1.0, 1.0, 1.0, 0.3),
		Color(1.0, 1.0, 1.0, 0.8),
		Color(1.0, 1.0, 1.0, 0.0)
	])
	
	var tex = GradientTexture2D.new()
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(0.5, 0.0)
	tex.width = 256
	tex.height = 256
	
	_reticle.texture_albedo = tex
	_reticle.modulate = Color(0.2, 0.6, 1.0, 1.0) # Blue by default
	
	_reticle.visible = false
	# Add to main scene so it ignores player rotation/scale
	call_deferred("_add_reticle_to_scene")

func _add_reticle_to_scene() -> void:
	get_tree().current_scene.add_child(_reticle)


func _find_joystick() -> void:
	var sticks := get_tree().get_nodes_in_group("joystick")
	if sticks.size() > 0:
		_joystick = sticks[0]

func get_species_speed() -> float:
	match PlayerData.active_species:
		"salamander": return speed * 1.6
		"water_monitor": return speed * 1.3
		_: return speed


func _physics_process(delta: float) -> void:
	# ── Stamina recovery ─────────────────────────────────────────────────────
	PlayerData.recover_stamina(delta, float(PlayerData.AdaptationRules.SPECIES.get(PlayerData.active_species, {}).get("recovery", stamina_recovery_rate)) * PlayerData.get_stamina_recovery_multiplier() * PlayerData.ultimate_effect("stamina_recovery"))
	_adaptation.tick(delta)
	_basic_cooldown = maxf(0.0, _basic_cooldown - delta)
	_process_auto_heal(delta)
	if _skill1_cooldown_timer > 0.0:
		_skill1_cooldown_timer -= delta
	if damage_cooldown_timer > 0.0:
		damage_cooldown_timer -= delta

	# ── Gravity ──────────────────────────────────────────────────────────────
	if not is_on_floor():
		velocity.y -= gravity * delta

	# ── Fall Respawn ─────────────────────────────────────────────────────────
	if global_position.y < -20.0:
		global_position = _respawn_point
		velocity = Vector3.ZERO

	# ── Input direction (X-Z plane, top-down) ────────────────────────────────
	var raw_input: Vector2
	var ui_blocked := _is_gameplay_input_blocked()
	if input_locked or ui_blocked:
		raw_input = Vector2.ZERO
		if _kb_aiming_jump:
			cancel_aiming_jump()
	else:
		# Prefer joystick on mobile; fall back to keyboard in the editor / desktop.
		if _joystick != null and _joystick.get_vector().length_squared() > 0.0:
			raw_input = _joystick.get_vector()
		else:
			raw_input = Input.get_vector(
				"move_left", "move_right",
				"move_up",   "move_down"
			)

	# ── Keyboard Splashdown Jump Aiming (Frog Skill 2) ───────────────────────
	var move_input := raw_input
	if _kb_aiming_jump:
		if not is_aiming_jump or input_locked or ui_blocked:
			_kb_aiming_jump = false
		else:
			_kb_jump_hold_time += delta
			move_input = Vector2.ZERO
			if Input.is_action_just_pressed("ui_cancel") or Input.is_key_pressed(KEY_X):
				cancel_aiming_jump()
			elif Input.is_action_pressed("skill2"):
				if raw_input.length_squared() > 0.01:
					_kb_aim_vec = (_kb_aim_vec + raw_input * delta * 2.8).limit_length(1.0)
				update_aim_jump(_kb_aim_vec, false)
			else:
				_kb_aiming_jump = false
				var is_quick_tap := _kb_jump_hold_time < 0.18 and _kb_aim_vec.length() < 0.15
				execute_splash_jump(is_quick_tap)

	# Map 2-D input → 3-D world XZ direction.
	var direction := Vector3(move_input.x, 0.0, move_input.y).normalized()
	
	var cam = get_viewport().get_camera_3d()
	if cam and "view_mode" in cam and cam.view_mode == 1: # THIRD_PERSON
		direction = direction.rotated(Vector3.UP, cam.global_rotation.y)


	# Keep reticle attached to player as they walk
	if is_aiming_jump:
		jump_target_pos = global_position + _aim_offset
		jump_target_pos.y = global_position.y
		_reticle.global_position = jump_target_pos

	# ── Movement / Walking ────────────────────────────────────────────────────
	if direction != Vector3.ZERO:
		if is_on_floor():
			var current_speed := get_species_speed() * PlayerData.get_ultimate_speed_multiplier()
			var current_accel := acceleration
			
			# Synchronize movement speed to the animation frame
			if PlayerData.active_species == "frog" and animation_player and animation_player.current_animation == anim_walk and animation_player.is_playing():
				var pos := animation_player.current_animation_position
				var length := animation_player.current_animation_length
				if length > 0.0:
					# Use a sine wave squared to make the player stop at the ends and move fast in the middle
					var phase := (pos / length) * PI
					current_speed = get_species_speed() * PlayerData.get_ultimate_speed_multiplier() * pow(sin(phase), 2) * 2.0
					current_accel = acceleration * 2.0 # Track the curve faster
					
			# Walk on the ground
			velocity.x = move_toward(velocity.x, direction.x * current_speed, current_accel * delta)
			velocity.z = move_toward(velocity.z, direction.z * current_speed, current_accel * delta)
		else:
			# Frog jump: NO air control. Once you leap, you are committed to the ballistic arc.
			pass
	else:
		# Apply heavy friction to stick the landing instantly when releasing input
		var current_friction := friction * 5.0 if is_on_floor() else 0.0
		velocity.x = move_toward(velocity.x, 0.0, current_friction * delta)
		velocity.z = move_toward(velocity.z, 0.0, current_friction * delta)

	# ── Visual Rotation ────────────────────────────────────────────────────────
	if Vector2(velocity.x, velocity.z).length() > 0.1:
		var target_angle := atan2(velocity.x, velocity.z)
		rotation.y = lerp_angle(rotation.y, target_angle, 10.0 * delta)

	# ── Attacking ────────────────────────────────────────────────────────────
	if not input_locked and not ui_blocked:
		if Input.is_action_just_pressed("attack"):
			print("[ATTACK DEBUG] is_action_just_pressed(attack)=true")
			_attack()
		if Input.is_action_just_pressed("skill1"):
			_skill1()
		if Input.is_action_just_pressed("skill2") and not _kb_aiming_jump:
			if PlayerData.active_species != "frog":
				use_secondary_skill()
			else:
				start_aiming_jump()
				if is_aiming_jump:
					_kb_aiming_jump = true
					_kb_jump_hold_time = 0.0
					if raw_input.length_squared() > 0.01:
						_kb_aim_vec = raw_input.normalized() * 0.65
					else:
						_kb_aim_vec = Vector2.ZERO
					update_aim_jump(_kb_aim_vec, false)
		if Input.is_action_just_pressed("ultimate"):
			_activate_ultimate()

	_attack_debug_timer += delta
	if _attack_debug_timer > 1.0:
		_attack_debug_timer = 0.0
		print("[ATTACK DEBUG] tick — is_action_pressed(attack)=", Input.is_action_pressed("attack"),
			" current_animation=", (animation_player.current_animation if animation_player else "null"),
			" is_playing=", (animation_player.is_playing() if animation_player else "null"))

	var was_on_floor = is_on_floor()
	move_and_slide()
	var just_landed = is_on_floor() and not was_on_floor
	
	if just_landed and is_jumping:
		is_jumping = false
		_trigger_splashdown_aoe()

	# ── Animation state machine ──────────────────────────────────────────────
	_update_animation(direction)


# ── Combat ───────────────────────────────────────────────────────────────────

func take_damage(amount: float) -> void:
	if damage_cooldown_timer > 0.0:
		return
		
	damage_cooldown_timer = damage_cooldown_duration
	_time_since_combat = 0.0
	_heal_timer = 0.0
	var actual_damage := amount * (1.0 - PlayerData.get_ultimate_damage_reduction())
	PlayerData.take_damage(actual_damage)
	
	# Apply brief flinch (red flash) without blocking movement
	var mesh = _find_mesh(self)
	if mesh:
		var tween = create_tween()
		tween.tween_property(mesh, "instance_shader_parameter/hit_flash", 1.0, 0.05)
		tween.tween_property(mesh, "instance_shader_parameter/hit_flash", 0.0, 0.2)
	
	_apply_hit_stop(0.05, 0.2)
	
	# Give some visual feedback when hit
	var hud := get_tree().get_first_node_in_group("hud")
	if hud and hud.has_method("show_float_text"):
		var cam := get_viewport().get_camera_3d()
		if cam:
			var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
			hud.show_float_text("-" + str(roundi(actual_damage)), scr, Color.RED)
	
	if PlayerData.health <= 0:
		PlayerData.end_ultimate()
		PlayerData.heal(PlayerData.max_health)
		
		var spawn_pos = _respawn_point
		if PlayerData.has_saved_position:
			spawn_pos = PlayerData.player_position
			
		global_position = spawn_pos
		velocity = Vector3.ZERO
		
		if hud and hud.has_method("show_float_text"):
			var cam := get_viewport().get_camera_3d()
			if cam:
				var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
				hud.show_float_text("RESPAWNED", scr, Color.RED)

func _process_auto_heal(delta: float) -> void:
	_time_since_combat += delta
	if _time_since_combat >= 5.0:
		_heal_timer += delta
		if _heal_timer >= 2.0:
			_heal_timer -= 2.0
			if PlayerData.health < PlayerData.max_health:
				var heal_amount := 5.0 * PlayerData.get_health_recovery_multiplier()
				PlayerData.heal(heal_amount)
				# Visual feedback for heal
				var hud := get_tree().get_first_node_in_group("hud")
				if hud and hud.has_method("show_float_text"):
					var cam := get_viewport().get_camera_3d()
					if cam:
						var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
						hud.show_float_text("+%d" % roundi(heal_amount), scr, Color.GREEN)

func _activate_ultimate() -> void:
	if _adaptation.activate():
		AudioManager.play_sfx("level_up")

func use_secondary_skill() -> bool:
	if PlayerData.active_species == "water_monitor" and not _skill2_animation.is_empty() and animation_player:
		if not _is_using_skill:
			_is_using_skill = true
			animation_player.play(_skill2_animation, 0.1)
			get_tree().create_timer(animation_player.get_animation(_skill2_animation).length).timeout.connect(func():
				_is_using_skill = false
			)
	return _adaptation.use_skill2()

func _find_mesh(node: Node) -> MeshInstance3D:
	for child in node.get_children():
		if child is MeshInstance3D:
			return child
		var result = _find_mesh(child)
		if result != null:
			return result
	return null

# ── Splashdown Jump Mechanics ────────────────────────────────────────────────

func start_aiming_jump() -> void:
	if input_locked or PlayerData.active_species != "frog": return
	if not is_on_floor() or is_jumping: return
	
	if PlayerData.stamina < jump_stamina_cost * PlayerData.ultimate_effect("stamina_cost"):
		AudioManager.play_sfx("error", 1.0, 5.0)
		return
		
	is_aiming_jump = true
	_aim_offset = Vector3.ZERO
	_reticle.visible = true
	_reticle.modulate = Color(0.2, 0.6, 1.0, 1.0)
	_reticle.global_position = global_position
	jump_target_pos = global_position
	
func update_aim_jump(drag_vec: Vector2, is_cancelled: bool = false) -> void:
	if not is_aiming_jump: return
	var aim_range = 8.0
	var offset_dir := Vector3(drag_vec.x, 0, drag_vec.y)
	
	var cam = get_viewport().get_camera_3d()
	if cam and "view_mode" in cam and cam.view_mode == 1: # THIRD_PERSON
		offset_dir = offset_dir.rotated(Vector3.UP, cam.global_rotation.y)
		
	_aim_offset = offset_dir * aim_range
	jump_target_pos = global_position + _aim_offset
	jump_target_pos.y = global_position.y
	_reticle.global_position = jump_target_pos
	
	if is_cancelled:
		_reticle.modulate = Color(1.0, 0.2, 0.2, 1.0) # Turn red if cancelling
	else:
		_reticle.modulate = Color(0.2, 0.6, 1.0, 1.0) # Normal blue

func cancel_aiming_jump() -> void:
	_kb_aiming_jump = false
	if not is_aiming_jump: return
	is_aiming_jump = false
	_reticle.visible = false
	
	var hud := get_tree().get_first_node_in_group("hud")
	if hud and hud.has_method("show_float_text"):
		var cam := get_viewport().get_camera_3d()
		if cam:
			var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
			hud.show_float_text("CANCELLED", scr, Color(0.7, 0.7, 0.7))

func execute_splash_jump(is_quick_tap: bool) -> void:
	if not is_aiming_jump: return
	is_aiming_jump = false
	_reticle.visible = false
	
	if is_quick_tap:
		jump_target_pos = global_position
		
	# Instantly snap frog rotation to face the jump target
	var to_target = jump_target_pos - global_position
	to_target.y = 0
	if to_target.length() > 0.1:
		rotation.y = atan2(to_target.x, to_target.z)
	
	if not is_on_floor():
		var hud := get_tree().get_first_node_in_group("hud")
		if hud and hud.has_method("show_float_text"):
			var cam := get_viewport().get_camera_3d()
			if cam:
				var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
				hud.show_float_text("TOO LATE!", scr, Color.GRAY)
		return
		
	if not PlayerData.use_stamina(jump_stamina_cost * PlayerData.ultimate_effect("stamina_cost")):
		AudioManager.play_sfx("error", 1.0, 5.0)
		return
		
	is_jumping = true
	AudioManager.play_sfx("jump", randf_range(0.9, 1.1))
	
	if is_quick_tap:
		velocity.x = 0.0
		velocity.z = 0.0
		velocity.y = jump_velocity
	else:
		var dist = global_position.distance_to(jump_target_pos)
		var t = 0.8 # Fixed hang time
		velocity.y = (gravity * t) / 2.0
		
		var dir = global_position.direction_to(jump_target_pos)
		var h_speed = dist / t
		velocity.x = dir.x * h_speed
		velocity.z = dir.z * h_speed
		
		rotation.y = atan2(dir.x, dir.z)
		
	if animation_player:
		animation_player.stop()

func _trigger_splashdown_aoe() -> void:
	_time_since_combat = 0.0
	_heal_timer = 0.0
	var splash_radius = 4.5
	var splash_damage = PlayerData.attack_power * 1.8
	
	# Visual feedback
	var hud := get_tree().get_first_node_in_group("hud")
	if hud and hud.has_method("show_float_text"):
		var cam := get_viewport().get_camera_3d()
		if cam:
			var scr := cam.unproject_position(global_position + Vector3(0, 1.5, 0))
			hud.show_float_text("SPLASH!", scr, Color.CYAN)
			
	var hit_any = false
	for enemy in get_tree().get_nodes_in_group("enemies"):
		if enemy.has_method("take_damage") and not enemy.get("is_dead"):
			var dist = global_position.distance_to(enemy.global_position)
			if dist <= splash_radius:
				enemy.take_damage(splash_damage * PlayerData.get_ultimate_damage_multiplier())
				_spawn_hit_particles(enemy.global_position, 1.5)
				hit_any = true
				
	if hit_any:
		_apply_hit_stop(0.08, 0.05)
		var cam = get_viewport().get_camera_3d()
		if cam and cam.has_method("add_trauma"):
			cam.add_trauma(0.6)
			
	# Cleanse Toxic Sludge
	for sludge in get_tree().get_nodes_in_group("toxic_sludge"):
		if sludge.has_method("cleanse"):
			var dist = global_position.distance_to(sludge.global_position)
			if dist <= splash_radius + 2.0: # slightly larger cleanse radius
				sludge.cleanse()

## Finds the closest valid target in a group. Cleanup targets are queried
## separately so a nearby rat cannot steal an attack intended for trash.
func _find_closest_target_in_group(group_name: String, attack_range: float) -> Node3D:
	var closest_target: Node3D = null
	var closest_distance := attack_range

	for candidate in get_tree().get_nodes_in_group(group_name):
		if not (candidate is Node3D):
			continue
		if not candidate.has_method("take_damage") or candidate.get("is_dead"):
			continue

		var target_pos = _get_target_position(candidate as Node3D)
		var distance := global_position.distance_to(target_pos)
		if distance < closest_distance:
			closest_target = candidate as Node3D
			closest_distance = distance

	return closest_target

func _get_target_position(candidate: Node3D) -> Vector3:
	if candidate.has_method("get_target_position"):
		return candidate.get_target_position()
		
	# Automatically calculate the visual center of the meshes for badly aligned trash
	if candidate.is_in_group("trash"):
		var meshes = _find_all_meshes(candidate)
		if meshes.size() > 0:
			var wmin := Vector3(INF, INF, INF)
			var wmax := Vector3(-INF, -INF, -INF)
			for mesh in meshes:
				var aabb = mesh.get_aabb()
				for x in [aabb.position.x, aabb.end.x]:
					for y in [aabb.position.y, aabb.end.y]:
						for z in [aabb.position.z, aabb.end.z]:
							var wp = mesh.global_transform * Vector3(x, y, z)
							wmin.x = minf(wmin.x, wp.x)
							wmin.y = minf(wmin.y, wp.y)
							wmin.z = minf(wmin.z, wp.z)
							wmax.x = maxf(wmax.x, wp.x)
							wmax.y = maxf(wmax.y, wp.y)
							wmax.z = maxf(wmax.z, wp.z)
			if wmin.x != INF:
				return (wmin + wmax) * 0.5
				
	return candidate.global_position

func _find_all_meshes(node: Node) -> Array[MeshInstance3D]:
	var result: Array[MeshInstance3D] = []
	if node is MeshInstance3D and node.visible:
		result.append(node)
	for child in node.get_children():
		result.append_array(_find_all_meshes(child))
	return result

func _find_attack_target(attack_range: float) -> Node3D:
	var trash_target := _find_closest_target_in_group("trash", attack_range)
	if trash_target:
		return trash_target
	return _find_closest_target_in_group("enemies", attack_range)

func _attack() -> void:
	if input_locked or get_tree().paused or _is_using_skill or _basic_cooldown > 0.0: return
	
	if PlayerData.active_species == "water_monitor":
		_monitor_attack_toggle = not _monitor_attack_toggle
		if _monitor_attack_toggle and not _monitor_attack_right.is_empty():
			_attack_animation = _monitor_attack_right
		elif not _monitor_attack_left.is_empty():
			_attack_animation = _monitor_attack_left
	elif PlayerData.active_species == "salamander":
		_salamander_attack_toggle = not _salamander_attack_toggle
		if _salamander_attack_toggle and not _salamander_attack_right.is_empty():
			_attack_animation = _salamander_attack_right
		elif not _salamander_attack_left.is_empty():
			_attack_animation = _salamander_attack_left

	_basic_cooldown = 0.5 / PlayerData.ultimate_effect("attack_speed")
	print("[ATTACK DEBUG] _attack() entered. current_animation=", (animation_player.current_animation if animation_player else "null"),
		" is_playing=", (animation_player.is_playing() if animation_player else "null"),
		" loop_mode=", (animation_player.get_animation(_attack_animation).loop_mode if animation_player and not _attack_animation.is_empty() and animation_player.get_animation(_attack_animation) else "null"))
	if animation_player and not _attack_animation.is_empty() and animation_player.current_animation == _attack_animation and animation_player.is_playing():
		print("[ATTACK DEBUG] _attack() blocked — already playing")
		return

	_time_since_combat = 0.0
	_heal_timer = 0.0
	if animation_player:
		# Re-assert this every time rather than trusting the one-time _ready()
		# setup: this Animation resource is shared (loaded from the same .glb)
		# across every instance of the Frog model, so any other code touching
		# it — e.g. an NPC using the same model — can silently flip this back
		# to looping. See native_frog.gd for the actual case that caused this.
		var attack_anim = animation_player.get_animation(_attack_animation) if not _attack_animation.is_empty() else null
		if attack_anim:
			attack_anim.loop_mode = Animation.LOOP_NONE
			animation_player.play(_attack_animation, 0.1, 2.0 * PlayerData.ultimate_effect("attack_speed"))
			print("[ATTACK DEBUG] play() called for attack animation")
		
	AudioManager.play_sfx("lunge", randf_range(0.9, 1.1))
		
	# Show visual range
	var attack_range = 4.0
	_show_attack_range(attack_range, Color(1.0, 0.2, 0.2))
	
	# Cleanup objects take priority over enemies while the player is nearby.
	var damage = DamageCalculator.calculate_player_damage(PlayerData.attack_power * PlayerData.get_ultimate_damage_multiplier(), 1.0)
	var closest_enemy := _find_attack_target(attack_range)
	var closest_dist: float = attack_range
	if closest_enemy:
		closest_dist = global_position.distance_to(closest_enemy.global_position)
					
	
	if closest_enemy:
		# Auto-aim: Snap rotation to face the target
		var to_enemy = global_position.direction_to(closest_enemy.global_position)
		rotation.y = atan2(to_enemy.x, to_enemy.z)
		
		# Dash towards enemy if they are further away than 1.5 units
		if closest_dist > 1.5:
			var target_pos = closest_enemy.global_position - to_enemy * 1.5
			target_pos.y = global_position.y
			var dash_tween = create_tween()
			dash_tween.tween_property(self, "global_position", target_pos, 0.1)
		
		# Deal damage
		closest_enemy.take_damage(damage)
		_spawn_hit_particles(closest_enemy.global_position, 1.0)
		_apply_hit_stop(0.05, 0.1)
		var cam = get_viewport().get_camera_3d()
		if cam and cam.has_method("add_trauma"):
			cam.add_trauma(0.3)
	
	pass

func _skill1() -> void:
	if input_locked or get_tree().paused or _is_using_skill or _skill1_cooldown_timer > 0.0:
		return
		
	if PlayerData.active_species != "frog":
		_skill1_cooldown_timer = (12.0 if PlayerData.active_species == "salamander" else 5.0) * PlayerData.get_cooldown_multiplier()
		PlayerData.skill1_cooldown_started.emit(_skill1_cooldown_timer)
		
		if not _skill1_animation.is_empty() and animation_player:
			_is_using_skill = true
			animation_player.play(_skill1_animation, 0.1)
			get_tree().create_timer(animation_player.get_animation(_skill1_animation).length).timeout.connect(func():
				_is_using_skill = false
				_update_animation(Vector3.ZERO)
			)
			
		_adaptation.use_skill1()
		return
	_is_using_skill = true
	_skill1_cooldown_timer = 3.0 * PlayerData.get_cooldown_multiplier()
	PlayerData.skill1_cooldown_started.emit(_skill1_cooldown_timer)
	
	_time_since_combat = 0.0
	_heal_timer = 0.0
	AudioManager.play_sfx("whip", randf_range(0.9, 1.1))
	
	var attack_range = 5.0
	_show_attack_range(attack_range, Color(0.2, 0.6, 1.0))
	
	# Sticky Tongue Whip also prioritizes nearby cleanup targets.
	var damage = DamageCalculator.calculate_player_damage(PlayerData.attack_power * PlayerData.get_ultimate_damage_multiplier(), 1.5)
	var closest_enemy := _find_attack_target(attack_range)
					
	if closest_enemy:
		# Auto-aim: Snap rotation to face the target
		var to_enemy = global_position.direction_to(closest_enemy.global_position)
		rotation.y = atan2(to_enemy.x, to_enemy.z)
		
		# Deal damage
		closest_enemy.take_damage(damage)
		_spawn_hit_particles(closest_enemy.global_position, 1.2)
		_apply_hit_stop(0.06, 0.1)
		var cam = get_viewport().get_camera_3d()
		if cam and cam.has_method("add_trauma"):
			cam.add_trauma(0.4)
		
		# Visual Tongue Animation
		_animate_tongue(closest_enemy.global_position)
	else:
		# If no enemy, just shoot tongue forward (+Z is character forward)
		var target_pos = global_position + global_transform.basis.z * 5.0
		_animate_tongue(target_pos)
	
	pass

func _animate_tongue(target_pos: Vector3) -> void:
	var tongue_pivot = Node3D.new()
	get_tree().current_scene.add_child(tongue_pivot)
	
	# Start slightly forward and up from the center to match the mouth
	var start_pos = global_position + Vector3(0, 0.5, 0) + global_transform.basis.z * 0.6
	target_pos.y += 0.5
	tongue_pivot.global_position = start_pos
	
	if start_pos.distance_to(target_pos) > 0.1:
		tongue_pivot.look_at(target_pos, Vector3.UP)
	
	var tongue_mesh = MeshInstance3D.new()
	var mat = StandardMaterial3D.new()
	mat.albedo_color = Color(1.0, 0.3, 0.5) # Pink tongue
	mat.roughness = 0.2
	var mesh = CylinderMesh.new()
	mesh.top_radius = 0.15
	mesh.bottom_radius = 0.15
	mesh.height = 1.0
	tongue_mesh.mesh = mesh
	tongue_mesh.material_override = mat
	
	tongue_pivot.add_child(tongue_mesh)
	tongue_mesh.rotation.x = PI / 2.0
	tongue_mesh.position = Vector3(0, 0, -0.5)
	
	var dist = start_pos.distance_to(target_pos)
	tongue_pivot.scale.z = 0.01
	
	var tween = create_tween()
	# Extend
	tween.tween_property(tongue_pivot, "scale:z", dist, 0.1)
	# Retract
	tween.tween_property(tongue_pivot, "scale:z", 0.01, 0.1).set_delay(0.05)
	tween.finished.connect(func():
		tongue_pivot.queue_free()
		_is_using_skill = false
	)

func _show_attack_range(radius: float, color: Color) -> void:
	var mesh_inst = MeshInstance3D.new()
	var torus = TorusMesh.new()
	torus.inner_radius = radius - 0.15
	torus.outer_radius = radius
	torus.rings = 32
	torus.ring_segments = 8
	mesh_inst.mesh = torus
	
	var mat = StandardMaterial3D.new()
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(color.r, color.g, color.b, 0.8)
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = 2.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh_inst.material_override = mat
	
	get_tree().current_scene.add_child(mesh_inst)
	mesh_inst.global_position = global_position + Vector3(0, 0.1, 0)
	
	# Animate expanding and fading out
	mesh_inst.scale = Vector3(0.1, 1.0, 0.1)
	
	var tween = create_tween().set_parallel(true)
	tween.tween_property(mesh_inst, "scale", Vector3(1.0, 1.0, 1.0), 0.15).set_trans(Tween.TRANS_QUART).set_ease(Tween.EASE_OUT)
	tween.tween_property(mat, "albedo_color:a", 0.0, 0.35).set_delay(0.05)
	
	tween.chain().tween_callback(mesh_inst.queue_free)


# ── Game Feel (Juice) ─────────────────────────────────────────────────────────

func _apply_hit_stop(duration: float = 0.05, time_scale: float = 0.1) -> void:
	Engine.time_scale = time_scale
	var timer = get_tree().create_timer(duration, true, false, true)
	timer.timeout.connect(func():
		Engine.time_scale = 1.0
	)

func _spawn_hit_particles(pos: Vector3, scale_mult: float = 1.0) -> void:
	var particles = GPUParticles3D.new()
	var mat = StandardMaterial3D.new()
	mat.albedo_color = Color(0.2, 0.9, 0.4) # Bright green slime
	mat.emission_enabled = true
	mat.emission = Color(0.2, 0.9, 0.4)
	mat.emission_energy_multiplier = 2.0
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	
	var mesh = SphereMesh.new()
	mesh.radius = 0.1
	mesh.height = 0.2
	particles.draw_pass_1 = mesh
	particles.material_override = mat
	
	var p_mat = ParticleProcessMaterial.new()
	p_mat.direction = Vector3(0, 1, 0)
	p_mat.spread = 90.0
	p_mat.initial_velocity_min = 3.0 * scale_mult
	p_mat.initial_velocity_max = 6.0 * scale_mult
	p_mat.scale_min = 0.5 * scale_mult
	p_mat.scale_max = 1.5 * scale_mult
	p_mat.gravity = Vector3(0, -9.8, 0)
	
	particles.process_material = p_mat
	particles.emitting = true
	particles.one_shot = true
	particles.explosiveness = 0.9
	particles.amount = int(10 * scale_mult)
	particles.lifetime = 0.6
	
	get_tree().current_scene.add_child(particles)
	particles.global_position = pos
	
	var timer = get_tree().create_timer(1.0, false)
	timer.timeout.connect(particles.queue_free)

# ── Animation ────────────────────────────────────────────────────────────────

func _update_animation(direction: Vector3) -> void:
	if animation_player == null:
		return

	if not _attack_animation.is_empty() and animation_player.current_animation == _attack_animation and animation_player.is_playing():
		return

	var target_anim: String

	if not is_on_floor():
		# In the air → play jump (holds on last frame until landing)
		target_anim = anim_jump
		if animation_player:
			var anim = animation_player.get_animation(target_anim)
			if anim: anim.loop_mode = Animation.LOOP_NONE
	elif direction != Vector3.ZERO:
		# Moving on the ground → walk cycle
		target_anim = anim_walk
		if animation_player:
			var anim = animation_player.get_animation(target_anim)
			if anim: anim.loop_mode = Animation.LOOP_LINEAR
	elif not anim_idle.is_empty():
		# Standing still → idle breathing
		target_anim = anim_idle
	else:
		# Salamander has no idle clip; preserve its imported rest pose.
		animation_player.pause()
		return

	# Only switch if the animation actually changed or if a ground animation stopped playing
	var should_play = animation_player.current_animation != target_anim
	if is_on_floor() and not animation_player.is_playing():
		should_play = true

	if should_play and not target_anim.is_empty() and animation_player.has_animation(target_anim):
		print("[ANIM DEBUG] _update_animation playing '", target_anim, "' (was '", animation_player.current_animation, "')")
		animation_player.play(target_anim, anim_blend_time)

	# ── Sync Animation Speed ──────────────────────────────────────────────────
	if not is_on_floor() and target_anim == anim_jump:
		# Scale the big jump animation to perfectly match the physical air time!
		if animation_player:
			var anim = animation_player.get_animation(target_anim)
			if anim:
				var air_time := (2.0 * jump_velocity) / gravity
				if air_time > 0.0:
					animation_player.speed_scale = anim.length / air_time
	elif target_anim == anim_walk:
		var current_s := get_species_speed()
		if PlayerData.active_species == "salamander":
			# Salamander needs a slightly different ratio to stop foot sliding
			animation_player.speed_scale = clamp(current_s / 2.0, 0.5, 4.0)
		else:
			# Scale walking hop to movement speed, doubled for faster animation
			animation_player.speed_scale = clamp((current_s / 2.5) * 1.2, 0.5, 4.0)
	else:
		# Idle
		animation_player.speed_scale = 1.0

func _ensure_keyboard_actions() -> void:
	_ensure_action_keys("move_up", [KEY_W, KEY_UP])
	_ensure_action_keys("move_down", [KEY_S, KEY_DOWN])
	_ensure_action_keys("move_left", [KEY_A, KEY_LEFT])
	_ensure_action_keys("move_right", [KEY_D, KEY_RIGHT])
	_ensure_action_keys("attack", [KEY_J, KEY_Z])
	_ensure_action_keys("skill1", [KEY_K, KEY_Q])
	_ensure_action_keys("skill2", [KEY_SPACE, KEY_L])
	_ensure_action_keys("ultimate", [KEY_R, KEY_U])
	_ensure_action_keys("interact", [KEY_E, KEY_F])

func _ensure_action_keys(action_name: String, keys: Array) -> void:
	if not InputMap.has_action(action_name):
		InputMap.add_action(action_name)
	for key in keys:
		var exists := false
		for ev in InputMap.action_get_events(action_name):
			if ev is InputEventKey and (ev.physical_keycode == key or ev.keycode == key):
				exists = true
				break
		if not exists:
			var event := InputEventKey.new()
			event.physical_keycode = key
			InputMap.action_add_event(action_name, event)

func _is_gameplay_input_blocked() -> bool:
	if get_tree().paused:
		return true
	if get_tree().get_first_node_in_group("knowledge_popup") != null:
		return true
	if get_tree().get_first_node_in_group("progression_menu") != null:
		return true
	var hud := get_tree().get_first_node_in_group("hud")
	if hud:
		if hud.get("_tut_active"):
			return true
		if hud.get("_menu_open"):
			return true
		var sub_panel = hud.get("_subtitle_panel")
		if sub_panel and sub_panel.visible and sub_panel.modulate.a > 0.3:
			return true
		var genome_panel = hud.get("_genome_popup_panel")
		if genome_panel and genome_panel.visible and genome_panel.modulate.a > 0.3:
			return true
		var quest_panel = hud.get("_quest_panel")
		if quest_panel and quest_panel.visible:
			return true
		var quest_log_panel = hud.get("_quest_log_panel")
		if quest_log_panel and quest_log_panel.visible:
			return true
	return false

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_Y:
			var frogs = get_tree().get_nodes_in_group("npc_frog")
			var generic_frogs = []
			for f in frogs:
				if "is_main_quest" in f and not f.is_main_quest:
					generic_frogs.append(f)
			
			if generic_frogs.size() > 1:
				for i in range(generic_frogs.size() - 1):
					generic_frogs[i].is_helped = true
					generic_frogs[i].visible = false
				
				PlayerData.total_frogs = frogs.size()
				PlayerData.frogs_helped = PlayerData.total_frogs - 1
				
				var hud = get_tree().get_first_node_in_group("hud")
				if hud and hud.has_method("show_subtitle"):
					hud.show_subtitle("DEBUG CHEAT ACTIVATED", "All frogs except ONE have been instantly found! Go find the last one!", 4.0)
