defmodule AgentPlane.Regressions.Issue2911Test do
  @moduledoc """
  #29 item 11: equation-span provenance was ambient (process dictionary). A `choose_action` for
  bundle B nested in agent A's context emitted spans tagged with A's bundle/spec. The bundle-
  derived provenance now travels WITH the call (span metadata) and wins over the ambient value.
  """
  use ExUnit.Case, async: false

  alias ActiveInferenceCore.DiscreteTime, as: DT
  alias AgentPlane.Telemetry.Context

  @moduletag issue: [29]

  setup do
    parent = self()
    id = "i29-11-#{System.unique_integer([:positive])}"

    :telemetry.attach(
      id,
      [:active_inference_core, :discrete_time, :call, :stop],
      fn _e, _m, meta, _ -> send(parent, {:span, meta}) end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
    :ok
  end

  defp bundle(id) do
    %{
      a: [[0.9, 0.2], [0.1, 0.8]],
      b: %{stay: [[1.0, 0.0], [0.0, 1.0]]},
      c: [0.0, -1.0],
      d: [0.5, 0.5],
      e: nil,
      policies: [[:stay]],
      horizon: 1,
      action_selection: :argmax,
      bundle_id: id,
      spec_id: "spec-#{id}",
      family_id: "fam-#{id}",
      verification_status: :verified_against_source
    }
  end

  defp drain(acc \\ []) do
    receive do
      {:span, m} -> drain([m | acc])
    after
      50 -> Enum.reverse(acc)
    end
  end

  test "spans carry the call's own bundle provenance even inside another agent's context" do
    b = bundle("B")

    Context.with_agent_context(%{agent_id: "agent-A", bundle_id: "A", spec_id: "spec-A"}, fn ->
      DT.choose_action(b, DT.fresh_beliefs(b), [[1.0, 0.0]], 0)
    end)

    spans = drain()
    assert length(spans) > 3

    inner =
      Enum.filter(
        spans,
        &(&1.fn in [:sweep_state_beliefs, :variational_free_energy, :expected_free_energy])
      )

    assert inner != []

    for s <- spans do
      assert s.provenance.bundle_id == "B"
      assert s.provenance.spec_id == "spec-B"
    end
  end
end
