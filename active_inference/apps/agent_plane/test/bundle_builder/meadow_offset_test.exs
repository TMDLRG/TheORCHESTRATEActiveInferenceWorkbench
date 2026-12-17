defmodule AgentPlane.BundleBuilder.MeadowOffsetTest do
  @moduledoc """
  Structure of the offset ConvergentBird: shapes, distributions, agreement with
  the world's hearing physics, and what its actions can and cannot do.
  """
  use ExUnit.Case, async: true

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.{ActiveInferenceAgent, BundleValidator}
  alias AgentPlane.BundleBuilder.{Meadow, MeadowOffset}
  alias AgentPlane.MeadowHeardObsAdapter, as: Heard
  alias AgentPlane.Actions.{Perceive, Plan}
  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorldPlane.Worlds.BirdMeadow.HearingModel

  @blanket Blanket.meadow_default()

  defp bird(opts \\ []),
    do: Meadow.convergent_offset(Keyword.merge([width: 4, height: 4, preferred_token: :t1], opts))

  test "shapes, distributions and a runnable bundle" do
    bundle = bird()
    n = 7 * 7 - 1

    assert bundle.dims.n_states == n
    assert bundle.dims.n_obs == 49
    assert length(bundle.a) == 49
    assert length(hd(bundle.a)) == n

    for column <- M.transpose(bundle.a), do: assert_in_delta(Enum.sum(column), 1.0, 1.0e-9)

    for {_action, matrix} <- bundle.b do
      assert length(matrix) == n

      for column <- M.transpose(matrix), do: assert_in_delta(Enum.sum(column), 1.0, 1.0e-9)
    end

    assert_in_delta Enum.sum(bundle.d), 1.0, 1.0e-9
    assert_in_delta bundle.c |> Enum.map(&:math.exp/1) |> Enum.sum(), 1.0, 1.0e-9
    assert BundleValidator.validate_runnable(bundle) == :ok
    assert length(MeadowOffset.offset_states(8, 8)) == 224
  end

  test "a bird has one song, and singing it moves nothing" do
    bundle = bird(preferred_token: :t3)

    assert bundle.actions == [:stay, :move_north, :move_south, :move_east, :move_west, :sing_t3]
    assert bundle.b.sing_t3 == bundle.b.stay
  end

  test "moving toward the partner brings it closer in the model" do
    bundle = bird()
    offsets = bundle.dims.offsets
    from = Enum.find_index(offsets, &(&1 == {2, 0}))

    column = Enum.map(bundle.b.move_east, &Enum.at(&1, from))
    {_p, most_likely} = column |> Enum.zip(offsets) |> Enum.max_by(&elem(&1, 0))

    assert most_likely == {1, 0}
  end

  test "preference_strength 0.0 gives a flat C" do
    assert bird(preference_strength: 0.0).c |> Enum.uniq() |> length() == 1
  end

  test "A hears what the world would let the bird hear, at both meadow hearing radii" do
    assert bird().meadow_meta.d_max == HearingModel.default_d_max()

    for d_max <- [5, 7] do
      bundle = bird(width: 8, height: 8, d_max: d_max)

      for {{dx, dy} = offset, i} <- Enum.with_index(bundle.dims.offsets) do
        d = abs(dx) + abs(dy)
        amp = HearingModel.bin_amp(HearingModel.attenuate(d, d_max))
        bearing = HearingModel.bearing_of(offset, {0, 0})

        column = Enum.map(bundle.a, &Enum.at(&1, i))
        {_p, heard} = column |> Enum.zip(Heard.outcomes()) |> Enum.max_by(&elem(&1, 0))

        # An audible partner is silent more often than it sings, so look for the
        # song outcome by its probability rather than the column's maximum.
        if amp == :silence do
          assert heard == {:silence, :none, :none}
        else
          assert Enum.at(column, Heard.obs_index(amp, :t1, bearing)) > 0.1,
                 "offset #{inspect(offset)} d_max #{d_max}"
        end
      end
    end
  end

  # Policy posterior by first action, after hearing its song from the east.
  defp movement_posterior(bundle) do
    obs =
      ObservationPacket.new(%{
        t: 0,
        channels: %{
          wall_sig: :open,
          hearing_amp: :medium,
          hearing_token: :t1,
          hearing_bearing: :east,
          self_sang_token: :none
        },
        world_run_id: "offset-clones",
        terminal?: false,
        blanket: @blanket
      })

    agent = ActiveInferenceAgent.fresh("bird", bundle, @blanket)
    {a1, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {a2, _} = ActiveInferenceAgent.cmd(a1, Plan)

    a2.state.bundle.policies
    |> Enum.zip(a2.state.policy_posterior)
    |> Enum.reduce(%{}, fn {[first | _], p}, acc -> Map.update(acc, first, p, &(&1 + p)) end)
  end

  test "singing and staying are equally likely; clones of them only dilute movement" do
    bundle = bird()
    plain = movement_posterior(bundle)

    assert_in_delta plain.stay, plain.sing_t1, 1.0e-12

    actions = bundle.actions ++ [:clone_a, :clone_b]

    cloned =
      movement_posterior(%{
        bundle
        | actions: actions,
          b: Map.merge(bundle.b, %{clone_a: bundle.b.stay, clone_b: bundle.b.stay}),
          policies: Meadow.enumerate_policies(actions, 1)
      })

    for action <- [:move_north, :move_south, :move_west] do
      assert_in_delta cloned.move_east / cloned[action], plain.move_east / plain[action], 1.0e-9
    end

    assert cloned.move_east < plain.move_east
  end
end
