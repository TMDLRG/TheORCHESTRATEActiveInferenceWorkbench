# Timing protocol of docs/decisions/bird-meadow-complex-resonant.md, section 4.4.
#
#   MIX_ENV=test mix run docs/decisions/evidence/meadow-song/timing.exs
#
# Run on an idle machine. Times the whole tick (Perceive, Plan, Act, as the page
# runs it) of each tier from the section 3 histories only: Complex, one
# observation from a fresh bird; Resonant, silence, `:stay`, then one
# observation. No bird here has a partner. One worker, then 13 at once.
# `TIMING_RESONANT_8X8=1` also times Resonant on the 8x8 meadow (1344 states),
# for the page limit.

alias AgentPlane.ActiveInferenceAgent
alias AgentPlane.Actions.{Act, Perceive, Plan}
alias SharedContracts.{Blanket, ObservationPacket}
alias WorkbenchWeb.MeadowLive.Index, as: Page
alias WorldPlane.Meadows

blanket = Blanket.meadow_default()

packet = fn t, {amp, token, bearing} ->
  ObservationPacket.new(%{
    t: t,
    channels: %{wall_sig: :open, hearing_amp: amp, hearing_token: token, hearing_bearing: bearing, self_sang_token: :none},
    world_run_id: "timing",
    terminal?: false,
    blanket: blanket
  })
end

tick = fn agent, t, heard ->
  {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: packet.(t, heard)}})
  {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)
  {a3, _} = ActiveInferenceAgent.cmd(a2, Act)
  a3
end

silence = {:silence, :none, :none}
song = {:medium, :t1, :east}
big = Meadows.fetch(:bird_meadow_8x8)
small = Meadows.fetch(:bird_meadow_4x4)

cases =
  [
    {"Convergent 8x8 (reference)", %{tier: :convergent, preferred_token: :t1}, big, :fresh, 0},
    {"Complex 8x8", %{tier: :complex, preferred_token: :t1}, big, :fresh, 96_000},
    {"Resonant 4x4", %{tier: :resonant, preferred_token: :t1}, small, :primed, 36_000}
  ] ++
    if System.get_env("TIMING_RESONANT_8X8") == "1",
      do: [{"Resonant 8x8 (not offered)", %{tier: :resonant, preferred_token: :t1}, big, :primed, 0}],
      else: []

IO.puts("#{DateTime.utc_now() |> DateTime.truncate(:second)} UTC, elixir #{System.version()}, otp #{System.otp_release()}, schedulers #{System.schedulers_online()}")

for {name, bird, spec, history, bird_ticks} <- cases do
  bundle =
    if bird.tier == :resonant and spec.id == :bird_meadow_8x8,
      do: AgentPlane.BundleBuilder.Meadow.resonant(width: 8, height: 8, d_max: spec.d_max, preferred_token: :t1),
      else: Page.build_bundle(bird, spec)

  fresh = ActiveInferenceAgent.fresh("bird", bundle, blanket)

  {start, t, heard} =
    case history do
      :fresh ->
        {fresh, 0, song}

      :primed ->
        a = tick.(fresh, 0, silence)
        {%{a | state: %{a.state | last_action: :stay}}, 1, song}
    end

  one = fn heard -> :timer.tc(fn -> tick.(start, t, heard) end) |> elem(0) end
  # One warm-up, then five alone: a song, silence, a song, ...
  one.(heard)
  alone = for i <- 1..5, do: one.(if rem(i, 2) == 1, do: heard, else: silence)

  together =
    1..13
    |> Task.async_stream(fn _ -> for(i <- 1..3, do: one.(if rem(i, 2) == 1, do: heard, else: silence)) end,
      max_concurrency: 13,
      timeout: :infinity
    )
    |> Enum.flat_map(fn {:ok, times} -> times end)

  ms = fn us -> Float.round(us / 1000, 1) end
  mean13 = Enum.sum(together) / length(together)
  median1 = alone |> Enum.sort() |> Enum.at(2)

  projection =
    if bird_ticks > 0,
      do: "; #{bird_ticks} bird-ticks at 13 workers, plus 20%: #{Float.round(bird_ticks * mean13 / 13 * 1.2 / 3.6e9, 2)} h",
      else: ""

  IO.puts(
    "#{name}: #{bundle.dims.n_states} states, #{length(bundle.policies)} plans. One worker: median #{ms.(median1)} ms a tick " <>
      "(#{Enum.map_join(alone, ", ", &"#{ms.(&1)}")}). 13 at once: mean #{ms.(mean13)} ms a tick#{projection}"
  )
end
