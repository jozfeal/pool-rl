class_name Manager
extends Node

@export var player_info: Label
@export var cue: Cue
@export var cue_ball: Ball
@export var eight_ball: Ball
@export var solids: Array[Ball]
@export var stripes: Array[Ball]
@export var pockets: Array[Pocket] ## All six pockets, used for the aiming reward.
@export var cue_marker: Marker2D
@export var eight_marker: Marker2D
@export var edge_marker_1: Marker2D
@export var edge_marker_2: Marker2D
@export var rack_markers: Array[Marker2D]
@export var agents: Array[RLAgent] ## Index = player index. Size 2.
## Start a new game automatically when one ends (needed for training).
@export var auto_restart: bool = true

@onready var tree: SceneTree = get_tree()

var stats: Dictionary = {}

const UNCLAIMED: int = -1
const DRAW: int = -1 ## Passed to game_over when the shot cap ends the game.

## Playable table size in pixels, used to normalise ball positions.
const TABLE_SIZE: Vector2 = Vector2(1270.0, 635.0)
## World position of the table's top-left corner. Change this if your table isn't at the origin.
const TABLE_TOP_LEFT: Vector2 = Vector2(165, 482.5)

# First-hit rewards
const REWARD_OWN_FIRST: float = 0
const PENALTY_WRONG_FIRST: float = 0
## Applies whether or not types are claimed, so whiffing is never free.
const PENALTY_NO_CONTACT: float = 0
## Open table only: hitting a solid or stripe first.
const REWARD_OPEN_CONTACT: float = 0
## Open table only: hitting the eight ball first.
const PENALTY_OPEN_EIGHT_FIRST: float = 0
# Pocketing rewards (per ball, so they stack within a shot)
const REWARD_POCKET_OWN: float = 0.5
const PENALTY_POCKET_OPPONENT: float = -0.5
const REWARD_BREAK_POCKET: float = 0.5
const PENALTY_SCRATCH: float = -1.0
## Claim reward = (opponent's balls left - own balls left) * this.
## Positive when claiming the type with fewer balls left on the table.
const CLAIM_REWARD_PER_BALL: float = 0
# Shaping rewards
## Given to the shooter on every shot, rewards finishing quickly.
const SHOT_PENALTY: float = -0.01
## Multiplier for the aiming reward (change in potential after a shot).
const AIM_SHAPING_SCALE: float = 0
# Terminal rewards
const WIN_REWARD: float = 10.0
const LOSS_REWARD: float = -10.0
## Given to both agents when the game hits the shot cap.
## Must be worse than LOSS_REWARD, otherwise stalling beats losing.
const DRAW_PENALTY: float = -8.0
## Total shots (both players) before the game is declared a draw.
const MAX_SHOTS_PER_GAME: int = 250

## How far past the outermost pockets a ball can be before it counts as off the table.
const OFF_TABLE_MARGIN: float = 80.0

signal shot_rewarded(player: int, reward: float)
signal game_over(winner: int)

var current_player: int = 0
var player_types: Array[int] = [UNCLAIMED, UNCLAIMED]
var is_break: bool = true
var first_hit: Ball = null
var all_balls: Array[Ball] = []
var shots_this_game: int = 0

func _ready() -> void:
	# Fixed ordering so the observation layout never changes
	all_balls = [cue_ball, eight_ball]
	all_balls.append_array(solids)
	all_balls.append_array(stripes)
	
	# Required for body_entered to fire on a RigidBody2D
	cue_ball.contact_monitor = true
	cue_ball.max_contacts_reported = 4
	cue_ball.body_entered.connect(_on_cue_ball_body_entered)
	
	shot_rewarded.connect(_on_shot_rewarded)
	game_over.connect(_on_game_over)
	
	run_game()

func _unhandled_input(_event: InputEvent) -> void:
	if Input.is_action_just_pressed("restart"):
		reset_game()

