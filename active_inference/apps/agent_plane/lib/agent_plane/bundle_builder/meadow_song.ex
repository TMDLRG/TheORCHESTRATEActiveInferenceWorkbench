defmodule AgentPlane.BundleBuilder.MeadowSong do
  @moduledoc """
  ComplexBird and ResonantBird: ConvergentBird
  (`AgentPlane.BundleBuilder.MeadowOffset`) with beliefs about the partner's
  song added to its hidden state. Built through
  `AgentPlane.BundleBuilder.Meadow.complex/1` and `resonant/1`.

  Design, review, gates and results:
  `docs/decisions/bird-meadow-complex-resonant.md`.

  ## The names

  The tier names are labels kept from earlier versions, not descriptions.
  Complex means one more belief in the model; a Complex bird's behaviour is not
  more complex, and it has not been compared with a Convergent bird on the same
  runs. Resonant does not mean resonance: nothing oscillates or synchronises. It
  means the model holds one fixed belief about when a partner sings.

  ## ComplexBird

    * **State** — `{dx, dy, kind}`: the partner's offset, and whether the one
      song the partner sings is the song this bird prefers (`:mine`) or a
      different one (`:other`). `kind` never changes.
    * **A** — amplitude and bearing as ConvergentBird. An audible partner of
      kind `:mine` is heard singing the preferred song with probability 1/6; one
      of kind `:other`, each of the three other songs with probability 1/18;
      otherwise silence. A 0.01 uniform leak keeps every outcome possible.
    * **B, C, actions** — ConvergentBird's.
    * **D** — ConvergentBird's offset prior x (1/4 `:mine`, 3/4 `:other`).
    * Plans one step deep, temperature 1, no habit prior (`e: nil`).

  Singing changes nothing a Complex bird's model predicts, so it is chosen
  exactly as often as staying put. Hearing a different song still moves the
  bird a little toward the partner: nearer, what it hears tells it more about
  where the partner is. That smaller lean is not a preference.

  ## ResonantBird

    * **State** — `{dx, dy, kind, sang, due}`. `sang`: the partner sang in the
      tick that just ended. `due`: the raised singing rate applies next tick.
      `due` exists only for kind `:mine`, so there are six combinations per
      offset.
    * **A** — the partner is heard exactly when `sang` and audible: the
      preferred song for kind `:mine`, each of the three other songs with
      probability 1/3 for kind `:other`. Same leak.
    * **B** — `kind` never changes. The partner sings next with probability
      `:p_answer` (1/2) if `due`, else 1/6; when it sings it keeps its tile,
      otherwise it takes each of its five other actions with equal probability.
      `due` becomes true when the bird sings the preferred song, the partner is
      of kind `:mine`, and `sang` holds. The bird's own move is ConvergentBird's.
    * **C, actions** — ConvergentBird's. **D** — as ComplexBird, with `sang` and
      `due` false.
    * Plans two steps deep (the partner's song lands two ticks after the bird's),
      temperature 1, no habit prior.

  **The fixed belief.** A Resonant bird is built with one belief about its
  partner: if the bird sings right after hearing the partner sing the song it
  prefers, the partner is more likely to be heard singing again two ticks later
  (1 chance in 2, not 1 in 6). The belief is given, not learned, and it is not
  accurate: a partner built the same way sings after any such song it hears,
  whether or not that song came right after the partner's own. In the model,
  singing right after that song raises the chance of hearing the preferred song
  again. There is no reward for singing and no term for hearing oneself; the gap
  between singing and staying put is bounded (its preference part is at most
  (1/2 - 1/6) x 0.99 x 4 = 1.32 nats).

  The options `:p_answer` and `:answer_needs_song` exist for the experiment's
  control arms. The page passes neither.

  ## What these models get wrong

    * One partner, taken to move at random; neither bird models the other as an
      agent with goals. With three or more birds, or birds of different tiers,
      a bird's model is wrong about what it hears.
    * Complex treats the partner's singing and moving as independent, as
      ConvergentBird does. Resonant does not.
    * Under `:other` the model draws the token afresh among the three other
      songs each time the partner sings; a real partner keeps one song.
    * Resonant's belief about when a partner sings is wrong about a twin, and it
      is fixed.
    * After hearing the song it prefers, Resonant steps toward the partner less
      often than Complex does, because it more often sings.
    * D is not stationary under the partner's motion; walls and the bird's own
      position are not in the model.
    * Complex is offered on the 8x8 meadow only and Resonant on the 4x4 only.
    * There is no store that empties or fills: nothing in a bird runs low or is
      satisfied. Complex adds a belief to a preference; Resonant adds a second,
      inaccurate belief. Neither is a drive.
  """

  alias ActiveInferenceCore.Models
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Meadow, MeadowOffset}
  alias AgentPlane.MeadowHeardObsAdapter, as: Heard
  alias SharedContracts.Blanket

  @pomdp_family_name "Partially Observable Markov Decision Process (POMDP)"

  @p_mine 0.25
  @p_answer 0.5

  # Per offset, in state-index order.
  @complex_parts [:mine, :other]
  @resonant_parts [
    {:mine, false, false},
    {:mine, false, true},
    {:mine, true, false},
    {:mine, true, true},
    {:other, false, false},
    {:other, true, false}
  ]

  @typedoc "A ComplexBird state: the partner's offset and the kind of its song."
  @type complex_state :: {integer(), integer(), :mine | :other}

  @typedoc "A ResonantBird state: offset, kind, `sang` and `due`."
  @type resonant_state :: {integer(), integer(), :mine | :other, boolean(), boolean()}

  @doc """
  Build a ComplexBird bundle. Required: `:width`, `:height`, `:preferred_token`.

  Optional: `:d_max` (the meadow's hearing cut-off), `:preference_strength`
  (0.0 to 4.0, default 4.0), `:policy_depth` (default 1), `:horizon`,
  `:softmax_temperature` (default 1.0), `:action_selection`, `:rng_seed`,
  `:inference_path`.
  """
  @spec complex(keyword()) :: map()
  def complex(opts) do
    cfg = config(opts, 1)
    # ConvergentBird on the same meadow: its B, C and D are reused as they are,
    # and its A is the `:mine` half of this bird's A.
    base = MeadowOffset.build(base_opts(opts))
    cells = Enum.map(base.dims.offsets, &MeadowOffset.cell(&1, cfg.d_max))
    states = states(:complex, cfg.width, cfg.height)
    :ok = check_budget!(base.actions, cfg, length(states))

    floor = cfg.leak / Heard.n_obs()

    a =
      for {row, outcome} <- Enum.zip(base.a, Heard.outcomes()) do
        row
        |> Enum.zip(cells)
        |> Enum.flat_map(fn {p_mine, cell} ->
          [p_mine, (1.0 - cfg.leak) * heard_other(outcome, cell, cfg) + floor]
        end)
      end

    lifted = Map.new(Enum.uniq(Map.values(base.b)), &{&1, lift_kind(&1)})

    bundle(cfg, :complex, states, %{
      a: a,
      b: Map.new(base.b, fn {action, matrix} -> {action, Map.fetch!(lifted, matrix)} end),
      c: base.c,
      d: Enum.flat_map(base.d, &[&1 * @p_mine, &1 * (1.0 - @p_mine)]),
      actions: base.actions
    })
  end

  @doc """
  Build a ResonantBird bundle. Options as `complex/1`, with `:policy_depth`
  defaulting to 2, plus two that exist for the experiment's control arms:

    * `:p_answer` (default #{@p_answer}) — the probability that the partner
      sings next when `due` holds. Set to 1/6 it is the rate that applies
      anyway, and singing is then the same as staying put.
    * `:answer_needs_song` (default `true`) — whether `due` requires that the
      partner sang in the tick that just ended.
  """
  @spec resonant(keyword()) :: map()
  def resonant(opts) do
    cfg = config(opts, 2)
    states = states(:resonant, cfg.width, cfg.height)
    actions = MeadowOffset.actions(cfg.preferred)
    :ok = check_budget!(actions, cfg, length(states))

    index = states |> Enum.with_index() |> Map.new()
    floor = cfg.leak / Heard.n_obs()

    cells =
      Enum.map(states, fn {dx, dy, kind, sang, _due} ->
        {MeadowOffset.cell({dx, dy}, cfg.d_max), kind, sang}
      end)

    a =
      for outcome <- Heard.outcomes() do
        Enum.map(cells, fn {cell, kind, sang} ->
          (1.0 - cfg.leak) * heard_resonant(outcome, cell, kind, sang, cfg) + floor
        end)
      end

    b =
      Map.new(actions, fn action ->
        columns = Enum.map(states, &resonant_column(&1, action, index, cfg))

        {action,
         for(next <- 0..(length(states) - 1), do: Enum.map(columns, &Map.get(&1, next, 0.0)))}
      end)

    offsets = MeadowOffset.offset_states(cfg.width, cfg.height)

    d =
      offsets
      |> MeadowOffset.prior(cfg.width, cfg.height)
      |> Enum.flat_map(fn p -> [p * @p_mine, 0.0, 0.0, 0.0, p * (1.0 - @p_mine), 0.0] end)

    bundle(cfg, :resonant, states, %{
      a: a,
      b: b,
      c: MeadowOffset.preferences(cfg.preferred, cfg.strength),
      d: d,
      actions: actions
    })
  end

  @doc """
  Every state of a `tier` (`:complex` or `:resonant`) on a `width` x `height`
  meadow, in state-index order: the offsets of
  `AgentPlane.BundleBuilder.MeadowOffset.offset_states/2`, and for each offset
  `:mine` then `:other` (Complex), or `:mine` with (`sang`, `due`) = (no, no),
  (no, yes), (yes, no), (yes, yes), then `:other` with `sang` = no, yes
  (Resonant).
  """
  @spec states(:complex | :resonant, pos_integer(), pos_integer()) ::
          [complex_state()] | [resonant_state()]
  def states(:complex, width, height) do
    for {dx, dy} <- MeadowOffset.offset_states(width, height),
        kind <- @complex_parts,
        do: {dx, dy, kind}
  end

  def states(:resonant, width, height) do
    for {dx, dy} <- MeadowOffset.offset_states(width, height),
        {kind, sang, due} <- @resonant_parts,
        do: {dx, dy, kind, sang, due}
  end

  @doc """
  What a belief over a bundle's states says about the partner:
  `%{mine: p, sang: p, due: p}` = P(partner sings the preferred song),
  P(partner sang last tick) and P(the raised singing rate applies next tick).
  `sang` and `due` are `nil` for a ComplexBird, whose state has neither.
  """
  @spec marginals(map(), [float()]) :: %{mine: float(), sang: float() | nil, due: float() | nil}
  def marginals(%{dims: %{states: states}}, belief) when length(states) == length(belief) do
    pairs = Enum.zip(states, belief)

    mass = fn pick ->
      Enum.reduce(pairs, 0.0, fn {s, p}, acc -> if pick.(s), do: acc + p, else: acc end)
    end

    case hd(states) do
      {_, _, _} ->
        %{mine: mass.(&(elem(&1, 2) == :mine)), sang: nil, due: nil}

      {_, _, _, _, _} ->
        %{
          mine: mass.(&(elem(&1, 2) == :mine)),
          sang: mass.(&elem(&1, 3)),
          due: mass.(&elem(&1, 4))
        }
    end
  end

  # -- Options -----------------------------------------------------------------

  defp config(opts, default_depth) do
    constants = MeadowOffset.constants()
    preferred = Keyword.fetch!(opts, :preferred_token)

    unless preferred in Blanket.meadow_song_tokens() do
      raise ArgumentError, "Meadow bundle: preferred_token #{inspect(preferred)} not in alphabet"
    end

    p_answer = Keyword.get(opts, :p_answer, @p_answer)

    unless is_number(p_answer) and p_answer > 0 and p_answer < 1 do
      raise ArgumentError, "Meadow bundle: p_answer must be in (0, 1), got #{inspect(p_answer)}"
    end

    needs_song = Keyword.get(opts, :answer_needs_song, true)

    unless is_boolean(needs_song) do
      raise ArgumentError,
            "Meadow bundle: answer_needs_song must be a boolean, got #{inspect(needs_song)}"
    end

    depth = Keyword.get(opts, :policy_depth, default_depth)

    %{
      width: Keyword.fetch!(opts, :width),
      height: Keyword.fetch!(opts, :height),
      preferred: preferred,
      others: Blanket.meadow_song_tokens() -- [preferred],
      d_max: Keyword.get(opts, :d_max, constants.default_d_max),
      strength: opts |> Keyword.get(:preference_strength, 4.0) |> max(0.0) |> min(4.0),
      depth: depth,
      horizon: Keyword.get(opts, :horizon, depth),
      p_sing: constants.p_sing,
      leak: constants.leak,
      p_answer: p_answer * 1.0,
      needs_song: needs_song,
      opts: opts
    }
  end

  # The ConvergentBird this ComplexBird extends: same meadow, song and preference.
  defp base_opts(opts) do
    opts
    |> Keyword.take([:width, :height, :preferred_token, :d_max, :preference_strength])
    |> Keyword.put(:policy_depth, 1)
  end

  # Issue #91: bound the whole planning workload before building A and B.
  defp check_budget!(actions, cfg, n_states),
    do: BundleBuilder.check_model_budget!(actions, cfg.depth, cfg.horizon, n_states)

  defp bundle(cfg, tier, states, model) do
    pomdp = Models.fetch(@pomdp_family_name)
    opts = cfg.opts

    meta =
      case tier do
        :complex -> %{}
        :resonant -> %{p_answer: cfg.p_answer, answer_needs_song: cfg.needs_song}
      end

    Map.merge(model, %{
      e: nil,
      policies: Meadow.enumerate_policies(model.actions, cfg.depth),
      horizon: cfg.horizon,
      dims: %{
        n_states: length(states),
        n_obs: Heard.n_obs(),
        width: cfg.width,
        height: cfg.height,
        tier: tier,
        # Tuples of three or five, never pairs: a list of pairs in a bundle is
        # taken for a keyword list when Jido merges an action's result.
        states: states
      },
      obs_adapter: Heard,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: Keyword.get(opts, :softmax_temperature, 1.0),
      action_selection: Keyword.get(opts, :action_selection, :sample),
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      inference_path: BundleBuilder.inference_path(opts),
      bundle_id:
        "meadow-bundle-" <> Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false),
      spec_id: nil,
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source,
      meadow_meta:
        Map.merge(meta, %{tier: tier, preferred_token: cfg.preferred, d_max: cfg.d_max})
    })
  end

  # -- ComplexBird -------------------------------------------------------------

  # P(heard | offset, kind = other) before the leak.
  defp heard_other({:silence, _, _}, {:silence, _}, _cfg), do: 1.0
  defp heard_other(_heard, {:silence, _}, _cfg), do: 0.0
  defp heard_other({:silence, _, _}, _cell, cfg), do: 1.0 - cfg.p_sing

  defp heard_other({amp, token, bearing}, {amp, bearing}, cfg) do
    if token in cfg.others, do: cfg.p_sing / length(cfg.others), else: 0.0
  end

  defp heard_other(_heard, _cell, _cfg), do: 0.0

  # B over (offset, kind) from B over offsets: kind never changes. State index
  # = 2 x offset index + kind index, so each offset row becomes two rows.
  defp lift_kind(matrix) do
    Enum.flat_map(matrix, fn row ->
      [
        Enum.flat_map(row, &[&1, 0.0]),
        Enum.flat_map(row, &[0.0, &1])
      ]
    end)
  end

  # -- ResonantBird ------------------------------------------------------------

  # P(heard | offset, kind, sang) before the leak: the partner is heard exactly
  # when it sang and is in earshot.
  defp heard_resonant({:silence, _, _}, {:silence, _}, _kind, _sang, _cfg), do: 1.0
  defp heard_resonant({:silence, _, _}, _cell, _kind, false, _cfg), do: 1.0
  defp heard_resonant(_heard, {:silence, _}, _kind, _sang, _cfg), do: 0.0
  defp heard_resonant(_heard, _cell, _kind, false, _cfg), do: 0.0

  defp heard_resonant({amp, token, bearing}, {amp, bearing}, :mine, true, cfg),
    do: if(token == cfg.preferred, do: 1.0, else: 0.0)

  defp heard_resonant({amp, token, bearing}, {amp, bearing}, :other, true, cfg),
    do: if(token in cfg.others, do: 1.0 / length(cfg.others), else: 0.0)

  defp heard_resonant(_heard, _cell, _kind, _sang, _cfg), do: 0.0

  # One column of B: %{next state index => probability} from `state` under `action`.
  defp resonant_column({dx, dy, kind, sang, due}, action, index, cfg) do
    sings? = action == :"sing_#{cfg.preferred}"
    due_next = kind == :mine and sings? and (sang or not cfg.needs_song)
    rate = if due, do: cfg.p_answer, else: cfg.p_sing
    quiet = (1.0 - rate) / 5

    {dx, dy}
    |> MeadowOffset.own_step(action, cfg.width, cfg.height)
    |> Enum.reduce(%{}, fn {{mx, my} = middle, p}, acc ->
      moved =
        for {tx, ty} <- MeadowOffset.partner_targets(middle, cfg.width, cfg.height),
            do: {{tx, ty, kind, false, due_next}, p * quiet}

      [{{mx, my, kind, true, due_next}, p * rate}, {{mx, my, kind, false, due_next}, p * quiet}]
      |> Kernel.++(moved)
      |> Enum.reduce(acc, fn {next, q}, acc2 ->
        Map.update(acc2, Map.fetch!(index, next), q, &(&1 + q))
      end)
    end)
  end
end
