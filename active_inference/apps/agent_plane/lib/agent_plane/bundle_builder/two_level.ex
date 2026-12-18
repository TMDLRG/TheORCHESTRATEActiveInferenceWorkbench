defmodule AgentPlane.BundleBuilder.TwoLevel do
  @moduledoc """
  The model of the two-level example agent (L5): a tile-level maze model whose
  preferences over one extra outcome, the region the agent stands in, are set by a
  region-level transition model. Design, review and gates:
  `docs/decisions/l5-two-level-model.md`.

  ## What kind of hierarchy this is

  State is inferred once, at the tile level. The region is a fixed function of the tile,
  so the belief over regions is the tile belief summed by region; the upper level infers
  nothing of its own. What is two-level is the planning: one tile-level generative model,
  plus an assumed region-level transition model over a coarse-graining of the same state.
  This is not the deep temporal model of Friston et al. (2017). There each level infers its
  own states, the higher level sets the lower level's starting state, and the lower level's
  result is evidence for the higher. Here the only link downward is a preference and the
  only link upward is a sum.

  ## Lower level (tiles; one step = one move)

    * **States, B, D** are `AgentPlane.BundleBuilder.for_maze/1`'s, unchanged. D is one
      tile.
    * **Outcomes** are `(base, region)`: `base` is one of the 64 wall-signature / goal /
      hit codes of the maze adapter, `region` one of the `R` regions. The index is
      `o = base * R + region` (`AgentPlane.RegionObsAdapter`, the only place it is
      defined).
    * **A** is `for_maze/1`'s A summed over the cue and start bits, times
      `P(region outcome | tile)`: 0.95 on the tile's own region, the rest spread evenly.
      A wall tile has no region; its region column is uniform. The maze's region report is
      exact; the model treats it as right 95% of the time, which keeps the preference
      finite.
    * **C** in the bundle is the goal / hit part only, `ln p0(base)`. The action
      `AgentPlane.Actions.HierarchicalPlan` plans with `C + ln m(region)`, where `m` is the
      upper level's message; `m` is never written to the bundle.
    * Plans as `for_maze/1` builds them (depth 3 in the example), `lookahead: 0`,
      temperature 1, the exact inference path.

  ## Upper level (regions)

  Stored under `bundle.two_level.upper`, a bundle for
  `ActiveInferenceCore.DiscreteTime.choose_action/5`:

    * **States** are the regions. Its belief `Q(S)` is the tile belief summed by region
      (`region_belief/2`); the upper step is given no observation.
    * **Actions** are `:stay` and `:exit_0 .. :exit_(N-1)`, `N` the most neighbours any
      region has (at most 8). `exit_i` goes to the region's i-th neighbour in ascending id
      order with probability 0.9, else it stays. A region without an i-th neighbour stays.
    * **E** is set at every step by `plan_prior/2`: `sum_S Q(S) p(plan | S)`, with
      `p(plan | S)` uniform over `:stay` and the exits `S` has. It says which exits exist;
      it is not a preference among them.
    * **A** is the lower level's region likelihood, so both levels predict the same outcome.
    * **C** has the model's preference strength on the goal's region.
    * Plans are one step deep, with `lookahead` = the number of regions, temperature 1.

  `message/2` is what goes down: the region outcome the upper level predicts one of its
  steps from now, averaged over its policy posterior.

  The partition is given, not learned. `agent_plane` does not depend on the world plane:
  the caller passes the region of every open tile (`:regions`), as it passes the walls.
  """

  alias ActiveInferenceCore.DiscreteTime
  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.{BundleBuilder, RegionObsAdapter}

  @p_region 0.95
  @p_exit 0.9
  @certainty 0.99
  @exits [:exit_0, :exit_1, :exit_2, :exit_3, :exit_4, :exit_5, :exit_6, :exit_7]
  @moves [:move_north, :move_south, :move_east, :move_west]
  @max_a_entries 1_000_000

  # Options handed on to `for_maze/1`. Everything else is fixed by this model or refused.
  @passed_on [
    :width,
    :height,
    :start_idx,
    :goal_idx,
    :walls,
    :blanket,
    :horizon,
    :policy_depth,
    :preference_strength,
    :wall_hit_penalty,
    :cue_reliability,
    :action_selection,
    :rng_seed,
    :spec_id
  ]
  @refused [
    :cue_task,
    :c_preference_override,
    :precision_vector,
    :habit_prior,
    :learning_enabled,
    :d_prior
  ]

  @doc "How sure of its region the agent must be for an upper step (0.99)."
  @spec certainty() :: float()
  def certainty, do: @certainty

  @doc "The most entries A may have (1,000,000); larger models are refused before A is built."
  @spec max_a_entries() :: pos_integer()
  def max_a_entries, do: @max_a_entries

  @doc "The eight exit actions, in slot order."
  @spec exit_actions() :: [atom()]
  def exit_actions, do: @exits

  @doc "True for a bundle built by `build/1`."
  @spec two_level?(term()) :: boolean()
  def two_level?(%{two_level: %{n_regions: _, upper: _}}), do: true
  def two_level?(_), do: false

  @doc """
  Build the two-level bundle.

  Takes `AgentPlane.BundleBuilder.for_maze/1`'s required options (`:width`, `:height`,
  `:start_idx`, `:goal_idx`, `:walls`, `:blanket`) and `:regions`, the region id of every
  open tile: `%{tile_index => region}`, ids `0..R-1`
  (`WorldPlane.Regions.partition/2`, converted to tile indices by the caller).

  Optional: `:horizon`, `:policy_depth`, `:preference_strength` (sets both the lower goal
  logit and the upper level's preference for the goal's region), `:wall_hit_penalty`,
  `:cue_reliability`, `:action_selection`, `:rng_seed`, `:spec_id`. A stored `:lookahead`
  is ignored (the lower level uses 0).

  Raises `ArgumentError` for what this model does not cover: a cue maze, a C or precision
  override, a habit prior, learning, a start that is not one open tile, a blanket without
  the `:region` channel or without all four moves, a region with more than eight
  neighbours, and an A of more than #{@max_a_entries} entries.
  """
  @spec build(keyword()) :: map()
  def build(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    walls = Keyword.get(opts, :walls, [])
    blanket = Keyword.fetch!(opts, :blanket)
    regions = Keyword.fetch!(opts, :regions)
    start_idx = Keyword.fetch!(opts, :start_idx)
    goal_idx = Keyword.fetch!(opts, :goal_idx)
    strength = Keyword.get(opts, :preference_strength, 4.0)
    n_states = width * height

    check_refused!(opts)
    n_regions = check_regions!(regions, n_states, walls)
    check_blanket!(blanket, n_regions)

    for {name, idx} <- [start_idx: start_idx, goal_idx: goal_idx] do
      unless Map.has_key?(regions, idx),
        do: raise(ArgumentError, "#{name} #{inspect(idx)} is not an open tile of a region")
    end

    # Bound the model BEFORE anything is allocated: A is (64 x R) x n_states.
    entries = RegionObsAdapter.n_base() * n_regions * n_states

    if entries > @max_a_entries do
      raise ArgumentError,
            "the two-level model's A would have #{entries} entries " <>
              "(64 x #{n_regions} regions x #{n_states} tiles); the most is #{@max_a_entries}"
    end

    neighbours = neighbours(regions, width, height)
    most = neighbours |> Map.values() |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)

    if most > length(@exits) do
      raise ArgumentError,
            "a region has #{most} neighbours; the upper level has #{length(@exits)} exit slots"
    end

    flat =
      opts
      |> Keyword.take(@passed_on)
      |> Keyword.merge(lookahead: 0, inference_path: :marginal_message_passing)
      |> BundleBuilder.for_maze()

    region_of = for s <- 0..(n_states - 1)//1, do: Map.get(regions, s)
    upper = upper_model(neighbours, Map.fetch!(regions, goal_idx), strength)

    flat
    |> Map.merge(%{
      a: likelihood(flat.a, region_of, n_regions),
      c: goal_preference(flat.c, n_regions),
      e: nil,
      lookahead: 0,
      softmax_temperature: 1.0,
      inference_path: :marginal_message_passing,
      precision_vector: nil,
      learning_enabled: false,
      obs_adapter: RegionObsAdapter,
      dims: Map.merge(flat.dims, %{n_obs: RegionObsAdapter.n_base() * n_regions}),
      two_level: %{
        n_regions: n_regions,
        region_of: regions,
        goal_region: Map.fetch!(regions, goal_idx),
        start_region: Map.fetch!(regions, start_idx),
        p_region: @p_region,
        p_exit: @p_exit,
        upper: Map.put(upper, :d, M.one_hot(n_regions, Map.fetch!(regions, start_idx)))
      }
    })
  end

  # -- Lower level ------------------------------------------------------------

  # A[o][s], o = base * R + region: for_maze's A with the cue and start bits summed out
  # (ten rows per base code), times the region likelihood of the tile.
  defp likelihood(flat_a, region_of, n_regions) do
    per_state = Enum.map(region_of, &region_column(&1, n_regions))

    for base_row <- collapse(flat_a), region <- 0..(n_regions - 1)//1 do
      Enum.zip_with(base_row, per_state, fn p, column -> p * elem(column, region) end)
    end
  end

  defp collapse(flat_a) do
    flat_a
    |> Enum.chunk_every(div(length(flat_a), RegionObsAdapter.n_base()))
    |> Enum.map(fn rows -> Enum.zip_with(rows, &Enum.sum/1) end)
  end

  # P(region outcome | tile) as a tuple over region outcomes. `nil` is a wall tile.
  defp region_column(nil, n_regions), do: Tuple.duplicate(1.0 / n_regions, n_regions)
  defp region_column(_own, 1), do: {1.0}

  defp region_column(own, n_regions) do
    off = (1.0 - @p_region) / (n_regions - 1)
    Tuple.duplicate(off, n_regions) |> put_elem(own, @p_region)
  end

  # ln p0(base): for_maze's normalised C summed over the cue and start bits, laid over
  # the R region outcomes of each base code. With ln m(region) added it is a normalised
  # log distribution over all outcomes.
  defp goal_preference(flat_c, n_regions) do
    flat_c
    |> Enum.chunk_every(div(length(flat_c), RegionObsAdapter.n_base()))
    |> Enum.flat_map(fn chunk ->
      ln_p0 = chunk |> Enum.map(&:math.exp/1) |> Enum.sum() |> :math.log()
      List.duplicate(ln_p0, n_regions)
    end)
  end

  # -- Upper level ------------------------------------------------------------

  @doc """
  The upper level's model for a region map: `neighbours` is `%{region => [neighbouring
  regions, ascending]}` for regions `0..R-1`, `goal_region` the region the goal is in,
  `strength` the preference strength on it. `build/1` uses it; it is public so that the
  upper level can be checked on region maps without building a tile model.
  """
  @spec upper_model(%{non_neg_integer() => [non_neg_integer()]}, non_neg_integer(), number()) ::
          map()
  def upper_model(neighbours, goal_region, strength) do
    n_regions = map_size(neighbours)
    most = neighbours |> Map.values() |> Enum.map(&length/1) |> Enum.max(fn -> 0 end)
    ids = Enum.to_list(0..(n_regions - 1)//1)
    slots = Enum.take(@exits, most)
    off = if n_regions > 1, do: (1.0 - @p_region) / (n_regions - 1), else: 0.0
    p_own = if n_regions > 1, do: @p_region, else: 1.0

    exits = Map.new(ids, fn s -> {s, Enum.take(slots, length(Map.get(neighbours, s, [])))} end)

    b =
      Map.new([:stay | slots], fn action ->
        {action, transition(ids, neighbours, Enum.find_index(slots, &(&1 == action)))}
      end)

    %{
      a: for(o <- ids, do: for(s <- ids, do: if(o == s, do: p_own, else: off))),
      b: b,
      c:
        M.log_eps(
          M.softmax(for s <- ids, do: if(s == goal_region, do: strength * 1.0, else: 0.0))
        ),
      e: nil,
      actions: [:stay | slots],
      policies: Enum.map([:stay | slots], &[&1]),
      horizon: 1,
      lookahead: n_regions,
      softmax_temperature: 1.0,
      action_selection: :argmax,
      rng_seed: 0,
      inference_path: :marginal_message_passing,
      dims: %{n_states: n_regions, n_obs: n_regions},
      exits: exits,
      neighbours: neighbours,
      d: M.one_hot(n_regions, goal_region)
    }
  end

  # B[next][from] for one action. `slot` is nil for :stay.
  defp transition(ids, neighbours, slot) do
    target = fn from -> slot && Enum.at(Map.get(neighbours, from, []), slot) end

    for next <- ids do
      for from <- ids do
        case target.(from) do
          nil -> if next == from, do: 1.0, else: 0.0
          ^next -> @p_exit
          _ -> if next == from, do: 1.0 - @p_exit, else: 0.0
        end
      end
    end
  end

  @doc """
  `%{region => [neighbouring regions, ascending]}` from the tiles: two regions are
  neighbours when an open tile of one is next to (east or south of, and so west or north
  of) an open tile of the other. `regions` is `%{tile_index => region}` for the open
  tiles only; columns are compared, so the end of a row is not next to the start of the
  following row.
  """
  @spec neighbours(%{non_neg_integer() => non_neg_integer()}, pos_integer(), pos_integer()) ::
          %{non_neg_integer() => [non_neg_integer()]}
  def neighbours(regions, width, height) do
    empty = Map.new(Map.values(regions), &{&1, MapSet.new()})

    regions
    |> Enum.reduce(empty, fn {idx, id}, acc ->
      {c, r} = {rem(idx, width), div(idx, width)}

      for {nc, nr} <- [{c + 1, r}, {c, r + 1}],
          nc < width and nr < height,
          other = Map.get(regions, nr * width + nc),
          other != nil and other != id,
          reduce: acc do
        acc ->
          acc
          |> Map.update!(id, &MapSet.put(&1, other))
          |> Map.update!(other, &MapSet.put(&1, id))
      end
    end)
    |> Map.new(fn {id, set} -> {id, Enum.sort(set)} end)
  end

  # -- Checks -----------------------------------------------------------------

  defp check_refused!(opts) do
    case Enum.find(@refused, &refused?(&1, Keyword.get(opts, &1))) do
      nil ->
        :ok

      key ->
        raise ArgumentError,
              "the two-level model does not take #{inspect(key)}: #{inspect(Keyword.get(opts, key))}"
    end
  end

  defp refused?(_key, nil), do: false
  defp refused?(:learning_enabled, false), do: false
  defp refused?(:d_prior, prior) when prior in [:start_tile, "start_tile"], do: false
  defp refused?(_key, _value), do: true

  defp check_blanket!(blanket, n_regions) do
    channels = Map.get(blanket, :observation_channels, [])
    actions = Map.get(blanket, :action_vocabulary, [])

    unless :region in channels do
      raise ArgumentError,
            "the two-level model needs the :region observation channel in its blanket"
    end

    case get_in(Map.get(blanket, :channel_specs, %{}), [:region, :values]) do
      {:int, ^n_regions} ->
        :ok

      other ->
        raise ArgumentError,
              "the blanket's :region channel must have #{n_regions} values (one per region), " <>
                "got #{inspect(other)}"
    end

    unless Enum.sort(actions) == Enum.sort(@moves) do
      raise ArgumentError,
            "the two-level model needs all four moves, got #{inspect(actions)}"
    end
  end

  # Returns the number of regions.
  defp check_regions!(regions, n_states, walls) when is_map(regions) and map_size(regions) > 0 do
    wall_set = MapSet.new(walls)
    open = for s <- 0..(n_states - 1)//1, not MapSet.member?(wall_set, s), do: s

    unless Enum.sort(Map.keys(regions)) == open do
      raise ArgumentError,
            "regions must give a region to every open tile and to no other " <>
              "(#{length(open)} open tiles, #{map_size(regions)} entries)"
    end

    ids = regions |> Map.values() |> Enum.uniq() |> Enum.sort()

    unless ids == Enum.to_list(0..(length(ids) - 1)//1) do
      raise ArgumentError, "region ids must be 0..n-1, got #{inspect(ids)}"
    end

    length(ids)
  end

  defp check_regions!(regions, _n_states, _walls),
    do: raise(ArgumentError, "regions must be a non-empty map, got #{inspect(regions)}")

  # -- The upper step, as pure functions --------------------------------------

  @doc """
  The belief over regions: the tile belief summed by region over the open tiles,
  normalised. A region is a function of the tile, so this is the exact posterior over
  regions; nothing is inferred here.
  """
  @spec region_belief(map(), [float()]) :: [float()]
  def region_belief(%{n_regions: n_regions, region_of: region_of}, tile_belief)
      when is_list(tile_belief) do
    sums =
      tile_belief
      |> Enum.with_index()
      |> Enum.reduce(%{}, fn {p, tile}, acc ->
        case region_of do
          %{^tile => region} -> Map.update(acc, region, p, &(&1 + p))
          _ -> acc
        end
      end)

    M.normalise(for region <- 0..(n_regions - 1)//1, do: Map.get(sums, region, 0.0))
  end

  @doc """
  The most probable region of a region belief and its probability. Ties go to the lowest
  region id.
  """
  @spec most_probable([float()]) :: {non_neg_integer(), float()}
  def most_probable(q) do
    {p, region} = q |> Enum.with_index() |> Enum.max_by(fn {p, _} -> p end)
    {region, p}
  end

  @doc """
  The upper level's prior over its plans, E: `sum_S Q(S) p(plan | S)`, with `p(plan | S)`
  uniform over `:stay` and the exits region `S` has. A plan through an exit no region with
  any belief has gets 0, which the engine treats as "not an option".
  """
  @spec plan_prior(map(), [float()]) :: [float()]
  def plan_prior(%{policies: policies, exits: exits}, q) do
    for [action] <- policies do
      q
      |> Enum.with_index()
      |> Enum.reduce(0.0, fn {p, region}, acc ->
        options = [:stay | Map.get(exits, region, [])]
        if action in options, do: acc + p / length(options), else: acc
      end)
    end
  end

  @doc """
  One upper step from the region belief `q`: the engine's own
  `ActiveInferenceCore.DiscreteTime.choose_action/5` on the upper model, with `q` as its
  prior, `plan_prior/2` as E, and no observation.

  Returns `%{policy_posterior, f, g, prior, belief, predicted, message}`: the posterior
  over plans, their F and G, E, the upper belief after the step (equal to `q`), the region
  predicted one upper step ahead (averaged over the plans) and the message `m`, the
  region outcome that prediction implies under the region likelihood.

  `opts[:provenance]` is merged into the bundle handed to the engine (ids for telemetry);
  `opts[:t]` is the tick, used only by the engine's seeded draw, which this step does not
  read.
  """
  @spec upper_step(map(), [float()], keyword()) :: map()
  def upper_step(upper, q, opts \\ []) do
    prior = plan_prior(upper, q)

    bundle =
      upper
      |> Map.merge(%{d: q, e: prior})
      |> Map.merge(Keyword.get(opts, :provenance, %{}))

    result = DiscreteTime.choose_action(bundle, %{}, [], Keyword.get(opts, :t, 0))
    predicted = predicted(result.beliefs, result.policy_posterior)

    %{
      policy_posterior: result.policy_posterior,
      f: result.f,
      g: result.g,
      prior: prior,
      belief: result.marginal_state_belief,
      predicted: predicted,
      message: message(upper, predicted)
    }
  end

  # sum_pi Q(pi) (B[pi] Q(S)): the engine's predicted next belief under each plan,
  # averaged over the plan posterior.
  defp predicted(beliefs, policy_posterior) do
    policy_posterior
    |> Enum.with_index()
    |> Enum.map(fn {weight, plan} -> M.scale(Enum.at(Map.fetch!(beliefs, plan), 1), weight) end)
    |> Enum.reduce(&M.add/2)
  end

  @doc """
  The message down, `m(o) = sum_S' A_U[o | S'] predicted(S')`: the region outcome the
  upper level predicts for a region belief `predicted` one step ahead.
  """
  @spec message(map(), [float()]) :: [float()]
  def message(%{a: a}, predicted), do: M.matvec(a, predicted)

  @doc "The uniform message over `n_regions` region outcomes (the upper level switched off)."
  @spec uniform_message(pos_integer()) :: [float()]
  def uniform_message(n_regions), do: List.duplicate(1.0 / n_regions, n_regions)

  @doc """
  The preferences the lower level plans with: `c[o] + ln m(region of o)`. `c` is the
  bundle's goal / hit part; an entry of `m` that is 0 is read at the engine's floor.
  """
  @spec compose_c([float()], [float()], pos_integer()) :: [float()]
  def compose_c(c, message, n_regions) do
    ln_m = message |> M.log_eps() |> List.to_tuple()

    c
    |> Enum.with_index()
    |> Enum.map(fn {x, o} -> x + elem(ln_m, rem(o, n_regions)) end)
  end

  @doc """
  The experiment's control with a random next region (arm R): swap the entries of
  `message` for the most likely next region and for a uniformly drawn neighbour of
  `current`. "Most likely next" is the neighbour with the largest entry (ties to the
  lowest id). The draw is a pure function of `seed` and the tick `t`, a stream of its own.

  Returns `{message, drawn}`; `drawn` is nil, and the message unchanged, for a region
  without neighbours.
  """
  @spec swap_message([float()], non_neg_integer(), map(), integer(), integer()) ::
          {[float()], non_neg_integer() | nil}
  def swap_message(message, current, %{neighbours: neighbours}, seed, t) do
    case Map.get(neighbours, current, []) do
      [] ->
        {message, nil}

      near ->
        likely = Enum.max_by(near, &Enum.at(message, &1))
        rng = :rand.seed_s(:exsss, :erlang.phash2({:arm_r, seed, t}, 4_294_967_296))
        {k, _} = :rand.uniform_s(length(near), rng)
        drawn = Enum.at(near, k - 1)

        swapped =
          message
          |> List.replace_at(likely, Enum.at(message, drawn))
          |> List.replace_at(drawn, Enum.at(message, likely))

        {swapped, drawn}
    end
  end
end
