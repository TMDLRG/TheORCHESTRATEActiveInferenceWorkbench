defmodule WorkbenchWeb.Regressions.L5TOffDigestsTest do
  @moduledoc """
  Gate T-off of `docs/decisions/l5-two-level-model.md`: building the two-level L5 agent
  changes no other model.

  Every other example spec (L1 to L4) compiles, on all seven mazes of `Worlds.all/0`, to
  the bundle and agent options it had before any two-level code existed. So does L5
  without its upper block (the old flat model). The digests below were recorded on the
  tree as it stood before the first code change (base e382fdf, 17 December 2026) by this
  file's record mode; the recording is kept in
  `docs/decisions/evidence/l5/t_off_digests.txt`. They are never re-pinned from new output.

  A digest is the SHA-256 of `{bundle, agent_opts}` in deterministic external term format,
  the bundle without `:bundle_id`, `:spec_id` and `:provenance` (the ids a compile mints
  or copies from the spec), as in `issue_65_l5_relabel_test.exs`.

  Record mode (used once, before the build): `L5_T_OFF_RECORD=<file> mix test <this file>`.
  """
  use WorldModels.MnesiaCase, async: false

  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag timeout: 600_000

  @flat_examples [
    "example-l1-hello-pomdp",
    "example-l2-epistemic-explorer",
    "example-l3-sophisticated-planner",
    "example-l4-dirichlet-learner"
  ]
  @l5 "example-l5-hierarchical-composition"

  # {spec, maze} => digest, recorded before any code change. "l5-without-upper" is the L5
  # example with its meta_agent block and that block's wire removed.
  @pinned %{
    {"example-l1-hello-pomdp", :tiny_open_goal} =>
      "3F21846E7B7EE5E7A4BFB02BE0CD45F8D2B30983661684101712377F57DFA069",
    {"example-l1-hello-pomdp", :corridor_turns} =>
      "B3583F254C1BFC5E8E9D1F1735CF4712F243632FCB21E565786F378E2C9B2F60",
    {"example-l1-hello-pomdp", :forked_paths} =>
      "5E4F1591BF2F5C7EBE7635C7B52ABB78261F072C521769FDCAA513A00654FE07",
    {"example-l1-hello-pomdp", :deceptive_dead_end} =>
      "8FE588D1300C4877FBE0A6DF2E6FFA1374FA01C1F7DD45CCD78A65D5B6733E80",
    {"example-l1-hello-pomdp", :hierarchical_maze} =>
      "139362895FE370F6DE2FC93EA7D0C0ECF6D1F4E3C3833063ED47445E6FB9D338",
    {"example-l1-hello-pomdp", :frog_pond} =>
      "1770BD0F07E9DBA1092112416BDC3C29545DD2C155493EDB7E06D64C602B1FD1",
    {"example-l1-hello-pomdp", :cue_t_maze} =>
      "FC91CBE549C5DFC69774305D07A9F2FF51F2D8662A09F4F4D22D113B2AE9EED2",
    {"example-l2-epistemic-explorer", :tiny_open_goal} =>
      "53EFE200D4F37F76C7F3C7FF01A506D3E12C43CD27E002E4C60FE395B336914E",
    {"example-l2-epistemic-explorer", :corridor_turns} =>
      "170DA14339E7818D40669E863F4D4DA34B187DE9D603AD7CE58542F6B60919CC",
    {"example-l2-epistemic-explorer", :forked_paths} =>
      "FAF6791FF216D9E247E1550D9D0AB89D2019741DA19D9AFCD7B8EF1E2910C7E5",
    {"example-l2-epistemic-explorer", :deceptive_dead_end} =>
      "86B9823BC56802D0DFFD93840CF2603BD6BCEE5F1B0A1E83ECF282997B2CD4EF",
    {"example-l2-epistemic-explorer", :hierarchical_maze} =>
      "FA8EB8196B2D97DBE5EB3DA02E5B2C917AA1FE1F7A1618AC8143B1A0F021AD69",
    {"example-l2-epistemic-explorer", :frog_pond} =>
      "A82B72352AB6DAD28570BF05B1C52549EEF670F39A3BFD7BDF9A2DDC4DD40AF9",
    {"example-l2-epistemic-explorer", :cue_t_maze} =>
      "F38BE674A85AF35A8C1F6ED51646935CDAD32F7AED0E82ADC66A40391CC0C203",
    {"example-l3-sophisticated-planner", :tiny_open_goal} =>
      "A91DFC704C0F6184CE3A7D1D934069D0099FA531E6E9CE597BDAE387A90207CF",
    {"example-l3-sophisticated-planner", :corridor_turns} =>
      "96B1DA72FB6E5607EC16BE68AD715572DB9A03B79F8B48D9ABF6DBFDC7A1CAB2",
    {"example-l3-sophisticated-planner", :forked_paths} =>
      "AE08575BAD89DE39822CFED9D1FD0C19862EB990C8FA8E27F81494F08D61AABA",
    {"example-l3-sophisticated-planner", :deceptive_dead_end} =>
      "8A6517080B5E37350384BB50FE8D56FBCBAD97029B9FC1A4AE3ED64A28B8CB97",
    {"example-l3-sophisticated-planner", :hierarchical_maze} =>
      "0BAE9E4E554C7A3CA845145A7F555426FD1BA1B18BD444807B0B48874AC02AB0",
    {"example-l3-sophisticated-planner", :frog_pond} =>
      "DB87C0B6F03147384315A4832C859A13BA9F8B7CA43DC4C191641A0693408FAF",
    {"example-l3-sophisticated-planner", :cue_t_maze} =>
      "02B2B58B89DA482ED0684A6268A2B938A6A1CEFB1DD79792307D4BAD02FD62B6",
    {"example-l4-dirichlet-learner", :tiny_open_goal} =>
      "F75682757144CD0099B0596CE713A5A740302C0AAB7DE088564B3DA85BE10D50",
    {"example-l4-dirichlet-learner", :corridor_turns} =>
      "47AD5D5CA8B07E4967E977B397CC0D1FADFB6A8E18F36EF3C12031747176D80C",
    {"example-l4-dirichlet-learner", :forked_paths} =>
      "BA359F0A928981E81518F5F3B486CF041DE97AD7458DCD54E2823511970EA6F7",
    {"example-l4-dirichlet-learner", :deceptive_dead_end} =>
      "366C688F6DD0A9BFC01AF9B35ECD6F8A58AFED17C23254B95B340AC9C898F20B",
    {"example-l4-dirichlet-learner", :hierarchical_maze} =>
      "A109E52C1BBDE85FC799F45166356314B5FC3FFCD772F71AF56A9392224C1A8D",
    {"example-l4-dirichlet-learner", :frog_pond} =>
      "09FBF4E88F1E1ECB7218A1048742974CCC4EE75959940E113B4D5C33CFF216C1",
    {"example-l4-dirichlet-learner", :cue_t_maze} =>
      "B81E3F4BF781AE47D10649F083936DCB6F337FABA23D449D747A0C5BDCA0550F",
    {"l5-without-upper", :tiny_open_goal} =>
      "D5A0BE0152F1507623E72D0E625DDFA3D3173BCE7425E6955C690899365A068C",
    {"l5-without-upper", :corridor_turns} =>
      "E21B6CEB339FCEF2443ECDCE88623321BC165278D88315EF976E44BB92930219",
    {"l5-without-upper", :forked_paths} =>
      "6F1858087A2B43920B59A36155914B9BF711D2D4CAD377EDAD61B6F06CC71A25",
    {"l5-without-upper", :deceptive_dead_end} =>
      "B01FB6E6C88BAE2E33FAE58F006350890DE9E05D2B963DC502FEBCDD881CD0C6",
    {"l5-without-upper", :hierarchical_maze} =>
      "255317E6635667CE1EE1340A0568AEC84B151FB61756CD0F0B1986229C1D2619",
    {"l5-without-upper", :frog_pond} =>
      "A9C9DDE2E21713BA3F5ADF0CD69F79E253F156EF66C0A7C3D140AB5EFEB53274",
    {"l5-without-upper", :cue_t_maze} =>
      "1CD49176770B025E0813888D0C1517AEEAF35125ED6A3EFAA2E13D1166CA21C2"
  }

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    :ok
  end

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  defp compiled_digest(spec, maze) do
    case SpecCompiler.compile(spec, maze) do
      {:ok, bundle, agent_opts} ->
        digest({Map.drop(bundle, [:bundle_id, :spec_id, :provenance]), agent_opts})

      {:error, reason} ->
        "ERROR " <> digest(reason)
    end
  end

  @doc false
  def without_upper(spec) do
    upper = for %{type: "meta_agent", id: id} <- spec.topology.nodes, do: id

    topology = %{
      spec.topology
      | nodes: Enum.reject(spec.topology.nodes, &(&1.id in upper)),
        edges: Enum.reject(spec.topology.edges, &(&1.from_node in upper or &1.to_node in upper))
    }

    %{spec | topology: topology}
  end

  defp spec!(id) do
    {:ok, spec} = AgentRegistry.fetch_spec(id)
    spec
  end

  # Every {name, maze id, digest} this gate covers, computed on the current tree.
  defp current do
    flat =
      for id <- @flat_examples, maze <- Worlds.all() do
        {id, maze.id, compiled_digest(spec!(id), maze)}
      end

    l5 =
      for maze <- Worlds.all() do
        {"l5-without-upper", maze.id, compiled_digest(without_upper(spec!(@l5)), maze)}
      end

    flat ++ l5
  end

  test "T-off: L1 to L4, and L5 without its upper block, compile to the recorded models on all seven mazes" do
    assert length(Worlds.all()) == 7
    rows = current()

    case System.get_env("L5_T_OFF_RECORD") do
      nil ->
        assert map_size(@pinned) == 35, "the digests have not been pinned"

        for {name, maze, digest} <- rows do
          assert Map.fetch!(@pinned, {name, maze}) == digest, "#{name} on #{maze}"
        end

      path ->
        seeded =
          for maze <- Worlds.all(),
              do: {"l5-seeded-as-it-stands", maze.id, compiled_digest(spec!(@l5), maze)}

        lines = for {name, maze, digest} <- rows ++ seeded, do: "#{name} #{maze} #{digest}"
        File.write!(path, Enum.join(lines, "\n") <> "\n")
        IO.puts(Enum.join(lines, "\n"))
    end
  end

  test "the evidence file holds the pinned digests" do
    if System.get_env("L5_T_OFF_RECORD") == nil do
      file =
        Path.expand("../../../../docs/decisions/evidence/l5/t_off_digests.txt", __DIR__)
        |> File.read!()

      for {{name, maze}, digest} <- @pinned do
        assert file =~ "#{name} #{maze} #{digest}", "#{name} on #{maze} is not in the evidence"
      end
    end
  end
end
