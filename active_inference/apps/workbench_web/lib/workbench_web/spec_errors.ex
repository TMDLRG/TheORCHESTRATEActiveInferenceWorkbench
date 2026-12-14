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

  def text({:invalid_blanket, _}),
    do: "The saved blanket names unknown channels or actions."

  def text({:invalid_topology, errors}),
    do: "The model is incomplete: " <> Enum.map_join(errors, " ", &describe/1)

  def text(_), do: ""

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
