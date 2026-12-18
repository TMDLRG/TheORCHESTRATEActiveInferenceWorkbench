defmodule AgentPlane.BundleBuilder do
  @moduledoc """
  Construct the POMDP generative-model bundle consumed by
  `ActiveInferenceCore.DiscreteTime`.

  The bundle is built **in the agent plane**, from information the user
  configures in the UI. The world plane is never asked for its grid layout;
  the bundle represents the agent's *belief* about the environment, not the
  ground truth.

  In a fully Bayesian workflow, the agent's A and B would be *learned*. Here,
  for the MVP, we build a reasonable starting model using the maze's width
  and height as the cardinality of the hidden-state space (one state per tile).
  This is still a legitimate Active Inference agent: the key constraint is
  that the bundle it uses is *its own* — the world plane keeps its own
  independent truth.
  """

  alias ActiveInferenceCore.Math, as: M
  alias ActiveInferenceCore.Models
  alias AgentPlane.ObsAdapter

  # Plan §7.1 — POMDP is the MVP-primary family (see models.ex). The maze
  # bundle is a POMDP, so every bundle it builds is grounded in the family's
  # source_basis.
  @pomdp_family_name "Partially Observable Markov Decision Process (POMDP)"

  # Channels assumed when a caller passes a blanket-like map without them.
  @default_maze_channels [
    :wall_north,
    :wall_south,
    :wall_east,
    :wall_west,
    :goal_cue,
    :tile,
    :wall_hit
  ]

  @doc """
  Build a bundle for a maze-style task.

  Required options:

    * `:width` — integer width of the grid the agent models (tiles).
    * `:height` — integer height.
    * `:start_idx` — 0-based flat index of the believed start tile.
    * `:goal_idx` — 0-based flat index of the believed goal tile.
    * `:walls` — list of 0-based flat indices the agent believes to be walls.
    * `:blanket` — `SharedContracts.Blanket` describing the channels.
    * `:horizon` — planning horizon T (integer, default 6).
    * `:policy_depth` — how many action steps per policy (default horizon).
    * `:preference_strength` — scalar for the log-preference on the goal tile (default 4.0).
    * `:habit_prior` — optional vector `E` over policies; nil ⇒ uniform.
    * `:precision_vector` — optional list of per-observation precision
      multipliers (length `n_obs`). It weights each observation's accuracy
      (likelihood) message in the state sweep and the VFE: `π_o · ln A[o, :]` for
      the observed `o` (issue #28 §6). Not read by the EFE. The separate
      `:gamma_a` / `:gamma_b` knobs sharpen A and B themselves (see
      `ActiveInferenceCore.DiscreteTime.apply_precision/1`).
    * `:c_preference_override` — optional list of per-observation log-preferences
      (length `n_obs`).  If given, replaces the default goal/hit C entirely.
      Cookbook preference/pragmatic recipes (G6) use this to reshape C.
    * `:cue_reliability` — probability the goal-cue channel shows the true bearing
      (default 0.9; the rest is spread over the other directions). Lower it for a noisy
      cue (e.g. `frog_pond`, `cue_noise` 0.25 -> reliability 0.75) so the agent weighs
      the cue against the exact channels (issue #66).
    * `:d_prior` — `:start_tile` (default: D is a point mass on `start_idx`, so no
      observation can move the first belief) or `:uniform` (D is uniform over all
      tiles, so the first observation reweights them; issue #155).
    * `:action_selection` — `:sample` (default) or `:argmax`. Forwarded onto the
      bundle (issue #148); `:argmax` makes the agent deterministic.
    * `:lookahead` — how many steps beyond the plan (0..200, default 0) the planner values
      by the best expected free energy still to come
      (`ActiveInferenceCore.DiscreteTime.cost_to_go/5`, which also says when it can hold an agent back). With 0, plans that cannot reach the
      goal are told apart only by what they meet on the way. Needed when the goal may be
      further off than `:horizon`.
    * `:rng_seed` — integer seed for `:sample` mode; the draw is a pure function of this
      seed and the call inputs (issue #6). Every builder carries it (issue #224).
      Default 0 (deterministic); pass distinct seeds for independent runs.
    * `:learning_enabled` — boolean.  When true, the Dirichlet-update actions
      (`AgentPlane.Actions.DirichletUpdateA` / `DirichletUpdateB`) are allowed
      to mutate the A / B posteriors.  Default false.

  Options not relevant to all mazes (like `:start_idx`) may be inferred by
  the caller.
  """
  @spec for_maze(keyword()) :: map()
  def for_maze(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    start_idx = Keyword.fetch!(opts, :start_idx)
    goal_idx = Keyword.fetch!(opts, :goal_idx)
    walls = Keyword.get(opts, :walls, [])
    blanket = Keyword.fetch!(opts, :blanket)
    horizon = Keyword.get(opts, :horizon, 6)
    pref_strength = Keyword.get(opts, :preference_strength, 4.0)
    # A hit channel the blanket does not expose cannot be penalised (#52).
    wall_hit_penalty =
      if :wall_hit in Map.get(blanket, :observation_channels, @default_maze_channels),
        do:
          Keyword.get(opts, :wall_hit_penalty, if(opts[:cue_task], do: 0.0, else: pref_strength)),
        else: 0.0

    action_selection = Keyword.get(opts, :action_selection, :sample)

    unless action_selection in [:sample, :argmax] do
      raise ArgumentError,
            "action_selection must be :sample or :argmax, got #{inspect(action_selection)}"
    end

    n_states = width * height
    cue_task = cue_task_opt(Keyword.get(opts, :cue_task), n_states)

    # Issues #90/#91: bound the whole model BEFORE any A/B allocation (B alone is
    # n_states^2 per action, and a vocabulary that grows with UI toggles used to
    # reach the guard only after hundreds of MB were built).
    model_states = n_states * if(cue_task, do: 2, else: 1)
    policy_depth = Keyword.get(opts, :policy_depth, horizon)
    :ok = check_model_budget!(blanket.action_vocabulary, policy_depth, horizon, model_states)

    # Issue #91, second part: the caps above bound memory, not time. A maze's depth and
    # horizon come from a visitor (/world, Labs, Studio, the Builder), so one decision is
    # bounded too. Checked after the memory caps, whose errors stay as they were.
    :ok = check_step_work!(blanket.action_vocabulary, policy_depth, horizon, model_states)

    # Issue #28 §6: reject inputs that used to produce a silently wrong model
    # (a uniform D for start_idx 99, P(goal)=9e-4 with a +4 logit C for
    # goal_idx 999) or crash later in choose_action.
    for {name, idx} <- [start_idx: start_idx, goal_idx: goal_idx] do
      unless is_integer(idx) and idx >= 0 and idx < n_states do
        raise ArgumentError, "#{name} must be in 0..#{n_states - 1}, got #{inspect(idx)}"
      end
    end

    if blanket.action_vocabulary == [] do
      raise ArgumentError,
            "blanket.action_vocabulary must not be empty (no policies can be formed)"
    end

    # The agent observes a 640-way combined modality (see `AgentPlane.ObsAdapter`):
    #
    #   obs_idx = (wall_sig * 4 + goal * 2 + hit) * 10 + goal_cue * 2 + start
    #
    # where `wall_sig` is a 4-bit code of which sides of the current
    # tile are walls (N=bit0, E=bit1, S=bit2, W=bit3), `goal` is 1 when
    # the agent is on the goal tile, and `hit` is 1 when the last
    # action was blocked. The wall-signature component is the key to
    # localization, but it is NOT unique per tile: tiles with the same wall
    # layout share an A column (e.g. two corridor tiles of `corridor_turns`), so
    # observations alone cannot always separate them and the belief stays split
    # among look-alike tiles until movement evidence breaks the tie (issue #28 §2).
    n_obs = ObsAdapter.n_obs()
    hit_rate_fn = build_hit_rate_fn(width, height, walls)
    wall_sig_fn = build_wall_sig_fn(width, height, walls)

    # Sharpness of the wall-signature leak. Chosen so the agent's
    # posterior concentrates on a handful of candidate tiles (not a
    # single tile) — perfect localization collapses the heatmap to a
    # single dot and hides the variational richness we want the user
    # to see. 0.55 on the true signature + 0.45 distributed across
    # the other 15 gives ~10× evidence for the matching tile, enough
    # to drive the agent to a meaningful posterior while still showing
    # a small probability cloud.
    p_match = 0.55
    p_miss_each = (1.0 - p_match) / 15.0

    # Issue #52: build A from the blanket's ACTUAL channels. An omitted wall
    # direction / hit / goal channel is not observed: the adapter reports its
    # canonical value (0), and A gives that observation the probability of the
    # whole equivalence class (marginalising the unobserved bits) instead of
    # treating "omitted" as a confident "open"/"clear". Non-canonical
    # observations of an unobserved factor are impossible.
    chans = Map.get(blanket, :observation_channels, @default_maze_channels)

    wall_mask =
      [{:wall_north, 0}, {:wall_east, 1}, {:wall_south, 2}, {:wall_west, 3}]
      |> Enum.reduce(0, fn {ch, bit}, acc ->
        if ch in chans, do: Bitwise.bor(acc, Bitwise.bsl(1, bit)), else: acc
      end)

    n_omitted_sigs = Bitwise.bsl(1, 4 - popcount(wall_mask))
    hit_observed? = :wall_hit in chans
    goal_observed? = :goal_cue in chans or :tile in chans
    cue_observed? = :goal_cue in chans
    start_observed? = :tile in chans
    cue_fn = build_cue_fn(width, height, walls, goal_idx)
    cue_slots = ObsAdapter.cue_slots()
    cue_reliability = Keyword.get(opts, :cue_reliability, 0.9)

    unless is_number(cue_reliability) and cue_reliability > 0.2 and cue_reliability < 1.0 do
      raise ArgumentError,
            "cue_reliability must be in (0.2, 1.0), got #{inspect(cue_reliability)}"
    end

    build_a = fn goal_idx, cue_fn, cue_rel_fn ->
      for o <- 0..(n_obs - 1) do
        base_o = div(o, 10)
        cue_o = Enum.at(cue_slots, div(rem(o, 10), 2))
        start_o? = rem(o, 2) == 1
        {wall_sig_o, rem_after_wall} = {div(base_o, 4), rem(base_o, 4)}
        goal_o? = Bitwise.band(rem_after_wall, 2) == 2
        hit_o? = Bitwise.band(rem_after_wall, 1) == 1

        for s <- 0..(n_states - 1) do
          is_goal_s = s == goal_idx
          wall_sig_s = wall_sig_fn.(s)
          hit_rate = hit_rate_fn.(s)

          # P(wall_sig_o | s): sharply peaked at the state's true
          # signature. The other 15 entries share 0.10 equally, so
          # a wrong signature is 15× less likely than the right one.
          p_wall =
            cond do
              Bitwise.band(wall_sig_o, Bitwise.bnot(wall_mask)) != 0 ->
                0.0

              Bitwise.band(wall_sig_o, wall_mask) == Bitwise.band(wall_sig_s, wall_mask) ->
                p_match + (n_omitted_sigs - 1) * p_miss_each

              true ->
                n_omitted_sigs * p_miss_each
            end

          # P(goal_o | s) and P(hit_o | s) are state-dependent; the
          # joint P(obs | s) is their product (factorised).
          p_goal_given_s = if is_goal_s, do: 0.95, else: 0.05
          p_hit_given_s = hit_rate

          p_goal_factor =
            cond do
              not goal_observed? -> if goal_o?, do: 0.0, else: 1.0
              goal_o? -> p_goal_given_s
              true -> 1.0 - p_goal_given_s
            end

          p_hit_factor =
            cond do
              not hit_observed? -> if hit_o?, do: 0.0, else: 1.0
              hit_o? -> p_hit_given_s
              true -> 1.0 - p_hit_given_s
            end

          # Issue #52: the goal-cue direction and the start tile are observed
          # (they used to be discarded), so look-alike tiles separate.
          p_cue_factor =
            cond do
              not cue_observed? -> if cue_o == :unknown, do: 1.0, else: 0.0
              cue_o == cue_fn.(s) -> cue_rel_fn.(s)
              true -> (1.0 - cue_rel_fn.(s)) / (length(cue_slots) - 1)
            end

          p_start_factor =
            cond do
              not start_observed? -> if start_o?, do: 0.0, else: 1.0
              start_o? == (s == start_idx) -> 0.95
              true -> 0.05
            end

          p_wall * p_goal_factor * p_hit_factor * p_cue_factor * p_start_factor
        end
      end
      |> renormalise_columns()
    end

    a =
      case cue_task do
        nil ->
          build_a.(goal_idx, cue_fn, fn _ -> cue_reliability end)

        %{cue_idx: cue_idx, arms: [left, right]} ->
          # One copy of the tiles per context; the cue tile is the only tile whose
          # observation depends on the context. Elsewhere the cue says "unknown".
          rel_fn = fn s -> if s == cue_idx, do: cue_reliability, else: 0.95 end
          fn_for = fn side -> fn s -> if s == cue_idx, do: side, else: :unknown end end

          Enum.zip_with(
            build_a.(left, fn_for.(:west), rel_fn),
            build_a.(right, fn_for.(:east), rel_fn),
            &(&1 ++ &2)
          )
      end

    actions = blanket.action_vocabulary

    b =
      Enum.into(actions, %{}, fn action ->
        base = transition_matrix(n_states, width, height, walls, action)
        {action, if(cue_task, do: lift_to_contexts(base, cue_task.arms), else: base)}
      end)

    d =
      case normalise_d_prior(
             if(cue_task, do: :start_tile, else: Keyword.get(opts, :d_prior, :start_tile))
           ) do
        :start_tile ->
          0..(n_states - 1)
          |> Enum.map(fn s -> if s == start_idx, do: 1.0, else: 0.0 end)
          |> M.normalise()

        :uniform ->
          M.uniform(n_states)

        bad ->
          raise ArgumentError, "d_prior must be :start_tile or :uniform, got #{inspect(bad)}"
      end

    # C on the combined modality — per-obs preferences factorise
    # over (wall_sig, goal, hit). The wall signature is uninformative
    # of preference (all 16 signatures are equally "fine"), so the
    # logits depend only on the goal / hit bits:
    #
    #   not_goal_clear →  0                 (neutral baseline)
    #   not_goal_hit   → −wall_hit_penalty  (wall-hit penalty)
    #   goal_clear     → +pref_strength     (goal reward)
    #   goal_hit       → +pref_strength − wall_hit_penalty / 2
    # A cue maze also dislikes the wrong arm: an arm's walls with no goal there.
    {arm_walls, decoy_penalty} =
      case cue_task do
        nil -> {[], 0.0}
        %{arms: arms} -> {Enum.map(arms, wall_sig_fn), Keyword.get(opts, :decoy_penalty, 8.0)}
      end

    base_logit = fn o ->
      wall_sig = div(o, 40)
      rem_ = rem(div(o, 10), 4)
      goal? = Bitwise.band(rem_, 2) == 2
      hit? = Bitwise.band(rem_, 1) == 1

      cond do
        goal? and hit? -> pref_strength - wall_hit_penalty / 2.0
        goal? -> pref_strength
        wall_sig in arm_walls -> -decoy_penalty - if(hit?, do: wall_hit_penalty, else: 0.0)
        hit? -> -wall_hit_penalty
        true -> 0.0
      end
    end

    # G6 cookbook option: `:c_preference_override` replaces the default
    # goal/hit logits with caller-supplied per-observation preferences.
    c_logits =
      case Keyword.get(opts, :c_preference_override) do
        nil ->
          Enum.map(0..(n_obs - 1), base_logit)

        override when is_list(override) and length(override) == n_obs ->
          override

        bad ->
          raise ArgumentError,
                "c_preference_override must be a list of length #{n_obs}, got #{inspect(bad)}"
      end

    # Which arm pays is not known at the start: each context is equally likely.
    d = if cue_task, do: Enum.map(d, &(&1 / 2)) ++ Enum.map(d, &(&1 / 2)), else: d

    c_vec = M.softmax(c_logits)
    c_log = Enum.map(c_vec, &:math.log(max(&1, 1.0e-16)))

    policies = enumerate_policies(actions, Keyword.get(opts, :policy_depth, horizon))

    habit_prior = Keyword.get(opts, :habit_prior, nil)

    if is_list(habit_prior) and length(habit_prior) != length(policies) do
      raise ArgumentError,
            "habit_prior must have one entry per policy (#{length(policies)}), " <>
              "got #{length(habit_prior)}"
    end

    pomdp = Models.fetch(@pomdp_family_name)

    # G6 cookbook option: optional per-observation precision vector.
    precision_vector =
      case Keyword.get(opts, :precision_vector) do
        nil ->
          nil

        list when is_list(list) and length(list) == n_obs ->
          list

        bad ->
          raise ArgumentError,
                "precision_vector must be a list of length #{n_obs}, got #{inspect(bad)}"
      end

    %{
      a: a,
      b: b,
      c: c_log,
      d: d,
      e: habit_prior,
      actions: actions,
      policies: policies,
      horizon: horizon,
      dims: %{
        n_states: n_states * if(cue_task, do: 2, else: 1),
        n_obs: n_obs,
        width: width,
        height: height
      },

      # G6 cookbook options -- read by the skills and the Dirichlet actions.
      precision_vector: precision_vector,
      learning_enabled: Keyword.get(opts, :learning_enabled, false),
      # Issue #148 / #6: forwarded (was silently dropped, so :argmax never applied).
      action_selection: action_selection,
      rng_seed: rng_seed(opts),
      lookahead: lookahead(opts),
      inference_path: inference_path(opts),

      # Plan §7.1 provenance tuple — foreign keys into the taxonomy + registry.
      # Filled in at build time so the agent, the signal, and the Glass Engine
      # can all trace back to the same source equations.
      bundle_id: generate_bundle_id(),
      spec_id: Keyword.get(opts, :spec_id, nil),
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source
    }
  end

  # A cue maze (`cue_task: %{cue_idx: i, arms: [a, b]}`, arms ordered left to right) adds a
  # hidden context, which arm pays: the states are the tiles once per context, state
  # `context * n_tiles + tile`.
  defp cue_task_opt(nil, _n), do: nil

  defp cue_task_opt(%{cue_idx: cue, arms: [left, right]} = task, n)
       when left != right do
    for {name, idx} <- [cue_idx: cue, left_arm: left, right_arm: right] do
      unless is_integer(idx) and idx in 0..(n - 1) do
        raise ArgumentError, "cue_task #{name} must be in 0..#{n - 1}, got #{inspect(idx)}"
      end
    end

    task
  end

  defp cue_task_opt(bad, _n) do
    raise ArgumentError,
          "cue_task must be %{cue_idx: tile, arms: [left_tile, right_tile]}, got #{inspect(bad)}"
  end

  # B of the tiles, once per context and never across; the arms end the episode, so the
  # agent believes it stays on one.
  defp lift_to_contexts(base, arms) do
    n = length(base)

    rows =
      for {row, i} <- Enum.with_index(base) do
        for {p, j} <- Enum.with_index(row) do
          if j in arms, do: if(i == j, do: 1.0, else: 0.0), else: p
        end
      end

    zero = List.duplicate(0.0, n)
    Enum.map(rows, &(&1 ++ zero)) ++ Enum.map(rows, &(zero ++ &1))
  end

  defp generate_bundle_id do
    "bundle-" <> (:crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false))
  end

  @doc """
  The `:rng_seed` for a bundle: `opts[:rng_seed]` when an integer, else 0 (deterministic;
  callers that want independent runs pass distinct seeds — see issue #224).
  """
  @spec rng_seed(keyword()) :: non_neg_integer()
  def rng_seed(opts) do
    case Keyword.get(opts, :rng_seed, 0) do
      seed when is_integer(seed) -> seed
      other -> raise ArgumentError, "rng_seed must be an integer, got #{inspect(other)}"
    end
  end

  @max_lookahead 200

  defp lookahead(opts) do
    case Keyword.get(opts, :lookahead, 0) do
      n when is_integer(n) and n in 0..@max_lookahead ->
        n

      other ->
        raise ArgumentError, "lookahead must be in 0..#{@max_lookahead}, got #{inspect(other)}"
    end
  end

  @doc """
  The `:inference_path` for a bundle: `opts[:inference_path]` (`:mean_field_vmp` or
  `:marginal_message_passing`, validated) else the core's declared default
  (`ActiveInferenceCore.DiscreteTime.inference_path/0`). See that function for what each path does.
  """
  @spec inference_path(keyword()) :: :mean_field_vmp | :marginal_message_passing
  def inference_path(opts) do
    case Keyword.get(opts, :inference_path, ActiveInferenceCore.DiscreteTime.inference_path()) do
      p when p in [:mean_field_vmp, :marginal_message_passing] ->
        p

      other ->
        raise ArgumentError,
              "inference_path must be :mean_field_vmp or :marginal_message_passing, got #{inspect(other)}"
    end
  end

  @max_policy_depth 10
  @max_policies 50_000
  @max_belief_entries 2_000_000

  @doc """
  Guard the exponential policy space `|actions|^depth` (issue #42).

  Raises `ArgumentError` when `depth` exceeds #{@max_policy_depth} or the policy
  count would exceed #{@max_policies}. All policy enumerators call this first so
  an out-of-range value (e.g. from a LiveView event) cannot exhaust memory.
  """
  @spec check_policy_space!([atom], integer()) :: :ok
  def check_policy_space!(actions, d) when is_list(actions) and is_integer(d) do
    n = length(actions)

    cond do
      d < 1 ->
        raise ArgumentError, "policy_depth must be >= 1, got #{d}"

      d > @max_policy_depth ->
        raise ArgumentError,
              "policy_depth #{d} exceeds the maximum of #{@max_policy_depth}"

      n > 1 and Integer.pow(n, d) > @max_policies ->
        raise ArgumentError,
              "policy space #{n}^#{d} = #{Integer.pow(n, d)} exceeds the maximum of #{@max_policies}"

      true ->
        :ok
    end
  end

  @doc """
  Bound the whole planning workload, not just `|actions|^depth` (issue #91).

  Runs `check_policy_space!/2`, then rejects any configuration whose belief
  tables `policies * (horizon + 1) * n_states` would exceed #{@max_belief_entries}
  entries (about 100 MB of floats) — the number `fresh_beliefs/1` and each sweep
  allocate and traverse. Raises `ArgumentError`; returns `:ok` otherwise.
  """
  @spec check_model_budget!([atom], integer(), integer(), integer()) :: :ok
  def check_model_budget!(actions, depth, horizon, n_states)
      when is_list(actions) and is_integer(depth) and is_integer(horizon) and
             is_integer(n_states) do
    :ok = check_policy_space!(actions, depth)

    if horizon < 1 do
      raise ArgumentError, "horizon must be >= 1, got #{horizon}"
    end

    n_policies = Integer.pow(max(length(actions), 1), depth)
    entries = n_policies * (horizon + 1) * n_states

    if entries > @max_belief_entries do
      raise ArgumentError,
            "planning workload #{n_policies} policies x (horizon #{horizon} + 1) x " <>
              "#{n_states} states = #{entries} belief entries exceeds the maximum of " <>
              "#{@max_belief_entries}"
    end

    :ok
  end

  # -- Time: the step-work budget (issue #91, second part) ----------------------
  #
  # Weights of `step_work/4`, in units that were about one microsecond when measured
  # (18 December 2026; docs/decisions/audit-91-step-work-budget.md has the table). They
  # were fitted so that the estimate was never below a measured step and never more than
  # twice one. The budget is "about ten seconds" in those units, and sits just above the
  # heaviest model that ships: the L2 example (4 actions, depth 5, horizon 5) on the
  # 11x11 maze, 9,771,397 units.
  @work_per_policy 6
  @work_policy_square_divisor 45
  @work_per_belief_entry 6
  @work_per_distinct_entry 32
  # A beam's extension of one prefix by one action (`beam_work/4`), per state. Timed on
  # 18 December 2026 against the L2 example on the 11x11 maze (section 8 of the decision
  # note): 12 beam decisions needed 46 to 79 units per state for the estimate to stay at
  # or above the measurement, not the 32 of a distinct predicted belief. An extension
  # rolls the belief through B, scores its EFE and its cost-to-go, and each call is an
  # instrumented span.
  @work_per_beam_extension 80
  @max_step_work 10_000_000

  @doc """
  The most `step_work/4` a maze model may cost: #{@max_step_work} units, about ten
  seconds per decision on the machine and load it was measured on.
  """
  @spec max_step_work() :: pos_integer()
  def max_step_work, do: @max_step_work

  @doc """
  Estimated work of one decision (the Perceive, Plan and Act of one step) of a maze
  model with `n_actions` actions, in units of about one microsecond on the measuring
  machine (issue #91). With `policies = n_actions^depth`:

      #{@work_per_policy} * policies + policies^2 / #{@work_policy_square_divisor}
      + #{@work_per_belief_entry} * policies * (horizon + 1) * n_states
      + #{@work_per_distinct_entry} * distinct * n_states

  The third term is the belief tables that every sweep and free-energy pass walks (the
  number `check_model_budget!/4` caps). `distinct` counts the predicted beliefs that can
  differ: policies that share their first `tau` actions share the belief at step `tau`,
  so there are `n_actions^min(tau, depth)` of them at step `tau`. Each costs one product
  with the likelihood A. The squared term was measured, not derived: 16,384 policies
  cost about six times what 4,096 did.

  An estimate, not a timing: it knows nothing of the machine or its load, and assumes
  the maze's own sparse transitions (a custom dense B costs more per step).
  """
  @spec step_work(non_neg_integer(), pos_integer(), pos_integer(), pos_integer()) ::
          non_neg_integer()
  def step_work(n_actions, depth, horizon, n_states)
      when is_integer(n_actions) and n_actions >= 0 and is_integer(depth) and depth >= 1 and
             is_integer(horizon) and horizon >= 1 and is_integer(n_states) and n_states >= 1 do
    k = max(n_actions, 1)
    policies = Integer.pow(k, depth)
    shared = min(depth, horizon)

    distinct =
      Enum.reduce(1..shared, 0, &(Integer.pow(k, &1) + &2)) + (horizon - shared) * policies

    planning_work(policies, horizon, n_states, distinct)
  end

  # The terms of `step_work/4` for `policies` policies at `horizon` whose predicted
  # beliefs number `distinct`.
  defp planning_work(policies, horizon, n_states, distinct) do
    @work_per_policy * policies + div(policies * policies, @work_policy_square_divisor) +
      @work_per_belief_entry * policies * (horizon + 1) * n_states +
      @work_per_distinct_entry * distinct * n_states
  end

  @doc """
  Estimated work of one decision of a beam search (`AgentPlane.Actions.SophisticatedPlan`
  with `tree_policy: "beam"`), in the units of `step_work/4` (issue #91).

  The beam extends at most `beam_width` prefixes by every action at each of the
  `horizon` steps: `extended = sum over tau = 1..horizon of min(n_actions^(tau - 1),
  beam_width) * n_actions` extensions, each a one-step rollout, an expected free energy
  and a cost-to-go lookup. It then plans over the policies it kept,
  `kept = min(beam_width, n_actions^horizon)`, as `step_work/4` prices a planning call,
  with `distinct = sum over tau of min(n_actions^tau, kept)` predicted beliefs:

      #{@work_per_policy} * kept + kept^2 / #{@work_policy_square_divisor}
      + #{@work_per_belief_entry} * kept * (horizon + 1) * n_states
      + #{@work_per_distinct_entry} * distinct * n_states
      + #{@work_per_beam_extension} * extended * n_states

  The extension weight was measured, not derived (see the decision note
  `docs/decisions/audit-91-step-work-budget.md`, section 8).
  It grows with `beam_width * horizon`, not with all `n_actions^horizon` policies. The
  Perceive over the bundle's own policies that runs before it is not included: see
  `check_beam_work!/5`.
  """
  @spec beam_work(non_neg_integer(), pos_integer(), pos_integer(), pos_integer()) ::
          non_neg_integer()
  def beam_work(n_actions, beam_width, horizon, n_states)
      when is_integer(n_actions) and n_actions >= 0 and is_integer(beam_width) and
             beam_width >= 1 and is_integer(horizon) and horizon >= 1 and is_integer(n_states) and
             n_states >= 1 do
    k = max(n_actions, 1)

    extended =
      Enum.reduce(1..horizon, 0, fn tau, acc ->
        acc + min(Integer.pow(k, tau - 1), beam_width) * k
      end)

    kept = min(beam_width, Integer.pow(k, horizon))
    distinct = Enum.reduce(1..horizon, 0, &(min(Integer.pow(k, &1), kept) + &2))

    planning_work(kept, horizon, n_states, distinct) +
      @work_per_beam_extension * extended * n_states
  end

  @doc """
  Bound the time of one beam-search decision (issue #91): `beam_work/4` plus
  `perceive_work`, the work of the step's Perceive over the bundle's own policies
  (`SophisticatedPlan` passes the bundle's `step_work/4`, an upper bound), may not
  exceed `max_step_work/0`, the bound of a maze model. So no beam setting makes one
  decision heavier than the heaviest model that ships.

  Raises `ArgumentError` naming the largest beam width that fits at this horizon and
  the largest horizon that fits at this width; returns `:ok` otherwise.
  """
  @spec check_beam_work!([atom], integer(), integer(), integer(), non_neg_integer()) :: :ok
  def check_beam_work!(actions, beam_width, horizon, n_states, perceive_work \\ 0)
      when is_list(actions) and is_integer(beam_width) and is_integer(horizon) and
             is_integer(n_states) and is_integer(perceive_work) do
    if beam_width < 1, do: raise(ArgumentError, "beam_width must be >= 1, got #{beam_width}")
    if horizon < 1, do: raise(ArgumentError, "horizon must be >= 1, got #{horizon}")

    k = length(actions)
    n = max(n_states, 1)
    fits? = fn w, h -> perceive_work + beam_work(k, w, h, n) <= @max_step_work end

    if fits?.(beam_width, horizon) do
      :ok
    else
      work = perceive_work + beam_work(k, beam_width, horizon, n)

      raise ArgumentError,
            "planning work for a beam of width #{beam_width} over horizon #{horizon} on " <>
              "#{n_states} states#{perceive_note(perceive_work)} is about " <>
              "#{Float.round(work / @max_step_work, 1)} times what one decision may cost " <>
              "(a budget of about 10 s per decision on the machine it was measured on). " <>
              beam_advice(beam_width, horizon, fits?)
    end
  end

  defp perceive_note(0), do: ""
  defp perceive_note(_), do: " plus the Perceive of the model's own policies"

  defp beam_advice(beam_width, horizon, fits?) do
    width_fit = if fits?.(1, horizon), do: largest_fit(1, beam_width - 1, &fits?.(&1, horizon))

    horizon_fit =
      if fits?.(beam_width, 1), do: largest_fit(1, horizon - 1, &fits?.(beam_width, &1))

    options =
      for {name, value} <- [beam_width: width_fit, horizon: horizon_fit],
          value != nil,
          do: "#{name} to #{value} or less"

    case options do
      [] ->
        "Use a smaller model: a lower policy_depth or horizon in the model block, a smaller " <>
          "maze or fewer actions."

      _ ->
        "Lower " <>
          Enum.join(options, ", or ") <>
          ". A smaller model, a smaller maze or fewer actions also lowers it."
    end
  end

  @doc """
  Bound the time of one decision, not only its memory (issue #91).

  Runs `check_policy_space!/2`, then raises `ArgumentError` when `step_work/4` exceeds
  `max_step_work/0`. The message names a policy depth and a horizon that fit. Returns
  `:ok` otherwise.

  Called by `for_maze/1` (and so by the two-level builder, which builds its lower level
  with it) and by `AgentPlane.Actions.SophisticatedPlan` for an exhaustive search: the
  places a visitor's depth and horizon reach. The Bird Meadow, birdsong and cue-task
  builders do not call it; their sizes are fixed by their pages and they keep
  `check_model_budget!/4` alone.

  `perceive_work` (default 0) is work that runs in the same decision before the planning
  call: `SophisticatedPlan`'s exhaustive search passes the step-work of the bundle's own
  model, whose policies the step's Perceive sweeps first, as its beam search does.
  """
  @spec check_step_work!([atom], integer(), integer(), integer(), non_neg_integer()) :: :ok
  def check_step_work!(actions, depth, horizon, n_states, perceive_work \\ 0)
      when is_list(actions) and is_integer(depth) and is_integer(horizon) and
             is_integer(n_states) and is_integer(perceive_work) and perceive_work >= 0 do
    :ok = check_policy_space!(actions, depth)

    if horizon < 1 do
      raise ArgumentError, "horizon must be >= 1, got #{horizon}"
    end

    k = length(actions)
    work = perceive_work + step_work(k, depth, horizon, max(n_states, 1))

    if work > @max_step_work do
      raise ArgumentError,
            "planning work for #{Integer.pow(max(k, 1), depth)} policies x horizon #{horizon} " <>
              "on #{n_states} states#{perceive_note(perceive_work)} is about " <>
              "#{Float.round(work / @max_step_work, 1)} times " <>
              "what one decision may cost (a budget of about 10 s per decision on the " <>
              "machine it was measured on). " <>
              lower_advice(k, depth, horizon, max(n_states, 1), perceive_work)
    end

    :ok
  end

  # What to lower: the largest smaller depth that fits at this horizon, and the largest
  # smaller horizon that fits at this depth.
  defp lower_advice(k, depth, horizon, n_states, perceive_work) do
    fits? = fn d, h -> perceive_work + step_work(k, d, h, n_states) <= @max_step_work end
    depth_fit = Enum.find((depth - 1)..1//-1, &fits?.(&1, horizon))
    horizon_fit = if fits?.(depth, 1), do: largest_fit(1, horizon - 1, &fits?.(depth, &1))

    options =
      for {name, value} <- [policy_depth: depth_fit, horizon: horizon_fit],
          value != nil,
          do: "#{name} to #{value} or less"

    case options do
      [] ->
        "Use a smaller maze or fewer actions."

      _ ->
        "Lower " <>
          Enum.join(options, ", or ") <> ". A smaller maze or fewer actions also lowers it."
    end
  end

  # Largest value in lo..hi that fits; `lo` fits and work grows with the value.
  defp largest_fit(lo, hi, _fits?) when lo >= hi, do: lo

  defp largest_fit(lo, hi, fits?) do
    mid = div(lo + hi + 1, 2)
    if fits?.(mid), do: largest_fit(mid, hi, fits?), else: largest_fit(lo, mid - 1, fits?)
  end

  @doc """
  Enumerate policies as all depth-`d` action sequences.

  ## Complexity warning (audit anchor A2, v1.2-hardening)

  This is `|A|^d` — exponential in policy depth. Practical ceilings:

  | Action vocab | Depth 2 | Depth 3 | Depth 4 | Depth 5 |
  |---|---|---|---|---|
  | 4 (maze) | 16 | 64 | 256 | 1,024 |
  | 9 (meadow simple/complex) | 81 | 729 | 6,561 | 59,049 |
  | 13 (meadow with 8 song tokens) | 169 | 2,197 | 28,561 | 371,293 |

  Each policy in the returned list drives a per-policy belief sweep
  in `ActiveInferenceCore.DiscreteTime.sweep_state_beliefs/7` AND a
  per-policy EFE evaluation in `expected_free_energy/4`. Cost is
  roughly `|A|^d × (horizon+1) × n_iters × matvec(n_states²)`.

  At meadow scale (n_states=160 for ComplexBird on 4×4, n_obs=1000)
  and depth 2, a single Plan tick already approaches the
  `Jido.Exec` per-action 60s timeout in pure Elixir. See `OPS.md` §3.

  Use beam search or amortised inference for depth ≥ 4 in any
  vocabulary larger than 4. The receding-horizon controller in
  `choose_action/4` runs the planner every tick, so depth-d policies
  evaluated for one action's worth of value compound the cost.
  """
  @spec enumerate_policies([atom], pos_integer()) :: [[atom]]
  def enumerate_policies(actions, d) when is_list(actions) and is_integer(d) and d >= 1 do
    :ok = check_policy_space!(actions, d)

    Enum.reduce(1..d, [[]], fn _, acc ->
      for prefix <- acc, a <- actions, do: prefix ++ [a]
    end)
  end

  # -- Transition matrices ----------------------------------------------------

  defp transition_matrix(n_states, w, h, walls, action) do
    wall_set = MapSet.new(walls)

    for s_next <- 0..(n_states - 1) do
      for s_curr <- 0..(n_states - 1) do
        c = rem(s_curr, w)
        r = div(s_curr, w)

        {dc, dr} =
          case action do
            :move_north -> {0, -1}
            :move_south -> {0, 1}
            :move_east -> {1, 0}
            :move_west -> {-1, 0}
            _ -> {0, 0}
          end

        target_c = c + dc
        target_r = r + dr

        target_idx =
          if target_c < 0 or target_r < 0 or target_c >= w or target_r >= h do
            s_curr
          else
            idx = target_r * w + target_c

            if MapSet.member?(wall_set, idx) do
              s_curr
            else
              idx
            end
          end

        if s_next == target_idx, do: 0.97, else: if(s_next == s_curr, do: 0.03, else: 0.0)
      end
    end
    |> renormalise_columns()
  end

  defp normalise_d_prior("start_tile"), do: :start_tile
  defp normalise_d_prior("uniform"), do: :uniform
  defp normalise_d_prior(other), do: other

  defp popcount(n), do: for(i <- 0..3, Bitwise.band(n, Bitwise.bsl(1, i)) != 0, do: 1) |> length()

  defp renormalise_columns(m) do
    cols = M.transpose(m)

    normalised =
      Enum.map(cols, fn col ->
        s = Enum.sum(col)
        if s <= 0.0, do: col, else: Enum.map(col, &(&1 / s))
      end)

    M.transpose(normalised)
  end

  # Returns a fun(state_idx) → 4-bit wall signature in 0..15
  # (N=bit0, E=bit1, S=bit2, W=bit3). Used by A to localize the
  # agent's belief to the tile whose wall pattern it just observed.
  defp build_wall_sig_fn(w, h, walls) do
    wall_set = MapSet.new(walls)

    fn s ->
      c = rem(s, w)
      r = div(s, w)

      neighbours = [
        {{c, r - 1}, 0},
        {{c + 1, r}, 1},
        {{c, r + 1}, 2},
        {{c - 1, r}, 3}
      ]

      Enum.reduce(neighbours, 0, fn {{nc, nr}, bit}, acc ->
        wall? =
          cond do
            nc < 0 or nr < 0 or nc >= w or nr >= h -> true
            MapSet.member?(wall_set, nr * w + nc) -> true
            true -> false
          end

        if wall?, do: Bitwise.bor(acc, Bitwise.bsl(1, bit)), else: acc
      end)
    end
  end

  # Returns a fun(state_idx) → the goal-cue slot the world emits at that tile:
  # the dominant FREE direction toward the goal, `:unknown` on the goal itself or at
  # a Manhattan local minimum. Mirrors the maze world's goal_bearing rule (agent_plane
  # has no compile-time dependency on the world plane); a test pins the two together.
  defp build_cue_fn(w, h, walls, goal_idx) do
    wall_set = MapSet.new(walls)
    {gc, gr} = {rem(goal_idx, w), div(goal_idx, w)}

    free? = fn {c, r} ->
      c >= 0 and r >= 0 and c < w and r < h and not MapSet.member?(wall_set, r * w + c)
    end

    fn s ->
      {c, r} = {rem(s, w), div(s, w)}

      if s == goal_idx do
        :unknown
      else
        dc = gc - c
        dr = gr - r

        [
          {abs(dr), 0, if(dr < 0, do: :north, else: :south), dr != 0},
          {abs(dc), 1, if(dc > 0, do: :east, else: :west), dc != 0}
        ]
        |> Enum.filter(fn {_gap, _tie, dir, reduces?} ->
          next =
            case dir do
              :north -> {c, r - 1}
              :south -> {c, r + 1}
              :east -> {c + 1, r}
              :west -> {c - 1, r}
            end

          reduces? and free?.(next)
        end)
        |> Enum.sort_by(fn {gap, tie, _dir, _} -> {-gap, tie} end)
        |> case do
          [{_, _, dir, _} | _] -> dir
          [] -> :unknown
        end
      end
    end
  end

  # Returns a fun(state_idx) → hit_rate ∈ [0.0, 1.0]: the fraction of the state's
  # four cardinal moves that are blocked (walls / out of bounds), i.e. the
  # action-averaged probability of a bump under a uniform action (issue #28 §2: the
  # old `* 0.5` halved it, and the justification given for it was false — C is built
  # from fixed logits and never reads this term).
  defp build_hit_rate_fn(w, h, walls) do
    wall_set = MapSet.new(walls)

    fn s ->
      c = rem(s, w)
      r = div(s, w)

      neighbours = [
        {c, r - 1},
        {c, r + 1},
        {c - 1, r},
        {c + 1, r}
      ]

      wall_count =
        Enum.count(neighbours, fn {nc, nr} ->
          cond do
            nc < 0 or nr < 0 or nc >= w or nr >= h -> true
            MapSet.member?(wall_set, nr * w + nc) -> true
            true -> false
          end
        end)

      wall_count / 4.0
    end
  end
end
