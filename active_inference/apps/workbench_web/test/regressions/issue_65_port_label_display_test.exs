defmodule WorkbenchWeb.Regressions.Issue65PortLabelDisplayTest do
  @moduledoc """
  #65 Option B (`docs/decisions/audit-65-l5-relabel.md`): the meta -> sub `preference`
  wire of the hierarchical blocks is drawn, not executed. Its label
  (`WorldModels.Spec.Topology.port_label/3`) is shown wherever the port is shown: on the
  Builder canvas (the node types handed to the canvas hook), in the Builder's block and
  wire lists, and on /guide/blocks.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 65
  @label "preference (drawn, not executed)"

  setup _ do
    :ok = Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    :ok
  end

  test "the canvas hook is given the label for both ends of the wire" do
    {:ok, _view, html} = live(build_conn(), "/builder/new")

    [json] =
      html |> Floki.parse_document!() |> Floki.attribute("[data-node-types]", "data-node-types")

    types = Jason.decode!(json)

    assert get_in(types, ["meta_agent", "labels", "out", "preference"]) == @label
    assert get_in(types, ["sub_agent", "labels", "in", "preference"]) == @label
    # The port name is unchanged: wires are stored by name.
    assert get_in(types, ["meta_agent", "out", "preference"]) == "vector_c"
  end

  test "the canvas hook shows a port's label when it has one" do
    js =
      Path.join(:code.priv_dir(:workbench_web), "static/assets/composition_canvas.js")
      |> File.read!()

    assert js =~ "spec.labels", "composition_canvas.js does not read the labels it is given"
    assert js =~ ~r/addInput\(name, portType, slotLabel\("in", name\)\)/
    assert js =~ ~r/addOutput\(name, portType, slotLabel\("out", name\)\)/
  end

  test "the Builder's wire lists name the port by its label" do
    {:ok, view, _html} = live(build_conn(), "/builder/new")
    render_click(view, "add_node", %{"type" => "meta_agent"})
    html = render_click(view, "add_node", %{"type" => "sub_agent"})

    options =
      html
      |> Floki.parse_document!()
      |> Floki.find("#connect-blocks option")
      |> Enum.map(&Floki.text/1)

    assert ("meta_agent · " <> @label) in options
    assert ("sub_agent · " <> @label) in options
    refute "meta_agent · preference" in options
  end

  test "/guide/blocks shows the label on the meta and sub blocks" do
    {:ok, _view, html} = live(build_conn(), "/guide/blocks")
    doc = Floki.parse_document!(html)

    rows =
      for row <- Floki.find(doc, "tr"),
          id <- row |> Floki.find("td code") |> Enum.map(&Floki.text/1) |> Enum.take(1),
          id in ["meta_agent", "sub_agent"],
          into: %{},
          do: {id, Floki.text(row)}

    assert rows["meta_agent"] =~ @label <> ":vector_c"
    assert rows["sub_agent"] =~ @label <> ":vector_c"
  end
end
