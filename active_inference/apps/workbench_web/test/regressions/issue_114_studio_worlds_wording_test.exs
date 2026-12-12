defmodule WorkbenchWeb.Regressions.Issue114StudioWordingTest do
  @moduledoc "The Studio/README/Qwen wording about which worlds an episode can run is derived from the registry (#114)."
  use ExUnit.Case, async: false
  @moduletag issue: [114]

  alias WorkbenchWeb.StudioWorlds
  alias WorldPlane.{WorldRegistry, Worlds}

  defmodule W do
    @moduledoc false
    def id, do: :wording_world
  end

  setup do
    on_exit(fn -> Application.delete_env(:world_plane, :behaviour_worlds) end)
  end

  defp read(rel),
    do: File.read!(Path.expand(Path.join(["..", "..", "..", "..", "..", rel]), __DIR__))

  test "the sentence names exactly the registry's worlds" do
    s = StudioWorlds.sentence()
    for id <- WorldRegistry.all(), do: assert(s =~ Atom.to_string(id))
    assert s =~ "#{length(Worlds.all())} registered mazes"
    assert StudioWorlds.behaviour_ids() == []
    assert s =~ "none are configured"
  end

  test "a configured behaviour world is listed everywhere the sentence is used" do
    Application.put_env(:world_plane, :behaviour_worlds, [W])
    assert StudioWorlds.behaviour_ids() == [:wording_world]
    s = StudioWorlds.sentence()
    assert s =~ "wording_world"
    refute s =~ "none are configured"
  end

  test "the README states the same rule and no page still says Studio cannot run behaviour worlds" do
    readme = read("README.md")
    assert readme =~ "registered mazes"
    assert readme =~ ":behaviour_worlds"
    refute readme =~ "cannot run one yet"

    for rel <- [
          "active_inference/apps/workbench_web/lib/workbench_web/live/guide_live/studio.ex",
          "active_inference/apps/workbench_web/lib/workbench_web/live/studio_live/index.ex",
          "active_inference/apps/workbench_web/lib/workbench_web/live/studio_live/new.ex",
          "active_inference/apps/workbench_web/lib/workbench_web/qwen/system_prompt.ex"
        ] do
      src = read(rel)
      refute src =~ "Studio cannot run one yet", rel
      refute src =~ "Episodes run in mazes only", rel
      assert src =~ "StudioWorlds.sentence()", rel
    end
  end
end
