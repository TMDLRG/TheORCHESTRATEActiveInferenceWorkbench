defmodule WorkbenchWeb.Regressions.Issue74AppsStandAloneTest do
  @moduledoc """
  #74: every umbrella app must be able to run its own tests (`cd apps/<app> && mix test`).

  A run from the umbrella root hides both ways in which that broke: a sibling that happens
  to be loaded, and a dependency override that only the root declares. The CI job "Each app
  on its own" runs the suites; this test names the cause without running them.
  """
  use ExUnit.Case, async: true

  @moduletag issue: 74

  @apps_dir Path.expand("../../..", __DIR__)
  @apps @apps_dir |> File.ls!() |> Enum.filter(&File.exists?("#{@apps_dir}/#{&1}/mix.exs"))

  # WorldPlane.Worlds belongs to :world_plane, and so on.
  @app_of Map.new(@apps, &{&1 |> Macro.camelize() |> String.to_atom(), String.to_atom(&1)})

  test "all seven apps are covered" do
    assert length(@apps) == 7
  end

  for app <- @apps do
    @app app

    test "#{app} declares every sibling its code and tests use" do
      for {env, dir} <- [prod: "lib", test: "test"],
          {sibling, file} <- siblings_used(Path.join([@apps_dir, @app, dir])),
          to_string(sibling) != @app do
        assert sibling in reachable(@app, env),
               "#{file} uses #{inspect(sibling)}, which #{@app}/mix.exs does not depend on in #{inspect(env)}"
      end
    end

    # The shell `mix test` starts in; it must not inherit this run's environment.
    test "#{app} resolves its dependencies from its own directory" do
      {out, status} =
        System.cmd("mix", ["deps.loadpaths", "--no-compile"],
          cd: Path.join(@apps_dir, @app),
          env: [{"MIX_ENV", "test"}, {"MIX_EXS", nil}],
          stderr_to_stdout: true
        )

      assert status == 0, out
    end
  end

  defp siblings_used(dir) do
    for file <- Path.wildcard("#{dir}/**/*.{ex,exs}"),
        {:ok, ast} = file |> File.read!() |> Code.string_to_quoted(),
        app <- ast |> first_aliases() |> Enum.uniq() |> Enum.flat_map(&List.wrap(@app_of[&1])),
        uniq: true,
        do: {app, Path.relative_to(file, @apps_dir)}
  end

  # The first segment of every module name in code; comments and docs do not count.
  defp first_aliases(ast) do
    {_, found} =
      Macro.prewalk(ast, [], fn
        {:__aliases__, _, [first | _]} = node, acc when is_atom(first) -> {node, [first | acc]}
        node, acc -> {node, acc}
      end)

    found
  end

  # Umbrella apps reachable from `app`. `only: :test` counts for the app itself, not for
  # the apps that depend on it.
  defp reachable(app, env) do
    Enum.reduce(direct(app, env), MapSet.new(), fn dep, acc ->
      acc |> MapSet.put(dep) |> MapSet.union(reachable(to_string(dep), :prod))
    end)
  end

  defp direct(app, env) do
    {:ok, ast} = "#{@apps_dir}/#{app}/mix.exs" |> File.read!() |> Code.string_to_quoted()

    {_, deps} =
      Macro.prewalk(ast, [], fn
        {name, opts} = node, acc when is_atom(name) and is_list(opts) ->
          wanted? = opts[:in_umbrella] == true and opts[:only] in [nil, env]
          {node, if(wanted?, do: [name | acc], else: acc)}

        node, acc ->
          {node, acc}
      end)

    deps
  end
end
