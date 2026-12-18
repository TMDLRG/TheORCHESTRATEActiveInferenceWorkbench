defmodule WorkbenchWeb.SpecCompiler do
  @moduledoc """
  Expansion Phase J — compile a saved `WorldModels.Spec` against a
  concrete world (maze) into a runnable bundle + agent opts.

  The Builder produces a spec — a declarative composition of A/B/C/D
  blocks, planner choice, learners, etc. The Engine needs a bundle
  sized for the world it will run in. This module is the bridge:

      SpecCompiler.compile(spec, maze) -> {:ok, bundle, agent_opts}

  No process mucking, no Mnesia writes. Given the same spec and maze the same
  bundle content comes back, with ONE documented exception: `:bundle_id` is an
  *instance* identity generated per build (random, so two builds of the same spec
  are distinguishable in Glass -- see `AgentPlane.BundleBuilder`); compare bundles
  with `Map.delete(bundle, :bundle_id)` (issue #29 item 13).

  Archetype rules (reused, not redefined):

    * `pomdp_maze` — default path through `BundleBuilder.for_maze/1`
      using `spec.bundle_params` (horizon, policy_depth,
      preference_strength). Naïve `Plan` action.
    * `dirichlet_pomdp` — same bundle, but seed A and B weak so the
      `DirichletUpdateA/B` learners have room to adjust them; include
      the two learner modules in the action set.
    * `hmm` — perception-only, shrinks policies to horizon=1 and drops
      `Plan`/`Act` from the set.
  ## What the canvas controls (issue #187)

  Only blocks **wired** into the action loop count
  (`WorldModels.Spec.Topology.wired_nodes/1`); an orphan block on the canvas
  changes nothing. The wired blocks are read as follows:

    * `bundle` — `horizon`, `policy_depth`, `preference_strength` (over the
      spec's `bundle_params`).
    * `likelihood_matrix` / `transition_matrix` / `prior_vector` — `init`
      strategy and `cells` fill A, B and D. A is `n_obs x n_states`; one custom B
      matrix is applied to every action; a bad shape or a non-stochastic column
      is `{:error, {:invalid_matrix, slot}}`.
    * `preference_vector` — `goal_weight` is the preference strength,
      `epistemic_only?` makes C uniform.
    * `epistemic_preference` — weights of the two EFE terms. C is scaled by
      `pragmatic_weight / epistemic_weight` (0 gives a uniform C) and the whole
      of G by `epistemic_weight`.
    * `plan.temperature` — softmax temperature of the policy posterior.
    * `plan.lookahead` / `sophisticated_planner.lookahead` — steps beyond the plan that are
      valued by the expected free energy still to come (the bundle's `:lookahead`).
    * `perceive.n_iters`, `sophisticated_planner.*`, `dirichlet_*_learner.*` —
      returned in `agent_opts` for the Episode to pass to the actions.

  The spec's saved blanket (channels + action vocabulary) wins over the
  `:blanket` option; use `agent_blanket/3` to start the agent with the same one.

  ## The two-level agent (L5)

  A spec is two-level when an edge runs from a `meta_agent` block's `preference` port
  to the `preference` port of a wired `sub_agent`, and
  `WorldModels.Spec.TwoLevelRelease` says that wire is honoured (`two_level?/1`). Such a
  spec compiles through `AgentPlane.BundleBuilder.TwoLevel` to one agent with a two-level
  model, planned by `AgentPlane.Actions.HierarchicalPlan` (`planner: :hierarchical`);
  design and gates in `docs/decisions/l5-two-level-model.md`. Its blanket carries the
  maze's `:region` channel, so every start path takes the agent's blanket from
  `agent_blanket/3`, which knows the maze.

  `preference_strength` sets both the lower level's goal logit and the upper level's
  preference for the goal's region; `horizon` and `policy_depth` set the lower plans. A
  stored `lookahead` is ignored (the lower level uses 0). What the two-level model does
  not cover is refused with `{:error, {:two_level_unsupported, reason}}`
  (`WorkbenchWeb.SpecErrors` has the sentences): another archetype, learner blocks, a
  sophisticated planner, a wired `plan` block, epistemic settings, a C or precision
  override, a custom A or B, a start that is not one open tile, a reduced move set, a
  cue maze, more than one upper block, and a likelihood of more than 1,000,000 entries.
  Every other spec compiles as before.

  Disabled archetypes return `{:error, :archetype_disabled}`; unknown
  archetypes return `{:error, :unknown_archetype}`. Callers (`/labs`,
  Builder's Instantiate) surface these to the user.
  """

  alias AgentPlane.Actions.{DirichletUpdateA, DirichletUpdateB}
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.TwoLevel
  alias SharedContracts.Blanket
  alias WorldModels.{Archetypes, Spec}
  alias WorldModels.Spec.{BlockSchema, Topology, TwoLevelRelease}
  alias WorldPlane.{Maze, Regions}

  @type compile_ok :: {:ok, bundle :: map(), agent_opts :: keyword()}
  @type compile_err :: {:error, atom() | {atom(), term()}}

  @spec compile(Spec.t(), Maze.t(), keyword()) :: compile_ok() | compile_err()
  def compile(%Spec{} = spec, %Maze{} = maze, opts \\ []) do
    nodes = Topology.wired_nodes(spec.topology)

    if two_level?(spec),
      do: compile_two_level(spec, nodes, maze, opts),
      else: compile_one_level(spec, nodes, maze, opts)
  end

  defp compile_one_level(spec, nodes, maze, opts) do
    with {:ok, archetype} <- fetch_archetype(spec),
         :ok <- ensure_enabled(archetype),
         {:ok, blanket} <- blanket(spec, opts),
         opts = Keyword.put(opts, :blanket, blanket),
         {:ok, bundle, agent_opts} <- compile_for(archetype, spec, nodes, maze, opts),
         bundle = Map.put(bundle, :spec_id, spec.id),
         {:ok, bundle} <- apply_topology_overrides(bundle, nodes),
         # Issue #18/#28: a custom matrix or any other override that leaves the
         # bundle structurally invalid is a compile error, not a late crash.
         :ok <- validate_bundle(bundle) do
      {:ok, bundle, agent_opts}
    end
  end

  @doc """
  The topology with the block types its archetype needs. They are checked, not stored:
  they are not part of what the user composed (and must not change the spec's hash).
  """
  @spec required_topology(term(), String.t() | nil) :: map()
  def required_topology(topology, archetype_id) do
    topology = Topology.normalize(topology)

    required =
      case Archetypes.fetch(archetype_id) do
        %{required_types: types} -> types
        _ -> []
      end

    %{topology | required_types: Enum.uniq(topology.required_types ++ required)}
  end

  @doc """
  Whether the canvas of `spec` is complete, as the Builder's Instantiate demands. Every
  page that starts a saved spec asks this first: Studio and Labs used to run specs that
  the Builder refuses (issue #333). `compile/3` itself ignores unwired blocks and does
  not check. A spec without a canvas (`/world`) has none to check.
  """
  @spec validate(Spec.t()) :: :ok | {:error, {:invalid_topology, [Topology.error()]}}
  def validate(%Spec{topology: nil}), do: :ok

  def validate(%Spec{} = spec) do
    case Topology.validate(required_topology(spec.topology, spec.archetype_id)) do
      :ok -> :ok
      {:error, errors} -> {:error, {:invalid_topology, errors}}
    end
  end

  @doc """
  The blanket a spec's agent must run with: the saved channels and action
  vocabulary laid over `opts[:blanket]` (default: the maze blanket). Unknown
  channels/actions are `{:error, {:invalid_blanket, names}}`.
  """
  @spec blanket(Spec.t(), keyword()) :: {:ok, Blanket.t()} | {:error, {:invalid_blanket, list()}}
  def blanket(%Spec{} = spec, opts \\ []) do
    base = Keyword.get_lazy(opts, :blanket, &Blanket.maze_default/0)
    saved = spec.blanket || %{}
    channels = non_empty(saved[:observation_channels], base.observation_channels)
    actions = non_empty(saved[:action_vocabulary], base.action_vocabulary)

    case (channels -- Map.keys(base.channel_specs)) ++ (actions -- base.action_vocabulary) do
      [] ->
        {:ok,
         base
         |> Blanket.with_observation_channels(channels)
         |> Blanket.with_action_vocabulary(actions)}

      unknown ->
        {:error, {:invalid_blanket, unknown}}
    end
  end

  defp non_empty([_ | _] = list, _default), do: list
  defp non_empty(_, default), do: default

  @doc """
  The blanket the agent of `spec` must be started with in `maze`: `blanket/2`, and for a
  two-level spec (`two_level?/1`) the maze's `:region` channel as well, sized for the
  maze's regions. Every page that starts a saved spec uses this one: the world then
  reports the region, and the agent's observation adapter finds it.
  """
  @spec agent_blanket(Spec.t(), Maze.t(), keyword()) ::
          {:ok, Blanket.t()} | {:error, {:invalid_blanket, list()}}
  def agent_blanket(%Spec{} = spec, %Maze{} = maze, opts \\ []) do
    with {:ok, blanket} <- blanket(spec, opts) do
      if two_level?(spec),
        do: {:ok, with_regions(blanket, Regions.partition(maze))},
        else: {:ok, blanket}
    end
  end

  defp with_regions(blanket, regions),
    do: Blanket.with_region_channel(blanket, Regions.count(regions))

  @doc """
  Whether `spec` compiles to a two-level agent: an edge runs from a `meta_agent` block's
  `preference` port to the `preference` port of a `sub_agent` block, and
  `WorldModels.Spec.TwoLevelRelease.two_level?/0` says that wire is honoured. The upper
  block's output wired anywhere else (an assembler's C port takes it) does not count.
  """
  @spec two_level?(Spec.t()) :: boolean()
  def two_level?(%Spec{topology: nil}), do: false

  def two_level?(%Spec{} = spec),
    do: TwoLevelRelease.two_level?() and upper_blocks(spec) != []

  # The ids of the meta_agent blocks wired into a sub_agent's preference port.
  defp upper_blocks(%Spec{} = spec) do
    %{nodes: nodes, edges: edges} = Topology.normalize(spec.topology)
    types = for %{id: id, type: type} <- nodes, into: %{}, do: {id, type}

    for %{from_node: from, from_port: "preference", to_node: to, to_port: "preference"} <- edges,
        types[from] == "meta_agent",
        types[to] == "sub_agent",
        uniq: true,
        do: from
  end

  @doc """
  Episode options for a compiled spec: the `agent_opts` of `compile/3` under the
  names `WorkbenchWeb.Episode` uses.
  """
  @spec episode_opts(keyword()) :: keyword()
  def episode_opts(agent_opts) do
    [
      planner_mode: Keyword.get(agent_opts, :planner, :naive),
      planner_params: Keyword.get(agent_opts, :planner_params, %{}),
      extra_actions: Keyword.get(agent_opts, :extra_actions, []),
      perceive_params: Keyword.get(agent_opts, :perceive_params, %{}),
      learner_params: Keyword.get(agent_opts, :learner_params, %{})
    ]
  end

  @doc """
  The `BundleBuilder.for_maze/1` options a cue maze needs: where the cue tile and the two
  arms are (left to right, not which pays). `[]` for every other maze. Every page that
  builds a maze model adds them.
  """
  @spec cue_task_opts(Maze.t()) :: keyword()
  def cue_task_opts(%Maze{cue_tile: nil}), do: []

  def cue_task_opts(%Maze{cue_tile: {cc, cr}, goal: goal, decoys: decoys, width: width}) do
    arms = [goal | decoys] |> Enum.sort() |> Enum.map(fn {c, r} -> r * width + c end)
    [cue_task: %{cue_idx: cr * width + cc, arms: arms}]
  end

  @doc "Flat index of the maze's goal tile (what the agent should believe is the goal)."
  @spec goal_idx(Maze.t()) :: non_neg_integer()
  def goal_idx(%Maze{goal: {c, r}, width: w}), do: r * w + c

  defp validate_bundle(bundle) do
    case AgentPlane.BundleValidator.validate(bundle) do
      :ok -> :ok
      {:error, e} -> {:error, {:invalid_bundle, e.details.reasons}}
    end
  end

  # ----------------------------------------------------------------------------
  # Archetype-specific compilation
  # ----------------------------------------------------------------------------

  defp compile_for(%Archetypes{id: "pomdp_maze"}, spec, nodes, maze, opts) do
    with {:ok, base} <- base_bundle(spec, nodes, maze, opts) do
      with_learners(base, common_opts(nodes), learners(nodes))
    end
  end

  defp compile_for(%Archetypes{id: "dirichlet_pomdp"}, spec, nodes, maze, opts) do
    # The archetype learns by definition: without learner blocks on the canvas
    # both A and B are learned with the actions' default parameters.
    learners =
      case learners(nodes) do
        [] -> [{DirichletUpdateA, %{}}, {DirichletUpdateB, %{}}]
        wired -> wired
      end

    with {:ok, base} <- base_bundle(spec, nodes, maze, opts) do
      # Stored on the bundle so Glass can show the learning signal.
      base |> Map.put(:weak_priors?, true) |> with_learners(common_opts(nodes), learners)
    end
  end

  defp compile_for(%Archetypes{id: "hmm"}, spec, nodes, maze, opts) do
    # HMM is perception-only — horizon 1, no planner, no acting.
    hmm_opts =
      opts
      |> Keyword.put(:horizon, 1)
      |> Keyword.put(:policy_depth, 1)

    with {:ok, base} <- base_bundle(spec, nodes, maze, hmm_opts) do
      {:ok, Map.put(base, :hmm?, true),
       [planner: :none, extra_actions: [], perceive_params: perceive_params(nodes)]}
    end
  end

  defp compile_for(%Archetypes{id: other}, _spec, _nodes, _maze, _opts) do
    {:error, {:unsupported_archetype, other}}
  end

  defp common_opts(nodes) do
    [
      planner: planner_for_topology(nodes),
      planner_params: planner_params_for_topology(nodes),
      perceive_params: perceive_params(nodes)
    ]
  end

  # Issue #7: the learner actions are no-ops unless learning is enabled, and
  # inference only uses the learned counts when it is. Issue #71: a wired learner block
  # enables learning on any archetype.
  defp with_learners(bundle, agent_opts, []),
    do: {:ok, bundle, Keyword.put(agent_opts, :extra_actions, [])}

  defp with_learners(bundle, agent_opts, learners) do
    {:ok, Map.put(bundle, :learning_enabled, true),
     agent_opts ++
       [extra_actions: Enum.map(learners, &elem(&1, 0)), learner_params: Map.new(learners)]}
  end

  defp learners(nodes) do
    for {type, mod} <- [
          {"dirichlet_a_learner", DirichletUpdateA},
          {"dirichlet_b_learner", DirichletUpdateB}
        ],
        params = params_of(nodes, type),
        params != nil do
      {mod,
       %{
         prior_concentration: params["prior_concentration"],
         learning_rate: params["learning_rate"],
         decay: params["decay"]
       }}
    end
  end

  defp perceive_params(nodes) do
    case params_of(nodes, "perceive") do
      nil -> %{}
      params -> %{n_iters: params["n_iters"]}
    end
  end

  # Validated + typed params of the first wired node of `type` (nil if none).
  defp params_of(nodes, type) do
    case Enum.find(nodes, &(&1.type == type)) do
      nil -> nil
      n -> typed_params(n)
    end
  end

  defp typed_params(n), do: n.type |> BlockSchema.validate(n[:params] || %{}) |> elem(0)

  # ----------------------------------------------------------------------------
  # The two-level agent (docs/decisions/l5-two-level-model.md, "Build contract")
  # ----------------------------------------------------------------------------

  defp compile_two_level(spec, nodes, maze, opts) do
    with {:ok, archetype} <- fetch_archetype(spec),
         :ok <- ensure_enabled(archetype),
         :ok <- two_level_supported(archetype, spec, nodes, maze),
         {:ok, blanket} <- blanket(spec, opts),
         :ok <- all_moves(blanket),
         regions = Regions.partition(maze),
         {:ok, start_idx} <- two_level_start(spec, nodes, maze, regions),
         :ok <- two_level_size(maze, regions),
         {:ok, bundle} <- two_level_bundle(spec, nodes, maze, blanket, regions, start_idx, opts),
         :ok <- validate_bundle(bundle) do
      {:ok, bundle,
       [
         planner: :hierarchical,
         planner_params: %{},
         extra_actions: [],
         perceive_params: perceive_params(nodes)
       ]}
    end
  end

  defp unsupported(reason), do: {:error, {:two_level_unsupported, reason}}

  # What the two-level model does not cover, by the first reason found.
  defp two_level_supported(archetype, spec, nodes, maze) do
    saved = spec.bundle_params || %{}
    wired? = fn types -> Enum.any?(nodes, &(&1.type in types)) end
    init = fn type -> (params_of(nodes, type) || %{})["init"] end

    cond do
      archetype.id != "pomdp_maze" ->
        unsupported(:archetype)

      Enum.count(nodes, &(&1.type == "meta_agent")) > 1 ->
        unsupported(:upper_blocks)

      maze.cue_tile != nil ->
        unsupported(:cue_maze)

      wired?.(["dirichlet_a_learner", "dirichlet_b_learner"]) or saved[:learning_enabled] == true ->
        unsupported(:learners)

      wired?.(["sophisticated_planner"]) ->
        unsupported(:planner)

      wired?.(["plan"]) ->
        unsupported(:plan_block)

      wired?.(["epistemic_preference"]) or
          (params_of(nodes, "preference_vector") || %{})["epistemic_only?"] == true ->
        unsupported(:epistemic)

      saved[:c_preference_override] != nil or saved[:precision_vector] != nil ->
        unsupported(:preference_override)

      init.("likelihood_matrix") not in [nil, "maze_geometry"] or
          init.("transition_matrix") not in [nil, "deterministic_maze"] ->
        unsupported(:custom_matrix)

      true ->
        :ok
    end
  end

  defp all_moves(%Blanket{action_vocabulary: actions}) do
    if Enum.sort(actions) == Enum.sort(Blanket.maze_default().action_vocabulary),
      do: :ok,
      else: unsupported(:moves)
  end

  # The start must be one open tile: the maze's start, or a point mass on an open tile.
  defp two_level_start(spec, nodes, maze, regions) do
    {sc, sr} = maze.start
    saved = spec.bundle_params || %{}
    prior = params_of(nodes, "prior_vector") || %{"init" => "start_tile"}

    cond do
      saved[:d_prior] not in [nil, :start_tile, "start_tile"] ->
        unsupported(:start)

      prior["init"] == "start_tile" ->
        {:ok, sr * maze.width + sc}

      prior["init"] == "point_mass" ->
        idx = prior["point_mass_idx"]
        tile = is_integer(idx) and {rem(idx, maze.width), div(idx, maze.width)}

        if is_integer(idx) and idx >= 0 and Map.has_key?(regions, tile),
          do: {:ok, idx},
          else: unsupported(:start)

      true ->
        unsupported(:start)
    end
  end

  # Checked here, before anything is built, so that the answer is a sentence.
  defp two_level_size(maze, regions) do
    entries = 64 * Regions.count(regions) * maze.width * maze.height
    if entries > TwoLevel.max_a_entries(), do: unsupported(:size), else: :ok
  end

  defp two_level_bundle(spec, nodes, maze, blanket, regions, start_idx, opts) do
    width = maze.width
    saved = visible_params(spec.bundle_params || %{}, nodes)

    walls =
      maze.grid
      |> Enum.filter(fn {_k, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * width + c end)

    # The stored `lookahead` (30 in every saved copy of the L5 example) is not handed on:
    # the lower level of the two-level model looks no further than its plans.
    optional =
      for key <- [:wall_hit_penalty, :cue_reliability], value = saved[key], do: {key, value}

    {:ok,
     TwoLevel.build(
       [
         width: width,
         height: maze.height,
         start_idx: start_idx,
         goal_idx: goal_idx(maze),
         walls: walls,
         blanket: with_regions(blanket, regions),
         regions: Map.new(regions, fn {{c, r}, region} -> {r * width + c, region} end),
         horizon: opts[:horizon] || saved[:horizon] || 3,
         policy_depth: opts[:policy_depth] || saved[:policy_depth] || 3,
         preference_strength: opts[:preference_strength] || saved[:preference_strength] || 4.0,
         spec_id: spec.id
       ] ++ optional
     )}
  rescue
    e in [ArgumentError, ArithmeticError] ->
      {:error, {:invalid_params, Exception.message(e)}}
  end

  # ----------------------------------------------------------------------------
  # Base bundle via BundleBuilder.for_maze/1 — same path /world uses today
  # ----------------------------------------------------------------------------

  defp base_bundle(spec, nodes, maze, opts) do
    width = maze.width
    height = maze.height

    walls =
      maze.grid
      |> Enum.filter(fn {_k, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * width + c end)

    {sc, sr} = maze.start
    saved = visible_params(spec.bundle_params || %{}, nodes)

    optional =
      for key <- [
            :wall_hit_penalty,
            :c_preference_override,
            :precision_vector,
            :learning_enabled,
            :d_prior,
            :cue_reliability,
            :lookahead
          ],
          value = saved[key],
          do: {key, value}

    optional = optional ++ cue_task_opts(maze)

    {:ok,
     BundleBuilder.for_maze(
       [
         width: width,
         height: height,
         start_idx: sr * width + sc,
         goal_idx: goal_idx(maze),
         walls: walls,
         blanket: Keyword.fetch!(opts, :blanket),
         horizon: opts[:horizon] || saved[:horizon] || 3,
         policy_depth: opts[:policy_depth] || saved[:policy_depth] || 3,
         preference_strength: opts[:preference_strength] || saved[:preference_strength] || 4.0,
         spec_id: spec.id
       ] ++ optional
     )}
  rescue
    # The builders reject impossible sizes (policy space, horizon...) by raising;
    # for a spec that is a compile error to show, not a crash.
    e in [ArgumentError, ArithmeticError] ->
      {:error, {:invalid_params, Exception.message(e)}}
  end

  # What the user sees on the canvas wins over the stored numbers.

  defp visible_params(stored, nodes) do
    bundle = node_params(nodes, "bundle")
    preference = node_params(nodes, "preference_vector")

    stored
    |> Map.merge(Map.take(bundle, [:horizon, :policy_depth, :preference_strength]))
    |> then(fn m ->
      case preference do
        %{goal_weight: w} -> Map.put(m, :preference_strength, w)
        _ -> m
      end
    end)
  end

  # Only the params the block really carries (no schema defaults), so a block
  # without an explicit value does not override the stored one.
  defp node_params(nodes, type) do
    case Enum.find(nodes, &(&1.type == type)) do
      nil ->
        %{}

      n ->
        given = Map.new(n[:params] || %{}, fn {k, v} -> {to_string(k), v} end)
        typed = typed_params(n)

        for key <- [:horizon, :policy_depth, :preference_strength, :goal_weight],
            Map.has_key?(given, Atom.to_string(key)),
            into: %{},
            do: {key, typed[Atom.to_string(key)]}
    end
  end

  # ----------------------------------------------------------------------------
  # Topology-driven overrides
  # ----------------------------------------------------------------------------

  defp planner_for_topology(nodes) do
    if Enum.any?(nodes, &(&1.type == "sophisticated_planner")),
      do: :sophisticated,
      else: :naive
  end

  # Issue #9: the `sophisticated_planner` node's horizon / tree_policy /
  # beam_width / discount used to be dropped, so a Builder beam node ran with the
  # action's schema defaults. Extract them (typed) for Episode to pass through.
  defp planner_params_for_topology(nodes) do
    case Enum.find(nodes, &(&1.type == "sophisticated_planner")) do
      nil ->
        %{}

      n ->
        params = Map.new(n[:params] || %{}, fn {k, v} -> {to_string(k), v} end)

        %{}
        |> put_int(params, "horizon", :horizon)
        |> put_int(params, "beam_width", :beam_width)
        |> put_float(params, "discount", :discount)
        |> put_string(params, "tree_policy", :tree_policy)
    end
  end

  defp put_int(acc, params, key, name) do
    case Map.get(params, key) do
      n when is_integer(n) -> Map.put(acc, name, n)
      f when is_float(f) -> Map.put(acc, name, round(f))
      _ -> acc
    end
  end

  defp put_float(acc, params, key, name) do
    case Map.get(params, key) do
      n when is_number(n) -> Map.put(acc, name, n * 1.0)
      _ -> acc
    end
  end

  defp put_string(acc, params, key, name) do
    case Map.get(params, key) do
      s when is_binary(s) -> Map.put(acc, name, s)
      _ -> acc
    end
  end

  defp apply_topology_overrides(bundle, nodes) do
    with {:ok, bundle} <- apply_matrix(bundle, nodes, "likelihood_matrix", :a),
         {:ok, bundle} <- apply_matrix(bundle, nodes, "transition_matrix", :b),
         {:ok, bundle} <- apply_prior(bundle, params_of(nodes, "prior_vector")) do
      {:ok,
       bundle
       |> apply_epistemic_only(params_of(nodes, "preference_vector"))
       |> apply_efe_weights(params_of(nodes, "epistemic_preference"))
       |> apply_temperature(params_of(nodes, "plan"))
       |> apply_lookahead(Enum.find(nodes, &(&1.type in ["plan", "sophisticated_planner"])))}
    end
  end

  # -- A / B ---------------------------------------------------------------

  defp apply_matrix(bundle, nodes, type, slot) do
    case params_of(nodes, type) do
      nil -> {:ok, bundle}
      params -> fill(bundle, slot, params["init"], params["cells"])
    end
  end

  # The base bundle already carries the world's own geometry.
  defp fill(bundle, :a, "maze_geometry", _), do: {:ok, bundle}
  defp fill(bundle, :b, "deterministic_maze", _), do: {:ok, bundle}

  # `custom` with no cells yet: an error, not a silent fallback.
  defp fill(bundle, slot, "custom", cells) do
    if stochastic?(cells, expected_shape(bundle, slot)),
      do: {:ok, put_slot(bundle, slot, cells)},
      else: {:error, {:invalid_matrix, slot}}
  end

  defp fill(bundle, slot, init, _cells)
       when init in ["uniform", "identity", "identity_like", "random"] do
    {rows, cols} = expected_shape(bundle, slot)
    {:ok, put_slot(bundle, slot, filled(init, rows, cols))}
  end

  defp fill(_bundle, slot, _init, _cells), do: {:error, {:invalid_matrix, slot}}

  # `geometry: :custom` tells the attach preflight that A no longer encodes the
  # walls of one particular maze, so there is no layout to compare.
  defp put_slot(bundle, :a, cells),
    do: bundle |> Map.put(:a, cells) |> Map.put(:geometry, :custom)

  defp put_slot(bundle, :b, cells),
    do: Map.put(bundle, :b, Map.new(bundle.b, fn {action, _} -> {action, cells} end))

  defp filled("uniform", rows, cols),
    do: List.duplicate(List.duplicate(1.0 / rows, cols), rows)

  defp filled("identity", rows, cols),
    do: for(i <- 0..(rows - 1), do: for(j <- 0..(cols - 1), do: if(i == j, do: 1.0, else: 0.0)))

  # State s is mostly seen as observation code rem(s, n_obs).
  defp filled("identity_like", rows, cols) do
    rest = 0.1 / max(rows - 1, 1)

    for i <- 0..(rows - 1) do
      for j <- 0..(cols - 1), do: if(i == rem(j, rows), do: 0.9, else: rest)
    end
  end

  # Compilation is pure: "random" is a fixed pseudo-random matrix per shape.
  defp filled("random", rows, cols) do
    seed = :rand.seed_s(:exsss, {rows, cols, 187})

    {columns, _} =
      Enum.map_reduce(1..cols, seed, fn _, acc ->
        {col, acc} = Enum.map_reduce(1..rows, acc, fn _, a -> :rand.uniform_s(a) end)
        total = Enum.sum(col)
        {Enum.map(col, &(&1 / total)), acc}
      end)

    Enum.zip_with(columns, & &1)
  end

  # -- C / D / planner knobs -------------------------------------------------

  defp apply_prior(bundle, nil), do: {:ok, bundle}
  defp apply_prior(bundle, %{"init" => "start_tile"}), do: {:ok, bundle}

  defp apply_prior(bundle, %{"init" => init} = params) do
    n = bundle.dims.n_states

    case {init, params} do
      {"uniform", _} ->
        {:ok, %{bundle | d: List.duplicate(1.0 / n, n)}}

      {"point_mass", %{"point_mass_idx" => i}} when i < n ->
        {:ok, %{bundle | d: for(s <- 0..(n - 1), do: if(s == i, do: 1.0, else: 0.0))}}

      {"custom", %{"cells" => cells}} when length(cells) == n ->
        total = Enum.sum(cells)

        if total > 0 and Enum.all?(cells, &(&1 >= 0)),
          do: {:ok, %{bundle | d: Enum.map(cells, &(&1 / total))}},
          else: {:error, {:invalid_matrix, :d}}

      _ ->
        {:error, {:invalid_matrix, :d}}
    end
  end

  defp apply_epistemic_only(bundle, %{"epistemic_only?" => true}),
    do: scale_preference(bundle, 0.0)

  defp apply_epistemic_only(bundle, _), do: bundle

  # G = w_e * epistemic + w_p * pragmatic = w_e * (epistemic + (w_p/w_e) * pragmatic):
  # scale C by the ratio and G by w_e.
  defp apply_efe_weights(bundle, %{"epistemic_weight" => e, "pragmatic_weight" => p}) do
    bundle = scale_preference(bundle, p / max(e, 0.01))
    if e == 1.0, do: bundle, else: Map.put(bundle, :gamma_g, max(e, 0.01))
  end

  defp apply_efe_weights(bundle, _), do: bundle

  # Scaling log-preferences and renormalising keeps C a log distribution. A
  # factor of 0 is a UNIFORM log-preference, -ln n. (It used to hard-code index 2
  # from a stale 4-observation layout, issue #18.)
  defp scale_preference(bundle, 1.0), do: bundle

  defp scale_preference(bundle, factor) do
    scaled = Enum.map(bundle.c, &(&1 * factor))
    top = Enum.max(scaled)
    log_z = top + :math.log(Enum.sum(Enum.map(scaled, &:math.exp(&1 - top))))
    %{bundle | c: Enum.map(scaled, &(&1 - log_z))}
  end

  # The engine divides ln E - F - G by `:softmax_temperature`: lower is more
  # decisive, as the block says. (This passed 1/t, which turned the knob around.)
  defp apply_temperature(bundle, %{"temperature" => t}) when is_number(t) and t > 0,
    do: Map.put(bundle, :softmax_temperature, t * 1.0)

  defp apply_temperature(bundle, _), do: bundle

  # Only a block that really carries the value overrides the stored one.
  defp apply_lookahead(bundle, %{params: params} = node) when is_map(params) do
    if Map.has_key?(params, "lookahead") or Map.has_key?(params, :lookahead),
      do: Map.put(bundle, :lookahead, typed_params(node)["lookahead"]),
      else: bundle
  end

  defp apply_lookahead(bundle, _), do: bundle

  defp expected_shape(bundle, :a), do: {bundle.dims.n_obs, bundle.dims.n_states}
  defp expected_shape(bundle, :b), do: {bundle.dims.n_states, bundle.dims.n_states}

  # Right shape, non-negative, and every column a probability distribution.
  defp stochastic?(cells, {rows, cols}) do
    is_list(cells) and length(cells) == rows and
      Enum.all?(cells, fn r ->
        is_list(r) and length(r) == cols and Enum.all?(r, &(is_number(&1) and &1 >= 0))
      end) and
      cells |> Enum.zip_with(&Enum.sum/1) |> Enum.all?(&(abs(&1 - 1.0) < 1.0e-3))
  end

  # ----------------------------------------------------------------------------
  # Archetype + enabled-guard helpers
  # ----------------------------------------------------------------------------

  defp fetch_archetype(%Spec{archetype_id: id}) do
    case Archetypes.fetch(id) do
      nil -> {:error, :unknown_archetype}
      a -> {:ok, a}
    end
  end

  defp ensure_enabled(%Archetypes{disabled?: true}), do: {:error, :archetype_disabled}
  defp ensure_enabled(%Archetypes{}), do: :ok
end
