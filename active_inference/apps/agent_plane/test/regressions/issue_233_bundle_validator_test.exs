defmodule AgentPlane.Regressions.Issue233Test do
  @moduledoc "#233: BundleValidator accepted partial/invalid dims, policies, E, C and absent keys."
  use ExUnit.Case, async: true

  alias AgentPlane.{ActiveInferenceAgent, BundleValidator}
  alias SharedContracts.Blanket

  @moduletag issue: [233]

  defp good do
    %{
      a: [[0.9, 0.2], [0.1, 0.8]],
      b: %{go: [[0.0, 1.0], [1.0, 0.0]], stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -1.0],
      d: [1.0, 0.0],
      e: nil,
      actions: [:go, :stay],
      policies: [[:go], [:stay]],
      horizon: 1,
      dims: %{n_obs: 2, n_states: 2}
    }
  end

  test "the good bundle validates and is runnable" do
    assert :ok = BundleValidator.validate(good())
    assert :ok = BundleValidator.validate_runnable(good())
  end

  bad_cases = [
    {"partial dims (n_obs only, wrong)", %{dims: %{n_obs: 3}}},
    {"n_states-only dims, wrong", %{dims: %{n_states: 5}}},
    {"string-keyed dims", %{dims: %{"n_obs" => 2, "n_states" => 2}}},
    {"dims not a map", %{dims: [2, 2]}},
    {"flat policies", %{policies: [:go, :stay]}},
    {"nested empty policy", %{policies: [[[]], [:stay]]}},
    {"E as a map", %{e: %{a: 1}}},
    {"E with non-numbers", %{e: ["a", "b"]}},
    {"horizon junk atom", %{horizon: :junk}},
    {"horizon string", %{horizon: "3"}},
    {"horizon nil", %{horizon: nil}},
    {"horizon zero", %{horizon: 0}},
    {"policy_depth not an integer", %{policy_depth: 1.5}},
    {"ragged C rows", %{c: [[0.0, 1.0], 1.0]}},
    {"string C rows", %{c: [["a", "b"], ["c", "d"]]}},
    {"C length vs dims", %{c: [0.0, 1.0, 2.0], dims: %{n_obs: 3, n_states: 2}}}
  ]

  for {name, patch} <- bad_cases do
    test "rejects (never raises): #{name}" do
      bundle = Map.merge(good(), unquote(Macro.escape(patch)))
      assert {:error, %Jido.Error.ValidationError{}} = BundleValidator.validate(bundle)
    end
  end

  test "validate_runnable rejects absent required keys" do
    for key <- [:a, :b, :c, :d, :policies, :horizon] do
      assert {:error, %Jido.Error.ValidationError{} = e} =
               BundleValidator.validate_runnable(Map.delete(good(), key))

      assert e.message =~ to_string(key)
    end
  end

  test "ActiveInferenceAgent.fresh refuses an unrunnable bundle with the validation error (no MatchError)" do
    assert_raise Jido.Error.ValidationError, fn ->
      ActiveInferenceAgent.fresh("x", Map.delete(good(), :policies), Blanket.maze_default())
    end
  end
end
