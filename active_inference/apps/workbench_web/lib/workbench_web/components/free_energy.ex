defmodule WorkbenchWeb.Components.FreeEnergy do
  @moduledoc """
  How a page shows the free energy F (issue #50).

  The engine scores policies with F computed from floored logarithms (no
  probability below 1e-16), so that F can sit far below -ln p(o). Plan also keeps
  `last_f_exact`, the same F with exact logarithms, which is always at least
  -ln p(o) and never scores a policy. Every page that shows F labels it
  "floored" and puts the exact value beside it when the agent state has one.

    * `.min_f/1`: "Min F (floored) = ... exact ..." for a telemetry card. The exact
      value is that of the policy with the lowest floored F.
    * `exact_at/3`: the exact F of policy `i`, or nil; for the policy tables.
  """
  use Phoenix.Component

  @floored_title "F scores policies; probabilities below 1e-16 are floored, so F can be far below -ln p(o)."
  @exact_title "The same F with exact logs: always at least -ln p(o). Shown only; it scores nothing."

  @doc "Tooltip of a floored F label."
  @spec floored_title() :: String.t()
  def floored_title, do: @floored_title

  @doc "Tooltip of an exact F label."
  @spec exact_title() :: String.t()
  def exact_title, do: @exact_title

  attr :f, :any, required: true, doc: "per-policy F (floored), `last_f`"

  attr :f_exact, :any,
    default: nil,
    doc: "per-policy exact F, `last_f_exact`, when the state has it"

  def min_f(assigns) do
    f = List.wrap(assigns.f)

    {min, exact} =
      case f do
        [] ->
          {nil, nil}

        _ ->
          {min, i} = f |> Enum.with_index() |> Enum.min_by(&elem(&1, 0))
          {min, exact_at(f, assigns.f_exact, i)}
      end

    assigns = assign(assigns, min: min, exact: exact)

    ~H"""
    <span class="min-f"><span title={floored_title()}>Min F <small>(floored)</small></span> = <%= fmt(@min) %><%= if @exact do %>
        <span title={exact_title()}>&middot; exact <%= fmt(@exact) %></span><% end %></span>
    """
  end

  @doc """
  The exact F of policy `i`: `nil` when the state has no exact values for this F
  (another planner, or none yet), so a page never pairs values of two ticks.
  """
  @spec exact_at([number()] | nil, [number()] | nil, non_neg_integer()) :: number() | nil
  def exact_at(f, f_exact, i) when is_list(f) and is_list(f_exact) and f != [] do
    if length(f_exact) == length(f), do: Enum.at(f_exact, i)
  end

  def exact_at(_f, _f_exact, _i), do: nil

  @doc "Whether the state has exact values for this F."
  @spec exact?([number()] | nil, [number()] | nil) :: boolean()
  def exact?(f, f_exact), do: exact_at(f, f_exact, 0) != nil

  @doc "Three decimals, or a dash."
  @spec fmt(term()) :: String.t()
  def fmt(x) when is_float(x), do: :erlang.float_to_binary(x, decimals: 3)
  def fmt(x) when is_integer(x), do: fmt(x * 1.0)
  def fmt(nil), do: "—"
  def fmt(x), do: to_string(x)
end
