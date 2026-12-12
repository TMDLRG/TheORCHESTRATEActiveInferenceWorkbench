defmodule AgentPlane.Skills.ShannonEntropy do
  @moduledoc """
  H[p] = -Σ pᵢ log pᵢ. Log base e. Zero entries are clamped to 1e-16.

  Exposed as a `Jido.Action` so it can be composed into a workflow and
  traced through Glass like any other equation evaluation.
  """

  use Jido.Action,
    name: "shannon_entropy",
    description: "Shannon entropy H[p] of a probability vector (nats).",
    schema: [
      p: [type: {:list, :float}, required: true]
    ]

  @eps 1.0e-16

  @impl true
  def run(%{p: p}, _ctx) do
    {:ok, %{entropy: compute(p)}}
  rescue
    e in ArgumentError ->
      {:error, Jido.Error.validation_error(Exception.message(e), kind: :config)}
  end

  @doc """
  Raise `ArgumentError` unless `p` is a probability vector: non-empty, finite,
  non-negative, summing to 1 within 1e-6 (issue #142).
  """
  @spec check_distribution!([number()], String.t()) :: :ok
  def check_distribution!(p, name \\ "p") do
    ok =
      is_list(p) and p != [] and Enum.all?(p, &(is_number(&1) and &1 >= 0 and &1 < 1.0e300)) and
        abs(Enum.sum(p) - 1.0) <= 1.0e-6

    unless ok,
      do: raise(ArgumentError, "#{name} must be a probability vector (non-negative, sums to 1)")

    :ok
  end

  @doc "Pure version for direct calls from other skills. Requires a probability vector."
  @spec compute([float()]) :: float()
  def compute(p) do
    check_distribution!(p)
    -Enum.sum(for x <- p, do: x * :math.log(max(x, @eps)))
  end
end
