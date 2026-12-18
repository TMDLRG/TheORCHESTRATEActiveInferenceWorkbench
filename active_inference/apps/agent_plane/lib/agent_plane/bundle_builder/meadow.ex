defmodule AgentPlane.BundleBuilder.Meadow do
  @moduledoc """
  Bundle constructors for the Bird Meadow tiers.

  Each constructor produces a bundle of the same shape as
  `AgentPlane.BundleBuilder.for_maze/1` (so `ActiveInferenceAgent`
  consumes them unchanged), with an `:obs_adapter` that
  `AgentPlane.Actions.Perceive` uses to project observation packets onto the
  agent's flat observation vector.

  ## Tiers

  | Tier | Builder | Hidden state | Plan depth | Offered on |
  |---|---|---|---|---|
  | Simple | `simple/1` | the bird's own position; four fixed song posts | 1 | both meadows |
  | Convergent | `convergent/1` | the partner's offset (direction and distance) | 1 | both meadows |
  | Complex | `complex/1` | offset, and whether the partner sings the song this bird prefers | 1 | 8x8 |
  | Resonant | `resonant/1` | Complex's, plus a fixed belief about when the partner sings | 2 | 4x4 |

  Convergent is built by `AgentPlane.BundleBuilder.MeadowOffset`; Complex and
  Resonant extend it and are built by `AgentPlane.BundleBuilder.MeadowSong`
  (design and results: `docs/decisions/bird-meadow-complex-resonant.md`). The
  tier names are labels kept from earlier versions, not descriptions.

  Every bird plans over six actions (`bird_actions/1`): `:stay`, four moves and
  one song, the one it prefers. For Simple, Convergent and Complex birds singing
  changes nothing the model predicts, so it is exactly as likely as `:stay`.

  ## Earlier models, kept for reference

    * `complex_position/1` and `resonant_swap/1` were the Complex and Resonant
      tiers until December 2026. Their hidden state is `position x partner_token
      x partner_present`, and the preferred song makes no difference to what
      they do: hearing depends only on the partner factors, whose transitions no
      action changes, so C over hearing adds the same constant to every policy's
      expected free energy (`docs/decisions/audit-14-meadow-tiers.md`, section 2).
      `resonant_swap/1` carries `:resonant_meta`, which
      `WorkbenchWeb.Episode.MeadowEpisode` reads to swap C between two contexts.
    * `convergent_bearing/1` is the direction-only ConvergentBird used until
      December 2026.

  All tiers reuse the audit-verified VFE / EFE math in
  `AgentPlane.Skills.{VariationalFreeEnergy, ExpectedFreeEnergy}`.
  """

  alias ActiveInferenceCore.Math, as: M
  alias ActiveInferenceCore.Models
  alias AgentPlane.MeadowObsAdapter
  alias SharedContracts.Blanket

  @pomdp_family_name "Partially Observable Markov Decision Process (POMDP)"

  @movement_actions [:move_north, :move_south, :move_east, :move_west]

  @doc """
  SimpleBird: single-factor POMDP with position-only hidden state.

  Required opts:
    * `:width`, `:height` — meadow grid dimensions.
    * `:preferred_token` — atom in `[:t1, :t2, :t3, :t4]`. Defines the
      bird's "song identity" — C peaks on observations whose
      `hearing_token` channel matches this token — and its one song
      (`bird_actions/1`).

  Optional opts:
    * `:walls` (default `[]`) — interior wall tiles `{c, r}`.
    * `:preference_strength` (default 4.0) — log-preference magnitude
      for the preferred-token observations. Capped because high values
      crush epistemic exploration (see RUNTIME_GAPS-style risk register
      in the meadow plan).
    * `:policy_depth` (default 1) — receding-horizon depth.
    * `:horizon` (default `policy_depth`).
    * `:softmax_temperature` (default 1.0) — for the policy posterior.
    * `:action_selection` (default `:sample`) — `:sample` | `:argmax`.
  """
  @spec simple(keyword()) :: map()
  def simple(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    preferred = Keyword.fetch!(opts, :preferred_token)
    validate_token!(preferred)

    walls = opts |> Keyword.get(:walls, []) |> MapSet.new()
    pref_strength = clamp_preference(Keyword.get(opts, :preference_strength, 4.0))
    policy_depth = Keyword.get(opts, :policy_depth, 1)
    horizon = Keyword.get(opts, :horizon, policy_depth)
    softmax_temp = Keyword.get(opts, :softmax_temperature, 1.0)
    action_selection = Keyword.get(opts, :action_selection, :sample)

    n_states = width * height
    n_obs = MeadowObsAdapter.n_obs()
    actions = bird_actions(preferred)
    # Issue #91: bound the whole planning workload before building A and B.
    :ok = AgentPlane.BundleBuilder.check_model_budget!(actions, policy_depth, horizon, n_states)

    a = build_a_simple(width, height, walls, n_states)
    b = build_b_per_action(width, height, walls, actions, n_states)
    c_log = build_c(preferred, pref_strength)
    d = M.uniform(n_states)
    policies = enumerate_policies(actions, policy_depth)
    pomdp = Models.fetch(@pomdp_family_name)

    %{
      a: a,
      b: b,
      c: c_log,
      d: d,
      e: nil,
      actions: actions,
      policies: policies,
      horizon: horizon,
      dims: %{
        n_states: n_states,
        n_obs: n_obs,
        width: width,
        height: height,
        tier: :simple
      },
      obs_adapter: MeadowObsAdapter,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: softmax_temp,
      action_selection: action_selection,
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      inference_path: AgentPlane.BundleBuilder.inference_path(opts),
      bundle_id: generate_bundle_id(),
      spec_id: nil,
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source,
      meadow_meta: %{tier: :simple, preferred_token: preferred}
    }
  end

  @doc """
  ComplexBird: the partner's offset, and whether the one song the partner sings
  is the song this bird prefers. See `AgentPlane.BundleBuilder.MeadowSong`.
  Offered on the 8x8 meadow.
  """
  @spec complex(keyword()) :: map()
  def complex(opts), do: AgentPlane.BundleBuilder.MeadowSong.complex(opts)

  @doc """
  ResonantBird: ComplexBird's state plus one fixed belief about when the
  partner sings. See `AgentPlane.BundleBuilder.MeadowSong`. Offered on the 4x4
  meadow.
  """
  @spec resonant(keyword()) :: map()
  def resonant(opts), do: AgentPlane.BundleBuilder.MeadowSong.resonant(opts)

  @doc """
  The Complex tier used until December 2026, kept for reference: a factorised
  POMDP with `position × partner_token × partner_present` hidden state.

  Same opts as `simple/1` plus:
    * `:partner_persistence` (default 0.9) — diagonal of the
      partner_present transition (probability the partner stays present
      between ticks).
    * `:partner_token_drift` (default 0.05) — probability the believed
      partner_token wanders to one of the other tokens between ticks.

  Default `:policy_depth` is 2.

  The preferred token makes no difference to its action probabilities (issue
  #14): hearing depends only on `partner_token` and `partner_present`, which no
  action changes, so C over hearing adds the same constant to every policy's
  expected free energy (`docs/decisions/audit-14-meadow-tiers.md`, section 2).
  """
  @spec complex_position(keyword()) :: map()
  def complex_position(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    preferred = Keyword.fetch!(opts, :preferred_token)
    validate_token!(preferred)

    walls = opts |> Keyword.get(:walls, []) |> MapSet.new()
    pref_strength = clamp_preference(Keyword.get(opts, :preference_strength, 4.0))
    policy_depth = Keyword.get(opts, :policy_depth, 2)
    horizon = Keyword.get(opts, :horizon, policy_depth)
    softmax_temp = Keyword.get(opts, :softmax_temperature, 1.0)
    action_selection = Keyword.get(opts, :action_selection, :sample)
    persistence = Keyword.get(opts, :partner_persistence, 0.9)
    token_drift = Keyword.get(opts, :partner_token_drift, 0.05)

    n_pos = width * height
    n_token = length(MeadowObsAdapter.token_values())
    n_pres = 2

    n_states = n_pos * n_token * n_pres
    n_obs = MeadowObsAdapter.n_obs()
    actions = bird_actions(preferred)
    # Issue #91: bound the whole planning workload before building A and B.
    :ok = AgentPlane.BundleBuilder.check_model_budget!(actions, policy_depth, horizon, n_states)

    a = build_a_complex(width, height, walls)

    b =
      build_b_complex(
        width,
        height,
        walls,
        actions,
        persistence,
        token_drift
      )

    c_log = build_c(preferred, pref_strength)

    # D: uniform on position; partner_token weakly biased toward bird's own
    # preferred token (it expects to find a similar partner — falsifiable
    # claim under audit anchor "is convergence prior-driven?"); partner_present 50/50.
    d = build_d_complex(width, height, preferred)

    policies = enumerate_policies(actions, policy_depth)
    pomdp = Models.fetch(@pomdp_family_name)

    %{
      a: a,
      b: b,
      c: c_log,
      d: d,
      e: nil,
      actions: actions,
      policies: policies,
      horizon: horizon,
      dims: %{
        n_states: n_states,
        n_obs: n_obs,
        width: width,
        height: height,
        n_pos: n_pos,
        n_token: n_token,
        n_pres: n_pres,
        tier: :complex_position
      },
      obs_adapter: MeadowObsAdapter,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: softmax_temp,
      action_selection: action_selection,
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      inference_path: AgentPlane.BundleBuilder.inference_path(opts),
      bundle_id: generate_bundle_id(),
      spec_id: nil,
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source,
      meadow_meta: %{tier: :complex_position, preferred_token: preferred}
    }
  end

  @doc """
  The Resonant tier used until December 2026, kept for reference:
  `complex_position/1` augmented
  with a meta-level context modulator (`:resonant_meta`) that the
  meadow episode runner reads to swap the bird's C-preference between
  two modes:

    * `:explore` — the bird's normal C (peaks on `(token = preferred,
      amp = medium/loud)`).
    * `:duet`   — C swapped to peak on `(self_sang = preferred, hearing
      = none)`.

  The meta selects between these contexts based on a summary of the
  recent observation window. The tier was built to test the hypothesis
  that a bird that listens half the time and sings half the time
  develops call-response timing more reliably than one that just follows
  its base preference. Neither context changes the policy posterior; the
  call-response hypothesis cannot be tested with this model (issue #14:
  hearing and `self_sang` do not depend on anything the bird does, so
  either C adds the same constant to every policy's expected free energy).

  Same opts as `complex_position/1` plus:
    * `:duet_window` (default 8) — number of recent obs to summarise.
    * `:silence_threshold` (default 3) — minimum recent silent ticks
      needed to enter `:duet` mode.

  ## Honest naming (external-review R2-new, v2)

  This v1 "Resonant" tier implements context-swap by a hand-coded
  heuristic on observation summary statistics, **not** by hierarchical
  Bayesian inference over a meta-level generative model. The meta
  has no A/B/C/D matrices of its own; it has a rule (`if recent silence
  count >= threshold, switch to :duet`).

  The name "Resonant" suggests something richer than what's there.
  A future revision should either (a) rename the tier to something like
  `bimodal/1` or `context_swap/1` to reflect the heuristic nature, or
  (b) wire this through `AgentPlane.Hierarchical` (currently
  maze-coupled) so the meta level is a real generative model with its
  own posterior. Tracked as future work; documented here so readers
  know the v1 implementation does mode arbitration, not hierarchical
  inference.
  """
  @spec resonant_swap(keyword()) :: map()
  def resonant_swap(opts) do
    base = complex_position(opts)
    preferred = Keyword.fetch!(opts, :preferred_token)
    pref_strength = clamp_preference(Keyword.get(opts, :preference_strength, 4.0))
    duet_window = Keyword.get(opts, :duet_window, 8)
    silence_threshold = Keyword.get(opts, :silence_threshold, 3)

    explore_c = build_c(preferred, pref_strength)
    duet_c = build_c_duet(preferred, pref_strength)

    %{
      base
      | dims: Map.put(base.dims, :tier, :resonant_swap),
        meadow_meta: Map.put(base.meadow_meta, :tier, :resonant_swap),
        c: explore_c
    }
    |> Map.put(:resonant_meta, %{
      contexts: %{explore: explore_c, duet: duet_c},
      initial_context: :explore,
      duet_window: duet_window,
      silence_threshold: silence_threshold
    })
  end

  @doc """
  ConvergentBird with the partner's offset (direction and distance) as its
  hidden state. See `AgentPlane.BundleBuilder.MeadowOffset`.
  """
  @spec convergent_offset(keyword()) :: map()
  def convergent_offset(opts), do: AgentPlane.BundleBuilder.MeadowOffset.build(opts)

  @doc """
  The ConvergentBird tier. Same as `convergent_offset/1`.

  After hearing the song it prefers from 2 to 4 tiles away, stepping toward it
  is its most probable single action; holding still (`:stay` or singing) remains
  more likely than that step. Over 200 runs a shared song kept two birds about
  half a tile closer (`docs/decisions/bird-meadow-approach.md`, section 7).
  """
  @spec convergent(keyword()) :: map()
  def convergent(opts), do: convergent_offset(opts)

  @doc """
  The direction-only ConvergentBird used until December 2026: its hidden state
  is purely `partner_bearing` (5-way: none, N, E, S, W). Drops the position
  factor entirely.

  Built to test whether a bird that models where its partner is will approach
  it. It does not: the state holds a direction but no distance, so moving closer
  does not raise the predicted chance of the preferred song, while `:stay` and
  singing keep the bearing better than moving does. Kept for the experiments
  written against it.

  ## Hidden state
    * `partner_bearing ∈ {:none, :north, :east, :south, :west}` — the
      bird's belief about the relative direction of the loudest
      audible matching partner.

  ## A matrix
  Depends on `:preferred_token`, because the hidden state is about a matching
  partner:
    * the preferred song: amplitude and observed bearing are evidence about
      `partner_bearing` (the bearing agrees 85% of the time).
    * any other song: the same likelihood in every state, so it is no evidence.
    * silence: probability 0.85 with no partner in range, 0.30 with one.
    * `P(wall_sig)` and `P(self_sang_token)` are uniform (no factor coupling).

  ## B matrix (per action)
    * Movement actions update `partner_bearing` per the geometric
      heuristic in `bearing_transition/2`:
      - aligned (move toward partner): bearing usually preserved,
        sometimes becomes :none (crossed through);
      - anti-aligned (move away): bearing preserved with high
        probability of becoming :none (out of range);
      - perpendicular: bearing mostly preserved with small drift;
      - bearing == :none: stays :none with small detection probability.
    * `:stay` and `:sing_*`: identity-with-tiny-drift.

  ## C
    Same as Simple/Complex — peaks on `(hearing_amp = :loud,
    hearing_token = preferred_token)`. C and A together make the preferred
    song matter; they do not by themselves produce approach (see above).

  Defaults: `policy_depth: 1`, `horizon: 1`. (n_states = 5 means even
  depth 2 = 81 policies is fast.)
  """
  @spec convergent_bearing(keyword()) :: map()
  def convergent_bearing(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    preferred = Keyword.fetch!(opts, :preferred_token)
    validate_token!(preferred)

    pref_strength = clamp_preference(Keyword.get(opts, :preference_strength, 4.0))
    policy_depth = Keyword.get(opts, :policy_depth, 1)
    horizon = Keyword.get(opts, :horizon, policy_depth)
    softmax_temp = Keyword.get(opts, :softmax_temperature, 1.0)
    action_selection = Keyword.get(opts, :action_selection, :sample)

    n_obs = MeadowObsAdapter.n_obs()
    bearings = bearing_states()
    n_states = length(bearings)
    actions = meadow_actions()
    # Issue #91: bound the whole planning workload before building A and B.
    :ok = AgentPlane.BundleBuilder.check_model_budget!(actions, policy_depth, horizon, n_states)

    a = build_a_convergent(preferred)
    b = build_b_convergent(actions)
    c_log = build_c(preferred, pref_strength)
    d = M.uniform(n_states)
    policies = enumerate_policies(actions, policy_depth)
    pomdp = Models.fetch(@pomdp_family_name)

    %{
      a: a,
      b: b,
      c: c_log,
      d: d,
      e: nil,
      actions: actions,
      policies: policies,
      horizon: horizon,
      dims: %{
        n_states: n_states,
        n_obs: n_obs,
        width: width,
        height: height,
        tier: :convergent,
        bearings: bearings
      },
      obs_adapter: MeadowObsAdapter,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: softmax_temp,
      action_selection: action_selection,
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      inference_path: AgentPlane.BundleBuilder.inference_path(opts),
      bundle_id: generate_bundle_id(),
      spec_id: nil,
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source,
      meadow_meta: %{tier: :convergent, preferred_token: preferred}
    }
  end

  @doc "The 5-way `partner_bearing` state alphabet."
  @spec bearing_states() :: [atom()]
  def bearing_states, do: [:none, :north, :east, :south, :west]

  # -- Convergent A matrix ----------------------------------------------------

  # The hidden state is the direction of the loudest audible MATCHING partner, so
  # what a sound says about that state depends on whose song it is. Each heard
  # observation falls in one of three classes, relative to the preferred token:
  #
  #   * :match  -- the preferred song. Its amplitude and bearing are evidence: the
  #                observed bearing agrees with the partner's direction most of
  #                the time.
  #   * :other  -- a different song. It has the same likelihood in every state, so
  #                it says nothing about where a matching partner is.
  #   * :silent -- likely with no partner in range, less likely with one (the
  #                partner sometimes does not sing).
  #
  # Before this, every token had the same probability under every state, so the
  # preferred token (which only entered C) could not change a single action.
  @p_class_present %{match: 0.60, other: 0.10, silent: 0.30}
  @p_class_absent %{match: 0.05, other: 0.10, silent: 0.85}

  # P(amp | a matching song is heard and a partner is in range).
  @p_match_amp %{soft: 0.25 / 0.70, medium: 0.25 / 0.70, loud: 0.20 / 0.70}

  # P(observed bearing | a matching song is heard), partner in direction d.
  @p_bearing_right 0.85

  defp build_a_convergent(preferred) do
    n_obs = MeadowObsAdapter.n_obs()
    bearings = bearing_states()

    p_wall = 0.5
    p_self = 1.0 / length(MeadowObsAdapter.self_sang_values())

    rows =
      for o <- 0..(n_obs - 1) do
        {_ws_o, amp_o, tok_o, brg_o, _self_o} = MeadowObsAdapter.decode_index(o)

        for bearing_s <- bearings do
          p_wall * p_heard(bearing_s, preferred, amp_o, tok_o, brg_o) * p_self
        end
      end

    renormalise_columns(rows)
  end

  # P(amp, token, bearing | partner_bearing).
  defp p_heard(bearing_s, preferred, amp_o, tok_o, brg_o) do
    present? = bearing_s != :none
    classes = if present?, do: @p_class_present, else: @p_class_absent
    n_other = length(Blanket.meadow_song_tokens()) - 1
    n_amp = length(MeadowObsAdapter.amp_values()) - 1
    n_bearing = length(MeadowObsAdapter.bearing_values()) - 1

    cond do
      # silence <=> token :none <=> bearing :none (the blanket's channel rule)
      not hearing_support(amp_o, tok_o, brg_o) ->
        1.0e-6

      tok_o == :none ->
        classes.silent

      tok_o != preferred ->
        classes.other / n_other / n_amp / n_bearing

      not present? ->
        classes.match / n_amp / n_bearing

      true ->
        p_bearing =
          if brg_o == bearing_s,
            do: @p_bearing_right,
            else: (1.0 - @p_bearing_right) / (n_bearing - 1)

        classes.match * Map.fetch!(@p_match_amp, amp_o) * p_bearing
    end
  end

  # -- Convergent B matrix ----------------------------------------------------

  defp build_b_convergent(actions) do
    bearings = bearing_states()

    Enum.into(actions, %{}, fn action ->
      mat =
        for next_idx <- 0..(length(bearings) - 1) do
          for curr_idx <- 0..(length(bearings) - 1) do
            curr_b = Enum.at(bearings, curr_idx)
            next_b = Enum.at(bearings, next_idx)
            bearing_transition_prob(action, curr_b, next_b)
          end
        end

      {action, renormalise_columns(mat)}
    end)
  end

  @doc """
  Probability `P(partner_bearing_next | partner_bearing_curr, action)`.

  Encodes the bird's MODEL of how its own movements should update its
  belief about the partner's relative bearing. The model is a heuristic
  approximation to the true geometry — its accuracy doesn't need to be
  perfect; it only needs to make movement-aligned-with-bearing more
  attractive under EFE than movement-opposite-to-bearing.
  """
  @spec bearing_transition_prob(atom(), atom(), atom()) :: float()
  def bearing_transition_prob(action, curr, next) do
    Map.get(bearing_transition(action, curr), next, 0.0)
  end

  defp bearing_transition(action, curr) do
    cond do
      action == :stay or sing_action?(action) ->
        # Identity with tiny drift to keep B strictly positive (avoids log(0) in VFE).
        identity_transition(curr)

      action in @movement_actions ->
        direction = movement_direction(action)
        movement_bearing_transition(direction, curr)

      true ->
        identity_transition(curr)
    end
  end

  defp sing_action?(action) when is_atom(action) do
    String.starts_with?(Atom.to_string(action), "sing_")
  end

  defp movement_direction(:move_north), do: :north
  defp movement_direction(:move_south), do: :south
  defp movement_direction(:move_east), do: :east
  defp movement_direction(:move_west), do: :west

  defp opposite_direction(:north), do: :south
  defp opposite_direction(:south), do: :north
  defp opposite_direction(:east), do: :west
  defp opposite_direction(:west), do: :east

  defp identity_transition(curr) do
    others = bearing_states() -- [curr]
    drift_each = 0.05 / length(others)

    Map.merge(
      %{curr => 0.95},
      Map.new(others, fn b -> {b, drift_each} end)
    )
  end

  defp movement_bearing_transition(_direction, :none) do
    # Partner unknown — small chance of detection in any direction.
    %{:none => 0.85, :north => 0.0375, :east => 0.0375, :south => 0.0375, :west => 0.0375}
  end

  defp movement_bearing_transition(direction, curr) do
    cond do
      curr == direction ->
        # Aligned (moving toward partner). Bearing usually preserved; sometimes
        # the bird crosses through and the source moves to :none (or the
        # partner is now too close to localise).
        others = bearing_states() -- [curr, :none]
        drift_each = 0.20 / length(others)

        Map.merge(
          %{curr => 0.50, :none => 0.30},
          Map.new(others, fn b -> {b, drift_each} end)
        )

      curr == opposite_direction(direction) ->
        # Anti-aligned (moving away from partner). Higher chance of losing
        # the source entirely (out of range).
        others = bearing_states() -- [curr, :none]
        drift_each = 0.20 / length(others)

        Map.merge(
          %{curr => 0.40, :none => 0.40},
          Map.new(others, fn b -> {b, drift_each} end)
        )

      true ->
        # Perpendicular movement. Bearing mostly preserved with small drift.
        others = bearing_states() -- [curr, :none]
        drift_each = 0.20 / length(others)

        Map.merge(
          %{curr => 0.70, :none => 0.10},
          Map.new(others, fn b -> {b, drift_each} end)
        )
    end
  end

  # -- Shared helpers ---------------------------------------------------------

  @doc """
  The world's action vocabulary (the meadow blanket's): `:stay`, four moves and
  all four songs. Birds plan over `bird_actions/1`; only `convergent_bearing/1`
  still uses all nine.
  """
  @spec meadow_actions() :: [atom()]
  def meadow_actions do
    sing = Enum.map(Blanket.meadow_song_tokens(), fn t -> :"sing_#{t}" end)
    [:stay | @movement_actions] ++ sing
  end

  @doc """
  A bird's actions: `:stay`, the four moves and one song, the one it prefers
  (`ConvergentBird`'s set, `AgentPlane.BundleBuilder.MeadowOffset.actions/1`).
  Used by Simple, Complex and Resonant since issue #14.
  """
  @spec bird_actions(atom()) :: [atom()]
  def bird_actions(preferred_token),
    do: AgentPlane.BundleBuilder.MeadowOffset.actions(preferred_token)

  @doc "Build C log-preference vector peaked at the preferred token."
  @spec build_c(atom(), float()) :: [float()]
  def build_c(preferred_token, strength) do
    n_obs = MeadowObsAdapter.n_obs()

    logits =
      for idx <- 0..(n_obs - 1) do
        {_ws, amp, token, _bearing, _self} = MeadowObsAdapter.decode_index(idx)

        cond do
          token == preferred_token and amp == :loud -> strength
          token == preferred_token and amp == :medium -> strength * 0.75
          token == preferred_token and amp == :soft -> strength * 0.25
          true -> 0.0
        end
      end

    softmax_to_log(logits)
  end

  @doc """
  Duet-mode C: prefers SILENCE in the listener's hearing channel and
  the listener emitting its own preferred token. In the `resonant_swap/1`
  model it does not change the policy posterior.
  """
  @spec build_c_duet(atom(), float()) :: [float()]
  def build_c_duet(preferred_token, strength) do
    n_obs = MeadowObsAdapter.n_obs()

    logits =
      for idx <- 0..(n_obs - 1) do
        {_ws, amp, _token, _bearing, self_sang} = MeadowObsAdapter.decode_index(idx)

        cond do
          self_sang == preferred_token and amp == :silence -> strength
          self_sang == :none and amp == :loud -> strength * 0.75
          self_sang == :none and amp == :medium -> strength * 0.5
          true -> 0.0
        end
      end

    softmax_to_log(logits)
  end

  @doc """
  Enumerate policies as all depth-`d` action sequences for the meadow.

  ## Complexity warning (audit anchor A2, v1.2-hardening)

  This is `|A|^d` — exponential. With a bird's 6 actions
  (`bird_actions/1`: `[:stay, :move_n/s/e/w, :sing_<preferred>]`):
  depth 1 → 6, depth 2 → 36, depth 3 → 216, depth 4 → 1,296.
  (`convergent_bearing/1` keeps the world's 9 actions: 9, 81, 729, 6,561.)

  ConvergentBird, SimpleBird and ComplexBird use depth 1 by default,
  ResonantBird and the two earlier models depth 2, with explicit `:policy_depth` overrides for
  experimental tuning. See [`AgentPlane.BundleBuilder.enumerate_policies/2`](`AgentPlane.BundleBuilder.enumerate_policies/2`)
  for the full scaling table and substrate constraints.
  """
  @spec enumerate_policies([atom], pos_integer()) :: [[atom]]
  def enumerate_policies(actions, depth) when is_list(actions) and depth >= 1 do
    :ok = AgentPlane.BundleBuilder.check_policy_space!(actions, depth)

    Enum.reduce(1..depth, [[]], fn _, acc ->
      for prefix <- acc, a <- actions, do: prefix ++ [a]
    end)
  end

  defp validate_token!(t) do
    valid = Blanket.meadow_song_tokens()

    unless t in valid do
      raise ArgumentError,
            "Meadow bundle: preferred_token #{inspect(t)} not in alphabet #{inspect(valid)}"
    end
  end

  defp clamp_preference(s) when is_number(s) do
    max(0.0, min(s, 4.0))
  end

  defp generate_bundle_id do
    "meadow-bundle-" <> (:crypto.strong_rand_bytes(8) |> Base.url_encode64(padding: false))
  end

  defp softmax_to_log(logits) do
    c_vec = M.softmax(logits)
    Enum.map(c_vec, &:math.log(max(&1, 1.0e-16)))
  end

  # -- A matrix construction --------------------------------------------------

  # SimpleBird: wall_sig depends on the position; the hearing factors depend on
  # the position through a NOMINAL ACOUSTIC LANDSCAPE (issue #14): the simple bird
  # has no model of other birds, so it assumes four fixed song posts, one per
  # token, at the quadrant centres of the meadow, and hears the loudest of them
  # with the world's own attenuation / bearing / tie-break rules. This is what lets
  # the bird's preference steer it (moving toward the post that sings its
  # preferred token raises the predicted preferred-token amplitude). It is a
  # falsifiable simplification, not a claim about where real birds are.
  #
  # Channel semantics from the blanket are enforced by `hearing_support/3`:
  # silence <=> token :none <=> bearing :none.
  defp build_a_simple(width, height, walls, n_states) do
    n_obs = MeadowObsAdapter.n_obs()

    p_wall_match = 0.9
    p_wall_mismatch = 1.0 - p_wall_match

    wall_sig_per_state = build_wall_sig_per_state(width, height, walls, n_states)
    posts = song_posts(width, height)

    # Expected (amp, token, bearing) per position, from the landscape.
    expected_hearing =
      for s <- 0..(n_states - 1), do: landscape_hearing(posts, {rem(s, width), div(s, width)})

    n_triples = n_possible_hearing()

    # self_sang is not modelled as a consequence of acting: every state predicts it
    # alike (mostly :none), so no action changes it.
    p_self = fn
      :none -> 0.6
      _tok -> 0.1
    end

    rows =
      for o <- 0..(n_obs - 1) do
        {ws_o, amp_o, tok_o, brg_o, self_o} = MeadowObsAdapter.decode_index(o)
        supported? = hearing_support(amp_o, tok_o, brg_o)

        for s <- 0..(n_states - 1) do
          ws_s = elem(wall_sig_per_state, s)
          p_ws = if ws_s == ws_o, do: p_wall_match, else: p_wall_mismatch

          p_hear =
            cond do
              not supported? -> 1.0e-6
              Enum.at(expected_hearing, s) == {amp_o, tok_o, brg_o} -> 0.8
              true -> 0.2 / (n_triples - 1)
            end

          p_ws * p_hear * p_self.(self_o)
        end
      end

    renormalise_columns(rows)
  end

  @doc false
  # Four song posts, one per token, at the quadrant centres of the meadow.
  @spec song_posts(pos_integer(), pos_integer()) :: [{atom(), {integer(), integer()}}]
  def song_posts(width, height) do
    cols = [div(width, 4), div(3 * width, 4)]
    rows = [div(height, 4), div(3 * height, 4)]
    tokens = Blanket.meadow_song_tokens()

    for(
      {r, ri} <- Enum.with_index(rows),
      {c, ci} <- Enum.with_index(cols),
      do: {ri * 2 + ci, {c, r}}
    )
    |> Enum.sort()
    |> Enum.map(fn {i, pos} -> {Enum.at(tokens, i), pos} end)
  end

  # Loudest post as heard from `pos` (amplitude desc, distance asc, token order).
  # The attenuation / binning / bearing rules mirror the world's HearingModel
  # (agent_plane has no compile-time dependency on world_plane). A post on the
  # listener's own tile is skipped (a bird never hears a singer on its own tile,
  # and the blanket's bearing is :none only for silence). A test in
  # `issue_14_meadow_simple_efe_test.exs` pins the two together.
  @landscape_d_max 5

  defp landscape_hearing(posts, {c, r} = pos) do
    heard =
      posts
      |> Enum.map(fn {token, {pc, pr}} ->
        d = abs(pc - c) + abs(pr - r)
        amp = if d > @landscape_d_max, do: 0.0, else: max(0.0, 1.0 - d / @landscape_d_max)
        {amp, d, token, {pc, pr}}
      end)
      |> Enum.reject(fn {amp, d, _, _} -> amp <= 0.0 or d == 0 end)
      |> Enum.sort_by(fn {amp, d, token, _} -> {-amp, d, token} end)

    case heard do
      [] -> {:silence, :none, :none}
      [{amp, _d, token, post} | _] -> {bin_amp(amp), token, bearing_of(post, pos)}
    end
  end

  @doc false
  # Shared with `MeadowOffset`; mirrors the world's `HearingModel.bin_amp/1`.
  def bin_amp(amp) do
    cond do
      amp <= 0.0 -> :silence
      amp <= 1.0 / 3.0 -> :soft
      amp <= 2.0 / 3.0 -> :medium
      true -> :loud
    end
  end

  @doc false
  # Shared with `MeadowOffset`; mirrors the world's `HearingModel.bearing_of/2`.
  def bearing_of({src_c, src_r}, {lst_c, lst_r}) do
    dr = src_r - lst_r
    dc = src_c - lst_c

    cond do
      dr == 0 and dc == 0 -> :none
      abs(dr) >= abs(dc) -> if dr < 0, do: :north, else: :south
      dc > 0 -> :east
      true -> :west
    end
  end

  # `complex_position/1` A: hearing factors depend on (partner_token, partner_present).
  defp build_a_complex(width, height, walls) do
    n_obs = MeadowObsAdapter.n_obs()
    n_pos = width * height
    tokens = MeadowObsAdapter.token_values()
    n_token = length(tokens)
    n_pres = 2
    n_states = n_pos * n_token * n_pres

    p_wall_match = 0.9
    p_wall_mismatch = 1.0 - p_wall_match

    # P(amp | partner_present)
    # When present: amp distributes over {soft, medium, loud}; silence uncommon.
    # When absent: silence dominant; non-silence rare.
    p_amp_present = %{silence: 0.10, soft: 0.30, medium: 0.30, loud: 0.30}
    p_amp_absent = %{silence: 0.85, soft: 0.05, medium: 0.05, loud: 0.05}

    # P(token | partner_token, partner_present)
    # When present: P(token = partner_token) high; P(:none) small leak; rest uniform low.
    # When absent: P(:none) high; rest uniform low.
    p_match_present = 0.85
    p_none_present = 0.05
    p_other_present = (1.0 - p_match_present - p_none_present) / max(n_token - 2, 1)

    p_none_absent = 0.85
    p_other_absent = (1.0 - p_none_absent) / max(n_token - 1, 1)

    p_bearing = 1.0 / length(MeadowObsAdapter.bearing_values())
    p_self = 1.0 / length(MeadowObsAdapter.self_sang_values())

    wall_sig_per_pos = build_wall_sig_per_state(width, height, walls, n_pos)

    # Index encoding (must match decode_state_complex below):
    #   s = pos * n_token * n_pres + pt * n_pres + pp
    rows =
      for o <- 0..(n_obs - 1) do
        {ws_o, amp_o, tok_o, brg_o, _self_o} = MeadowObsAdapter.decode_index(o)

        for s <- 0..(n_states - 1) do
          {pos_s, pt_idx, pp_idx} = decode_state_complex(s, n_token, n_pres)
          pt_atom = Enum.at(tokens, pt_idx)
          pp_atom = if pp_idx == 1, do: :present, else: :absent

          ws_s = elem(wall_sig_per_pos, pos_s)
          p_ws = if ws_s == ws_o, do: p_wall_match, else: p_wall_mismatch

          p_amp =
            case pp_atom do
              :present -> Map.fetch!(p_amp_present, amp_o)
              :absent -> Map.fetch!(p_amp_absent, amp_o)
            end

          p_tok =
            case pp_atom do
              :present ->
                cond do
                  tok_o == pt_atom -> p_match_present
                  tok_o == :none -> p_none_present
                  true -> p_other_present
                end

              :absent ->
                if tok_o == :none, do: p_none_absent, else: p_other_absent
            end

          support = if hearing_support(amp_o, tok_o, brg_o), do: 1.0, else: 1.0e-6
          p_ws * p_amp * p_tok * p_bearing * p_self * support
        end
      end

    renormalise_columns(rows)
  end

  defp decode_state_complex(s, n_token, n_pres) do
    pp_idx = rem(s, n_pres)
    rest = div(s, n_pres)
    pt_idx = rem(rest, n_token)
    pos = div(rest, n_token)
    {pos, pt_idx, pp_idx}
  end

  defp encode_state_complex(pos, pt_idx, pp_idx, n_token, n_pres) do
    pos * n_token * n_pres + pt_idx * n_pres + pp_idx
  end

  # -- B matrix construction --------------------------------------------------

  # SimpleBird B: per action, n_states × n_states transition.
  defp build_b_per_action(width, height, walls, actions, n_states) do
    Enum.into(actions, %{}, fn action ->
      mat = build_b_pos_only(width, height, walls, action, n_states)
      {action, mat}
    end)
  end

  # Position-only transition matrix (used by Simple, and as a factor by Complex).
  # Movement actions: 0.97 success, 0.03 stay (matches existing maze).
  # Stay / sing actions: identity.
  defp build_b_pos_only(width, height, walls, action, n_states) do
    walls_set = walls

    rows =
      for s_next <- 0..(n_states - 1) do
        for s_curr <- 0..(n_states - 1) do
          c = rem(s_curr, width)
          r = div(s_curr, width)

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
            cond do
              target_c < 0 or target_r < 0 or target_c >= width or target_r >= height -> s_curr
              MapSet.member?(walls_set, {target_c, target_r}) -> s_curr
              true -> target_r * width + target_c
            end

          cond do
            action in @movement_actions ->
              cond do
                s_next == target_idx and target_idx != s_curr -> 0.97
                s_next == target_idx and target_idx == s_curr -> 1.0
                s_next == s_curr and target_idx != s_curr -> 0.03
                true -> 0.0
              end

            true ->
              if s_next == s_curr, do: 1.0, else: 0.0
          end
        end
      end

    renormalise_columns(rows)
  end

  # `complex_position/1` B: factorised over (position, partner_token, partner_present).
  # Materialised as a flat n_states × n_states matrix per action.
  defp build_b_complex(width, height, walls, actions, persistence, token_drift) do
    n_pos = width * height
    tokens = MeadowObsAdapter.token_values()
    n_token = length(tokens)
    n_pres = 2
    n_states = n_pos * n_token * n_pres

    # B_pos[a]: standard wall-aware transition over positions.
    b_pos =
      Enum.into(actions, %{}, fn a ->
        {a, build_b_pos_only(width, height, walls, a, n_pos)}
      end)

    # B_partner_token: action-independent. (1 - drift) on the diagonal,
    # drift uniformly distributed over the n_token - 1 off-diagonals.
    drift_per = token_drift / max(n_token - 1, 1)

    b_pt =
      for next <- 0..(n_token - 1) do
        for curr <- 0..(n_token - 1) do
          if next == curr, do: 1.0 - token_drift, else: drift_per
        end
      end
      |> renormalise_columns()

    # B_partner_present: persistence on the diagonal, (1 - persistence) flip.
    flip = 1.0 - persistence

    b_pp = [
      [persistence, flip],
      [flip, persistence]
    ]

    Enum.into(actions, %{}, fn a ->
      bp = Map.fetch!(b_pos, a)

      mat =
        for s_next <- 0..(n_states - 1) do
          {pos_n, pt_n, pp_n} = decode_state_complex(s_next, n_token, n_pres)

          for s_curr <- 0..(n_states - 1) do
            {pos_c, pt_c, pp_c} = decode_state_complex(s_curr, n_token, n_pres)

            p_pos = bp |> Enum.at(pos_n) |> Enum.at(pos_c)
            p_pt = b_pt |> Enum.at(pt_n) |> Enum.at(pt_c)
            p_pp = b_pp |> Enum.at(pp_n) |> Enum.at(pp_c)

            p_pos * p_pt * p_pp
          end
        end

      {a, renormalise_columns(mat)}
    end)
  end

  defp build_d_complex(width, height, preferred_token) do
    n_pos = width * height
    tokens = MeadowObsAdapter.token_values()
    n_token = length(tokens)
    n_pres = 2

    pref_idx = Enum.find_index(tokens, &(&1 == preferred_token))
    none_idx = Enum.find_index(tokens, &(&1 == :none))

    # P(partner_token): peak on preferred_token (0.6), small leak on :none (0.1),
    # rest uniform low.
    p_pt =
      for i <- 0..(n_token - 1) do
        cond do
          i == pref_idx -> 0.6
          i == none_idx -> 0.1
          true -> (1.0 - 0.6 - 0.1) / max(n_token - 2, 1)
        end
      end

    # Uniform on position, 50/50 on partner_present.
    p_pos = 1.0 / n_pos
    p_pp = 0.5

    d =
      for s <- 0..(n_pos * n_token * n_pres - 1) do
        {_pos, pt_idx, _pp_idx} = decode_state_complex(s, n_token, n_pres)
        p_pos * Enum.at(p_pt, pt_idx) * p_pp
      end

    M.normalise(d)
  end

  # Per-state wall_sig lookup. Returns a tuple indexed by state index.
  defp build_wall_sig_per_state(width, height, walls, n_states) do
    list =
      for s <- 0..(n_states - 1) do
        c = rem(s, width)
        r = div(s, width)
        wall_sig_at(width, height, walls, {c, r})
      end

    List.to_tuple(list)
  end

  defp wall_sig_at(width, height, walls, {c, r}) do
    neighbours = [{c, r - 1}, {c, r + 1}, {c - 1, r}, {c + 1, r}]

    near? =
      Enum.any?(neighbours, fn {nc, nr} ->
        nc < 0 or nr < 0 or nc >= width or nr >= height or MapSet.member?(walls, {nc, nr})
      end)

    if near?, do: :near_wall, else: :open
  end

  # The blanket's channel semantics: the heard triple is either all-silent or
  # all-present (amp != silence, token != none, bearing != none).
  defp hearing_support(:silence, :none, :none), do: true
  defp hearing_support(:silence, _token, _bearing), do: false
  defp hearing_support(_amp, :none, _bearing), do: false
  defp hearing_support(_amp, _token, :none), do: false
  defp hearing_support(_amp, _token, _bearing), do: true

  # Number of distinct supported (amp, token, bearing) triples: 1 silent + 3*4*4.
  defp n_possible_hearing, do: 1 + 3 * 4 * 4

  defp renormalise_columns(m) do
    cols = M.transpose(m)

    normalised =
      Enum.map(cols, fn col ->
        s = Enum.sum(col)
        if s <= 0.0, do: col, else: Enum.map(col, &(&1 / s))
      end)

    M.transpose(normalised)
  end

  # -- Public state-encoding helpers (used by tests + episode) ---------------

  @doc "Decode a Complex/Resonant state index into its three factors."
  @spec decode_state(non_neg_integer(), pos_integer(), pos_integer()) ::
          {non_neg_integer(), non_neg_integer(), non_neg_integer()}
  def decode_state(s, n_token, n_pres), do: decode_state_complex(s, n_token, n_pres)

  @doc "Encode a Complex/Resonant state."
  @spec encode_state(
          non_neg_integer(),
          non_neg_integer(),
          non_neg_integer(),
          pos_integer(),
          pos_integer()
        ) ::
          non_neg_integer()
  def encode_state(pos, pt_idx, pp_idx, n_token, n_pres),
    do: encode_state_complex(pos, pt_idx, pp_idx, n_token, n_pres)
end
