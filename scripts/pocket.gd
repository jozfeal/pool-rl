class_name Pocket
extends Area2D

func _ready() -> void:
	body_entered.connect(ball_entered)

func ball_entered(ball: Ball) -> void:
	if not ball is Ball:
		return
	# Ignore repeat entries for a ball that is already pocketed
	if ball.is_in_group("pocketed"):
		return
	ball.remove_from_group("active")
	ball.add_to_group("pocketed")
	ball.visible = false
	ball.linear_velocity = Vector2.ZERO
	ball.angular_velocity = 0.0
	ball.set_deferred("freeze", true)
	ball.set_deferred("global_position", Vector2(-100, -100))
