defmodule AgentPlane.Skills.KLDivergence do
  @moduledoc """
  KL[q || p] = Σ qᵢ (log qᵢ - log pᵢ). Nats.

  A foundational primitive behind VFE (eq 2.5) and EFE (eq 2.6).

  The action's result `kl` is the exact value (issue #50): a float, or `:infinity`
  when q gives probability to an outcome p rules out (`Math.kl_checked/2`). In JSON
  it reads `"infinity"`. `compute/2`, which expected free energy uses internally,
  floors both sides at 1e-16 and so stays finite (about 36.8 nats for disjoint support).
  """

  use Jido.Action,
    name: "kl_divergence",
    description: "KL divergence KL[q || p] between two probability vectors (nats).",
    schema: [
      q: [type: {:list, :float}, required: true],
      p: [type: {:list, :float}, required: true]
    ]

  @eps 1.0e-16

  @impl true
  def run(%{q: q, p: p}, _ctx) do
    # Validate exactly as compute/2 does, then report the exact value.
    _ = compute(q, p)
    {:ok, %{kl: ActiveInferenceCore.Math.kl_checked(q, p)}}
  rescue
    e in ArgumentError ->
      {:error, Jido.Error.validation_error(Exception.message(e), kind: :config)}
  end

  @doc """
  KL[q || p] for two probability vectors, both sides floored at 1e-16 (finite even for
  disjoint support; the action result uses the exact `Math.kl_checked/2`). Both must be non-negative, finite, sum to 1
  (within 1e-6) and have equal length; otherwise `ArgumentError` (issue #142: a
  non-distribution used to give a NEGATIVE KL).
  """
  @spec compute([float()], [float()]) :: float()
  def compute(q, p) do
    unless length(q) == length(p),
      do: raise(ArgumentError, "kl_divergence: q and p must have equal length")

    AgentPlane.Skills.ShannonEntropy.check_distribution!(q, "q")
    AgentPlane.Skills.ShannonEntropy.check_distribution!(p, "p")

    Enum.zip(q, p)
    |> Enum.reduce(0.0, fn {qi, pi}, acc ->
      acc + qi * (:math.log(max(qi, @eps)) - :math.log(max(pi, @eps)))
    end)
  end
end
