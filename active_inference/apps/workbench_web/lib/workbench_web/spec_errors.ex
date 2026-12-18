defmodule WorkbenchWeb.SpecErrors do
  @moduledoc "Plain sentences for what can be wrong with a spec; used by Builder, Labs and Studio."

  @texts %{
    unsaved_changes: "The canvas has changes that are not saved. Save first, then Instantiate.",
    no_spec_saved: "Save the composition before instantiating it.",
    archetype_disabled: "This archetype is disabled: registry-only, not yet runnable.",
    unknown_archetype: "The spec's archetype is not registered."
  }

  @doc "What is wrong, in one sentence; \"\" when there is no better text than the term."
  @spec text(term()) :: String.t()
  def text(err) when is_atom(err), do: Map.get(@texts, err, "")
  def text({:missing_required_type, t}), do: "A #{t} block is required."

  def text({:missing_required_input, {_, t, p}}),
    do: "#{t} needs its #{p} input wired."

  def text({:duplicate_node_id, id}), do: "Two blocks share the id #{id}."
  def text({:self_loop, _}), do: "A block is wired to itself."
  def text({:duplicate_edge, _}), do: "The same wire exists twice."

  def text({:invalid_matrix, slot}) do
    "Custom #{slot |> to_string() |> String.upcase()} does not fit this world: wrong shape, or a column that is not a probability distribution."
  end

  def text({:invalid_params, msg}) when is_binary(msg), do: msg

  def text({:two_level_unsupported, reason}), do: two_level(reason)

  def text({:invalid_blanket, _}),
    do: "The saved blanket names unknown channels or actions."

  def text({:invalid_topology, errors}),
    do: "The model is incomplete: " <> Enum.map_join(errors, " ", &describe/1)

  def text(_), do: ""

  # What the two-level example's model does not cover
  # (docs/decisions/l5-two-level-model.md, section 2).
  defp two_level(:archetype),
    do: "A two-level model needs the POMDP maze archetype; this spec has another one."

  defp two_level(:upper_blocks),
    do: "A two-level model has one upper block; this canvas wires more than one."

  defp two_level(:cue_maze),
    do:
      "A two-level model cannot run in a maze with a hidden context (the cue maze): " <>
        "its upper level must know which region holds the goal."

  defp two_level(:learners),
    do: "A two-level model does not learn: remove the learner blocks."

  defp two_level(:planner),
    do: "A two-level model plans with its own two-level step: remove the sophisticated planner."

  defp two_level(:plan_block),
    do:
      "A two-level model plans with its own two-level step, at temperature 1 and with no " <>
        "look-ahead at the tile level: remove the plan block."

  defp two_level(:epistemic),
    do:
      "A two-level model keeps its goal preference: remove the epistemic-preference block " <>
        "and the epistemic-only setting."

  defp two_level(:preference_override),
    do: "A two-level model builds its own preferences: remove the C or precision override."

  defp two_level(:custom_matrix),
    do:
      "A two-level model uses the maze's own A and B: set them back to maze_geometry and " <>
        "deterministic_maze."

  defp two_level(:start),
    do:
      "A two-level model must start sure of its tile: the prior must be the start tile, " <>
        "or a point mass on one open tile."

  defp two_level(:moves), do: "A two-level model needs all four moves in its blanket."

  defp two_level(:size),
    do:
      "This maze is too large for a two-level model: its likelihood would have more than " <>
        "1,000,000 entries."

  defp two_level(other), do: "This spec cannot be a two-level model: #{inspect(other)}."

  @doc "Like `text/1`, with the term itself where there is no text."
  @spec describe(term()) :: String.t()
  def describe(reason) when is_binary(reason), do: reason

  def describe(reason) do
    case text(reason) do
      "" -> inspect(reason)
      text -> text
    end
  end
end
