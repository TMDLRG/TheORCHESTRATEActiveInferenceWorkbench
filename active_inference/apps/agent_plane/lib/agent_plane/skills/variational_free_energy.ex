defmodule AgentPlane.Skills.VariationalFreeEnergy do
  @moduledoc """
  Variational Free Energy (eq 2.5 / 4.11):

      F[Q] = -E_Q[ln P(y, x)] - H[Q]      (energy − entropy)
           = KL[Q||P(x)] − E_Q[ln P(y|x)]  (complexity − accuracy)
           = KL[Q||P(x|y)] − ln P(y)       (divergence − evidence)

  This skill computes the first line, from `q` and the joint log-probabilities
  `log_p_xy = ln P(y, x)`. Its result map:

    * `f` — the free energy.
    * `negative_energy` — `E_Q[ln P(y, x)]`. Eq. 2.5 calls `−E_Q[ln P(y, x)]` the
      energy, so this is the negative energy.
    * `entropy` — `H[Q]`.
    * `accuracy` — the same number as `negative_energy`, kept under its old key for
      compatibility. It is **not** the accuracy term of eq. 2.5, `E_Q[ln P(y|x)]`,
      which this skill cannot compute because it is given the joint, not the
      likelihood.

  Scalar minimised by perception. A convenience skill for diagnostics —
  the production `perceive` action computes it internally in one pass.
  """

  use Jido.Action,
    name: "variational_free_energy",
    description: "Variational free energy F[Q] of a variational posterior.",
    schema: [
      q: [type: {:list, :float}, required: true],
      log_p_xy: [type: {:list, :float}, required: true]
    ]

  alias AgentPlane.Skills.ShannonEntropy

  @impl true
  def run(%{q: q, log_p_xy: log_p_xy}, _ctx) when length(q) != length(log_p_xy) do
    {:error,
     Jido.Error.validation_error(
       "variational_free_energy: q and log_p_xy must have equal length (got #{length(q)} and #{length(log_p_xy)})",
       kind: :config
     )}
  end

  def run(%{q: q, log_p_xy: log_p_xy}, _ctx) do
    negative_energy =
      Enum.zip(q, log_p_xy) |> Enum.reduce(0.0, fn {qi, lp}, acc -> acc + qi * lp end)

    entropy = ShannonEntropy.compute(q)
    f = -negative_energy - entropy

    {:ok,
     %{
       f: f,
       negative_energy: negative_energy,
       entropy: entropy,
       accuracy: negative_energy
     }}
  end
end
