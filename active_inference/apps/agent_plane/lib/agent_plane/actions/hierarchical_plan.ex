defmodule AgentPlane.Actions.HierarchicalPlan do
  @moduledoc """
  JIDO action: the planning step of the two-level example agent (L5). It runs the upper
  level's step when one is due, then runs the stock `AgentPlane.Actions.Plan` with the
  lower level's preferences `C = bundle C + ln m(region)`, `m` being the upper level's
  message. Design, review and gates: `docs/decisions/l5-two-level-model.md`; the model is
  built by `AgentPlane.BundleBuilder.TwoLevel`.

  ## What kind of hierarchy this is

  State is inferred once, at the tile level. The region is a fixed function of the tile,
  so the belief over regions is the tile belief summed by region; the upper level infers
  nothing of its own. What is two-level is the planning: one tile-level generative model,
  plus an assumed region-level transition model over a coarse-graining of the same state.
  This is not the deep temporal model of Friston et al. (2017). There each level infers its
  own states, the higher level sets the lower level's starting state, and the lower level's
  result is evidence for the higher. Here the only link downward is a preference and the
  only link upward is a sum.

  One agent, one action: the upper level receives no observation and sends no action to
  the maze, and no signal passes between the levels. Both levels use the engine's own F, G
  and policy posterior (`ActiveInferenceCore.DiscreteTime.choose_action/5`); no term is
  added.

  ## When the upper level steps

  On the first tick; whenever the most probable region has changed since its last step;
  and at the latest 3 ticks after it. In between `m` is held.

  The upper step runs only while the agent is at least 0.99 sure which region it is in.
  Below that this action fails with a `Jido.Error` validation error, in every run mode:
  averaging over regions is not built.

  ## State

  `m` is never written to the bundle: the bundle is the same before and after this action.
  What changes lives in one agent field, `:upper`, which a new agent
  (`ActiveInferenceAgent.fresh/4`), a reset and a new episode
  (`AgentPlane.Actions.BeginEpisode`) all clear:

      %{
        region: the most probable region at the last upper step,
        updated_t: the tick of that step,
        message: m as the lower level uses it now,
        predicted_message: m as the upper level computed it at that step,
        policy_posterior: the upper level's posterior over its plans at that step,
        f: their free energies, belief: the upper belief after that step,
        q: the region belief of this tick, current_region: its most probable region,
        certainty: that region's probability,
        ran?: whether an upper step ran this tick, ticks_since: ticks since the last one,
        drawn: the neighbour drawn for the random-region control (else nil)
      }

  ## Parameter

  `:message` says where the lower level's `m` comes from, so that the experiment's arms
  run this same action. Whatever it is, the upper level's step runs on its schedule and
  is refused below 0.99; only what the lower level is given differs:

    * `nil` (default) — the upper level's message.
    * `:uniform` — a uniform `m`: the upper level switched off.
    * a list of `R` probabilities — that `m`, at every tick.
    * `%{swap_seed: integer}` — the upper level's message with the entries for its most
      likely next region and for a uniformly drawn neighbour of the current region
      swapped, at each upper step (`AgentPlane.BundleBuilder.TwoLevel.swap_message/5`).
  """

  use Jido.Action,
    name: "hierarchical_plan",
    description:
      "Two-level planning: the region level's prediction of the next region becomes the " <>
        "tile level's preference, then the stock Plan runs (eq. 4.14 / B.9 at both levels).",
    schema:
      Zoi.object(%{
        message:
          Zoi.union([
            Zoi.null(),
            Zoi.literal(:uniform),
            Zoi.list(Zoi.number()),
            Zoi.object(%{swap_seed: Zoi.integer()})
          ])
          |> Zoi.optional()
      })

  alias AgentPlane.Actions.Plan
  alias AgentPlane.BundleBuilder.TwoLevel
  alias AgentPlane.Telemetry.Context

  @max_hold 3

  @doc "Ticks after which an upper step is due whatever the region (3)."
  @spec max_hold() :: pos_integer()
  def max_hold, do: @max_hold

  @impl true
  def run(params, context) do
    state = context.state
    source = Map.get(params, :message)

    with {:ok, two_level} <- two_level(state),
         :ok <- check_message(source, two_level.n_regions),
         {:ok, upper} <- upper(state, two_level, source) do
      c = TwoLevel.compose_c(state.bundle.c, upper.message, two_level.n_regions)
      planning = %{state | bundle: %{state.bundle | c: c}}

      # The stock planner, on a state whose C carries the message. Its result holds no
      # bundle, so the agent's bundle stays as it was.
      with {:ok, result} <- Plan.run(%{}, %{context | state: planning}) do
        {:ok, Map.put(result, :upper, upper)}
      end
    end
  end

  defp two_level(%{bundle: %{two_level: %{n_regions: _, upper: _} = two_level}}),
    do: {:ok, two_level}

  defp two_level(_state) do
    {:error,
     Jido.Error.validation_error(
       "HierarchicalPlan needs a two-level bundle (AgentPlane.BundleBuilder.TwoLevel); " <>
         "this agent's bundle has one level. Use Plan.",
       kind: :config,
       subject: :bundle
     )}
  end

  defp check_message(source, _n) when source in [nil, :uniform], do: :ok
  defp check_message(%{swap_seed: seed}, _n) when is_integer(seed), do: :ok

  defp check_message(m, n) when is_list(m) do
    cond do
      length(m) != n ->
        invalid_message("has #{length(m)} entries for #{n} regions")

      not Enum.all?(m, &(is_number(&1) and &1 >= 0.0)) ->
        invalid_message("must hold non-negative numbers")

      abs(Enum.sum(m) - 1.0) > 1.0e-9 ->
        invalid_message("must sum to 1, got #{Enum.sum(m)}")

      true ->
        :ok
    end
  end

  defp check_message(other, _n), do: invalid_message("is #{inspect(other)}")

  defp invalid_message(why) do
    {:error,
     Jido.Error.validation_error("HierarchicalPlan: the :message parameter #{why}",
       kind: :input,
       subject: :message
     )}
  end

  # The agent's `:upper` field after this tick: a new upper step when one is due, else
  # the held one with this tick's region belief.
  defp upper(state, two_level, source) do
    q = TwoLevel.region_belief(two_level, tile_belief(state))
    {current, certainty} = TwoLevel.most_probable(q)
    held = Map.get(state, :upper)

    now = %{q: q, current_region: current, certainty: certainty}

    if due?(held, current, state.t) do
      if certainty < TwoLevel.certainty() do
        {:error, refusal(current, certainty)}
      else
        {:ok, Map.merge(step(state, two_level, q, current, source), now)}
      end
    else
      {:ok,
       held
       |> Map.merge(now)
       |> Map.merge(%{
         ran?: false,
         ticks_since: state.t - held.updated_t,
         message: held_message(source, held, two_level.n_regions)
       })}
    end
  end

  defp due?(nil, _current, _t), do: true
  defp due?(%{region: region}, current, _t) when region != current, do: true
  defp due?(%{updated_t: updated_t}, _current, t), do: t - updated_t >= @max_hold

  # The posterior over tiles of this tick, as Perceive left it (D before any observation).
  defp tile_belief(state) do
    case Map.get(state, :marginal_state_belief, []) do
      [] -> state.bundle.d
      belief -> belief
    end
  end

  defp step(state, two_level, q, current, source) do
    upper_id = if id = Map.get(state, :bundle_id), do: id <> "/upper"

    provenance =
      %{
        bundle_id: upper_id,
        spec_id: Map.get(state, :spec_id),
        family_id: Map.get(state, :family_id),
        verification_status: Map.get(state, :verification_status)
      }
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    # A telemetry scope of its own, under the upper model's id: its equation events keep
    # the agent's id and are not merged into the lower level's.
    result =
      Context.with_agent_context(Map.put(state, :bundle_id, upper_id), fn ->
        TwoLevel.upper_step(two_level.upper, q, provenance: provenance, t: state.t)
      end)

    {message, drawn} = applied(source, result.message, current, two_level, state.t)

    %{
      region: current,
      updated_t: state.t,
      message: message,
      predicted_message: result.message,
      policy_posterior: result.policy_posterior,
      f: result.f,
      belief: result.belief,
      ran?: true,
      ticks_since: 0,
      drawn: drawn
    }
  end

  defp applied(nil, message, _current, _two_level, _t), do: {message, nil}

  defp applied(:uniform, _message, _current, two_level, _t),
    do: {TwoLevel.uniform_message(two_level.n_regions), nil}

  defp applied(%{swap_seed: seed}, message, current, two_level, t),
    do: TwoLevel.swap_message(message, current, two_level.upper, seed, t)

  defp applied(fixed, _message, _current, _two_level, _t) when is_list(fixed),
    do: {Enum.map(fixed, &(&1 * 1.0)), nil}

  # Between upper steps the message is held; a fixed or uniform message is fixed anyway.
  defp held_message(:uniform, _held, n), do: TwoLevel.uniform_message(n)
  defp held_message(fixed, _held, _n) when is_list(fixed), do: Enum.map(fixed, &(&1 * 1.0))
  defp held_message(_source, held, _n), do: held.message

  defp refusal(region, certainty) do
    Jido.Error.validation_error(
      "The agent is only #{Float.round(certainty, 4)} sure which region it is in " <>
        "(most probable: region #{region}). The two-level example is defined only while it " <>
        "is at least #{TwoLevel.certainty()} sure; below that the upper step is refused, " <>
        "and averaging over regions is not built.",
      kind: :input,
      subject: :region_belief,
      details: %{certainty: certainty, required: TwoLevel.certainty(), region: region}
    )
  end
end
