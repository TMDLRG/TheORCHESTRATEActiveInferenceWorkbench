defmodule AgentPlane.Regressions.Issue15ValidationTest do
  @moduledoc """
  #15 (CueTask used the 64-wide maze adapter and silently lost every cue
  observation) plus the bundle-contract items from #18 / #28 §3 / §6 / #49:
  structural problems must surface as a clear validation error, not as a
  BadMapError, a truncated dot product or an ArithmeticError deep in planning.
  """
  use ExUnit.Case, async: true

  alias AgentPlane.Actions.Perceive
  alias AgentPlane.BundleBuilder
  alias AgentPlane.BundleBuilder.{Birdsong, CueTask, Meadow}
  alias AgentPlane.BundleValidator
  alias ActiveInferenceCore.DiscreteTime, as: DT

  @moduletag issue: [15, 18, 28]

  describe "#15 CueTask perceives its own observations" do
    test "a cue observation moves the posterior through the real action path" do
      bundle = CueTask.build()
      assert bundle.obs_adapter == AgentPlane.CueTaskObsAdapter
      assert bundle.obs_adapter.n_obs() == bundle.dims.n_obs

      # Realistic sequence: the agent was at the centre (D) and executed
      # :go_cue, so the predictive prior B[:go_cue]·q puts its mass on the cue
      # states, where the cue observation is actually emitted.
      state = %{
        bundle: bundle,
        beliefs: DT.fresh_beliefs(bundle),
        obs_history: [[1.0, 0.0, 0.0, 0.0, 0.0]],
        marginal_state_belief: bundle.d,
        last_action: :go_cue,
        t: 1
      }

      packet = %{channels: %{outcome: :cue_l}}
      {:ok, out} = Perceive.run(%{observation: packet, n_iters: 20}, %{state: state})

      left = CueTask.left_context_states()
      [s0 | _] = out.beliefs[0]
      assert length(out.obs_history |> hd()) == 5
      assert Enum.sum(for i <- left, do: Enum.at(s0, i)) > 0.9, "cue_l did not move P(ctx=l)"
    end

    test "a mismatched adapter raises instead of truncating" do
      bundle = CueTask.build() |> Map.delete(:obs_adapter)

      state = %{
        bundle: bundle,
        beliefs: DT.fresh_beliefs(bundle),
        obs_history: [],
        marginal_state_belief: [],
        last_action: nil,
        t: 0
      }

      packet = %SharedContracts.ObservationPacket{
        t: 0,
        channels: %{
          wall_north: :wall,
          wall_east: :open,
          wall_south: :wall,
          wall_west: :wall,
          goal_cue: :east,
          tile: :start,
          wall_hit: :clear
        },
        world_run_id: "w",
        terminal?: false
      }

      assert_raise ArgumentError, ~r/does not match its model/, fn ->
        Perceive.run(%{observation: packet, n_iters: 1}, %{state: state})
      end
    end
  end

  describe "every shipped builder produces a valid bundle" do
    test "for_maze / birdsong / cue_task / meadow tiers" do
      maze =
        BundleBuilder.for_maze(
          width: 3,
          height: 3,
          start_idx: 0,
          goal_idx: 8,
          walls: [],
          blanket: %{action_vocabulary: [:move_north, :move_south, :move_east, :move_west]}
        )

      for b <- [
            maze,
            Birdsong.build(policy_depth: 1),
            CueTask.build(),
            Meadow.simple(width: 4, height: 4, preferred_token: :t1),
            Meadow.complex_position(width: 4, height: 4, preferred_token: :t1, policy_depth: 1)
          ] do
        assert :ok = BundleValidator.validate(b)
      end
    end
  end

  describe "BundleValidator rejects structural errors with a reason" do
    defp base do
      %{
        a: [[0.9, 0.1], [0.1, 0.9]],
        b: %{go: [[0.9, 0.1], [0.1, 0.9]], stay: [[1.0, 0.0], [0.0, 1.0]]},
        c: [0.0, 1.0],
        d: [0.5, 0.5],
        e: nil,
        policies: [[:go], [:stay]],
        dims: %{n_states: 2, n_obs: 2}
      }
    end

    defp reasons(bundle) do
      {:error, e} = BundleValidator.validate(bundle)
      e.details.reasons |> Enum.join(" | ")
    end

    test "baseline is valid" do
      assert :ok = BundleValidator.validate(base())
    end

    test "C of the wrong length (#28 §3)" do
      assert reasons(%{base() | c: [0.0]}) =~ "C has 1 entries, expected n_obs=2"
      assert reasons(%{base() | c: []}) =~ "C must not be empty"
    end

    test "E of the wrong length (#28 §3, §6)" do
      assert reasons(%{base() | e: [1.0, 0.0, 0.0]}) =~
               "E (habit prior) has 3 entries but there are 2 policies"
    end

    test "empty action vocabulary => no policies (#28 §6)" do
      assert reasons(%{base() | policies: []}) =~ "policies must not be empty"
    end

    test "policy action without a B matrix" do
      assert reasons(%{base() | policies: [[:fly]]}) =~ "without a B matrix"
    end

    test "D of the wrong length" do
      assert reasons(%{base() | d: [1.0]}) =~ "D has 1 entries, expected n_states=2"
    end

    test "non-square B" do
      assert reasons(%{
               base()
               | b: %{go: [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0]], stay: base().b.stay}
             }) =~ "B[:go] must be 2x2"
    end

    test "garbage matrix cells (#18: the \"not-a-matrix\" case)" do
      assert reasons(%{base() | b: %{go: ["not-a-matrix"], stay: base().b.stay}}) =~
               "B[:go] must be a rectangular numeric matrix"

      assert reasons(%{base() | a: ["x"]}) =~ "A must be a non-empty rectangular"
    end

    test "dims disagree with A" do
      assert reasons(%{base() | dims: %{n_states: 2, n_obs: 5}}) =~
               "dims.n_obs=5 but A has 2 rows"
    end

    test "adapter width disagrees with A" do
      assert reasons(Map.put(base(), :obs_adapter, AgentPlane.ObsAdapter)) =~
               "emits 640 observations but A has 2 rows"
    end

    test "ActiveInferenceAgent.fresh/4 refuses an invalid bundle with a clear error" do
      bad = %{base() | b: %{go: ["not-a-matrix"], stay: base().b.stay}}

      assert_raise Jido.Error.ValidationError, ~r/invalid bundle/, fn ->
        AgentPlane.ActiveInferenceAgent.fresh("agent-bad", bad, %{})
      end
    end
  end
end