## Sets all balls as active and removes any pocketed balls.
func reset_game() -> void:
	# Let the pockets' deferred freeze and move calls run first
	await tree.physics_frame
	await tree.physics_frame
	
	for ball: Ball in tree.get_nodes_in_group("pocketed"):
		ball.remove_from_group("pocketed")
		ball.visible = true
		ball.set_deferred("freeze", false)
	for ball: Ball in tree.get_nodes_in_group("balls"):
		ball.add_to_group("active")
	
	# Let the bodies switch back to rigid mode before moving them
	await tree.physics_frame
	
	for ball: Ball in tree.get_nodes_in_group("balls"):
		ball.linear_velocity = Vector2.ZERO
		ball.angular_velocity = 0.0
	
	# Reset turn state
	current_player = 0
	player_types = [UNCLAIMED, UNCLAIMED]
	is_break = true
	shots_this_game = 0
	reset_stats()
	rack()
	
	# Let the new transforms settle before anyone shoots
	await tree.physics_frame
	await tree.physics_frame
	for ball: Ball in tree.get_nodes_in_group("balls"):
		ball.sleeping = false

## Clears the per-game counters.
func reset_stats() -> void:
	stats = {"pocketed": 0, "scratches": 0, "good_first_hits": 0, "bad_first_hits": 0, "no_contact": 0}

## Counts what happened on the shot that was just taken.
func record_shot_stats(pocketed: Array[Ball], target: int) -> void:
	for ball: Ball in pocketed:
		if ball.type == Ball.Type.SOLID or ball.type == Ball.Type.STRIPE:
			stats.pocketed += 1
	if pocketed.has(cue_ball):
		stats.scratches += 1
	if first_hit == null:
		stats.no_contact += 1
	elif get_first_hit_reward(target) > 0.0:
		stats.good_first_hits += 1
	else:
		stats.bad_first_hits += 1

## Places the cue ball on the break line and racks the rest of the balls.
func rack() -> void:
	# Balls that always have the same racking position
	teleport_ball(cue_ball, cue_marker.global_position)
	teleport_ball(eight_ball, eight_marker.global_position)
	
	var rack_balls: Array[Ball] = solids.duplicate()
	rack_balls.append_array(stripes)
	
	# Assigns a random ball from each type to the two edge positions
	var edge_ball_one: Ball = rack_balls.pick_random()
	rack_balls.erase(edge_ball_one)
	teleport_ball(edge_ball_one, edge_marker_1.global_position)
	
	var edge_two_array: Array[Ball] = solids
	if edge_ball_one.type == Ball.Type.SOLID:
		edge_two_array = stripes
	
	var edge_ball_two: Ball = edge_two_array.pick_random()
	rack_balls.erase(edge_ball_two)
	teleport_ball(edge_ball_two, edge_marker_2.global_position)
	
	for mark: Marker2D in rack_markers:
		var ball: Ball = rack_balls.pick_random()
		rack_balls.erase(ball)
		teleport_ball(ball, mark.global_position)

## Teleports a ball to the given position while avoiding physics interpolation.
func teleport_ball(ball: Ball, to: Vector2) -> void:
	# Apply the transform directly to the physics server to bypass CCD
	PhysicsServer2D.body_set_state(
		ball.get_rid(),
		PhysicsServer2D.BODY_STATE_TRANSFORM,
		Transform2D(0.0, to)
	)
	ball.global_transform = Transform2D(0.0, to)
	ball.reset_physics_interpolation()

## Returns true only if all active balls have stopped moving.
func balls_stationary() -> bool:
	for ball: Ball in tree.get_nodes_in_group("balls"):
		if ball.is_in_group("pocketed"):
			continue
		if ball.linear_velocity.length() >= Ball.STOP_TRESH:
			return false
	return true

## Waits for physics to register the shot, then for all balls to stop.
func wait_for_balls_to_stop() -> void:
	# Let at least one physics frame pass so the impulse has been applied.
	await tree.physics_frame
	await tree.physics_frame
	while not balls_stationary():
		await tree.physics_frame

