class_name Ball
extends RigidBody2D

## How the ball will be treated for the game rules.
enum Type { 
	CUE,
	EIGHT,
	SOLID,
	STRIPE
}

## How the ball will be treated for the game rules.
@export var type: Type

## Determines the minimum speed in px/s for the ball to be stopped.
## Speeds up RL training.
const STOP_TRESH: float = 15.0

## Maximum speed in px/s. Keeps the ball from tunnelling through walls.
## At 60 ticks/s, 2500 px/s is about 42 px of travel per tick.
const MAX_SPEED: float = 2500.0

func _integrate_forces(state: PhysicsDirectBodyState2D) -> void:
	if state.linear_velocity.length() < STOP_TRESH:
		state.linear_velocity = Vector2.ZERO
	else:
		if state.linear_velocity.length() > MAX_SPEED:
			state.linear_velocity = state.linear_velocity.limit_length(MAX_SPEED)
