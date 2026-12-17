defmodule AgentPlane.Hierarchical do
  @moduledoc """
  Two-level hierarchical composition of `AgentPlane.ActiveInferenceAgent`.
  G5 (RUNTIME_GAPS.md).  Cookbook recipes that teach hierarchical active
  inference use this as their Jido entry point.

  Topology:

      meta_agent (upper)      <-- context, slower -->
         |
         | modulates -> c_preference_override on lower bundle
         v
      base_agent (lower)      <-- observations, faster -->

  The caller selects a *context* (one of K contexts).  Each context
  maps to a C-preference vector for the base agent.  When the caller
  changes context, the base's C is swapped on the next step.  This is
  the minimal pattern that satisfies Ch 10's "context gates goals"
  interpretation without requiring a full Jido.Pod deployment. No page
  runs this module: Labs and Studio run the L5 example as one flat agent
  (issue #65).

  ## What the "meta" level is

  Two couplings, both explicit:

    * **context -> base C** (`switch_context/2`): the caller selects which
      preference vector the base agent plans with. No inference over a meta state
      is involved.
    * **sector -> base goal** (`new/1` with `:sectors`, then `select_sector/2`): the
      meta bundle is a real sector-level POMDP (`AgentPlane.SectorModel`, states =
      sectors, actions `:goto_k`, its own A/B/C/D) and a chosen sector rebuilds the
      base agent's model with that sector's subgoal tile as its goal. That rewrites
      the base likelihood A (a belief about the world), not its preference C, which
      stays the current context's. A two-level runner built on this coupling was
      reviewed and rejected (#65). Without `:sectors` the `:meta_bundle` is just the
      base maze model at a shorter horizon (the pre-#65 behaviour).

  The caller owns the loop: perceive on the base level, aggregate the tile belief with
  `SectorModel.sector_belief/2` as the meta observation, plan at the meta level, and
  call `select_sector/2` with `SectorModel.action_sector/1` of the chosen action.

  The module is pure -- callers own the actual `Jido.Agent` instances
  and step them via the standard actions. The module exports `new/1`,
  `switch_context/2` and `tick/1` only -- there is no `step/2` (issue #29 item 1).
  """

  alias AgentPlane.BundleBuilder

  @enforce_keys [:meta_bundle, :base_bundle, :contexts, :current_context]
  defstruct [
    :meta_bundle,
    :base_bundle,
    :contexts,
    :current_context,
    steps_in_context: 0,
    base_opts: [],
    sectors: nil,
    subgoals: nil,
    current_sector: nil
  ]

  @type context_id :: atom()
  @type t :: %__MODULE__{
          meta_bundle: map(),
          base_bundle: map(),
          # Context -> per-observation C-preference logits (length n_obs).
          contexts: %{context_id() => [float()]},
          current_context: context_id(),
          steps_in_context: non_neg_integer(),
          base_opts: keyword(),
          sectors: %{non_neg_integer() => non_neg_integer()} | nil,
          subgoals: %{non_neg_integer() => non_neg_integer()} | nil,
          current_sector: non_neg_integer() | nil
        }

  @doc """
  Build a 2-level hierarchy.

  Options:
    * `:base_opts` (keyword) -- passed to `BundleBuilder.for_maze/1` for the lower level.
    * `:meta_opts` (keyword, optional) -- upper-level bundle options.  When
      omitted, the meta uses the same maze as the base at half the horizon.
    * `:contexts` (required) -- `%{atom() => [float()]}` mapping each
      context to a C-preference-override vector.
    * `:initial_context` (atom) -- key in `:contexts`.
    * `:sectors` (optional) -- `%{tile_idx => sector_id}`. With it the meta bundle is a
      real sector-level POMDP (`AgentPlane.SectorModel`: states = sectors, actions
      `:goto_k`), its A/B differ from the base's, and `select_sector/2` retargets
      the base agent's goal tile (the sector's subgoal). `:subgoals` overrides the
      default subgoal tile of a sector (the open tile of that sector closest, in
      Manhattan distance, to the goal).
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    base_opts = Keyword.fetch!(opts, :base_opts)
    contexts = Keyword.fetch!(opts, :contexts)
    initial = Keyword.fetch!(opts, :initial_context)

    unless Map.has_key?(contexts, initial),
      do: raise(ArgumentError, "initial_context #{inspect(initial)} missing from contexts map")

    # Issue #237: every context C must match the base model's n_obs; a short vector made
    # the EFE risk silently truncate. n_obs comes from the base builder's dims.
    n_obs = BundleBuilder.for_maze(base_opts).dims.n_obs
    Enum.each(contexts, fn {id, c} -> check_context!(id, c, n_obs) end)

    # Lower bundle starts under the initial context.
    lower_opts =
      Keyword.put(base_opts, :c_preference_override, Map.fetch!(contexts, initial))

    base_bundle = BundleBuilder.for_maze(lower_opts)

    meta_opts =
      opts
      |> Keyword.get(:meta_opts, base_opts)
      |> Keyword.update(:horizon, 3, fn h -> max(div(h, 2), 2) end)
      |> Keyword.update(:policy_depth, 2, fn d -> max(div(d, 2), 1) end)

    sectors = Keyword.get(opts, :sectors)

    meta_bundle =
      if sectors do
        sector_meta(base_opts, sectors)
      else
        BundleBuilder.for_maze(meta_opts)
      end

    %__MODULE__{
      meta_bundle: meta_bundle,
      base_bundle: base_bundle,
      contexts: contexts,
      current_context: initial,
      steps_in_context: 0,
      base_opts: base_opts,
      sectors: sectors,
      subgoals: if(sectors, do: subgoals(base_opts, sectors, Keyword.get(opts, :subgoals, %{}))),
      current_sector: if(sectors, do: Map.fetch!(sectors, Keyword.fetch!(base_opts, :goal_idx)))
    }
  end

  defp sector_meta(base_opts, sectors) do
    AgentPlane.SectorModel.build(
      width: Keyword.fetch!(base_opts, :width),
      height: Keyword.fetch!(base_opts, :height),
      walls: Keyword.get(base_opts, :walls, []),
      sectors: sectors,
      start_idx: Keyword.fetch!(base_opts, :start_idx),
      goal_idx: Keyword.fetch!(base_opts, :goal_idx),
      preference_strength: Keyword.get(base_opts, :preference_strength, 4.0)
    )
  end

  # Default subgoal of a sector: its open tile closest (Manhattan) to the goal tile.
  # The mapping may cover walls (issue #322); neither a default nor an override may.
  defp subgoals(base_opts, sectors, overrides) do
    walls = Keyword.get(base_opts, :walls, [])
    sectors = Map.drop(sectors, walls)

    Enum.each(overrides, fn {s, tile} ->
      unless Map.get(sectors, tile) == s,
        do:
          raise(
            ArgumentError,
            "subgoal #{inspect(tile)} is not an open tile of sector #{inspect(s)}"
          )
    end)

    w = Keyword.fetch!(base_opts, :width)
    goal = Keyword.fetch!(base_opts, :goal_idx)
    {gc, gr} = {rem(goal, w), div(goal, w)}

    sectors
    |> Enum.group_by(fn {_idx, s} -> s end, fn {idx, _s} -> idx end)
    |> Map.new(fn {s, tiles} ->
      best =
        Enum.min_by(Enum.sort(tiles), fn idx ->
          abs(rem(idx, w) - gc) + abs(div(idx, w) - gr)
        end)

      {s, Map.get(overrides, s, best)}
    end)
  end

  @doc """
  Point the base agent at sector `sector`'s subgoal: the base bundle is rebuilt with
  that tile as the goal (so its goal cue, goal bit and preferences change), keeping
  the current context's C override. Only for hierarchies built with `:sectors`.
  """
  @spec select_sector(t(), non_neg_integer()) :: t()
  def select_sector(%__MODULE__{sectors: nil}, _sector),
    do: raise(ArgumentError, "this hierarchy has no sector model (pass :sectors to new/1)")

  def select_sector(%__MODULE__{} = h, sector) do
    tile =
      Map.get(h.subgoals, sector) || raise(ArgumentError, "unknown sector #{inspect(sector)}")

    opts =
      h.base_opts
      |> Keyword.put(:goal_idx, tile)
      |> Keyword.put(:c_preference_override, Map.fetch!(h.contexts, h.current_context))

    %__MODULE__{
      h
      | base_bundle: BundleBuilder.for_maze(opts),
        base_opts: Keyword.put(h.base_opts, :goal_idx, tile),
        current_sector: sector,
        steps_in_context: 0
    }
  end

  @doc """
  Switch context.  Returns a new hierarchy with the base bundle's C
  swapped to the target context's preference vector.  The caller decides
  when to call this: nothing here detects that a switch is due (no
  prediction-mismatch or threshold trigger is implemented; issue #65).
  """
  @spec switch_context(t(), context_id()) :: t()
  def switch_context(%__MODULE__{contexts: ctxs} = h, target) do
    unless Map.has_key?(ctxs, target),
      do: raise(ArgumentError, "unknown context #{inspect(target)}")

    new_c = Map.fetch!(ctxs, target)
    check_context!(target, new_c, length(h.base_bundle.a))
    updated_base = update_bundle_c(h.base_bundle, new_c)

    %__MODULE__{h | base_bundle: updated_base, current_context: target, steps_in_context: 0}
  end

  @doc "Increment the `steps_in_context` counter (called after each base step)."
  @spec tick(t()) :: t()
  def tick(%__MODULE__{steps_in_context: n} = h),
    do: %__MODULE__{h | steps_in_context: n + 1}

  defp check_context!(id, c, n_obs) do
    unless is_list(c) and length(c) == n_obs do
      raise ArgumentError,
            "context #{inspect(id)}: C must have n_obs=#{n_obs} entries, got " <>
              if(is_list(c), do: "#{length(c)}", else: inspect(c))
    end

    unless Enum.all?(c, &(is_number(&1) and abs(&1) < 1.0e300)) do
      raise ArgumentError, "context #{inspect(id)}: C must contain finite numbers"
    end

    :ok
  end

  # Replace the C vector on a bundle in place.  Mirrors BundleBuilder's
  # softmax+log normalization so the downstream actions see C in the same
  # space they expect.
  defp update_bundle_c(bundle, logits) do
    alias ActiveInferenceCore.Math, as: M
    c_vec = M.softmax(logits)
    c_log = Enum.map(c_vec, &:math.log(max(&1, 1.0e-16)))
    %{bundle | c: c_log}
  end
end