## Records the first ball the cue ball touches during a shot. Cushions are ignored.
func _on_cue_ball_body_entered(body: Node) -> void:
	if first_hit == null and body is Ball:
		first_hit = body

## Treats any ball that left the table without entering a pocket as pocketed.
func recover_escaped_balls() -> void:
	if pockets.is_empty():
		return
	var bounds := Rect2(pockets[0].global_position, Vector2.ZERO)
	for pocket: Pocket in pockets:
		bounds = bounds.expand(pocket.global_position)
	bounds = bounds.grow(OFF_TABLE_MARGIN)
	
	for ball: Ball in tree.get_nodes_in_group("balls"):
		if ball.is_in_group("pocketed"):
			continue
		if bounds.has_point(ball.global_position):
			continue
		ball.remove_from_group("active")
		ball.add_to_group("pocketed")
		ball.visible = false
		ball.linear_velocity = Vector2.ZERO
		ball.angular_velocity = 0.0
		ball.set_deferred("freeze", true)
		ball.set_deferred("global_position", Vector2(-100, -100))

## Returns the reward for the first ball hit.
## No contact is always penalised. On an open table, any solid or stripe is a good hit.
func get_first_hit_reward(shooter_target: int) -> float:
	if first_hit == null:
		return PENALTY_NO_CONTACT
	if shooter_target == UNCLAIMED:
		if first_hit.type == Ball.Type.EIGHT:
			return PENALTY_OPEN_EIGHT_FIRST
		return REWARD_OPEN_CONTACT
	if first_hit.type == shooter_target:
		return REWARD_OWN_FIRST
	return PENALTY_WRONG_FIRST

## Sends a reward to a player's agent through the shot_rewarded signal.
func give_reward(player: int, amount: float) -> void:
	if amount != 0.0:
		shot_rewarded.emit(player, amount)

## Gives the reward to the agent it was meant for.
func _on_shot_rewarded(player: int, reward: float) -> void:
	agents[player].reward += reward

## Win/loss/draw rewards, and marks the episode as finished for both agents.
func _on_game_over(winner: int) -> void:
	for i: int in agents.size():
		if winner == DRAW:
			agents[i].reward += DRAW_PENALTY
		else:
			agents[i].reward += WIN_REWARD if i == winner else LOSS_REWARD
		agents[i].done = true
		agents[i].needs_reset = true

## Ends the game. Returns true if a new game was started, false if the loop should stop.
func end_game(winner: int) -> bool:
	game_over.emit(winner) # rewards and done flags are applied here
	if auto_restart:
		await reset_game()
		return true
	return false

## True if this player may shoot right now.
func can_agent_shoot(player: int) -> bool:
	return player == current_player and cue.is_aiming and not cue.human_control

## Called by an agent's set_action. [param angle] is in radians, [param power] in 0..1.
func agent_shoot(player: int, angle: float, power: float) -> void:
	if can_agent_shoot(player):
		cue.request_shot(Vector2.from_angle(angle), power)

func get_obs_size() -> int:
	return all_balls.size() * 4 + 3

## Builds the observation from one player's perspective.
func get_observation(player: int) -> Array:
	var obs: Array = []
	var my_type: int = player_types[player]
	var opp_type: int = player_types[1 - player]
	
	for ball: Ball in all_balls:
		# Normaliszd to [-1, 1] across the table
		var p: Vector2 = (ball.global_position - TABLE_TOP_LEFT) / TABLE_SIZE * 2.0 - Vector2.ONE
		# 1 = player's type, -1 = opponent's type, 0 = unknown / cue / eight
		var relation: float = 0.0
		if my_type != UNCLAIMED:
			if ball.type == my_type:
				relation = 1.0
			elif ball.type == opp_type:
				relation = -1.0
		var pocketed: float = 1.0 if ball.is_in_group("pocketed") else 0.0
		obs.append_array([p.x, p.y, pocketed, relation])
	
	obs.append(1.0 if player == current_player else 0.0)
	obs.append(1.0 if my_type == UNCLAIMED else 0.0)
	obs.append(1.0 if get_target_type(player) == Ball.Type.EIGHT else 0.0)
	return obs

