defmodule WorldModels.Regressions.Issue29SpecHashTest do
  @moduledoc """
  #29 item 3 — the provenance hash was documented as BLAKE2b-256 but truncated to
  128 bits, and a caller-supplied `hash:` was trusted verbatim (bypassing content
  addressing).
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [29]

  alias WorldModels.{AgentRegistry, Spec}

  defp attrs(extra \\ %{}) do
    Map.merge(
      %{
        id: "spec-hash-29",
        archetype_id: "pomdp_maze",
        family_id: "POMDP",
        primary_equation_ids: ["eq_4_14_policy_posterior"],
        bundle_params: %{horizon: 3},
        blanket: %{}
      },
      extra
    )
  end

  test "the hash is the full 256-bit digest (64 hex chars)" do
    assert Spec.new(attrs()).hash =~ ~r/\A[0-9a-f]{64}\z/
  end

  test "a caller-supplied hash is not trusted: it is recomputed from the content" do
    honest = Spec.new(attrs())
    forged = Spec.new(attrs(%{hash: "deadbeef"}))

    assert forged.hash == honest.hash
    refute forged.hash == "deadbeef"
  end

  test "registering a spec stores the recomputed hash even if the struct was tampered with" do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    tampered = %{Spec.new(attrs()) | hash: "deadbeef"}

    assert {:ok, stored} = AgentRegistry.register_spec(tampered)
    assert stored.hash =~ ~r/\A[0-9a-f]{64}\z/
    assert {:ok, %{hash: hash}} = AgentRegistry.fetch_spec("spec-hash-29")
    assert hash == stored.hash
  end
end
