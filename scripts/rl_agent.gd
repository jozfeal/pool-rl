class_name RLAgent
extends AIController2D

@export var manager: Manager
@export var player_index: int = 0

func get_obs() -> Dictionary:
	return {"obs": manager.get_observation(player_index)}

func get_reward() -> float:
	return reward

func get_action_space() -> Dictionary:
	return {
		"shot": {"size": 2, "action_type": "continuous"},
	}

func set_action(action) -> void:
	# Convert [-1, 1] into [0, TAU]
	var angle: float = (action["shot"][0] + 1.0) * PI
	# Convert [-1, 1] into [0, 1]
	var power: float = (action["shot"][1] + 1.0) * 0.5
	manager.agent_shoot(player_index, angle, power)

func get_obs_space() -> Dictionary:
	return {
		"obs": {
			"size": [manager.get_obs_size()],
			"space": "box"
		},
	}
