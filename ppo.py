import argparse
import os
import pathlib

import numpy as np
import gymnasium as gym

from stable_baselines3 import PPO
from stable_baselines3.common.callbacks import CheckpointCallback
from stable_baselines3.common.vec_env.vec_monitor import VecMonitor
from stable_baselines3.common.vec_env import VecEnvWrapper

from godot_rl.wrappers.onnx.stable_baselines_export import export_model_as_onnx
from godot_rl.wrappers.stable_baselines_wrapper import StableBaselinesGodotEnv

class WrappedAngleActionWrapper(VecEnvWrapper):

    def __init__(self, venv):
        original_space = venv.action_space

        assert isinstance(original_space, gym.spaces.Box)
        assert original_space.shape == (2,)

        self.original_space = original_space

        # Widen only the angle dimension.
        low = original_space.low.copy()
        high = original_space.high.copy()

        low[0] = -1e6
        high[0] = 1e6

        action_space = gym.spaces.Box(
            low=low,
            high=high,
            dtype=np.float32
        )

        super().__init__(
            venv,
            observation_space=venv.observation_space,
            action_space=action_space
        )

    def reset(self):
        return self.venv.reset()

    def step_async(self, actions):
        actions = np.asarray(actions, dtype=np.float32).copy()

        # Wrap the angle into [-1, 1)
        actions[..., 0] = np.remainder(
            actions[..., 0] + 1.0, 2.0
        ) - 1.0

        # Keep power inside the original bounds
        actions[..., 1] = np.clip(
            actions[..., 1],
            self.original_space.low[1],
            self.original_space.high[1]
        )

        self.venv.step_async(actions)

    def step_wait(self):
        return self.venv.step_wait()

# ---------- Arguments ----------
parser = argparse.ArgumentParser(allow_abbrev=False)
parser.add_argument("--env_path", default=None, type=str,
                    help="The Godot binary to use, do not include for in editor training")
parser.add_argument("--experiment_dir", default="logs/sb3", type=str,
                    help="Directory for tensorboard logs and checkpoints")
parser.add_argument("--experiment_name", default="experiment", type=str,
                    help="Name of the experiment (used for logs and checkpoints)")
parser.add_argument("--seed", type=int, default=0, help="Seed of the experiment")
parser.add_argument("--resume_model_path", default=None, type=str,
                    help="A saved model or checkpoint to resume training or run inference from")
parser.add_argument("--save_model_path", default=None, type=str,
                    help="Where to save the model after training (.zip is added)")
parser.add_argument("--save_checkpoint_frequency", default=None, type=int,
                    help="If set, save a checkpoint every this many environment steps")
parser.add_argument("--onnx_export_path", default=None, type=str,
                    help="If set, export the model as an .onnx file after training")
parser.add_argument("--timesteps", default=1_000_000, type=int,
                    help="Number of environment steps to train for")
parser.add_argument("--inference", default=False, action="store_true",
                    help="Run a loaded model instead of training (needs --resume_model_path)")
parser.add_argument("--linear_lr_schedule", default=False, action="store_true",
                    help="Decrease the learning rate linearly to 0 over --timesteps")
parser.add_argument("--viz", action="store_true", default=False,
                    help="Show the game window (only applies when --env_path is set)")
parser.add_argument("--speedup", default=1, type=int, help="Physics speed multiplier")
parser.add_argument("--action_repeat", default=None, type=int,
                    help="Send an action every n frames. Uses the Sync node setting if not set")
parser.add_argument("--n_parallel", default=1, type=int,
                    help="Number of game instances to launch (needs --env_path if > 1)")
parser.add_argument("--learning_rate", default=0.0003, type=float, help="Learning rate")
parser.add_argument("--n_steps", default=64, type=int,
                    help="Steps per environment before each update. n_steps * n_envs must be divisible by batch_size")
parser.add_argument("--batch_size", default=64, type=int, help="Minibatch size")
parser.add_argument("--ent_coef", default=0.0001, type=float,
                    help="Entropy coefficient. Higher values make the policy explore more")
parser.add_argument("--clip_range", default=0.2, type=float,
                    help="Limits how much the policy can change per update")

args, extras = parser.parse_known_args()

# ---------- Checks ----------
checkpoint_dir = os.path.join(args.experiment_dir, args.experiment_name + "_checkpoints")
if args.save_checkpoint_frequency is not None and os.path.isdir(checkpoint_dir):
    raise RuntimeError(f"{checkpoint_dir} already exists. Use a different --experiment_name.")

if args.inference and args.resume_model_path is None:
    parser.error("Using --inference requires --resume_model_path to be set.")

# ---------- Environment ----------
env = StableBaselinesGodotEnv(
    env_path=args.env_path,
    show_window=args.viz,
    seed=args.seed,
    n_parallel=args.n_parallel,
    speedup=args.speedup,
    action_repeat=args.action_repeat,
)

env = WrappedAngleActionWrapper(env)
env = VecMonitor(env)
# ---------- Model ----------
if args.resume_model_path is None:
    learning_rate = args.learning_rate
    if args.linear_lr_schedule:
        # SB3 passes progress_remaining, which goes from 1 down to 0
        learning_rate = lambda progress_remaining: progress_remaining * args.learning_rate

    model = PPO(
        "MultiInputPolicy",
        env,
        policy_kwargs=dict(net_arch=dict(pi=[256, 256], vf=[256, 256])),
        learning_rate=learning_rate,
        n_steps=args.n_steps,
        batch_size=args.batch_size,
        ent_coef=args.ent_coef,
        clip_range=args.clip_range,
        tensorboard_log=args.experiment_dir,
        verbose=2,
    )
else:
    print("Loading model:", os.path.abspath(args.resume_model_path))
    model = PPO.load(args.resume_model_path, env=env, tensorboard_log=args.experiment_dir)

# ---------- Run ----------
if args.inference:
    obs = env.reset()
    for _ in range(args.timesteps):
        action, _ = model.predict(obs, deterministic=True)
        obs, reward, done, info = env.step(action)
else:
    callback = None
    if args.save_checkpoint_frequency:
        callback = CheckpointCallback(
            save_freq=args.save_checkpoint_frequency // env.num_envs,
            save_path=checkpoint_dir,
            name_prefix=args.experiment_name,
        )
    try:
        model.learn(total_timesteps=args.timesteps, tb_log_name=args.experiment_name, callback=callback)
    except (KeyboardInterrupt, ConnectionError, ConnectionResetError):
        print("Training interrupted. Saving and exporting if the matching arguments were given.")
    finally:
        if args.onnx_export_path is not None:
            onnx_path = pathlib.Path(args.onnx_export_path).with_suffix(".onnx")
            print("Exporting onnx to:", os.path.abspath(onnx_path))
            export_model_as_onnx(model, str(onnx_path))
        if args.save_model_path is not None:
            save_path = pathlib.Path(args.save_model_path).with_suffix(".zip")
            print("Saving model to:", os.path.abspath(save_path))
            model.save(save_path)
        env.close()