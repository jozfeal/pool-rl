class_name Cue
extends Node2D

@export var cue_ball: Ball
@export var max_power: float = 2500
## If true, mouse clicks shoot and agent shots are ignored.
@export var human_control: bool = false

signal shot_requested(direction: Vector2, power: float)

## True while the cue is waiting for the next shot.
var is_aiming: bool = false

## Shoots the cue ball in the specified direction [param dir]
## and with the percentage of [member max_power] given by [param power]. 
func shoot(direction: Vector2, power: float) -> void:
	var impulse: Vector2 = direction.normalized() * \
			(max_power * clampf(power, 0.0, 1.0) * cue_ball.mass)
	cue_ball.apply_central_impulse(impulse)

## Waits for a shot request, then shoots.
func aim() -> void:
	is_aiming = true
	var shot: Array = await shot_requested
	shoot(shot[0], shot[1])

## Requests a shot. Ignored unless the cue is currently waiting for one.
func request_shot(direction: Vector2, power: float) -> void:
	if not is_aiming:
		return
	is_aiming = false
	shot_requested.emit(direction, power)

func _input(_event: InputEvent) -> void:
	if human_control and Input.is_action_just_pressed("click"):
		var dir: Vector2 = cue_ball.global_position.direction_to(get_global_mouse_position())
		request_shot(dir, 1.0)