## Loops between turns until a player wins.
func run_game() -> void:
	reset_game()
	while true:
		var type_name: String = "Open"
		if player_types[current_player] != UNCLAIMED:
			type_name = Ball.Type.find_key(player_types[current_player])
		player_info.text = "Player: {player}\nType: {type}".format({
			"player": current_player,
			"type": type_name
		})
		
		var pocketed_before: Array[Ball] = get_pocketed_balls()
		var target_before: int = get_target_type(current_player)
		# The balls the aiming reward tracks, fixed before the shot so it stays consistent
		var aim_balls: Array[Ball] = get_target_balls(target_before)
		var potential_before: float = get_aim_potential(aim_balls)
		first_hit = null
		
		await cue.aim()
		await wait_for_balls_to_stop()
		recover_escaped_balls()
		shots_this_game += 1
		
		var newly_pocketed: Array[Ball] = get_pocketed_balls().filter(
			func(b: Ball) -> bool: return not pocketed_before.has(b)
		)
		record_shot_stats(newly_pocketed, target_before)
		
		# Scored before the eight ball check so the final shot still gets its reward
		give_reward(current_player, get_first_hit_reward(target_before))
		give_reward(current_player, SHOT_PENALTY)
		
		# Pocketing the eight ball ends the game
		if newly_pocketed.has(eight_ball):
			var scratched: bool = newly_pocketed.has(cue_ball)
			var won: bool = target_before == Ball.Type.EIGHT and not scratched
			var winner: int = current_player if won else 1 - current_player
			if await end_game(winner):
				continue
			break
		
		var keep_turn: bool = resolve_shot(newly_pocketed, target_before)
		# Runs after resolve_shot so a type claimed on this shot counts as "own"
		apply_pocket_rewards(newly_pocketed, is_break)
		
		# Aiming reward: how much closer the shooter's balls got to the pockets
		var potential_after: float = get_aim_potential(aim_balls)
		if not aim_balls.is_empty():
			give_reward(current_player, AIM_SHAPING_SCALE * (potential_after - potential_before))
		
		if newly_pocketed.has(cue_ball):
			await respawn_cue_ball()
		
		is_break = false
		if not keep_turn:
			current_player = 1 - current_player
		
		# Shot cap: declare a draw so games can't run forever
		if shots_this_game >= MAX_SHOTS_PER_GAME:
			if await end_game(DRAW):
				continue
			break

## The balls a player is aiming for given their target type.
## Empty while the table is open, so no aiming reward is given then.
func get_target_balls(target: int) -> Array[Ball]:
	var result: Array[Ball] = []
	match target:
		Ball.Type.SOLID:
			result.append_array(solids)
		Ball.Type.STRIPE:
			result.append_array(stripes)
		Ball.Type.EIGHT:
			result.append(eight_ball)
	return result

## Potential of the table for the given balls: 0 is the best (all pocketed), more negative is worse.
## Each ball contributes its distance to the nearest pocket, normalised by the table diagonal.
## A pocketed ball counts as distance 0.
func get_aim_potential(balls: Array[Ball]) -> float:
	var total: float = 0.0
	var max_dist: float = TABLE_SIZE.length()
	for ball: Ball in balls:
		if ball.is_in_group("pocketed"):
			continue
		var nearest: float = INF
		for pocket: Pocket in pockets:
			nearest = minf(nearest, ball.global_position.distance_to(pocket.global_position))
		total += nearest / max_dist
	return -total

