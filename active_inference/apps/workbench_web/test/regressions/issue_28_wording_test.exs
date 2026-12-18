defmodule WorkbenchWeb.Regressions.Issue28WordingTest do
  @moduledoc """
  #28 leftovers, two docs that said more than the code does.

    * The generalized filter's f = 0 was called "a free particle". With the prior
      N(x'; 0, 1/pi_f) the velocity decays to 0 when there is no rate data: it is a
      prior that the particle comes to rest, and the filter and two recipes now say so.
    * `AgentPlane.ExactInference.log_evidence/4` promised that free dynamics "uses
      `B[:_]` if present"; no code reads such a key. The sentence was replaced by what
      the code does (the `:default_action` opt, or the bundle's only action).
  """
  use ExUnit.Case, async: true

  alias AgentPlane.ExactInference
  alias AgentPlane.Skills.GeneralizedFilter

  @moduletag issue: 28

  @apps Path.expand("../../..", __DIR__)

  @files [
    "agent_plane/lib/agent_plane/skills/generalized_filter.ex",
    "workbench_web/priv/cookbook/continuous-precision-tradeoff.json",
    "workbench_web/priv/cookbook/continuous-sinusoid-tracker.json"
  ]

  defp read(rel), do: @apps |> Path.join(rel) |> File.read!()

  test "no file calls f = 0 a free particle; each says the particle comes to rest" do
    for rel <- @files do
      text = read(rel)
      refute text =~ ~r/free[ -]particle/i, "#{rel} still says \"free particle\""
      assert text =~ "the particle comes to rest", rel
    end
  end

  test "what the wording says: with f = 0 and no rate data, v decays to 0" do
    v =
      Enum.reduce(1..400, 2.0, fn _, v ->
        {:ok, r} =
          GeneralizedFilter.run(
            %{y: 0.0, x: 0.0, v: v, pi_s: 10.0, pi_f: 1.0, kappa: 0.5, dt: 0.05, f_prior: 0.0},
            %{}
          )

        r.v
      end)

    assert abs(v) < 1.0e-2
  end

  describe "ExactInference free dynamics" do
    test "the docs no longer promise a B[:_] key" do
      {:docs_v1, _, _, _, _, _, docs} = Code.fetch_docs(ExactInference)

      doc =
        Enum.find_value(docs, fn
          {{:function, :log_evidence, 4}, _, _, %{"en" => d}, _} -> d
          _ -> nil
        end)

      refute doc =~ "B[:_]"
      assert doc =~ ":default_action"
      assert doc =~ "the bundle's only action"
    end

    test "the code does what the docs now say" do
      a = [[0.9, 0.1], [0.1, 0.9]]
      stay = [[1.0, 0.0], [0.0, 1.0]]
      d = [0.5, 0.5]
      obs = [[1.0, 0.0], [1.0, 0.0], [0.0, 1.0]]

      one = %{a: a, b: %{stay: stay}, d: d}
      by_hand = ExactInference.log_evidence(one, obs, [:stay, :stay])
      assert ExactInference.log_evidence(one, obs, []) == by_hand

      two = %{a: a, b: %{stay: stay, flip: [[0.0, 1.0], [1.0, 0.0]]}, d: d}

      assert ExactInference.log_evidence(two, obs, [], default_action: :stay) ==
               ExactInference.log_evidence(two, obs, [:stay, :stay])

      # A `:_` key is just another action; it is not picked on its own.
      underscore = Map.put(two, :b, Map.put(two.b, :_, stay))

      assert_raise ArgumentError, ~r/free dynamics needs :default_action/, fn ->
        ExactInference.log_evidence(underscore, obs, [])
      end
    end
  end
end
