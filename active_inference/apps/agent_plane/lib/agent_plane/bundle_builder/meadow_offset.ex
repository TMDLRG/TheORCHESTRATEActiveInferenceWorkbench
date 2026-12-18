defmodule AgentPlane.BundleBuilder.MeadowOffset do
  @moduledoc """
  The ConvergentBird whose hidden state is where its partner is: direction AND
  distance. Built through `AgentPlane.BundleBuilder.Meadow.convergent_offset/1`.

  Design, review and experiment: `docs/decisions/bird-meadow-approach.md`.

  ## Model

    * **State** — the partner's offset `(dx, dy) = partner - self`, never
      `(0, 0)`; `+y` is south. 224 states on an 8x8 meadow.
    * **Observation** — what is heard (`AgentPlane.MeadowHeardObsAdapter`).
    * **A** — amplitude and bearing follow the world's `HearingModel` rules. An
      audible partner is heard singing the preferred song with probability
      `p_sing`, otherwise silence. A 0.01 uniform leak keeps every outcome
      possible, so another song has the same likelihood in every state.
    * **Actions** — `:stay`, four moves, and the one song the bird prefers.
    * **B** — the bird's own move shifts the offset (success 0.97), then the
      partner steps in each direction with probability `q`. Steps off the grid
      or onto the other bird are blocked.
    * **D** — the offsets of two distinct birds placed uniformly at random.
    * **C** — log-preference 4 / 3 / 1 on the preferred song loud / medium / soft.

  `p_sing = q = 1/6` models the partner as choosing uniformly among its six
  actions.

  ## What it gets wrong

  D is not stationary under the partner's motion; a partner that sang did not in
  fact move that tick; the bird knows the grid's size but neither its walls nor
  its own position; there is exactly one partner; planning is one step deep.
  Singing changes nothing in the bird's model, so it is exactly as likely as
  `:stay`.
  """

  alias ActiveInferenceCore.Math, as: M
  alias ActiveInferenceCore.Models
  alias AgentPlane.BundleBuilder.Meadow
  alias AgentPlane.MeadowHeardObsAdapter, as: Heard
  alias SharedContracts.Blanket

  @pomdp_family_name "Partially Observable Markov Decision Process (POMDP)"

  @p_sing 1 / 6
  @p_partner_step 1 / 6
  @p_own_move 0.97
  @leak 0.01
  # The world's hearing cut-off (`HearingModel.default_d_max/0`). agent_plane has no
  # compile-time dependency on world_plane, so a test pins the two together.
  @default_d_max 5
  @moves %{move_north: {0, -1}, move_south: {0, 1}, move_east: {1, 0}, move_west: {-1, 0}}

  @typedoc "The partner's position relative to the bird: `{dx, dy}`."
  @type offset :: {integer(), integer()}

  @doc """
  Build the bundle. Required: `:width`, `:height`, `:preferred_token`.

  Optional: `:d_max` (the meadow's hearing cut-off, default #{@default_d_max}),
  `:preference_strength` (0.0 to 4.0, default 4.0), `:policy_depth` (default 1),
  `:horizon`, `:softmax_temperature` (default 1.0), `:action_selection`,
  `:rng_seed`, `:inference_path`.
  """
  @spec build(keyword()) :: map()
  def build(opts) do
    width = Keyword.fetch!(opts, :width)
    height = Keyword.fetch!(opts, :height)
    preferred = Keyword.fetch!(opts, :preferred_token)

    unless preferred in Blanket.meadow_song_tokens() do
      raise ArgumentError, "Meadow bundle: preferred_token #{inspect(preferred)} not in alphabet"
    end

    d_max = Keyword.get(opts, :d_max, @default_d_max)
    strength = opts |> Keyword.get(:preference_strength, 4.0) |> max(0.0) |> min(4.0)
    depth = Keyword.get(opts, :policy_depth, 1)

    states = offset_states(width, height)
    actions = actions(preferred)
    # Issue #91: bound the whole planning workload before building A and B.
    :ok =
      AgentPlane.BundleBuilder.check_model_budget!(
        actions,
        depth,
        Keyword.get(opts, :horizon, depth),
        length(states)
      )

    # Singing and staying leave the offset alone, so they share one matrix.
    unmoved = transition(states, width, height, :stay)

    b =
      Map.new(actions, fn action ->
        matrix =
          if Map.has_key?(@moves, action),
            do: transition(states, width, height, action),
            else: unmoved

        {action, matrix}
      end)

    pomdp = Models.fetch(@pomdp_family_name)

    %{
      a: likelihood(states, preferred, d_max),
      b: b,
      c: preferences(preferred, strength),
      d: prior(states, width, height),
      e: nil,
      actions: actions,
      policies: Meadow.enumerate_policies(actions, depth),
      horizon: Keyword.get(opts, :horizon, depth),
      dims: %{
        n_states: length(states),
        n_obs: Heard.n_obs(),
        width: width,
        height: height,
        tier: :convergent,
        offsets: states
      },
      obs_adapter: Heard,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: Keyword.get(opts, :softmax_temperature, 1.0),
      action_selection: Keyword.get(opts, :action_selection, :sample),
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      inference_path: AgentPlane.BundleBuilder.inference_path(opts),
      bundle_id:
        "meadow-bundle-" <> Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false),
      spec_id: nil,
      family_id: @pomdp_family_name,
      primary_equation_ids: pomdp.source_basis,
      verification_status: :verified_against_source,
      meadow_meta: %{tier: :convergent, preferred_token: preferred, d_max: d_max}
    }
  end

  @doc "Every partner offset on a `width` x `height` grid, in state-index order."
  @spec offset_states(pos_integer(), pos_integer()) :: [offset()]
  def offset_states(width, height) do
    for dy <- (1 - height)..(height - 1),
        dx <- (1 - width)..(width - 1),
        {dx, dy} != {0, 0},
        do: {dx, dy}
  end

  @doc "The action vocabulary of a bird whose song is `preferred`."
  @spec actions(atom()) :: [atom()]
  def actions(preferred),
    do: [:stay, :move_north, :move_south, :move_east, :move_west, :"sing_#{preferred}"]

  @doc """
  The model's fixed numbers, for the builders that extend it
  (`AgentPlane.BundleBuilder.MeadowSong`): `:p_sing`, `:p_partner_step`,
  `:p_own_move`, `:leak` and `:default_d_max`.
  """
  @spec constants() :: %{atom() => number()}
  def constants do
    %{
      p_sing: @p_sing,
      p_partner_step: @p_partner_step,
      p_own_move: @p_own_move,
      leak: @leak,
      default_d_max: @default_d_max
    }
  end

  @doc """
  What a partner at `offset` sounds like when it sings: `{amplitude, bearing}`
  by the world's `HearingModel` rules. The amplitude is `:silence` when it is
  out of earshot.
  """
  @spec cell(offset(), pos_integer()) :: {atom(), atom()}
  def cell({dx, dy} = offset, d_max) do
    amp = Meadow.bin_amp(max(0.0, 1.0 - (abs(dx) + abs(dy)) / d_max))
    {amp, Meadow.bearing_of(offset, {0, 0})}
  end

  # A[o][s]: each column is (1 - leak) x the physics + leak x uniform, so sums to 1.
  defp likelihood(states, preferred, d_max) do
    cells = Enum.map(states, &cell(&1, d_max))

    floor = @leak / Heard.n_obs()

    for outcome <- Heard.outcomes() do
      Enum.map(cells, fn cell ->
        (1.0 - @leak) * physics(outcome, cell, preferred) + floor
      end)
    end
  end

  # P(heard | offset) before the leak. An inaudible partner means silence.
  defp physics({:silence, _, _}, {:silence, _}, _preferred), do: 1.0
  defp physics(_heard, {:silence, _}, _preferred), do: 0.0
  defp physics({:silence, _, _}, _cell, _preferred), do: 1.0 - @p_sing
  defp physics({amp, token, bearing}, {amp, bearing}, token), do: @p_sing
  defp physics(_heard, _cell, _preferred), do: 0.0

  @doc """
  C: log-preference 4 / 3 / 1 (at `strength` 4) on the preferred song heard loud
  / medium / soft, 0 on every other outcome, as a log-softmax over the 49
  outcomes of `AgentPlane.MeadowHeardObsAdapter`.
  """
  @spec preferences(atom(), float()) :: [float()]
  def preferences(preferred, strength) do
    Heard.outcomes()
    |> Enum.map(fn
      {:loud, ^preferred, _} -> strength
      {:medium, ^preferred, _} -> strength * 0.75
      {:soft, ^preferred, _} -> strength * 0.25
      _ -> 0.0
    end)
    |> M.softmax()
    |> Enum.map(&:math.log(max(&1, 1.0e-16)))
  end

  # B[s_next][s] for one action.
  defp transition(states, width, height, action) do
    columns =
      Enum.map(states, fn s ->
        s
        |> own_step(action, width, height)
        |> Enum.reduce(%{}, fn {middle, p}, acc ->
          middle
          |> partner_step(width, height)
          |> Enum.reduce(acc, fn {next, q}, acc2 ->
            Map.update(acc2, next, p * q, &(&1 + p * q))
          end)
        end)
      end)

    for next <- states, do: Enum.map(columns, &Map.get(&1, next, 0.0))
  end

  @doc """
  Where the partner's offset goes when the bird takes `action`, as
  `[{offset, probability}]`: the bird moving one way shifts the offset the other
  way (success #{@p_own_move}); a blocked move, `:stay` and singing leave it.
  """
  @spec own_step(offset(), atom(), pos_integer(), pos_integer()) :: [{offset(), float()}]
  def own_step({dx, dy} = s, action, width, height) do
    with {:ok, {mx, my}} <- Map.fetch(@moves, action),
         target = {dx - mx, dy - my},
         true <- on_grid?(target, width, height) do
      [{target, @p_own_move}, {s, 1.0 - @p_own_move}]
    else
      _ -> [{s, 1.0}]
    end
  end

  defp partner_step(s, width, height) do
    moved = for target <- partner_targets(s, width, height), do: {target, @p_partner_step}
    [{s, 1.0 - 4 * @p_partner_step} | moved]
  end

  @doc """
  The four offsets a partner's step can lead to, one per direction, in a fixed
  order. A step off the grid or onto the bird is blocked and leaves the offset.
  """
  @spec partner_targets(offset(), pos_integer(), pos_integer()) :: [offset()]
  def partner_targets({dx, dy} = s, width, height) do
    for {_action, {mx, my}} <- @moves do
      target = {dx + mx, dy + my}
      if on_grid?(target, width, height), do: target, else: s
    end
  end

  defp on_grid?({dx, dy}, width, height),
    do: {dx, dy} != {0, 0} and abs(dx) < width and abs(dy) < height

  @doc """
  D: the offsets of two distinct birds placed uniformly at random, in the order
  of `states`.
  """
  @spec prior([offset()], pos_integer(), pos_integer()) :: [float()]
  def prior(states, width, height) do
    states
    |> Enum.map(fn {dx, dy} -> (width - abs(dx)) * (height - abs(dy)) * 1.0 end)
    |> M.normalise()
  end
end
