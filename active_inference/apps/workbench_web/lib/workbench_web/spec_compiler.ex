defmodule WorkbenchWeb.SpecCompiler do
  @moduledoc """
  Expansion Phase J — compile a saved `WorldModels.Spec` against a
  concrete world (maze) into a runnable bundle + agent opts.

  The Builder produces a spec — a declarative composition of A/B/C/D
  blocks, planner choice, learners, etc. The Engine needs a bundle
  sized for the world it will run in. This module is the bridge:

      SpecCompiler.compile(spec, maze) -> {:ok, bundle, agent_opts}

  **Pure** — no process mucking, no Mnesia writes. Given the same spec
  and maze, the same bundle comes back.

  Archetype rules (reused, not redefined):

    * `pomdp_maze` — default path through `BundleBuilder.for_maze/1`
      using `spec.bundle_params` (horizon, policy_depth,
      preference_strength). Naïve `Plan` action.
    * `dirichlet_pomdp` — same bundle, but seed A and B weak so the
      `DirichletUpdateA/B` learners have room to adjust them; include
      the two learner modules in the action set.
    * `hmm` — perception-only, shrinks policies to horizon=1 and drops
      `Plan`/`Act` from the set.
    * Any spec whose topology contains a `sophisticated_planner` node
      overrides the planner choice (Plan → SophisticatedPlan).
    * Any spec whose topology contains an `epistemic_preference` block
      with `pragmatic_weight == 0.0` flattens C to a uniform log-preference.
    * Matrix blocks with `init: "custom"` and a non-empty `cells` list
      replace the corresponding slot after shape validation (A is n_obs x n_states; one custom B matrix is applied to every action); a bad shape is `{:error, {:invalid_matrix, slot}}`.

  Disabled archetypes return `{:error, :archetype_disabled}`; unknown
  archetypes return `{:error, :unknown_archetype}`. Callers (`/labs`,
  Builder's Instantiate) surface these to the user.
  """

  alias AgentPlane.BundleBuilder
  alias WorldModels.{Archetypes, Spec}
  alias WorldPlane.Maze

  @type compile_ok :: {:ok, bundle :: map(), agent_opts :: keyword()}
  @type compile_err :: {:error, atom() | {atom(), term()}}

  @spec compile(Spec.t(), Maze.t(), keyword()) :: compile_ok() | compile_err()
  def compile(%Spec{} = spec, %Maze{} = maze, opts \\ []) do
    with {:ok, archetype} <- fetch_archetype(spec),
         :ok <- ensure_enabled(archetype),
         {:ok, bundle, agent_opts} <- compile_for(archetype, spec, maze, opts),
         bundle = Map.put(bundle, :spec_id, spec.id),
         {:ok, bundle} <- apply_topology_overrides(bundle, spec.topology),
         # Issue #18/#28: a custom matrix or any other override that leaves the
         # bundle structurally invalid is a compile error, not a late crash.
         :ok <- validate_bundle(bundle) do
      {:ok, bundle, agent_opts}
    end
  end

  defp validate_bundle(bundle) do
    case AgentPlane.BundleValidator.validate(bundle) do
      :ok -> :ok
      {:error, e} -> {:error, {:invalid_bundle, e.details.reasons}}
    end
  end

  # ----------------------------------------------------------------------------
  # Archetype-specific compilation
  # ----------------------------------------------------------------------------

  defp compile_for(%Archetypes{id: "pomdp_maze"}, spec, maze, opts) do
    base = base_bundle(spec, maze, opts)
    planner = planner_for_topology(spec.topology)

    {:ok, base, [planner: planner, planner_params: planner_params_for_topology(spec.topology)]}
  end

  defp compile_for(%Archetypes{id: "dirichlet_pomdp"}, spec, maze, opts) do
    base =
      base_bundle(spec, maze, opts)
      # Weak A/B priors — the Dirichlet learners adjust these online
      # over the episode. Stored on the bundle so Glass can show the
      # learning signal.
      |> Map.put(:weak_priors?, true)
      # Issue #7: the learner actions are no-ops unless learning is enabled, and
      # inference only uses E[ln A] when it is.
      |> Map.put(:learning_enabled, true)

    planner = planner_for_topology(spec.topology)

    {:ok, base,
     [
       planner: planner,
       planner_params: planner_params_for_topology(spec.topology),
       extra_actions: [AgentPlane.Actions.DirichletUpdateA, AgentPlane.Actions.DirichletUpdateB]
     ]}
  end

  defp compile_for(%Archetypes{id: "hmm"}, spec, maze, opts) do
    # HMM is perception-only — horizon 1, no planner, no acting.
    hmm_opts =
      opts
      |> Keyword.put(:horizon, 1)
      |> Keyword.put(:policy_depth, 1)

    base = base_bundle(spec, maze, hmm_opts) |> Map.put(:hmm?, true)

    {:ok, base, [planner: :none, extra_actions: []]}
  end

  defp compile_for(%Archetypes{id: other}, _spec, _maze, _opts) do
    {:error, {:unsupported_archetype, other}}
  end

  # ----------------------------------------------------------------------------
  # Base bundle via BundleBuilder.for_maze/1 — same path /world uses today
  # ----------------------------------------------------------------------------

  defp base_bundle(spec, maze, opts) do
    width = maze.width
    height = maze.height

    walls =
      maze.grid
      |> Enum.filter(fn {_k, t} -> t == :wall end)
      |> Enum.map(fn {{c, r}, _} -> r * width + c end)

    {sc, sr} = maze.start
    {gc, gr} = maze.goal

    params = spec.bundle_params || %{}

    BundleBuilder.for_maze(
      width: width,
      height: height,
      start_idx: sr * width + sc,
      goal_idx: gr * width + gc,
      walls: walls,
      # The documented 2-arg form must work: default to the maze blanket.
      blanket: Keyword.get_lazy(opts, :blanket, &SharedContracts.Blanket.maze_default/0),
      horizon: Keyword.get(opts, :horizon, Map.get(params, :horizon, 3)),
      policy_depth: Keyword.get(opts, :policy_depth, Map.get(params, :policy_depth, 3)),
      preference_strength:
        Keyword.get(opts, :preference_strength, Map.get(params, :preference_strength, 4.0)),
      spec_id: spec.id
    )
  end

  # ----------------------------------------------------------------------------
  # Topology-driven overrides
  # ----------------------------------------------------------------------------

  defp planner_for_topology(%{nodes: nodes}) do
    if Enum.any?(nodes, &(&1.type == "sophisticated_planner")),
      do: :sophisticated,
      else: :naive
  end

  defp planner_for_topology(_), do: :naive

  # Issue #9: the `sophisticated_planner` node's horizon / tree_policy /
  # beam_width / discount used to be dropped, so a Builder beam node ran with the
  # action's schema defaults. Extract them (typed) for Episode to pass through.
  defp planner_params_for_topology(%{nodes: nodes}) do
    case Enum.find(nodes, &(&1.type == "sophisticated_planner")) do
      nil ->
        %{}

      %{params: params} ->
        params = params || %{}

        %{}
        |> put_int(params, "horizon", :horizon)
        |> put_int(params, "beam_width", :beam_width)
        |> put_float(params, "discount", :discount)
        |> put_string(params, "tree_policy", :tree_policy)
    end
  end

  defp planner_params_for_topology(_), do: %{}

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

  defp apply_topology_overrides(bundle, nil), do: {:ok, bundle}

  defp apply_topology_overrides(bundle, %{nodes: nodes}) do
    with {:ok, bundle} <- maybe_apply_custom_matrices(bundle, nodes) do
      {:ok, maybe_zero_pragmatic(bundle, nodes)}
    end
  end

  defp apply_topology_overrides(bundle, _), do: {:ok, bundle}

  # `pragmatic_weight == 0` means "no goal preference": a UNIFORM log-preference
  # over observations. (It used to hard-code index 2 from a stale 4-observation
  # layout, which on the 64-wide model made one goal observation the *least*
  # preferred and all others equal, issue #18.) -ln n keeps C a normalised log
  # distribution, so the EFE risk term is not shifted by logsumexp(C).
  defp maybe_zero_pragmatic(bundle, nodes) do
    epistemic =
      Enum.find(nodes, fn n ->
        n.type == "epistemic_preference" and
          to_float(Map.get(n.params || %{}, "pragmatic_weight"), 1.0) == 0.0
      end)

    if epistemic do
      n = length(bundle.c)
      %{bundle | c: List.duplicate(-:math.log(n), n)}
    else
      bundle
    end
  end

  defp maybe_apply_custom_matrices(bundle, nodes) do
    with {:ok, bundle} <- apply_custom(bundle, nodes, "likelihood_matrix", :a) do
      apply_custom(bundle, nodes, "transition_matrix", :b)
    end
  end

  # Custom cells must be a rectangular numeric matrix of the right shape for the
  # slot: A is n_obs x n_states; B (one matrix, applied to every action) is
  # n_states x n_states. Anything else is {:error, {:invalid_matrix, slot}}.
  defp apply_custom(bundle, nodes, node_type, slot) do
    node =
      Enum.find(nodes, fn n ->
        n.type == node_type and Map.get(n.params || %{}, "init") == "custom"
      end)

    case node do
      nil ->
        {:ok, bundle}

      %{params: params} ->
        cells = Map.get(params, "cells")

        cond do
          cells in [nil, []] ->
            {:ok, bundle}

          not shaped?(cells, expected_shape(bundle, slot)) ->
            {:error, {:invalid_matrix, slot}}

          slot == :a ->
            {:ok, Map.put(bundle, :a, cells)}

          slot == :b ->
            {:ok, Map.put(bundle, :b, Map.new(bundle.b, fn {action, _} -> {action, cells} end))}
        end
    end
  end

  defp expected_shape(bundle, :a), do: {bundle.dims.n_obs, bundle.dims.n_states}
  defp expected_shape(bundle, :b), do: {bundle.dims.n_states, bundle.dims.n_states}

  defp shaped?(cells, {rows, cols}) do
    is_list(cells) and length(cells) == rows and
      Enum.all?(cells, fn r ->
        is_list(r) and length(r) == cols and Enum.all?(r, &is_number/1)
      end)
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

  defp to_float(nil, default), do: default
  defp to_float(x, _) when is_float(x), do: x
  defp to_float(x, _) when is_integer(x), do: x * 1.0

  defp to_float(x, default) when is_binary(x) do
    case Float.parse(x) do
      {f, _} -> f
      :error -> default
    end
  end

  defp to_float(_, default), do: default
end
