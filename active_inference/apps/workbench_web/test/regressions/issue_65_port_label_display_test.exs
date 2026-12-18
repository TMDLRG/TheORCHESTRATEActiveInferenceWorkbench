defmodule WorkbenchWeb.Regressions.Issue65PortLabelDisplayTest do
  @moduledoc """
  #65 Option B (`docs/decisions/audit-65-l5-relabel.md`): the meta -> sub `preference`
  wire of the hierarchical blocks is drawn, not executed. Its label
  (`WorldModels.Spec.Topology.port_label/3`) is shown wherever the port is shown: on the
  Builder canvas (the node types handed to the canvas hook), in the Builder's block and
  wire lists, and on /guide/blocks.

  Since the two-level agent (`docs/decisions/l5-two-level-model.md`) the labels follow
  `WorldModels.Spec.TwoLevelRelease`: "drawn, not executed" at `:design_only`; at
  `:two_level` the upper block's output is "prediction of the next region (the lower
  level's preference)", the lower block's input "preference for the next region (the
  upper level's prediction)", and the two blocks are shown as "upper level" and "lower
  level". The labels are shown in the same places either way.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorldModels.EventLog.Setup

  @endpoint WorkbenchWeb.Endpoint
  alias WorldModels.Spec.{Topology, TwoLevelRelease}

  @moduletag issue: 65

  # The labels of the two ends of the wire, under the current setting.
  defp out_label, do: Topology.port_label("meta_agent", :out, "preference")
  defp in_label, do: Topology.port_label("sub_agent", :in, "preference")

  test "the labels are the current setting's" do
    if TwoLevelRelease.two_level?() do
      assert out_label() == "prediction of the next region (the lower level's preference)"
      assert in_label() == "preference for the next region (the upper level's prediction)"
    else
      assert out_label() == "preference (drawn, not executed)"
      assert in_label() == "preference (drawn, not executed)"
    end
  end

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

    assert get_in(types, ["meta_agent", "labels", "out", "preference"]) == out_label()
    assert get_in(types, ["sub_agent", "labels", "in", "preference"]) == in_label()
    # The port name is unchanged: wires are stored by name.
    assert get_in(types, ["meta_agent", "out", "preference"]) == "vector_c"
    # The name a block is shown by, beside its type id (nil: the id alone).
    assert get_in(types, ["meta_agent", "title"]) == Topology.type_label("meta_agent")
    assert get_in(types, ["sub_agent", "title"]) == Topology.type_label("sub_agent")
    assert get_in(types, ["perceive", "title"]) == nil

    if TwoLevelRelease.two_level?() do
      assert get_in(types, ["meta_agent", "title"]) == "upper level"

      assert get_in(types, ["meta_agent", "labels", "in", "obs"]) ==
               "obs (not used: the upper level receives no observation)"

      # The palette names the group and the two blocks.
      doc = Floki.parse_document!(html)
      assert Floki.text(doc) =~ "Two-level model"

      for {type, name} <- [{"meta_agent", "upper level"}, {"sub_agent", "lower level"}] do
        card = Floki.find(doc, ~s(.block-card[data-node-type="#{type}"]))
        assert Floki.text(Floki.find(card, "code")) == type
        assert Floki.text(Floki.find(card, ".block-name")) == name
      end
    end
  end

  test "the canvas hook shows a port's label when it has one" do
    js =
      Path.join(:code.priv_dir(:workbench_web), "static/assets/composition_canvas.js")
      |> File.read!()

    assert js =~ "spec.labels", "composition_canvas.js does not read the labels it is given"
    assert js =~ ~r/addInput\(name, portType, slotLabel\("in", name\)\)/
    assert js =~ ~r/addOutput\(name, portType, slotLabel\("out", name\)\)/
    # ... and titles a block by the name the server gives its type, when it gives one.
    assert js =~ "spec.title"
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

    assert ("meta_agent · " <> out_label()) in options
    assert ("sub_agent · " <> in_label()) in options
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

    assert rows["meta_agent"] =~ out_label() <> ":vector_c"
    assert rows["sub_agent"] =~ in_label() <> ":vector_c"

    if TwoLevelRelease.two_level?() do
      assert rows["meta_agent"] =~ "upper level"
      assert rows["sub_agent"] =~ "lower level"
    end
  end
end
