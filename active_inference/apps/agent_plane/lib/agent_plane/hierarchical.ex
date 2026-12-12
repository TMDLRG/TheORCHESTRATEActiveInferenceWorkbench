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

  The meta-agent selects a *context* (one of K contexts).  Each context
  maps to a C-preference vector for the base agent.  When the meta
  changes context, the base's C is swapped on the next step.  This is
  the minimal pattern that satisfies Ch 10's "context gates goals"
  interpretation without requiring a full Jido.Pod deployment.

  ## What the "meta" level is (and is not)

  The only coupling between levels is **context -> base C** (`switch_context/2`).
  The `:meta_bundle` is NOT a sector/abstraction-level generative model: unless
  `:meta_opts` says otherwise it is the same tile-level maze model as the base
  (same A and B) at a shorter horizon, and `WorldPlane.Worlds.sectors_for/1` is
  not used. There is no inference over sectors yet (issue #65). Recipes that use
  this module teach *context-gated preferences*, not abstraction hierarchies.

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
    steps_in_context: 0
  ]

  @type context_id :: atom()
  @type t :: %__MODULE__{
          meta_bundle: map(),
          base_bundle: map(),
          # Context -> per-observation C-preference logits (length n_obs).
          contexts: %{context_id() => [float()]},
          current_context: context_id(),
          steps_in_context: non_neg_integer()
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

    meta_bundle = BundleBuilder.for_maze(meta_opts)

    %__MODULE__{
      meta_bundle: meta_bundle,
      base_bundle: base_bundle,
      contexts: contexts,
      current_context: initial,
      steps_in_context: 0
    }
  end

  @doc """
  Switch context.  Returns a new hierarchy with the base bundle's C
  swapped to the target context's preference vector.  The meta-agent
  (caller) decides when to call this; the canonical trigger is a
  detected mismatch between meta-level prediction and base-level
  observation sequence.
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
