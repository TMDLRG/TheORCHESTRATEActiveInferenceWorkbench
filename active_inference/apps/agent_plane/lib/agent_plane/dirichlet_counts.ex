defmodule AgentPlane.DirichletCounts do
  @moduledoc """
  Forgetting for the Dirichlet learners (issues #158 / #323).

  Counts are column-major evidence (`α[row][state]`). Decay lowers a column's total
  (its confidence) but not below `min_mass/0`: without that floor, repeated decay
  underflows a column with no new evidence to all zeros. A column is always scaled
  as a whole, so its distribution is unchanged by forgetting.
  """

  @min_mass 1.0 / 32.0

  @doc "Smallest total pseudo-count decay leaves in a column."
  @spec min_mass() :: float()
  def min_mass, do: @min_mass

  @doc "Discount `counts` by `decay` in (0, 1]."
  @spec discount([[float()]], number()) :: [[float()]]
  def discount(counts, decay) when decay == 1, do: counts

  def discount(counts, decay) do
    rows = length(counts)

    scales =
      Enum.zip_with(counts, fn column ->
        total = Enum.sum(column)

        cond do
          total * decay >= @min_mass -> {:scale, decay}
          total >= @min_mass -> {:scale, @min_mass / total}
          total > 0 -> {:scale, 1.0}
          true -> {:set, @min_mass / rows}
        end
      end)

    Enum.map(counts, fn row ->
      Enum.zip_with(row, scales, fn
        x, {:scale, k} -> x * k
        _, {:set, v} -> v
      end)
    end)
  end
end
