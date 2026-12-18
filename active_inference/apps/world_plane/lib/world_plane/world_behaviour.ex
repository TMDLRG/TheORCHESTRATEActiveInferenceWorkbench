defmodule WorldPlane.WorldBehaviour do
  @moduledoc """
  Canonical contract for any world that a Jido agent can be episode-attached to.

  S1 of the Studio plan.  Formalised as a behaviour so the future
  custom-world builder has a narrow target: implement the 9 required callbacks and
  list the module under `config :world_plane, :behaviour_worlds`; then
  `WorldPlane.WorldRegistry` lists, describes, boots (in a holder process that
  outlives the caller), steps, resets and stops it like a maze.

  A single-agent behaviour world that also implements the optional
  `current_observation/1` runs in `WorkbenchWeb.Episode` (attach mode), which goes
  through the registry for observe / step / terminal? / reset / stop. The Episode
  snapshot has no maze or position for such a world (`maze: nil, pos: nil`). The
  multi-agent Bird Meadow keeps its own runner (`MeadowEpisode`), and Birdsong its
  own (`BirdsongEpisode`).

  The contract is intentionally world-agnostic: it cares about dims, a
  blanket, and the generative-process step interface.  Mazes, continuous
  signal trackers, and future 2-D multi-agent arenas all fit.
  """

  alias SharedContracts.{ActionPacket, Blanket, ObservationPacket}

  @doc "Unique atom identifier for this world (e.g. `:tiny_open_goal`)."
  @callback id() :: atom()

  @doc "Human-readable name."
  @callback name() :: String.t()

  @doc "Blanket describing which channels the world publishes and accepts."
  @callback blanket() :: Blanket.t()

  @doc """
  Dimensional summary of the generative process surface.  Used by
  `Episode.check_compatibility/2` to reject mismatched agent bundles. A world whose
  state cardinality depends on the agent (e.g. the bird meadow's tiers) reports
  `n_states: :any`, which matches every bundle.
  """
  @callback dims() :: %{n_obs: pos_integer(), n_states: pos_integer() | :any}

  @doc "Boot a new running instance.  Returns the process pid."
  @callback boot(keyword()) :: {:ok, pid()} | {:error, term()}

  @doc "Apply an action; return the next observation packet."
  @callback step(pid(), ActionPacket.t()) :: {:ok, ObservationPacket.t()} | {:error, term()}

  @doc "Is the current state terminal (episode should end)?"
  @callback terminal?(pid()) :: boolean()

  @doc "Reset the running instance to its initial state."
  @callback reset(pid()) :: :ok

  @doc "Stop the running instance."
  @callback stop(pid()) :: :ok

  @doc """
  Optional multi-agent step. Defined for worlds that host more than one
  agent simultaneously (e.g., the Bird Meadow). Receives a map of
  per-agent action packets and returns a map of per-agent observation
  packets. Existing single-agent worlds (mazes) ignore this callback.

  Implementing this callback DOES NOT change the typed Markov blanket —
  every observation packet returned must still validate against
  `Blanket.observation_channels`, and every action packet received must
  still be in the blanket's `action_vocabulary`.
  """
  @callback multi_step(pid(), %{String.t() => ActionPacket.t()}) ::
              {:ok, %{String.t() => ObservationPacket.t()}} | {:error, term()}

  @doc """
  Optional per-agent observation read for multi-agent worlds. Returns the
  observation a specific agent would receive right now, without applying
  any action. Mirrors `step/2`'s read-only sibling for the multi-agent case.
  """
  @callback observe(pid(), String.t()) :: {:ok, ObservationPacket.t()} | {:error, term()}

  @doc """
  Optional: the current observation without advancing time. Single-agent worlds that
  implement it can be driven by `WorkbenchWeb.Episode` through
  `WorldPlane.WorldRegistry.current_observation/1`.
  """
  @callback current_observation(pid()) :: ObservationPacket.t()

  @optional_callbacks multi_step: 2, observe: 2, current_observation: 1
end