## Rewards for what was pocketed on the shot that was just taken.
func apply_pocket_rewards(pocketed: Array[Ball], was_break: bool) -> void:
	if pocketed.has(cue_ball):
		give_reward(current_player, PENALTY_SCRATCH)
	
	var own_type: int = player_types[current_player]
	var own_count: int = 0
	var opponent_count: int = 0
	var object_count: int = 0
	for ball: Ball in pocketed:
		if ball.type != Ball.Type.SOLID and ball.type != Ball.Type.STRIPE:
			continue
		object_count += 1
		if own_type != UNCLAIMED:
			if ball.type == own_type:
				own_count += 1
			else:
				opponent_count += 1
	
	# On the break any pocketed ball is rewarded, no type is claimed from it
	if was_break:
		give_reward(current_player, object_count * REWARD_BREAK_POCKET)
		return
	
	give_reward(current_player, own_count * REWARD_POCKET_OWN)
	give_reward(current_player, opponent_count * PENALTY_POCKET_OPPONENT)

## Applies the rules for one shot. Returns true if the shooter goes again.
func resolve_shot(pocketed: Array[Ball], shooter_target: int) -> bool:
	# Scratch always passes the turn, no type is claimed
	if pocketed.has(cue_ball):
		return false
	
	var solid_count: int = 0
	var stripe_count: int = 0
	var own_count: int = 0
	for ball: Ball in pocketed:
		if ball.type == Ball.Type.SOLID:
			solid_count += 1
		elif ball.type == Ball.Type.STRIPE:
			stripe_count += 1
		if ball.type == shooter_target:
			own_count += 1
	
	# Break: any pocketed ball keeps the turn, but never claims a type
	if is_break:
		return solid_count + stripe_count > 0
	
	# Table is open
	if shooter_target == UNCLAIMED:
		if solid_count > 0 and stripe_count > 0:
			return true # both types: no claim, go again
		if solid_count > 0:
			claim_type(current_player, Ball.Type.SOLID)
			return true
		if stripe_count > 0:
			claim_type(current_player, Ball.Type.STRIPE)
			return true
		return false
	
	# Types are claimed: only pocketing your own type keeps the turn
	return own_count > 0

## Gives the player the type, and the opponent the opposite one.
## Rewards the claimer for taking the type with fewer balls left, and punishes the opposite.
func claim_type(player: int, type: Ball.Type) -> void:
	var other: Ball.Type = Ball.Type.STRIPE if type == Ball.Type.SOLID else Ball.Type.SOLID
	player_types[player] = type
	player_types[1 - player] = other
	
	var balls_left_diff: int = count_remaining(other) - count_remaining(type)
	give_reward(player, balls_left_diff * CLAIM_REWARD_PER_BALL)

## Number of balls of the given type still on the table.
func count_remaining(type: int) -> int:
	var group: Array[Ball] = solids if type == Ball.Type.SOLID else stripes
	var count: int = 0
	for ball: Ball in group:
		if not ball.is_in_group("pocketed"):
			count += 1
	return count

## Returns the type the player must currently shoot at.
## UNCLAIMED if the table is open, EIGHT once all their balls are pocketed.
func get_target_type(player: int) -> int:
	var type: int = player_types[player]
	if type == UNCLAIMED:
		return UNCLAIMED
	if count_remaining(type) > 0:
		return type
	return Ball.Type.EIGHT

func get_pocketed_balls() -> Array[Ball]:
	var result: Array[Ball] = []
	for ball: Ball in tree.get_nodes_in_group("pocketed"):
		result.append(ball)
	return result

## Puts the cue ball back on the break marker after a scratch.
func respawn_cue_ball() -> void:
	# Let the pocket's deferred freeze and move run first
	await tree.physics_frame
	await tree.physics_frame
	
	cue_ball.set_deferred("freeze", false)
	await tree.physics_frame
	
	cue_ball.linear_velocity = Vector2.ZERO
	cue_ball.angular_velocity = 0.0
	teleport_ball(cue_ball, cue_marker.global_position)
	cue_ball.visible = true
	cue_ball.remove_from_group("pocketed")
	cue_ball.add_to_group("active")
	cue_ball.sleeping = false
	
	await tree.physics_frame
	await tree.physics_frame
	cue_ball.sleeping = false
