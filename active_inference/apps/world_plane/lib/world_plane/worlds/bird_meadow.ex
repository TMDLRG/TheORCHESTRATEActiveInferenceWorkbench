defmodule WorldPlane.Worlds.BirdMeadow do
  @moduledoc """
  Multi-agent generative process for the Bird Meadow.

  Owns positions of N birds on a bounded 2D grid plus a per-tick ledger
  of song-emission events. Receives a map of per-agent
  `SharedContracts.ActionPacket`s on each tick via `multi_step/2` and
  returns a map of per-agent `SharedContracts.ObservationPacket`s
  encoded by `WorldPlane.Worlds.BirdMeadow.ObservationEncoder`.

  This module implements the optional `multi_step/2` and `observe/2`
  callbacks of `WorldPlane.WorldBehaviour`. Single-agent `step/2` is
  rejected with an explicit error — the meadow is multi-agent by design.

  ## State

      %{
        width:                pos_integer,
        height:               pos_integer,
        walls:                MapSet.t({col, row}),
        positions:            %{agent_id => {col, row}},
        song_events:          [HearingModel.song_event()],   # current tick only
        last_song_per_agent:  %{agent_id => atom()},          # carries `self_sang_token`
        t:                    non_neg_integer,
        blanket:              Blanket.t(),
        run_id:               String.t(),
        d_max:                pos_integer,
        history:              [%{t, actions, positions, song_events}]
      }

  The world NEVER stores or reads agent beliefs / free-energy /
  policy posteriors. The only data it receives from agents is an
  `ActionPacket`; the only data it returns is an `ObservationPacket`.
  """

  use GenServer
  @behaviour WorldPlane.WorldBehaviour

  alias SharedContracts.{ActionPacket, Blanket, ObservationPacket}
  alias WorldPlane.Worlds.BirdMeadow.{HearingModel, ObservationEncoder}

  @movement_actions [:move_north, :move_south, :move_east, :move_west]

  # -- WorldBehaviour callbacks -----------------------------------------------

  @impl WorldPlane.WorldBehaviour
  def id, do: :bird_meadow

  @impl WorldPlane.WorldBehaviour
  def name, do: "Bird Meadow (multi-agent)"

  @impl WorldPlane.WorldBehaviour
  def blanket, do: Blanket.meadow_default()

  @impl WorldPlane.WorldBehaviour
  def dims do
    # Per-bird observation cardinality is fixed by `MeadowObsAdapter.n_obs/0`
    # (1000); state cardinality depends on the bird tier and the grid size, so it is
    # reported as `:any` (the old `0` violated the pos_integer contract and never matched
    # a tier bundle, issue #28 section 6). Episodes do tier-specific dim checks.
    %{n_obs: 1000, n_states: :any}
  end

  @impl WorldPlane.WorldBehaviour
  def boot(opts), do: start_link(opts)

  @impl WorldPlane.WorldBehaviour
  def step(_pid, %ActionPacket{}) do
    {:error, :multi_agent_only}
  end

  @impl WorldPlane.WorldBehaviour
  def terminal?(_pid), do: false

  @impl WorldPlane.WorldBehaviour
  def reset(pid), do: GenServer.call(pid, :reset)

  @impl WorldPlane.WorldBehaviour
  def stop(pid), do: GenServer.stop(pid)

  @impl WorldPlane.WorldBehaviour
  def multi_step(pid, action_map) when is_map(action_map) do
    GenServer.call(pid, {:multi_step, action_map})
  end

  @impl WorldPlane.WorldBehaviour
  def observe(pid, agent_id) when is_binary(agent_id) do
    GenServer.call(pid, {:observe, agent_id})
  end

  # -- Public meadow-specific API ---------------------------------------------

  @doc """
  Start a meadow. Required: `:width`, `:height`. Optional: `:walls`
  (list of `{col, row}` interior walls; defaults to none — the boundary
  is always walled), `:blanket`, `:run_id`, `:d_max`.

  Returns `{:ok, pid}`. The meadow starts with **no birds placed**;
  call `add_bird/3` to place each one.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts)
  end

  @doc "Place a bird at `position`. Errors if the tile is a wall, oob, or occupied."
  @spec add_bird(pid(), String.t(), {non_neg_integer, non_neg_integer}) ::
          :ok | {:error, term()}
  def add_bird(pid, agent_id, {c, r} = pos)
      when is_binary(agent_id) and is_integer(c) and is_integer(r) do
    GenServer.call(pid, {:add_bird, agent_id, pos})
  end

  @doc "Remove a bird from the meadow."
  @spec remove_bird(pid(), String.t()) :: :ok
  def remove_bird(pid, agent_id), do: GenServer.call(pid, {:remove_bird, agent_id})

  @doc "Snapshot of current world state — for UI rendering and tests only."
  @spec peek(pid()) :: map()
  def peek(pid), do: GenServer.call(pid, :peek)

  @doc "Per-agent current observation map. Read-only; does not advance time."
  @spec observe_all(pid()) :: %{String.t() => ObservationPacket.t()}
  def observe_all(pid), do: GenServer.call(pid, :observe_all)

  # -- GenServer --------------------------------------------------------------

  @impl GenServer
  def init(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    walls = opts |> Keyword.get(:walls, []) |> MapSet.new()
    blanket = Keyword.get(opts, :blanket, Blanket.meadow_default())
    run_id = Keyword.get(opts, :run_id, random_id())
    d_max = Keyword.get(opts, :d_max, HearingModel.default_d_max())

    {:ok,
     %{
       width: width,
       height: height,
       walls: walls,
       positions: %{},
       song_events: [],
       last_song_per_agent: %{},
       t: 0,
       blanket: blanket,
       run_id: run_id,
       d_max: d_max,
       history: []
     }}
  end

  @impl GenServer
  def handle_call({:add_bird, agent_id, pos}, _from, state) do
    cond do
      out_of_bounds?(state, pos) ->
        {:reply, {:error, {:out_of_bounds, pos}}, state}

      MapSet.member?(state.walls, pos) ->
        {:reply, {:error, {:wall_tile, pos}}, state}

      Map.has_key?(state.positions, agent_id) ->
        {:reply, {:error, {:already_placed, agent_id}}, state}

      Enum.any?(state.positions, fn {_id, p} -> p == pos end) ->
        {:reply, {:error, {:tile_occupied, pos}}, state}

      true ->
        new_state = %{
          state
          | positions: Map.put(state.positions, agent_id, pos),
            last_song_per_agent: Map.put(state.last_song_per_agent, agent_id, :none)
        }

        {:reply, :ok, new_state}
    end
  end

  def handle_call({:remove_bird, agent_id}, _from, state) do
    new_state = %{
      state
      | positions: Map.delete(state.positions, agent_id),
        last_song_per_agent: Map.delete(state.last_song_per_agent, agent_id)
    }

    {:reply, :ok, new_state}
  end

  def handle_call({:multi_step, action_map}, _from, state) do
    case first_invalid(state, action_map) do
      nil -> do_multi_step(action_map, state)
      {id, packet} -> {:reply, {:error, {:invalid_action, id, action_of(packet)}}, state}
    end
  end

  def handle_call({:observe, agent_id}, _from, state) do
    cond do
      not Map.has_key?(state.positions, agent_id) ->
        {:reply, {:error, {:unknown_agent, agent_id}}, state}

      true ->
        obs = ObservationEncoder.encode(snapshot(state), agent_id, state.blanket)
        {:reply, {:ok, obs}, state}
    end
  end

  def handle_call(:observe_all, _from, state) do
    obs =
      state.positions
      |> Map.keys()
      |> Enum.into(%{}, fn agent_id ->
        {agent_id, ObservationEncoder.encode(snapshot(state), agent_id, state.blanket)}
      end)

    {:reply, obs, state}
  end

  def handle_call(:peek, _from, state), do: {:reply, state, state}

  def handle_call(:reset, _from, state) do
    new_state = %{
      state
      | positions: %{},
        song_events: [],
        last_song_per_agent: %{},
        t: 0,
        history: []
    }

    {:reply, :ok, new_state}
  end

  defp action_of(%ActionPacket{action: a}), do: a
  defp action_of(other), do: other

  defp do_multi_step(action_map, state) do
    # Phase 1: classify each action and apply movements.
    {new_positions, sing_acts, stay_acts} = apply_actions(state, action_map)

    # Phase 2: build the per-tick song-event ledger from the sing actions.
    song_events =
      Enum.map(sing_acts, fn {agent_id, token} ->
        %{
          agent_id: agent_id,
          token: token,
          position: Map.fetch!(new_positions, agent_id),
          source_amp: 1.0,
          t: state.t + 1
        }
      end)

    # Phase 3: record each bird's own song (or :none) for self_sang_token.
    last_song =
      state.positions
      |> Map.keys()
      |> Enum.into(%{}, fn agent_id ->
        cond do
          Map.has_key?(action_map, agent_id) and
              Enum.any?(sing_acts, fn {id, _} -> id == agent_id end) ->
            {agent_id, Enum.find_value(sing_acts, fn {id, t} -> if id == agent_id, do: t end)}

          Map.has_key?(action_map, agent_id) ->
            {agent_id, :none}

          true ->
            # No action submitted for this bird this tick → treat as :none.
            {agent_id, :none}
        end
      end)

    new_state =
      %{
        state
        | positions: new_positions,
          song_events: song_events,
          last_song_per_agent: last_song,
          t: state.t + 1,
          history:
            state.history ++
              [
                %{
                  t: state.t + 1,
                  actions: action_map,
                  positions: new_positions,
                  song_events: song_events,
                  stays: stay_acts
                }
              ]
      }

    obs_map =
      new_state.positions
      |> Map.keys()
      |> Enum.into(%{}, fn agent_id ->
        {agent_id, ObservationEncoder.encode(snapshot(new_state), agent_id, new_state.blanket)}
      end)

    {:reply, {:ok, obs_map}, new_state}
  end

  # -- Internal helpers -------------------------------------------------------

  # External-review K5 (v2): same-tile move-conflict resolution must be
  # deterministic. The previous version iterated `state.positions` as a Map
  # and used `Enum.reduce` — Map iteration order in BEAM is implementation-
  # defined, so two birds aiming at the same target tile resolved
  # non-deterministically (whichever happened to be reduced second silently
  # overwrote the first in `pos_acc`).
  #
  # The fix is a three-phase sweep:
  #   1. Classify each agent's intent (move | sing | stay | no_action).
  #   2. Compute *intended* movement targets.
  #   3. Reconcile: for each target tile claimed by 2+ birds, the
  #      lexicographically-lowest agent_id wins; losers stay put with a
  #      `{:blocked, :collision}` ledger entry.
  #
  # The sort by `agent_id` at every iteration removes Map-order dependence
  # entirely. Property test in `bird_meadow_test.exs` exercises random
  # collision configurations.
  defp apply_actions(state, action_map) do
    intents =
      state.positions
      |> Enum.sort_by(fn {agent_id, _pos} -> agent_id end)
      |> Enum.map(fn {agent_id, pos} ->
        {agent_id, pos, classify_intent(action_map, agent_id, state, pos)}
      end)

    # Occupancy-safe movement resolution (#12): see `resolve_moves/2`.
    committed = resolve_moves(intents)

    Enum.reduce(intents, {%{}, [], []}, fn {agent_id, pos, intent},
                                           {pos_acc, sing_acc, stay_acc} ->
      case intent do
        {:no_action} ->
          {Map.put(pos_acc, agent_id, pos), sing_acc, [{agent_id, :no_action} | stay_acc]}

        {:stay} ->
          {Map.put(pos_acc, agent_id, pos), sing_acc, [{agent_id, :stay} | stay_acc]}

        {:sing, token} ->
          {Map.put(pos_acc, agent_id, pos), [{agent_id, token} | sing_acc], stay_acc}

        {:move, target, action} ->
          cond do
            # Target wasn't reachable in the first place (wall/oob).
            target == pos ->
              {Map.put(pos_acc, agent_id, pos), sing_acc,
               [{agent_id, {:blocked, action}} | stay_acc]}

            # We won this target — commit to it.
            MapSet.member?(committed, agent_id) ->
              {Map.put(pos_acc, agent_id, target), sing_acc, stay_acc}

            # Lost the collision — bump back to original position.
            true ->
              {Map.put(pos_acc, agent_id, pos), sing_acc,
               [{agent_id, {:blocked, :collision}} | stay_acc]}
          end
      end
    end)
  end

  # Returns the set of agent ids whose intended move is committed.
  #
  # Birds that do not move (stay / sing / no action / wall-blocked) hold their
  # tile unconditionally. Each target tile goes to its lexicographically-lowest
  # claimant; a winner whose target is still held by a bird that stays is
  # bumped back (which can in turn block a bird queued behind it, so we iterate
  # to a fixpoint). Head-on swaps are refused. The result never puts two birds
  # on one tile.
  defp resolve_moves(intents) do
    movers =
      for {id, pos, {:move, target, _a}} <- intents, target != pos, into: %{} do
        {id, {pos, target}}
      end

    fixed =
      for {id, pos, _intent} <- intents, not Map.has_key?(movers, id), into: MapSet.new(), do: pos

    resolve_fixpoint(movers, fixed, MapSet.new(Map.keys(movers)))
  end

  defp resolve_fixpoint(movers, fixed, active) do
    # 1. contested targets: lowest id wins
    winners =
      active
      |> Enum.map(fn id -> {id, elem(Map.fetch!(movers, id), 1)} end)
      |> Enum.group_by(fn {_id, target} -> target end, fn {id, _} -> id end)
      |> Enum.map(fn {_t, ids} -> Enum.min(ids) end)
      |> MapSet.new()

    # 2. tiles that will be held after this round
    held =
      movers
      |> Enum.flat_map(fn {id, {pos, _target}} ->
        if MapSet.member?(winners, id), do: [], else: [pos]
      end)
      |> MapSet.new()
      |> MapSet.union(fixed)

    survivors =
      Enum.filter(winners, fn id ->
        {pos, target} = Map.fetch!(movers, id)

        swap? =
          Enum.any?(winners, fn other ->
            other != id and Map.fetch!(movers, other) == {target, pos}
          end)

        not swap? and not MapSet.member?(held, target)
      end)
      |> MapSet.new()

    if MapSet.equal?(survivors, active) do
      active
    else
      resolve_fixpoint(movers, fixed, survivors)
    end
  end

  defp classify_intent(action_map, agent_id, state, pos) do
    case Map.get(action_map, agent_id) do
      nil ->
        {:no_action}

      %ActionPacket{action: :stay} ->
        {:stay}

      %ActionPacket{action: action} when action in @movement_actions ->
        target = step_pos(state, pos, action)
        {:move, target, action}

      %ActionPacket{action: action} ->
        case decode_sing(action) do
          {:ok, token} ->
            {:sing, token}

          :error ->
            raise ArgumentError,
                  "BirdMeadow: unknown action #{inspect(action)} for agent #{agent_id}"
        end
    end
  end

  # Only the blanket's song alphabet decodes; `:sing_nil`, `:sing_stay`, etc.
  # are rejected instead of leaking `nil`/`:stay` into the observation alphabet.
  defp decode_sing(action) when is_atom(action) do
    case Atom.to_string(action) do
      "sing_" <> token_str ->
        case Enum.find(Blanket.meadow_song_tokens(), &(Atom.to_string(&1) == token_str)) do
          nil -> :error
          token -> {:ok, token}
        end

      _ ->
        :error
    end
  end

  defp decode_sing(_), do: :error

  defp valid_action?(state, %ActionPacket{action: action}) do
    action in state.blanket.action_vocabulary and
      (action == :stay or action in @movement_actions or match?({:ok, _}, decode_sing(action)))
  end

  defp valid_action?(_state, _other), do: false

  defp first_invalid(state, action_map) do
    action_map
    |> Enum.sort_by(fn {id, _} -> id end)
    |> Enum.find_value(fn {id, packet} ->
      if valid_action?(state, packet), do: nil, else: {id, packet}
    end)
  end

  defp step_pos(%{walls: walls, width: w, height: h}, {c, r}, action) do
    {dc, dr} =
      case action do
        :move_north -> {0, -1}
        :move_south -> {0, 1}
        :move_east -> {1, 0}
        :move_west -> {-1, 0}
      end

    target = {c + dc, r + dr}

    cond do
      out_of_bounds_xy?(target, w, h) -> {c, r}
      MapSet.member?(walls, target) -> {c, r}
      true -> target
    end
  end

  defp out_of_bounds?(%{width: w, height: h}, pos), do: out_of_bounds_xy?(pos, w, h)

  defp out_of_bounds_xy?({c, r}, w, h), do: c < 0 or r < 0 or c >= w or r >= h

  defp snapshot(state) do
    %{
      width: state.width,
      height: state.height,
      walls: state.walls,
      positions: state.positions,
      song_events: state.song_events,
      last_song_per_agent: state.last_song_per_agent,
      t: state.t,
      run_id: state.run_id,
      d_max: state.d_max
    }
  end

  defp random_id do
    "meadow-" <> (:crypto.strong_rand_bytes(6) |> Base.url_encode64(padding: false))
  end
end
